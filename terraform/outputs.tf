# -----------------------------------------------------------------------------
# Values printed after `terraform apply`, useful for other tools and scripts.
# -----------------------------------------------------------------------------

# ---- S3 ---------------------------------------------------------------------

output "bucket_name" {
  description = "Name of the S3 document bucket."
  value       = aws_s3_bucket.helpdesk.id
}

output "troubleshooting_guide_uri" {
  description = "S3 URI of the uploaded troubleshooting guide."
  value       = "s3://${aws_s3_bucket.helpdesk.id}/${aws_s3_object.troubleshooting_guide.key}"
}

# ---- SNS ----------------------------------------------------------------------

output "sns_topic_arn" {
  description = "ARN of the ticket notification SNS topic (set as SNS_TOPIC_ARN on the Lambda)."
  value       = aws_sns_topic.ticket_notifications.arn
}

output "sns_publish_policy_arn" {
  description = "ARN of the IAM policy granting sns:Publish; attach it to the ticket Lambda's role."
  value       = aws_iam_policy.sns_publish.arn
}

# ---- Ticket Lambda ----------------------------------------------------------

output "create_ticket_lambda_arn" {
  description = "ARN of the ticket Lambda (use as the agent tool / gateway target)."
  value       = aws_lambda_function.create_ticket.arn
}

output "create_ticket_lambda_name" {
  description = "Name of the ticket Lambda."
  value       = aws_lambda_function.create_ticket.function_name
}

# ---- AgentCore Gateway ------------------------------------------------------

output "gateway_url" {
  description = "MCP endpoint URL of the AgentCore Gateway. Clients must send a valid JWT as a Bearer token."
  value       = aws_bedrockagentcore_gateway.helpdesk.gateway_url
}

output "gateway_id" {
  description = "ID of the AgentCore Gateway."
  value       = aws_bedrockagentcore_gateway.helpdesk.gateway_id
}

output "gateway_arn" {
  description = "ARN of the AgentCore Gateway."
  value       = aws_bedrockagentcore_gateway.helpdesk.gateway_arn
}

# ---- Cognito (gateway authentication) ---------------------------------------

output "cognito_token_endpoint" {
  description = "OAuth 2.0 token endpoint used to obtain a JWT (client-credentials flow)."
  value       = "https://${aws_cognito_user_pool_domain.gateway.domain}.auth.${var.aws_region}.amazoncognito.com/oauth2/token"
}

output "cognito_client_id" {
  description = "Cognito app client ID used to request tokens."
  value       = aws_cognito_user_pool_client.gateway.id
}

output "cognito_client_secret" {
  description = "Cognito app client secret. Retrieve with: terraform output -raw cognito_client_secret"
  value       = aws_cognito_user_pool_client.gateway.client_secret
  sensitive   = true
}

output "cognito_scope" {
  description = "OAuth scope to request when fetching a token."
  value       = "${aws_cognito_resource_server.gateway.identifier}/${local.cognito_scope_name}"
}

# ---- AgentCore Harness ------------------------------------------------------

output "harness_id" {
  description = "ID of the AgentCore harness."
  value       = aws_bedrockagentcore_harness.helpdesk.harness_id
}

output "harness_arn" {
  description = "ARN of the AgentCore harness (use it to invoke the agent)."
  value       = aws_bedrockagentcore_harness.helpdesk.arn
}

output "memory_id" {
  description = "ID of the short-term memory."
  value       = aws_bedrockagentcore_memory.short_term.id
}

# ---- Agent entry-point Lambda -----------------------------------------------

output "agent_invoker_lambda_name" {
  description = "Name of the Lambda the Streamlit app should invoke to talk to the agent."
  value       = aws_lambda_function.agent_invoker.function_name
}

output "agent_invoker_lambda_arn" {
  description = "ARN of the agent entry-point Lambda."
  value       = aws_lambda_function.agent_invoker.arn
}

# ---- Bedrock knowledge base -------------------------------------------------

output "knowledge_base_id" {
  description = "ID of the Bedrock knowledge base (needed to query it or attach it to an agent)."
  value       = aws_bedrockagent_knowledge_base.helpdesk.id
}

output "knowledge_base_arn" {
  description = "ARN of the Bedrock knowledge base."
  value       = aws_bedrockagent_knowledge_base.helpdesk.arn
}

output "data_source_id" {
  description = "ID of the S3 data source. Use it to start an ingestion (sync) job."
  value       = aws_bedrockagent_data_source.helpdesk_s3.data_source_id
}
