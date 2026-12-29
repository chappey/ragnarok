## 11 Hashes: `userspace/lib/crypto/hash`

- **11.1 Primitives:** Streaming SHA-256, SHA-384 and SHA-512; intermediate state structs are plain values and can be copied safely.
- **11.2 Constructions:** HMAC and HKDF over any of them; outputs return a 64-byte array where the first `digest_bytes(kind)` bytes are active. PBKDF2 too, which asks its caller every 1000 iterations whether to go on, as a script may want a million of them.
- **11.3 SHA-1:** Only for the keys of Wi-Fi (74), which WPA2 makes with HMAC, PBKDF2, and a PRF over it. That collisions are known does not weaken those. Scripts of pages get it too if they ask for it by name (87.38). HKDF over it is only for them. Nothing else may use it.

```
Sha256 :: struct {...}
sha256_begin :: proc(h: ^Sha256)
sha256_add   :: proc(h: ^Sha256, data: []u8)
sha256_end   :: proc(h: ^Sha256) -> [32]u8
Sha384, sha384_begin, sha384_add, sha384_end -> [48]u8
Sha512, sha512_begin, sha512_add, sha512_end -> [64]u8
Kind :: enum u8 {Sha256, Sha384, Sha512}
digest_bytes :: proc(kind: Kind) -> int
digest_of    :: proc(kind: Kind, parts: ..[]u8) -> [64]u8
hmac         :: proc(kind: Kind, key, data: []u8) -> [64]u8
hkdf_extract :: proc(kind: Kind, salt, secret: []u8) -> [64]u8
hkdf_expand  :: proc(kind: Kind, key, info, out: []u8) -> bool
sha1_begin, sha1_add, sha1_end -> [20]u8, hmac_sha1
hkdf_expand_sha1 :: proc(key, info, out: []u8) -> bool
pbkdf2_sha1  :: proc(password, salt: []u8, iterations: int, out: []u8)
prf_sha1     :: proc(key: []u8, label: string, data, out: []u8)
```
