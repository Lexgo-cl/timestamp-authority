## Timestamp Authority - AWS ECS/Fargate Deployment

This Terraform configuration deploys the Timestamp Authority on AWS ECS with Fargate for a scalable, production-ready setup.

## Architecture

- **ECS Cluster**: Container orchestration
- **Fargate**: Serverless compute for containers
- **Application Load Balancer**: HTTP/HTTPS endpoint with health checks
- **AWS KMS**: Signing timestamp tokens
- **AWS Private CA**: Issues the timestamp authority certificate
- **Secrets Manager** (optional): Stores certificate chain securely
- **CloudWatch**: Logs and monitoring
- **Auto Scaling**: Automatic scaling based on CPU/memory

## Cost Estimation

### Fargate Pricing (us-east-1, as of 2024)
- **vCPU**: $0.04048 per vCPU-hour
- **Memory**: $0.004445 per GB-hour

**Example configuration (0.5 vCPU, 1GB RAM, 2 tasks):**
- Per task: $0.02024 (CPU) + $0.004445 (memory) = ~$0.025/hour
- 2 tasks: $0.05/hour = ~$36/month
- With Fargate Spot (70% discount): ~$11/month

### Additional Costs
- **ALB**: $16.20/month + $0.008 per LCU-hour
- **KMS**: $1/month per key + $0.03 per 10,000 requests
- **CloudWatch Logs**: ~$0.50 per GB ingested
- **Data Transfer**: $0.09 per GB out to internet

**Total Estimated Cost**:
- **Minimum (2 tasks, Fargate Spot)**: ~$30/month
- **Medium (4 tasks, standard Fargate)**: ~$90/month
- **High availability (6+ tasks)**: $150+/month

**Cost vs Lambda**:
- Use Lambda for: < 10,000 requests/day, cost-sensitive deployments
- Use ECS/Fargate for: High throughput, consistent latency, complex networking

## Prerequisites

1. **AWS CLI** configured with appropriate credentials
2. **Terraform** >= 1.0
3. **Docker** for building container images
4. **ECR Repository** for storing the container image
5. **VPC** with at least 2 subnets (preferably in different AZs)
6. **KMS Key** and **Certificate Chain** from setup scripts

## Quick Start

### 1. Prepare VPC and Networking

You need a VPC with at least 2 subnets. If you don't have one:

```bash
# Create a simple VPC with public subnets (for demo purposes)
aws ec2 create-vpc --cidr-block 10.0.0.0/16 --region us-east-1
# Note the VPC ID

# Create subnets in different AZs
aws ec2 create-subnet --vpc-id vpc-xxxxx --cidr-block 10.0.1.0/24 --availability-zone us-east-1a
aws ec2 create-subnet --vpc-id vpc-xxxxx --cidr-block 10.0.2.0/24 --availability-zone us-east-1b

# Create Internet Gateway (for public access)
aws ec2 create-internet-gateway
aws ec2 attach-internet-gateway --vpc-id vpc-xxxxx --internet-gateway-id igw-xxxxx

# Update route table
# (Full VPC setup instructions available in AWS documentation)
```

### 2. Generate Certificates

```bash
cd ../../scripts
export CA_ARN="arn:aws:acm-pca:us-east-1:123456789012:certificate-authority/xxxxx"
export AWS_REGION="us-east-1"
./setup-certificates.sh
source ../certs/config.env
```

### 3. Build and Push Container Image

```bash
cd ../../..
# Create ECR repository
aws ecr create-repository --repository-name timestamp-authority --region us-east-1

# Get ECR login
aws ecr get-login-password --region us-east-1 | docker login --username AWS --password-stdin 123456789012.dkr.ecr.us-east-1.amazonaws.com

# Build
docker build -t timestamp-authority:latest .

# Tag and push
docker tag timestamp-authority:latest 123456789012.dkr.ecr.us-east-1.amazonaws.com/timestamp-authority:latest
docker push 123456789012.dkr.ecr.us-east-1.amazonaws.com/timestamp-authority:latest
```

### 4. Store Certificate Chain in Secrets Manager (Recommended)

```bash
# Create a secret with the certificate chain
aws secretsmanager create-secret \
  --name timestamp-authority/cert-chain \
  --description "Timestamp Authority Certificate Chain" \
  --secret-string file://aws/scripts/certs/chain.crt.pem \
  --region us-east-1

# Note the ARN
```

### 5. Deploy with Terraform

