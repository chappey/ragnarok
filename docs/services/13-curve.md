## 13 Public Key Crypto: `userspace/lib/crypto/curve`

- **13.1 Key agreement:** Constant-time X25519; rejects all-zero shared secrets.
- **13.5 ECDH:** P-256 and P-384 in constant time, by the ladder of Montgomery over formulas that have no exceptions ([Renes, Costello, Batina](https://eprint.iacr.org/2015/1060)), which the check of ECDSA signatures shares. That made such a check about a third slower: 0.4 ms for P-256. A point must be uncompressed, with both coordinates below p, and on the curve ([RFC 8446, 4.2.8.2](https://www.rfc-editor.org/rfc/rfc8446.html#section-4.2.8.2)); the secret is x with its leading zeroes ([7.4.2](https://www.rfc-editor.org/rfc/rfc8446.html#section-7.4.2)). `secret.mask` makes the masks for this and for X25519, as the compiler turned some into jumps on the secret.
- **13.2 Signature verification:** ECDSA (P-256, P-384) and RSA (PKCS #1 v1.5 and PSS, 2048–4096 bits, PSS salt length equal to digest length, odd public exponents from 3 to 2^32 - 1). Verification operates solely on public inputs.

```
x25519        :: proc(scalar, point: [32]u8) -> (shared: [32]u8, ok: bool)
x25519_public :: proc(scalar: [32]u8) -> [32]u8
Curve :: enum u8 {P256, P384}
ecdh_public   :: proc(curve: Curve, number, public: []u8) -> bool // false: another random number is needed
ecdh_shared   :: proc(curve: Curve, number, public, shared: []u8) -> bool
ecdsa_verify  :: proc(curve: Curve, public, digest, r, s: []u8) -> bool // uncompressed 0x04-prefixed point
rsa_verify    :: proc(modulus, exponent: []u8, digest: hash.Kind, value, signature: []u8, pss: bool) -> bool
rsa_private   :: proc(into: []u8, key: Rsa_Private, given: []u8) -> bool
ed25519_public :: proc(secret: [32]u8) -> [32]u8
ed25519_sign   :: proc(secret: [32]u8, message: ..[]u8) -> [64]u8
ed25519_verify :: proc(public: [32]u8, signature: [64]u8, message: ..[]u8) -> bool
x448           :: proc(scalar, point: [56]u8) -> (shared: [56]u8, ok: bool)
x448_public    :: proc(scalar: [56]u8) -> [56]u8
ed448_public   :: proc(secret: [57]u8) -> [57]u8
ed448_sign     :: proc(secret: [57]u8, label, message: []u8) -> [114]u8
ed448_verify   :: proc(public: [57]u8, signature: [114]u8, label, message: []u8) -> bool
```

- **13.4 Ed25519:** RFC 8032, 5.1, for the keys of `ssh` and `crypto.subtle`. Signing does the same steps whatever the secret is. Points and numbers that are written in more than one way are refused, so a signature has one form. So are keys of small order, for which signatures can be made that fit any message.
- **13.6 ECDSA signatures:** `ecdsa_sign` on P-256 and P-384, in constant time by the ladder of 13.5. The number that must never be used twice is made of the secret and the digest ([RFC 6979, 3.2](https://www.rfc-editor.org/rfc/rfc6979.html#section-3.2)), so it does not depend on a source of random numbers.
- **13.7 X448:** RFC 7748, 5, for `crypto.subtle`, in constant time by the same ladder as 13.1. Rejects all-zero shared secrets.
- **13.8 Ed448:** RFC 8032, 5.2, for `crypto.subtle`, with a context of up to 255 bytes and the SHAKE256 of 25.1. Refuses the same as 13.4.
- **13.9 RSA with the private key:** `rsa_private`, up to 4096 bits, for `crypto.subtle`, which does the padding. By the Chinese remainder theorem, in constant time for a key of a given size. The result is checked with the public exponent before anybody gets it, as a wrong one would tell a prime.
