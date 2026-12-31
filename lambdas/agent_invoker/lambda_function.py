"""
IT Service Desk - agent entry point Lambda.

Invokes the AgentCore harness (the IT service desk agent) and returns its
final answer. This is the function the Streamlit UI calls.

Request:
    {
      "message":    "Why can't I connect to the corporate VPN?",  # required
      "session_id": "any-stable-id-for-this-chat",                # optional
      "user_id":    "jane.doe@example.com"                        # optional
    }

Reuse the same "session_id" for every turn of a conversation so the agent
keeps its short-term memory. If it is omitted a new session is started and
the generated id is returned; send it back on the next turn.

Response:
    {
      "status":     "success",
      "response":   "<agent's final answer>",
      "session_id": "<session id to reuse>",
      "tool_calls": [{"name": "<target>___<tool>", "input": {...}}],  # for evals/
      "usage":      {"inputTokens": 0, "outputTokens": 0}             # for evals/
    }

Environment variables:
    HARNESS_ARN  ARN of the AgentCore harness (see terraform/harness.tf)

Note: invoke_harness is a recent API. If the boto3 bundled in the Lambda
runtime is too old to include it, package a newer boto3 with the function.
"""

import json
import logging
import os
import uuid

import boto3

logger = logging.getLogger()
logger.setLevel(logging.INFO)

# AgentCore requires runtime session IDs of at least 33 characters.
MIN_SESSION_ID_LENGTH = 33

_client = boto3.client("bedrock-agentcore")


def _parse_event(event):
    """Accept the payload directly, or wrapped in a JSON string under "body"."""
    if isinstance(event, str):
        event = json.loads(event)
    if "body" in event:
        body = event["body"]
        event = json.loads(body) if isinstance(body, str) else body

    message = (event.get("message") or "").strip()
    if not message:
        raise ValueError("'message' is required")

    session_id = (event.get("session_id") or "").strip()
    if not session_id:
        session_id = str(uuid.uuid4())
    elif len(session_id) < MIN_SESSION_ID_LENGTH:
        # Derive a stable, valid id so short client-side ids still map to one session.
        session_id = str(uuid.uuid5(uuid.NAMESPACE_URL, session_id))

    return message, session_id, (event.get("user_id") or "").strip()


def _read_stream(stream):
    """
    Return (final_answer, tool_calls) from the harness response stream.

    The agent may emit narration before calling a tool, so every message is
    collected separately and only the last one that contains text is returned
    as the answer.

    tool_calls lists every tool the agent invoked, as
    {"name": "<target>___<tool>", "input": {...}}. The UI ignores it; the
    evaluation suite (evals/) uses it to check tool selection and arguments.
    """
    messages = []
    current = []
    tool_calls = []
    tool_input = []
    usage = {}
    def finish_tool_call():
        # Tool arguments stream in as JSON fragments; join them once the block ends.
        if tool_calls and tool_calls[-1]["input"] is None:
            raw = "".join(tool_input)
            try:
                tool_calls[-1]["input"] = json.loads(raw) if raw else {}
            except json.JSONDecodeError:
                tool_calls[-1]["input"] = raw
        tool_input.clear()

    for event in stream:
        if "messageStart" in event:
            current = []
        elif "contentBlockStart" in event:
            tool_use = event["contentBlockStart"].get("start", {}).get("toolUse")
            if tool_use:
                tool_calls.append({"name": tool_use.get("name"), "input": None})
                tool_input.clear()
        elif "contentBlockDelta" in event:
            delta = event["contentBlockDelta"].get("delta", {})
            if delta.get("text"):
                current.append(delta["text"])
            tool_fragment = delta.get("toolUse", {}).get("input")
            if tool_fragment:
                tool_input.append(tool_fragment)
        elif "contentBlockStop" in event:
            finish_tool_call()
        elif "metadata" in event:
            # Token usage (Converse-style); summed across the agent loop's model calls.
            for key, value in event["metadata"].get("usage", {}).items():
                if isinstance(value, int):
                    usage[key] = usage.get(key, 0) + value
        elif "messageStop" in event:
            if current:
                messages.append("".join(current))
            current = []
        elif "runtimeClientError" in event:
            raise RuntimeError(event["runtimeClientError"].get("message", "Agent error"))

    if current:
        messages.append("".join(current))
    return (messages[-1] if messages else ""), tool_calls, usage


def lambda_handler(event, context):
    logger.info("Received event: %s", json.dumps(event, default=str))

    try:
        message, session_id, user_id = _parse_event(event)
    except (ValueError, json.JSONDecodeError) as err:
        return {"status": "error", "message": f"Invalid input: {err}"}

    params = {
        "harnessArn": os.environ["HARNESS_ARN"],
        "runtimeSessionId": session_id,
        "messages": [{"role": "user", "content": [{"text": message}]}],
    }
    if user_id:
        params["userId"] = user_id

    try:
        response = _client.invoke_harness(**params)
        answer, tool_calls, usage = _read_stream(response["stream"])
    except Exception as err:
        logger.exception("Harness invocation failed")
        return {"status": "error", "message": str(err), "session_id": session_id}

    return {
        "status": "success",
        "response": answer,
        "session_id": session_id,
        "tool_calls": tool_calls,
        "usage": usage,
    }