```bash
cd aws/terraform/ecs

# Initialize Terraform
terraform init

# Create terraform.tfvars
cat > terraform.tfvars <<EOF
aws_region          = "us-east-1"
environment         = "prod"
prefix              = "tsa"
vpc_id              = "vpc-xxxxx"
container_image_uri = "123456789012.dkr.ecr.us-east-1.amazonaws.com/timestamp-authority:latest"
kms_key_arn        = "arn:aws:kms:us-east-1:123456789012:key/xxxxx"
certificate_chain_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:timestamp-authority/cert-chain-xxxxx"

# Resource configuration
task_cpu    = "512"
task_memory = "1024"
desired_count = 2

# Cost optimization
use_fargate_spot = true  # Use Spot for 70% cost savings

# Autoscaling
enable_autoscaling = true
autoscaling_min_capacity = 2
autoscaling_max_capacity = 10

# Load balancer
alb_protocol = "HTTP"  # Change to HTTPS for production
internal_alb = false
allowed_cidr_blocks = ["0.0.0.0/0"]
EOF

# Plan deployment
terraform plan

# Apply deployment
terraform apply
```

### 6. Test the Deployment

```bash
# Get the endpoint URL
ALB_DNS=$(terraform output -raw alb_dns_name)
ENDPOINT="http://${ALB_DNS}/api/v1/timestamp"

# Wait for the service to be healthy (may take 2-3 minutes)
watch aws elbv2 describe-target-health \
  --target-group-arn $(aws elbv2 describe-target-groups --names tsa-tsa-tg --query 'TargetGroups[0].TargetGroupArn' --output text)

# Create a test file
echo "test data" > test.txt

# Request a timestamp
curl -X POST "$ENDPOINT" \
  -H "Content-Type: application/json" \
  -d '{
    "artifactHash": "'$(echo -n "test data" | sha256sum | cut -d' ' -f1 | xxd -r -p | base64)'",
    "hashAlgorithm": "sha256"
  }' \
  -o timestamp.tsr

# Get certificate chain
curl "http://${ALB_DNS}/api/v1/timestamp/certchain" > chain.pem

# Verify
openssl ts -verify -in timestamp.tsr -data test.txt -CAfile chain.pem -untrusted chain.pem
```

## Configuration Options

### Fargate vs Fargate Spot

```hcl
use_fargate_spot = true   # 70% cost savings, may experience interruptions
use_fargate_spot = false  # Full price, guaranteed availability
```

**Fargate Spot** is recommended for non-critical workloads. Interruptions are rare, and ECS will automatically replace interrupted tasks.

### Task Sizing

| vCPU | Memory | Use Case | Cost/month (2 tasks) |
|------|--------|----------|----------------------|
| 0.25 | 512 MB | Light load, testing | ~$9 (Spot) / $27 (Standard) |
| 0.5  | 1 GB   | **Recommended** | ~$11 (Spot) / $36 (Standard) |
| 1    | 2 GB   | High throughput | ~$22 (Spot) / $72 (Standard) |
| 2    | 4 GB   | Very high load | ~$44 (Spot) / $144 (Standard) |

### High Availability Setup

```hcl
desired_count = 4  # Run 4 tasks across multiple AZs
enable_autoscaling = true
autoscaling_min_capacity = 4
autoscaling_max_capacity = 20
```

### HTTPS Configuration

```hcl
alb_protocol = "HTTPS"
alb_port = 443
alb_certificate_arn = "arn:aws:acm:us-east-1:123456789012:certificate/xxxxx"
```

First, create a certificate in ACM:
```bash
aws acm request-certificate \
  --domain-name timestamp.example.com \
  --validation-method DNS \
  --region us-east-1
```

### Internal Load Balancer

For private VPC access only:
```hcl
internal_alb = true
assign_public_ip = false
```

## Security Best Practices

1. **Use Secrets Manager** for certificate chain instead of baking into container
2. **Enable HTTPS** on ALB with ACM certificate
3. **Restrict CIDR blocks** to known IP ranges:
   ```hcl
   allowed_cidr_blocks = ["10.0.0.0/8", "192.168.1.0/24"]
   ```
4. **Use private subnets** with NAT Gateway for enhanced security
5. **Enable Container Insights** for detailed security monitoring
6. **Enable ALB access logs** for audit trail
7. **Use IAM roles** for service-to-service authentication

## Monitoring and Observability

### CloudWatch Metrics

Automatically available:
- **ECS Metrics**: CPU, memory, task count
- **ALB Metrics**: Request count, latency, HTTP codes
- **Target Health**: Healthy/unhealthy targets

