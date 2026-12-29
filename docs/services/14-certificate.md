## 14 X.509 Certificates: `userspace/lib/crypto/certificate`

- **14.1 DER parser:** Single bounds-checked reader rejecting non-minimal lengths.
- **14.2 Chain validation:** Verifies signatures up to a trusted root, validity window against `now`, CA basic constraints, path-length limits, name constraints, and leaf hostname matching.
- **14.3 Strict extensions:** Unknown critical extensions fail validation, and so do name constraints on a kind of name that is present and that we cannot compare. CRL/OCSP revocation is not checked.
- **14.4 Hostname only:** Matches DNS names only (no IP SANs); not-yet-valid certificates return `.Expired`.
- **14.5 Zero-copy keys:** Returned `Public_Key` slices alias the input leaf certificate buffer.
- **14.6 Signatures:** ECDSA, RSA PKCS #1 v1.5 and RSA-PSS, each with SHA-256, SHA-384 or SHA-512. A server proves that it has its key only with the ones of [RFC 8446, 4.2.3](https://www.rfc-editor.org/rfc/rfc8446.html#section-4.2.3): SHA-256 with P-256, SHA-384 with P-384, and RSA-PSS with any of the three.

```
Public_Key :: struct {kind: enum {Rsa, P256, P384}, modulus, exponent, point: []u8}
Root  :: struct {subject, key: []u8} // DER Subject and SubjectPublicKeyInfo
Error :: enum u8 {None, Malformed, Expired, Wrong_Name, Untrusted, Bad_Signature, Unsupported}
chain_check :: proc(chain: [][]u8, server: string, now: i64, roots: []Root) -> (key: Public_Key, error: Error)
signature_verify :: proc(key: Public_Key, scheme: Scheme, data, signature: []u8) -> bool
```
