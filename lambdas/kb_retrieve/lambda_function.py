"""
IT Service Desk - "search knowledge base" tool Lambda.

Exposed to the agent through the AgentCore Gateway (MCP). It queries the
Amazon Bedrock knowledge base (the IT troubleshooting guide) and returns the
most relevant passages, so the agent can answer the user or decide that no
resolution exists and a Jira ticket must be raised.

Expected input (the LLM tool arguments):
    {
      "query":       "How do I fix VPN error 809?",   # required
      "max_results": 5                                 # optional, 1-10
    }

Environment variables:
    KNOWLEDGE_BASE_ID  ID of the Bedrock knowledge base (see terraform/bedrock_kb.tf)
"""

import json
import logging
import os

import boto3

logger = logging.getLogger()
logger.setLevel(logging.INFO)

DEFAULT_MAX_RESULTS = 5
MAX_ALLOWED_RESULTS = 10

_bedrock_agent_runtime = boto3.client("bedrock-agent-runtime")


def _parse_event(event):
    """Accept the tool arguments directly, or wrapped in "body" / "arguments"."""
    if isinstance(event, str):
        event = json.loads(event)
    for key in ("body", "arguments"):
        if key in event:
            wrapped = event[key]
            event = json.loads(wrapped) if isinstance(wrapped, str) else wrapped
            break

    query = (event.get("query") or "").strip()
    if not query:
        raise ValueError("'query' is required")

    try:
        max_results = int(event.get("max_results", DEFAULT_MAX_RESULTS))
    except (TypeError, ValueError):
        max_results = DEFAULT_MAX_RESULTS
    max_results = max(1, min(max_results, MAX_ALLOWED_RESULTS))

    return query, max_results


def lambda_handler(event, context):
    logger.info("Received event: %s", json.dumps(event, default=str))

    try:
        query, max_results = _parse_event(event)
    except (ValueError, json.JSONDecodeError) as err:
        return {"status": "error", "message": f"Invalid input: {err}"}

    response = _bedrock_agent_runtime.retrieve(
        knowledgeBaseId=os.environ["KNOWLEDGE_BASE_ID"],
        retrievalQuery={"text": query},
        retrievalConfiguration={
            "vectorSearchConfiguration": {"numberOfResults": max_results}
        },
    )

    results = [
        {
            "text": item["content"]["text"],
            "score": item.get("score"),
            "source": item.get("location", {}).get("s3Location", {}).get("uri"),
        }
        for item in response.get("retrievalResults", [])
    ]

    return {"status": "success", "result_count": len(results), "results": results}
