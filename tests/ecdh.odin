package tests

import core_ecdh "core:crypto/ecdh"
import "core:slice"
import "core:testing"
import "lib:crypto/curve"

// The parameters again, as FIPS 186-4 and RFC 5903, 3.1 and 3.2 have them: https://www.rfc-editor.org/rfc/rfc5903.html
CURVE_PRIMES := [curve.Curve]string {
	.P256 = "FFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF",
	.P384 = "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFFFF0000000000000000FFFFFFFF",
}
CURVE_ORDERS := [curve.Curve]string {
	.P256 = "FFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551",
	.P384 = "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFC7634D81F4372DDF581A0DB248B0A77AECEC196ACCC52973",
}

// The number at the end is changed by a small one, which has to fit into its last byte or carry on.
number_plus :: proc(number: []u8, add: int) -> []u8 {
	sum := slice.clone(number, context.temp_allocator)
	carry := add
	#reverse for &b in sum {
		carry += int(b)
		b = u8(carry)
		carry >>= 8
	}
	return sum
}

// https://www.rfc-editor.org/rfc/rfc5903.html#section-8.1 and #section-8.2
@(test)
ecdh_example :: proc(t: ^testing.T) {
	Example :: struct {i, gi, r, gr, shared: string}
	examples := [curve.Curve]Example {
		.P256 = {
			i = "C88F01F510D9AC3F70A292DAA2316DE544E9AAB8AFE84049C62A9C57862D1433",
			gi = `DAD0B65394221CF9B051E1FECA5787D098DFE637FC90B9EF945D0C3772581180
				5271A0461CDB8252D61F1C456FA3E59AB1F45B33ACCF5F58389E0577B8990BB3`,
			r = "C6EF9C5D78AE012A011164ACB397CE2088685D8F06BF9BE0B283AB46476BEE53",
			gr = `D12DFB5289C8D4F81208B70270398C342296970A0BCCB74C736FC7554494BF63
				56FBF3CA366CC23E8157854C13C58D6AAC23F046ADA30F8353E74F33039872AB`,
			shared = "D6840F6B42F6EDAFD13116E0E12565202FEF8E9ECE7DCE03812464D04B9442DE",
		},
		.P384 = {
			i = "099F3C7034D4A2C699884D73A375A67F7624EF7C6B3C0F160647B67414DCE655E35B538041E649EE3FAEF896783AB194",
			gi = `667842D7D180AC2CDE6F74F37551F55755C7645C20EF73E31634FE72B4C55EE6DE3AC808ACB4BDB4C88732AEE95F41AA
				9482ED1FC0EEB9CAFC4984625CCFC23F65032149E0E144ADA024181535A0F38EEB9FCFF3C2C947DAE69B4C634573A81C`,
			r = "41CB0779B4BDB85D47846725FBEC3C9430FAB46CC8DC5060855CC9BDA0AA2942E0308312916B8ED2960E4BD55A7448FC",
			gr = `E558DBEF53EECDE3D3FCCFC1AEA08A89A987475D12FD950D83CFA41732BC509D0D1AC43A0336DEF96FDA41D0774A3571
				DCFBEC7AACF3196472169E838430367F66EEBE3C6E70C416DD5F0C68759DD1FFF83FA40142209DFF5EAAD96DB9E6386C`,
			shared = "11187331C279962D93D604243FD592CB9D0A926F422E47187521287E7156C5C4D603135569B9E9D09CF5D4A270F59746",
		},
	}
	for e, which in examples {
		public: [curve.ECDH_PUBLIC_BYTES_MOST]u8
		shared: [curve.ECDH_SECRET_BYTES_MOST]u8
		ours, common := public[:curve.ecdh_public_bytes(which)], shared[:curve.ecdh_secret_bytes(which)]
		sides := [2][2]string{{e.i, e.gi}, {e.r, e.gr}}
		for side, i in sides {
			testing.expect(t, curve.ecdh_public(which, unhex(side[0]), ours))
			testing.expectf(t, ours[0] == 4 && slice.equal(ours[1:], unhex(side[1])), "%v, public key %d", which, i)
			copy(ours[1:], unhex(sides[1 - i][1]))
			testing.expect(t, curve.ecdh_shared(which, unhex(side[0]), ours, common))
			testing.expectf(t, slice.equal(common, unhex(e.shared)), "%v, secret of %d", which, i)
		}
	}
}

