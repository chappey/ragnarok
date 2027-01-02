#+vet !unused-procedures
/*
Ed448 signatures after RFC 8032 (January 2017), on the field of x448.odin. What touches a secret takes the same
steps for all of them. Left out: Ed448ph. Services 13.8
https://www.rfc-editor.org/rfc/rfc8032.html#section-5.2
*/
// [spec:rfc-8032] [doc:services/13#13] [spec:rfc-8032#5.2]
package curve

import "base:intrinsics"
import "../kem"
import "../secret"

ED448_CONTEXT_BYTES_MOST :: 255 // its length is written in one byte

// A point (x/z, y/z). [spec:rfc-8032#5.2.4]
@(private="file")
Goldilocks :: struct {x, y, z: Gf}

// [spec:rfc-8032#5.2], table 2
@(private="file")
D_NEGATED :: 39081
@(private="file", rodata)
BASE := Goldilocks {
	x = {0x26A82BC70CC05E, 0x80E18B00938E26, 0xF72AB66511433B, 0xA3D3A46412AE1A, 0x0F1767EA6DE324, 0x36DA9E14657047, 0xED221D15A622BF, 0x4F1970C66BED0D},
	y = {0x08795BF230FA14, 0x132C4ED7C8AD98, 0x1CE67C39C4FDBD, 0x05A0C2D73AD3FF, 0xA3984087789C1E, 0xC7624BEA73736C, 0x248876203756C9, 0x693F46716EB6BC},
	z = {0 = 1},
}
@(private="file", rodata)
ORDER := Scalar { // L, the lowest word first
	0x2378C292AB5844F3, 0x216CC2728DC58F55, 0xC44EDB49AED63690, 0xFFFFFFFF7CCA23E9, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0x3FFFFFFFFFFFFFFF,
}

@(private="file")
Scalar :: [7]u64

// The public key of a secret one, which is 57 random bytes. [spec:rfc-8032#5.2.5]
ed448_public :: proc "contextless" (seed: [57]u8) -> [57]u8 {
	defer secret.stack_wipe(STACK_BYTES_448)
	return public(seed)

	public :: #force_no_inline proc "contextless" (seed: [57]u8) -> [57]u8 {
		scalar, prefix := seed_expand(seed)
		defer secret.wipe(&scalar)
		defer secret.wipe(&prefix)
		return point_store(point_multiply(BASE, scalar))
	}
}

// `label` is the context of the RFC, at most ED448_CONTEXT_BYTES_MOST. [spec:rfc-8032#5.2.6]
ed448_sign :: proc "contextless" (seed: [57]u8, label, message: []u8) -> [114]u8 {
	defer secret.stack_wipe(STACK_BYTES_448)
	return sign(seed, label, message)
}

@(private="file")
sign :: #force_no_inline proc "contextless" (seed: [57]u8, label, message: []u8) -> (signature: [114]u8) {
	scalar, prefix := seed_expand(seed)
	defer secret.wipe(&scalar)
	defer secret.wipe(&prefix)
	public := point_store(point_multiply(BASE, scalar))
	r := scalar_hash(label, prefix[:], nil, message)
	defer secret.wipe(&r) // with it and the signature anybody can work out the scalar
	first := point_store(point_multiply(BASE, r))
	k := scalar_hash(label, first[:], public[:], message)

	// r + k * s, below 2^896
	wide: [15]u64
	defer secret.wipe(&wide)
	copy(wide[:], r[:])
	for i in 0 ..< 7 {
		carry: u64
		for j in 0 ..< 7 {
			sum := u128(k[i]) * u128(scalar[j]) + u128(wide[i + j]) + u128(carry)
			wide[i + j], carry = u64(sum), u64(sum >> 64)
		}
		wide[i + 7] = carry // no other line has reached that word yet
	}
	last := transmute([56]u8)scalar_reduce(wide)
	copy(signature[:57], first[:])
	copy(signature[57:], last[:]) // and a zero
	return
}

