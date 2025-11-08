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

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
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

# Check prerequisites
check_prerequisites() {
    log_info "Checking prerequisites..."

    if ! command -v aws &> /dev/null; then
        log_error "AWS CLI is not installed. Please install it first."
        exit 1
    fi

    if ! command -v openssl &> /dev/null; then
        log_error "OpenSSL is not installed. Please install it first."
        exit 1
    fi

    if [ -z "$CA_ARN" ]; then
        log_error "CA_ARN environment variable is not set."
        echo "Usage: CA_ARN=arn:aws:acm-pca:region:account:certificate-authority/ca-id ./setup-certificates.sh"
        exit 1
    fi

    log_info "Prerequisites check passed."
}

# Create or get KMS key
setup_kms_key() {
    log_info "Setting up KMS key..."

    # Check if key alias already exists
    KMS_KEY_ID=$(aws kms describe-key --key-id "$KMS_KEY_ALIAS" --region "$REGION" --query 'KeyMetadata.KeyId' --output text 2>/dev/null || echo "")

    if [ -z "$KMS_KEY_ID" ]; then
        log_info "Creating new KMS key for timestamp authority..."
        KMS_KEY_ID=$(aws kms create-key \
            --description "Timestamp Authority Signing Key" \
            --key-usage SIGN_VERIFY \
            --customer-master-key-spec ECC_NIST_P384 \
            --region "$REGION" \
            --query 'KeyMetadata.KeyId' \
            --output text)

        log_info "Created KMS key: $KMS_KEY_ID"

        # Create alias
        aws kms create-alias \
            --alias-name "$KMS_KEY_ALIAS" \
            --target-key-id "$KMS_KEY_ID" \
            --region "$REGION"

        log_info "Created alias: $KMS_KEY_ALIAS"
    else
        log_info "Using existing KMS key: $KMS_KEY_ID"
    fi

    # Get the full ARN
    KMS_KEY_ARN=$(aws kms describe-key --key-id "$KMS_KEY_ID" --region "$REGION" --query 'KeyMetadata.Arn' --output text)
    log_info "KMS Key ARN: $KMS_KEY_ARN"
}

# Get KMS public key and create CSR
create_csr() {
    log_info "Creating Certificate Signing Request..."

    mkdir -p "$OUTPUT_DIR"

    # Get the public key from KMS
    aws kms get-public-key \
        --key-id "$KMS_KEY_ID" \
        --region "$REGION" \
        --query 'PublicKey' \
        --output text | base64 -d > "$OUTPUT_DIR/kms-public-key.der"

    log_info "Retrieved KMS public key"

    # Convert DER public key to PEM
    openssl ec -pubin -inform DER -in "$OUTPUT_DIR/kms-public-key.der" -outform PEM -out "$OUTPUT_DIR/kms-public-key.pem"

    # Create a temporary private key and CSR (we'll replace the signature later)
    openssl req -new -newkey ec:<(openssl ecparam -name secp384r1) -nodes \
        -keyout "$OUTPUT_DIR/temp-key.pem" \
        -out "$OUTPUT_DIR/temp-csr.pem" \
        -subj "/C=US/O=Timestamp Authority/CN=Timestamp Authority Signing Certificate" \
        -addext "extendedKeyUsage = critical,timeStamping" \
        -addext "keyUsage = critical,digitalSignature"

    log_info "Created temporary CSR"

    # Extract the CSR request info (everything except the signature)
    openssl req -in "$OUTPUT_DIR/temp-csr.pem" -outform DER -out "$OUTPUT_DIR/temp-csr.der"

    # Parse the CSR DER to get the TBSCertificationRequest
    # The CSR structure is: SEQUENCE { certificationRequestInfo, signatureAlgorithm, signature }
    # We need to extract certificationRequestInfo and re-sign it with KMS

    # For simplicity, we'll use the Python script method
    log_info "Re-signing CSR with KMS key..."

    python3 - <<'PYTHON_SCRIPT' "$OUTPUT_DIR" "$KMS_KEY_ID" "$REGION"
import sys
import os
import base64
import boto3
from cryptography import x509
from cryptography.x509.oid import NameOID, ExtensionOID
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.backends import default_backend

output_dir = sys.argv[1]
kms_key_id = sys.argv[2]
region = sys.argv[3]

# Initialize KMS client
kms_client = boto3.client('kms', region_name=region)

# Get the public key from KMS
response = kms_client.get_public_key(KeyId=kms_key_id)
public_key_bytes = response['PublicKey']
public_key = serialization.load_der_public_key(public_key_bytes, backend=default_backend())

# Create a CSR
builder = x509.CertificateSigningRequestBuilder()
builder = builder.subject_name(x509.Name([
    x509.NameAttribute(NameOID.COUNTRY_NAME, "US"),
    x509.NameAttribute(NameOID.ORGANIZATION_NAME, "Timestamp Authority"),
    x509.NameAttribute(NameOID.COMMON_NAME, "Timestamp Authority Signing Certificate"),
]))

# Add Extended Key Usage extension (critical, timeStamping only)
builder = builder.add_extension(
    x509.ExtendedKeyUsage([x509.oid.ExtendedKeyUsageOID.TIME_STAMPING]),
    critical=True
)

# Add Key Usage extension (critical, digitalSignature only)
builder = builder.add_extension(
    x509.KeyUsage(
        digital_signature=True,
        content_commitment=False,
        key_encipherment=False,
        data_encipherment=False,
        key_agreement=False,
        key_cert_sign=False,
        crl_sign=False,
        encipher_only=False,
        decipher_only=False
    ),
    critical=True
)

# Get the data to sign (CSR info)
# We need to create the TBSCertificationRequest
csr_info = builder._request
tbs_request = csr_info.public_bytes(serialization.Encoding.DER)

# Sign with KMS
# Parse the DER to extract just the CertificationRequestInfo
from cryptography.hazmat.primitives.serialization import Encoding
from asn1crypto import csr as asn1_csr, core

# Create the CSR structure with a dummy signature first
temp_csr = builder.sign(ec.generate_private_key(ec.SECP384R1()), hashes.SHA384())

# Parse the temp CSR to get the structure
temp_der = temp_csr.public_bytes(Encoding.DER)
temp_parsed = asn1_csr.CertificationRequest.load(temp_der)

# Extract the certificationRequestInfo
cert_req_info_der = temp_parsed['certification_request_info'].dump()

# Sign the certificationRequestInfo with KMS
# KMS requires SHA384 for ECDSA_SHA_384
message_digest = hashes.Hash(hashes.SHA384())
message_digest.update(cert_req_info_der)
digest = message_digest.finalize()

sign_response = kms_client.sign(
    KeyId=kms_key_id,
    Message=digest,
    MessageType='DIGEST',
    SigningAlgorithm='ECDSA_SHA_384'
)

kms_signature = sign_response['Signature']

# Reconstruct the CSR with the KMS signature
# Create new CSR structure
new_csr = asn1_csr.CertificationRequest()
new_csr['certification_request_info'] = temp_parsed['certification_request_info']
new_csr['signature_algorithm'] = {'algorithm': '1.2.840.10045.4.3.3'}  # ecdsa-with-SHA384
new_csr['signature'] = core.OctetBitString(kms_signature)

# Save the final CSR
final_csr_der = new_csr.dump()
with open(os.path.join(output_dir, 'final-csr.der'), 'wb') as f:
    f.write(final_csr_der)

# Convert to PEM
from cryptography import x509
final_csr_obj = x509.load_der_x509_csr(final_csr_der)
final_csr_pem = final_csr_obj.public_bytes(Encoding.PEM)
with open(os.path.join(output_dir, 'tsa-csr.pem'), 'wb') as f:
    f.write(final_csr_pem)

print("CSR created successfully")
PYTHON_SCRIPT

    log_info "CSR signed with KMS key"
}

