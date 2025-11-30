#!/bin/bash
# Copyright 2024 The Sigstore Authors.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -e

# Configuration
REGION="${AWS_REGION:-us-east-1}"
KMS_KEY_ALIAS="${KMS_KEY_ALIAS:-alias/timestamp-authority-signer}"
CA_ARN="${CA_ARN}"
CERT_VALIDITY_DAYS="${CERT_VALIDITY_DAYS:-365}"
OUTPUT_DIR="${OUTPUT_DIR:-./certs}"
SECRET_ARN="${SECRET_ARN}"
S3_BUCKET="${S3_BUCKET}"
S3_KEY="${S3_KEY:-chain.crt.pem}"
LAMBDA_FUNCTION="${LAMBDA_FUNCTION}"
ECS_CLUSTER="${ECS_CLUSTER}"
ECS_SERVICE="${ECS_SERVICE}"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

log_step() {
    echo -e "${BLUE}[STEP]${NC} $1"
}

# Print usage
usage() {
    cat <<EOF
Usage: $0 [OPTIONS]

Renew the Timestamp Authority certificate from AWS Private CA

Required Options:
  --ca-arn ARN          AWS Private CA ARN

Optional:
  --region REGION       AWS region (default: us-east-1)
  --kms-key-alias NAME  KMS key alias (default: alias/timestamp-authority-signer)
  --validity DAYS       Certificate validity in days (default: 365)
  --output-dir DIR      Output directory (default: ./certs)
  --secret-arn ARN      Secrets Manager ARN to update
  --s3-bucket NAME      S3 bucket to update
  --s3-key KEY          S3 key (default: chain.crt.pem)
  --lambda-function NAME Lambda function to update
  --ecs-cluster NAME    ECS cluster name
  --ecs-service NAME    ECS service name
  --auto-deploy         Automatically deploy the new certificate

Examples:
  # Renew and save to local directory
  $0 --ca-arn arn:aws:acm-pca:us-east-1:123456789012:certificate-authority/xxx

  # Renew and update Secrets Manager + Lambda
  $0 --ca-arn arn:aws:acm-pca:us-east-1:123456789012:certificate-authority/xxx \\
     --secret-arn arn:aws:secretsmanager:us-east-1:123456789012:secret:tsa-cert \\
     --lambda-function tsa-timestamp-authority \\
     --auto-deploy

  # Renew and update S3 + ECS
  $0 --ca-arn arn:aws:acm-pca:us-east-1:123456789012:certificate-authority/xxx \\
     --s3-bucket my-tsa-certs \\
     --ecs-cluster tsa-cluster \\
     --ecs-service tsa-service \\
     --auto-deploy

EOF
}

# Parse arguments
AUTO_DEPLOY=false
while [[ $# -gt 0 ]]; do
    case $1 in
        --ca-arn)
            CA_ARN="$2"
            shift 2
            ;;
        --region)
            REGION="$2"
            shift 2
            ;;
        --kms-key-alias)
            KMS_KEY_ALIAS="$2"
            shift 2
            ;;
        --validity)
            CERT_VALIDITY_DAYS="$2"
            shift 2
            ;;
        --output-dir)
            OUTPUT_DIR="$2"
            shift 2
            ;;
        --secret-arn)
            SECRET_ARN="$2"
            shift 2
            ;;
        --s3-bucket)
            S3_BUCKET="$2"
            shift 2
            ;;
        --s3-key)
            S3_KEY="$2"
            shift 2
            ;;
        --lambda-function)
            LAMBDA_FUNCTION="$2"
            shift 2
            ;;
        --ecs-cluster)
            ECS_CLUSTER="$2"
            shift 2
            ;;
        --ecs-service)
            ECS_SERVICE="$2"
            shift 2
            ;;
        --auto-deploy)
            AUTO_DEPLOY=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1"
            usage
            exit 1
            ;;
    esac
done

# Validate required options
if [ -z "$CA_ARN" ]; then
    log_error "CA ARN is required. Use --ca-arn"
    usage
    exit 1
fi

# Check prerequisites
check_prerequisites() {
    log_step "Checking prerequisites..."

    if ! command -v aws &> /dev/null; then
        log_error "AWS CLI is not installed"
        exit 1
    fi

    if ! command -v python3 &> /dev/null; then
        log_error "Python 3 is not installed"
        exit 1
    fi

    if ! command -v openssl &> /dev/null; then
        log_error "OpenSSL is not installed"
        exit 1
    fi

    # Check if generate_kms_csr.py exists
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [ ! -f "$SCRIPT_DIR/generate_kms_csr.py" ]; then
        log_error "generate_kms_csr.py not found in $SCRIPT_DIR"
        exit 1
    fi

    log_info "Prerequisites check passed"
}

