#!/usr/bin/env python3
"""
Generate a Certificate Signing Request (CSR) signed by an AWS KMS asymmetric key.

This script creates a CSR with the TIME_STAMPING extended key usage, suitable
for use with AWS Private CA to issue a timestamp authority certificate.

Requirements:
    pip install boto3 cryptography asn1crypto
"""

import sys
import os
import argparse
import boto3
from cryptography import x509
from cryptography.x509.oid import NameOID
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.backends import default_backend
from asn1crypto import csr as asn1_csr, core, algos


def get_kms_public_key(kms_client, key_id):
    """Retrieve the public key from AWS KMS."""
    response = kms_client.get_public_key(KeyId=key_id)
    public_key_bytes = response['PublicKey']
    public_key = serialization.load_der_public_key(public_key_bytes, backend=default_backend())
    return public_key, response['SigningAlgorithms']


def sign_with_kms(kms_client, key_id, data, signing_algorithm):
    """Sign data using AWS KMS."""
    # For ECDSA signatures, we need to hash the data first
    if 'SHA_256' in signing_algorithm:
        hash_alg = hashes.SHA256()
    elif 'SHA_384' in signing_algorithm:
        hash_alg = hashes.SHA384()
    elif 'SHA_512' in signing_algorithm:
        hash_alg = hashes.SHA512()
    else:
        raise ValueError(f"Unsupported signing algorithm: {signing_algorithm}")

    digest = hashes.Hash(hash_alg)
    digest.update(data)
    message_digest = digest.finalize()

    response = kms_client.sign(
        KeyId=key_id,
        Message=message_digest,
        MessageType='DIGEST',
        SigningAlgorithm=signing_algorithm
    )

    return response['Signature']


def create_csr(public_key, subject_name, sign_callback):
    """Create a CSR with TIME_STAMPING extended key usage."""
    # Build the CSR
    builder = x509.CertificateSigningRequestBuilder()

    # Set subject
    builder = builder.subject_name(subject_name)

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

    # Create a temporary CSR to get the structure
    # We need to use a dummy key to create the CSR structure
    temp_key = ec.generate_private_key(ec.SECP384R1())
    temp_csr = builder.sign(temp_key, hashes.SHA384())

    # Parse the temporary CSR
    temp_der = temp_csr.public_bytes(serialization.Encoding.DER)
    temp_parsed = asn1_csr.CertificationRequest.load(temp_der)

    # Replace the public key in the CSR with the KMS public key
    public_key_der = public_key.public_bytes(
        encoding=serialization.Encoding.DER,
        format=serialization.PublicFormat.SubjectPublicKeyInfo
    )

    # Parse and replace the public key
    from asn1crypto import keys
    public_key_info = keys.PublicKeyInfo.load(public_key_der)
    temp_parsed['certification_request_info']['subject_pk_info'] = public_key_info

    # Get the certification request info to sign
    cert_req_info_der = temp_parsed['certification_request_info'].dump()

    # Sign with the callback (KMS)
    signature = sign_callback(cert_req_info_der)

    # Construct the final CSR
    final_csr = asn1_csr.CertificationRequest()
    final_csr['certification_request_info'] = temp_parsed['certification_request_info']
    final_csr['signature_algorithm'] = algos.SignedDigestAlgorithm({'algorithm': '1.2.840.10045.4.3.3'})  # ecdsa-with-SHA384
    final_csr['signature'] = core.OctetBitString(signature)

    return final_csr.dump()


def main():
    parser = argparse.ArgumentParser(
        description='Generate a CSR signed by an AWS KMS key for timestamp authority use'
    )
    parser.add_argument('--key-id', required=True, help='AWS KMS Key ID or ARN')
    parser.add_argument('--region', default='us-east-1', help='AWS Region (default: us-east-1)')
    parser.add_argument('--output', default='tsa-csr.pem', help='Output CSR file path (default: tsa-csr.pem)')
    parser.add_argument('--common-name', default='Timestamp Authority Signing Certificate',
                       help='Certificate Common Name')
    parser.add_argument('--organization', default='Timestamp Authority', help='Organization name')
    parser.add_argument('--country', default='US', help='Country code')

    args = parser.parse_args()

    # Initialize KMS client
    print(f"Connecting to AWS KMS in region {args.region}...")
    kms_client = boto3.client('kms', region_name=args.region)

    # Get the public key
    print(f"Retrieving public key for {args.key_id}...")
    public_key, signing_algorithms = get_kms_public_key(kms_client, args.key_id)

    # Determine the signing algorithm
    signing_algorithm = None
    for alg in signing_algorithms:
        if 'ECDSA_SHA_384' in alg:
            signing_algorithm = alg
            break

    if not signing_algorithm:
        # Fallback to first available
        signing_algorithm = signing_algorithms[0]
        print(f"Warning: Using signing algorithm {signing_algorithm}")
    else:
        print(f"Using signing algorithm: {signing_algorithm}")

    # Create subject name
    subject_name = x509.Name([
        x509.NameAttribute(NameOID.COUNTRY_NAME, args.country),
        x509.NameAttribute(NameOID.ORGANIZATION_NAME, args.organization),
        x509.NameAttribute(NameOID.COMMON_NAME, args.common_name),
    ])

    # Create signing callback
    def sign_callback(data):
        return sign_with_kms(kms_client, args.key_id, data, signing_algorithm)

    # Generate the CSR
    print("Generating CSR...")
    csr_der = create_csr(public_key, subject_name, sign_callback)

    # Convert to PEM
    csr_obj = x509.load_der_x509_csr(csr_der)
    csr_pem = csr_obj.public_bytes(serialization.Encoding.PEM)

    # Save to file
    with open(args.output, 'wb') as f:
        f.write(csr_pem)

    print(f"CSR successfully created: {args.output}")
    print("\nCSR Details:")
    print(f"  Subject: {csr_obj.subject.rfc4514_string()}")
    print(f"  Extensions:")
    for ext in csr_obj.extensions:
        print(f"    - {ext.oid._name}: critical={ext.critical}")

    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except Exception as e:
        print(f"Error: {e}", file=sys.stderr)
        import traceback
        traceback.print_exc()
        sys.exit(1)
