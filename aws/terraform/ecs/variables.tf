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

variable "vpc_id" {
  description = "VPC ID where resources will be deployed"
  type        = string
}

variable "subnet_tags" {
  description = "Tags to filter subnets for deployment"
  type        = map(string)
  default     = {}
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

variable "certificate_chain_secret_arn" {
  description = "ARN of Secrets Manager secret containing the certificate chain"
  type        = string
  default     = ""
}

variable "certificate_chain_s3_bucket" {
  description = "S3 bucket containing the certificate chain"
  type        = string
  default     = ""
}

variable "certificate_chain_s3_key" {
  description = "S3 key for the certificate chain file"
  type        = string
  default     = "chain.crt.pem"
}

# ECS Configuration
variable "task_cpu" {
  description = "CPU units for the ECS task (256, 512, 1024, 2048, 4096)"
  type        = string
  default     = "512"
}

variable "task_memory" {
  description = "Memory for the ECS task in MB (512, 1024, 2048, 4096, 8192)"
  type        = string
  default     = "1024"
}

variable "desired_count" {
  description = "Desired number of ECS tasks"
  type        = number
  default     = 2
}

variable "use_fargate_spot" {
  description = "Use Fargate Spot for cost savings (may experience interruptions)"
  type        = bool
  default     = false
}

variable "assign_public_ip" {
  description = "Assign public IP to ECS tasks (required if using public subnets without NAT)"
  type        = bool
  default     = true
}

variable "enable_ecs_exec" {
  description = "Enable ECS Exec for debugging"
  type        = bool
  default     = false
}

variable "enable_container_insights" {
  description = "Enable Container Insights for detailed monitoring"
  type        = bool
  default     = true
}

# Load Balancer Configuration
variable "internal_alb" {
  description = "Make the ALB internal (not internet-facing)"
  type        = bool
  default     = false
}

variable "alb_port" {
  description = "Port for the Application Load Balancer"
  type        = number
  default     = 80
}

variable "alb_protocol" {
  description = "Protocol for the ALB (HTTP or HTTPS)"
  type        = string
  default     = "HTTP"
}

variable "alb_certificate_arn" {
  description = "ARN of ACM certificate for HTTPS (required if alb_protocol is HTTPS)"
  type        = string
  default     = ""
}

variable "allowed_cidr_blocks" {
  description = "CIDR blocks allowed to access the ALB"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "enable_deletion_protection" {
  description = "Enable deletion protection on the ALB"
  type        = bool
  default     = false
}

# Auto Scaling Configuration
variable "enable_autoscaling" {
  description = "Enable auto-scaling for ECS service"
  type        = bool
  default     = true
}

variable "autoscaling_min_capacity" {
  description = "Minimum number of tasks for auto-scaling"
  type        = number
  default     = 2
}

variable "autoscaling_max_capacity" {
  description = "Maximum number of tasks for auto-scaling"
  type        = number
  default     = 10
}

variable "autoscaling_cpu_target" {
  description = "Target CPU utilization for auto-scaling"
  type        = number
  default     = 70
}

variable "autoscaling_memory_target" {
  description = "Target memory utilization for auto-scaling"
  type        = number
  default     = 80
}

# Logging Configuration
variable "log_retention_days" {
  description = "CloudWatch log retention in days"
  type        = number
  default     = 30
}
