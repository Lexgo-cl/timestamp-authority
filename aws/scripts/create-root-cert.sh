#!/bin/bash
# Script to create a self-signed Root CA certificate with Timestamping EKU
# This certificate can be used directly with the modified timestamp-authority

set -e

# Configuration
DAYS_VALID=3650  # 10 years
KEY_SIZE=4096
COUNTRY="US"
STATE="State"
LOCALITY="City"
ORGANIZATION="MyOrganization"
ORG_UNIT="Timestamp Authority"
COMMON_NAME="Timestamp Authority Root CA"

# Output files
KEY_FILE="timestamp-root.key"
CERT_FILE="timestamp-root.crt"
PEM_FILE="timestamp-root-chain.pem"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

echo -e "${GREEN}Creating Root CA Certificate for Timestamp Authority${NC}"
echo "=================================================="

# Check if files already exist
if [ -f "$KEY_FILE" ] || [ -f "$CERT_FILE" ]; then
    echo -e "${YELLOW}Warning: Certificate files already exist!${NC}"
    read -p "Do you want to overwrite them? (yes/no): " confirm
    if [ "$confirm" != "yes" ]; then
        echo "Aborted."
        exit 1
    fi
    rm -f "$KEY_FILE" "$CERT_FILE" "$PEM_FILE"
fi

# Prompt for configuration
echo ""
echo "Please provide certificate details (or press Enter for defaults):"
read -p "Country (${COUNTRY}): " input_country
COUNTRY=${input_country:-$COUNTRY}

read -p "State/Province (${STATE}): " input_state
STATE=${input_state:-$STATE}

read -p "City/Locality (${LOCALITY}): " input_locality
LOCALITY=${input_locality:-$LOCALITY}

read -p "Organization (${ORGANIZATION}): " input_org
ORGANIZATION=${input_org:-$ORGANIZATION}

read -p "Organizational Unit (${ORG_UNIT}): " input_ou
ORG_UNIT=${input_ou:-$ORG_UNIT}

read -p "Common Name (${COMMON_NAME}): " input_cn
COMMON_NAME=${input_cn:-$COMMON_NAME}

read -p "Validity in days (${DAYS_VALID}): " input_days
DAYS_VALID=${input_days:-$DAYS_VALID}

# Create OpenSSL configuration file
cat > openssl-timestamp-root.cnf <<EOF
[ req ]
default_bits       = ${KEY_SIZE}
distinguished_name = req_distinguished_name
x509_extensions    = v3_ca
prompt             = no

[ req_distinguished_name ]
C  = ${COUNTRY}
ST = ${STATE}
L  = ${LOCALITY}
O  = ${ORGANIZATION}
OU = ${ORG_UNIT}
CN = ${COMMON_NAME}

[ v3_ca ]
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always,issuer
basicConstraints = critical,CA:TRUE
keyUsage = critical,digitalSignature,keyCertSign,cRLSign
extendedKeyUsage = critical,timeStamping
EOF

echo ""
echo -e "${GREEN}Generating private key...${NC}"
openssl genrsa -out "$KEY_FILE" "$KEY_SIZE"

echo -e "${GREEN}Creating self-signed certificate...${NC}"
openssl req -new -x509 \
    -key "$KEY_FILE" \
    -out "$CERT_FILE" \
    -days "$DAYS_VALID" \
    -config openssl-timestamp-root.cnf

# Create PEM chain file (just the certificate for root)
cp "$CERT_FILE" "$PEM_FILE"

# Display certificate information
echo ""
echo -e "${GREEN}Certificate created successfully!${NC}"
echo ""
echo "Certificate details:"
openssl x509 -in "$CERT_FILE" -noout -text | grep -A3 "Subject:"
openssl x509 -in "$CERT_FILE" -noout -text | grep -A2 "Validity"
openssl x509 -in "$CERT_FILE" -noout -text | grep -A5 "X509v3 Extended Key Usage"

# Verify the certificate
echo ""
echo -e "${GREEN}Verifying certificate...${NC}"
openssl verify -CAfile "$CERT_FILE" "$CERT_FILE"

# Clean up
rm -f openssl-timestamp-root.cnf

echo ""
echo -e "${GREEN}=================================================${NC}"
echo -e "${GREEN}Certificate generation complete!${NC}"
echo ""
echo "Generated files:"
echo "  - Private Key: ${KEY_FILE}"
echo "  - Certificate: ${CERT_FILE}"
echo "  - Chain (PEM): ${PEM_FILE}"
echo ""
echo -e "${YELLOW}IMPORTANT SECURITY NOTES:${NC}"
echo "1. Keep ${KEY_FILE} secure and private!"
echo "2. Upload ${PEM_FILE} to S3 for use with the timestamp authority"
echo "3. If using AWS KMS, you'll need to import or reference this key"
echo ""
echo "Next steps:"
echo "1. Store the private key in AWS KMS or Secrets Manager"
echo "2. Upload ${PEM_FILE} to your S3 configuration bucket"
echo "3. Configure your timestamp authority to use these files"
