package tests

import "core:crypto/ecdsa"
import core_hash "core:crypto/hash"
import "core:crypto/rsa"
import "core:math/big"
import "core:slice"
import "core:testing"
import "lib:crypto/certificate"
import "lib:crypto/curve"
import "lib:crypto/hash"

CORE_HASHES := [hash.Kind]core_hash.Algorithm{.Sha256 = .SHA256, .Sha384 = .SHA384, .Sha512 = .SHA512}
CORE_CURVES := [curve.Curve]ecdsa.Curve{.P256 = .SECP256R1, .P384 = .SECP384R1}

digest_by_core :: proc(kind: hash.Kind, data: []u8) -> []u8 {
	digest := make([]u8, hash.digest_bytes(kind), context.temp_allocator)
	core_hash.hash_bytes_to_buffer(CORE_HASHES[kind], data, digest)
	return digest
}

// https://www.rfc-editor.org/rfc/rfc6979.html#appendix-A.2.5 and #appendix-A.2.6, for the message "sample"
@(test)
ecdsa_example :: proc(t: ^testing.T) {
	Example :: struct {public: string, signatures: [hash.Kind][2]string}
	examples := [curve.Curve]Example {
		.P256 = {`04 60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6
			7903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299`, {
			.Sha256 = {"EFD48B2AACB6A8FD1140DD9CD45E81D69D2C877B56AAF991C34D0EA84EAF3716", "F7CB1C942D657C41D436C7A1B6E29F65F3E900DBB9AFF4064DC4AB2F843ACDA8"},
			.Sha384 = {"0EAFEA039B20E9B42309FB1D89E213057CBF973DC0CFC8F129EDDDC800EF7719", "4861F0491E6998B9455193E34E7B0D284DDD7149A74B95B9261F13ABDE940954"},
			.Sha512 = {"8496A60B5E9B47C825488827E0495B0E3FA109EC4568FD3F8D1097678EB97F00", "2362AB1ADBE2B8ADF9CB9EDAB740EA6049C028114F2460F96554F61FAE3302FE"},
		}},
		.P384 = {`04 EC3A4E415B4E19A4568618029F427FA5DA9A8BC4AE92E02E06AAE5286B300C64DEF8F0EA9055866064A254515480BC13
			8015D9B72D7D57244EA8EF9AC0C621896708A59367F9DFB9F54CA84B3F1C9DB1288B231C3AE0D4FE7344FD2533264720`, {
			.Sha256 = {"21B13D1E013C7FA1392D03C5F99AF8B30C570C6F98D4EA8E354B63A21D3DAA33BDE1E888E63355D92FA2B3C36D8FB2CD", "F3AA443FB107745BF4BD77CB3891674632068A10CA67E3D45DB2266FA7D1FEEBEFDC63ECCD1AC42EC0CB8668A4FA0AB0"},
			.Sha384 = {"94EDBB92A5ECB8AAD4736E56C691916B3F88140666CE9FA73D64C4EA95AD133C81A648152E44ACF96E36DD1E80FABE46", "99EF4AEB15F178CEA1FE40DB2603138F130E740A19624526203B6351D0A3A94FA329C145786E679E7B82C71A38628AC8"},
			.Sha512 = {"ED0959D5880AB2D869AE7F6C2915C6D60F96507F9CB3E047C0046861DA4A799CFE30F35CC900056D7C99CD7882433709", "512C8CCEEE3890A84058CE1E22DBC2198F42323CE8ACA9135329F03C068E5112DC7CC3EF3446DEFCEB01A45C2667FDD5"},
		}},
	}
	for e, which in examples {
		for pair, kind in e.signatures {
			r, s := unhex(pair[0]), unhex(pair[1])
			testing.expectf(t, curve.ecdsa_verify(which, unhex(e.public), digest_by_core(kind, transmute([]u8)string("sample")), r, s), "%v with %v", which, kind)
			testing.expect(t, !curve.ecdsa_verify(which, unhex(e.public), digest_by_core(kind, transmute([]u8)string("test")), r, s))
		}
	}
}

