#!/bin/bash
# Script to create AWS KMS key for timestamp signing
# This key will be used to sign RFC 3161 timestamps

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Configuration
AWS_REGION="${AWS_REGION:-us-east-1}"
KEY_SPEC="RSA_4096"  # or ECC_NIST_P384, ECC_NIST_P256
KEY_USAGE="SIGN_VERIFY"

echo -e "${GREEN}AWS KMS Setup for Timestamp Authority${NC}"
echo "=================================================="

# Check AWS CLI is installed
if ! command -v aws &> /dev/null; then
    echo -e "${RED}Error: AWS CLI is not installed${NC}"
    echo "Please install it from: https://aws.amazon.com/cli/"
    exit 1
fi

# Check AWS credentials
if ! aws sts get-caller-identity &> /dev/null; then
    echo -e "${RED}Error: AWS credentials not configured${NC}"
    echo "Please run: aws configure"
    exit 1
fi

ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
echo -e "${BLUE}AWS Account ID: ${ACCOUNT_ID}${NC}"
echo -e "${BLUE}AWS Region: ${AWS_REGION}${NC}"
echo ""

# Prompt for key algorithm
echo "Select key algorithm:"
echo "1) RSA_4096 (recommended, widely compatible)"
echo "2) ECC_NIST_P384 (efficient, modern)"
echo "3) ECC_NIST_P256 (efficient, widely supported)"
read -p "Enter choice (1-3) [1]: " key_choice
case $key_choice in
    2) KEY_SPEC="ECC_NIST_P384" ;;
    3) KEY_SPEC="ECC_NIST_P256" ;;
    *) KEY_SPEC="RSA_4096" ;;
esac

echo ""
read -p "Enter a description for this KMS key [Timestamp Authority Signing Key]: " key_description
key_description=${key_description:-"Timestamp Authority Signing Key"}

echo ""
echo -e "${GREEN}Creating KMS key...${NC}"

# Create KMS key
KMS_OUTPUT=$(aws kms create-key \
    --region "$AWS_REGION" \
    --key-spec "$KEY_SPEC" \
    --key-usage "$KEY_USAGE" \
    --description "$key_description" \
    --tags TagKey=Application,TagValue=TimestampAuthority TagKey=Purpose,TagValue=Signing \
    --output json)

KEY_ID=$(echo "$KMS_OUTPUT" | jq -r '.KeyMetadata.KeyId')
KEY_ARN=$(echo "$KMS_OUTPUT" | jq -r '.KeyMetadata.Arn')

if [ -z "$KEY_ID" ] || [ "$KEY_ID" == "null" ]; then
    echo -e "${RED}Error: Failed to create KMS key${NC}"
    exit 1
fi

echo -e "${GREEN}KMS key created successfully!${NC}"
echo ""
echo "Key ID:  ${KEY_ID}"
echo "Key ARN: ${KEY_ARN}"

# Create alias
ALIAS_NAME="alias/timestamp-authority-$(date +%Y%m%d)"
echo ""
echo -e "${GREEN}Creating key alias: ${ALIAS_NAME}${NC}"

aws kms create-alias \
    --region "$AWS_REGION" \
    --alias-name "$ALIAS_NAME" \
    --target-key-id "$KEY_ID"

# Enable automatic key rotation (only for symmetric keys)
if [[ "$KEY_SPEC" == "SYMMETRIC_DEFAULT" ]]; then
    echo -e "${GREEN}Enabling automatic key rotation...${NC}"
    aws kms enable-key-rotation --region "$AWS_REGION" --key-id "$KEY_ID"
fi

# Get public key
echo ""
echo -e "${GREEN}Retrieving public key...${NC}"
aws kms get-public-key \
    --region "$AWS_REGION" \
    --key-id "$KEY_ID" \
    --output json > kms-public-key.json

PUBLIC_KEY=$(jq -r '.PublicKey' kms-public-key.json | base64 -d | openssl pkey -pubin -inform DER -outform PEM)

# Save public key to file
echo "$PUBLIC_KEY" > timestamp-kms-public.pem

echo ""
echo -e "${GREEN}=================================================${NC}"
echo -e "${GREEN}KMS Setup Complete!${NC}"
echo ""
echo "Key Details:"
echo "  Key ID:       ${KEY_ID}"
echo "  Key ARN:      ${KEY_ARN}"
echo "  Alias:        ${ALIAS_NAME}"
echo "  Algorithm:    ${KEY_SPEC}"
echo "  Public Key:   timestamp-kms-public.pem"
echo ""
echo -e "${YELLOW}IMPORTANT: Save these values!${NC}"
echo ""
echo "For AWS KMS resource in config, use:"
echo -e "${BLUE}awskms:///${KEY_ID}${NC}"
echo ""
echo "or with full ARN:"
echo -e "${BLUE}awskms:///${KEY_ARN}${NC}"
echo ""
echo -e "${YELLOW}Next steps:${NC}"
echo "1. Generate a certificate using the public key in 'timestamp-kms-public.pem'"
echo "2. Upload the certificate chain to S3"
echo "3. Configure IAM permissions for your ECS/Lambda role to use this key"
echo ""
echo "Required IAM permissions:"
echo "  - kms:GetPublicKey"
echo "  - kms:Sign"
echo "  - kms:Verify"

# Save configuration to file
cat > kms-config.txt <<EOF
KMS_KEY_ID=${KEY_ID}
KMS_KEY_ARN=${KEY_ARN}
KMS_ALIAS=${ALIAS_NAME}
KMS_ALGORITHM=${KEY_SPEC}
AWS_REGION=${AWS_REGION}
KMS_RESOURCE_URI=awskms:///${KEY_ARN}
EOF

echo ""
echo "Configuration saved to: kms-config.txt"
