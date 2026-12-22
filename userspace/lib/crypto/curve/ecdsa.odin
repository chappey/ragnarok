/*
Checking ECDSA signatures on P-256 and P-384, after FIPS 186-5, 6.4.2. Nothing here is secret, so
the time taken varies with the values. Services 13.2
*/
package curve

Curve :: enum u8 {P256, P384}

/*
The curves y^2 = x^3 - 3x + b over the numbers modulo p, with a point G of prime order n: P-256 and
P-384 of SP 800-186, which FIPS 186-5, 6.1.1 refers to. Numbers as `openssl ecparam` prints them.
*/
@(rodata)
P256_P := [4]u64{0xFFFFFFFFFFFFFFFF, 0x00000000FFFFFFFF, 0x0000000000000000, 0xFFFFFFFF00000001}
@(rodata)
P256_N := [4]u64{0xF3B9CAC2FC632551, 0xBCE6FAADA7179E84, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFF00000000}
@(rodata)
P256_B := [4]u64{0x3BCE3C3E27D2604B, 0x651D06B0CC53B0F6, 0xB3EBBD55769886BC, 0x5AC635D8AA3A93E7}
@(rodata)
P256_GX := [4]u64{0xF4A13945D898C296, 0x77037D812DEB33A0, 0xF8BCE6E563A440F2, 0x6B17D1F2E12C4247}
@(rodata)
P256_GY := [4]u64{0xCBB6406837BF51F5, 0x2BCE33576B315ECE, 0x8EE7EB4A7C0F9E16, 0x4FE342E2FE1A7F9B}
@(rodata)
P384_P := [6]u64{
	0x00000000FFFFFFFF, 0xFFFFFFFF00000000, 0xFFFFFFFFFFFFFFFE,
	0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF,
}
@(rodata)
P384_N := [6]u64{
	0xECEC196ACCC52973, 0x581A0DB248B0A77A, 0xC7634D81F4372DDF,
	0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF,
}
@(rodata)
P384_B := [6]u64{
	0x2A85C8EDD3EC2AEF, 0xC656398D8A2ED19D, 0x0314088F5013875A,
	0x181D9C6EFE814112, 0x988E056BE3F82D19, 0xB3312FA7E23EE7E4,
}
@(rodata)
P384_GX := [6]u64{
	0x3A545E3872760AB7, 0x5502F25DBF55296C, 0x59F741E082542A38,
	0x6E1D3B628BA79B98, 0x8EB1C71EF320AD74, 0xAA87CA22BE8B0537,
}
@(rodata)
P384_GY := [6]u64{
	0x7A431D7C90EA0E5F, 0x0A60B1CE1D7E819D, 0xE9DA3113B5F0B8C0,
	0xF8F41DBD289A147C, 0x5D9E98BF9292DC29, 0x3617DE4A96262C6F,
}

// Wide enough for either curve; on P-256 the top two limbs stay 0.
Number :: [6]u64

// A point in Jacobian coordinates, (x/z^2, y/z^3), in Montgomery form. z = 0 is the one at infinity.
Point :: struct {x, y, z: Number}

/*
Whether (r, s) signs `digest` under the key `public`, the point uncompressed. r and s are big-endian
numbers, with or without leading zeroes. The digest is 32 to 64 bytes. FIPS 186-5, 6.4.2
*/
ecdsa_verify :: proc "contextless" (curve: Curve, public, digest, r, s: []u8) -> bool {
	p_limbs, n_limbs, b_limbs, gx_limbs, gy_limbs: []u64
	switch curve {
	case .P256:
		p_limbs, n_limbs, b_limbs, gx_limbs, gy_limbs = P256_P[:], P256_N[:], P256_B[:], P256_GX[:], P256_GY[:]
	case .P384:
		p_limbs, n_limbs, b_limbs, gx_limbs, gy_limbs = P384_P[:], P384_N[:], P384_B[:], P384_GX[:], P384_GY[:]
	case:
		return false
	}
	count := len(p_limbs)
	size := 8 * count
	if len(public) != 1 + 2 * size || public[0] != 4 || len(digest) < 32 || len(digest) > 64 {
		return false
	}
	field, order := modulus_make(p_limbs), modulus_make(n_limbs)

	// r and s must be in [1, n - 1].
	rn, sn: Number
	if !big_load(rn[:count], r) || !big_load(sn[:count], s) ||
	   big_zero(rn[:count]) || big_zero(sn[:count]) ||
	   !big_less(rn[:count], order.n) || !big_less(sn[:count], order.n) {
		return false
	}

	// The key must be a point of the curve: both coordinates below p and the equation true.
	x, y: Number
	big_load(x[:count], public[1:][:size])
	big_load(y[:count], public[1 + size:])
	if !big_less(x[:count], field.n) || !big_less(y[:count], field.n) {
		return false
	}
	rr, b, gx, gy: Number
	mod_square_of_r(field, rr[:count])
	copy(b[:], b_limbs)
	copy(gx[:], gx_limbs)
	copy(gy[:], gy_limbs)
	one := field_mul(field, {0 = 1}, rr)
	q := Point{field_mul(field, x, rr), field_mul(field, y, rr), one}
	right := field_mul(field, field_mul(field, q.x, q.x), q.x)
	for _ in 0 ..< 3 {
		right = field_sub(field, right, q.x)
	}
	right = field_add(field, right, field_mul(field, b, rr))
	if field_mul(field, q.y, q.y) != right {
		return false
	}

	// e is the leftmost bits of the digest, as many as n has, which is all of `size` bytes.
	e: Number
	big_load(e[:count], digest[:min(len(digest), size)])
	if !big_less(e[:count], order.n) {
		big_sub(e[:count], e[:count], order.n)
	}

	// u1 = e / s and u2 = r / s mod n. 1 / s is s^(n - 2), as n is prime.
	order_rr, two_less, inverse: Number
	mod_square_of_r(order, order_rr[:count])
	copy(two_less[:], n_limbs)
	two_less[0] -= 2 // the lowest limb of either n is far above 2
	sm := field_mul(order, sn, order_rr)
	mod_power(order, inverse[:count], sm[:count], two_less[:count])
	// The inverse is in Montgomery form and the other factor is not, so the products are not.
	u1, u2 := field_mul(order, e, inverse), field_mul(order, rn, inverse)

	g := Point{field_mul(field, gx, rr), field_mul(field, gy, rr), one}
	sum := twin_multiply(field, g, q, u1, u2)
	if sum.z == {} {
		return false
	}

	// x of R, taken mod n, must be r. x is below p, which is below 2n, so x is r or r + n. Comparing
	// r * z^2 with the Jacobian X saves the division.
	zz := field_mul(field, sum.z, sum.z)
	if field_mul(field, field_mul(field, rn, rr), zz) == sum.x {
		return true
	}
	more: Number
	if big_add(more[:count], rn[:count], order.n) != 0 || !big_less(more[:count], field.n) {
		return false
	}
	return field_mul(field, field_mul(field, more, rr), zz) == sum.x
}

