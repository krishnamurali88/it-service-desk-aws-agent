# -----------------------------------------------------------------------------
# "kb_retrieve" Lambda: searches the Bedrock knowledge base.
# Source code: ../lambdas/kb_retrieve/lambda_function.py
#
# A Bedrock knowledge base is not an MCP server, so the AgentCore Gateway
# reaches it through this small Lambda, exposed as an MCP tool (see
# agentcore_gateway.tf).
# -----------------------------------------------------------------------------

data "archive_file" "kb_retrieve" {
  type        = "zip"
  source_dir  = "${path.module}/../lambdas/kb_retrieve"
  output_path = "${path.module}/build/kb_retrieve.zip"
  excludes    = ["__pycache__", "*.pyc"]
}

resource "aws_iam_role" "kb_retrieve" {
  name = "${var.kb_retrieve_lambda_name}-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "kb_retrieve_logs" {
  role       = aws_iam_role.kb_retrieve.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# Query only this knowledge base.
resource "aws_iam_role_policy" "kb_retrieve_query" {
  name = "retrieve-from-knowledge-base"
  role = aws_iam_role.kb_retrieve.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["bedrock:Retrieve"]
      Resource = aws_bedrockagent_knowledge_base.helpdesk.arn
    }]
  })
}

resource "aws_cloudwatch_log_group" "kb_retrieve" {
  name              = "/aws/lambda/${var.kb_retrieve_lambda_name}"
  retention_in_days = 14
}

resource "aws_lambda_function" "kb_retrieve" {
  function_name = var.kb_retrieve_lambda_name
  description   = "Searches the IT helpdesk Bedrock knowledge base and returns relevant passages"
  role          = aws_iam_role.kb_retrieve.arn
  runtime       = "python3.12"
  handler       = "lambda_function.lambda_handler"
  timeout       = 30
  memory_size   = 128

  filename         = data.archive_file.kb_retrieve.output_path
  source_code_hash = data.archive_file.kb_retrieve.output_base64sha256

  environment {
    variables = {
      KNOWLEDGE_BASE_ID = aws_bedrockagent_knowledge_base.helpdesk.id
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.kb_retrieve,
    aws_iam_role_policy_attachment.kb_retrieve_logs,
  ]
}
