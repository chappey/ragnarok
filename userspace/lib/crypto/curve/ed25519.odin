#+vet !unused-procedures
/*
Ed25519 signatures after RFC 8032 (January 2017), on the field of x25519.odin. What touches a secret takes the same
steps for all of them. Left out: Ed25519ctx, Ed25519ph, and Ed448. Services 13.4
https://www.rfc-editor.org/rfc/rfc8032.html#section-5.1
*/
package curve

import "base:intrinsics"
import "../hash"
import "../secret"

// A point (x/z, y/z) with t = xy/z. https://www.rfc-editor.org/rfc/rfc8032.html#section-5.1.4
Edwards :: struct {x, y, z, t: Fe}

// https://www.rfc-editor.org/rfc/rfc8032.html#section-5.1, table 1
@(private="file", rodata)
D := Fe{0x34DCA135978A3, 0x1A8283B156EBD, 0x5E7A26001C029, 0x739C663A03CBB, 0x52036CEE2B6FF}
@(private="file", rodata)
D_TWICE := Fe{0x69B9426B2F159, 0x35050762ADD7A, 0x3CF44C0038052, 0x6738CC7407977, 0x2406D9DC56DFF}
@(private="file", rodata)
ROOT := Fe{0x61B274A0EA0B0, 0x0D5A5FC8F189D, 0x7EF5E9CBD0C60, 0x78595A6804C9E, 0x2B8324804FC1D} // 2^((p-1)/4), of -1
@(private="file", rodata)
BASE := Edwards {
	x = {0x62D608F25D51A, 0x412A4B4F6592A, 0x75B7171A4B31D, 0x1FF60527118FE, 0x216936D3CD6E5},
	y = {0x6666666666658, 0x4CCCCCCCCCCCC, 0x1999999999999, 0x3333333333333, 0x6666666666666},
	z = {0 = 1},
	t = {0x68AB3A5B7DDA3, 0x00EEA2A5EADBB, 0x2AF8DF483C27E, 0x332B375274732, 0x67875F0FD78B7},
}
@(private="file", rodata)
ORDER := [4]u64{0x5812631A5CF5D3ED, 0x14DEF9DEA2F79CD6, 0, 0x1000000000000000} // L, the lowest word first

// The public key of a secret one, which is 32 random bytes.
// https://www.rfc-editor.org/rfc/rfc8032.html#section-5.1.5
ed25519_public :: proc "contextless" (seed: [32]u8) -> [32]u8 {
	defer secret.stack_wipe(STACK_BYTES)
	return public(seed)

	public :: #force_no_inline proc "contextless" (seed: [32]u8) -> [32]u8 {
		scalar, prefix := seed_expand(seed)
		defer secret.wipe(&scalar)
		defer secret.wipe(&prefix)
		return edwards_store(edwards_multiply(BASE, scalar))
	}
}

// Signs the parts one after another. https://www.rfc-editor.org/rfc/rfc8032.html#section-5.1.6
ed25519_sign :: proc "contextless" (seed: [32]u8, parts: ..[]u8) -> [64]u8 {
	defer secret.stack_wipe(STACK_BYTES)
	return sign(seed, parts)
}

@(private="file")
sign :: #force_no_inline proc "contextless" (seed: [32]u8, parts: [][]u8) -> (signature: [64]u8) {
	scalar, prefix := seed_expand(seed)
	defer secret.wipe(&scalar)
	defer secret.wipe(&prefix)
	public := edwards_store(edwards_multiply(BASE, scalar))
	h: hash.Sha512
	hash.sha512_begin(&h)
	hash.sha2_add(&h, prefix[:])
	r := scalar_hash(&h, parts)
	defer secret.wipe(&r) // with it and the signature anybody can work out the scalar
	first := edwards_store(edwards_multiply(BASE, r))
	k := scalar_of(&first, &public, parts)

	// r + k * s, below 2^512
	wide: [8]u64
	defer secret.wipe(&wide)
	for i in 0 ..< 4 {
		wide[i] = r[i]
	}
	carry: u64
	for i in 0 ..< 4 {
		carry = 0
		for j in 0 ..< 4 {
			sum := u128(k[i]) * u128(scalar[j]) + u128(wide[i + j]) + u128(carry)
			wide[i + j], carry = u64(sum), u64(sum >> 64)
		}
		wide[i + 4] = carry // no other line has reached that word yet
	}
	last := transmute([32]u8)scalar_reduce(wide)
	copy(signature[:32], first[:])
	copy(signature[32:], last[:])
	return
}

