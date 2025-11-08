// Copyright 2022 The Sigstore Authors.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

package x509

import (
	"crypto"
	"crypto/x509"
	"encoding/asn1"
	"errors"

	"github.com/sigstore/sigstore/pkg/cryptoutils"
)

var (
	// EKUOID is the Extended Key Usage OID, per RFC 5280
	EKUOID             = asn1.ObjectIdentifier{2, 5, 29, 37}
	EKUTimestampingOID = asn1.ObjectIdentifier{1, 3, 6, 1, 5, 5, 7, 3, 8}
)

// VerifyCertChain verifies that the certificate chain is valid for issuing
// timestamping certificates. The chain should start with a leaf certificate,
// followed by any number of intermediates, and end with the root certificate.
//
// This function supports two modes:
// 1. Single certificate mode: A root CA certificate is used directly for signing
// 2. Traditional mode: Leaf -> Intermediate(s) -> Root chain
func VerifyCertChain(certs []*x509.Certificate, signer crypto.Signer) error {
	if len(certs) == 0 {
		return errors.New("certificate chain must contain at least one certificate")
	}

	// Single certificate mode: Root CA used directly
	if len(certs) == 1 {
		return verifySingleCertMode(certs[0], signer)
	}

	// Traditional multi-certificate chain mode
	return verifyMultiCertChain(certs, signer)
}

// verifySingleCertMode validates a single root certificate used directly for timestamping
func verifySingleCertMode(cert *x509.Certificate, signer crypto.Signer) error {
	// Certificate must be a CA certificate (self-signed root)
	if !cert.IsCA {
		return errors.New("single certificate must be a CA certificate")
	}

	// Verify the certificate has timestamping EKU
	var hasTimestampingEKU bool
	for _, extKeyUsage := range cert.ExtKeyUsage {
		if extKeyUsage == x509.ExtKeyUsageTimeStamping {
			hasTimestampingEKU = true
			break
		}
	}
	if !hasTimestampingEKU {
		return errors.New("certificate must have timestamping extended key usage")
	}

	// Verify the certificate can be used for digital signatures
	if cert.KeyUsage&x509.KeyUsageDigitalSignature == 0 {
		return errors.New("certificate must have digital signature key usage")
	}

	// Verify the signer's public key matches the certificate
	if err := cryptoutils.EqualKeys(cert.PublicKey, signer.Public()); err != nil {
		return err
	}

	// Verify the key's strength
	return cryptoutils.ValidatePubKey(signer.Public())
}

// verifyMultiCertChain validates a traditional leaf -> intermediate(s) -> root chain
func verifyMultiCertChain(certs []*x509.Certificate, signer crypto.Signer) error {
	// Chain must contain at least one CA certificate and a leaf certificate
	if len(certs) < 2 {
		return errors.New("certificate chain must contain at least two certificates")
	}

	roots := x509.NewCertPool()
	roots.AddCert(certs[len(certs)-1])

	intermediates := x509.NewCertPool()
	if len(certs) > 2 {
		for _, intermediate := range certs[1 : len(certs)-1] {
			intermediates.AddCert(intermediate)
		}
	}

	// Verify the certificate chain
	opts := x509.VerifyOptions{
		Roots:         roots,
		Intermediates: intermediates,
		KeyUsages: []x509.ExtKeyUsage{
			x509.ExtKeyUsageTimeStamping,
		},
	}
	if _, err := certs[0].Verify(opts); err != nil {
		return err
	}

	// Verify that all certificates but the leaf are CA certificates
	for _, c := range certs[1:] {
		if !c.IsCA {
			return errors.New("certificate is not a CA certificate")
		}
	}

	// Verify leaf has only a single EKU for timestamping, per RFC 3161 2.3
	// This should be enforced by Verify already
	leafEKU := certs[0].ExtKeyUsage
	if len(leafEKU) != 1 {
		return errors.New("certificate should only contain one EKU")
	}

	// Verify leaf's EKU is set to critical, per RFC 3161 2.3
	var criticalEKU bool
	for _, ext := range certs[0].Extensions {
		if ext.Id.Equal(EKUOID) {
			criticalEKU = ext.Critical
		}
	}
	if !criticalEKU {
		return errors.New("certificate must set EKU to critical")
	}

	// If the chain contains intermediates, verify that the extended key
	// usage includes the extended key usage timestamping for EKU chaining
	if len(certs) > 2 {
		for _, c := range certs[1 : len(certs)-1] {
			var hasExtKeyUsageTimeStamping bool
			for _, extKeyUsage := range c.ExtKeyUsage {
				if extKeyUsage == x509.ExtKeyUsageTimeStamping {
					hasExtKeyUsageTimeStamping = true
					break
				}
			}
			if !hasExtKeyUsageTimeStamping {
				return errors.New(`certificate must have extended key usage timestamping set to sign timestamping certificates`)
			}
		}
	}

	// Verify the signer's public key matches the leaf certificate
	if err := cryptoutils.EqualKeys(certs[0].PublicKey, signer.Public()); err != nil {
		return err
	}

	// Verify the key's strength
	return cryptoutils.ValidatePubKey(signer.Public())
}
