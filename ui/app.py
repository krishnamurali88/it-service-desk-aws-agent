"""
IT Service Desk Agent - Streamlit chat UI.

A simple chat box that sends each message to the `agent_invoker` Lambda
(see ../lambdas/agent_invoker), which calls the AgentCore harness and returns
the agent's answer.

Run locally (from the project root):
    streamlit run ui/app.py

Configuration (environment variables, optionally overridden in the sidebar):
    AGENT_INVOKER_LAMBDA_NAME  Lambda name/ARN (terraform output agent_invoker_lambda_name)
    AWS_REGION                 Region the Lambda is deployed in (default: us-east-1)

AWS credentials are read from the standard credential chain and must allow
lambda:InvokeFunction on the function.
"""

import json
import os
import uuid

import boto3
import streamlit as st
from botocore.config import Config

DEFAULT_LAMBDA_NAME = "it-helpdesk-agent-invoker"
WELCOME_MESSAGE = (
    "Hi! I'm the IT Service Desk Assistant. Tell me about your IT issue "
    "(VPN, Wi-Fi, password, email, printing...) and I'll help, or raise a ticket if needed."
)

st.set_page_config(page_title="IT Service Desk", page_icon="🛠️")


@st.cache_resource
def get_lambda_client(region: str):
    # The agent can take a while (several tool calls), so allow a long read
    # timeout. Retries are disabled so a slow call never creates duplicate tickets.
    config = Config(read_timeout=300, connect_timeout=10, retries={"max_attempts": 0})
    return boto3.client("lambda", region_name=region, config=config)


def ask_agent(function_name: str, region: str, message: str, session_id: str, user_id: str) -> dict:
    """Invoke the agent Lambda and return its parsed JSON response."""
    payload = {"message": message, "session_id": session_id}
    if user_id:
        payload["user_id"] = user_id

    response = get_lambda_client(region).invoke(
        FunctionName=function_name,
        Payload=json.dumps(payload).encode("utf-8"),
    )
    body = json.loads(response["Payload"].read())

    # An unhandled Lambda exception is reported via FunctionError.
    if response.get("FunctionError"):
        return {"status": "error", "message": body.get("errorMessage", "Lambda execution failed")}
    return body


def reset_chat():
    st.session_state.messages = [{"role": "assistant", "content": WELCOME_MESSAGE}]
    st.session_state.session_id = str(uuid.uuid4())


# ---- Session state ------------------------------------------------------------

if "messages" not in st.session_state:
    reset_chat()

# ---- Sidebar ------------------------------------------------------------------

with st.sidebar:
    st.header("Settings")
    function_name = st.text_input(
        "Agent Lambda name",
        value=os.environ.get("AGENT_INVOKER_LAMBDA_NAME", DEFAULT_LAMBDA_NAME),
    )
    region = st.text_input("AWS region", value=os.environ.get("AWS_REGION", "us-east-1"))
    user_id = st.text_input("Your email (optional)", help="Sent to the agent as the user ID.")
    st.caption(f"Session: `{st.session_state.session_id}`")
    if st.button("New conversation", use_container_width=True):
        reset_chat()
        st.rerun()

# ---- Chat ---------------------------------------------------------------------

st.title("🛠️ IT Service Desk")

for msg in st.session_state.messages:
    with st.chat_message(msg["role"]):
        st.markdown(msg["content"])

if prompt := st.chat_input("Describe your IT issue..."):
    st.session_state.messages.append({"role": "user", "content": prompt})
    with st.chat_message("user"):
        st.markdown(prompt)

    with st.chat_message("assistant"):
        with st.spinner("Thinking..."):
            try:
                result = ask_agent(
                    function_name, region, prompt, st.session_state.session_id, user_id.strip()
                )
            except Exception as err:
                result = {"status": "error", "message": str(err)}

        if result.get("status") == "success":
            answer = result.get("response") or "_The agent returned an empty response._"
            # Keep the server-side session so the agent's short-term memory continues.
            st.session_state.session_id = result.get("session_id", st.session_state.session_id)
        else:
            answer = f"⚠️ Sorry, something went wrong: {result.get('message', 'unknown error')}"
        st.markdown(answer)

    st.session_state.messages.append({"role": "assistant", "content": answer})