@(test)
ecdsa_is_that_of_core :: proc(t: ^testing.T) {
	dice: Dice
	for which in curve.Curve {
		size := curve.ecdh_secret_bytes(which)
		order := unhex(CURVE_ORDERS[which])
		for kind in hash.Kind {
			for round in 0 ..< 4 {
				key: ecdsa.Private_Key
				testing.expect(t, ecdsa.private_key_set_bytes(&key, CORE_CURVES[which], roll_bytes(&dice, size)))
				public, signature := make([]u8, 2 * size + 1, context.temp_allocator), make([]u8, 2 * size, context.temp_allocator)
				ecdsa.private_key_public_bytes(&key, public)
				message := roll_bytes(&dice, 1 + round * 40)
				testing.expect(t, ecdsa.sign_raw(&key, CORE_HASHES[kind], message, signature, deterministic = true))
				digest, r, s := digest_by_core(kind, message), signature[:size], signature[size:]
				testing.expectf(t, curve.ecdsa_verify(which, public, digest, r, s), "%v with %v, %d", which, kind, round)

				// Zeroes in front do not count, and n - s is as good as s. FIPS 186-5, 6.4.2 only looks at the numbers.
				longer := slice.concatenate([][]u8{{0, 0}, r}, context.temp_allocator)
				testing.expect(t, curve.ecdsa_verify(which, public, digest, longer, s))
				testing.expect(t, curve.ecdsa_verify(which, public, digest, r, number_minus(order, s)))

				refuse :: proc(t: ^testing.T, which: curve.Curve, public, digest, r, s: []u8, what: string) {
					testing.expectf(t, !curve.ecdsa_verify(which, public, digest, r, s), "%v takes %s", which, what)
				}
				refuse(t, which, public, digest, s, r, "r and s the wrong way around")
				for _ in 0 ..< 4 {
					bad := slice.clone(signature, context.temp_allocator)
					bad[roll(&dice, len(bad))] ~= 1 << uint(roll(&dice, 8))
					refuse(t, which, public, digest, bad[:size], bad[size:], "a changed signature")
					wrong := slice.clone(digest, context.temp_allocator)
					wrong[roll(&dice, min(size, len(wrong)))] ~= 1 << uint(roll(&dice, 8)) // what is past the size of n does not count
					refuse(t, which, public, wrong, r, s, "another digest")
					point := slice.clone(public, context.temp_allocator)
					point[1 + roll(&dice, 2 * size)] ~= 1 << uint(roll(&dice, 8))
					refuse(t, which, point, digest, r, s, "a key that is not on the curve")
				}
				zero := make([]u8, size, context.temp_allocator)
				refuse(t, which, public, digest, zero, s, "r = 0")
				refuse(t, which, public, digest, r, zero, "s = 0")
				refuse(t, which, public, digest, nil, s, "no r")
				refuse(t, which, public, digest, order, s, "r = n")
				refuse(t, which, public, digest, r, order, "s = n")
				// The same modulo n, but not in the range that it has to be in
				refuse(t, which, public, digest, number_sum(r, order), s, "r + n")
				refuse(t, which, public, digest, r, number_sum(s, order), "s + n")
				refuse(t, which, zero_key(size), digest, r, s, "the point at infinity as the key")
			}
		}
	}
}

zero_key :: proc(size: int) -> []u8 {
	key := make([]u8, 2 * size + 1, context.temp_allocator)
	key[0] = 4
	return key
}

// Of two numbers of the same length; the sum has one byte more.
number_sum :: proc(a, b: []u8) -> []u8 {
	sum := make([]u8, len(a) + 1, context.temp_allocator)
	carry := 0
	#reverse for x, i in a {
		carry += int(x) + int(b[i])
		sum[i + 1] = u8(carry)
		carry >>= 8
	}
	sum[0] = u8(carry)
	return sum
}

number_minus :: proc(a, b: []u8) -> []u8 {
	rest := make([]u8, len(a), context.temp_allocator)
	borrow := 0
	#reverse for x, i in a {
		borrow += int(x) - int(b[i])
		rest[i] = u8(borrow)
		borrow >>= 8
	}
	return rest
}

