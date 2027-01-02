## 12 AEAD Ciphers: `userspace/lib/crypto/cipher`

- **12.1 Algorithms:** In-place AES-128-GCM, AES-192-GCM, AES-256-GCM, and ChaCha20-Poly1305 with 16-byte authentication tags.
- **12.2 Side-channel discipline:** AES and GHASH use AES-NI / PCLMULQDQ instructions; no secret-dependent table lookups or branches here or in 13.1 and 13.5.
- **12.3 Atomic verification:** `open` compares tags in constant time and leaves the data as it was, still encrypted, on failure.
- **12.4 For Wi-Fi:** `ccm_seal` and `ccm_open` are AES-128-CCM with a tag of 8 bytes and lengths of 2, and `key_unwrap` is the AES key wrap, which `key_wrap` does the other way around for `crypto.subtle`. `ccm_open` has to decrypt before it can tell, so after a failure the data is worth nothing.
- **12.5 CBC and CTR:** `cbc_begin` and `cbc_open` decrypt AES in CBC mode, for encrypted PDF files. `cbc_seal` encrypts, and `ctr_xor` does both in CTR mode, for scripts that ask for them. Neither has authentication, so nothing of the system uses them on the network.
- **12.6 Random numbers: `userspace/lib/crypto/random`:** `fill` returns bytes of ChaCha20 under a key that every use replaces ([fast key erasure](https://blog.cr.yp.to/20170723-random.html)). The first call seeds the key with SHA-256 over 512 bits from `RDRAND` and the time stamp counter. `RDRAND` is tried 10 times; if it keeps failing, `fill` returns false, and the caller must stop rather than go on with weak keys. The kernel does not boot without `RDRAND`. `ssh`, `wasm`, `net`, `bridge` and `settings` use it.
- **12.7 OCB:** `ocb_seal` and `ocb_open` are AES in OCB mode ([RFC 7253](https://www.rfc-editor.org/rfc/rfc7253.html)) with a nonce of 1 to 15 bytes and a tag of up to 16, for `crypto.subtle`. `ocb_open` has to decrypt before it can tell, so after a failure the data is all zeroes.
- **12.8 GCM with other nonces:** `gcm_seal_sized` and `gcm_open_sized` take a nonce of any length but 0, and `gcm_open_sized` a shorter tag, for `crypto.subtle`. The system itself uses only 96 bits and whole tags.

```
Kind :: enum u8 {Aes_128_Gcm, Chacha20_Poly1305, Aes_256_Gcm, Aes_192_Gcm}
Key  :: struct {...}
secret_bytes :: proc(kind: Kind) -> int
key_set :: proc(k: ^Key, kind: Kind, secret: []u8) -> bool
seal    :: proc(k: ^Key, nonce: [12]u8, extra, data: []u8) -> (tag: [16]u8)
open    :: proc(k: ^Key, nonce: [12]u8, extra, data: []u8, tag: [16]u8) -> bool
ccm_seal   :: proc(k: ^Key, nonce: [13]u8, extra, data: []u8) -> (tag: [8]u8)
ccm_open   :: proc(k: ^Key, nonce: [13]u8, extra, data: []u8, tag: [8]u8) -> bool
key_unwrap :: proc(k: ^Key, data: []u8) -> (key: []u8, ok: bool)
key_wrap   :: proc(k: ^Key, key, into: []u8) -> bool
gcm_seal_sized :: proc(k: ^Key, nonce, extra, data: []u8) -> [16]u8
gcm_open_sized :: proc(k: ^Key, nonce, extra, data, tag: []u8) -> bool
cbc_begin  :: proc(c: ^Cbc, secret_key, first: []u8)
cbc_open   :: proc(c: ^Cbc, from, into: []u8)
ocb_seal   :: proc(k: ^Key, nonce: []u8, tag_bytes: int, extra, data: []u8) -> [16]u8
ocb_open   :: proc(k: ^Key, nonce, extra, data, tag: []u8) -> bool
random.fill :: proc(into: []u8) -> bool
```
