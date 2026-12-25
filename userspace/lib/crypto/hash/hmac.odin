#+vet !unused-procedures
// HMAC and HKDF over SHA-256, SHA-384 and SHA-512. Services 11.2
package lib_crypto_hash

import "../secret"

Kind :: enum u8 {Sha256, Sha384, Sha512}

DIGEST_BYTES_MOST :: 64

// What `stack_wipe` has to reach below what is done with a key: the hashes of the key, and the words of the last block
@(private)
STACK_BYTES :: 4096

digest_bytes :: proc "contextless" (kind: Kind) -> int {
	switch kind {
	case .Sha256: return 32
	case .Sha384: return 48
	case .Sha512: return 64
	}
	return 0
}

// The hash of the parts one after another. Only the first digest_bytes of it count, here and below.
digest_of :: proc "contextless" (kind: Kind, parts: ..[]u8) -> (digest: [DIGEST_BYTES_MOST]u8) {
	one :: proc "contextless" ($Word: typeid, kind: Kind, parts: [][]u8, digest: ^[DIGEST_BYTES_MOST]u8) {
		h: Sha2(Word)
		sha2_begin(&h, kind)
		for part in parts {
			sha2_add(&h, part)
		}
		sha2_end(&h, digest[:digest_bytes(kind)])
	}
	switch kind {
	case .Sha256:          one(u32, kind, parts, &digest)
	case .Sha384, .Sha512: one(u64, kind, parts, &digest)
	}
	return
}

// The two hashes of one key, ready for the text. A copy starts another text under the same key.
@(private)
Hmac :: struct($Word: typeid) {
	kind:         Kind,
	inner, outer: Sha2(Word),
}

// The word is that of the kind.
@(private)
sha2_begin :: proc "contextless" (h: ^Sha2($Word), kind: Kind) {
	when Word == u32 {
		sha256_begin(h)
	} else {
		if kind == .Sha512 {
			sha512_begin(h)
		} else {
			sha384_begin(h)
		}
	}
}

// RFC 2104, section 2: a key longer than a block is hashed first.
@(private)
hmac_begin :: proc "contextless" (m: ^Hmac($Word), kind: Kind, key: []u8) {
	m.kind = kind
	pad: [16 * size_of(Word)]u8
	defer secret.wipe(&pad)
	if len(key) > len(pad) {
		h: Sha2(Word)
		sha2_begin(&h, kind)
		sha2_add(&h, key)
		sha2_end(&h, pad[:digest_bytes(kind)])
	} else {
		copy(pad[:], key)
	}
	for &b in pad {
		b ~= 0x36 // ipad
	}
	sha2_begin(&m.inner, kind)
	sha2_add(&m.inner, pad[:])
	for &b in pad {
		b ~= 0x36 ~ 0x5C // to opad
	}
	sha2_begin(&m.outer, kind)
	sha2_add(&m.outer, pad[:])
}

@(private)
hmac_end :: proc "contextless" (m: ^Hmac($Word), digest: ^[DIGEST_BYTES_MOST]u8) {
	bytes := digest_bytes(m.kind)
	sha2_end(&m.inner, digest[:bytes])
	sha2_add(&m.outer, digest[:bytes])
	sha2_end(&m.outer, digest[:bytes])
}

hmac :: proc "contextless" (kind: Kind, key, data: []u8) -> (digest: [DIGEST_BYTES_MOST]u8) {
	one :: #force_no_inline proc "contextless" ($Word: typeid, kind: Kind, key, data: []u8, digest: ^[DIGEST_BYTES_MOST]u8) {
		m: Hmac(Word)
		hmac_begin(&m, kind, key)
		sha2_add(&m.inner, data)
		hmac_end(&m, digest)
	}
	switch kind {
	case .Sha256:          one(u32, kind, key, data, &digest)
	case .Sha384, .Sha512: one(u64, kind, key, data, &digest)
	}
	secret.stack_wipe(STACK_BYTES)
	return
}

// RFC 5869, section 2.2. No salt is the same as one of zeroes.
hkdf_extract :: proc "contextless" (kind: Kind, salt, secret: []u8) -> [DIGEST_BYTES_MOST]u8 {
	return hmac(kind, salt, secret)
}

// RFC 5869, section 2.3. False if `out` is longer than 255 hashes, the most there is.
hkdf_expand :: proc "contextless" (kind: Kind, key, info, out: []u8) -> bool {
	expand :: #force_no_inline proc "contextless" ($Word: typeid, kind: Kind, key, info, out: []u8) {
		keyed: Hmac(Word)
		hmac_begin(&keyed, kind, key)
		bytes := digest_bytes(kind)
		block: [DIGEST_BYTES_MOST]u8
		for i := 0; i * bytes < len(out); i += 1 {
			m := keyed
			if i > 0 {
				sha2_add(&m.inner, block[:bytes])
			}
			sha2_add(&m.inner, info)
			counter := [1]u8{u8(i + 1)}
			sha2_add(&m.inner, counter[:])
			hmac_end(&m, &block)
			copy(out[i * bytes:], block[:bytes])
		}
	}
	if len(out) > 255 * digest_bytes(kind) {
		return false
	}
	switch kind {
	case .Sha256:          expand(u32, kind, key, info, out)
	case .Sha384, .Sha512: expand(u64, kind, key, info, out)
	}
	secret.stack_wipe(STACK_BYTES)
	return true
}
