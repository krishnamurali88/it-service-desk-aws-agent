# -----------------------------------------------------------------------------
# "agent_invoker" Lambda: entry point to the IT service desk agent.
# Source code: ../lambdas/agent_invoker/lambda_function.py
#
# The Streamlit UI invokes this function (e.g. boto3 lambda.invoke). It calls
# the AgentCore harness (harness.tf) and returns the agent's final answer.
# -----------------------------------------------------------------------------

data "archive_file" "agent_invoker" {
  type        = "zip"
  source_dir  = "${path.module}/../lambdas/agent_invoker"
  output_path = "${path.module}/build/agent_invoker.zip"
  excludes    = ["__pycache__", "*.pyc"]
}

resource "aws_iam_role" "agent_invoker" {
  name = "${var.agent_invoker_lambda_name}-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "agent_invoker_logs" {
  role       = aws_iam_role.agent_invoker.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# Invoke only this harness.
resource "aws_iam_role_policy" "agent_invoker_harness" {
  name = "invoke-harness"
  role = aws_iam_role.agent_invoker.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["bedrock-agentcore:InvokeHarness"]
      Resource = [aws_bedrockagentcore_harness.helpdesk.arn, "${aws_bedrockagentcore_harness.helpdesk.arn}/*"]
    }]
  })
}

resource "aws_cloudwatch_log_group" "agent_invoker" {
  name              = "/aws/lambda/${var.agent_invoker_lambda_name}"
  retention_in_days = 14
}

resource "aws_lambda_function" "agent_invoker" {
  function_name = var.agent_invoker_lambda_name
  description   = "Entry point for the IT service desk agent: invokes the AgentCore harness and returns its answer"
  role          = aws_iam_role.agent_invoker.arn
  runtime       = "python3.12"
  handler       = "lambda_function.lambda_handler"
  timeout       = var.agent_invoker_timeout # the agent may call several tools per request
  memory_size   = 256

  filename         = data.archive_file.agent_invoker.output_path
  source_code_hash = data.archive_file.agent_invoker.output_base64sha256

  environment {
    variables = {
      HARNESS_ARN = aws_bedrockagentcore_harness.helpdesk.arn
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.agent_invoker,
    aws_iam_role_policy_attachment.agent_invoker_logs,
    aws_iam_role_policy.agent_invoker_harness,
  ]
}