/*
Cases that nobody meets by chance: a point whose x is n or more, so that r is x - n, and sums in which both points are the
same or cancel each other out. Tests of ecdsa_secp256r1_sha256_test and ecdsa_secp384r1_sha384_test of Wycheproof, all for
the message "123400": https://github.com/C2SP/wycheproof
*/
@(test)
ecdsa_rare_cases :: proc(t: ^testing.T) {
	Case :: struct {which: curve.Curve, number: int, public, signature: string, good: bool}
	cases := [?]Case {
		{.P256, 350, `040ad99500288d466940031d72a9f5445a4d43784640855bf0a69874d2de5fe103
			c5011e6ef2c42dcd50d5d3d29f99ae6eba2c80c9244f4c5422f0979ff0c3ba5e`,
			`303502104319055358e8617b0c46353d039cdaab022100ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc63254e`, true},
		{.P256, 351, `040ad99500288d466940031d72a9f5445a4d43784640855bf0a69874d2de5fe103
			c5011e6ef2c42dcd50d5d3d29f99ae6eba2c80c9244f4c5422f0979ff0c3ba5e`,
			`3046022100ffffffff00000001000000000000000000000000fffffffffffffffffffffffc
			022100ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc63254e`, false},
		{.P256, 429, `046adda82b90261b0f319faa0d878665a6b6da497f09c903176222c34acfef72a6
			47e6f50dcc40ad5d9b59f7602bb222fad71a41bf5e1f9df4959a364c62e488d9`,
			`30250201010220555555550000000055555555555555553ef7a8e48d07df81a693439654210c70`, false},
		{.P256, 444, `046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296
			4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5`,
			`3045022100bb5a52f42f9c9261ed4361f59422a1e30036e7c32b270c8807a419feca605023
			0220249249246db6db6ddb6db6db6db6db6dad4591868595a8ee6bf5f864ff7be0c2`, false},
		{.P384, 382, `044bf4e52f958427ebb5915fb8c9595551b4d3a3fdab67badd9d6c3093f425ba43630df71f42f0eb7ceaa94d9f6448a85d
			d30331588249fd2fdc0b309ec7ed8481bc16f27800c13d7db700fc82e1b1c8545aa0c0d3b56e3bfe789fc18a916887c2`,
			`304d0218389cb27e0bc8d21fa7e5f24cb74f58851313e696333ad68b
			023100ffffffffffffffffffffffffffffffffffffffffffffffffc7634d81f4372ddf581a0db248b0a77aecec196accc52970`, true},
		{.P384, 383, `044bf4e52f958427ebb5915fb8c9595551b4d3a3fdab67badd9d6c3093f425ba43630df71f42f0eb7ceaa94d9f6448a85d
			d30331588249fd2fdc0b309ec7ed8481bc16f27800c13d7db700fc82e1b1c8545aa0c0d3b56e3bfe789fc18a916887c2`,
			`3066023100fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeffffffff0000000000000000fffffffe
			023100ffffffffffffffffffffffffffffffffffffffffffffffffc7634d81f4372ddf581a0db248b0a77aecec196accc52970`, false},
		{.P384, 455, `04b4d78cccbced8065c0ebdc330b4670ec99309273e442b9be341196c1043e4441fc57b914085595bfc755c64fc409f0ba
			01fee31cbbbaed5c1323f09c87df9b0712c12e99733fa23ef91b4e6ca666b09dd7540ebf1068a15155bc069e3d595c8c`,
			`3035020101023055555555555555555555555555555555555555555555555542766f2b5167b9f51d5e0490c2e58d28f9a40878eeec6326`, false},
	}
	message := unhex("313233343030")
	for c in cases {
		key := certificate.Public_Key{kind = .P256 if c.which == .P256 else .P384, point = unhex(c.public)}
		scheme := certificate.Scheme{digest = .Sha256 if c.which == .P256 else .Sha384}
		testing.expectf(t, certificate.signature_verify(key, scheme, message, unhex(c.signature)) == c.good, "%v, test %d", c.which, c.number)
	}
}

