// HMAC and HKDF over SHA-256. Services 11.2
package crypto_hash

// The two hashes of one key, ready for the text. A copy starts another text under the same key.
Hmac :: struct {
	inner, outer: Sha256,
}

// RFC 2104, section 2: a key longer than a block is hashed first.
hmac_begin :: proc "contextless" (m: ^Hmac, key: []u8) {
	pad: [64]u8
	if len(key) > len(pad) {
		h: Sha256
		sha256_begin(&h)
		sha256_add(&h, key)
		digest := sha256_end(&h)
		copy(pad[:], digest[:])
	} else {
		copy(pad[:], key)
	}
	for &b in pad {
		b ~= 0x36 // ipad
	}
	sha256_begin(&m.inner)
	sha256_add(&m.inner, pad[:])
	for &b in pad {
		b ~= 0x36 ~ 0x5C // to opad
	}
	sha256_begin(&m.outer)
	sha256_add(&m.outer, pad[:])
}

hmac_end :: proc "contextless" (m: ^Hmac) -> [32]u8 {
	digest := sha256_end(&m.inner)
	sha256_add(&m.outer, digest[:])
	return sha256_end(&m.outer)
}

hmac_sha256 :: proc "contextless" (key: []u8, data: []u8) -> [32]u8 {
	m: Hmac
	hmac_begin(&m, key)
	sha256_add(&m.inner, data)
	return hmac_end(&m)
}

// RFC 5869, section 2.2. No salt is the same as one of zeroes.
hkdf_extract :: proc "contextless" (salt, secret: []u8) -> [32]u8 {
	return hmac_sha256(salt, secret)
}

// RFC 5869, section 2.3. False if `out` is longer than 255 hashes, the most there is.
hkdf_expand :: proc "contextless" (key: [32]u8, info: []u8, out: []u8) -> bool {
	if len(out) > 255 * 32 {
		return false
	}
	key := key
	keyed: Hmac
	hmac_begin(&keyed, key[:])
	block: [32]u8
	for i := 0; i * 32 < len(out); i += 1 {
		m := keyed
		if i > 0 {
			sha256_add(&m.inner, block[:])
		}
		sha256_add(&m.inner, info)
		counter := [1]u8{u8(i + 1)}
		sha256_add(&m.inner, counter[:])
		block = hmac_end(&m)
		copy(out[i * 32:], block[:])
	}
	return true
}
