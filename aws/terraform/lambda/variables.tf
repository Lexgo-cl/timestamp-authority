variable "aws_region" {
  description = "AWS region to deploy resources"
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "prod"
}

variable "prefix" {
  description = "Prefix for resource names"
  type        = string
  default     = "tsa"
}

variable "container_image_uri" {
  description = "URI of the container image in ECR"
  type        = string
}

variable "kms_key_arn" {
  description = "ARN of the KMS key used for signing"
  type        = string
}

variable "signer_hash" {
  description = "Hash algorithm for signing (sha256, sha384, sha512)"
  type        = string
  default     = "sha384"
}

variable "lambda_memory_size" {
  description = "Memory size for Lambda function in MB"
  type        = number
  default     = 512
}

variable "use_lambda_function_url" {
  description = "Use Lambda Function URL instead of API Gateway (simpler, no custom domain)"
  type        = bool
  default     = true
}

variable "lambda_function_url_auth_type" {
  description = "Authorization type for Lambda Function URL (NONE or AWS_IAM)"
  type        = string
  default     = "NONE"
}

variable "certificate_chain_s3_bucket" {
  description = "S3 bucket containing the certificate chain (leave empty to use local file)"
  type        = string
  default     = ""
}

variable "certificate_chain_s3_key" {
  description = "S3 key for the certificate chain file"
  type        = string
  default     = "chain.crt.pem"
}

variable "create_s3_bucket_for_certs" {
  description = "Create an S3 bucket for storing certificate chain"
  type        = bool
  default     = true
}

variable "certificate_chain_file" {
  description = "Local path to certificate chain file to upload to S3"
  type        = string
  default     = ""
}

variable "log_retention_days" {
  description = "CloudWatch log retention in days"
  type        = number
  default     = 30
}