// How r and s are written has one form only. https://www.rfc-editor.org/rfc/rfc5480.html#appendix-A
@(test)
ecdsa_signature_in_der :: proc(t: ^testing.T) {
	key: ecdsa.Private_Key
	dice: Dice
	public: [65]u8
	testing.expect(t, ecdsa.private_key_set_bytes(&key, .SECP256R1, roll_bytes(&dice, 32)))
	ecdsa.private_key_public_bytes(&key, public[:])
	ours := certificate.Public_Key{kind = .P256, point = public[:]}
	message := roll_bytes(&dice, 100)
	for round in 0 ..< 8 {
		good, ok := ecdsa.sign_asn1(&key, .SHA256, message, context.temp_allocator, deterministic = true)
		testing.expect(t, ok && certificate.signature_verify(ours, {digest = .Sha256}, message, good))
		testing.expect(t, !certificate.signature_verify(ours, {digest = .Sha384}, message, good))
		testing.expect(t, !certificate.signature_verify(ours, {rsa = true, digest = .Sha256}, message, good))
		testing.expect(t, !certificate.signature_verify(ours, {digest = .Sha256}, message, nil))
		for bit := round; bit < 8 * len(good); bit += 16 {
			bad := slice.clone(good, context.temp_allocator)
			bad[bit / 8] ~= 1 << uint(bit % 8)
			testing.expectf(t, !certificate.signature_verify(ours, {digest = .Sha256}, message, bad), "takes a change of bit %d", bit)
		}
		longer := slice.concatenate([][]u8{good, {0}}, context.temp_allocator)
		testing.expect(t, !certificate.signature_verify(ours, {digest = .Sha256}, message, longer))
		long_length := slice.concatenate([][]u8{{0x30, 0x81, u8(len(good) - 2)}, good[2:]}, context.temp_allocator)
		testing.expect(t, !certificate.signature_verify(ours, {digest = .Sha256}, message, long_length))

		// A zero in front is there exactly if the number would be negative without it.
		raw: [64]u8
		zero: [1]u8
		testing.expect(t, ecdsa.sign_raw(&key, .SHA256, message, raw[:], deterministic = true))
		for zeroes in 0 ..< 4 {
			r, s := raw[:32], raw[32:]
			pair := der(0x30, der(0x02, zero[:zeroes & 1], r), der(0x02, zero[:zeroes >> 1], s))
			right := (r[0] >= 0x80) == (zeroes & 1 == 1) && (s[0] >= 0x80) == (zeroes >> 1 == 1)
			if (r[0] != 0 || r[1] >= 0x80) && (s[0] != 0 || s[1] >= 0x80) {
				testing.expect(t, certificate.signature_verify(ours, {digest = .Sha256}, message, pair) == right)
			}
		}
		message = roll_bytes(&dice, 100)
	}
}

// The key testRSA2048 of https://www.rfc-editor.org/rfc/rfc9500.html#section-2.1, which is public with all its parts
Rsa_Signer :: struct {
	key:     rsa.Private_Key,
	modulus: [256]u8,
}

RSA_EXPONENT := [?]u8{1, 0, 1}

rsa_signer_make :: proc(s: ^Rsa_Signer) {
	assert(rsa.private_key_set_insecure_test(&s.key))
	assert(rsa.private_key_n(&s.key, s.modulus[:]) == len(s.modulus))
}

// Signs a block with any padding: the plain operation of RSA, on the whole numbers of core.
// https://www.rfc-editor.org/rfc/rfc8017.html#section-5.2.1
rsa_raw_sign :: proc(s: ^Rsa_Signer, block: []u8) -> (signature: [256]u8) {
	d_bytes: [256]u8
	d_size := rsa.private_key_d(&s.key, d_bytes[:])
	n, d, m, r: big.Int
	defer big.destroy(&n, &d, &m, &r)
	assert(big.int_from_bytes_big(&n, s.modulus[:]) == nil)
	assert(big.int_from_bytes_big(&d, d_bytes[:d_size]) == nil)
	assert(big.int_from_bytes_big(&m, block) == nil)
	assert(big.internal_int_power_modulo(&r, &m, &d, &n) == nil)
	size, _ := big.int_to_bytes_size(&r)
	assert(big.int_to_bytes_big(&r, signature[len(signature) - size:]) == nil)
	return
}