@(test)
ecdh_is_that_of_core :: proc(t: ^testing.T) {
	dice: Dice
	theirs := [curve.Curve]core_ecdh.Curve{.P256 = .SECP256R1, .P384 = .SECP384R1}
	for which in curve.Curve {
		size := curve.ecdh_secret_bytes(which)
		order := unhex(CURVE_ORDERS[which])
		publics: [3][]u8
		for round in 0 ..< 16 {
			// Also the smallest and the largest, where the first steps meet the point at infinity and equal points
			number := roll_bytes(&dice, size)
			switch round {
			case 0 ..< 4:   number = number_plus(make([]u8, size, context.temp_allocator), round + 1)
			case 4 ..< 8:   number = number_plus(order, 3 - round)
			case 8 ..< 12:  slice.zero(number[:size - 1 - round % 4]) // few bits
			}
			ours, they := make([]u8, 2 * size + 1, context.temp_allocator), make([]u8, 2 * size + 1, context.temp_allocator)
			key: core_ecdh.Private_Key
			testing.expect(t, core_ecdh.private_key_set_bytes(&key, theirs[which], number))
			core_ecdh.private_key_public_bytes(&key, they)
			testing.expect(t, curve.ecdh_public(which, number, ours))
			testing.expectf(t, slice.equal(ours, they), "%v, public key %d", which, round)

			if round >= len(publics) {
				other: core_ecdh.Public_Key
				testing.expect(t, core_ecdh.public_key_set_bytes(&other, theirs[which], publics[round % 3]))
				a, b: [curve.ECDH_SECRET_BYTES_MOST]u8
				testing.expect(t, core_ecdh.ecdh(&key, &other, b[:size]))
				testing.expect(t, curve.ecdh_shared(which, number, publics[round % 3], a[:size]))
				testing.expectf(t, a == b, "%v, secret %d", which, round)
			}
			publics[round % 3] = ours
		}
	}
}

// What is no point of the curve, or no secret number, gives nothing.
// https://www.rfc-editor.org/rfc/rfc8446.html#section-4.2.8.2
@(test)
ecdh_refuses :: proc(t: ^testing.T) {
	dice: Dice
	zero_points := [curve.Curve]string { // the y where x is 0, a root of b
		.P256 = "66485c780e2f83d72433bd5d84a06bb6541c2af31dae871728bf856a174f93f4",
		.P384 = "3cf99ef04f51a5ea630ba3f9f960dd593a14c9be39fd2bd215d3b4b08aaaf86bbf927f2c46e52ab06fb742b8850e521e",
	}
	for which in curve.Curve {
		size := curve.ecdh_secret_bytes(which)
		order, prime := unhex(CURVE_ORDERS[which]), unhex(CURVE_PRIMES[which])
		zero := make([]u8, size, context.temp_allocator)
		good := make([]u8, 2 * size + 1, context.temp_allocator)
		shared: [curve.ECDH_SECRET_BYTES_MOST]u8
		number := roll_bytes(&dice, size)
		number[0] = 1
		testing.expect(t, curve.ecdh_public(which, number, good))
		testing.expect(t, curve.ecdh_shared(which, number, good, shared[:size]))

		into := make([]u8, 2 * size + 1, context.temp_allocator)
		bad_numbers := [?][]u8{zero, order, number_plus(order, 1), slice.repeat([]u8{0xFF}, size, context.temp_allocator), number[1:], nil}
		for bad, i in bad_numbers {
			testing.expectf(t, !curve.ecdh_public(which, bad, into), "%v takes number %d", which, i)
			testing.expectf(t, !curve.ecdh_shared(which, bad, good, shared[:size]), "%v takes number %d", which, i)
		}
		testing.expect(t, !curve.ecdh_shared(which, number, good, shared[:size - 1]))

		refuse :: proc(t: ^testing.T, which: curve.Curve, number, public: []u8, what: string, loc := #caller_location) {
			shared: [curve.ECDH_SECRET_BYTES_MOST]u8
			testing.expectf(t, !curve.ecdh_shared(which, number, public, shared[:curve.ecdh_secret_bytes(which)]), "%v takes %s", which, what, loc = loc)
			testing.expect(t, shared == {}, loc = loc)
		}
		point :: proc(x, y: []u8) -> []u8 {
			return slice.concatenate([][]u8{{4}, x, y}, context.temp_allocator)
		}
		x, y := good[1:][:size], good[1 + size:]
		refuse(t, which, number, nil, "nothing")
		refuse(t, which, number, {0}, "the point at infinity")
		refuse(t, which, number, point(zero, zero), "zeroes for the point at infinity")
		refuse(t, which, number, good[:2 * size], "a point that is cut")
		refuse(t, which, number, slice.concatenate([][]u8{good, {0}}, context.temp_allocator), "a point that is too long")
		refuse(t, which, number, slice.concatenate([][]u8{{2 + y[size - 1] & 1}, x}, context.temp_allocator), "a compressed point")
		refuse(t, which, number, point(y, x), "x and y the wrong way around")
		refuse(t, which, number, point(x, prime), "y = p")
		for form in ([]u8{0, 2, 3, 5, 6, 7, 0xFF}) {
			bad := slice.clone(good, context.temp_allocator)
			bad[0] = form
			refuse(t, which, number, bad, "a point of another form")
		}
		for _ in 0 ..< 300 { // no neighbor of the point is one of the curve, but for its mirror image
			bad := slice.clone(good, context.temp_allocator)
			bad[1 + roll(&dice, 2 * size)] ~= 1 << uint(roll(&dice, 8))
			refuse(t, which, number, bad, "a point beside the curve")
		}

		// The point with x = 0 can also be written with x = p, which is the same modulo p, but not as it has to be.
		root := unhex(zero_points[which])
		testing.expect(t, curve.ecdh_shared(which, number, point(zero, root), shared[:size]))
		refuse(t, which, number, point(prime, root), "x = p")
	}
}
