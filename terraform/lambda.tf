# -----------------------------------------------------------------------------
# "create_ticket" Lambda: creates a Jira ticket and notifies the SNS topic.
# Source code: ../lambdas/create_ticket/lambda_function.py
#
# This file packages the code, creates the Jira credentials secret, the IAM
# role and the Lambda function. The SNS topic and publish policy come from
# sns.tf.
#
# Jira credentials are passed in via sensitive variables, e.g.:
#   export TF_VAR_jira_email="you@company.com"
#   export TF_VAR_jira_api_token="<token>"
# NOTE: they are stored in the Terraform state, so keep the state private
# (use an encrypted remote backend for anything beyond experiments).
# -----------------------------------------------------------------------------

# ---- Package the Lambda source into a zip -----------------------------------

data "archive_file" "create_ticket" {
  type        = "zip"
  source_dir  = "${path.module}/../lambdas/create_ticket"
  output_path = "${path.module}/build/create_ticket.zip"
  excludes    = ["__pycache__", "*.pyc"]
}

# ---- Jira credentials (Secrets Manager) --------------------------------------

resource "aws_secretsmanager_secret" "jira" {
  name                    = var.jira_secret_name
  description             = "Jira Cloud credentials used by the IT helpdesk ticket Lambda"
  recovery_window_in_days = 0 # delete immediately on destroy; raise for production
}

resource "aws_secretsmanager_secret_version" "jira" {
  secret_id = aws_secretsmanager_secret.jira.id
  secret_string = jsonencode({
    email     = var.jira_email
    api_token = var.jira_api_token
  })
}

# ---- IAM role for the Lambda -------------------------------------------------

resource "aws_iam_role" "create_ticket" {
  name = "${var.lambda_function_name}-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

# CloudWatch Logs access.
resource "aws_iam_role_policy_attachment" "create_ticket_logs" {
  role       = aws_iam_role.create_ticket.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# Publish to the notification topic (policy defined in sns.tf).
resource "aws_iam_role_policy_attachment" "create_ticket_sns" {
  role       = aws_iam_role.create_ticket.name
  policy_arn = aws_iam_policy.sns_publish.arn
}

# Read only the Jira secret.
resource "aws_iam_role_policy" "create_ticket_secret" {
  name = "read-jira-secret"
  role = aws_iam_role.create_ticket.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = aws_secretsmanager_secret.jira.arn
    }]
  })
}

# ---- Lambda function ---------------------------------------------------------

resource "aws_cloudwatch_log_group" "create_ticket" {
  name              = "/aws/lambda/${var.lambda_function_name}"
  retention_in_days = 14
}

resource "aws_lambda_function" "create_ticket" {
  function_name = var.lambda_function_name
  description   = "Creates a Jira ticket from the IT service desk agent output and notifies the support team via SNS"
  role          = aws_iam_role.create_ticket.arn
  runtime       = "python3.12"
  handler       = "lambda_function.lambda_handler"
  timeout       = 30
  memory_size   = 128

  filename         = data.archive_file.create_ticket.output_path
  source_code_hash = data.archive_file.create_ticket.output_base64sha256

  environment {
    variables = {
      JIRA_BASE_URL    = var.jira_base_url
      JIRA_PROJECT_KEY = var.jira_project_key
      JIRA_ISSUE_TYPE  = var.jira_issue_type
      JIRA_SECRET_ARN  = aws_secretsmanager_secret.jira.arn
      SNS_TOPIC_ARN    = aws_sns_topic.ticket_notifications.arn
      DRY_RUN          = tostring(var.ticket_dry_run)
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.create_ticket,
    aws_iam_role_policy_attachment.create_ticket_logs,
    aws_iam_role_policy_attachment.create_ticket_sns,
    aws_secretsmanager_secret_version.jira,
  ]
}