### Container Insights

Enabled by default, provides:
- Container-level CPU and memory
- Network metrics
- Storage metrics

### Custom Alarms

```hcl
resource "aws_cloudwatch_metric_alarm" "unhealthy_targets" {
  alarm_name          = "tsa-unhealthy-targets"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = "2"
  metric_name         = "UnHealthyHostCount"
  namespace           = "AWS/ApplicationELB"
  period              = "60"
  statistic           = "Average"
  threshold           = "0"

  dimensions = {
    LoadBalancer = aws_lb.timestamp_authority.arn_suffix
    TargetGroup  = aws_lb_target_group.timestamp_authority.arn_suffix
  }
}
```

### Viewing Logs

```bash
# Stream logs from all tasks
aws logs tail /ecs/tsa-timestamp-authority --follow

# Filter for errors
aws logs tail /ecs/tsa-timestamp-authority --filter-pattern ERROR --follow
```

## Scaling Strategies

### Manual Scaling

```bash
aws ecs update-service \
  --cluster tsa-timestamp-authority \
  --service tsa-timestamp-authority \
  --desired-count 5
```

### Auto Scaling

Configured by default based on:
- **CPU utilization**: Target 70%
- **Memory utilization**: Target 80%

Adjust thresholds in `variables.tf`:
```hcl
autoscaling_cpu_target = 60      # Scale at 60% CPU
autoscaling_memory_target = 70   # Scale at 70% memory
```

### Scheduled Scaling

For predictable traffic patterns:
```hcl
resource "aws_appautoscaling_scheduled_action" "scale_up_morning" {
  name               = "scale-up-morning"
  service_namespace  = "ecs"
  resource_id        = aws_appautoscaling_target.ecs_target[0].resource_id
  scalable_dimension = "ecs:service:DesiredCount"
  schedule           = "cron(0 8 * * ? *)"  # 8 AM UTC

  scalable_target_action {
    min_capacity = 6
    max_capacity = 20
  }
}
```

## Certificate Renewal

Certificates issued by AWS Private CA need renewal before expiration:

```bash
# Renew certificate (using provided script)
cd ../../scripts
export CA_ARN="your-ca-arn"
./setup-certificates.sh

# Update secret in Secrets Manager
aws secretsmanager update-secret \
  --secret-id timestamp-authority/cert-chain \
  --secret-string file://certs/chain.crt.pem

# Force new deployment to pick up new certificate
aws ecs update-service \
  --cluster tsa-timestamp-authority \
  --service tsa-timestamp-authority \
  --force-new-deployment
```

Consider automating this with Lambda and EventBridge.

## Troubleshooting

### Service Won't Start

```bash
# Check service events
aws ecs describe-services \
  --cluster tsa-timestamp-authority \
  --services tsa-timestamp-authority \
  --query 'services[0].events[:10]'

# Check task logs
aws logs tail /ecs/tsa-timestamp-authority --follow
```

### Unhealthy Targets

```bash
# Check target health
aws elbv2 describe-target-health \
  --target-group-arn $(aws elbv2 describe-target-groups --names tsa-tsa-tg --query 'TargetGroups[0].TargetGroupArn' --output text)

# Verify security groups allow ALB -> ECS communication
# Verify health check endpoint is accessible
```

### KMS Permission Errors

```bash
# Test KMS access from task
aws ecs execute-command \
  --cluster tsa-timestamp-authority \
  --task <task-id> \
  --container timestamp-authority \
  --interactive \
  --command "/bin/sh"

# Inside container:
aws kms get-public-key --key-id $KMS_KEY_RESOURCE
```

### High Latency

- Check ALB target response time metrics
- Enable Container Insights for detailed metrics
- Consider increasing task CPU/memory
- Check for KMS API throttling

## Disaster Recovery

### Backup

- **KMS keys**: Automatically backed up by AWS
- **Certificate chain**: Versioned in Secrets Manager
- **Terraform state**: Use S3 backend with versioning
- **ECR images**: Enable image replication

### Multi-Region Deployment

Deploy to multiple regions for disaster recovery:

```bash
# Deploy to us-west-2
cd aws/terraform/ecs
terraform workspace new us-west-2
terraform apply -var="aws_region=us-west-2" -var-file=terraform.tfvars
```

Use Route53 health checks and failover routing.

## Cleanup

```bash
terraform destroy
```

Note: This will not delete:
- ECR images
- CloudWatch log data
- KMS keys
- Secrets Manager secrets

Delete these manually if needed.
