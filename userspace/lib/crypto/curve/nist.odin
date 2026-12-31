#+vet !unused-procedures
/*
P-256 and P-384, for the signatures in ecdsa.odin and the secrets in ecdh.odin. No branch and no index depends on a
point or on a number of the field, except where the names say that something is loaded. Services 13.2
*/
// [doc:services/13#13]
package curve
Curve :: enum u8 {P256, P384}

// Wide enough for either curve; on P-256 the top two limbs stay 0.
Number :: [6]u64

// A curve y^2 = x^3 - 3x + b over the numbers modulo p, with a point G of prime order n.
Parameters :: struct {
	limbs:           int, // of p and n
	p, n, b, gx, gy: Number,
}

// P-256 and P-384 of SP 800-186, which [spec:fips-186-5#6.1.1] refers to. Numbers as `openssl ecparam` prints them.
@(rodata)
CURVES := [Curve]Parameters {
	.P256 = {
		limbs = 4,
		p     = {0xFFFFFFFFFFFFFFFF, 0x00000000FFFFFFFF, 0x0000000000000000, 0xFFFFFFFF00000001, 0, 0},
		n     = {0xF3B9CAC2FC632551, 0xBCE6FAADA7179E84, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFF00000000, 0, 0},
		b     = {0x3BCE3C3E27D2604B, 0x651D06B0CC53B0F6, 0xB3EBBD55769886BC, 0x5AC635D8AA3A93E7, 0, 0},
		gx    = {0xF4A13945D898C296, 0x77037D812DEB33A0, 0xF8BCE6E563A440F2, 0x6B17D1F2E12C4247, 0, 0},
		gy    = {0xCBB6406837BF51F5, 0x2BCE33576B315ECE, 0x8EE7EB4A7C0F9E16, 0x4FE342E2FE1A7F9B, 0, 0},
	},
	.P384 = {
		limbs = 6,
		p = {
			0x00000000FFFFFFFF, 0xFFFFFFFF00000000, 0xFFFFFFFFFFFFFFFE,
			0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF,
		},
		n = {
			0xECEC196ACCC52973, 0x581A0DB248B0A77A, 0xC7634D81F4372DDF,
			0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF,
		},
		b = {
			0x2A85C8EDD3EC2AEF, 0xC656398D8A2ED19D, 0x0314088F5013875A,
			0x181D9C6EFE814112, 0x988E056BE3F82D19, 0xB3312FA7E23EE7E4,
		},
		gx = {
			0x3A545E3872760AB7, 0x5502F25DBF55296C, 0x59F741E082542A38,
			0x6E1D3B628BA79B98, 0x8EB1C71EF320AD74, 0xAA87CA22BE8B0537,
		},
		gy = {
			0x7A431D7C90EA0E5F, 0x0A60B1CE1D7E819D, 0xE9DA3113B5F0B8C0,
			0xF8F41DBD289A147C, 0x5D9E98BF9292DC29, 0x3617DE4A96262C6F,
		},
	},
}

// The numbers modulo p of a curve. Those that are kept are in Montgomery form.
Field :: struct {
	using m:    Modulus,
	rr, one, b: Number, // R^2, which is not in that form; 1; b of the curve
}

// A point in projective coordinates, (x/z, y/z), in Montgomery form. The one at infinity has x = z = 0 and any other y.
Point :: struct {x, y, z: Number}

field_make :: proc "contextless" (c: ^Parameters) -> (f: Field) {
	f.m = modulus_make(c.p[:c.limbs])
	mod_square_of_r(f, f.rr[:c.limbs])
	f.one = field_mul(f, {0 = 1}, f.rr)
	f.b = field_mul(f, c.b, f.rr)
	return
}

