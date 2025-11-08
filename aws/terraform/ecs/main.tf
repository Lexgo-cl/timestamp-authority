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

# VPC Configuration (use existing or create new)
data "aws_vpc" "selected" {
  count = var.vpc_id != "" ? 1 : 0
  id    = var.vpc_id
}

data "aws_subnets" "selected" {
  count = var.vpc_id != "" ? 1 : 0

  filter {
    name   = "vpc-id"
    values = [var.vpc_id]
  }

  tags = var.subnet_tags
}

# ECS Cluster
resource "aws_ecs_cluster" "timestamp_authority" {
  name = "${var.prefix}-timestamp-authority"

  setting {
    name  = "containerInsights"
    value = var.enable_container_insights ? "enabled" : "disabled"
  }
}

resource "aws_ecs_cluster_capacity_providers" "timestamp_authority" {
  cluster_name = aws_ecs_cluster.timestamp_authority.name

  capacity_providers = ["FARGATE", "FARGATE_SPOT"]

  default_capacity_provider_strategy {
    capacity_provider = var.use_fargate_spot ? "FARGATE_SPOT" : "FARGATE"
    weight            = 100
  }
}

# CloudWatch Log Group
resource "aws_cloudwatch_log_group" "timestamp_authority" {
  name              = "/ecs/${var.prefix}-timestamp-authority"
  retention_in_days = var.log_retention_days
}

# ECS Task Definition
resource "aws_ecs_task_definition" "timestamp_authority" {
  family                   = "${var.prefix}-timestamp-authority"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.task_cpu
  memory                   = var.task_memory
  execution_role_arn       = aws_iam_role.ecs_execution_role.arn
  task_role_arn            = aws_iam_role.ecs_task_role.arn

  container_definitions = jsonencode([
    {
      name      = "timestamp-authority"
      image     = var.container_image_uri
      essential = true

      portMappings = [
        {
          containerPort = 3000
          protocol      = "tcp"
        }
      ]

      environment = [
        {
          name  = "TIMESTAMP_SIGNER"
          value = "kms"
        },
        {
          name  = "TIMESTAMP_SIGNER_HASH"
          value = var.signer_hash
        },
        {
          name  = "KMS_KEY_RESOURCE"
          value = "awskms://${var.kms_key_arn}"
        },
        {
          name  = "CERTIFICATE_CHAIN_PATH"
          value = "/app/certs/chain.crt.pem"
        },
        {
          name  = "PORT"
          value = "3000"
        }
      ]

      secrets = var.certificate_chain_secret_arn != "" ? [
        {
          name      = "CERTIFICATE_CHAIN"
          valueFrom = var.certificate_chain_secret_arn
        }
      ] : []

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.timestamp_authority.name
          "awslogs-region"        = data.aws_region.current.name
          "awslogs-stream-prefix" = "ecs"
        }
      }

      healthCheck = {
        command     = ["CMD-SHELL", "wget --no-verbose --tries=1 --spider http://localhost:3000/api/v1/timestamp/certchain || exit 1"]
        interval    = 30
        timeout     = 5
        retries     = 3
        startPeriod = 60
      }
    }
  ])
}

# ECS Service
resource "aws_ecs_service" "timestamp_authority" {
  name            = "${var.prefix}-timestamp-authority"
  cluster         = aws_ecs_cluster.timestamp_authority.id
  task_definition = aws_ecs_task_definition.timestamp_authority.arn
  desired_count   = var.desired_count
  launch_type     = var.use_fargate_spot ? null : "FARGATE"

  dynamic "capacity_provider_strategy" {
    for_each = var.use_fargate_spot ? [1] : []
    content {
      capacity_provider = "FARGATE_SPOT"
      weight            = 100
    }
  }

  network_configuration {
    subnets          = var.vpc_id != "" ? data.aws_subnets.selected[0].ids : []
    security_groups  = [aws_security_group.ecs_tasks.id]
    assign_public_ip = var.assign_public_ip
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.timestamp_authority.arn
    container_name   = "timestamp-authority"
    container_port   = 3000
  }

  depends_on = [aws_lb_listener.timestamp_authority]

  deployment_configuration {
    maximum_percent         = 200
    minimum_healthy_percent = 100
  }

  enable_execute_command = var.enable_ecs_exec
}

# Application Load Balancer
resource "aws_lb" "timestamp_authority" {
  name               = "${var.prefix}-tsa-alb"
  internal           = var.internal_alb
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = var.vpc_id != "" ? data.aws_subnets.selected[0].ids : []

  enable_deletion_protection = var.enable_deletion_protection

  tags = {
    Name = "${var.prefix}-timestamp-authority-alb"
  }
}

resource "aws_lb_target_group" "timestamp_authority" {
  name        = "${var.prefix}-tsa-tg"
  port        = 3000
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "ip"

  health_check {
    enabled             = true
    healthy_threshold   = 2
    unhealthy_threshold = 3
    timeout             = 5
    interval            = 30
    path                = "/api/v1/timestamp/certchain"
    matcher             = "200"
  }

  deregistration_delay = 30
}

