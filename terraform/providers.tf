# -----------------------------------------------------------------------------
# Terraform and provider configuration
#
# AWS provider v6+ is required because the S3 Vectors resources
# (aws_s3vectors_*) and the S3_VECTORS knowledge base storage type
# are not available in earlier versions.
#
# Credentials are NOT configured here. Terraform uses the standard AWS
# credential chain (environment variables, ~/.aws/credentials, SSO, etc.).
# -----------------------------------------------------------------------------

terraform {
  required_version = ">= 1.3"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    # Used to zip the Lambda source code (lambda.tf).
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}
