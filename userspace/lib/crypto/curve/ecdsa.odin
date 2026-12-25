#+vet !unused-procedures
/*
Checking ECDSA signatures on P-256 and P-384, after FIPS 186-5, 6.4.2. Nothing here is secret, so
the time taken varies with the values. Services 13.2
*/
package curve

/*
Whether (r, s) signs `digest` under the key `public`, the point uncompressed. r and s are big-endian
numbers, with or without leading zeroes. The digest is 32 to 64 bytes. FIPS 186-5, 6.4.2
*/
ecdsa_verify :: proc "contextless" (curve: Curve, public, digest, r, s: []u8) -> bool {
	c := &CURVES[curve]
	count := c.limbs
	size := 8 * count
	if len(public) != 1 + 2 * size || public[0] != 4 || len(digest) < 32 || len(digest) > 64 {
		return false
	}
	order := modulus_make(c.n[:count])

	// r and s must be in [1, n - 1].
	rn, sn: Number
	if !big_load(rn[:count], r) || !big_load(sn[:count], s) || rn == {} || sn == {} ||
	   !big_less(rn[:count], order.n) || !big_less(sn[:count], order.n) {
		return false
	}

	// e is the leftmost bits of the digest, as many as n has, which is all of `size` bytes.
	e: Number
	big_load(e[:count], digest[:min(len(digest), size)])
	if !big_less(e[:count], order.n) {
		big_sub(e[:count], e[:count], order.n)
	}

	field := field_make(c)
	q, on_curve := point_load(field, public[1:])
	if !on_curve {
		return false
	}

	// u1 = e / s and u2 = r / s mod n. 1 / s is s^(n - 2), as n is prime.
	order_rr, inverse: Number
	mod_square_of_r(order, order_rr[:count])
	two_less := c.n
	two_less[0] -= 2 // the lowest limb of either n is far above 2
	sm := field_mul(order, sn, order_rr)
	mod_power(order, inverse[:count], sm[:count], two_less[:count])
	// The inverse is in Montgomery form and the other factor is not, so the products are not.
	u1, u2 := field_mul(order, e, inverse), field_mul(order, rn, inverse)

	g := Point{field_mul(field, c.gx, field.rr), field_mul(field, c.gy, field.rr), field.one}
	sum := twin_multiply(field, g, q, u1, u2)
	if sum.z == {} {
		return false
	}

	// x of R, taken mod n, must be r. x is below p, which is below 2n, so x is r or r + n. Comparing
	// r * z with the projective X saves the division.
	if field_mul(field, field_mul(field, rn, field.rr), sum.z) == sum.x {
		return true
	}
	more: Number
	if big_add(more[:count], rn[:count], order.n) != 0 || !big_less(more[:count], field.n) {
		return false
	}
	return field_mul(field, field_mul(field, more, field.rr), sum.z) == sum.x
}

// u1 G + u2 Q, both at once: double, then add G, Q or G + Q as the two bits say. Only for numbers that are not secret.
twin_multiply :: proc "contextless" (f: Field, g, q: Point, u1, u2: Number) -> (sum: Point) {
	u1, u2 := u1, u2
	table := [3]Point{g, q, point_add(f, g, q)}
	sum = {y = f.one}
	for i := 64 * len(f.n) - 1; i >= 0; i -= 1 {
		sum = point_double(f, sum)
		which := big_bit(u1[:], i) | big_bit(u2[:], i) << 1
		if which != 0 {
			sum = point_add(f, sum, table[which - 1])
		}
	}
	return
}