// Without the factor 4, which the RFC leaves open. Nothing here is secret. Keys of small order are refused, as in
// `ed25519_verify`. [spec:rfc-8032#5.2.7]
ed448_verify :: proc "contextless" (public: [57]u8, signature: [114]u8, label, message: []u8) -> bool {
	public := public
	halves := transmute([2][57]u8)signature
	s: Scalar
	copy((^[56]u8)(&s)[:], halves[1][:56])
	if _, borrow := order_subtract(s); borrow == 0 || halves[1][56] != 0 {
		return false // S has to be below L, or each signature would have others
	}
	a := point_load(public) or_return
	if gf_store(point_double(point_double(a)).x) == {} {
		return false // four times the point is nothing
	}
	a.x = gf_negated(a.x)
	k := scalar_hash(label, halves[0][:], public[:], message)
	sum := point_add(point_multiply(BASE, s), point_multiply(a, k)) // R = [S]B - [k]A
	return point_store(sum) == halves[0]
}

// -- Scalars --

@(private="file")
seed_expand :: proc "contextless" (seed: [57]u8) -> (scalar: Scalar, prefix: [57]u8) {
	seed := seed
	defer secret.wipe(&seed)
	h: kem.Sponge
	defer secret.wipe(&h)
	kem.shake_256_begin(&h)
	kem.sponge_add(&h, seed[:])
	low: [57]u8
	defer secret.wipe(&low)
	kem.sponge_take(&h, low[:])
	kem.sponge_take(&h, prefix[:])
	low[0] &= 252
	low[55] |= 128
	copy((^[56]u8)(&scalar)[:], low[:56]) // the last byte counts as 0
	return
}

// Of dom4 and the three parts, modulo L. [spec:rfc-8032#2]
@(private="file")
scalar_hash :: proc "contextless" (label, first, second, message: []u8) -> Scalar {
	h: kem.Sponge
	defer secret.wipe(&h)
	kem.shake_256_begin(&h)
	head := [10]u8{'S', 'i', 'g', 'E', 'd', '4', '4', '8', 0, u8(len(label))}
	kem.sponge_add(&h, head[:])
	kem.sponge_add(&h, label)
	kem.sponge_add(&h, first)
	kem.sponge_add(&h, second)
	kem.sponge_add(&h, message)
	wide: [15]u64
	defer secret.wipe(&wide)
	kem.sponge_take(&h, (^[120]u8)(&wide)[:114])
	return scalar_reduce(wide)
}

// `wide` modulo L, by long division bit for bit. That is slow, and next to the points it does not show.
@(private="file")
scalar_reduce :: proc "contextless" (wide: [15]u64) -> (r: Scalar) {
	for bit := 64 * 15 - 1; bit >= 0; bit -= 1 {
		for i := 6; i > 0; i -= 1 {
			r[i] = r[i] << 1 | r[i - 1] >> 63 // r is below L, so nothing falls out at the top
		}
		r[0] = r[0] << 1 | wide[bit / 64] >> uint(bit % 64) & 1
		less, borrow := order_subtract(r)
		mask := secret.mask(1 - borrow) // all ones if L fitted in
		for i in 0 ..< 7 {
			r[i] = r[i] &~ mask | less[i] & mask
		}
	}
	return
}

@(private="file")
order_subtract :: proc "contextless" (a: Scalar) -> (r: Scalar, borrow: u64) {
	for i in 0 ..< 7 {
		half, one := intrinsics.overflow_sub(a[i], ORDER[i])
		whole, two := intrinsics.overflow_sub(half, borrow)
		r[i], borrow = whole, u64(one) | u64(two)
	}
	return
}

// -- Points --

// The same additions and doublings for each scalar.
@(private="file")
point_multiply :: proc "contextless" (p: Goldilocks, scalar: Scalar) -> (sum: Goldilocks) {
	sum = {y = {0 = 1}, z = {0 = 1}}
	for bit := 447; bit >= 0; bit -= 1 {
		sum = point_double(sum)
		more := point_add(sum, p)
		chosen := scalar[bit / 64] >> uint(bit % 64) & 1
		gf_swap(&sum.x, &more.x, chosen)
		gf_swap(&sum.y, &more.y, chosen)
		gf_swap(&sum.z, &more.z, chosen)
	}
	return
}