@(test)
rsa_is_that_of_core :: proc(t: ^testing.T) {
	dice: Dice
	signer: Rsa_Signer
	rsa_signer_make(&signer)
	for kind in hash.Kind {
		for pss in ([]bool{false, true}) {
			message := roll_bytes(&dice, 77)
			digest := digest_by_core(kind, message)
			signature: [256]u8
			if pss {
				testing.expect(t, rsa.sign_pss(&signer.key, CORE_HASHES[kind], len(digest), message, signature[:]))
			} else {
				testing.expect(t, rsa.sign_pkcs1(&signer.key, CORE_HASHES[kind], message, signature[:]))
			}
			n, e := signer.modulus[:], RSA_EXPONENT[:]
			testing.expectf(t, curve.rsa_verify(n, e, kind, digest, signature[:], pss), "%v, PSS %v", kind, pss)
			testing.expect(t, !curve.rsa_verify(n, e, kind, digest, signature[:], !pss))
			testing.expect(t, !curve.rsa_verify(n, {3}, kind, digest, signature[:], pss))
			testing.expect(t, !curve.rsa_verify(n, {1}, kind, digest, signature[:], pss)) // then every block signs itself
			testing.expect(t, !curve.rsa_verify(n, e, kind, digest, signature[1:], pss))
			testing.expect(t, !curve.rsa_verify(n, e, kind, digest, nil, pss))
			testing.expect(t, !curve.rsa_verify(n[128:], e, kind, digest, signature[128:], pss)) // 1024 bits
			// signature + n is the same modulo n, but too large. RFC 8017, 5.2.2
			testing.expect(t, !curve.rsa_verify(n, e, kind, digest, number_sum(signature[:], n), pss))
			if sum := number_sum(signature[:], n); sum[0] == 0 {
				testing.expect(t, !curve.rsa_verify(n, e, kind, digest, sum[1:], pss))
			}
			for other in hash.Kind {
				if other != kind {
					testing.expect(t, !curve.rsa_verify(n, e, other, digest, signature[:], pss))
					testing.expect(t, !curve.rsa_verify(n, e, other, digest_by_core(other, message), signature[:], pss))
				}
			}
			for _ in 0 ..< 20 {
				bad := signature
				bad[roll(&dice, len(bad))] ~= 1 << uint(roll(&dice, 8))
				testing.expect(t, !curve.rsa_verify(n, e, kind, digest, bad[:], pss))
			}
			digest[roll(&dice, len(digest))] ~= 1
			testing.expect(t, !curve.rsa_verify(n, e, kind, digest, signature[:], pss))
		}
	}

	// A salt of another length is not what TLS has. https://www.rfc-editor.org/rfc/rfc8446.html#section-4.2.3
	message := roll_bytes(&dice, 77)
	for salt in ([]int{0, 20, 31, 33, 48}) {
		signature: [256]u8
		testing.expect(t, rsa.sign_pss(&signer.key, .SHA256, salt, message, signature[:]))
		testing.expectf(t, !curve.rsa_verify(signer.modulus[:], RSA_EXPONENT[:], .Sha256, digest_by_core(.Sha256, message), signature[:], true), "a salt of %d", salt)
	}
}

// Blocks that are signed as they should, but not padded so. A lax reader takes some of them, and then a signature can be
// made up for small exponents. https://www.rfc-editor.org/rfc/rfc8017.html#section-9.2
@(test)
rsa_padding :: proc(t: ^testing.T) {
	signer: Rsa_Signer
	rsa_signer_make(&signer)
	digest := digest_by_core(.Sha256, transmute([]u8)string("sample"))
	INFO := unhex("3031300d060960864801650304020105000420") // note 1 there
	BARE := unhex("302f300b0609608648016503040201 0420") // without the NULL, which note 2 does not allow a signer

	block :: proc(kind: u8, padding: int, zero: bool, parts: ..[]u8) -> []u8 {
		b := make([dynamic]u8, context.temp_allocator)
		append(&b, 0, kind)
		for _ in 0 ..< padding {
			append(&b, 0xFF)
		}
		if zero {
			append(&b, 0)
		}
		for part in parts {
			append(&b, ..part)
		}
		resize(&b, 256)
		return b[:]
	}
	check :: proc(t: ^testing.T, s: ^Rsa_Signer, digest, block: []u8, good: bool, what: string) {
		signature := rsa_raw_sign(s, block)
		testing.expect(t, curve.rsa_verify(s.modulus[:], RSA_EXPONENT[:], .Sha256, digest, signature[:], false) == good, what)
	}
	garbage := slice.repeat([]u8{0xA5}, 100, context.temp_allocator)
	full := 256 - 3 - len(INFO) - len(digest)
	check(t, &signer, digest, block(1, full, true, INFO, digest), true, "refuses the right one")
	check(t, &signer, digest, block(2, full, true, INFO, digest), false, "takes the padding of encryption")
	check(t, &signer, digest, block(0, full, true, INFO, digest), false, "takes block type 0")
	check(t, &signer, digest, block(1, 8, true, INFO, digest, garbage), false, "takes something after the digest")
	check(t, &signer, digest, block(1, 8, true, INFO, digest), false, "takes zeroes after the digest")
	check(t, &signer, digest, block(1, full - 1, true, INFO, digest, {0}), false, "takes a byte after the digest")
	check(t, &signer, digest, block(1, full + 1, false, INFO, digest), false, "takes padding without an end")
	check(t, &signer, digest, block(1, full - 1, true, {0}, INFO, digest), false, "takes padding that ends early")
	check(t, &signer, digest, block(1, full + len(INFO), true, digest), false, "takes a digest without its kind")
	check(t, &signer, digest, block(1, full + len(INFO) - len(BARE), true, BARE, digest), false, "takes a kind without NULL")
	wrong := slice.clone(INFO, context.temp_allocator)
	wrong[14] = 2 // SHA-384
	check(t, &signer, digest, block(1, full, true, wrong, digest), false, "takes the kind of another digest")
	holed := block(1, full, true, INFO, digest)
	holed[100] = 0xFE
	check(t, &signer, digest, holed, false, "takes other padding")
}

