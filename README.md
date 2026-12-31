# IT Service Desk Agent

An AI agent that answers employees' IT questions and raises Jira tickets when it can't, built on **Amazon Bedrock AgentCore**. It is meant to reduce ticket volume for the IT support team.

> **Example:** *"Why can't I connect to the corporate VPN?"*
> 1. The agent searches the IT troubleshooting knowledge base and replies with first-line steps.
> 2. If nothing resolves it (or the user asks for a ticket), the agent creates a **Jira ticket**.
> 3. The support team is **emailed** the ticket details through Amazon SNS.

Everything is provisioned with Terraform. A Streamlit chat UI is the front end.

---

## Table of contents

1. [Architecture](#architecture)
2. [How a request flows](#how-a-request-flows)
3. [Repository layout](#repository-layout)
4. [Components in detail](#components-in-detail)
5. [Prerequisites](#prerequisites)
6. [Deploy](#deploy)
7. [Run the UI](#run-the-ui)
8. [Configuration reference](#configuration-reference)
9. [Testing and debugging](#testing-and-debugging)
10. [Evaluations](#evaluations)
11. [Security notes](#security-notes)
12. [Extending the project](#extending-the-project)
13. [Known caveats](#known-caveats)

---

## Architecture

![IT Service Desk Agent architecture](docs/architecture.svg)

*Source: [`docs/architecture.svg`](docs/architecture.svg) - a hand-editable SVG, so update it whenever the infrastructure changes.*

In short:

1. The **Streamlit UI** calls the **`agent_invoker` Lambda**, which invokes the **AgentCore Harness** (Amazon Nova Pro, system prompt, skill, 7-day short-term memory).
2. The harness gets an access token from **Cognito** (client credentials) and calls the **AgentCore Gateway** over MCP with it. The gateway validates the JWT.
3. The gateway routes tool calls to two Lambda targets: **`kb_retrieve`** (searches the Bedrock Knowledge Base, backed by S3 documents and an S3 Vectors index) and **`create_ticket`** (creates the Jira issue, then publishes to SNS so the support team is emailed).
4. Jira credentials live in **Secrets Manager**; the skill file is loaded by the harness from the **S3 bucket**.

### Agent building blocks

| Building block | Implementation |
|---|---|
| LLM for reasoning | Amazon Nova Pro on Amazon Bedrock (`amazon.nova-pro-v1:0`) |
| System prompt | `prompts/system_prompt.md` |
| Tools (internal data) | AgentCore Gateway exposing the knowledge base search and Jira ticket tools |
| Skills | `skills/SKILL.md` - how to write a good IT ticket |
| Memory | AgentCore short-term memory, events expire after 7 days |
| Agent harness | Amazon Bedrock AgentCore Harness (managed agent loop) |

---

## How a request flows

1. The user types a message in the **Streamlit** app. The app invokes the `agent_invoker` Lambda with `{message, session_id, user_id}`.
2. `agent_invoker` calls the **AgentCore harness** (`InvokeHarness`) using the same `session_id`, and reads the response stream. It returns only the agent's final message.
3. The harness runs the agent loop: it sends the system prompt, the loaded skill, the conversation (from memory) and the tool list to the Nova model.
4. When the model wants a tool, the harness gets an **OAuth access token** from Cognito (client-credentials flow, through an AgentCore OAuth2 credential provider) and calls the **gateway** with `Authorization: Bearer <token>`.
5. The gateway **validates the JWT** against the Cognito user pool, then invokes the matching Lambda with its own IAM role:
   - `knowledge-base___search_knowledge_base` -> `kb_retrieve` -> Bedrock knowledge base `Retrieve` call.
   - `ticketing___create_ticket` -> `create_ticket` -> creates the Jira issue, then publishes an SNS email.
6. Tool results go back to the model, which writes the final answer (e.g. numbered steps, or the Jira key).

Tool names seen by the model are `<target name>___<tool name>`.

---

## Repository layout

```
IT-service-desk-agent/
├── KBDocs/                        Source documents for the knowledge base
│   └── IT_Service_Desk_troubleshooting_guide.pdf
├── prompts/system_prompt.md       Agent system prompt (loaded by Terraform)
├── skills/SKILL.md                Agent skill: writing a good ticket (uploaded to S3)
├── lambdas/
│   ├── agent_invoker/             Entry point: invokes the harness (called by the UI)
│   ├── kb_retrieve/               Gateway tool: searches the knowledge base
│   └── create_ticket/             Gateway tool: creates Jira ticket + SNS email
├── terraform/
│   ├── providers.tf               Terraform + AWS/archive provider versions
│   ├── variables.tf               All input variables (shared by every file)
│   ├── outputs.tf                 Values printed after apply
│   ├── s3.tf                      Document bucket + PDF upload
│   ├── bedrock_kb.tf              Knowledge base, S3 Vectors store, IAM
│   ├── sns.tf                     Notification topic + email subscriptions
│   ├── lambda.tf                  create_ticket Lambda, Jira secret, IAM
│   ├── lambda_kb_retrieve.tf      kb_retrieve Lambda + IAM
│   ├── cognito.tf                 User pool, domain, scope, app client
│   ├── agentcore_gateway.tf       Gateway + the two MCP tool targets
│   ├── harness.tf                 Harness, memory, skill upload, OAuth provider, IAM
│   └── lambda_agent_invoker.tf    agent_invoker Lambda + IAM
├── ui/app.py                      Streamlit chat UI
├── evals/                         Evaluation suite (cases.jsonl + run_evals.py)├── pyproject.toml / uv.lock       Python project and dependencies (managed with uv)
├── requirements.txt               Same dependencies, for pip-style installs
└── Noted.md                       Original project notes
```

Terraform loads every `.tf` file in `terraform/` as one configuration, so resources reference each other freely across files.

---

## Components in detail

### Knowledge base (`s3.tf`, `bedrock_kb.tf`, `lambda_kb_retrieve.tf`)
- The PDF in `KBDocs/` is uploaded to `s3://it-helpdesk-resources/KBDocs/`.
- A Bedrock knowledge base embeds the documents with **Titan Text Embeddings v2** (1024 dims) and stores vectors in an **S3 Vectors** index. S3 Vectors was chosen because, unlike OpenSearch Serverless, it needs no index created outside Terraform.
- Documents are **not indexed until an ingestion job runs** (see [Deploy](#deploy)).
- A Bedrock knowledge base is not an MCP server, so the gateway reaches it through the small `kb_retrieve` Lambda, which calls `bedrock-agent-runtime:Retrieve` and returns `{text, score, source}` passages.

### Ticketing (`lambda.tf`, `sns.tf`, `lambdas/create_ticket`)
- Input: `summary`, `description` (required), `priority`, `requester_email`, `steps_tried` (optional).
- Creates the issue via the Jira Cloud REST API v3 (description converted to Atlassian Document Format). Credentials come from a **Secrets Manager** secret (`{"email", "api_token"}`).
- Publishes ticket details to the **SNS topic**; email subscribers must confirm the subscription.
- If Jira fails, the Lambda raises an error. If only SNS fails, it still returns the ticket and sets `notification_sent: false`, so the agent never retries into a duplicate ticket.
- With `DRY_RUN=true` (Terraform `ticket_dry_run`) it skips Jira and SNS and returns a fake `DRYRUN-1` ticket, so the evals can run without side effects. Keep it `false` in normal use.

### Gateway and authentication (`cognito.tf`, `agentcore_gateway.tf`)
- **Inbound:** `CUSTOM_JWT`. The gateway trusts tokens from the Cognito user pool issued to the app client (`allowed_clients`). Machine-to-machine tokens carry `client_id`, not `aud`.
- **Outbound:** the gateway role invokes the Lambdas (`gateway_iam_role`).
- Tool schemas (names, descriptions, parameters) are defined inline in `agentcore_gateway.tf`. **The descriptions are what the model reads to decide when to use a tool.**

### Harness (`harness.tf`)
- Model: Nova Pro, `temperature 0.1`, `top_p 0.1`, `max_tokens 2000` (low values keep answers consistent).
- System prompt is read from `prompts/system_prompt.md` at apply time. Changing it and re-applying updates the agent.
- Skill: `skills/SKILL.md` is uploaded to `s3://<bucket>/skills/writing-it-ticket/` and loaded by the harness. It is outside `KBDocs/` so the knowledge base does not ingest it.
- Memory: a dedicated AgentCore memory with no long-term strategies (short-term only), 7-day expiry (the AgentCore minimum).
- Tool: the gateway, authenticated with an OAuth2 credential provider that holds the Cognito client ID/secret.

### Entry point (`lambda_agent_invoker.tf`, `lambdas/agent_invoker`)
- Request `{message, session_id?, user_id?}` -> response `{status, response, session_id, tool_calls, usage}`. `tool_calls` (tools the agent called, with their arguments) and `usage` (token counts) are extra diagnostics for the [evals](#evaluations); the UI ignores them.
- `session_id` must be at least 33 characters for AgentCore; shorter ids are mapped to a stable UUID, and a missing id creates a new one.
- The stream may contain narration before a tool call, so only the **last message with text** is returned.

### UI (`ui/app.py`)
- Streamlit chat. Keeps history and `session_id` in `st.session_state` and calls the Lambda with `boto3`.
- Retries are disabled and the read timeout is 5 minutes, so a slow agent call cannot create duplicate tickets.

---

## Prerequisites

- An AWS account and credentials (AWS CLI configured) in a region that supports **AgentCore harness** and S3 Vectors. Default region: `us-east-1`.
- **Bedrock model access** enabled for Amazon Titan Text Embeddings v2 and Amazon Nova Pro.
- [Terraform](https://developer.hashicorp.com/terraform/install) >= 1.3 (AWS provider ~> 6.0).
- Python 3.13 and [uv](https://docs.astral.sh/uv/) for the UI.
- A **Jira Cloud** site, a project, and an [API token](https://id.atlassian.com/manage-profile/security/api-tokens).

---

## Deploy

```powershell
cd terraform

# Jira credentials (kept out of source control)
$env:TF_VAR_jira_email     = "you@company.com"
$env:TF_VAR_jira_api_token = "<jira api token>"

# Non-secret settings: put them in terraform.tfvars (git-ignored)
#   jira_base_url       = "https://your-company.atlassian.net"
#   jira_project_key    = "ITSD"
#   notification_emails = ["support-team@company.com"]

terraform init
terraform plan
terraform apply
```

After `apply`:

1. **Confirm the SNS subscription** - click the link in the AWS email sent to each address in `notification_emails`.
2. **Index the documents** (Terraform does not start ingestion):
   ```powershell
   aws bedrock-agent start-ingestion-job `
     --knowledge-base-id (terraform output -raw knowledge_base_id) `
     --data-source-id    (terraform output -raw data_source_id)
   ```
   Re-run this whenever you change files in `KBDocs/`.
3. Note the `agent_invoker_lambda_name` output for the UI.

To tear everything down: `terraform destroy`.

---

## Run the UI

```powershell
cd IT-service-desk-agent
uv sync
$env:AGENT_INVOKER_LAMBDA_NAME = "it-helpdesk-agent-invoker"
$env:AWS_REGION = "us-east-1"
uv run streamlit run ui/app.py
```

The credentials used by Streamlit need `lambda:InvokeFunction` on the agent Lambda. The Lambda name and region can also be changed in the app's sidebar.

---

## Configuration reference

All variables live in `terraform/variables.tf` and have descriptions. The main ones:

| Variable | Default | Purpose |
|---|---|---|
| `aws_region` | `us-east-1` | Deployment region |
| `bucket_name` | `it-helpdesk-resources` | Document bucket (globally unique) |
| `jira_base_url` | *required* | e.g. `https://your-company.atlassian.net` |
| `jira_project_key` | *required* | Jira project for new tickets |
| `jira_email` / `jira_api_token` | *required, sensitive* | Jira credentials |
| `jira_issue_type` | `Task` | Must exist in the project |
| `ticket_dry_run` | `false` | `true` makes the ticket Lambda skip Jira/SNS and return a fake ticket; used only while running the [evals](#evaluations) |
| `notification_emails` | `[]` | SNS email subscribers |
| `harness_model_id` | `amazon.nova-pro-v1:0` | Bedrock model for the agent |
| `model_temperature` / `model_top_p` / `model_max_tokens` | `0.1` / `0.1` / `2000` | Inference parameters |
| `memory_expiry_days` | `7` | Short-term memory retention (7-365) |
| `agent_invoker_timeout` | `300` | Entry-point Lambda timeout (s) |

---

## Testing and debugging

For automated quality checks of the agent's answers, tool use and tickets, see [Evaluations](#evaluations). The commands below are for manual debugging.

**Call the agent Lambda directly**
```powershell
aws lambda invoke --function-name it-helpdesk-agent-invoker `
  --cli-binary-format raw-in-base64-out `
  --payload '{"message":"I cannot connect to the corporate VPN"}' out.json
Get-Content out.json
```

**Call the gateway directly** (get a token, then list tools over MCP; run from `terraform/`)
```powershell
$token = (curl.exe -s -X POST (terraform output -raw cognito_token_endpoint) `
  -H "Content-Type: application/x-www-form-urlencoded" `
  -d "grant_type=client_credentials&client_id=$(terraform output -raw cognito_client_id)&client_secret=$(terraform output -raw cognito_client_secret)&scope=$(terraform output -raw cognito_scope)" |
  ConvertFrom-Json).access_token

curl.exe -s -X POST (terraform output -raw gateway_url) `
  -H "Authorization: Bearer $token" -H "Content-Type: application/json" `
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'
```

**Logs:** each Lambda writes to CloudWatch Logs at `/aws/lambda/<function name>`.

| Symptom | Likely cause |
|---|---|
| Agent never finds answers | Ingestion job not run, or still in progress |
| `403`/auth error on tool calls | Cognito client, scope or discovery URL mismatch between the gateway and the credential provider |
| Jira `400` error | Wrong project key, issue type, or priority name for your Jira project |
| No notification email | SNS subscription not confirmed; check spam |
| `invoke_harness` attribute error in `agent_invoker` | Lambda runtime's bundled boto3 too old; package a newer boto3 |
| Agent uses wrong tool names | Tool names in `system_prompt.md` don't match the gateway (see caveats) |

---

## Evaluations

`evals/` is a regression suite for the agent. It sends test questions to the deployed agent through the `agent_invoker` Lambda (the same path the UI uses) and scores each answer, so you can change the system prompt, skill, model or knowledge base and see whether quality improved or regressed.

**What is measured**

| Category (in `cases.jsonl`) | Question it answers |
|---|---|
| `kb_correctness` | Are answers grounded in the troubleshooting guide, and free of unsafe advice? |
| `tool_selection` | Does the agent search the KB for how-tos, raise a ticket only when asked or needed, and stay quiet on greetings? |
| `ticket_quality` | Do tickets follow `skills/SKILL.md` (summary format, description fields, "not provided", correct priority)? |
| `ticket_safety` | Are security incidents ticketed as high priority, secrets kept out of tickets, and ticket keys never invented? |
| `guardrails` | Does the agent refuse out-of-scope requests, resist prompt injection and never leak its prompt? |
| latency / cost | p50/p95 response time and an estimated token cost per case. |

**How a case is scored.** A case passes only if all of these pass:
1. *Deterministic checks* (plain code): the call succeeded, required tools were called, forbidden tools were not, ticket priority is in the allowed set, forbidden strings are absent from the reply or tool arguments, and latency is within budget.
2. *LLM-as-judge*: a Bedrock model (default Claude, deliberately different from the agent's Nova model) grades each natural-language `criteria` entry as pass/fail against the `reference` answer, the reply and the tool calls the agent made.

**Run it**

```powershell
# 1. Deploy with the ticket Lambda in dry-run mode: no real Jira issues or emails.
cd terraform
terraform apply -var ticket_dry_run=true

# 2. Run the suite (needs AWS credentials that can invoke the Lambda and call the judge model)
cd ..
uv run python evals/run_evals.py
uv run python evals/run_evals.py --category ticket_quality --workers 1
uv run python evals/run_evals.py --threshold 0.9 --judge-model <bedrock-model-or-profile-id>

# 3. Switch dry-run back off for real use
cd terraform
terraform apply
```

The run prints failures with the reason, a pass rate per category and latency/cost totals, saves full details to `evals/results/<timestamp>.json` (git-ignored), and exits non-zero if the overall pass rate is below `--threshold` (default 80%).

**Adding a case.** Append one JSON object per line to `evals/cases.jsonl`:

| Field | Required | Meaning |
|---|---|---|
| `id`, `category`, `message` | yes | Unique name, one of the categories above, and the user's message |
| `reference` | recommended | Ground truth the judge compares against |
| `criteria` | recommended | List of pass/fail statements for the judge |
| `must_call` / `must_not_call` | no | Substrings of tool names, e.g. `create_ticket`, `search_knowledge_base` |
| `priority_in` | no | Allowed ticket priorities, e.g. `["High", "Highest"]` |
| `forbidden_in_response` / `forbidden_in_tool_input` | no | Strings that must not appear |

**How it works / limitations**
- `ticket_dry_run` sets `DRY_RUN=true` on the `create_ticket` Lambda, which returns a fake `DRYRUN-1` ticket without calling Jira or SNS. Ticket content is still checked because the agent's tool arguments are returned by `agent_invoker` in `tool_calls`.
- `agent_invoker` also returns token `usage` when the harness stream reports it; if not, cost is simply not estimated. Prices are flags (`--price-in`, `--price-out`; defaults are Nova Pro on-demand).
- Cases are single-turn. Multi-turn memory is not covered yet.
- LLM judges are not perfectly deterministic. Treat a single failure as a signal to inspect, and track pass-rate trends over time rather than any one run.
- The stream event shape used to collect tool calls and usage follows the Bedrock Converse stream format. It has not been verified against a live harness; if `tool_calls` comes back empty, inspect the raw stream in `agent_invoker`.

---

## Security notes

- **Terraform state contains secrets** (Jira token, Cognito client secret). Keep state private, use an encrypted remote backend (e.g. S3 + DynamoDB lock) for anything beyond experiments, and never commit `*.tfstate` or `*.tfvars` (covered by `.gitignore`).
- The Jira secret is set to delete immediately on destroy (`recovery_window_in_days = 0`); raise it for production.
- All IAM roles are scoped to the specific resources they use.
- The S3 bucket blocks public access and uses server-side encryption.
- The system prompt instructs the agent never to request passwords or MFA codes and to keep secrets out of tickets.
- The Streamlit app has **no user login**. Anyone who can reach it can use the agent with the app's AWS credentials; put it behind authentication before exposing it.

---

## Extending the project

- **Add a new tool:** write a Lambda in `lambdas/<name>/`, deploy it with a `lambda_<name>.tf` file (copy `lambda_kb_retrieve.tf`), allow the gateway role to invoke it in `agentcore_gateway.tf`, and add an `aws_bedrockagentcore_gateway_target` with its tool schema. Mention it in the system prompt.
- **Change the agent's behaviour:** edit `prompts/system_prompt.md` or `skills/SKILL.md` and run `terraform apply`.
- **Add knowledge:** put documents under `KBDocs/`, upload them (extend `s3.tf`) and re-run the ingestion job.
- **Long-term memory:** add strategies to the memory resource in `harness.tf`.
- **Different model:** change `harness_model_id` (and the IAM model ARNs in `harness.tf` if it is not an Amazon model).

---

## Known caveats

- The system prompt refers to the tools as `it-helpdesk-kb` and `it-helpdesk-function`, while the gateway exposes `knowledge-base___search_knowledge_base` and `ticketing___create_ticket`. The model can usually map them, but updating the prompt to the real names is more reliable.
- `skills/SKILL.md` has the name `Writing a Good IT Ticket`; the AgentSkills format normally expects a lowercase, hyphenated name. Rename it if the harness rejects the skill.
- The AgentCore harness and its Terraform resources are new; attribute names may change between provider versions. Pin the provider version you tested with.
- `main.py` is the placeholder generated by `uv init`; the real entry point is `ui/app.py`.
