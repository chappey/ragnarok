#+vet !unused-procedures
/*
ECDSA signatures on P-256 and P-384, after FIPS 186-5, 6.4. Where one is checked nothing is secret, so the time taken varies with
the values. Where one is made it does not, except with numbers that are thrown away. Services 13.2 and 13.6
*/
// [spec:fips-186-5#6.4] [doc:services/13#13]
package curve

import "../hash"
import "../secret"

/*
Whether (r, s) signs `digest` under the key `public`, the point uncompressed. r and s are big-endian
numbers, with or without leading zeroes. The digest is 32 to 64 bytes. FIPS 186-5, 6.4.2
*/
// [spec:fips-186-5#6.4.2]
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

// What `stack_wipe` has to reach below a signature
@(private="file")
SIGN_WIPE_BYTES :: 8192

/*
Signs the digest that `kind` gave, with a secret number as ecdh.odin has them. The signature is r and then s, each as long as the
secret. The number that is used once comes from the secret and the digest, so no bad source of random numbers can give the secret
away. False if the secret is not in [1, n - 1], or a length is wrong.
FIPS 186-5, 6.4.1 and https://www.rfc-editor.org/rfc/rfc6979.html#section-3.2
*/
// [spec:fips-186-5#6.4.1]
ecdsa_sign :: proc "contextless" (curve: Curve, number: []u8, kind: hash.Kind, digest, signature: []u8) -> (ok: bool) {
	size := ecdh_secret_bytes(curve)
	if len(number) != size || len(digest) != hash.digest_bytes(kind) || len(signature) != 2 * size {
		return false
	}
	ok = sign(curve, number, kind, digest, signature)
	secret.stack_wipe(SIGN_WIPE_BYTES)
	return
}

@(private="file")
sign :: #force_no_inline proc "contextless" (curve: Curve, number: []u8, kind: hash.Kind, digest, signature: []u8) -> bool {
	c := &CURVES[curve]
	count, size := c.limbs, 8 * c.limbs
	order := modulus_make(c.n[:count])
	d, rest, order_rr, e: Number
	defer secret.wipe(&d)
	defer secret.wipe(&rest)
	if number_load(d[:count], number) == 0 || big_sub(rest[:count], d[:count], order.n) == 0 {
		return false
	}
	mod_square_of_r(order, order_rr[:count])
	big_load(e[:count], digest[:min(len(digest), size)])
	if !big_less(e[:count], order.n) {
		big_sub(e[:count], e[:count], order.n)
	}

	// RFC 6979, 3.2: b to g. K and V are as long as the hash.
	length := hash.digest_bytes(kind)
	e_bytes: [ECDH_SECRET_BYTES_MOST]u8
	big_store(e_bytes[:size], e[:count])
	key, v: [hash.DIGEST_BYTES_MOST]u8
	text: [hash.DIGEST_BYTES_MOST + 1 + 2 * ECDH_SECRET_BYTES_MOST]u8
	defer secret.wipe(&key)
	defer secret.wipe(&v)
	defer secret.wipe(&text)
	for &b in v[:length] {
		b = 1
	}
	for i in 0 ..< 2 {
		copy(text[:], v[:length])
		text[length] = u8(i)
		copy(text[length + 1:], number)
		copy(text[length + 1 + size:], e_bytes[:size])
		key = hash.hmac(kind, key[:length], text[:length + 1 + 2 * size])
		v = hash.hmac(kind, key[:length], v[:length])
	}
	k_bytes: [2 * hash.DIGEST_BYTES_MOST]u8
	defer secret.wipe(&k_bytes)
	public: [ECDH_PUBLIC_BYTES_MOST]u8
	for {
		for at := 0; at < size; at += length {
			v = hash.hmac(kind, key[:length], v[:length])
			copy(k_bytes[at:], v[:length])
		}
		if ecdh_public(curve, k_bytes[:size], public[:1 + 2 * size]) { // else k is not in [1, n - 1]
			r, s, k, inverse: Number
			defer secret.wipe(&k)
			defer secret.wipe(&inverse)
			big_load(r[:count], public[1:][:size])
			if !big_less(r[:count], order.n) {
				big_sub(r[:count], r[:count], order.n)
			}
			// s = (e + r * d) / k, where 1 / k is k^(n - 2), as n is prime
			number_load(k[:count], k_bytes[:size])
			two_less := c.n
			two_less[0] -= 2
			km := field_mul(order, k, order_rr)
			defer secret.wipe(&km)
			mod_power(order, inverse[:count], km[:count], two_less[:count])
			sum := field_add(order, e, field_mul(order, field_mul(order, r, order_rr), d))
			defer secret.wipe(&sum)
			s = field_mul(order, sum, inverse)
			if r != {} && s != {} {
				big_store(signature[:size], r[:count])
				big_store(signature[size:], s[:count])
				return true
			}
		}
		copy(text[:], v[:length])
		text[length] = 0
		key = hash.hmac(kind, key[:length], text[:length + 1])
		v = hash.hmac(kind, key[:length], v[:length])
	}
}