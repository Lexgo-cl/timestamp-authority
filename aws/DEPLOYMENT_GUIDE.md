# AWS Timestamp Authority Deployment Guide

This guide will help you deploy a production-ready RFC 3161 Timestamp Authority using AWS Private CA and AWS services.

## Table of Contents

1. [Overview](#overview)
2. [Architecture](#architecture)
3. [Prerequisites](#prerequisites)
4. [Quick Start](#quick-start)
5. [Detailed Setup](#detailed-setup)
6. [Deployment Options](#deployment-options)
7. [Operations](#operations)
8. [Cost Analysis](#cost-analysis)
9. [Security Considerations](#security-considerations)
10. [Troubleshooting](#troubleshooting)

---

## Overview

This solution modifies the Sigstore Timestamp Authority to work directly with AWS Private CA root certificates, eliminating the need for a two-layer certificate hierarchy. It leverages:

- **AWS KMS**: Asymmetric signing keys for timestamp tokens
- **AWS Private CA**: Issues timestamp authority certificates directly from root CA
- **AWS Lambda** or **ECS/Fargate**: Runs the timestamp service
- **IAM**: Manages permissions securely

### Key Benefits

✅ **Direct root CA usage** - No intermediate certificates required
✅ **Scalable** - Auto-scales from zero to thousands of requests
✅ **Cost-effective** - Pay only for what you use
✅ **Secure** - Private keys never leave AWS KMS
✅ **Compliant** - RFC 3161 and RFC 3628 compliant

---

## Architecture

### High-Level Architecture

```
┌─────────────┐
│   Client    │
└──────┬──────┘
       │ HTTPS
       ↓
┌─────────────────────────┐
│ API Gateway / ALB       │
└──────┬──────────────────┘
       │
       ↓
┌─────────────────────────┐       ┌──────────────┐
│ Lambda / ECS            │───────│  AWS KMS     │
│ Timestamp Authority     │ Sign  │ (Private Key)│
└──────┬──────────────────┘       └──────────────┘
       │ Get Cert
       ↓
┌─────────────────────────┐
│ AWS Private CA          │
│ (Certificate)           │
└─────────────────────────┘
```

### Component Responsibilities

| Component | Purpose | Cost |
|-----------|---------|------|
| **AWS KMS** | Stores private key, performs signing | $1/month + $0.03/10K requests |
| **AWS Private CA** | Issues timestamp authority certificate | $400/month (can use existing) |
| **Lambda** | Serverless compute for timestamp service | $0.20/1M requests + compute |
| **ECS/Fargate** | Container-based compute (alternative) | ~$30-150/month |
| **API Gateway/ALB** | HTTP endpoint | Varies |
| **S3/Secrets Manager** | Certificate chain storage | Negligible |

---

## Prerequisites

### Required AWS Resources

1. ✅ **AWS Account** with administrative access
2. ✅ **AWS Private CA** (existing or new)
   - Can be root or subordinate CA
   - Must be in ACTIVE status
3. ✅ **AWS CLI** installed and configured
4. ✅ **Terraform** >= 1.0 installed
5. ✅ **Docker** installed (for building images)
6. ✅ **Python 3** with pip (for certificate generation)

### Required Python Packages

```bash
pip install boto3 cryptography asn1crypto
```

### AWS Permissions Required

Your AWS user/role needs:
- `kms:CreateKey`, `kms:CreateAlias`, `kms:GetPublicKey`, `kms:Sign`
- `acm-pca:IssueCertificate`, `acm-pca:GetCertificate`, `acm-pca:GetCertificateAuthorityCertificate`
- `ecr:*` (for container registry)
- `lambda:*` or `ecs:*` (depending on deployment choice)
- `iam:CreateRole`, `iam:AttachRolePolicy`

---

## Quick Start

### Option A: Lambda Deployment (Recommended for < 100K req/day)

```bash
# 1. Clone and navigate
cd /home/user/timestamp-authority

# 2. Set up certificates
export AWS_REGION="us-east-1"
export CA_ARN="arn:aws:acm-pca:us-east-1:123456789012:certificate-authority/xxxxx"

cd aws/scripts
pip install boto3 cryptography asn1crypto
python3 generate_kms_csr.py \
    --key-id alias/timestamp-authority-signer \
    --region $AWS_REGION \
    --output tsa-csr.pem

# Issue certificate from Private CA
aws acm-pca issue-certificate \
    --certificate-authority-arn $CA_ARN \
    --csr file://tsa-csr.pem \
    --signing-algorithm SHA384WITHECDSA \
    --validity Value=365,Type=DAYS \
    --region $AWS_REGION

# 3. Build and deploy
cd ../..
aws/docker/build.sh --lambda

cd aws/terraform/lambda
terraform init
terraform apply

# 4. Test
curl $(terraform output -raw timestamp_endpoint)
```

### Option B: ECS Deployment (Recommended for high throughput)

```bash
# Steps 1-2 same as above

# 3. Build and deploy
cd ../..
aws/docker/build.sh --ecs-alpine

cd aws/terraform/ecs
terraform init
terraform apply

# 4. Test
curl $(terraform output -raw timestamp_endpoint)
```

---

## Detailed Setup

### Step 1: Create AWS KMS Key

The KMS key will be used to sign timestamp tokens.

```bash
# Create the KMS key
aws kms create-key \
    --description "Timestamp Authority Signing Key" \
    --key-usage SIGN_VERIFY \
    --customer-master-key-spec ECC_NIST_P384 \
    --region us-east-1

# Note the KeyId from output
export KMS_KEY_ID="<key-id>"

# Create an alias for easier reference
aws kms create-alias \
    --alias-name alias/timestamp-authority-signer \
    --target-key-id $KMS_KEY_ID \
    --region us-east-1
```

**Key Specifications:**
- **Algorithm**: ECC_NIST_P384 (recommended) or RSA_4096
- **Usage**: SIGN_VERIFY
- **Signing Algorithm**: ECDSA_SHA_384

### Step 2: Generate Certificate Signing Request (CSR)

The CSR must have the TIME_STAMPING extended key usage and be signed by the KMS key.

```bash
cd aws/scripts

# Install required Python packages
pip install boto3 cryptography asn1crypto

# Generate CSR
python3 generate_kms_csr.py \
    --key-id alias/timestamp-authority-signer \
    --region us-east-1 \
    --output tsa-csr.pem \
    --common-name "My Timestamp Authority" \
    --organization "My Organization" \
    --country "US"
```

**Verify the CSR:**
```bash
openssl req -in tsa-csr.pem -noout -text
```

You should see:
- `X509v3 Extended Key Usage: critical` with `Time Stamping`
- `X509v3 Key Usage: critical` with `Digital Signature`

### Step 3: Issue Certificate from AWS Private CA

```bash
export CA_ARN="arn:aws:acm-pca:region:account:certificate-authority/ca-id"

# Issue the certificate
CERT_ARN=$(aws acm-pca issue-certificate \
    --certificate-authority-arn $CA_ARN \
    --csr file://tsa-csr.pem \
    --signing-algorithm SHA384WITHECDSA \
    --validity Value=365,Type=DAYS \
    --region us-east-1 \
    --query 'CertificateArn' \
    --output text)

echo "Certificate ARN: $CERT_ARN"

# Wait a few seconds for certificate to be issued
sleep 5

# Get the issued certificate
aws acm-pca get-certificate \
    --certificate-authority-arn $CA_ARN \
    --certificate-arn $CERT_ARN \
    --region us-east-1 \
    --query 'Certificate' \
    --output text > tsa-cert.pem

# Get the CA certificate
aws acm-pca get-certificate-authority-certificate \
    --certificate-authority-arn $CA_ARN \
    --region us-east-1 \
    --query 'Certificate' \
    --output text > ca-cert.pem

# Create certificate chain (leaf + CA)
cat tsa-cert.pem ca-cert.pem > chain.crt.pem

echo "Certificate chain created: chain.crt.pem"
```

**Verify the certificate:**
```bash
openssl x509 -in tsa-cert.pem -noout -text | grep -A5 "Extended Key Usage"
openssl verify -CAfile ca-cert.pem tsa-cert.pem
```

### Step 4: Store Certificate Chain

Choose one of these options:

#### Option A: AWS Secrets Manager (Recommended)

```bash
aws secretsmanager create-secret \
    --name timestamp-authority/cert-chain \
    --description "Timestamp Authority Certificate Chain" \
    --secret-string file://chain.crt.pem \
    --region us-east-1

# Note the ARN
export CERT_SECRET_ARN="<secret-arn>"
```

#### Option B: S3 Bucket

```bash
# Create bucket
aws s3 mb s3://my-tsa-certs-$(aws sts get-caller-identity --query Account --output text)

# Enable versioning
aws s3api put-bucket-versioning \
    --bucket my-tsa-certs-$(aws sts get-caller-identity --query Account --output text) \
    --versioning-configuration Status=Enabled

# Upload chain
aws s3 cp chain.crt.pem s3://my-tsa-certs-$(aws sts get-caller-identity --query Account --output text)/chain.crt.pem

export CERT_S3_BUCKET="my-tsa-certs-$(aws sts get-caller-identity --query Account --output text)"
```

### Step 5: Build Container Image

```bash
cd /home/user/timestamp-authority

# Build for Lambda
./aws/docker/build.sh --lambda --tag v1.0.0

# OR build for ECS
./aws/docker/build.sh --ecs-alpine --tag v1.0.0

# Image will be pushed to ECR automatically
# Note the image URI from output
export IMAGE_URI="<ecr-image-uri>"
```

### Step 6: Deploy with Terraform

#### For Lambda:

```bash
cd aws/terraform/lambda

terraform init

# Create terraform.tfvars
cat > terraform.tfvars <<EOF
aws_region                   = "us-east-1"
environment                  = "prod"
prefix                       = "tsa"
container_image_uri          = "$IMAGE_URI"
kms_key_arn                  = "arn:aws:kms:us-east-1:123456789012:key/$KMS_KEY_ID"
certificate_chain_secret_arn = "$CERT_SECRET_ARN"
use_lambda_function_url      = true
lambda_memory_size           = 512
EOF

terraform plan
terraform apply

# Save endpoint
export TSA_ENDPOINT=$(terraform output -raw timestamp_endpoint)
echo "Timestamp Authority endpoint: $TSA_ENDPOINT"
```

#### For ECS:

```bash
cd aws/terraform/ecs

terraform init

# Create terraform.tfvars
cat > terraform.tfvars <<EOF
aws_region                   = "us-east-1"
environment                  = "prod"
prefix                       = "tsa"
vpc_id                       = "vpc-xxxxx"  # Your VPC ID
container_image_uri          = "$IMAGE_URI"
kms_key_arn                  = "arn:aws:kms:us-east-1:123456789012:key/$KMS_KEY_ID"
certificate_chain_secret_arn = "$CERT_SECRET_ARN"
task_cpu                     = "512"
task_memory                  = "1024"
desired_count                = 2
use_fargate_spot             = true
EOF

terraform plan
terraform apply

# Save endpoint
export TSA_ENDPOINT=$(terraform output -raw timestamp_endpoint)
echo "Timestamp Authority endpoint: $TSA_ENDPOINT"
```

### Step 7: Test the Deployment

```bash
# Get certificate chain
curl "${TSA_ENDPOINT%timestamp}certchain" > ts_chain.pem

# Create test data
echo "test data" > test.txt

# Request timestamp (JSON format)
curl -X POST "$TSA_ENDPOINT" \
    -H "Content-Type: application/json" \
    -d '{
        "artifactHash": "'$(openssl dgst -sha256 -binary test.txt | base64)'",
        "hashAlgorithm": "sha256",
        "certificates": true
    }' \
    -o timestamp.tsr

# Verify timestamp
openssl ts -verify -in timestamp.tsr -data test.txt -CAfile ts_chain.pem -untrusted ts_chain.pem

# Should output: "Verification: OK"
```

#### Advanced Testing with OpenSSL

```bash
# Create timestamp request with OpenSSL
openssl ts -query -data test.txt -cert -sha256 -out request.tsq

# Request timestamp
curl -X POST "$TSA_ENDPOINT" \
    -H "Content-Type: application/timestamp-query" \
    --data-binary @request.tsq \
    -o response.tsr

# Verify
openssl ts -verify -in response.tsr -data test.txt -CAfile ts_chain.pem -untrusted ts_chain.pem

# Inspect timestamp
openssl ts -reply -in response.tsr -text
```

---

## Deployment Options

### Lambda vs ECS Comparison

| Feature | Lambda | ECS/Fargate |
|---------|--------|-------------|
| **Best for** | <100K req/day, variable load | High throughput, consistent load |
| **Cold start** | 500ms - 1s | None (always warm) |
| **Latency** | 100-500ms | 50-100ms |
| **Cost (low volume)** | $1-5/month | $30-50/month |
| **Cost (high volume)** | Scales linearly | More cost-effective at scale |
| **Scaling** | Automatic (0-1000s) | Automatic (2-100s) |
| **Setup complexity** | Simple | Moderate (requires VPC) |
| **Monitoring** | CloudWatch | CloudWatch + Container Insights |
| **Custom domain** | Requires CloudFront | Native ALB support |

### When to Choose Lambda

- ✅ Variable or unpredictable traffic
- ✅ Low to medium request volume
- ✅ Cost optimization is priority
- ✅ Quick setup required
- ✅ Serverless infrastructure preferred

### When to Choose ECS/Fargate

- ✅ High request volume (>100K/day)
- ✅ Consistent latency requirements (<100ms)
- ✅ Complex networking (VPC, private subnets)
- ✅ Custom domains with ACM certificates
- ✅ Container-based workflows

---

## Operations

### Monitoring

#### CloudWatch Metrics

**Lambda:**
- Invocations: Number of requests
- Duration: Response time
- Errors: Failed requests
- Throttles: Rate-limited requests

**ECS:**
- CPUUtilization: Task CPU usage
- MemoryUtilization: Task memory usage
- TargetResponseTime: ALB latency
- HealthyHostCount: Number of healthy tasks

#### CloudWatch Logs

```bash
# Tail Lambda logs
aws logs tail /aws/lambda/tsa-timestamp-authority --follow

# Tail ECS logs
aws logs tail /ecs/tsa-timestamp-authority --follow

# Filter for errors
aws logs tail /aws/lambda/tsa-timestamp-authority --filter-pattern ERROR --follow
```

#### CloudWatch Alarms

Create alarms for critical metrics:

```bash
# High error rate alarm
aws cloudwatch put-metric-alarm \
    --alarm-name tsa-high-errors \
    --alarm-description "Timestamp Authority high error rate" \
    --metric-name Errors \
    --namespace AWS/Lambda \
    --statistic Sum \
    --period 300 \
    --evaluation-periods 1 \
    --threshold 10 \
    --comparison-operator GreaterThanThreshold \
    --dimensions Name=FunctionName,Value=tsa-timestamp-authority
```

### Certificate Renewal

Certificates must be renewed before expiration. See [Certificate Renewal Guide](scripts/CERTIFICATE_RENEWAL.md).

**Quick renewal:**
```bash
cd aws/scripts
./renew-certificate.sh --ca-arn $CA_ARN --region us-east-1
```

### Scaling

#### Lambda
Auto-scales automatically. Configure reserved concurrency if needed:

```bash
aws lambda put-function-concurrency \
    --function-name tsa-timestamp-authority \
    --reserved-concurrent-executions 100
```

#### ECS
Auto-scaling is configured via Terraform. Manual scaling:

```bash
aws ecs update-service \
    --cluster tsa-timestamp-authority \
    --service tsa-timestamp-authority \
    --desired-count 5
```

### Updates

#### Update Container Image

```bash
# Build new image
./aws/docker/build.sh --ecs-alpine --tag v1.1.0

# For Lambda
aws lambda update-function-code \
    --function-name tsa-timestamp-authority \
    --image-uri <new-image-uri>

# For ECS
aws ecs update-service \
    --cluster tsa-timestamp-authority \
    --service tsa-timestamp-authority \
    --force-new-deployment
```

### Backup and Disaster Recovery

**What to backup:**
- ✅ KMS key ID (keys are automatically backed up by AWS)
- ✅ Certificate chain (versioned in Secrets Manager/S3)
- ✅ Terraform state (use S3 backend with versioning)
- ✅ Configuration files

**Disaster recovery:**
1. KMS keys are regional but can be replicated
2. Deploy to multiple regions for HA
3. Use Route53 health checks for automatic failover

---

## Cost Analysis

### Lambda Deployment Cost Breakdown

**Assumptions:**
- 10,000 requests/month
- 512 MB memory
- 1 second average duration

| Service | Cost |
|---------|------|
| Lambda requests | $0.02 |
| Lambda compute | $0.08 |
| KMS | $1.00 |
| KMS operations | $0.03 |
| CloudWatch Logs | $0.50 |
| **Total** | **~$1.63/month** |

**At 100K requests/month:** ~$10/month
**At 1M requests/month:** ~$100/month

### ECS Deployment Cost Breakdown

**Assumptions:**
- 2 tasks (0.5 vCPU, 1GB RAM each)
- Fargate Spot pricing
- 730 hours/month

| Service | Cost |
|---------|------|
| Fargate Spot (2 tasks) | $11.00 |
| Application Load Balancer | $16.20 |
| KMS | $1.00 |
| CloudWatch Logs | $0.50 |
| **Total** | **~$28.70/month** |

**With Standard Fargate:** ~$52/month
**With 4 tasks (HA):** ~$70-90/month

### AWS Private CA Cost

- **Monthly:** $400/month per CA
- **Certificates:** $0.75 per certificate issued

**Note:** If you already have an AWS Private CA, there's no additional cost beyond certificate issuance.

---

## Security Considerations

### Best Practices

1. **KMS Key Policy**
   - Restrict access to specific IAM roles
   - Enable key rotation
   - Use CloudTrail for audit logging

2. **Network Security**
   - Use VPC endpoints for AWS service communication
   - Enable VPC Flow Logs
   - Restrict security groups to minimum required

3. **Certificate Management**
   - Store certificates in Secrets Manager (encrypted)
   - Enable automatic rotation alerts
   - Monitor certificate expiration

4. **API Security**
   - Use HTTPS (ACM certificates)
   - Implement rate limiting
   - Consider API keys or IAM authentication
   - Enable AWS WAF for DDoS protection

5. **Logging and Monitoring**
   - Enable CloudTrail for all API calls
   - Set up CloudWatch alarms
   - Export logs to S3 for long-term retention
   - Use AWS Security Hub

### Compliance

This deployment helps meet:
- RFC 3161 (Timestamp Protocol)
- RFC 3628 (Timestamp Policy)
- SOC 2 (with appropriate AWS configurations)
- ISO 27001 (with appropriate AWS configurations)

---

## Troubleshooting

### Common Issues

#### 1. Certificate Verification Failed

**Symptoms:** `openssl ts -verify` fails

**Causes:**
- Certificate chain order incorrect
- Missing intermediate certificates
- EKU not set correctly

**Solution:**
```bash
# Verify certificate chain
openssl verify -CAfile ca-cert.pem tsa-cert.pem

# Check EKU
openssl x509 -in tsa-cert.pem -noout -text | grep -A3 "Extended Key Usage"

# Regenerate if needed
cd aws/scripts
python3 generate_kms_csr.py --key-id alias/timestamp-authority-signer
```

#### 2. KMS Permission Denied

**Symptoms:** "AccessDeniedException" in logs

**Solution:**
```bash
# Check KMS key policy
aws kms get-key-policy --key-id alias/timestamp-authority-signer --policy-name default

# Update policy to allow Lambda/ECS role
aws kms put-key-policy --key-id alias/timestamp-authority-signer --policy-name default --policy file://kms-policy.json
```

#### 3. Lambda Cold Start Timeout

**Symptoms:** First requests timeout

**Solution:**
- Increase Lambda timeout (30s)
- Use provisioned concurrency
- Switch to ECS for consistent latency

#### 4. ECS Tasks Unhealthy

**Symptoms:** Tasks fail health checks

**Solution:**
```bash
# Check task logs
aws logs tail /ecs/tsa-timestamp-authority --follow

# Verify security groups allow ALB -> ECS traffic
# Verify certificate chain is accessible
```

### Getting Help

- **AWS Support:** For AWS-specific issues
- **Sigstore Community:** For timestamp-authority code issues
- **GitHub Issues:** For this deployment solution

---

## Next Steps

1. ✅ **Set up monitoring** - CloudWatch alarms and dashboards
2. ✅ **Configure backups** - Terraform state, certificates
3. ✅ **Enable HTTPS** - ACM certificates for production
4. ✅ **Set up CI/CD** - Automate deployments
5. ✅ **Plan certificate renewal** - Calendar reminders, automation
6. ✅ **Document for your team** - Internal procedures

---

## Appendix

### Useful Commands

```bash
# Check KMS key info
aws kms describe-key --key-id alias/timestamp-authority-signer

# List Lambda functions
aws lambda list-functions --query 'Functions[?starts_with(FunctionName, `tsa`)].FunctionName'

# List ECS tasks
aws ecs list-tasks --cluster tsa-timestamp-authority

# Get ALB DNS
aws elbv2 describe-load-balancers --names tsa-tsa-alb --query 'LoadBalancers[0].DNSName' --output text

# Test timestamp endpoint
curl -I https://your-tsa-endpoint/api/v1/timestamp/certchain
```

### References

- [RFC 3161 - Timestamp Protocol](https://tools.ietf.org/html/rfc3161)
- [RFC 3628 - Timestamp Policy](https://tools.ietf.org/html/rfc3628)
- [AWS Private CA Documentation](https://docs.aws.amazon.com/privateca/)
- [AWS KMS Documentation](https://docs.aws.amazon.com/kms/)
- [Sigstore Timestamp Authority](https://github.com/sigstore/timestamp-authority)
