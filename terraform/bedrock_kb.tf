# -----------------------------------------------------------------------------
# Amazon Bedrock knowledge base for the IT service desk agent
#
# Architecture:
#   S3 bucket (s3.tf)  ->  Bedrock data source  ->  embedding model (Titan)
#                                                        |
#                                                        v
#                                            S3 Vectors index (vector store)
#
# NOTE: Terraform only creates the infrastructure. Documents are not indexed
# until you run an ingestion job, e.g.:
#   aws bedrock-agent start-ingestion-job \
#     --knowledge-base-id <knowledge_base_id> --data-source-id <data_source_id>
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}

locals {
  embedding_model_arn = "arn:aws:bedrock:${var.aws_region}::foundation-model/${var.embedding_model_id}"
}

# ---- Vector store (S3 Vectors) ----------------------------------------------
# S3 Vectors is used instead of OpenSearch Serverless because it needs no
# separate index-creation step outside Terraform.

resource "aws_s3vectors_vector_bucket" "kb" {
  vector_bucket_name = var.kb_vector_bucket_name
}

resource "aws_s3vectors_index" "kb" {
  vector_bucket_name = aws_s3vectors_vector_bucket.kb.vector_bucket_name
  index_name         = var.kb_vector_index_name
  data_type          = "float32"
  dimension          = var.embedding_dimensions # must match the embedding model output
  distance_metric    = "cosine"

  # Bedrock stores the raw chunk text as metadata. It must be non-filterable,
  # otherwise it exceeds the 2 KB filterable-metadata limit.
  metadata_configuration {
    non_filterable_metadata_keys = ["AMAZON_BEDROCK_TEXT"]
  }
}

# ---- IAM role assumed by Bedrock --------------------------------------------

resource "aws_iam_role" "kb" {
  name = "${var.kb_name}-role"

  # Only Bedrock knowledge bases in this account may assume the role
  # (guards against the "confused deputy" problem).
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "bedrock.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
        ArnLike      = { "aws:SourceArn" = "arn:aws:bedrock:${var.aws_region}:${data.aws_caller_identity.current.account_id}:knowledge-base/*" }
      }
    }]
  })
}

# Least-privilege permissions: embed, read source docs, read/write vectors.
resource "aws_iam_role_policy" "kb" {
  name = "${var.kb_name}-policy"
  role = aws_iam_role.kb.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # Generate embeddings
        Effect   = "Allow"
        Action   = ["bedrock:InvokeModel"]
        Resource = local.embedding_model_arn
      },
      {
        # List the source bucket
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = aws_s3_bucket.helpdesk.arn
        Condition = {
          StringEquals = { "aws:ResourceAccount" = data.aws_caller_identity.current.account_id }
        }
      },
      {
        # Read documents under the knowledge base prefix only
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = "${aws_s3_bucket.helpdesk.arn}/${var.kb_docs_prefix}*"
        Condition = {
          StringEquals = { "aws:ResourceAccount" = data.aws_caller_identity.current.account_id }
        }
      },
      {
        # Store and query embeddings in the vector index
        Effect = "Allow"
        Action = [
          "s3vectors:GetIndex",
          "s3vectors:PutVectors",
          "s3vectors:GetVectors",
          "s3vectors:DeleteVectors",
          "s3vectors:QueryVectors",
          "s3vectors:ListVectors"
        ]
        Resource = aws_s3vectors_index.kb.index_arn
      }
    ]
  })
}

# ---- Knowledge base ---------------------------------------------------------

resource "aws_bedrockagent_knowledge_base" "helpdesk" {
  name     = var.kb_name
  role_arn = aws_iam_role.kb.arn

  knowledge_base_configuration {
    type = "VECTOR"
    vector_knowledge_base_configuration {
      embedding_model_arn = local.embedding_model_arn
      embedding_model_configuration {
        bedrock_embedding_model_configuration {
          dimensions          = var.embedding_dimensions
          embedding_data_type = "FLOAT32"
        }
      }
    }
  }

  storage_configuration {
    type = "S3_VECTORS"
    s3_vectors_configuration {
      index_arn = aws_s3vectors_index.kb.index_arn
    }
  }

  # IAM policies take time to propagate; make sure the policy exists first.
  depends_on = [aws_iam_role_policy.kb]
}

# ---- Data source: where the knowledge base reads documents from -------------

resource "aws_bedrockagent_data_source" "helpdesk_s3" {
  knowledge_base_id = aws_bedrockagent_knowledge_base.helpdesk.id
  name              = "${var.kb_name}-s3"

  data_source_configuration {
    type = "S3"
    s3_configuration {
      bucket_arn         = aws_s3_bucket.helpdesk.arn
      inclusion_prefixes = [var.kb_docs_prefix]
    }
  }

  # Ensure the PDF is uploaded before the data source is created.
  depends_on = [aws_s3_object.troubleshooting_guide]
}
