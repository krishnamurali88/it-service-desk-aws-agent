# -----------------------------------------------------------------------------
# Amazon Cognito: identity provider for the AgentCore Gateway (JWT auth)
#
# Uses the OAuth 2.0 client-credentials flow (machine-to-machine):
#   1. The agent / client requests a token from the Cognito domain using the
#      app client ID + secret and the scope defined below.
#   2. It calls the gateway with "Authorization: Bearer <access_token>".
#   3. The gateway validates the token against this user pool (agentcore_gateway.tf).
#
# Get a token, e.g.:
#   curl -X POST "<cognito_token_endpoint>" \
#     -H "Content-Type: application/x-www-form-urlencoded" \
#     -d "grant_type=client_credentials&client_id=<id>&client_secret=<secret>&scope=<scope>"
#
# NOTE: the client secret is stored in the Terraform state; keep the state private.
# -----------------------------------------------------------------------------

locals {
  # Cognito domain prefixes are globally unique, so add the account ID.
  cognito_domain_prefix = "${var.cognito_domain_prefix}-${data.aws_caller_identity.current.account_id}"
  cognito_scope_name    = "invoke"
}

resource "aws_cognito_user_pool" "gateway" {
  name = var.cognito_user_pool_name
}

resource "aws_cognito_user_pool_domain" "gateway" {
  domain       = local.cognito_domain_prefix
  user_pool_id = aws_cognito_user_pool.gateway.id
}

# Resource server defines the custom scope clients request ("<identifier>/<scope>").
resource "aws_cognito_resource_server" "gateway" {
  identifier   = var.gateway_name
  name         = "${var.gateway_name} resource server"
  user_pool_id = aws_cognito_user_pool.gateway.id

  scope {
    scope_name        = local.cognito_scope_name
    scope_description = "Invoke tools on the IT helpdesk gateway"
  }
}

# App client used by the agent to obtain access tokens.
resource "aws_cognito_user_pool_client" "gateway" {
  name         = "${var.gateway_name}-client"
  user_pool_id = aws_cognito_user_pool.gateway.id

  generate_secret                      = true
  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["client_credentials"]
  allowed_oauth_scopes                 = ["${aws_cognito_resource_server.gateway.identifier}/${local.cognito_scope_name}"]
  supported_identity_providers         = ["COGNITO"]
}
