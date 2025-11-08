# AWS Deployment for Timestamp Authority

This directory contains AWS deployment configurations for the Sigstore Timestamp Authority.

## Quick Links

- **[Complete Deployment Guide](../AWS_DEPLOYMENT_GUIDE.md)** - Comprehensive step-by-step manual
- **[Lambda Deployment](./lambda/)** - AWS Lambda + API Gateway (serverless)
- **[ECS Fargate Deployment](./terraform/)** - AWS ECS with Terraform (container-based)
- **[Helper Scripts](./scripts/)** - Certificate generation and KMS setup utilities

## Deployment Options

### Option 1: AWS Lambda (Recommended for Cost)
**Best for:** Low to medium traffic, variable workloads

**Estimated cost:** $0.50 - $15/month

```bash
cd lambda
cp samconfig.toml.example samconfig.toml
# Edit samconfig.toml with your values
sam build
sam deploy --guided
```

### Option 2: AWS ECS Fargate (Recommended for High Availability)
**Best for:** High traffic, consistent workloads, low latency requirements

**Estimated cost:** $35 - $180/month

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars with your values
terraform init
terraform plan
terraform apply
```

## Prerequisites

- AWS CLI configured with credentials
- Docker installed and running
- For Lambda: AWS SAM CLI
- For ECS: Terraform

## Key Features

✅ **Single Root Certificate Support** - Use your Root CA directly without intermediate certificates
✅ **AWS KMS Integration** - Secure key management
✅ **Auto-scaling** - Scales with your traffic
✅ **High Availability** - Multi-AZ deployment
✅ **Cost-optimized** - Choose Lambda for low cost or ECS for performance
✅ **Production-ready** - Includes monitoring, logging, and security best practices

## Quick Start

### 1. Prepare Certificate

```bash
cd scripts
chmod +x create-root-cert.sh
./create-root-cert.sh
```

### 2. Setup AWS KMS

```bash
chmod +x setup-aws-kms.sh
./setup-aws-kms.sh
```

### 3. Upload to S3

```bash
aws s3 mb s3://timestamp-authority-config-$(aws sts get-caller-identity --query Account --output text)
aws s3 cp timestamp-root-chain.pem s3://timestamp-authority-config-YOUR_ACCOUNT_ID/certificates/root-chain.pem
```

### 4. Deploy

Choose Lambda or ECS and follow the instructions in the deployment guide.

## Architecture

### Lambda Architecture
```
Internet → API Gateway → Lambda → KMS
                               → S3 (Certs)
```

### ECS Architecture
```
Internet → ALB → ECS Fargate → KMS
                            → S3 (Certs)
```

## Documentation

- **[AWS_DEPLOYMENT_GUIDE.md](../AWS_DEPLOYMENT_GUIDE.md)** - Complete deployment manual
- **[Lambda template.yaml](./lambda/template.yaml)** - SAM template
- **[Terraform main.tf](./terraform/main.tf)** - Infrastructure as code
- **[Dockerfile.aws](../Dockerfile.aws)** - Optimized Docker image

## Support

For issues or questions:
- GitHub Issues: https://github.com/sigstore/timestamp-authority/issues
- Deployment Guide: See troubleshooting section in AWS_DEPLOYMENT_GUIDE.md

## Security

⚠️ **Important Security Notes:**
- Never commit private keys or certificates to Git
- Use AWS KMS for key management in production
- Enable CloudTrail for audit logging
- Follow security best practices in the deployment guide
