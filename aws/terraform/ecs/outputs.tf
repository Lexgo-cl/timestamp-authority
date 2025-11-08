output "cluster_name" {
  description = "Name of the ECS cluster"
  value       = aws_ecs_cluster.timestamp_authority.name
}

output "cluster_arn" {
  description = "ARN of the ECS cluster"
  value       = aws_ecs_cluster.timestamp_authority.arn
}

output "service_name" {
  description = "Name of the ECS service"
  value       = aws_ecs_service.timestamp_authority.name
}

output "alb_dns_name" {
  description = "DNS name of the Application Load Balancer"
  value       = aws_lb.timestamp_authority.dns_name
}

output "alb_zone_id" {
  description = "Zone ID of the Application Load Balancer (for Route53 alias records)"
  value       = aws_lb.timestamp_authority.zone_id
}

output "timestamp_endpoint" {
  description = "Full endpoint URL for timestamp requests"
  value       = "${var.alb_protocol == "HTTPS" ? "https" : "http"}://${aws_lb.timestamp_authority.dns_name}/api/v1/timestamp"
}

output "certchain_endpoint" {
  description = "Full endpoint URL for certificate chain"
  value       = "${var.alb_protocol == "HTTPS" ? "https" : "http"}://${aws_lb.timestamp_authority.dns_name}/api/v1/timestamp/certchain"
}

output "cloudwatch_log_group" {
  description = "CloudWatch log group name"
  value       = aws_cloudwatch_log_group.timestamp_authority.name
}

output "ecs_task_role_arn" {
  description = "ARN of the ECS task role"
  value       = aws_iam_role.ecs_task_role.arn
}

output "ecs_execution_role_arn" {
  description = "ARN of the ECS execution role"
  value       = aws_iam_role.ecs_execution_role.arn
}

output "alb_security_group_id" {
  description = "Security group ID of the ALB"
  value       = aws_security_group.alb.id
}

output "ecs_security_group_id" {
  description = "Security group ID of the ECS tasks"
  value       = aws_security_group.ecs_tasks.id
}