// u1 G + u2 Q, both at once: double, then add G, Q or G + Q as the two bits say.
twin_multiply :: proc "contextless" (m: Modulus, g, q: Point, u1, u2: Number) -> (sum: Point) {
	u1, u2 := u1, u2
	table := [3]Point{g, q, point_add(m, g, q)}
	for i := 64 * len(m.n) - 1; i >= 0; i -= 1 {
		sum = point_double(m, sum)
		which := big_bit(u1[:], i) | big_bit(u2[:], i) << 1
		if which != 0 {
			sum = point_add(m, sum, table[which - 1])
		}
	}
	return
}

field_mul :: proc "contextless" (m: Modulus, a, b: Number) -> (r: Number) {
	a, b := a, b
	mod_mul(m, r[:len(m.n)], a[:len(m.n)], b[:len(m.n)])
	return
}

field_add :: proc "contextless" (m: Modulus, a, b: Number) -> (r: Number) {
	a, b := a, b
	mod_add(m, r[:len(m.n)], a[:len(m.n)], b[:len(m.n)])
	return
}

field_sub :: proc "contextless" (m: Modulus, a, b: Number) -> (r: Number) {
	a, b := a, b
	mod_sub(m, r[:len(m.n)], a[:len(m.n)], b[:len(m.n)])
	return
}

// Explicit-Formulas Database, dbl-2001-b, for a = -3. It keeps the point at infinity as it is.
point_double :: proc "contextless" (m: Modulus, p: Point) -> (r: Point) {
	delta := field_mul(m, p.z, p.z)
	gamma := field_mul(m, p.y, p.y)
	beta := field_mul(m, p.x, gamma)
	slope := field_mul(m, field_sub(m, p.x, delta), field_add(m, p.x, delta))
	alpha := field_add(m, field_add(m, slope, slope), slope)
	beta2 := field_add(m, beta, beta)
	beta4 := field_add(m, beta2, beta2)
	r.x = field_sub(m, field_mul(m, alpha, alpha), field_add(m, beta4, beta4))
	yz := field_add(m, p.y, p.z)
	r.z = field_sub(m, field_sub(m, field_mul(m, yz, yz), gamma), delta)
	gg := field_mul(m, gamma, gamma)
	gg2 := field_add(m, gg, gg)
	gg4 := field_add(m, gg2, gg2)
	r.y = field_sub(m, field_mul(m, alpha, field_sub(m, beta4, r.x)), field_add(m, gg4, gg4))
	return
}

// Explicit-Formulas Database, add-2007-bl. The formula fails for equal points and at infinity.
point_add :: proc "contextless" (m: Modulus, p, q: Point) -> (r: Point) {
	if p.z == {} {
		return q
	}
	if q.z == {} {
		return p
	}
	z1z1 := field_mul(m, p.z, p.z)
	z2z2 := field_mul(m, q.z, q.z)
	u1 := field_mul(m, p.x, z2z2)
	u2 := field_mul(m, q.x, z1z1)
	s1 := field_mul(m, p.y, field_mul(m, q.z, z2z2))
	s2 := field_mul(m, q.y, field_mul(m, p.z, z1z1))
	if u1 == u2 {
		// The same x: the same point, or one the negative of the other, whose sum is infinity.
		return point_double(m, p) if s1 == s2 else Point{}
	}
	h := field_sub(m, u2, u1)
	h2 := field_add(m, h, h)
	i := field_mul(m, h2, h2)
	j := field_mul(m, h, i)
	half := field_sub(m, s2, s1)
	slope := field_add(m, half, half)
	v := field_mul(m, u1, i)
	r.x = field_sub(m, field_sub(m, field_mul(m, slope, slope), j), field_add(m, v, v))
	s1j := field_mul(m, s1, j)
	r.y = field_sub(m, field_mul(m, slope, field_sub(m, v, r.x)), field_add(m, s1j, s1j))
	zz := field_add(m, p.z, q.z)
	r.z = field_mul(m, field_sub(m, field_sub(m, field_mul(m, zz, zz), z1z1), z2z2), h)
	return
}
