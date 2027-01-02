#+vet !unused-procedures
/*
ML-KEM together with a curve, so that both have to be broken: MLKEM768-P256, MLKEM768-X25519 (which is X-Wing) and
MLKEM1024-P384. Keys and ciphertexts are those of ML-KEM and then those of the curve. Services 25.5
https://datatracker.ietf.org/doc/draft-irtf-cfrg-concrete-hybrid-kems/
*/
// [doc:services/25#25]
package hybrid

import "../curve"
import "../kem"
import "../secret"

Kind :: enum u8 {Kem_768_P256, Kem_768_X25519, Kem_1024_P384}

@(private="file")
Params :: struct {
	size:       kem.Size,
	is_x25519:  bool,
	group:      curve.Curve, // if it is not X25519
	seed_bytes: int, // from which the secret number of the curve is taken
	label:      string,
}

@(private="file", rodata)
KINDS := [Kind]Params {
	.Kem_768_P256   = {size = .Kem_768, group = .P256, seed_bytes = 128, label = "MLKEM768-P256"},
	.Kem_768_X25519 = {size = .Kem_768, is_x25519 = true, seed_bytes = 32, label = "\\.//^\\"},
	.Kem_1024_P384  = {size = .Kem_1024, group = .P384, seed_bytes = 48, label = "MLKEM1024-P384"},
}

SEED_BYTES :: 32 // a private key is kept as this
RANDOM_BYTES :: 32 + 128 // for the message of ML-KEM, and for the curve
PUBLIC_KEY_BYTES_MOST :: kem.PUBLIC_KEY_BYTES_MOST + curve.ECDH_PUBLIC_BYTES_MOST

public_key_bytes :: proc "contextless" (kind: Kind) -> int {
	return kem.public_key_bytes(KINDS[kind].size) + point_bytes(KINDS[kind])
}

ciphertext_bytes :: proc "contextless" (kind: Kind) -> int {
	return kem.ciphertext_bytes(KINDS[kind].size) + point_bytes(KINDS[kind])
}

// The public key of a seed. Not ok if `public` has a wrong length, or if the seed gives no number for the curve, which never
// happens by chance.
public_make :: proc "contextless" (kind: Kind, seed: [SEED_BYTES]u8, public: []u8) -> (ok: bool) {
	private: [kem.PRIVATE_KEY_BYTES_MOST]u8
	number: [curve.ECDH_SECRET_BYTES_MOST]u8
	defer secret.wipe(&private)
	defer secret.wipe(&number)
	return expand(kind, seed, public, &private, &number)
}

// Makes a secret, and what tells it to the holder of the seed. Not ok if that is no public key, or if `ciphertext` has a wrong length.
encapsulate :: proc "contextless" (kind: Kind, public: []u8, random: [RANDOM_BYTES]u8, ciphertext: []u8) -> (shared: [32]u8, ok: bool) {
	p := KINDS[kind]
	if len(public) != public_key_bytes(kind) || len(ciphertext) != ciphertext_bytes(kind) {
		return
	}
	random := random
	number, agreed: [curve.ECDH_SECRET_BYTES_MOST]u8
	first, m: [32]u8
	defer secret.wipe(&random)
	defer secret.wipe(&number)
	defer secret.wipe(&agreed)
	defer secret.wipe(&first)
	defer secret.wipe(&m)
	copy(m[:], random[:32])
	split, split_sent := kem.public_key_bytes(p.size), kem.ciphertext_bytes(p.size)
	point, sent := public[split:], ciphertext[split_sent:]
	size := number_bytes(p)
	is_found: bool
	for at := 32; at + size <= 32 + p.seed_bytes && !is_found; at += size {
		copy(number[:size], random[at:][:size])
		is_found = point_make(p, number[:size], sent)
	}
	if !is_found || !point_agree(p, number[:size], point, agreed[:size]) {
		return
	}
	first = kem.encapsulate_sized(p.size, public[:split], m, ciphertext[:split_sent]) or_return
	return combine(p, first[:], agreed[:size], sent, point), true
}