/*
The point with these coordinates, x then y, both big-endian. False if it is not one of the curve: both coordinates must
be below p and the equation true, so the one at infinity has no way to be written. As both curves have an order that is
prime, every such point can be used. https://www.rfc-editor.org/rfc/rfc8446.html#section-4.2.8.2
*/
// [spec:rfc-8446#4.2.8.2]
point_load :: proc "contextless" (f: Field, bytes: []u8) -> (q: Point, ok: bool) {
	count := len(f.n)
	x, y: Number
	big_load(x[:count], bytes[:8 * count])
	big_load(y[:count], bytes[8 * count:])
	if !big_less(x[:count], f.n) || !big_less(y[:count], f.n) {
		return
	}
	q = {field_mul(f, x, f.rr), field_mul(f, y, f.rr), f.one}
	right := field_mul(f, field_mul(f, q.x, q.x), q.x)
	for _ in 0 ..< 3 {
		right = field_sub(f, right, q.x)
	}
	return q, field_mul(f, q.y, q.y) == field_add(f, right, f.b)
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

/*
The sum of any two points of the curve, the same ones and the one at infinity too, always by the same steps. Algorithm 4
of Renes, Costello and Batina, "Complete addition formulas for prime order elliptic curves", for a = -3.
https://eprint.iacr.org/2015/1060
*/
point_add :: proc "contextless" (f: Field, p, q: Point) -> Point {
	xx, yy, zz := field_mul(f, p.x, q.x), field_mul(f, p.y, q.y), field_mul(f, p.z, q.z)
	xy := field_sub(f, field_mul(f, field_add(f, p.x, p.y), field_add(f, q.x, q.y)), field_add(f, xx, yy))
	yz := field_sub(f, field_mul(f, field_add(f, p.y, p.z), field_add(f, q.y, q.z)), field_add(f, yy, zz))
	xz := field_sub(f, field_mul(f, field_add(f, p.x, p.z), field_add(f, q.x, q.z)), field_add(f, xx, zz))

	part := field_three(f, field_sub(f, xz, field_mul(f, f.b, zz)))
	less, more := field_sub(f, yy, part), field_add(f, yy, part)
	zz3 := field_three(f, zz)
	slope := field_three(f, field_sub(f, field_sub(f, field_mul(f, f.b, xz), zz3), xx))
	xx3 := field_sub(f, field_three(f, xx), zz3)
	return {
		x = field_sub(f, field_mul(f, xy, more), field_mul(f, yz, slope)),
		y = field_add(f, field_mul(f, more, less), field_mul(f, xx3, slope)),
		z = field_add(f, field_mul(f, yz, less), field_mul(f, xy, xx3)),
	}
}

// Twice any point of the curve, the one at infinity too: algorithm 6 there.
point_double :: proc "contextless" (f: Field, p: Point) -> Point {
	xx, yy, zz := field_mul(f, p.x, p.x), field_mul(f, p.y, p.y), field_mul(f, p.z, p.z)
	xy2, xz2, yz2 := field_twice(f, field_mul(f, p.x, p.y)), field_twice(f, field_mul(f, p.x, p.z)), field_twice(f, field_mul(f, p.y, p.z))

	part := field_three(f, field_sub(f, field_mul(f, f.b, zz), xz2))
	less, more := field_sub(f, yy, part), field_add(f, yy, part)
	zz3 := field_three(f, zz)
	slope := field_three(f, field_sub(f, field_sub(f, field_mul(f, f.b, xz2), zz3), xx))
	xx3 := field_sub(f, field_three(f, xx), zz3)
	return {
		x = field_sub(f, field_mul(f, less, xy2), field_mul(f, yz2, slope)),
		y = field_add(f, field_mul(f, less, more), field_mul(f, xx3, slope)),
		z = field_twice(f, field_twice(f, field_mul(f, yz2, yy))),
	}
}

@(private="file")
field_twice :: proc "contextless" (m: Modulus, a: Number) -> Number {
	return field_add(m, a, a)
}

@(private="file")
field_three :: proc "contextless" (m: Modulus, a: Number) -> Number {
	return field_add(m, field_add(m, a, a), a)
}