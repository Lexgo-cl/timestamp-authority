# Timestamp Authority - AWS Lambda Deployment

This Terraform configuration deploys the Timestamp Authority as an AWS Lambda function with either Lambda Function URL or API Gateway.

## Architecture

- **Lambda Function**: Runs the timestamp-server in a container
- **Lambda Function URL** (default) or **API Gateway**: Provides HTTP endpoint
- **AWS KMS**: Used for signing timestamp tokens
- **AWS Private CA**: Issues the timestamp authority certificate
- **S3**: Stores the certificate chain (optional)
- **CloudWatch Logs**: Stores application logs

## Cost Estimation

### Lambda Pricing (us-east-1, as of 2024)
- **Requests**: $0.20 per 1M requests
- **Compute**: $0.0000166667 per GB-second
- **With 512MB memory and 1 second average duration**:
  - 10,000 requests/month: ~$0.10/month
  - 100,000 requests/month: ~$1.00/month
  - 1,000,000 requests/month: ~$10/month

### Additional Costs
- **KMS**: $1/month per key + $0.03 per 10,000 requests
- **S3**: Negligible for certificate storage
- **CloudWatch Logs**: ~$0.50 per GB ingested
- **API Gateway** (if used instead of Function URL): $3.50 per million requests

**Total for low-volume (10K req/month)**: ~$1.50/month
**Total for medium-volume (100K req/month)**: ~$3-5/month

## Prerequisites

1. **AWS CLI** configured with appropriate credentials
2. **Terraform** >= 1.0
3. **Docker** for building container images
4. **ECR Repository** for storing the container image
5. **KMS Key** and **Certificate Chain** from setup scripts

## Quick Start

### 1. Generate Certificates

```bash
cd ../../scripts
export CA_ARN="arn:aws:acm-pca:us-east-1:123456789012:certificate-authority/xxxxx"
export AWS_REGION="us-east-1"
./setup-certificates.sh
source ../certs/config.env
```

### 2. Build and Push Container Image

```bash
cd ../../..
# Create ECR repository
aws ecr create-repository --repository-name timestamp-authority --region us-east-1

# Get ECR login
aws ecr get-login-password --region us-east-1 | docker login --username AWS --password-stdin 123456789012.dkr.ecr.us-east-1.amazonaws.com

# Build for Lambda (uses AWS Lambda base image)
docker build -f aws/docker/Dockerfile.lambda -t timestamp-authority:lambda .

# Tag and push
docker tag timestamp-authority:lambda 123456789012.dkr.ecr.us-east-1.amazonaws.com/timestamp-authority:latest
docker push 123456789012.dkr.ecr.us-east-1.amazonaws.com/timestamp-authority:latest
```

### 3. Deploy with Terraform

```bash
cd aws/terraform/lambda

# Initialize Terraform
terraform init

# Create terraform.tfvars
cat > terraform.tfvars <<EOF
aws_region          = "us-east-1"
environment         = "prod"
prefix              = "tsa"
container_image_uri = "123456789012.dkr.ecr.us-east-1.amazonaws.com/timestamp-authority:latest"
kms_key_arn        = "arn:aws:kms:us-east-1:123456789012:key/xxxxx"
certificate_chain_file = "../../scripts/certs/chain.crt.pem"
EOF

# Plan deployment
terraform plan

# Apply deployment
terraform apply
```

### 4. Test the Deployment

```bash
# Get the endpoint URL
ENDPOINT=$(terraform output -raw timestamp_endpoint)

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

# Verify the timestamp
CERTCHAIN_URL=$(terraform output -raw certchain_endpoint)
curl "$CERTCHAIN_URL" > chain.pem
openssl ts -verify -in timestamp.tsr -data test.txt -CAfile chain.pem -untrusted chain.pem
```

## Configuration Options

### Using Lambda Function URL (Default - Simpler)

```hcl
use_lambda_function_url = true
lambda_function_url_auth_type = "NONE"  # or "AWS_IAM" for authenticated access
```