# Check current certificate expiration
check_current_certificate() {
    log_step "Checking current certificate expiration..."

    local cert_file="$OUTPUT_DIR/tsa-cert.pem"

    if [ -f "$cert_file" ]; then
        local expiry_date=$(openssl x509 -in "$cert_file" -noout -enddate | cut -d= -f2)
        local expiry_epoch=$(date -d "$expiry_date" +%s 2>/dev/null || date -j -f "%b %d %T %Y %Z" "$expiry_date" +%s 2>/dev/null)
        local current_epoch=$(date +%s)
        local days_left=$(( ($expiry_epoch - $current_epoch) / 86400 ))

        log_info "Current certificate expires in $days_left days"

        if [ $days_left -gt 30 ]; then
            log_warn "Certificate still has $days_left days left. Continue anyway? (y/n)"
            read -r response
            if [ "$response" != "y" ]; then
                log_info "Renewal cancelled"
                exit 0
            fi
        fi
    else
        log_info "No existing certificate found, proceeding with new certificate"
    fi
}

# Get KMS key ID
get_kms_key() {
    log_step "Getting KMS key..."

    KMS_KEY_ID=$(aws kms describe-key --key-id "$KMS_KEY_ALIAS" --region "$REGION" --query 'KeyMetadata.KeyId' --output text 2>/dev/null || echo "")

    if [ -z "$KMS_KEY_ID" ]; then
        log_error "KMS key not found: $KMS_KEY_ALIAS"
        exit 1
    fi

    KMS_KEY_ARN=$(aws kms describe-key --key-id "$KMS_KEY_ID" --region "$REGION" --query 'KeyMetadata.Arn' --output text)
    log_info "Using KMS key: $KMS_KEY_ARN"
}

# Generate new CSR
generate_csr() {
    log_step "Generating new Certificate Signing Request..."

    mkdir -p "$OUTPUT_DIR"

    python3 "$SCRIPT_DIR/generate_kms_csr.py" \
        --key-id "$KMS_KEY_ID" \
        --region "$REGION" \
        --output "$OUTPUT_DIR/tsa-csr.pem"

    log_info "CSR generated: $OUTPUT_DIR/tsa-csr.pem"
}

# Issue new certificate
issue_certificate() {
    log_step "Issuing new certificate from AWS Private CA..."

    CERT_ARN=$(aws acm-pca issue-certificate \
        --certificate-authority-arn "$CA_ARN" \
        --csr file://"$OUTPUT_DIR/tsa-csr.pem" \
        --signing-algorithm SHA384WITHECDSA \
        --validity Value=$CERT_VALIDITY_DAYS,Type=DAYS \
        --region "$REGION" \
        --query 'CertificateArn' \
        --output text)

    log_info "Certificate ARN: $CERT_ARN"

    # Wait for certificate to be issued
    log_info "Waiting for certificate to be issued..."
    sleep 5

    # Retrieve the certificate
    aws acm-pca get-certificate \
        --certificate-authority-arn "$CA_ARN" \
        --certificate-arn "$CERT_ARN" \
        --region "$REGION" \
        --query 'Certificate' \
        --output text > "$OUTPUT_DIR/tsa-cert.pem"

    # Get the CA certificate
    aws acm-pca get-certificate-authority-certificate \
        --certificate-authority-arn "$CA_ARN" \
        --region "$REGION" \
        --query 'Certificate' \
        --output text > "$OUTPUT_DIR/ca-cert.pem"

    log_info "Certificate retrieved"
}

# Create certificate chain
create_chain() {
    log_step "Creating certificate chain..."

    cat "$OUTPUT_DIR/tsa-cert.pem" "$OUTPUT_DIR/ca-cert.pem" > "$OUTPUT_DIR/chain.crt.pem"

    log_info "Certificate chain created: $OUTPUT_DIR/chain.crt.pem"
}

# Verify certificate
verify_certificate() {
    log_step "Verifying certificate..."

    # Verify chain
    if openssl verify -CAfile "$OUTPUT_DIR/ca-cert.pem" "$OUTPUT_DIR/tsa-cert.pem" > /dev/null 2>&1; then
        log_info "Certificate chain verification successful"
    else
        log_warn "Certificate chain verification failed (may be OK for subordinate CA)"
    fi

    # Check expiration
    local expiry_date=$(openssl x509 -in "$OUTPUT_DIR/tsa-cert.pem" -noout -enddate | cut -d= -f2)
    log_info "New certificate expires: $expiry_date"

    # Check EKU
    if openssl x509 -in "$OUTPUT_DIR/tsa-cert.pem" -noout -text | grep -q "Time Stamping"; then
        log_info "Extended Key Usage verified: Time Stamping"
    else
        log_error "Extended Key Usage not found or incorrect"
        exit 1
    fi
}

