#+vet !unused-procedures
/*
SHA-1, and HMAC, HKDF, PBKDF2 and the PRF of 802.11 over it. Collisions of SHA-1 are known, so it is only for formats and protocols
that prescribe it: Wi-Fi keys, git, the WebSocket handshake, and WebCrypto. Services 11.3
*/
// [doc:services/11#11]
package lib_crypto_hash

import "base:intrinsics"
import "../secret"

SHA1_BYTES :: 20

// The caller owns it, and may copy it.
Sha1 :: struct {
	state:  [5]u32,
	block:  [64]u8, // input that does not fill a block yet
	length: u64, // of all that was added, in bytes
}

sha1_begin :: proc "contextless" (h: ^Sha1) {
	h^ = {state = {0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0}} // [spec:fips-180-4#5.3.1]
}

sha1_add :: proc "contextless" (h: ^Sha1, data: []u8) {
	data := data
	at := int(h.length % size_of(h.block))
	h.length += u64(len(data))
	if at > 0 {
		count := copy(h.block[at:], data)
		data = data[count:]
		if at + count < size_of(h.block) {
			return
		}
		sha1_block(&h.state, raw_data(&h.block))
	}
	for ; len(data) >= size_of(h.block); data = data[size_of(h.block):] {
		sha1_block(&h.state, raw_data(data))
	}
	copy(h.block[:], data)
}

// Wipes the state.
sha1_end :: proc "contextless" (h: ^Sha1) -> (digest: [SHA1_BYTES]u8) {
	// [spec:fips-180-4#5.1.1]: a one, zeroes, and the length in bits at the end of a block
	bits := h.length * 8
	at := int(h.length % size_of(h.block))
	h.block[at] = 0x80
	for &b in h.block[at + 1:] {
		b = 0
	}
	if at >= 56 {
		sha1_block(&h.state, raw_data(&h.block))
		h.block = {}
	}
	(^u64be)(&h.block[56])^ = u64be(bits)
	sha1_block(&h.state, raw_data(&h.block))
	for word, i in h.state {
		(^[4]u8)(&digest[i * 4])^ = transmute([4]u8)u32be(word)
	}
	secret.wipe(h)
	return
}

// [spec:fips-180-4#6.1.2], with the schedule in the 16 words that are still needed
@(private = "file")
sha1_block :: proc "contextless" (state: ^[5]u32, block: [^]u8) {
	w: [16]u32
	for &word, i in w {
		word = u32(intrinsics.unaligned_load((^u32be)(&block[i * 4])))
	}
	a, b, c, d, e := state[0], state[1], state[2], state[3], state[4]
	for t in 0 ..< 80 {
		if t >= 16 {
			w[t & 15] = left(w[(t - 3) & 15] ~ w[(t - 8) & 15] ~ w[(t - 14) & 15] ~ w[t & 15], 1)
		}
		f, k: u32
		switch t / 20 {
		case 0: f, k = d ~ (b & (c ~ d)), 0x5a827999
		case 1: f, k = b ~ c ~ d, 0x6ed9eba1
		case 2: f, k = (b & c) | (d & (b | c)), 0x8f1bbcdc
		case:   f, k = b ~ c ~ d, 0xca62c1d6
		}
		a, b, c, d, e = left(a, 5) + f + e + k + w[t & 15], a, left(b, 30), c, d
	}
	state[0] += a
	state[1] += b
	state[2] += c
	state[3] += d
	state[4] += e
}

@(private = "file")
left :: proc "contextless" (x: u32, count: uint) -> u32 {
	return x << count | x >> (32 - count)
}

// Both hashes of one key, ready for the text. A copy starts another text under the same key.
Hmac_Sha1 :: struct {
	inner, outer: Sha1,
}

// [spec:rfc-2104#2]: a key longer than a block is hashed first.
hmac_sha1_begin :: proc "contextless" (m: ^Hmac_Sha1, key: []u8) {
	pad: [64]u8
	defer secret.wipe(&pad)
	if len(key) > len(pad) {
		h: Sha1
		sha1_begin(&h)
		sha1_add(&h, key)
		digest := sha1_end(&h)
		copy(pad[:], digest[:])
		secret.wipe(&digest)
	} else {
		copy(pad[:], key)
	}
	for &b in pad {
		b ~= 0x36 // ipad
	}
	sha1_begin(&m.inner)
	sha1_add(&m.inner, pad[:])
	for &b in pad {
		b ~= 0x36 ~ 0x5C // to opad
	}
	sha1_begin(&m.outer)
	sha1_add(&m.outer, pad[:])
}