// The secrets of the examples above: https://www.rfc-editor.org/rfc/rfc6979.html#appendix-A.2.5 and #appendix-A.2.6
@(test)
ecdsa_signs :: proc(t: ^testing.T) {
	secrets := [curve.Curve]string {
		.P256 = "C9AFA9D845BA75166B5C215767B1D6934E50C3DB36E89B127B8A622B120F6721",
		.P384 = "6B9D3DAD2E1B8C1C05B19875B6659F4DE23C3B667BF297BA9AA47740787137D896D5724E4C70A825F872C9EA60D2EDF5",
	}
	first := [curve.Curve]string { // with SHA-256, for the message "sample"
		.P256 = "EFD48B2AACB6A8FD1140DD9CD45E81D69D2C877B56AAF991C34D0EA84EAF3716 F7CB1C942D657C41D436C7A1B6E29F65F3E900DBB9AFF4064DC4AB2F843ACDA8",
		.P384 = `21B13D1E013C7FA1392D03C5F99AF8B30C570C6F98D4EA8E354B63A21D3DAA33BDE1E888E63355D92FA2B3C36D8FB2CD
			F3AA443FB107745BF4BD77CB3891674632068A10CA67E3D45DB2266FA7D1FEEBEFDC63ECCD1AC42EC0CB8668A4FA0AB0`,
	}
	dice: Dice
	for which in curve.Curve {
		size := curve.ecdh_secret_bytes(which)
		ours, theirs := make([]u8, 2 * size, context.temp_allocator), make([]u8, 2 * size, context.temp_allocator)
		testing.expect(t, curve.ecdsa_sign(which, unhex(secrets[which]), .Sha256, digest_by_core(.Sha256, transmute([]u8)string("sample")), ours))
		testing.expect_value(t, slice.equal(ours, unhex(first[which])), true)
		public := make([]u8, 2 * size + 1, context.temp_allocator)
		for kind in hash.Kind {
			for round in 0 ..< 8 {
				number, message := roll_bytes(&dice, size), roll_bytes(&dice, 1 + round * 30)
				if round < 3 { // small ones
					for &b in number[:size - 1 - round] {
						b = 0
					}
					number[size - 1] |= 1
				}
				key: ecdsa.Private_Key
				testing.expect(t, ecdsa.private_key_set_bytes(&key, CORE_CURVES[which], number))
				testing.expect(t, ecdsa.sign_raw(&key, CORE_HASHES[kind], message, theirs, deterministic = true))
				digest := digest_by_core(kind, message)
				testing.expect(t, curve.ecdsa_sign(which, number, kind, digest, ours))
				// core never takes a hash shorter than the curve for its number, which is not what the RFC says
				if which != .P384 || kind != .Sha256 {
					testing.expectf(t, slice.equal(ours, theirs), "%v with %v, %d", which, kind, round)
				}
				checked: ecdsa.Public_Key
				ecdsa.public_key_set_priv(&checked, &key)
				testing.expect(t, ecdsa.verify_raw(&checked, CORE_HASHES[kind], message, ours))
				testing.expect(t, curve.ecdh_public(which, number, public))
				testing.expect(t, curve.ecdsa_verify(which, public, digest, ours[:size], ours[size:]))
			}
		}
		digest := digest_by_core(.Sha256, nil)
		order := unhex(CURVE_ORDERS[which])
		testing.expect(t, !curve.ecdsa_sign(which, make([]u8, size, context.temp_allocator), .Sha256, digest, ours), "the secret 0")
		testing.expect(t, !curve.ecdsa_sign(which, order, .Sha256, digest, ours), "the secret n")
		testing.expect(t, curve.ecdsa_sign(which, number_plus(order, -1), .Sha256, digest, ours), "the secret n - 1")
		testing.expect(t, !curve.ecdsa_sign(which, order[1:], .Sha256, digest, ours), "a short secret")
		testing.expect(t, !curve.ecdsa_sign(which, unhex(secrets[which]), .Sha384, digest, ours), "a digest of another length")
	}
}
