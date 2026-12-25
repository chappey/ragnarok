// Checks that one key signed one certificate. The arithmetic and the hashes are in ../curve.
package certificate

import "../curve"
import "../hash"

// What is in the AlgorithmIdentifiers we take. RFC 8017, A.2.4 (RSA, with NULL parameters, which
// some leave out) and RFC 5480, appendix A (ECDSA, without parameters).
SHA256_WITH_RSA   :: "\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x01\x0b\x05\x00"
SHA384_WITH_RSA   :: "\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x01\x0c\x05\x00"
SHA512_WITH_RSA   :: "\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x01\x0d\x05\x00"
SHA256_WITH_ECDSA :: "\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02"
SHA384_WITH_ECDSA :: "\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x03"
SHA512_WITH_ECDSA :: "\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x04"
OID_PSS           :: "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x0a"
OID_MGF1          :: "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x08"
OID_SHA256        :: "\x60\x86\x48\x01\x65\x03\x04\x02\x01"
OID_SHA384        :: "\x60\x86\x48\x01\x65\x03\x04\x02\x02"
OID_SHA512        :: "\x60\x86\x48\x01\x65\x03\x04\x02\x03"

Scheme :: struct {
	rsa, pss: bool,
	digest:   hash.Kind,
}

scheme_read :: proc "contextless" (algorithm: []u8) -> (s: Scheme, ok: bool) {
	switch string(algorithm) {
	case SHA256_WITH_RSA, SHA256_WITH_RSA[:11]:
		return {rsa = true, digest = .Sha256}, true
	case SHA384_WITH_RSA, SHA384_WITH_RSA[:11]:
		return {rsa = true, digest = .Sha384}, true
	case SHA512_WITH_RSA, SHA512_WITH_RSA[:11]:
		return {rsa = true, digest = .Sha512}, true
	case SHA256_WITH_ECDSA:
		return {digest = .Sha256}, true
	case SHA384_WITH_ECDSA:
		return {digest = .Sha384}, true
	case SHA512_WITH_ECDSA:
		return {digest = .Sha512}, true
	}
	return pss_read(algorithm)
}

// The hash an AlgorithmIdentifier names; its parameters are NULL or left out.
digest_read :: proc "contextless" (d: ^Der) -> (digest: hash.Kind, ok: bool) {
	inner := Der{data = der_read(d, SEQUENCE)}
	id := der_read(&inner, OID)
	if der_is(&inner, NULL) && len(der_read(&inner, NULL)) != 0 {
		return
	}
	ok = der_done(&inner)
	switch string(id) {
	case OID_SHA256: digest = .Sha256
	case OID_SHA384: digest = .Sha384
	case OID_SHA512: digest = .Sha512
	case:            ok = false
	}
	return
}

// RSASSA-PSS with one of our hashes, the same one in MGF1, and a salt as long as the hash, which
// is what rsa_verify takes. RFC 8017, A.2.3:
// https://www.rfc-editor.org/rfc/rfc8017.html#appendix-A.2.3
pss_read :: proc "contextless" (algorithm: []u8) -> (s: Scheme, ok: bool) {
	outer := Der{data = algorithm}
	id := der_read(&outer, OID)
	fields := Der{data = der_read(&outer, SEQUENCE)}
	first := Der{data = der_read(&fields, CONTEXT | CONSTRUCTED)}
	second := Der{data = der_read(&fields, CONTEXT | CONSTRUCTED | 1)}
	third := Der{data = der_read(&fields, CONTEXT | CONSTRUCTED | 2)}

	digest, digest_ok := digest_read(&first)
	mask := Der{data = der_read(&second, SEQUENCE)}
	generator := der_read(&mask, OID)
	mask_digest, mask_ok := digest_read(&mask)
	salt := der_unsigned(&third)

	whole := der_done(&outer) && der_done(&fields) && der_done(&first) && der_done(&second)
	whole &&= der_done(&third) && der_done(&mask)
	if !whole || string(id) != OID_PSS || string(generator) != OID_MGF1 || !digest_ok || !mask_ok {
		return
	}
	if mask_digest != digest || len(salt) != 1 || int(salt[0]) != hash.digest_bytes(digest) {
		return
	}
	return {rsa = true, pss = true, digest = digest}, true
}

// None if `key` made the signature of `c`.
signature_check :: proc "contextless" (c: ^Certificate, key: Public_Key) -> Error {
	scheme, known := scheme_read(c.algorithm)
	if !known {
		return .Unsupported
	}
	return .None if signature_verify(key, scheme, c.signed, c.signature) else .Bad_Signature
}

// Whether `key` signed `data`. An ECDSA signature is in DER, as certificates and TLS both have it.
signature_verify :: proc "contextless" (key: Public_Key, scheme: Scheme, data, signature: []u8) -> bool {
	if scheme.rsa != (key.kind == .Rsa) {
		return false
	}

	sum := hash.digest_of(scheme.digest, data)
	digest := sum[:hash.digest_bytes(scheme.digest)]
	if scheme.rsa {
		return curve.rsa_verify(key.modulus, key.exponent, scheme.digest, digest, signature, scheme.pss)
	}
	// ECDSA-Sig-Value, RFC 5480, appendix A: https://www.rfc-editor.org/rfc/rfc5480.html#appendix-A
	outer := Der{data = signature}
	pair := Der{data = der_read(&outer, SEQUENCE)}
	r := der_unsigned(&pair)
	s := der_unsigned(&pair)
	if !der_done(&outer) || !der_done(&pair) {
		return false
	}
	which := curve.Curve.P256 if key.kind == .P256 else curve.Curve.P384
	return curve.ecdsa_verify(which, key.point, digest, r, s)
}
