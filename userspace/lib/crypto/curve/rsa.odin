/*
Checking RSA signatures, PKCS #1 v1.5 and PSS, after RFC 8017. Nothing here is secret, so the time
taken varies with the values. Services 13.2
*/
package curve

import "base:intrinsics"
import "../hash"

Digest :: enum u8 {Sha256, Sha384}

RSA_BITS_LEAST :: 2048
RSA_BITS_MOST :: 4096
RSA_BYTES_MOST :: RSA_BITS_MOST / 8

// RFC 8017, 9.2, note 1: the DER of DigestInfo up to the digest itself
@(rodata)
SHA256_INFO := [19]u8{
	0x30, 0x31, 0x30, 0x0D, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20,
}
@(rodata)
SHA384_INFO := [19]u8{
	0x30, 0x41, 0x30, 0x0D, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02, 0x05, 0x00, 0x04, 0x30,
}

/*
Whether `signature` signs the digest `value` under the public key. Modulus and exponent are
big-endian, with or without leading zeroes. PSS is as TLS 1.3 has it: MGF1 over the same hash and
a salt as long as the digest. RFC 8017, 8.1.2 and 8.2.2
*/
rsa_verify :: proc "contextless" (modulus, exponent: []u8, digest: Digest, value, signature: []u8, pss: bool) -> bool {
	size: int
	switch digest {
	case .Sha256: size = 32
	case .Sha384: size = 48
	case: return false
	}
	digits, power := bytes_trim(modulus), bytes_trim(exponent)
	k := len(digits)
	if len(value) != size || k == 0 || k > RSA_BYTES_MOST || len(signature) != k || len(power) > 4 {
		return false
	}
	bits := 8 * k - int(intrinsics.count_leading_zeros(digits[0]))
	e: [1]u64
	big_load(e[:], power)
	if bits < RSA_BITS_LEAST || digits[k - 1] & 1 == 0 || e[0] < 3 || e[0] & 1 == 0 {
		return false
	}
	em: [RSA_BYTES_MOST]u8
	if !rsa_public(em[:k], digits, e[:], signature) {
		return false
	}
	if pss {
		return pss_check(em[:k], bits - 1, digest, value)
	}
	return pkcs1_check(em[:k], digest, value)
}

// em = signature^e mod n, false if the signature is not below n. RFC 8017, 5.2.2
rsa_public :: proc "contextless" (em, modulus: []u8, e: []u64, signature: []u8) -> bool {
	count := (len(modulus) + 7) / 8
	n, s, rr, base, result: Limbs
	big_load(n[:count], modulus)
	big_load(s[:count], signature)
	if !big_less(s[:count], n[:count]) {
		return false
	}
	m := modulus_make(n[:count])
	mod_square_of_r(m, rr[:count])
	mod_mul(m, base[:count], s[:count], rr[:count])
	mod_power(m, result[:count], base[:count], e)
	one := Limbs{0 = 1}
	mod_mul(m, result[:count], result[:count], one[:count])
	big_store(em, result[:count])
	return true
}

/*
Builds the one block a good signature can give and compares all of it: the padding of the signature
is never parsed. RFC 8017, 8.2.2 and 9.2
*/
pkcs1_check :: proc "contextless" (em: []u8, digest: Digest, value: []u8) -> bool {
	info := SHA256_INFO[:] if digest == .Sha256 else SHA384_INFO[:]
	// 00 01 FF .. FF 00, then the DigestInfo
	want: [RSA_BYTES_MOST]u8
	at := len(em) - len(info) - len(value)
	want[1] = 0x01
	for i in 2 ..< at - 1 {
		want[i] = 0xFF
	}
	copy(want[at:], info)
	copy(want[at + len(info):], value)
	return bytes_equal(em, want[:len(em)])
}

// EMSA-PSS-VERIFY with a salt as long as the digest. Unmasks `em` in place. RFC 8017, 9.1.2
pss_check :: proc "contextless" (em: []u8, bits: int, digest: Digest, value: []u8) -> bool {
	em := em
	// The encoded message has `bits` bits, one byte less than the modulus if that is 8i + 1 bits.
	if len(em) > (bits + 7) / 8 {
		if em[0] != 0 {
			return false
		}
		em = em[1:]
	}
	size := len(value)
	if em[len(em) - 1] != 0xBC {
		return false
	}
	db := em[:len(em) - size - 1]
	h := em[len(db):][:size]
	unused := 8 * len(em) - bits // bits at the top that must be 0
	spare := uint(unused)
	if db[0] >> (8 - spare) != 0 {
		return false
	}

	// MGF1, RFC 8017, B.2.1: db ^= Hash(h || 0) || Hash(h || 1) || ...
	block: [48]u8
	for at := 0; at < len(db); at += size {
		counter := u32(at / size)
		c := [4]u8{u8(counter >> 24), u8(counter >> 16), u8(counter >> 8), u8(counter)}
		hash_parts(digest, {h, c[:], nil}, block[:])
		for i in 0 ..< min(size, len(db) - at) {
			db[at + i] ~= block[i]
		}
	}
	db[0] &= 0xFF >> spare

	// db is zeroes, then 01, then the salt.
	zeroes := len(db) - size - 1
	for b in db[:zeroes] {
		if b != 0 {
			return false
		}
	}
	if db[zeroes] != 0x01 {
		return false
	}
	eight: [8]u8
	hash_parts(digest, {eight[:], value, db[zeroes + 1:]}, block[:])
	return bytes_equal(h, block[:size])
}

// The hash of the parts one after another, at the start of `out`
hash_parts :: proc "contextless" (digest: Digest, parts: [3][]u8, out: []u8) {
	switch digest {
	case .Sha256:
		h: hash.Sha256
		hash.sha256_begin(&h)
		for part in parts {
			hash.sha256_add(&h, part)
		}
		sum := hash.sha256_end(&h)
		copy(out, sum[:])
	case .Sha384:
		h: hash.Sha384
		hash.sha384_begin(&h)
		for part in parts {
			hash.sha384_add(&h, part)
		}
		sum := hash.sha384_end(&h)
		copy(out, sum[:])
	}
}

bytes_equal :: proc "contextless" (a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for x, i in a {
		if x != b[i] {
			return false
		}
	}
	return true
}
