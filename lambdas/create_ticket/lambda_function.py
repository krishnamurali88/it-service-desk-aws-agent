"""
IT Service Desk - "create ticket" tool Lambda.

Called by the IT Service Desk agent when the knowledge base has no resolution
for the user's problem. The function:

  1. Reads the ticket details produced by the LLM (the tool arguments).
  2. Creates a Jira issue.
  3. Publishes a notification (with the ticket details) to an SNS topic, which
     emails the human support team.

Expected input (the LLM tool arguments; the schema the agent sees is defined in
terraform/agentcore_gateway.tf):
    {
      "summary":         "Cannot connect to corporate VPN",         # required
      "description":     "User gets error 809 after password reset", # required
      "priority":        "High",                                     # optional
      "requester_email": "jane.doe@example.com",                     # optional
      "steps_tried":     "Restarted client, reset password"          # optional
    }

Environment variables:
    JIRA_BASE_URL      e.g. https://your-company.atlassian.net
    JIRA_PROJECT_KEY   e.g. ITSD
    JIRA_ISSUE_TYPE    (optional) default "Task"
    JIRA_SECRET_ARN    ARN of a Secrets Manager secret containing JSON:
                       {"email": "<jira user email>", "api_token": "<jira API token>"}
    SNS_TOPIC_ARN      ARN of the SNS topic to notify (see terraform/sns.tf)
    DRY_RUN            (optional) "true" skips Jira/SNS and returns a fake ticket;
                       used by the evaluation suite (terraform var ticket_dry_run)

Only the Python standard library and boto3 (included in the Lambda runtime)
are used, so no packaging step is needed.
"""

import base64
import json
import logging
import os
import urllib.error
import urllib.request

import boto3

logger = logging.getLogger()
logger.setLevel(logging.INFO)

VALID_PRIORITIES = {"Highest", "High", "Medium", "Low", "Lowest"}
DEFAULT_PRIORITY = "Medium"

_secrets = boto3.client("secretsmanager")
_sns = boto3.client("sns")

# Cached across warm invocations to avoid calling Secrets Manager every time.
_jira_credentials = None


def _get_jira_auth_header():
    """Build the HTTP Basic auth header for the Jira Cloud REST API."""
    global _jira_credentials
    if _jira_credentials is None:
        secret = _secrets.get_secret_value(SecretId=os.environ["JIRA_SECRET_ARN"])
        _jira_credentials = json.loads(secret["SecretString"])
    raw = f"{_jira_credentials['email']}:{_jira_credentials['api_token']}"
    return "Basic " + base64.b64encode(raw.encode("utf-8")).decode("ascii")


def _parse_event(event):
    """
    Accept the tool arguments directly (AgentCore Gateway Lambda target), or
    wrapped in a JSON string under "body" / "arguments".
    """
    if isinstance(event, str):
        event = json.loads(event)
    for key in ("body", "arguments"):
        if key in event:
            wrapped = event[key]
            event = json.loads(wrapped) if isinstance(wrapped, str) else wrapped
            break

    summary = (event.get("summary") or "").strip()
    description = (event.get("description") or "").strip()
    if not summary or not description:
        raise ValueError("'summary' and 'description' are required")

    priority = (event.get("priority") or DEFAULT_PRIORITY).strip().capitalize()
    if priority not in VALID_PRIORITIES:
        priority = DEFAULT_PRIORITY

    return {
        # Jira limits summaries to 255 characters.
        "summary": summary[:255],
        "description": description,
        "priority": priority,
        "requester_email": (event.get("requester_email") or "").strip(),
        "steps_tried": (event.get("steps_tried") or "").strip(),
    }


def _adf_paragraph(text):
    """Wrap plain text in Atlassian Document Format (required by Jira Cloud v3)."""
    return {"type": "paragraph", "content": [{"type": "text", "text": text}]}


def _create_jira_issue(ticket):
    """Create the issue in Jira and return (issue_key, browse_url)."""
    base_url = os.environ["JIRA_BASE_URL"].rstrip("/")

    paragraphs = [_adf_paragraph(ticket["description"])]
    if ticket["steps_tried"]:
        paragraphs.append(_adf_paragraph(f"Steps already tried: {ticket['steps_tried']}"))
    if ticket["requester_email"]:
        paragraphs.append(_adf_paragraph(f"Requester: {ticket['requester_email']}"))

    payload = {
        "fields": {
            "project": {"key": os.environ["JIRA_PROJECT_KEY"]},
            "issuetype": {"name": os.environ.get("JIRA_ISSUE_TYPE", "Task")},
            "summary": ticket["summary"],
            "priority": {"name": ticket["priority"]},
            "description": {"type": "doc", "version": 1, "content": paragraphs},
        }
    }

    request = urllib.request.Request(
        f"{base_url}/rest/api/3/issue",
        data=json.dumps(payload).encode("utf-8"),
        method="POST",
        headers={
            "Authorization": _get_jira_auth_header(),
            "Content-Type": "application/json",
            "Accept": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(request, timeout=15) as response:
            body = json.loads(response.read())
    except urllib.error.HTTPError as err:
        detail = err.read().decode("utf-8", errors="replace")
        raise RuntimeError(f"Jira returned HTTP {err.code}: {detail}") from err

    key = body["key"]
    return key, f"{base_url}/browse/{key}"


def _notify(ticket, issue_key, issue_url):
    """Publish the ticket details to SNS (delivered by email to subscribers)."""
    message = "\n".join(
        [
            "A new IT service desk ticket needs human attention.",
            "",
            f"Ticket:    {issue_key}",
            f"Link:      {issue_url}",
            f"Priority:  {ticket['priority']}",
            f"Summary:   {ticket['summary']}",
            f"Requester: {ticket['requester_email'] or 'not provided'}",
            "",
            "Description:",
            ticket["description"],
            "",
            f"Steps already tried: {ticket['steps_tried'] or 'none recorded'}",
        ]
    )
    _sns.publish(
        TopicArn=os.environ["SNS_TOPIC_ARN"],
        # SNS email subjects must be single-line ASCII and <= 100 chars.
        Subject=f"[{issue_key}] {ticket['summary']}".replace("\n", " ")[:100],
        Message=message,
    )


def lambda_handler(event, context):
    logger.info("Received event: %s", json.dumps(event, default=str))

    try:
        ticket = _parse_event(event)
    except (ValueError, json.JSONDecodeError) as err:
        return {"status": "error", "message": f"Invalid input: {err}"}

    # Dry-run mode (used by evals/): skip Jira and SNS so tests create no real
    # tickets or emails. The parsed ticket is echoed back for inspection.
    if os.environ.get("DRY_RUN", "false").lower() == "true":
        logger.info("DRY_RUN enabled - no Jira issue or SNS message created")
        return {
            "status": "success",
            "ticket_id": "DRYRUN-1",
            "ticket_url": "https://example.invalid/browse/DRYRUN-1",
            "notification_sent": False,
            "dry_run": True,
            "ticket": ticket,
        }

    # Let Jira failures propagate as an error so the agent knows no ticket exists.
    issue_key, issue_url = _create_jira_issue(ticket)
    logger.info("Created Jira issue %s", issue_key)

    result = {
        "status": "success",
        "ticket_id": issue_key,
        "ticket_url": issue_url,
        "notification_sent": True,
    }

    # The ticket already exists, so an SNS failure must not trigger a retry
    # (which would create a duplicate ticket). Report it instead.
    try:
        _notify(ticket, issue_key, issue_url)
    except Exception:
        logger.exception("Ticket %s created but SNS notification failed", issue_key)
        result["notification_sent"] = False

    return result
