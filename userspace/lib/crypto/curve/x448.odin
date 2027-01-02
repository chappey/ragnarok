#+vet !unused-procedures
/*
X448 after RFC 7748, in constant time like x25519.odin, and the field that ed448.odin shares. Services 13.7
*/
// [spec:rfc-7748] [doc:services/13#13]
package curve

import "../secret"

// What `stack_wipe` has to reach below what is done with a secret number on this field, whose products are wider
@(private)
STACK_BYTES_448 :: 8192

// A number modulo p = 2^448 - 2^224 - 1 is eight limbs of 56 bits. A limb may run a little over until the
// number is stored, and gf_mul takes limbs below 2^59.
Gf :: [8]u64

GF_MASK :: u64(1) << 56 - 1
GF_A24 :: 39081 // [spec:rfc-7748#5]

// [spec:rfc-7748#5] and [spec:rfc-7748#6.2]: false if the result is all zeroes, as for a point of small order.
x448 :: proc "contextless" (scalar, point: [56]u8) -> (shared: [56]u8, ok: bool) {
	shared = x448_ladder(scalar, point)
	secret.stack_wipe(STACK_BYTES_448)
	folded: u8
	for b in shared {
		folded |= b
	}
	return shared, folded != 0
}

// [spec:rfc-7748#6.2]
x448_public :: proc "contextless" (scalar: [56]u8) -> [56]u8 {
	defer secret.stack_wipe(STACK_BYTES_448)
	return x448_ladder(scalar, {0 = 5})
}

// [spec:rfc-7748#5]
@(private="file")
x448_ladder :: #force_no_inline proc "contextless" (scalar, point: [56]u8) -> [56]u8 {
	k := scalar
	defer secret.wipe(&k)
	k[0] &= 252
	k[55] |= 128
	x1 := gf_load(point)
	x2, z2, x3, z3 := Gf{0 = 1}, Gf{}, x1, Gf{0 = 1}
	swap: u64
	for t := 447; t >= 0; t -= 1 {
		bit := u64(k[t >> 3] >> uint(t & 7) & 1)
		swap ~= bit
		gf_swap(&x2, &x3, swap)
		gf_swap(&z2, &z3, swap)
		swap = bit

		a, b := gf_add(x2, z2), gf_sub(x2, z2)
		aa, bb := gf_mul(a, a), gf_mul(b, b)
		e := gf_sub(aa, bb)
		da := gf_mul(gf_sub(x3, z3), a)
		cb := gf_mul(gf_add(x3, z3), b)
		sum, difference := gf_add(da, cb), gf_sub(da, cb)
		x3 = gf_mul(sum, sum)
		z3 = gf_mul(x1, gf_mul(difference, difference))
		x2 = gf_mul(aa, bb)
		z2 = gf_mul(e, gf_add(aa, gf_scale(e, GF_A24)))
	}
	gf_swap(&x2, &x3, swap)
	gf_swap(&z2, &z3, swap)
	return gf_store(gf_mul(x2, gf_invert(z2)))
}

// z^(p - 2). The exponent, 2^448 - 2^224 - 3, is public: all its bits are set but bits 1 and 224.
@(private)
gf_invert :: proc "contextless" (z: Gf) -> Gf {
	r := z
	for i := 446; i >= 0; i -= 1 {
		r = gf_mul(r, r)
		if i != 1 && i != 224 {
			r = gf_mul(r, z)
		}
	}
	return r
}

// Swaps a and b if bit is 1. [spec:rfc-7748#5]
@(private)
gf_swap :: proc "contextless" (a, b: ^Gf, bit: u64) {
	mask := secret.mask(bit)
	for i in 0 ..< 8 {
		change := mask & (a[i] ~ b[i])
		a[i] ~= change
		b[i] ~= change
	}
}

@(private)
gf_add :: proc "contextless" (a, b: Gf) -> (r: Gf) {
	for i in 0 ..< 8 {
		r[i] = a[i] + b[i]
	}
	return
}

// a + 2p - b, so that no limb goes below zero. b must come from gf_mul, gf_scale or gf_load.
@(private)
gf_sub :: proc "contextless" (a, b: Gf) -> (r: Gf) {
	for i in 0 ..< 8 {
		r[i] = a[i] + 2 * GF_MASK - b[i]
	}
	r[4] -= 2 // the limb of p that has 2^224 taken off
	return
}

// 2^448 = 2^224 + 1 modulo p, so what passes the top comes back at the bottom and in the middle.
@(private)
gf_mul :: proc "contextless" (a, b: Gf) -> Gf {
	wide: [15]u128
	for i in 0 ..< 8 {
		for j in 0 ..< 8 {
			wide[i + j] += u128(a[i]) * u128(b[j])
		}
	}
	low: [8]u128
	for i := 14; i >= 8; i -= 1 { // from the top, as 12 to 14 come back at 8 to 10 first
		wide[i - 4] += wide[i]
		wide[i - 8] += wide[i]
	}
	for i in 0 ..< 8 {
		low[i] = wide[i]
	}
	return gf_carry(low)
}

@(private)
gf_scale :: proc "contextless" (a: Gf, by: u64) -> Gf {
	wide: [8]u128
	for i in 0 ..< 8 {
		wide[i] = u128(a[i]) * u128(by)
	}
	return gf_carry(wide)
}

// Twice, as the first time more than a limb can pass the top. The second time it is at most 1.
@(private="file")
gf_carry :: proc "contextless" (wide: [8]u128) -> (r: Gf) {
	wide := wide
	for _ in 0 ..< 2 {
		carry: u128
		for &limb in wide {
			limb += carry
			carry = limb >> 56
			limb &= u128(GF_MASK)
		}
		wide[0] += carry
		wide[4] += carry
	}
	for limb, i in wide {
		r[i] = u64(limb)
	}
	return
}

// [spec:rfc-7748#5]: little-endian. A number of p or more counts modulo p.
@(private)
gf_load :: proc "contextless" (bytes: [56]u8) -> (r: Gf) {
	for b, i in bytes {
		r[i / 7] |= u64(b) << uint(8 * (i % 7))
	}
	return
}

// The one form below p. a comes from gf_mul, gf_scale or gf_load, so it is below 2p.
@(private)
gf_store :: proc "contextless" (a: Gf) -> (bytes: [56]u8) {
	r := a
	// q is 1 if r >= p, which is if r + 2^224 + 1 reaches 2^448.
	q := u64(1)
	for i in 0 ..< 8 {
		q = (r[i] + q + (1 if i == 4 else 0)) >> 56
	}
	r[0] += q
	r[4] += q
	carry: u64
	for &limb in r {
		limb += carry
		carry = limb >> 56
		limb &= GF_MASK
	}
	for &b, i in bytes {
		b = u8(r[i / 7] >> uint(8 * (i % 7)))
	}
	return
}
