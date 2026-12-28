## 20 Post-Quantum Signatures: `userspace/lib/crypto/lms`

- **20.1 Algorithm:** Leighton-Micali Signatures (RFC 8554) covering all parameter sets in NIST SP 800-208, 4.1, built purely on SHA-256.
- **20.2 Verify-only in OS:** LMS is stateful (reusing a leaf breaks security), so only verification ships in Ragnarök; signing lives in `meta/` with persistent leaf-index tracking.

```
verify          :: proc(key: ^Public_Key, message, signature: []u8) -> bool
signature_bytes :: proc(key: ^Public_Key) -> (bytes: int, ok: bool)
```