// The secret that was made with the public key of `seed`. Not ok if the ciphertext has a wrong length or no point of the curve.
decapsulate :: proc "contextless" (kind: Kind, seed: [SEED_BYTES]u8, ciphertext: []u8) -> (shared: [32]u8, ok: bool) {
	p := KINDS[kind]
	if len(ciphertext) != ciphertext_bytes(kind) {
		return
	}
	public: [PUBLIC_KEY_BYTES_MOST]u8
	private: [kem.PRIVATE_KEY_BYTES_MOST]u8
	number, agreed: [curve.ECDH_SECRET_BYTES_MOST]u8
	first: [32]u8
	defer secret.wipe(&private)
	defer secret.wipe(&number)
	defer secret.wipe(&agreed)
	defer secret.wipe(&first)
	whole := public[:public_key_bytes(kind)]
	expand(kind, seed, whole, &private, &number) or_return
	split, size := kem.ciphertext_bytes(p.size), number_bytes(p)
	sent := ciphertext[split:]
	point_agree(p, number[:size], sent, agreed[:size]) or_return
	first = kem.decapsulate_sized(p.size, private[:kem.private_key_bytes(p.size)], ciphertext[:split]) or_return
	return combine(p, first[:], agreed[:size], sent, whole[kem.public_key_bytes(p.size):]), true
}

// Both private keys of a seed, and the public one
@(private="file")
expand :: proc "contextless" (
	kind: Kind, seed: [SEED_BYTES]u8, public: []u8, private: ^[kem.PRIVATE_KEY_BYTES_MOST]u8, number: ^[curve.ECDH_SECRET_BYTES_MOST]u8,
) -> bool {
	p := KINDS[kind]
	if len(public) != public_key_bytes(kind) {
		return false
	}
	seed := seed
	s: kem.Sponge
	d, z: [32]u8
	defer secret.wipe(&seed)
	defer secret.wipe(&s)
	defer secret.wipe(&d)
	defer secret.wipe(&z)
	kem.shake_256_begin(&s)
	kem.sponge_add(&s, seed[:])
	kem.sponge_take(&s, d[:])
	kem.sponge_take(&s, z[:])
	split, size := kem.public_key_bytes(p.size), number_bytes(p)
	kem.key_make_sized(p.size, d, z, public[:split], private[:kem.private_key_bytes(p.size)])
	for _ in 0 ..< p.seed_bytes / size { // the first that is a secret number
		kem.sponge_take(&s, number[:size])
		if point_make(p, number[:size], public[split:]) {
			return true
		}
	}
	return false
}

// One secret of both. That of ML-KEM already depends on its ciphertext and key, so only those of the curve are needed.
@(private="file")
combine :: proc "contextless" (p: Params, first, agreed, sent, point: []u8) -> (shared: [32]u8) {
	s: kem.Sponge
	defer secret.wipe(&s)
	kem.sha3_256_begin(&s)
	kem.sponge_add(&s, first)
	kem.sponge_add(&s, agreed)
	kem.sponge_add(&s, sent)
	kem.sponge_add(&s, point)
	kem.sponge_add(&s, transmute([]u8)p.label)
	kem.sponge_take(&s, shared[:])
	return
}

// -- The curve --

@(private="file")
number_bytes :: proc "contextless" (p: Params) -> int {
	return 32 if p.is_x25519 else curve.ecdh_secret_bytes(p.group)
}

@(private="file")
point_bytes :: proc "contextless" (p: Params) -> int {
	return 32 if p.is_x25519 else curve.ecdh_public_bytes(p.group)
}

@(private="file")
point_make :: proc "contextless" (p: Params, number, point: []u8) -> bool {
	if !p.is_x25519 {
		return curve.ecdh_public(p.group, number, point)
	}
	made := curve.x25519_public((^[32]u8)(raw_data(number))^)
	copy(point, made[:])
	return true
}

@(private="file")
point_agree :: proc "contextless" (p: Params, number, point, agreed: []u8) -> bool {
	if !p.is_x25519 {
		return curve.ecdh_shared(p.group, number, point, agreed)
	}
	// All zeroes are no error here, as the point is part of what is hashed.
	both, _ := curve.x25519((^[32]u8)(raw_data(number))^, (^[32]u8)(raw_data(point))^)
	defer secret.wipe(&both)
	copy(agreed, both[:])
	return true
}
