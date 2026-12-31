#+vet !unused-procedures
/*
X25519 after RFC 7748, in constant time: no branch and no index depends on the scalar or on a
value of the field. Services 13.1
*/
// [spec:rfc-7748] [doc:services/13#13]
package curve

import "../secret"

// What `stack_wipe` has to reach below what is done with a secret number: the ladder, or signing
@(private)
STACK_BYTES :: 4096

// A number modulo p = 2^255 - 19 is five limbs of 51 bits. A limb may run a little over until the
// number is stored, and fe_mul takes limbs below 2^53.
Fe :: [5]u64

FE_MASK :: u64(1) << 51 - 1
A24 :: 121665 // [spec:rfc-7748#5]

// [spec:rfc-7748#5] and [spec:rfc-7748#6.1]: false if the result is all zeroes, as for a point of small order.
x25519 :: proc "contextless" (scalar, point: [32]u8) -> (shared: [32]u8, ok: bool) {
	shared = x25519_ladder(scalar, point)
	secret.stack_wipe(STACK_BYTES)
	folded: u8
	for b in shared {
		folded |= b
	}
	return shared, folded != 0
}

// [spec:rfc-7748#6.1]
x25519_public :: proc "contextless" (scalar: [32]u8) -> [32]u8 {
	defer secret.stack_wipe(STACK_BYTES)
	return x25519_ladder(scalar, {0 = 9})
}

// [spec:rfc-7748#5]
x25519_ladder :: #force_no_inline proc "contextless" (scalar, point: [32]u8) -> [32]u8 {
	k := scalar
	defer secret.wipe(&k)
	k[0] &= 248
	k[31] = k[31] & 127 | 64
	x1 := fe_load(point)
	x2, z2, x3, z3 := Fe{0 = 1}, Fe{}, x1, Fe{0 = 1}
	swap: u64
	for t := 254; t >= 0; t -= 1 {
		bit := u64(k[t >> 3] >> uint(t & 7) & 1)
		swap ~= bit
		fe_swap(&x2, &x3, swap)
		fe_swap(&z2, &z3, swap)
		swap = bit

		a, b := fe_add(x2, z2), fe_sub(x2, z2)
		aa, bb := fe_mul(a, a), fe_mul(b, b)
		e := fe_sub(aa, bb)
		da := fe_mul(fe_sub(x3, z3), a)
		cb := fe_mul(fe_add(x3, z3), b)
		sum, difference := fe_add(da, cb), fe_sub(da, cb)
		x3 = fe_mul(sum, sum)
		z3 = fe_mul(x1, fe_mul(difference, difference))
		x2 = fe_mul(aa, bb)
		z2 = fe_mul(e, fe_add(aa, fe_scale(e, A24)))
	}
	fe_swap(&x2, &x3, swap)
	fe_swap(&z2, &z3, swap)
	return fe_store(fe_mul(x2, fe_invert(z2)))
}

// z^(p - 2). The exponent, 2^255 - 21, is public: all its bits are set but bits 2 and 4.
fe_invert :: proc "contextless" (z: Fe) -> Fe {
	r := z
	for i := 253; i >= 0; i -= 1 {
		r = fe_mul(r, r)
		if i != 2 && i != 4 {
			r = fe_mul(r, z)
		}
	}
	return r
}

// Swaps a and b if bit is 1. [spec:rfc-7748#5]
fe_swap :: proc "contextless" (a, b: ^Fe, bit: u64) {
	mask := secret.mask(bit)
	for i in 0 ..< 5 {
		change := mask & (a[i] ~ b[i])
		a[i] ~= change
		b[i] ~= change
	}
}

fe_add :: proc "contextless" (a, b: Fe) -> (r: Fe) {
	for i in 0 ..< 5 {
		r[i] = a[i] + b[i]
	}
	return
}

// a + 2p - b, so that no limb goes below zero. b must come from fe_mul or fe_load.
fe_sub :: proc "contextless" (a, b: Fe) -> (r: Fe) {
	r[0] = a[0] + 2 * (FE_MASK - 18) - b[0]
	for i in 1 ..< 5 {
		r[i] = a[i] + 2 * FE_MASK - b[i]
	}
	return
}

// 2^255 = 19 modulo p, so what passes the top comes back at the bottom times 19.
fe_mul :: proc "contextless" (a, b: Fe) -> Fe {
	m :: #force_inline proc "contextless" (x, y: u64) -> u128 {
		return u128(x) * u128(y)
	}
	b1, b2, b3, b4 := 19 * b[1], 19 * b[2], 19 * b[3], 19 * b[4]
	return fe_carry({
		m(a[0], b[0]) + m(a[1], b4) + m(a[2], b3) + m(a[3], b2) + m(a[4], b1),
		m(a[0], b[1]) + m(a[1], b[0]) + m(a[2], b4) + m(a[3], b3) + m(a[4], b2),
		m(a[0], b[2]) + m(a[1], b[1]) + m(a[2], b[0]) + m(a[3], b4) + m(a[4], b3),
		m(a[0], b[3]) + m(a[1], b[2]) + m(a[2], b[1]) + m(a[3], b[0]) + m(a[4], b4),
		m(a[0], b[4]) + m(a[1], b[3]) + m(a[2], b[2]) + m(a[3], b[1]) + m(a[4], b[0]),
	})
}

fe_scale :: proc "contextless" (a: Fe, by: u64) -> Fe {
	wide: [5]u128
	for i in 0 ..< 5 {
		wide[i] = u128(a[i]) * u128(by)
	}
	return fe_carry(wide)
}

fe_carry :: proc "contextless" (wide: [5]u128) -> (r: Fe) {
	carry: u64
	for i in 0 ..< 5 {
		sum := wide[i] + u128(carry)
		r[i] = u64(sum) & FE_MASK
		carry = u64(sum >> 51)
	}
	r[0] += 19 * carry
	r[1] += r[0] >> 51
	r[0] &= FE_MASK
	return
}

// [spec:rfc-7748#5]: little-endian, the top bit ignored. A number of p or more counts modulo p.
fe_load :: proc "contextless" (bytes: [32]u8) -> (r: Fe) {
	words: [4]u64
	for b, i in bytes {
		words[i / 8] |= u64(b) << uint(8 * (i % 8))
	}
	r[0] = words[0] & FE_MASK
	r[1] = (words[0] >> 51 | words[1] << 13) & FE_MASK
	r[2] = (words[1] >> 38 | words[2] << 26) & FE_MASK
	r[3] = (words[2] >> 25 | words[3] << 39) & FE_MASK
	r[4] = words[3] >> 12 & FE_MASK
	return
}

// The one form below p. a comes from fe_mul, so it is below 2p.
fe_store :: proc "contextless" (a: Fe) -> (bytes: [32]u8) {
	r := a
	// q is 1 if r >= p, which is if r + 19 reaches 2^255.
	q := (r[0] + 19) >> 51
	for i in 1 ..< 5 {
		q = (r[i] + q) >> 51
	}
	r[0] += 19 * q
	for i in 0 ..< 4 {
		r[i + 1] += r[i] >> 51
		r[i] &= FE_MASK
	}
	r[4] &= FE_MASK
	words := [4]u64{
		r[0] | r[1] << 51,
		r[1] >> 13 | r[2] << 38,
		r[2] >> 26 | r[3] << 25,
		r[3] >> 39 | r[4] << 12,
	}
	for i in 0 ..< 32 {
		bytes[i] = u8(words[i / 8] >> uint(8 * (i % 8)))
	}
	return
}