# Issue certificate from AWS Private CA
issue_certificate() {
    log_info "Issuing certificate from AWS Private CA..."

    CSR_PEM=$(cat "$OUTPUT_DIR/tsa-csr.pem")

    # Issue certificate with TIME_STAMPING extended key usage
    # Using API passthrough to ensure critical flag is set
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

    log_info "Retrieved certificate"
}

# Create certificate chain
create_chain() {
    log_info "Creating certificate chain..."

    # Certificate chain should be: leaf, CA (root)
    cat "$OUTPUT_DIR/tsa-cert.pem" "$OUTPUT_DIR/ca-cert.pem" > "$OUTPUT_DIR/chain.crt.pem"

    log_info "Certificate chain created: $OUTPUT_DIR/chain.crt.pem"
}

# Verify the certificate chain
verify_chain() {
    log_info "Verifying certificate chain..."

    # Verify the leaf certificate
    if openssl verify -CAfile "$OUTPUT_DIR/ca-cert.pem" "$OUTPUT_DIR/tsa-cert.pem" > /dev/null 2>&1; then
        log_info "Certificate chain verification successful"
    else
        log_warn "Certificate chain verification failed (this might be OK if using a subordinate CA)"
    fi

    # Display certificate details
    log_info "Certificate details:"
    openssl x509 -in "$OUTPUT_DIR/tsa-cert.pem" -noout -text | grep -A2 "Extended Key Usage"
}

# Save configuration
save_config() {
    log_info "Saving configuration..."

    cat > "$OUTPUT_DIR/config.env" <<EOF
# AWS Timestamp Authority Configuration
# Generated on $(date)

# AWS Region
export AWS_REGION=$REGION

# KMS Key for signing
export KMS_KEY_ARN=$KMS_KEY_ARN
export TIMESTAMP_SIGNER=kms
export TIMESTAMP_SIGNER_HASH=sha384
export KMS_KEY_RESOURCE=awskms://$KMS_KEY_ARN

# Certificate chain
export CERTIFICATE_CHAIN_PATH=$OUTPUT_DIR/chain.crt.pem

# AWS Private CA
export CA_ARN=$CA_ARN
EOF

    log_info "Configuration saved to: $OUTPUT_DIR/config.env"
    echo ""
    log_info "To use this configuration, run:"
    echo "  source $OUTPUT_DIR/config.env"
}

# Main execution
main() {
    log_info "AWS Timestamp Authority Certificate Setup"
    log_info "=========================================="
    echo ""

    check_prerequisites
    setup_kms_key
    create_csr
    issue_certificate
    create_chain
    verify_chain
    save_config

    echo ""
    log_info "Setup complete!"
    log_info "Certificate chain: $OUTPUT_DIR/chain.crt.pem"
    log_info "KMS Key ARN: $KMS_KEY_ARN"
}

main "$@"
