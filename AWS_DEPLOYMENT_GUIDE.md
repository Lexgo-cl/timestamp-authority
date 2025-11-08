# AWS Deployment Guide for Timestamp Authority

## Overview

This guide provides step-by-step instructions for deploying the Sigstore Timestamp Authority to AWS using either:
- **AWS Lambda** (Serverless, most cost-effective for low-medium traffic)
- **AWS ECS Fargate** (Container-based, better for high traffic and predictable workloads)

Both options support using a **Root CA certificate directly** without requiring intermediate certificates.

## Table of Contents

1. [Prerequisites](#prerequisites)
2. [Architecture Overview](#architecture-overview)
3. [Cost Estimation](#cost-estimation)
4. [Quick Start](#quick-start)
5. [Detailed Setup](#detailed-setup)
   - [Step 1: Prepare Root Certificate](#step-1-prepare-root-certificate)
   - [Step 2: Setup AWS KMS](#step-2-setup-aws-kms)
   - [Step 3: Create S3 Configuration Bucket](#step-3-create-s3-configuration-bucket)
   - [Step 4: Deploy Application](#step-4-deploy-application)
6. [Deployment Options](#deployment-options)
   - [Option A: Lambda Deployment](#option-a-lambda-deployment-recommended-for-low-cost)
   - [Option B: ECS Fargate Deployment](#option-b-ecs-fargate-deployment-recommended-for-high-availability)
7. [Configuration](#configuration)
8. [Testing](#testing)
9. [Monitoring and Maintenance](#monitoring-and-maintenance)
10. [Troubleshooting](#troubleshooting)
11. [Security Best Practices](#security-best-practices)

---

## Prerequisites

### Required Tools

- **AWS CLI** (v2.x): [Installation Guide](https://aws.amazon.com/cli/)
- **Docker**: [Installation Guide](https://docs.docker.com/get-docker/)
- **OpenSSL**: For certificate generation (usually pre-installed on Linux/macOS)

For Lambda deployment:
- **AWS SAM CLI**: [Installation Guide](https://docs.aws.amazon.com/serverless-application-model/latest/developerguide/install-sam-cli.html)

For ECS Fargate deployment:
- **Terraform** (v1.0+): [Installation Guide](https://learn.hashicorp.com/tutorials/terraform/install-cli)

### AWS Requirements

- AWS Account with appropriate permissions
- AWS CLI configured with credentials: `aws configure`
- Existing VPC with subnets (for ECS Fargate option)

### Verify Prerequisites

```bash
# Check AWS CLI
aws --version
aws sts get-caller-identity

# Check Docker
docker --version

# Check OpenSSL
openssl version

# For Lambda: Check SAM CLI
sam --version

# For ECS: Check Terraform
terraform --version
```

---

## Architecture Overview

### Lambda Architecture

```
Internet → API Gateway → Lambda Function → AWS KMS
                                        ↓
                                       S3 (Cert Chain)
```

**Benefits:**
- Serverless, no infrastructure management
- Pay per request (very cost-effective)
- Auto-scaling built-in
- Cold start: ~1-2 seconds

**Best for:**
- Low to medium traffic (< 1000 requests/minute)
- Variable/unpredictable workload
- Budget-conscious deployments

### ECS Fargate Architecture

```
Internet → ALB → ECS Fargate Tasks → AWS KMS
                                   ↓
                                  S3 (Cert Chain)
```

**Benefits:**
- Consistent low-latency response
- Better for high throughput
- More control over resources
- No cold starts

**Best for:**
- High traffic (> 1000 requests/minute)
- Latency-sensitive applications
- Predictable workloads

---

## Cost Estimation

### Lambda Deployment (Recommended for Cost)

**Monthly estimates for different load levels:**

| Traffic Level | Requests/Month | Estimated Cost |
|--------------|----------------|----------------|
| Low | 100,000 | $0.50 - $2 |
| Medium | 1,000,000 | $4 - $15 |
| High | 10,000,000 | $40 - $140 |

**Cost breakdown:**
- Lambda invocations: $0.20 per 1M requests
- Lambda duration: $0.0000166667 per GB-second
- API Gateway: $3.50 per 1M requests
- KMS: $0.03 per 10,000 requests
- S3/CloudWatch: <$1/month

**Free tier includes:**
- 1M Lambda requests/month
- 400,000 GB-seconds compute time/month

### ECS Fargate Deployment

**Monthly estimates:**

| Configuration | vCPU | Memory | Cost/Month |
|--------------|------|--------|------------|
| Minimal (2 tasks) | 0.5 | 1 GB | $35 - $45 |
| Standard (2 tasks) | 1.0 | 2 GB | $70 - $90 |
| High Availability (4 tasks) | 1.0 | 2 GB | $140 - $180 |

**Cost breakdown:**
- Fargate tasks: ~$0.04/hour per vCPU + $0.004/hour per GB memory
- Application Load Balancer: ~$16/month + data transfer
- KMS: $0.03 per 10,000 requests
- NAT Gateway (if using private subnets): ~$32/month

---

## Quick Start

### For Lambda (5 minutes)

```bash
# 1. Clone and navigate to repo
cd timestamp-authority

# 2. Create root certificate
chmod +x aws/scripts/create-root-cert.sh
./aws/scripts/create-root-cert.sh

# 3. Setup AWS KMS
chmod +x aws/scripts/setup-aws-kms.sh
./aws/scripts/setup-aws-kms.sh

# 4. Create S3 bucket and upload certificate
aws s3 mb s3://my-timestamp-config-$(aws sts get-caller-identity --query Account --output text)
aws s3 cp timestamp-root-chain.pem s3://my-timestamp-config-<account-id>/certificates/root-chain.pem

# 5. Build and deploy with SAM
cd aws/lambda
cp samconfig.toml.example samconfig.toml
# Edit samconfig.toml with your values
sam build
sam deploy --guided
```

### For ECS Fargate (10 minutes)

```bash
# 1-3. Same as Lambda above

# 4. Navigate to Terraform directory
cd aws/terraform

# 5. Configure Terraform
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars with your values

# 6. Deploy infrastructure
terraform init
terraform plan
terraform apply

# 7. Build and push Docker image
aws ecr get-login-password --region us-east-1 | docker login --username AWS --password-stdin <account-id>.dkr.ecr.us-east-1.amazonaws.com
docker build -t timestamp-authority:latest -f Dockerfile.aws --target production .
docker tag timestamp-authority:latest <ecr-repository-url>:latest
docker push <ecr-repository-url>:latest

# 8. Update ECS service
aws ecs update-service --cluster timestamp-authority-production --service timestamp-authority-production --force-new-deployment --region us-east-1
```

---

## Detailed Setup

### Step 1: Prepare Root Certificate

The modified timestamp authority now supports using a Root CA certificate directly for signing timestamps.

#### Option 1: Use Existing Root Certificate

If you already have a Root CA certificate, ensure it has:
- **CA flag**: `basicConstraints = CA:TRUE`
- **Key Usage**: `digitalSignature, keyCertSign`
- **Extended Key Usage**: `timeStamping`

Convert to PEM format if needed:
```bash
openssl x509 -inform DER -in root.cer -out root.pem
```

#### Option 2: Generate New Root Certificate

Use the provided script:

```bash
cd aws/scripts
chmod +x create-root-cert.sh
./create-root-cert.sh
```

Follow the prompts to customize your certificate. The script will create:
- `timestamp-root.key` - Private key (keep secure!)
- `timestamp-root.crt` - Root certificate
- `timestamp-root-chain.pem` - Certificate chain file (for upload)

**Verify the certificate:**
```bash
openssl x509 -in timestamp-root.crt -text -noout | grep -A5 "Extended Key Usage"
```

Should show: `X509v3 Extended Key Usage: critical, Time Stamping`

#### Option 3: Import Key to AWS KMS (Recommended)

For production use, import your key to AWS KMS:

```bash
# Create wrapping key
aws kms create-key --region us-east-1 --key-usage ENCRYPT_DECRYPT

# Get wrapping public key
WRAP_KEY_ARN="<wrapping-key-arn>"
aws kms get-parameters-for-import \
    --key-id $WRAP_KEY_ARN \
    --wrapping-algorithm RSAES_OAEP_SHA_256 \
    --wrapping-key-spec RSA_2048 \
    --region us-east-1 \
    --output text --query 'ImportToken' > /tmp/import-token.b64

aws kms get-parameters-for-import \
    --key-id $WRAP_KEY_ARN \
    --wrapping-algorithm RSAES_OAEP_SHA_256 \
    --wrapping-key-spec RSA_2048 \
    --region us-east-1 \
    --output text --query 'PublicKey' > /tmp/wrapping-key.b64

# Wrap your private key
base64 -d /tmp/wrapping-key.b64 > /tmp/wrapping-key.bin
base64 -d /tmp/import-token.b64 > /tmp/import-token.bin

openssl pkeyutl -encrypt \
    -in timestamp-root.key \
    -out /tmp/wrapped-key.bin \
    -inkey /tmp/wrapping-key.bin \
    -keyform DER \
    -pubin \
    -pkeyopt rsa_padding_mode:oaep \
    -pkeyopt rsa_oaep_md:sha256

# Import to KMS
aws kms import-key-material \
    --key-id $WRAP_KEY_ARN \
    --encrypted-key-material fileb:///tmp/wrapped-key.bin \
    --import-token fileb:///tmp/import-token.bin \
    --expiration-model KEY_MATERIAL_DOES_NOT_EXPIRE \
    --region us-east-1
```

---

### Step 2: Setup AWS KMS

#### Automated Setup (Recommended)

Use the provided script to create a KMS signing key:

```bash
cd aws/scripts
chmod +x setup-aws-kms.sh
./setup-aws-kms.sh
```

The script will:
1. Create an asymmetric KMS signing key
2. Set up a key alias
3. Export the public key
4. Save configuration details

**Output will include:**
- KMS Key ID
- KMS Key ARN
- Resource URI (e.g., `awskms:///arn:aws:kms:...`)

Save these values - you'll need them for deployment!

#### Manual Setup

```bash
# Create KMS key
aws kms create-key \
    --region us-east-1 \
    --key-spec RSA_4096 \
    --key-usage SIGN_VERIFY \
    --description "Timestamp Authority Signing Key" \
    --output json > kms-key.json

KEY_ID=$(jq -r '.KeyMetadata.KeyId' kms-key.json)
KEY_ARN=$(jq -r '.KeyMetadata.Arn' kms-key.json)

echo "Key ID: $KEY_ID"
echo "Key ARN: $KEY_ARN"

# Create alias
aws kms create-alias \
    --alias-name alias/timestamp-authority \
    --target-key-id $KEY_ID \
    --region us-east-1

# Get public key
aws kms get-public-key \
    --key-id $KEY_ID \
    --region us-east-1 \
    --output json > kms-public-key.json
```

#### Generate Certificate for KMS Key

If you created a new KMS key, you need to generate a certificate for it:

```bash
# Extract public key
jq -r '.PublicKey' kms-public-key.json | base64 -d | \
    openssl pkey -pubin -inform DER -outform PEM > kms-public.pem

# Create CSR
openssl req -new -key kms-public.pem -keyform PEM -pubkey \
    -subj "/C=US/ST=State/L=City/O=MyOrg/OU=TSA/CN=Timestamp Authority" \
    -out timestamp.csr

# Self-sign the certificate with timestamping EKU
openssl x509 -req -in timestamp.csr -signkey kms-public.pem \
    -days 3650 -out timestamp-kms.crt \
    -extfile <(printf "extendedKeyUsage=critical,timeStamping\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,digitalSignature,keyCertSign")

# Create chain file
cat timestamp-kms.crt > timestamp-kms-chain.pem
```

---

### Step 3: Create S3 Configuration Bucket

Create an S3 bucket to store your certificate chain and configuration:

```bash
# Get your AWS account ID
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)

# Create bucket
BUCKET_NAME="timestamp-authority-config-${ACCOUNT_ID}"
aws s3 mb s3://${BUCKET_NAME} --region us-east-1

# Enable versioning
aws s3api put-bucket-versioning \
    --bucket ${BUCKET_NAME} \
    --versioning-configuration Status=Enabled

# Block public access
aws s3api put-public-access-block \
    --bucket ${BUCKET_NAME} \
    --public-access-block-configuration \
    "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"

# Upload certificate chain
aws s3 cp timestamp-root-chain.pem s3://${BUCKET_NAME}/certificates/root-chain.pem

# Optional: Upload NTP configuration
aws s3 cp pkg/ntpmonitor/ntpsync.yaml s3://${BUCKET_NAME}/config/ntpsync.yaml

# Verify upload
aws s3 ls s3://${BUCKET_NAME}/certificates/
```

**Save this bucket name** - you'll need it for deployment configuration!

---

### Step 4: Deploy Application

Choose your deployment method:

---

## Deployment Options

### Option A: Lambda Deployment (Recommended for Low Cost)

#### Prerequisites
- AWS SAM CLI installed
- Docker running

#### Steps

1. **Navigate to Lambda directory:**
```bash
cd aws/lambda
```

2. **Configure deployment:**
```bash
cp samconfig.toml.example samconfig.toml
```

Edit `samconfig.toml` and update:
- `stack_name`: Your CloudFormation stack name
- `KMSKeyArn`: From Step 2
- `CertificateChainS3Bucket`: From Step 3
- `CertificateChainS3Key`: Path to your cert in S3 (e.g., `certificates/root-chain.pem`)

3. **Build the application:**
```bash
sam build --use-container
```

This will:
- Build the Go application
- Create Docker image with Lambda Web Adapter
- Package everything for deployment

4. **Deploy:**

For first-time deployment:
```bash
sam deploy --guided
```

Follow the prompts:
- Stack Name: `timestamp-authority-prod`
- AWS Region: `us-east-1` (or your preferred region)
- Parameter Environment: `production`
- Parameter KMSKeyArn: `<your-kms-key-arn>`
- Parameter CertificateChainS3Bucket: `<your-bucket-name>`
- Parameter CertificateChainS3Key: `certificates/root-chain.pem`
- Allow SAM CLI IAM role creation: `Y`
- Save arguments to config: `Y`

For subsequent deployments:
```bash
sam deploy
```

5. **Get endpoint URL:**
```bash
aws cloudformation describe-stacks \
    --stack-name timestamp-authority-prod \
    --query 'Stacks[0].Outputs[?OutputKey==`TimestampAPIEndpoint`].OutputValue' \
    --output text
```

#### Update Lambda Function

To update after code changes:
```bash
sam build --use-container
sam deploy
```

#### Lambda Deployment Architecture

```
┌─────────────────────────────────────────────────┐
│              API Gateway (REST API)             │
│  /api/v1/timestamp (POST)                       │
│  /api/v1/timestamp/certchain (GET)              │
└─────────────────┬───────────────────────────────┘
                  │
         ┌────────▼────────┐
         │ Lambda Function │
         │  (512MB, 30s)   │
         │  Web Adapter    │
         └────────┬────────┘
                  │
      ┌───────────┴───────────┐
      │                       │
┌─────▼──────┐         ┌──────▼─────┐
│  AWS KMS   │         │     S3     │
│  Signing   │         │ Cert Chain │
└────────────┘         └────────────┘
```

---

### Option B: ECS Fargate Deployment (Recommended for High Availability)

#### Prerequisites
- Terraform installed
- Docker running
- Existing VPC with public and private subnets

#### Steps

1. **Navigate to Terraform directory:**
```bash
cd aws/terraform
```

2. **Configure Terraform:**
```bash
cp terraform.tfvars.example terraform.tfvars
```

Edit `terraform.tfvars` and update all required values:

```hcl
# Network (REQUIRED - use your existing VPC)
vpc_id = "vpc-xxxxxxxxxxxxx"
private_subnet_ids = ["subnet-xxxxx", "subnet-yyyyy"]
public_subnet_ids  = ["subnet-zzzzz", "subnet-aaaaa"]

# KMS
kms_key_arn = "arn:aws:kms:us-east-1:123456789012:key/xxx"

# S3
certificate_chain_s3_bucket = "timestamp-authority-config-123456789012"
certificate_chain_s3_key    = "certificates/root-chain.pem"

# Scaling
desired_count = 2
cpu           = 512
memory        = 1024
```

3. **Initialize Terraform:**
```bash
terraform init
```

4. **Preview changes:**
```bash
terraform plan
```

Review the output carefully. Terraform will create:
- ECR repository
- ECS cluster
- ECS service with Fargate tasks
- Application Load Balancer
- Security groups
- IAM roles
- CloudWatch log groups
- Auto-scaling policies

5. **Apply infrastructure:**
```bash
terraform apply
```

Type `yes` to confirm.

6. **Build and push Docker image:**

```bash
# Get ECR URL from Terraform output
ECR_URL=$(terraform output -raw ecr_repository_url)
REGION="us-east-1"  # or your region
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)

# Login to ECR
aws ecr get-login-password --region $REGION | \
    docker login --username AWS --password-stdin ${ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com

# Build image
cd ../../  # Back to repo root
docker build -t timestamp-authority:latest \
    -f Dockerfile.aws \
    --target production .

# Tag image
docker tag timestamp-authority:latest ${ECR_URL}:latest
docker tag timestamp-authority:latest ${ECR_URL}:$(git rev-parse --short HEAD)

# Push images
docker push ${ECR_URL}:latest
docker push ${ECR_URL}:$(git rev-parse --short HEAD)
```

7. **Deploy to ECS:**

```bash
cd aws/terraform

# Get cluster and service names
CLUSTER=$(terraform output -raw ecs_cluster_name)
SERVICE=$(terraform output -raw ecs_service_name)

# Force new deployment (pulls latest image)
aws ecs update-service \
    --cluster $CLUSTER \
    --service $SERVICE \
    --force-new-deployment \
    --region us-east-1
```

8. **Get ALB endpoint:**
```bash
terraform output alb_dns_name
```

#### ECS Task Definition Customization

The Terraform module creates a task definition, but you may need to customize it. Edit the container command in `aws/terraform/main.tf`:

```hcl
command = [
  "serve",
  "--port", "3000",
  "--timestamp-signer", "kms",
  "--kms-key-resource", "awskms:///${var.kms_key_arn}",
  "--certificate-chain-path", "/tmp/chain.pem",
  # Add more options as needed
]
```

**Note:** You'll need to implement init container or entrypoint script to download the cert chain from S3 to `/tmp/chain.pem`.

#### Add S3 Download Init Container

Create an init container configuration to download certificates. Edit the task definition:

```json
{
  "name": "s3-downloader",
  "image": "amazon/aws-cli:latest",
  "essential": false,
  "command": [
    "s3",
    "cp",
    "s3://BUCKET/certificates/root-chain.pem",
    "/certs/chain.pem"
  ],
  "mountPoints": [
    {
      "sourceVolume": "certs",
      "containerPath": "/certs"
    }
  ]
}
```

#### ECS Deployment Architecture

```
┌──────────────────────────────────────────────────┐
│     Application Load Balancer (Public)          │
│  https://timestamp-authority.example.com         │
└──────────────────┬───────────────────────────────┘
                   │
    ┌──────────────┴──────────────┐
    │                             │
┌───▼─────────────┐   ┌───────────▼──┐
│ ECS Task (AZ-1) │   │ ECS Task (AZ-2)│
│ Fargate 0.5 vCPU│   │ Fargate 0.5 vCPU│
│ 1GB RAM         │   │ 1GB RAM         │
└───┬─────────────┘   └───────────┬───┘
    │                             │
    └──────────────┬──────────────┘
                   │
       ┌───────────┴───────────┐
       │                       │
 ┌─────▼──────┐         ┌──────▼─────┐
 │  AWS KMS   │         │     S3     │
 │  Signing   │         │ Cert Chain │
 └────────────┘         └────────────┘
```

---

## Configuration

### Environment Variables

Both Lambda and ECS support these environment variables:

| Variable | Description | Default | Required |
|----------|-------------|---------|----------|
| `PORT` | HTTP server port | `3000` (ECS), `8080` (Lambda) | No |
| `LOG_LEVEL` | Logging level | `info` | No |
| `AWS_REGION` | AWS region | Auto-detected | No |

### Command-Line Arguments

The timestamp-server accepts these arguments:

```bash
timestamp-server serve [flags]

Flags:
  --port int                      Port to listen on (default 3000)
  --timestamp-signer string       Signer type: kms, tink, memory, file (default "memory")
  --kms-key-resource string       KMS key resource URI (awskms:///, gcpkms:///)
  --certificate-chain-path string Path to certificate chain PEM file
  --ntp-monitoring string         Path to NTP monitoring config
  --timestamp-signer-hash string  Hash algorithm: sha256, sha384, sha512 (default "sha256")
```

### KMS Key Resource Format

AWS KMS keys can be specified in multiple formats:

```bash
# With key ID
awskms:///12345678-1234-1234-1234-123456789012

# With key ARN
awskms:///arn:aws:kms:us-east-1:123456789012:key/12345678-1234-1234-1234-123456789012

# With alias
awskms:///alias/timestamp-authority
```

### Certificate Chain Requirements

For single Root certificate mode (enabled in this version):

1. **Single Certificate File:** PEM file with one certificate
2. **Certificate Requirements:**
   - Must be a CA certificate (`basicConstraints: CA:TRUE`)
   - Must have `timeStamping` Extended Key Usage
   - Must have `digitalSignature` Key Usage
   - Public key must match KMS signing key

**Verify your certificate:**
```bash
openssl x509 -in root-chain.pem -text -noout | grep -A2 "X509v3 Basic Constraints"
openssl x509 -in root-chain.pem -text -noout | grep -A2 "X509v3 Extended Key Usage"
```

### NTP Monitoring (Optional)

NTP monitoring ensures clock accuracy. Create `ntpsync.yaml`:

```yaml
servers:
  - time.google.com
  - time.apple.com
  - time.cloudflare.com
  - time.nist.gov
max_drift: 6s
check_interval: 1m
min_servers: 3
```

Upload to S3:
```bash
aws s3 cp ntpsync.yaml s3://your-bucket/config/ntpsync.yaml
```

Add to task definition:
```bash
--ntp-monitoring=/tmp/ntpsync.yaml
```

---

## Testing

### Test Endpoints

#### 1. Health Check (Get Certificate Chain)

```bash
# Lambda
ENDPOINT="https://xxxxxxxxxx.execute-api.us-east-1.amazonaws.com/production"
curl "${ENDPOINT}/api/v1/timestamp/certchain"

# ECS
ALB_DNS="timestamp-authority-prod-alb-1234567890.us-east-1.elb.amazonaws.com"
curl "http://${ALB_DNS}/api/v1/timestamp/certchain"
```

Should return PEM-encoded certificate chain.

#### 2. Request Timestamp (JSON Format)

```bash
# Create test artifact
echo "Hello, World!" > test-artifact.txt

# Generate hash
HASH=$(openssl dgst -sha256 -binary test-artifact.txt | base64)

# Create JSON request
cat > request.json <<EOF
{
  "artifactHash": "${HASH}",
  "certificates": true,
  "hashAlgorithm": "sha256",
  "nonce": 1234567890
}
EOF

# Send request
curl -X POST \
  -H "Content-Type: application/json" \
  -d @request.json \
  "${ENDPOINT}/api/v1/timestamp" \
  -o response.tsr

# Check response
file response.tsr
# Should output: response.tsr: data
```

#### 3. Request Timestamp (RFC 3161 Format)

```bash
# Create timestamp query
openssl ts -query \
  -data test-artifact.txt \
  -cert \
  -sha256 \
  -out request.tsq

# Send request
curl -X POST \
  -H "Content-Type: application/timestamp-query" \
  --data-binary @request.tsq \
  "${ENDPOINT}/api/v1/timestamp" \
  -o response.tsr
```

#### 4. Verify Timestamp

```bash
# Get certificate chain
curl "${ENDPOINT}/api/v1/timestamp/certchain" > chain.pem

# For root certificate (single cert), verification is simpler
openssl ts -verify \
  -in response.tsr \
  -data test-artifact.txt \
  -CAfile chain.pem
```

Expected output:
```
Verification: OK
```

#### 5. Inspect Timestamp

```bash
openssl ts -reply -in response.tsr -text
```

Look for:
- Policy OID: `1.3.6.1.4.1.57264.2`
- Time: Recent timestamp
- Message Imprint: Matches your artifact hash
- Accuracy: 1 second

### Load Testing

#### Simple Load Test with Apache Bench

```bash
# Install Apache Bench
sudo apt-get install apache2-utils  # Ubuntu/Debian
brew install httpd  # macOS

# Test GET endpoint
ab -n 1000 -c 10 "${ENDPOINT}/api/v1/timestamp/certchain"

# Test POST endpoint (prepare request file first)
ab -n 100 -c 5 -p request.json -T application/json "${ENDPOINT}/api/v1/timestamp"
```

#### Load Test with k6

```bash
# Install k6
brew install k6  # macOS
# or download from https://k6.io/

# Create test script
cat > loadtest.js <<'EOF'
import http from 'k6/http';
import { check } from 'k6';

export let options = {
  stages: [
    { duration: '1m', target: 10 },  // Ramp up
    { duration: '3m', target: 10 },  // Stay at 10 users
    { duration: '1m', target: 0 },   // Ramp down
  ],
};

export default function () {
  let hash = 'dGVzdGhhc2g=';  // base64 encoded test hash
  let payload = JSON.stringify({
    artifactHash: hash,
    certificates: true,
    hashAlgorithm: 'sha256',
    nonce: Math.floor(Math.random() * 1000000),
  });

  let response = http.post(__ENV.ENDPOINT + '/api/v1/timestamp', payload, {
    headers: { 'Content-Type': 'application/json' },
  });

  check(response, {
    'status is 201': (r) => r.status === 201,
    'response time < 500ms': (r) => r.timings.duration < 500,
  });
}
EOF

# Run test
k6 run -e ENDPOINT="${ENDPOINT}" loadtest.js
```

---

## Monitoring and Maintenance

### CloudWatch Dashboards

#### Lambda Monitoring

```bash
# View Lambda logs
aws logs tail /aws/lambda/timestamp-authority-prod-TimestampAuthorityFunction \
    --follow \
    --region us-east-1

# Get Lambda metrics
aws cloudwatch get-metric-statistics \
    --namespace AWS/Lambda \
    --metric-name Invocations \
    --dimensions Name=FunctionName,Value=timestamp-authority-prod-TimestampAuthorityFunction \
    --start-time $(date -u -d '1 hour ago' +%Y-%m-%dT%H:%M:%S) \
    --end-time $(date -u +%Y-%m-%dT%H:%M:%S) \
    --period 300 \
    --statistics Sum \
    --region us-east-1
```

#### ECS Monitoring

```bash
# View ECS logs
CLUSTER=$(cd aws/terraform && terraform output -raw ecs_cluster_name)
SERVICE=$(cd aws/terraform && terraform output -raw ecs_service_name)

aws logs tail /ecs/timestamp-authority-production \
    --follow \
    --region us-east-1

# Get ECS service status
aws ecs describe-services \
    --cluster $CLUSTER \
    --services $SERVICE \
    --region us-east-1
```

### Key Metrics to Monitor

1. **Latency**
   - Lambda: Duration metric
   - ECS: ALB target response time
   - Target: < 200ms (p99)

2. **Error Rate**
   - Lambda: Errors metric
   - ECS: 4XX/5XX response codes
   - Target: < 0.1%

3. **Availability**
   - Lambda: Throttles metric
   - ECS: Healthy host count
   - Target: > 99.9%

4. **KMS Usage**
   - KMS API calls
   - Monitor for throttling (1000 req/s default limit)

### CloudWatch Alarms

Create alarms for critical metrics:

```bash
# High error rate alarm
aws cloudwatch put-metric-alarm \
    --alarm-name timestamp-authority-high-errors \
    --alarm-description "Timestamp authority error rate > 5%" \
    --metric-name Errors \
    --namespace AWS/Lambda \
    --statistic Sum \
    --period 300 \
    --evaluation-periods 2 \
    --threshold 5 \
    --comparison-operator GreaterThanThreshold \
    --dimensions Name=FunctionName,Value=timestamp-authority-prod-TimestampAuthorityFunction

# High latency alarm
aws cloudwatch put-metric-alarm \
    --alarm-name timestamp-authority-high-latency \
    --alarm-description "Timestamp authority p99 latency > 1000ms" \
    --metric-name Duration \
    --namespace AWS/Lambda \
    --statistic Maximum \
    --period 300 \
    --evaluation-periods 2 \
    --threshold 1000 \
    --comparison-operator GreaterThanThreshold \
    --dimensions Name=FunctionName,Value=timestamp-authority-prod-TimestampAuthorityFunction
```

### Certificate Rotation

To rotate certificates:

1. **Generate new certificate:**
```bash
./aws/scripts/create-root-cert.sh
```

2. **Upload to S3:**
```bash
aws s3 cp timestamp-root-chain.pem \
    s3://your-bucket/certificates/root-chain-new.pem
```

3. **Update configuration:**
   - Lambda: Update SAM parameter and deploy
   - ECS: Update task definition environment variable

4. **Deploy update:**
```bash
# Lambda
sam deploy

# ECS
terraform apply
```

5. **Verify:**
```bash
curl "${ENDPOINT}/api/v1/timestamp/certchain"
```

### Backup and Disaster Recovery

#### Backup KMS Key

KMS keys cannot be exported, but you should:
1. Document key ID and ARN
2. Enable CloudTrail for KMS operations audit
3. Use multiple regions for disaster recovery

#### Backup Certificate Chain

```bash
# Create backup
aws s3 sync s3://your-bucket/certificates/ ./cert-backup/

# Include metadata
aws s3api head-object \
    --bucket your-bucket \
    --key certificates/root-chain.pem \
    > cert-backup/metadata.json
```

#### Disaster Recovery Plan

1. **Multi-Region Deployment**
   - Deploy to multiple AWS regions
   - Use Route53 for failover

2. **KMS Key Replication**
   - Use multi-region KMS keys
   - Or maintain separate keys per region

3. **S3 Cross-Region Replication**
```bash
aws s3api put-bucket-replication \
    --bucket your-bucket \
    --replication-configuration file://replication.json
```

---

## Troubleshooting

### Common Issues

#### Issue: "Certificate chain must contain at least two certificates"

**Cause:** Old version of code, or certificate file contains multiple certificates.

**Solution:**
1. Verify you're using the modified version with single cert support
2. Check certificate file:
```bash
grep -c "BEGIN CERTIFICATE" your-chain.pem
```
Should output `1` for single cert mode.

#### Issue: "Certificate must have timestamping extended key usage"

**Cause:** Certificate missing timestamping EKU.

**Solution:**
Regenerate certificate with proper EKU:
```bash
./aws/scripts/create-root-cert.sh
```

Verify:
```bash
openssl x509 -in cert.pem -text -noout | grep "Time Stamping"
```

#### Issue: Lambda "Task timed out after 30 seconds"

**Cause:** KMS calls or NTP checks taking too long.

**Solution:**
1. Increase Lambda timeout in `template.yaml`:
```yaml
Timeout: 60
```
2. Check KMS key permissions
3. Disable NTP monitoring for Lambda

#### Issue: ECS tasks failing health checks

**Cause:** Certificate not accessible or KMS permission denied.

**Solution:**
1. Check ECS task logs:
```bash
aws logs tail /ecs/timestamp-authority-production --follow
```

2. Verify S3 permissions:
```bash
aws s3 ls s3://your-bucket/certificates/
```

3. Verify KMS permissions:
```bash
aws kms get-public-key --key-id your-key-id
```

#### Issue: "AccessDenied" when calling KMS

**Cause:** IAM role lacks KMS permissions.

**Solution:**
Add policy to task/execution role:
```json
{
  "Effect": "Allow",
  "Action": [
    "kms:GetPublicKey",
    "kms:Sign",
    "kms:Verify"
  ],
  "Resource": "arn:aws:kms:region:account:key/key-id"
}
```

#### Issue: High Lambda costs

**Cause:** Too much memory or too many invocations.

**Solution:**
1. Reduce memory if CPU isn't being fully utilized
2. Enable Lambda reserved concurrency to cap costs
3. Consider ECS Fargate for high volume

#### Issue: "No matching distribution found for timestamp-authority"

**Cause:** Docker build failing.

**Solution:**
Ensure correct build target:
```bash
# For Lambda
docker build -f Dockerfile.aws --target lambda -t timestamp-authority:lambda .

# For ECS
docker build -f Dockerfile.aws --target production -t timestamp-authority:latest .
```

### Debug Mode

Enable debug logging:

**Lambda:**
```yaml
# In template.yaml
Environment:
  Variables:
    LOG_LEVEL: debug
```

**ECS:**
```hcl
# In task definition
command = [
  "serve",
  "--log-level", "debug",
  ...
]
```

### Support Resources

- **Sigstore Timestamp Authority**: https://github.com/sigstore/timestamp-authority
- **AWS Lambda**: https://docs.aws.amazon.com/lambda/
- **AWS ECS**: https://docs.aws.amazon.com/ecs/
- **AWS KMS**: https://docs.aws.amazon.com/kms/
- **RFC 3161**: https://datatracker.ietf.org/doc/html/rfc3161

---

## Security Best Practices

### 1. KMS Key Security

- **Enable key rotation**: For symmetric keys (asymmetric keys can't auto-rotate)
- **Use key policies**: Restrict key usage to specific roles
- **Monitor key usage**: Enable CloudTrail logging
- **Set up alerts**: Alert on unusual KMS activity

Example key policy:
```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "Enable IAM policies",
      "Effect": "Allow",
      "Principal": {
        "AWS": "arn:aws:iam::ACCOUNT:root"
      },
      "Action": "kms:*",
      "Resource": "*"
    },
    {
      "Sid": "Allow timestamp authority to use key",
      "Effect": "Allow",
      "Principal": {
        "AWS": "arn:aws:iam::ACCOUNT:role/timestamp-authority-task-role"
      },
      "Action": [
        "kms:GetPublicKey",
        "kms:Sign",
        "kms:Verify"
      ],
      "Resource": "*"
    }
  ]
}
```

### 2. Network Security

**Lambda:**
- API Gateway with API keys/usage plans
- AWS WAF for DDoS protection
- VPC Lambda for private resources

**ECS:**
- Private subnets for tasks
- ALB in public subnets
- Security groups with least privilege
- VPC endpoints for AWS services

### 3. Certificate Security

- **Store privately**: Never commit certificates to Git
- **Use S3 encryption**: Enable default encryption on bucket
- **Versioning**: Enable S3 versioning for audit trail
- **Access logs**: Enable S3 access logging

### 4. IAM Best Practices

- **Least privilege**: Grant only required permissions
- **Separate roles**: Different roles for task execution vs task
- **MFA**: Require MFA for sensitive operations
- **Regular audits**: Review IAM policies quarterly

### 5. Monitoring and Auditing

- **CloudTrail**: Enable for all API calls
- **CloudWatch Logs**: Retain logs for compliance period
- **Access logs**: Enable for ALB and API Gateway
- **Alarms**: Set up for security events

### 6. Application Security

- **TLS/HTTPS**: Always use HTTPS in production
- **ACM certificates**: Use AWS Certificate Manager for ALB
- **Regular updates**: Keep dependencies updated
- **Vulnerability scanning**: Enable ECR image scanning

---

## Advanced Configuration

### Custom Domain

#### For Lambda (API Gateway)

```bash
# Request certificate in ACM
aws acm request-certificate \
    --domain-name timestamp.example.com \
    --validation-method DNS \
    --region us-east-1

# Create custom domain
aws apigateway create-domain-name \
    --domain-name timestamp.example.com \
    --certificate-arn arn:aws:acm:...

# Create base path mapping
aws apigateway create-base-path-mapping \
    --domain-name timestamp.example.com \
    --rest-api-id abc123 \
    --stage production

# Create Route53 record
aws route53 change-resource-record-sets \
    --hosted-zone-id Z123456 \
    --change-batch file://dns-change.json
```

#### For ECS (ALB)

```bash
# Request certificate
aws acm request-certificate \
    --domain-name timestamp.example.com \
    --validation-method DNS \
    --region us-east-1

# Add HTTPS listener to ALB
aws elbv2 create-listener \
    --load-balancer-arn arn:aws:elasticloadbalancing:... \
    --protocol HTTPS \
    --port 443 \
    --certificates CertificateArn=arn:aws:acm:... \
    --default-actions Type=forward,TargetGroupArn=arn:aws:elasticloadbalancing:...

# Create Route53 alias record
aws route53 change-resource-record-sets \
    --hosted-zone-id Z123456 \
    --change-batch '{
      "Changes": [{
        "Action": "CREATE",
        "ResourceRecordSet": {
          "Name": "timestamp.example.com",
          "Type": "A",
          "AliasTarget": {
            "HostedZoneId": "Z35SXDOTRQ7X7K",
            "DNSName": "timestamp-authority-alb-123.us-east-1.elb.amazonaws.com",
            "EvaluateTargetHealth": true
          }
        }
      }]
    }'
```

### Rate Limiting

#### Lambda (API Gateway)

```bash
# Create usage plan
aws apigateway create-usage-plan \
    --name "timestamp-basic" \
    --throttle rateLimit=100,burstLimit=200

# Create API key
aws apigateway create-api-key \
    --name "client-1" \
    --enabled

# Associate key with usage plan
aws apigateway create-usage-plan-key \
    --usage-plan-id xxx \
    --key-id yyy \
    --key-type API_KEY
```

#### ECS (ALB + WAF)

Create WAF rate limit rule:
```bash
aws wafv2 create-web-acl \
    --name timestamp-authority-waf \
    --scope REGIONAL \
    --default-action Allow={} \
    --rules file://waf-rules.json
```

### Multi-Region Deployment

Deploy to multiple regions for high availability:

```bash
# Deploy to us-east-1
cd aws/lambda
sam deploy --region us-east-1 --config-env prod-us-east-1

# Deploy to eu-west-1
sam deploy --region eu-west-1 --config-env prod-eu-west-1

# Setup Route53 latency-based routing
aws route53 change-resource-record-sets \
    --hosted-zone-id Z123456 \
    --change-batch file://multi-region-dns.json
```

---

## Cost Optimization Tips

### Lambda

1. **Right-size memory**: Start with 512MB, adjust based on metrics
2. **Use reserved concurrency**: Cap maximum concurrent executions
3. **Enable provisioned concurrency**: Only if you need to eliminate cold starts
4. **Optimize response time**: Faster execution = lower costs

### ECS Fargate

1. **Use Fargate Spot**: Up to 70% savings for fault-tolerant workloads
2. **Right-size tasks**: Monitor CPU/memory usage, reduce if underutilized
3. **Use Savings Plans**: Commit to 1 or 3 years for discounts
4. **Scale down during off-hours**: Use scheduled scaling

### General

1. **Use AWS Free Tier**: 1M Lambda requests/month free
2. **Enable S3 Intelligent-Tiering**: Automatic cost optimization
3. **Use VPC endpoints**: Avoid NAT Gateway costs
4. **Optimize KMS usage**: Batch operations where possible
5. **Clean up resources**: Delete unused images, logs, etc.

---

## Conclusion

You now have a fully deployed, scalable, and cost-effective Timestamp Authority on AWS!

### Quick Reference

**Lambda Deployment:**
- Cost: ~$0.50-$15/month for typical usage
- Best for: Variable workloads, low-medium traffic
- Endpoints: API Gateway URLs

**ECS Fargate Deployment:**
- Cost: ~$35-$180/month depending on configuration
- Best for: High traffic, low latency requirements
- Endpoints: Application Load Balancer DNS

### Next Steps

1. **Set up monitoring**: Configure CloudWatch dashboards and alarms
2. **Enable backups**: Implement backup strategy for certificates
3. **Security hardening**: Review and implement security best practices
4. **Performance testing**: Run load tests to validate capacity
5. **Documentation**: Document your specific configuration for your team

### Getting Help

- Open an issue: https://github.com/sigstore/timestamp-authority/issues
- Sigstore Slack: https://sigstore.slack.com
- AWS Support: https://console.aws.amazon.com/support/

---

**Last Updated:** 2024-11-08
**Version:** 1.0