// Right for any two points, also the same. E is negated here, as d is. [spec:rfc-8032#5.2.4]
@(private="file")
point_add :: proc "contextless" (p, q: Goldilocks) -> Goldilocks {
	a := gf_mul(p.z, q.z)
	b := gf_mul(a, a)
	c, d := gf_mul(p.x, q.x), gf_mul(p.y, q.y)
	e := gf_scale(gf_mul(c, d), D_NEGATED)
	f, g := gf_add(b, e), gf_sub(b, e)
	h := gf_mul(gf_add(p.x, p.y), gf_add(q.x, q.y))
	return {
		x = gf_mul(gf_mul(a, f), gf_sub(gf_sub(h, c), d)),
		y = gf_mul(gf_mul(a, g), gf_sub(d, c)),
		z = gf_mul(f, g),
	}
}

@(private="file")
point_double :: proc "contextless" (p: Goldilocks) -> Goldilocks {
	both := gf_add(p.x, p.y)
	b, c, d, h := gf_mul(both, both), gf_mul(p.x, p.x), gf_mul(p.y, p.y), gf_mul(p.z, p.z)
	e := gf_add(c, d)
	j := gf_sub(gf_sub(e, h), h)
	return {x = gf_mul(gf_sub(gf_sub(b, c), d), j), y = gf_mul(e, gf_sub(c, d)), z = gf_mul(e, j)}
}

// [spec:rfc-8032#5.2.2]
@(private="file")
point_store :: proc "contextless" (p: Goldilocks) -> (bytes: [57]u8) {
	under := gf_invert(p.z)
	x, y := gf_store(gf_mul(p.x, under)), gf_store(gf_mul(p.y, under))
	copy(bytes[:], y[:])
	bytes[56] = x[0] << 7
	return
}

// [spec:rfc-8032#5.2.3]
@(private="file")
point_load :: proc "contextless" (bytes: [57]u8) -> (p: Goldilocks, ok: bool) {
	bytes := bytes
	low: [56]u8
	copy(low[:], bytes[:56])
	p.y, p.z = gf_load(low), {0 = 1}
	if bytes[56] & 127 != 0 || gf_store(p.y) != low {
		return // p or more
	}
	yy := gf_mul(p.y, p.y)
	u := gf_negated(gf_sub(yy, {0 = 1})) // both negated: x^2 = (1 - y^2) / (1 + 39081 y^2)
	v := gf_scale(gf_add(gf_scale(yy, D_NEGATED), {0 = 1}), 1)
	u3v := gf_mul(gf_mul(gf_mul(u, u), u), v)
	u5v3 := gf_mul(gf_mul(u3v, gf_mul(u, u)), gf_mul(v, v))
	x := gf_mul(u3v, gf_root_power(u5v3))
	if gf_store(gf_mul(v, gf_mul(x, x))) != gf_store(u) {
		return // no point has this y
	}
	odd, small := bytes[56] >> 7, gf_store(x)
	if small == {} && odd == 1 {
		return
	}
	p.x = x if small[0] & 1 == odd else gf_negated(x)
	return p, true
}

// z^((p - 3) / 4). The exponent, 2^446 - 2^222 - 1, has all its bits set but bit 222.
@(private="file")
gf_root_power :: proc "contextless" (z: Gf) -> Gf {
	r := z
	for i := 444; i >= 0; i -= 1 {
		r = gf_mul(r, r)
		if i != 222 {
			r = gf_mul(r, z)
		}
	}
	return r
}

// As it would come from gf_mul.
@(private="file")
gf_negated :: proc "contextless" (a: Gf) -> Gf {
	return gf_scale(gf_sub({}, gf_scale(a, 1)), 1)
}