// Without the factor 8, which the RFC leaves open. Nothing here is secret. Keys of small order, which nobody who made one
// from a secret has, are refused, though not by the RFC: some signatures fit any message under them.
// https://www.rfc-editor.org/rfc/rfc8032.html#section-5.1.7
ed25519_verify :: proc "contextless" (public: [32]u8, signature: [64]u8, parts: ..[]u8) -> bool {
	public := public
	halves := transmute([2][32]u8)signature
	s := transmute([4]u64)halves[1]
	if _, borrow := order_subtract(s); borrow == 0 {
		return false // S has to be below L, or each signature would have others
	}
	a := edwards_load(public) or_return
	if fe_store(edwards_double(edwards_double(edwards_double(a))).x) == {} {
		return false // eight times the point is nothing
	}
	a.x, a.t = fe_carried(fe_sub({}, a.x)), fe_carried(fe_sub({}, a.t))
	k := scalar_of(&halves[0], &public, parts)
	sum := edwards_add(edwards_multiply(BASE, s), edwards_multiply(a, k)) // R = [S]B - [k]A
	return edwards_store(sum) == halves[0]
}

// -- Scalars --

@(private="file")
seed_expand :: proc "contextless" (seed: [32]u8) -> (scalar: [4]u64, prefix: [32]u8) {
	seed := seed
	defer secret.wipe(&seed)
	h: hash.Sha512
	hash.sha512_begin(&h)
	hash.sha2_add(&h, seed[:])
	halves := transmute([2][32]u8)hash.sha512_end(&h)
	defer secret.wipe(&halves)
	halves[0][0] &= 248
	halves[0][31] = halves[0][31] & 127 | 64
	return transmute([4]u64)halves[0], halves[1]
}

@(private="file")
scalar_of :: proc "contextless" (first, public: ^[32]u8, parts: [][]u8) -> [4]u64 {
	h: hash.Sha512
	hash.sha512_begin(&h)
	hash.sha2_add(&h, first[:])
	hash.sha2_add(&h, public[:])
	return scalar_hash(&h, parts)
}

@(private="file")
scalar_hash :: proc "contextless" (h: ^hash.Sha512, parts: [][]u8) -> [4]u64 {
	for part in parts {
		hash.sha2_add(h, part)
	}
	return scalar_reduce(transmute([8]u64)hash.sha512_end(h))
}

// `wide` modulo L, by long division bit for bit. That is slow, and next to the points it does not show.
@(private="file")
scalar_reduce :: proc "contextless" (wide: [8]u64) -> (r: [4]u64) {
	for bit := 511; bit >= 0; bit -= 1 {
		r[3] = r[3] << 1 | r[2] >> 63 // r is below L, so nothing falls out at the top
		r[2] = r[2] << 1 | r[1] >> 63
		r[1] = r[1] << 1 | r[0] >> 63
		r[0] = r[0] << 1 | wide[bit / 64] >> uint(bit % 64) & 1
		less, borrow := order_subtract(r)
		mask := borrow - 1 // all ones if L fitted in
		for i in 0 ..< 4 {
			r[i] = r[i] &~ mask | less[i] & mask
		}
	}
	return
}

@(private="file")
order_subtract :: proc "contextless" (a: [4]u64) -> (r: [4]u64, borrow: u64) {
	for i in 0 ..< 4 {
		half, one := intrinsics.overflow_sub(a[i], ORDER[i])
		whole, two := intrinsics.overflow_sub(half, borrow)
		r[i], borrow = whole, u64(one) | u64(two)
	}
	return
}

// -- Points --

