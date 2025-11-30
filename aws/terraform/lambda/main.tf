terraform {
  required_version = ">= 1.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = "timestamp-authority"
      ManagedBy   = "terraform"
      Environment = var.environment
    }
  }
}

# Data sources
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# Lambda Function
resource "aws_lambda_function" "timestamp_authority" {
  function_name = "${var.prefix}-timestamp-authority"
  role          = aws_iam_role.lambda_role.arn

  # Container image configuration
  package_type = "Image"
  image_uri    = var.container_image_uri

  timeout     = 30
  memory_size = var.lambda_memory_size

  environment {
    variables = {
      TIMESTAMP_SIGNER      = "kms"
      TIMESTAMP_SIGNER_HASH = var.signer_hash
      KMS_KEY_RESOURCE      = "awskms://${var.kms_key_arn}"
      CERTIFICATE_CHAIN     = "/tmp/chain.crt.pem"
      PORT                  = "8080"
    }
  }

  # Lambda function URL configuration (for simple HTTP access)
  dynamic "environment" {
    for_each = var.certificate_chain_s3_bucket != "" ? [1] : []
    content {
      variables = merge(
        aws_lambda_function.timestamp_authority.environment[0].variables,
        {
          CERT_S3_BUCKET = var.certificate_chain_s3_bucket
          CERT_S3_KEY    = var.certificate_chain_s3_key
        }
      )
    }
  }

  lifecycle {
    ignore_changes = [
      image_uri
    ]
  }
}

# Lambda function URL (alternative to API Gateway for simplicity)
resource "aws_lambda_function_url" "timestamp_authority" {
  count = var.use_lambda_function_url ? 1 : 0

  function_name      = aws_lambda_function.timestamp_authority.function_name
  authorization_type = var.lambda_function_url_auth_type

  cors {
    allow_credentials = false
    allow_origins     = ["*"]
    allow_methods     = ["GET", "POST"]
    allow_headers     = ["*"]
    expose_headers    = ["*"]
    max_age           = 86400
  }
}

# API Gateway REST API (alternative to Lambda Function URL)
resource "aws_api_gateway_rest_api" "timestamp_authority" {
  count = var.use_lambda_function_url ? 0 : 1

  name        = "${var.prefix}-timestamp-authority"
  description = "Timestamp Authority API"

  endpoint_configuration {
    types = ["REGIONAL"]
  }
}

resource "aws_api_gateway_resource" "proxy" {
  count = var.use_lambda_function_url ? 0 : 1

  rest_api_id = aws_api_gateway_rest_api.timestamp_authority[0].id
  parent_id   = aws_api_gateway_rest_api.timestamp_authority[0].root_resource_id
  path_part   = "{proxy+}"
}

resource "aws_api_gateway_method" "proxy" {
  count = var.use_lambda_function_url ? 0 : 1

  rest_api_id   = aws_api_gateway_rest_api.timestamp_authority[0].id
  resource_id   = aws_api_gateway_resource.proxy[0].id
  http_method   = "ANY"
  authorization = "NONE"
}

resource "aws_api_gateway_integration" "lambda" {
  count = var.use_lambda_function_url ? 0 : 1

  rest_api_id = aws_api_gateway_rest_api.timestamp_authority[0].id
  resource_id = aws_api_gateway_method.proxy[0].resource_id
  http_method = aws_api_gateway_method.proxy[0].http_method

  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.timestamp_authority.invoke_arn
}

resource "aws_api_gateway_deployment" "timestamp_authority" {
  count = var.use_lambda_function_url ? 0 : 1

  depends_on = [
    aws_api_gateway_integration.lambda[0],
  ]

  rest_api_id = aws_api_gateway_rest_api.timestamp_authority[0].id
  stage_name  = var.environment
}

resource "aws_lambda_permission" "api_gateway" {
  count = var.use_lambda_function_url ? 0 : 1

  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.timestamp_authority.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.timestamp_authority[0].execution_arn}/*/*"
}

# IAM Role for Lambda
resource "aws_iam_role" "lambda_role" {
  name = "${var.prefix}-timestamp-authority-lambda-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "lambda.amazonaws.com"
        }
      }
    ]
  })
}

# IAM Policy for Lambda
resource "aws_iam_role_policy" "lambda_policy" {
  name = "${var.prefix}-timestamp-authority-lambda-policy"
  role = aws_iam_role.lambda_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:/aws/lambda/${var.prefix}-timestamp-authority*"
      },
      {
        Effect = "Allow"
        Action = [
          "kms:GetPublicKey",
          "kms:Sign"
        ]
        Resource = var.kms_key_arn
      },
      {
        Effect = "Allow"
        Action = [
          "s3:GetObject"
        ]
        Resource = var.certificate_chain_s3_bucket != "" ? "arn:aws:s3:::${var.certificate_chain_s3_bucket}/${var.certificate_chain_s3_key}" : "*"
        Condition = var.certificate_chain_s3_bucket != "" ? null : {
          "Bool" = {
            "aws:SecureTransport" = "false"
          }
        }
      }
    ]
  })
}

# CloudWatch Log Group
resource "aws_cloudwatch_log_group" "lambda_logs" {
  name              = "/aws/lambda/${var.prefix}-timestamp-authority"
  retention_in_days = var.log_retention_days
}

# S3 Bucket for Certificate Chain (optional)
resource "aws_s3_bucket" "certificate_chain" {
  count = var.create_s3_bucket_for_certs ? 1 : 0

  bucket = "${var.prefix}-timestamp-authority-certs-${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket_public_access_block" "certificate_chain" {
  count = var.create_s3_bucket_for_certs ? 1 : 0

  bucket = aws_s3_bucket.certificate_chain[0].id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "certificate_chain" {
  count = var.create_s3_bucket_for_certs ? 1 : 0

  bucket = aws_s3_bucket.certificate_chain[0].id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_object" "certificate_chain" {
  count = var.create_s3_bucket_for_certs && var.certificate_chain_file != "" ? 1 : 0

  bucket = aws_s3_bucket.certificate_chain[0].id
  key    = "chain.crt.pem"
  source = var.certificate_chain_file
  etag   = filemd5(var.certificate_chain_file)
}
