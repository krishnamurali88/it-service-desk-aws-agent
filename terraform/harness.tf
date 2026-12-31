# -----------------------------------------------------------------------------
# Amazon Bedrock AgentCore Harness: the IT Service Desk agent
#
# A harness is a managed agent loop that combines:
#   - Model      : an Amazon Nova model on Amazon Bedrock
#   - Prompt     : ../prompts/system_prompt.md
#   - Tools      : the AgentCore Gateway (knowledge base search + Jira ticket)
#   - Skills     : ../skills/SKILL.md ("how to write a good IT ticket")
#   - Memory     : short-term memory, events expire after 7 days
#
# The harness calls the gateway with an OAuth access token obtained from the
# Cognito app client (client-credentials flow) through an AgentCore OAuth2
# credential provider, because the gateway requires a JWT (see cognito.tf).
# -----------------------------------------------------------------------------

locals {
  skill_s3_prefix = "skills/writing-it-ticket"
}

# ---- Skill: upload SKILL.md so the harness can load it from S3 ---------------
# The prefix is outside var.kb_docs_prefix, so the knowledge base won't ingest it.

resource "aws_s3_object" "ticket_skill" {
  bucket       = aws_s3_bucket.helpdesk.id
  key          = "${local.skill_s3_prefix}/SKILL.md"
  source       = "${path.module}/../skills/SKILL.md"
  etag         = filemd5("${path.module}/../skills/SKILL.md")
  content_type = "text/markdown"
}

# ---- Short-term memory --------------------------------------------------------
# No long-term memory strategies are configured, so only raw conversation
# events are stored. They expire after var.memory_expiry_days (min 7 days).

resource "aws_bedrockagentcore_memory" "short_term" {
  name                  = var.memory_name
  description           = "Short-term conversation memory for the IT service desk agent"
  event_expiry_duration = var.memory_expiry_days
}

# ---- OAuth2 credential provider (harness -> Cognito -> gateway) ---------------

resource "aws_bedrockagentcore_oauth2_credential_provider" "gateway" {
  name                       = "${var.gateway_name}-cognito"
  credential_provider_vendor = "CustomOauth2"

  oauth2_provider_config {
    custom_oauth2_provider_config {
      client_id     = aws_cognito_user_pool_client.gateway.id
      client_secret = aws_cognito_user_pool_client.gateway.client_secret

      oauth_discovery {
        discovery_url = "https://cognito-idp.${var.aws_region}.amazonaws.com/${aws_cognito_user_pool.gateway.id}/.well-known/openid-configuration"
      }
    }
  }
}

# ---- IAM role assumed by the harness ------------------------------------------

resource "aws_iam_role" "harness" {
  name = "${var.harness_name}-role"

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

resource "aws_iam_role_policy" "harness" {
  name = "${var.harness_name}-policy"
  role = aws_iam_role.harness.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # Call the Amazon Nova model (directly or via a cross-region inference profile)
        Effect = "Allow"
        Action = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
        Resource = [
          "arn:aws:bedrock:*::foundation-model/amazon.*",
          "arn:aws:bedrock:*:${data.aws_caller_identity.current.account_id}:inference-profile/*amazon.*",
        ]
      },
      {
        # Read the skill definition from S3
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = "${aws_s3_bucket.helpdesk.arn}/${local.skill_s3_prefix}/*"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = aws_s3_bucket.helpdesk.arn
        Condition = {
          StringLike = { "s3:prefix" = ["${local.skill_s3_prefix}/*"] }
        }
      },
      {
        # Read and write short-term memory events
        Effect = "Allow"
        Action = [
          "bedrock-agentcore:CreateEvent",
          "bedrock-agentcore:GetEvent",
          "bedrock-agentcore:ListEvents",
          "bedrock-agentcore:ListSessions",
          "bedrock-agentcore:DeleteEvent"
        ]
        Resource = aws_bedrockagentcore_memory.short_term.arn
      },
      {
        # Call the gateway
        Effect   = "Allow"
        Action   = ["bedrock-agentcore:InvokeGateway"]
        Resource = aws_bedrockagentcore_gateway.helpdesk.gateway_arn
      },
      {
        # Exchange the workload identity for an OAuth token to call the gateway
        Effect = "Allow"
        Action = [
          "bedrock-agentcore:GetWorkloadAccessToken",
          "bedrock-agentcore:GetWorkloadAccessTokenForUserId",
          "bedrock-agentcore:GetResourceOauth2Token"
        ]
        Resource = [
          "arn:aws:bedrock-agentcore:${var.aws_region}:${data.aws_caller_identity.current.account_id}:workload-identity-directory/default",
          "arn:aws:bedrock-agentcore:${var.aws_region}:${data.aws_caller_identity.current.account_id}:workload-identity-directory/default/workload-identity/*",
          "arn:aws:bedrock-agentcore:${var.aws_region}:${data.aws_caller_identity.current.account_id}:token-vault/default",
          "arn:aws:bedrock-agentcore:${var.aws_region}:${data.aws_caller_identity.current.account_id}:token-vault/default/oauth2credentialprovider/${aws_bedrockagentcore_oauth2_credential_provider.gateway.name}",
        ]
      },
      {
        # AgentCore Identity stores the OAuth client secret in Secrets Manager
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = "arn:aws:secretsmanager:${var.aws_region}:${data.aws_caller_identity.current.account_id}:secret:bedrock-agentcore-identity!*"
      }
    ]
  })
}

# ---- The harness ----------------------------------------------------------------

resource "aws_bedrockagentcore_harness" "helpdesk" {
  harness_name       = var.harness_name
  execution_role_arn = aws_iam_role.harness.arn

  # Model: Amazon Bedrock API with conservative, near-deterministic sampling.
  model {
    bedrock_model_config {
      model_id    = var.harness_model_id
      temperature = var.model_temperature
      top_p       = var.model_top_p
      max_tokens  = var.model_max_tokens
    }
  }

  system_prompt {
    text = file("${path.module}/../prompts/system_prompt.md")
  }

  # Tools: everything exposed by the AgentCore Gateway.
  allowed_tools = ["*"]

  tool {
    type = "agentcore_gateway"
    name = "it_helpdesk_gateway"

    config {
      agentcore_gateway {
        gateway_arn = aws_bedrockagentcore_gateway.helpdesk.gateway_arn

        # The gateway requires a JWT: fetch it from Cognito via client credentials.
        outbound_auth {
          oauth {
            provider_arn = aws_bedrockagentcore_oauth2_credential_provider.gateway.credential_provider_arn
            grant_type   = "CLIENT_CREDENTIALS"
            scopes       = ["${aws_cognito_resource_server.gateway.identifier}/${local.cognito_scope_name}"]
          }
        }
      }
    }
  }

  # Skill: guidance on writing a good Jira ticket, loaded from S3.
  skill {
    s3 {
      uri = "s3://${aws_s3_bucket.helpdesk.id}/${local.skill_s3_prefix}/"
    }
  }

  # Memory: the short-term memory defined above.
  memory {
    agentcore_memory_configuration {
      arn = aws_bedrockagentcore_memory.short_term.arn
    }
  }

  depends_on = [
    aws_iam_role_policy.harness,
    aws_s3_object.ticket_skill,
    aws_bedrockagentcore_gateway_target.knowledge_base,
    aws_bedrockagentcore_gateway_target.ticketing,
  ]
}