// The same additions and doublings for each scalar.
@(private="file")
edwards_multiply :: proc "contextless" (p: Edwards, scalar: [4]u64) -> (sum: Edwards) {
	sum = {y = {0 = 1}, z = {0 = 1}}
	for bit := 255; bit >= 0; bit -= 1 {
		sum = edwards_double(sum)
		more := edwards_add(sum, p)
		chosen := scalar[bit / 64] >> uint(bit % 64) & 1
		fe_swap(&sum.x, &more.x, chosen)
		fe_swap(&sum.y, &more.y, chosen)
		fe_swap(&sum.z, &more.z, chosen)
		fe_swap(&sum.t, &more.t, chosen)
	}
	return
}

// Right for any two points, also the same. https://www.rfc-editor.org/rfc/rfc8032.html#section-5.1.4
@(private="file")
edwards_add :: proc "contextless" (p, q: Edwards) -> Edwards {
	a := fe_mul(fe_sub(p.y, p.x), fe_sub(q.y, q.x))
	b := fe_mul(fe_add(p.y, p.x), fe_add(q.y, q.x))
	c := fe_mul(fe_mul(p.t, D_TWICE), q.t)
	d := fe_mul(fe_add(p.z, p.z), q.z)
	e, f, g, h := fe_sub(b, a), fe_sub(d, c), fe_add(d, c), fe_add(b, a)
	return {x = fe_mul(e, f), y = fe_mul(g, h), z = fe_mul(f, g), t = fe_mul(e, h)}
}

// With E, F, G, and H all negated, which leaves the point as it is.
@(private="file")
edwards_double :: proc "contextless" (p: Edwards) -> Edwards {
	a, b := fe_mul(p.x, p.x), fe_mul(p.y, p.y)
	c := fe_mul(fe_add(p.z, p.z), p.z)
	e := fe_mul(fe_add(p.x, p.x), p.y) // (X1 + Y1)^2 - H
	g := fe_sub(b, a)
	f := fe_carried(fe_sub(g, c))
	h := fe_carried(fe_sub(fe_sub({}, a), b))
	return {x = fe_mul(e, f), y = fe_mul(g, h), z = fe_mul(f, g), t = fe_mul(e, h)}
}

// https://www.rfc-editor.org/rfc/rfc8032.html#section-5.1.2
@(private="file")
edwards_store :: proc "contextless" (p: Edwards) -> (bytes: [32]u8) {
	under := fe_invert(p.z)
	x := fe_store(fe_mul(p.x, under))
	bytes = fe_store(fe_mul(p.y, under))
	bytes[31] |= x[0] & 1 << 7
	return
}

// https://www.rfc-editor.org/rfc/rfc8032.html#section-5.1.3
@(private="file")
edwards_load :: proc "contextless" (bytes: [32]u8) -> (p: Edwards, ok: bool) {
	bytes := bytes
	odd := bytes[31] >> 7
	bytes[31] &= 127
	p.y, p.z = fe_load(bytes), {0 = 1}
	if fe_store(p.y) != bytes {
		return // p or more
	}
	yy := fe_mul(p.y, p.y)
	u := fe_carried(fe_sub(yy, {0 = 1}))
	v := fe_carried(fe_add(fe_mul(D, yy), {0 = 1}))
	v3 := fe_mul(fe_mul(v, v), v)
	v7 := fe_mul(fe_mul(v3, v3), v)
	x := fe_mul(fe_mul(u, v3), fe_root_power(fe_mul(u, v7)))
	square := fe_store(fe_mul(v, fe_mul(x, x)))
	if square != fe_store(u) {
		if square != fe_store(fe_carried(fe_sub({}, u))) {
			return // no point has this y
		}
		x = fe_mul(x, ROOT)
	}
	small := fe_store(x)
	if small == {} && odd == 1 {
		return
	}
	if small[0] & 1 != odd {
		x = fe_carried(fe_sub({}, x))
	}
	p.x, p.t = x, fe_mul(x, p.y)
	return p, true
}

// z^((p - 5) / 8). The exponent, 2^252 - 3, has all its bits set but bit 1.
@(private="file")
fe_root_power :: proc "contextless" (z: Fe) -> Fe {
	r := z
	for i := 250; i >= 0; i -= 1 {
		r = fe_mul(r, r)
		if i != 1 {
			r = fe_mul(r, z)
		}
	}
	return r
}

// As it would come from fe_mul.
@(private="file")
fe_carried :: proc "contextless" (a: Fe) -> Fe {
	return fe_scale(a, 1)
}
