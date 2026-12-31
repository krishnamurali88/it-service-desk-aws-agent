# -----------------------------------------------------------------------------
# S3 bucket holding the IT helpdesk knowledge base documents
#
# The troubleshooting guide PDF from ../KBDocs is uploaded here and is later
# ingested by the Bedrock knowledge base (see bedrock_kb.tf).
# -----------------------------------------------------------------------------

resource "aws_s3_bucket" "helpdesk" {
  bucket = var.bucket_name
}

# Keep the bucket private: block every form of public access.
resource "aws_s3_bucket_public_access_block" "helpdesk" {
  bucket                  = aws_s3_bucket.helpdesk.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Encrypt objects at rest with S3-managed keys.
resource "aws_s3_bucket_server_side_encryption_configuration" "helpdesk" {
  bucket = aws_s3_bucket.helpdesk.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Upload the troubleshooting guide. The key starts with var.kb_docs_prefix
# so the knowledge base data source picks it up.
resource "aws_s3_object" "troubleshooting_guide" {
  bucket       = aws_s3_bucket.helpdesk.id
  key          = "KBDocs/IT_Service_Desk_troubleshooting_guide.pdf"
  source       = "${path.module}/../KBDocs/IT_Service_Desk_troubleshooting_guide.pdf"
  content_type = "application/pdf"

  # Re-upload automatically whenever the local file changes.
  etag = filemd5("${path.module}/../KBDocs/IT_Service_Desk_troubleshooting_guide.pdf")
}
