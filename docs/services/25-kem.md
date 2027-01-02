## 25 Post-Quantum KEM: `userspace/lib/crypto/kem`

- **25.1 SHA-3 / SHAKE:** Byte-oriented streaming SHA3-256, SHA3-512, SHAKE128, and SHAKE256 (FIPS 202).
- **25.2 ML-KEM:** Key generation, encapsulation, and decapsulation (FIPS 203), taking all randomness explicitly from the caller. The system itself uses ML-KEM-768; the procedures that end in `_sized` also do ML-KEM-512 and ML-KEM-1024, for `crypto.subtle`.
- **25.3 Side-channel discipline:** Constant-time (no secret-dependent branches, indexing, or divisions). Uses a single scratch block wiped before return (non-reentrant). Seeds, messages, and hash states on the stack are not wiped, although FIPS 203, 3.3 asks for it: `net` holds the connection's own traffic secrets for longer than that.
- **25.4 Validation:** `encapsulate` rejects out-of-range public key coefficients ($\ge 3329$); `decapsulate` checks ciphertext length and key integrity, implementing implicit rejection on tampered ciphertexts.
- **25.5 Hybrids: `userspace/lib/crypto/hybrid`:** MLKEM768-P256, MLKEM768-X25519 (X-Wing) and MLKEM1024-P384 of [draft-irtf-cfrg-concrete-hybrid-kems](https://datatracker.ietf.org/doc/draft-irtf-cfrg-concrete-hybrid-kems/), for `crypto.subtle`. A private key is a seed of 32 bytes, from which SHAKE256 makes both keys; SHA3-256 joins both secrets. A package of its own, as `curve` takes its SHAKE256 from `kem`.

```
Sponge :: struct {...}
sha3_256_begin, sha3_512_begin, shake_128_begin, shake_256_begin :: proc(s: ^Sponge)
sponge_add  :: proc(s: ^Sponge, data: []u8)
sponge_take :: proc(s: ^Sponge, out: []u8)
key_make    :: proc(d, z: [32]u8, public: ^[1184]u8, private: ^[2400]u8)
encapsulate :: proc(public: []u8, m: [32]u8, ciphertext: ^[1088]u8) -> (shared: [32]u8, ok: bool)
decapsulate :: proc(private: ^[2400]u8, ciphertext: []u8) -> (shared: [32]u8, ok: bool)
Size :: enum u8 {Kem_512, Kem_768, Kem_1024}
public_key_bytes, private_key_bytes, ciphertext_bytes :: proc(size: Size) -> int
key_make_sized    :: proc(size: Size, d, z: [32]u8, public, private: []u8)
encapsulate_sized :: proc(size: Size, public: []u8, m: [32]u8, ciphertext: []u8) -> (shared: [32]u8, ok: bool)
decapsulate_sized :: proc(size: Size, private, ciphertext: []u8) -> (shared: [32]u8, ok: bool)
```