resource "aws_lb_listener" "timestamp_authority" {
  load_balancer_arn = aws_lb.timestamp_authority.arn
  port              = var.alb_port
  protocol          = var.alb_protocol

  dynamic "default_action" {
    for_each = var.alb_protocol == "HTTPS" ? [] : [1]
    content {
      type             = "forward"
      target_group_arn = aws_lb_target_group.timestamp_authority.arn
    }
  }

  dynamic "default_action" {
    for_each = var.alb_protocol == "HTTPS" ? [1] : []
    content {
      type             = "forward"
      target_group_arn = aws_lb_target_group.timestamp_authority.arn
    }
  }

  dynamic "certificate_arn" {
    for_each = var.alb_protocol == "HTTPS" && var.alb_certificate_arn != "" ? [1] : []
    content {
      certificate_arn = var.alb_certificate_arn
    }
  }
}

# Security Groups
resource "aws_security_group" "alb" {
  name        = "${var.prefix}-tsa-alb-sg"
  description = "Security group for Timestamp Authority ALB"
  vpc_id      = var.vpc_id

  ingress {
    from_port   = var.alb_port
    to_port     = var.alb_port
    protocol    = "tcp"
    cidr_blocks = var.allowed_cidr_blocks
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.prefix}-timestamp-authority-alb-sg"
  }
}

resource "aws_security_group" "ecs_tasks" {
  name        = "${var.prefix}-tsa-ecs-tasks-sg"
  description = "Security group for Timestamp Authority ECS tasks"
  vpc_id      = var.vpc_id

  ingress {
    from_port       = 3000
    to_port         = 3000
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.prefix}-timestamp-authority-ecs-tasks-sg"
  }
}

# IAM Roles
resource "aws_iam_role" "ecs_execution_role" {
  name = "${var.prefix}-tsa-ecs-execution-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ecs-tasks.amazonaws.com"
        }
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_execution_role_policy" {
  role       = aws_iam_role.ecs_execution_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy" "ecs_execution_secrets" {
  count = var.certificate_chain_secret_arn != "" ? 1 : 0
  name  = "${var.prefix}-tsa-ecs-execution-secrets"
  role  = aws_iam_role.ecs_execution_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "secretsmanager:GetSecretValue"
        ]
        Resource = var.certificate_chain_secret_arn
      }
    ]
  })
}

resource "aws_iam_role" "ecs_task_role" {
  name = "${var.prefix}-tsa-ecs-task-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ecs-tasks.amazonaws.com"
        }
      }
    ]
  })
}

resource "aws_iam_role_policy" "ecs_task_kms" {
  name = "${var.prefix}-tsa-ecs-task-kms"
  role = aws_iam_role.ecs_task_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "kms:GetPublicKey",
          "kms:Sign"
        ]
        Resource = var.kms_key_arn
      }
    ]
  })
}

resource "aws_iam_role_policy" "ecs_task_s3" {
  count = var.certificate_chain_s3_bucket != "" ? 1 : 0
  name  = "${var.prefix}-tsa-ecs-task-s3"
  role  = aws_iam_role.ecs_task_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "s3:GetObject"
        ]
        Resource = "arn:aws:s3:::${var.certificate_chain_s3_bucket}/${var.certificate_chain_s3_key}"
      }
    ]
  })
}

# Auto Scaling
resource "aws_appautoscaling_target" "ecs_target" {
  count = var.enable_autoscaling ? 1 : 0

  max_capacity       = var.autoscaling_max_capacity
  min_capacity       = var.autoscaling_min_capacity
  resource_id        = "service/${aws_ecs_cluster.timestamp_authority.name}/${aws_ecs_service.timestamp_authority.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"
}

resource "aws_appautoscaling_policy" "ecs_cpu" {
  count = var.enable_autoscaling ? 1 : 0

  name               = "${var.prefix}-tsa-cpu-autoscaling"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.ecs_target[0].resource_id
  scalable_dimension = aws_appautoscaling_target.ecs_target[0].scalable_dimension
  service_namespace  = aws_appautoscaling_target.ecs_target[0].service_namespace

  target_tracking_scaling_policy_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
    target_value       = var.autoscaling_cpu_target
    scale_in_cooldown  = 300
    scale_out_cooldown = 60
  }
}

resource "aws_appautoscaling_policy" "ecs_memory" {
  count = var.enable_autoscaling ? 1 : 0

  name               = "${var.prefix}-tsa-memory-autoscaling"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.ecs_target[0].resource_id
  scalable_dimension = aws_appautoscaling_target.ecs_target[0].scalable_dimension
  service_namespace  = aws_appautoscaling_target.ecs_target[0].service_namespace

  target_tracking_scaling_policy_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageMemoryUtilization"
    }
    target_value       = var.autoscaling_memory_target
    scale_in_cooldown  = 300
    scale_out_cooldown = 60
  }
}
