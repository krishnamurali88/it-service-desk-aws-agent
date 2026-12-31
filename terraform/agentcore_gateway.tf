# -----------------------------------------------------------------------------
# Amazon Bedrock AgentCore Gateway
#
# A single MCP endpoint the IT service desk agent connects to. It exposes two
# tools, each backed by a Lambda function:
#
#   search_knowledge_base  -> kb_retrieve Lambda   (lambda_kb_retrieve.tf)
#   create_ticket          -> create_ticket Lambda (lambda.tf)
#
# Inbound authentication: callers must present a valid JWT issued by the
# Cognito user pool defined in cognito.tf. The gateway validates the token
# against the pool's OIDC discovery document.
#
# Outbound authentication: the gateway invokes the Lambdas with its own IAM role.
#
# Agents see tool names prefixed with the target name, e.g.
# "knowledge-base___search_knowledge_base".
# -----------------------------------------------------------------------------

# ---- IAM role assumed by the gateway -----------------------------------------

resource "aws_iam_role" "gateway" {
  name = "${var.gateway_name}-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "bedrock-agentcore.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
      }
    }]
  })
}

# The gateway may invoke only the two tool Lambdas.
resource "aws_iam_role_policy" "gateway_invoke_lambdas" {
  name = "invoke-tool-lambdas"
  role = aws_iam_role.gateway.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = ["lambda:InvokeFunction"]
      Resource = [
        aws_lambda_function.kb_retrieve.arn,
        aws_lambda_function.create_ticket.arn,
      ]
    }]
  })
}

# ---- Gateway (MCP, JWT inbound auth) -----------------------------------------

resource "aws_bedrockagentcore_gateway" "helpdesk" {
  name        = var.gateway_name
  description = "MCP gateway exposing IT helpdesk tools (knowledge base search and Jira ticket creation)"
  role_arn    = aws_iam_role.gateway.arn

  protocol_type   = "MCP"
  authorizer_type = "CUSTOM_JWT"

  authorizer_configuration {
    custom_jwt_authorizer {
      # Tokens must come from the Cognito user pool in cognito.tf and be issued
      # to its app client. (Client-credentials tokens carry client_id, not aud.)
      discovery_url   = "https://cognito-idp.${var.aws_region}.amazonaws.com/${aws_cognito_user_pool.gateway.id}/.well-known/openid-configuration"
      allowed_clients = [aws_cognito_user_pool_client.gateway.id]
    }
  }

  # The role policy must exist before targets are validated.
  depends_on = [aws_iam_role_policy.gateway_invoke_lambdas]
}

# ---- Target 1: knowledge base search -----------------------------------------

resource "aws_bedrockagentcore_gateway_target" "knowledge_base" {
  name               = "knowledge-base"
  gateway_identifier = aws_bedrockagentcore_gateway.helpdesk.gateway_id
  description        = "Searches the IT troubleshooting knowledge base"

  # The gateway calls the Lambda using its own IAM role.
  credential_provider_configuration {
    gateway_iam_role {}
  }

  target_configuration {
    mcp {
      lambda {
        lambda_arn = aws_lambda_function.kb_retrieve.arn

        tool_schema {
          inline_payload {
            name        = "search_knowledge_base"
            description = "Search the IT service desk troubleshooting knowledge base for resolution steps. Use this first for any user IT problem. If no relevant result is returned, create a ticket."

            input_schema {
              type = "object"

              property {
                name        = "query"
                type        = "string"
                description = "The user's IT problem described as a search query, e.g. 'cannot connect to corporate VPN'."
                required    = true
              }

              property {
                name        = "max_results"
                type        = "integer"
                description = "Maximum number of passages to return (1-10, default 5)."
              }
            }
          }
        }
      }
    }
  }
}

# ---- Target 2: Jira ticket + SNS notification --------------------------------

resource "aws_bedrockagentcore_gateway_target" "ticketing" {
  name               = "ticketing"
  gateway_identifier = aws_bedrockagentcore_gateway.helpdesk.gateway_id
  description        = "Creates a Jira ticket and emails the support team"

  credential_provider_configuration {
    gateway_iam_role {}
  }

  target_configuration {
    mcp {
      lambda {
        lambda_arn = aws_lambda_function.create_ticket.arn

        tool_schema {
          inline_payload {
            name        = "create_ticket"
            description = "Create a Jira ticket and notify the human support team by email. Use only when the knowledge base has no resolution for the user's problem."

            input_schema {
              type = "object"

              property {
                name        = "summary"
                type        = "string"
                description = "Short one-line title of the issue."
                required    = true
              }

              property {
                name        = "description"
                type        = "string"
                description = "Detailed description of the problem, including error messages and context."
                required    = true
              }

              property {
                name        = "priority"
                type        = "string"
                description = "One of Highest, High, Medium, Low, Lowest. Defaults to Medium."
              }

              property {
                name        = "requester_email"
                type        = "string"
                description = "Email address of the employee reporting the issue."
              }

              property {
                name        = "steps_tried"
                type        = "string"
                description = "Troubleshooting steps already attempted."
              }
            }
          }
        }
      }
    }
  }
}