hmac_sha1_end :: proc "contextless" (m: ^Hmac_Sha1) -> [SHA1_BYTES]u8 {
	digest := sha1_end(&m.inner)
	sha1_add(&m.outer, digest[:])
	return sha1_end(&m.outer)
}

hmac_sha1 :: proc "contextless" (key, data: []u8) -> [SHA1_BYTES]u8 {
	defer secret.stack_wipe(STACK_BYTES)
	return one(key, data)

	one :: #force_no_inline proc "contextless" (key, data: []u8) -> [SHA1_BYTES]u8 {
		m: Hmac_Sha1
		hmac_sha1_begin(&m, key)
		sha1_add(&m.inner, data)
		return hmac_sha1_end(&m)
	}
}

// [spec:rfc-5869#2.3], with HMAC-SHA1. `key` is what hmac_sha1(salt, secret) gave. False if `out` is longer than 255
// hashes.
hkdf_expand_sha1 :: proc "contextless" (key, info, out: []u8) -> bool {
	if len(out) > 255 * SHA1_BYTES {
		return false
	}
	expand(key, info, out)
	secret.stack_wipe(STACK_BYTES)
	return true

	expand :: #force_no_inline proc "contextless" (key, info, out: []u8) {
		keyed: Hmac_Sha1
		hmac_sha1_begin(&keyed, key)
		block: [SHA1_BYTES]u8
		for i := 0; i * SHA1_BYTES < len(out); i += 1 {
			m := keyed
			if i > 0 {
				sha1_add(&m.inner, block[:])
			}
			sha1_add(&m.inner, info)
			counter := [1]u8{u8(i + 1)}
			sha1_add(&m.inner, counter[:])
			block = hmac_sha1_end(&m)
			copy(out[i * SHA1_BYTES:], block[:])
		}
	}
}

// PBKDF2 with HMAC-SHA1. `go_on` and the result are as for `pbkdf2`. RFC 8018, section 5.2
pbkdf2_sha1 :: proc "contextless" (
	password, salt: []u8, iterations: int, out: []u8, go_on: proc "contextless" (user_ptr: rawptr) -> bool = nil, user_ptr: rawptr = nil,
) -> (ok: bool) {
	ok = derive(password, salt, iterations, out, go_on, user_ptr)
	secret.stack_wipe(STACK_BYTES)
	return

	derive :: #force_no_inline proc "contextless" (
		password, salt: []u8, iterations: int, out: []u8, go_on: proc "contextless" (user_ptr: rawptr) -> bool, user_ptr: rawptr,
	) -> bool {
		keyed: Hmac_Sha1
		hmac_sha1_begin(&keyed, password)
		salted := keyed
		sha1_add(&salted.inner, salt)
		done := 0 // iterations of all blocks
		for i := 0; i * SHA1_BYTES < len(out); i += 1 {
			u, sum: [SHA1_BYTES]u8
			for round in 0 ..< iterations {
				done += 1
				if done % PBKDF2_PART == 0 && go_on != nil && !go_on(user_ptr) {
					return false
				}
				m := salted if round == 0 else keyed
				if round == 0 {
					number := transmute([4]u8)u32be(i + 1)
					sha1_add(&m.inner, number[:])
				} else {
					sha1_add(&m.inner, u[:])
				}
				u = hmac_sha1_end(&m)
				sum ~= u
			}
			copy(out[i * SHA1_BYTES:], sum[:])
		}
		return true
	}
}

// IEEE 802.11-2020, 12.7.1.2 "PRF": as many bytes as `out` has, from HMAC-SHA1(key, label || 0 || data || counter)
prf_sha1 :: proc "contextless" (key: []u8, label: string, data, out: []u8) {
	derive(key, label, data, out)
	secret.stack_wipe(STACK_BYTES)

	derive :: #force_no_inline proc "contextless" (key: []u8, label: string, data, out: []u8) {
		keyed: Hmac_Sha1
		hmac_sha1_begin(&keyed, key)
		sha1_add(&keyed.inner, transmute([]u8)label)
		zero := [1]u8{}
		sha1_add(&keyed.inner, zero[:])
		sha1_add(&keyed.inner, data)
		for i := 0; i * SHA1_BYTES < len(out); i += 1 {
			m := keyed
			counter := [1]u8{u8(i)}
			sha1_add(&m.inner, counter[:])
			digest := hmac_sha1_end(&m)
			copy(out[i * SHA1_BYTES:], digest[:])
		}
	}
}