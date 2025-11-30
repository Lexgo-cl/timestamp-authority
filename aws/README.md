# AWS Timestamp Authority Deployment

This directory contains everything needed to deploy the Timestamp Authority to AWS using your Private CA root certificate directly.

## 📁 Directory Structure

```
aws/
├── DEPLOYMENT_GUIDE.md          # Comprehensive deployment manual
├── scripts/
│   ├── setup-certificates.sh    # Initial certificate setup
│   ├── generate_kms_csr.py      # Generate CSR signed by KMS
│   └── renew-certificate.sh     # Certificate renewal automation
├── terraform/
│   ├── lambda/                  # Serverless deployment (cost-effective)
│   │   ├── main.tf
│   │   ├── variables.tf
│   │   ├── outputs.tf
│   │   └── README.md
│   └── ecs/                     # Container deployment (high-performance)
│       ├── main.tf
│       ├── variables.tf
│       ├── outputs.tf
│       └── README.md
└── docker/
    ├── Dockerfile.lambda        # Lambda-optimized image
    ├── Dockerfile.ecs           # ECS distroless image
    ├── Dockerfile.ecs-alpine    # ECS Alpine image (recommended)
    └── build.sh                 # Automated build and push script
```

## 🚀 Quick Start

### Prerequisites

- AWS Account with Private CA
- AWS CLI configured
- Terraform >= 1.0
- Docker
- Python 3 with boto3, cryptography, asn1crypto

### 1. Generate Certificates

```bash
cd scripts
export CA_ARN="arn:aws:acm-pca:region:account:certificate-authority/xxxxx"
export AWS_REGION="us-east-1"

# Install Python dependencies
pip install boto3 cryptography asn1crypto

# Generate certificate
python3 generate_kms_csr.py \
    --key-id alias/timestamp-authority-signer \
    --region $AWS_REGION \
    --output tsa-csr.pem

# Issue from Private CA
aws acm-pca issue-certificate \
    --certificate-authority-arn $CA_ARN \
    --csr file://tsa-csr.pem \
    --signing-algorithm SHA384WITHECDSA \
    --validity Value=365,Type=DAYS \
    --region $AWS_REGION
```

### 2. Choose Deployment Option

#### Option A: Lambda (Serverless, Cost-Effective)

**Best for:** Variable load, <100K requests/day, $1-10/month

```bash
cd ../docker
./build.sh --lambda

cd ../terraform/lambda
terraform init
terraform apply
```

See [terraform/lambda/README.md](terraform/lambda/README.md)

#### Option B: ECS/Fargate (High Performance)

**Best for:** Consistent load, >100K requests/day, $30-150/month

```bash
cd ../docker
./build.sh --ecs-alpine

cd ../terraform/ecs
terraform init
terraform apply
```

See [terraform/ecs/README.md](terraform/ecs/README.md)

### 3. Test Deployment

```bash
# Get endpoint from Terraform output
ENDPOINT=$(terraform output -raw timestamp_endpoint)

# Request timestamp
echo "test" > test.txt
curl -X POST "$ENDPOINT" \
    -H "Content-Type: application/json" \
    -d '{
        "artifactHash": "'$(openssl dgst -sha256 -binary test.txt | base64)'",
        "hashAlgorithm": "sha256"
    }' -o timestamp.tsr

# Verify
curl "${ENDPOINT%timestamp}certchain" > chain.pem
openssl ts -verify -in timestamp.tsr -data test.txt -CAfile chain.pem -untrusted chain.pem
```

## 📖 Documentation

- **[DEPLOYMENT_GUIDE.md](DEPLOYMENT_GUIDE.md)** - Complete deployment manual with:
  - Detailed setup instructions
  - Architecture diagrams
  - Cost analysis
  - Security best practices
  - Troubleshooting guide

- **[terraform/lambda/README.md](terraform/lambda/README.md)** - Lambda-specific guide
- **[terraform/ecs/README.md](terraform/ecs/README.md)** - ECS-specific guide

## 🔄 Certificate Renewal

Certificates must be renewed before expiration:

```bash
cd scripts
./renew-certificate.sh \
    --ca-arn $CA_ARN \
    --secret-arn arn:aws:secretsmanager:...:secret:tsa-cert \
    --lambda-function tsa-timestamp-authority \
    --auto-deploy
```

Or set up automated renewal with EventBridge and Lambda.

## 💰 Cost Comparison

| Deployment | Monthly Cost | Best For |
|------------|--------------|----------|
| **Lambda** | $1 - $10 | Variable load, low volume |
| **Lambda** | $10 - $100 | Medium volume (10K-1M req/month) |
| **ECS Spot** | $28 - $70 | Consistent load, cost-sensitive |
| **ECS Standard** | $50 - $150 | High availability, predictable |

*Plus ~$1/month for KMS, existing Private CA costs*

## 🔐 Security Features

- ✅ Private keys never leave AWS KMS (FIPS 140-2 Level 3)
- ✅ Certificates issued by your Private CA root
- ✅ RFC 3161/3628 compliant
- ✅ IAM-based access control
- ✅ CloudTrail audit logging
- ✅ VPC isolation (ECS)
- ✅ Secrets Manager integration

## 🎯 Key Differences from Original

This deployment differs from the standard Sigstore Timestamp Authority setup:

| Feature | Original | This AWS Solution |
|---------|----------|-------------------|
| **Certificate Hierarchy** | Requires 2-layer (root + subordinate) | Works with root CA directly |
| **Key Management** | GCP KMS, manual setup | AWS KMS, automated setup |
| **Deployment** | Kubernetes | Lambda or ECS/Fargate |
| **Certificate Issuance** | Manual or GCP CA Service | AWS Private CA |
| **Cost** | Kubernetes cluster costs | Serverless or container-only costs |

## 🛠️ Scripts

### setup-certificates.sh
Initial certificate setup with KMS key creation and Private CA integration.

### generate_kms_csr.py
Python script to create a CSR signed by AWS KMS with correct extensions (TIME_STAMPING EKU).

### renew-certificate.sh
Automated certificate renewal with optional deployment to Lambda/ECS.

### build.sh
Build and push Docker images to ECR with automatic repository creation.

## 🐛 Troubleshooting

### KMS Permission Issues
```bash
# Check KMS key policy
aws kms get-key-policy --key-id alias/timestamp-authority-signer --policy-name default

# Grant access to Lambda/ECS role
aws kms create-grant --key-id alias/timestamp-authority-signer --grantee-principal arn:aws:iam::...
```

### Certificate Verification Fails
```bash
# Verify certificate chain
openssl verify -CAfile ca-cert.pem tsa-cert.pem

# Check Extended Key Usage
openssl x509 -in tsa-cert.pem -noout -text | grep -A3 "Extended Key Usage"
```

### Lambda Cold Starts
- Increase memory (faster cold starts)
- Use provisioned concurrency
- Consider ECS for consistent latency

## 📞 Support

- **AWS Issues**: AWS Support
- **Timestamp Authority**: [GitHub Issues](https://github.com/sigstore/timestamp-authority/issues)
- **This Deployment**: Create an issue in your repository

## 📜 License

Apache License 2.0 - See [LICENSE](../LICENSE)

## 🙏 Acknowledgments

Based on [Sigstore Timestamp Authority](https://github.com/sigstore/timestamp-authority) by The Sigstore Authors.