**Pros**:
- Simpler setup
- No additional cost
- Built-in CORS support
- Direct URL access

**Cons**:
- No custom domain (without CloudFront)
- Limited throttling options
- No request transformation

### Using API Gateway (Advanced)

```hcl
use_lambda_function_url = false
```

**Pros**:
- Custom domain support
- Request/response transformation
- Better monitoring
- Rate limiting and throttling
- API keys and usage plans

**Cons**:
- Additional cost ($3.50 per million requests)
- More complex setup

## Security Considerations

1. **KMS Key Policy**: Ensure Lambda role has `kms:Sign` and `kms:GetPublicKey` permissions
2. **Lambda Function URL**: Consider using `AWS_IAM` authentication for production
3. **API Gateway**: Consider adding API keys or AWS_IAM authentication
4. **Certificate Chain**: Stored in S3 with encryption and versioning enabled
5. **Logs**: CloudWatch logs may contain request details, ensure proper retention settings

## Scaling

Lambda automatically scales based on incoming requests:
- **Concurrent executions**: Up to 1,000 by default (can be increased)
- **Cold start**: ~500ms for container image (first request)
- **Warm execution**: <100ms typical
- **Reserved concurrency**: Can be configured for guaranteed capacity

## Monitoring

### CloudWatch Metrics
- **Invocations**: Number of timestamp requests
- **Duration**: Request processing time
- **Errors**: Failed requests
- **Throttles**: Requests that were throttled

### CloudWatch Logs
- Application logs in `/aws/lambda/tsa-timestamp-authority`
- Retention: 30 days (configurable)

### Alarms (not included, but recommended)

```hcl
resource "aws_cloudwatch_metric_alarm" "lambda_errors" {
  alarm_name          = "timestamp-authority-errors"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = "1"
  metric_name         = "Errors"
  namespace           = "AWS/Lambda"
  period              = "300"
  statistic           = "Sum"
  threshold           = "10"
  alarm_description   = "This metric monitors lambda errors"

  dimensions = {
    FunctionName = aws_lambda_function.timestamp_authority.function_name
  }
}
```

## Updating the Deployment

### Update Container Image

```bash
# Build new image
docker build -f aws/docker/Dockerfile.lambda -t timestamp-authority:lambda .
docker tag timestamp-authority:lambda 123456789012.dkr.ecr.us-east-1.amazonaws.com/timestamp-authority:latest
docker push 123456789012.dkr.ecr.us-east-1.amazonaws.com/timestamp-authority:latest

# Update Lambda
aws lambda update-function-code \
  --function-name tsa-timestamp-authority \
  --image-uri 123456789012.dkr.ecr.us-east-1.amazonaws.com/timestamp-authority:latest
```

### Update Certificate Chain

```bash
# Upload new chain to S3
aws s3 cp new-chain.crt.pem s3://tsa-timestamp-authority-certs-123456789012/chain.crt.pem

# Restart Lambda to pick up new certificate (if using S3 mount)
aws lambda update-function-configuration \
  --function-name tsa-timestamp-authority \
  --environment Variables={TIMESTAMP_SIGNER=kms,TIMESTAMP_SIGNER_HASH=sha384,KMS_KEY_RESOURCE=awskms://...}
```

## Troubleshooting

### Lambda Cold Starts
- Consider using **provisioned concurrency** for predictable latency
- Monitor with CloudWatch Insights

### KMS Permission Errors
```bash
# Check Lambda role has KMS permissions
aws kms get-key-policy --key-id YOUR_KEY_ID --policy-name default
```

### Certificate Chain Issues
```bash
# Verify certificate chain format
openssl verify -CAfile ca-cert.pem leaf-cert.pem

# Check Lambda logs
aws logs tail /aws/lambda/tsa-timestamp-authority --follow
```

## Cleanup

```bash
terraform destroy
```

Note: ECR images and CloudWatch logs are not automatically deleted.
