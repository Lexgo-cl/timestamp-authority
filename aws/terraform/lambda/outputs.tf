output "lambda_function_name" {
  description = "Name of the Lambda function"
  value       = aws_lambda_function.timestamp_authority.function_name
}

output "lambda_function_arn" {
  description = "ARN of the Lambda function"
  value       = aws_lambda_function.timestamp_authority.arn
}

output "lambda_function_url" {
  description = "URL of the Lambda function (if enabled)"
  value       = var.use_lambda_function_url ? aws_lambda_function_url.timestamp_authority[0].function_url : null
}

output "api_gateway_url" {
  description = "URL of the API Gateway (if enabled)"
  value       = var.use_lambda_function_url ? null : aws_api_gateway_deployment.timestamp_authority[0].invoke_url
}

output "timestamp_endpoint" {
  description = "Full endpoint URL for timestamp requests"
  value       = var.use_lambda_function_url ? "${aws_lambda_function_url.timestamp_authority[0].function_url}api/v1/timestamp" : "${aws_api_gateway_deployment.timestamp_authority[0].invoke_url}/api/v1/timestamp"
}

output "certchain_endpoint" {
  description = "Full endpoint URL for certificate chain"
  value       = var.use_lambda_function_url ? "${aws_lambda_function_url.timestamp_authority[0].function_url}api/v1/timestamp/certchain" : "${aws_api_gateway_deployment.timestamp_authority[0].invoke_url}/api/v1/timestamp/certchain"
}

output "s3_bucket_name" {
  description = "Name of the S3 bucket for certificates (if created)"
  value       = var.create_s3_bucket_for_certs ? aws_s3_bucket.certificate_chain[0].id : null
}

output "cloudwatch_log_group" {
  description = "CloudWatch log group name"
  value       = aws_cloudwatch_log_group.lambda_logs.name
}
