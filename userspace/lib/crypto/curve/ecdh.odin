#+vet !unused-procedures
/*
Agreeing on a secret over P-256 or P-384, in constant time: no branch and no index depends on the secret or on a number
of the field. Services 13.5, https://www.rfc-editor.org/rfc/rfc8446.html#section-7.4.2
*/
// [doc:services/13#13] [spec:rfc-8446#7.4.2]
package curve

import "../secret"

ECDH_SECRET_BYTES_MOST :: 48
ECDH_PUBLIC_BYTES_MOST :: 1 + 2 * ECDH_SECRET_BYTES_MOST

// What `stack_wipe` has to reach below what is done with a secret number here
@(private="file")
WIPE_BYTES :: 8192

// Of a secret number, and of what two agree on
ecdh_secret_bytes :: proc "contextless" (curve: Curve) -> int {
	return 8 * CURVES[curve].limbs
}

// Of a point as TLS writes it
ecdh_public_bytes :: proc "contextless" (curve: Curve) -> int {
	return 1 + 16 * CURVES[curve].limbs
}

// The point that belongs to a secret number, big-endian. False if that is no secret number: it has to be in [1, n - 1],
// which of random bytes nearly all are, so another try will do. https://www.rfc-editor.org/rfc/rfc6979.html#section-2.2
ecdh_public :: proc "contextless" (curve: Curve, number, public: []u8) -> bool {
	c := &CURVES[curve]
	size := ecdh_secret_bytes(curve)
	if len(public) != ecdh_public_bytes(curve) {
		return false
	}
	g: [2 * ECDH_SECRET_BYTES_MOST]u8
	big_store(g[:size], c.gx[:c.limbs])
	big_store(g[size:][:size], c.gy[:c.limbs])
	public[0] = 4 // [spec:rfc-8446#4.2.8.2]
	return point_multiply(curve, number, g[:2 * size], public[1:])
}

// What both sides agree on: the x of our secret number times the point of the other side, with leading zeroes. False if
// that is not a point of the curve, or not written as TLS does. https://www.rfc-editor.org/rfc/rfc8422.html#section-5.11
ecdh_shared :: proc "contextless" (curve: Curve, number, public, shared: []u8) -> (ok: bool) {
	size := ecdh_secret_bytes(curve)
	if len(public) != ecdh_public_bytes(curve) || public[0] != 4 || len(shared) != size {
		return false
	}
	product: [2 * ECDH_SECRET_BYTES_MOST]u8
	defer secret.wipe(&product)
	ok = point_multiply(curve, number, public[1:], product[:2 * size])
	copy(shared, product[:size])
	return
}

@(private="file")
point_multiply :: proc "contextless" (curve: Curve, number, point, product: []u8) -> (ok: bool) {
	ok = ladder(&CURVES[curve], number, point, product)
	secret.stack_wipe(WIPE_BYTES)
	return
}

// Montgomery's ladder: r1 - r0 is always the point, and each bit takes one addition and one doubling.
@(private="file")
ladder :: #force_no_inline proc "contextless" (c: ^Parameters, number, point, product: []u8) -> bool {
	count := c.limbs
	if len(number) != 8 * count {
		return false
	}
	k, rest: Number
	defer secret.wipe(&k)
	defer secret.wipe(&rest)
	if number_load(k[:count], number) == 0 || big_sub(rest[:count], k[:count], c.n[:count]) == 0 {
		return false
	}
	f := field_make(c)
	r0, r1 := Point{y = f.one}, point_load(f, point) or_return
	swap: u64
	for i := 64 * count - 1; i >= 0; i -= 1 {
		bit := k[i / 64] >> uint(i % 64) & 1
		point_swap(&r0, &r1, swap ~ bit)
		swap = bit
		r1 = point_add(f, r0, r1)
		r0 = point_double(f, r0)
	}
	point_swap(&r0, &r1, swap)

	// 1 / z is z^(p - 2), as p is prime. The product with 1 leaves the Montgomery form.
	inverse: Number
	two_less := c.p
	two_less[0] -= 2 // the lowest limb of either p is far above 2
	mod_power(f, inverse[:count], r0.z[:count], two_less[:count])
	x := field_mul(f, field_mul(f, r0.x, inverse), {0 = 1})
	y := field_mul(f, field_mul(f, r0.y, inverse), {0 = 1})
	big_store(product[:8 * count], x[:count])
	big_store(product[8 * count:], y[:count])
	return true // not at infinity, as the order of the point is n, which is prime and more than k
}

@(private="file")
point_swap :: proc "contextless" (a, b: ^Point, yes: u64) {
	a, b, mask := (^[18]u64)(a), (^[18]u64)(b), secret.mask(yes)
	for i in 0 ..< 18 {
		differs := (a[i] ~ b[i]) & mask
		a[i] ~= differs
		b[i] ~= differs
	}
}
#assert(size_of(Point) == 18 * size_of(u64))

// Whether this is a point of the curve, written as TLS does
ecdh_public_check :: proc "contextless" (curve: Curve, public: []u8) -> (ok: bool) {
	if len(public) == ecdh_public_bytes(curve) && public[0] == 4 {
		_, ok = point_load(field_make(&CURVES[curve]), public[1:])
	}
	return
}