# Update Secrets Manager
update_secrets_manager() {
    if [ -z "$SECRET_ARN" ]; then
        return
    fi

    log_step "Updating AWS Secrets Manager..."

    aws secretsmanager update-secret \
        --secret-id "$SECRET_ARN" \
        --secret-string file://"$OUTPUT_DIR/chain.crt.pem" \
        --region "$REGION" > /dev/null

    log_info "Secrets Manager updated: $SECRET_ARN"
}

# Update S3
update_s3() {
    if [ -z "$S3_BUCKET" ]; then
        return
    fi

    log_step "Updating S3 bucket..."

    aws s3 cp "$OUTPUT_DIR/chain.crt.pem" "s3://${S3_BUCKET}/${S3_KEY}" --region "$REGION"

    log_info "S3 updated: s3://${S3_BUCKET}/${S3_KEY}"
}

# Update Lambda
update_lambda() {
    if [ -z "$LAMBDA_FUNCTION" ]; then
        return
    fi

    if [ "$AUTO_DEPLOY" = false ]; then
        log_warn "Skipping Lambda update (use --auto-deploy to enable)"
        return
    fi

    log_step "Updating Lambda function..."

    # Force new deployment (will pick up new secret)
    aws lambda update-function-configuration \
        --function-name "$LAMBDA_FUNCTION" \
        --region "$REGION" \
        --environment "Variables={TIMESTAMP_SIGNER=kms,TIMESTAMP_SIGNER_HASH=sha384,KMS_KEY_RESOURCE=awskms://${KMS_KEY_ARN},CERTIFICATE_CHAIN=/tmp/chain.crt.pem,FORCE_UPDATE=$(date +%s)}" > /dev/null

    log_info "Lambda function updated: $LAMBDA_FUNCTION"
    log_info "Waiting for update to complete..."
    sleep 10
}

# Update ECS
update_ecs() {
    if [ -z "$ECS_CLUSTER" ] || [ -z "$ECS_SERVICE" ]; then
        return
    fi

    if [ "$AUTO_DEPLOY" = false ]; then
        log_warn "Skipping ECS update (use --auto-deploy to enable)"
        return
    fi

    log_step "Updating ECS service..."

    # Force new deployment
    aws ecs update-service \
        --cluster "$ECS_CLUSTER" \
        --service "$ECS_SERVICE" \
        --force-new-deployment \
        --region "$REGION" > /dev/null

    log_info "ECS service updated: $ECS_SERVICE"
    log_info "New tasks will be deployed with updated certificate"
}

# Backup old certificate
backup_old_certificate() {
    if [ -f "$OUTPUT_DIR/tsa-cert.pem" ]; then
        log_step "Backing up old certificate..."

        local backup_dir="$OUTPUT_DIR/backups"
        mkdir -p "$backup_dir"

        local timestamp=$(date +%Y%m%d_%H%M%S)
        cp "$OUTPUT_DIR/tsa-cert.pem" "$backup_dir/tsa-cert-${timestamp}.pem"
        cp "$OUTPUT_DIR/ca-cert.pem" "$backup_dir/ca-cert-${timestamp}.pem" 2>/dev/null || true
        cp "$OUTPUT_DIR/chain.crt.pem" "$backup_dir/chain-${timestamp}.crt.pem" 2>/dev/null || true

        log_info "Old certificate backed up to $backup_dir"
    fi
}

# Main execution
main() {
    echo ""
    log_info "=========================================="
    log_info "Timestamp Authority Certificate Renewal"
    log_info "=========================================="
    echo ""

    check_prerequisites
    check_current_certificate
    get_kms_key
    backup_old_certificate
    generate_csr
    issue_certificate
    create_chain
    verify_certificate
    update_secrets_manager
    update_s3
    update_lambda
    update_ecs

    echo ""
    log_info "=========================================="
    log_info "Certificate Renewal Complete!"
    log_info "=========================================="
    echo ""
    log_info "New certificate: $OUTPUT_DIR/tsa-cert.pem"
    log_info "Certificate chain: $OUTPUT_DIR/chain.crt.pem"
    echo ""

    if [ "$AUTO_DEPLOY" = false ] && ([ -n "$LAMBDA_FUNCTION" ] || [ -n "$ECS_SERVICE" ]); then
        log_warn "Services were not automatically updated."
        log_warn "To deploy the new certificate, run with --auto-deploy flag"
        echo ""
        if [ -n "$LAMBDA_FUNCTION" ]; then
            log_info "Or manually update Lambda:"
            echo "  aws lambda update-function-code --function-name $LAMBDA_FUNCTION ..."
        fi
        if [ -n "$ECS_SERVICE" ]; then
            log_info "Or manually update ECS:"
            echo "  aws ecs update-service --cluster $ECS_CLUSTER --service $ECS_SERVICE --force-new-deployment"
        fi
    fi

    log_info "Done!"
}

main "$@"
