# -----------------------------------------------------------------------------
# Input variables shared across all Terraform files in this folder.
# Override defaults with -var flags, a terraform.tfvars file, or TF_VAR_* env vars.
# -----------------------------------------------------------------------------

# ---- General ----------------------------------------------------------------

variable "aws_region" {
  description = "AWS region to deploy into. Must support Amazon Bedrock Knowledge Bases and S3 Vectors."
  type        = string
  default     = "us-east-1"
}

# ---- S3 document bucket -----------------------------------------------------

variable "bucket_name" {
  description = "Name of the S3 bucket that stores the IT helpdesk documents. S3 bucket names are globally unique, so change this if the name is taken."
  type        = string
  default     = "it-helpdesk-resources"
}

# ---- SNS notifications ------------------------------------------------------

variable "sns_topic_name" {
  description = "Name of the SNS topic that notifies the support team about new tickets."
  type        = string
  default     = "it-helpdesk-ticket-notifications"
}

variable "notification_emails" {
  description = "Email addresses subscribed to ticket notifications. Each must confirm the subscription email from AWS."
  type        = list(string)
  default     = []
}

# ---- Ticket Lambda / Jira ---------------------------------------------------

variable "lambda_function_name" {
  description = "Name of the Lambda function that creates Jira tickets."
  type        = string
  default     = "it-helpdesk-create-ticket"
}

variable "jira_base_url" {
  description = "Jira Cloud base URL, e.g. https://your-company.atlassian.net"
  type        = string
}

variable "jira_project_key" {
  description = "Key of the Jira project where tickets are created, e.g. ITSD."
  type        = string
}

variable "jira_issue_type" {
  description = "Jira issue type for new tickets. Must exist in the project."
  type        = string
  default     = "Task"
}

variable "ticket_dry_run" {
  description = "When true, the create-ticket Lambda skips Jira and SNS and returns a fake ticket. Set it while running the evals (evals/) so tests create no real tickets or emails; keep false in normal use."
  type        = bool
  default     = false
}

variable "jira_email" {
  description = "Email of the Jira user that owns the API token."
  type        = string
  sensitive   = true
}

variable "jira_api_token" {
  description = "Jira API token (https://id.atlassian.com/manage-profile/security/api-tokens)."
  type        = string
  sensitive   = true
}

variable "jira_secret_name" {
  description = "Name of the Secrets Manager secret that stores the Jira credentials."
  type        = string
  default     = "it-helpdesk/jira-credentials"
}

# ---- AgentCore Gateway ------------------------------------------------------

variable "gateway_name" {
  description = "Name of the AgentCore Gateway (letters, numbers and hyphens)."
  type        = string
  default     = "it-helpdesk-gateway"
}

variable "kb_retrieve_lambda_name" {
  description = "Name of the Lambda function that searches the knowledge base for the gateway."
  type        = string
  default     = "it-helpdesk-kb-retrieve"
}

variable "cognito_user_pool_name" {
  description = "Name of the Cognito user pool that issues JWTs for the gateway."
  type        = string
  default     = "it-helpdesk-gateway-pool"
}

variable "cognito_domain_prefix" {
  description = "Prefix for the Cognito hosted domain (the AWS account ID is appended to keep it globally unique). Lowercase letters, numbers and hyphens."
  type        = string
  default     = "it-helpdesk"
}

# ---- AgentCore Harness ------------------------------------------------------

variable "harness_name" {
  description = "Name of the AgentCore harness (1-40 chars, starts with a letter, alphanumerics and underscores only)."
  type        = string
  default     = "it_helpdesk_harness"
}

variable "harness_model_id" {
  description = "Amazon Bedrock model ID used by the harness. Must be enabled in your account/region. Use a cross-region inference profile ID (e.g. us.amazon.nova-pro-v1:0) if the model isn't available on-demand in your region."
  type        = string
  default     = "amazon.nova-pro-v1:0"
}

variable "model_temperature" {
  description = "Sampling temperature (low = more deterministic)."
  type        = number
  default     = 0.1
}

variable "model_top_p" {
  description = "Top-p (nucleus) sampling value."
  type        = number
  default     = 0.1
}

variable "model_max_tokens" {
  description = "Maximum number of tokens the model may generate."
  type        = number
  default     = 2000
}

variable "memory_name" {
  description = "Name of the AgentCore short-term memory (letters, numbers and underscores)."
  type        = string
  default     = "it_helpdesk_short_term_memory"
}

variable "memory_expiry_days" {
  description = "Days before short-term memory events expire (AgentCore allows 7-365)."
  type        = number
  default     = 7
}

# ---- Agent entry-point Lambda -----------------------------------------------

variable "agent_invoker_lambda_name" {
  description = "Name of the Lambda function that invokes the agent (called by the Streamlit UI)."
  type        = string
  default     = "it-helpdesk-agent-invoker"
}

variable "agent_invoker_timeout" {
  description = "Timeout in seconds for the agent entry-point Lambda (max 900)."
  type        = number
  default     = 300
}

# ---- Bedrock knowledge base -------------------------------------------------

variable "kb_name" {
  description = "Name of the Amazon Bedrock knowledge base (also used as a prefix for its IAM role)."
  type        = string
  default     = "it-helpdesk-kb"
}

variable "kb_docs_prefix" {
  description = "S3 key prefix (folder) in the document bucket that the knowledge base ingests. Must end with '/'."
  type        = string
  default     = "KBDocs/"
}

variable "kb_vector_bucket_name" {
  description = "Name of the S3 vector bucket that stores the knowledge base embeddings."
  type        = string
  default     = "it-helpdesk-kb-vectors"
}

variable "kb_vector_index_name" {
  description = "Name of the vector index inside the S3 vector bucket."
  type        = string
  default     = "it-helpdesk-kb-index"
}

variable "embedding_model_id" {
  description = "Bedrock embedding model used to convert documents into vectors. The model must be enabled in your account/region."
  type        = string
  default     = "amazon.titan-embed-text-v2:0"
}

variable "embedding_dimensions" {
  description = "Size of the embedding vectors. Titan Text Embeddings v2 supports 256, 512 or 1024. The vector index must use the same value."
  type        = number
  default     = 1024
}
