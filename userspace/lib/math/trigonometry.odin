#+vet !unused-procedures
package lib_math

import "base:intrinsics"

// Angles are in radians.

sin :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	s, _ := sincos(x)
	return s
}

cos :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	_, c := sincos(x)
	return c
}

tan :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	s, c := sincos(f64(x))
	return T(s / c)
}

// Both together take as long as either alone.
sincos :: proc "contextless" (x: $T) -> (sine, cosine: T) where intrinsics.type_is_float(T) {
	if x == 0 {
		return x, 1
	}
	if is_nan(x) || is_inf(x) {
		return T(NAN), T(NAN)
	}
	quarters, rest := quarter_turns(f64(x))
	s, c := sincos_near(rest)
	switch quarters % 4 {
	case 1: s, c = c, -s
	case 2: s, c = -s, -c
	case 3: s, c = -c, s
	}
	return T(s), T(c)
}

asin :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	v := f64(x)
	return T(atan2(v, sqrt((1 - v) * (1 + v))))
}

acos :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	v := f64(x)
	return T(2 * atan2(sqrt(1 - v), sqrt(1 + v)))
}

atan :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	return atan2(x, 1)
}

// The angle of the point (x, y) from the positive x axis, from -PI to PI. 0 for (0, 0).
atan2 :: proc "contextless" (y, x: $T) -> T where intrinsics.type_is_float(T) {
	if is_nan(x) || is_nan(y) {
		return T(NAN)
	}
	small, large := abs(f64(y)), abs(f64(x))
	steep := small > large
	if steep {
		small, large = large, small
	}
	angle: f64
	if small == INF {
		angle = PI / 4
	} else if large != 0 {
		angle = atan_ratio(small, large)
	}
	if steep {
		beyond := angle if sign_bit(x) else -angle
		angle = HALF_TURN.high / 2 + (beyond + HALF_TURN.low / 2)
	} else if sign_bit(x) {
		angle = HALF_TURN.high - (angle - HALF_TURN.low)
	}
	return T(copy_sign(angle, f64(y)))
}

@(private, rodata)
HALF_TURN := Pair{0h400921fb54442d18, 0h3ca1a62633145c07} // PI

// The binary digits of 2 / PI, after 64 zero bits for its whole part
@(private, rodata)
TWO_BY_PI := [21]u64 {
	0,
	0xa2f9836e4e441529, 0xfc2757d1f534ddc0, 0xdb6295993c439041, 0xfe5163abdebbc561, 0xb7246e3a424dd2e0,
	0x06492eea09d1921c, 0xfe1deb1cb129a73e, 0xe88235f52ebb4484, 0xe99c7026b45f7e41, 0x3991d639835339f4,
	0x9c845f8bbdf9283b, 0x1ff897ffde05980f, 0xef2f118b5a0a6d1f, 0x6d367ecf27cb09b7, 0x4f463f669e5fea2d,
	0x7527bac7ebe5f17b, 0x3d0739f78a5292ea, 0x6bfb5fb11f8d5d08, 0x56033046fc7b6bab, 0xf0cfbc209af4361d,
}

/*
Argument reduction by the method of Payne and Hanek: x = count * PI/2 + rest, with abs(rest) <= PI/4. Only the last two bits
of `count` are correct, which is all that sincos needs. So the bits of 2/PI that would only add whole turns can be skipped,
and 192 of the others give full precision for an x of any size.
*/
@(private)
quarter_turns :: proc "contextless" (x: f64) -> (count: u64, rest: Pair) {
	if abs(x) <= PI / 4 {
		return 0, {x, 0}
	}
	bits := transmute(u64)x
	mantissa := bits & (1 << MANTISSA_BITS - 1) | 1 << MANTISSA_BITS
	exponent := int(bits >> MANTISSA_BITS & 0x7FF) - BIAS - MANTISSA_BITS
	first := 64 + exponent - 2 // the first bit of TWO_BY_PI to use: those before it only add whole turns
	word, shift := first / 64, uint(first % 64)
	part: [3]u64
	for &p, i in part {
		p = TWO_BY_PI[word + i] << shift | TWO_BY_PI[word + i + 1] >> (64 - shift)
	}
	low := u128(mantissa) * u128(part[2])
	middle := u128(mantissa) * u128(part[1]) + low >> 64
	high := mantissa * part[0] + u64(middle >> 64)

	// The top two bits count quarters, the rest is a fraction of a quarter. From a half on, round up to the next quarter.
	count = high >> 62
	fraction := u128(high) << 66 | u128(u64(middle)) << 2 | u128(u64(low) >> 62)
	negative := fraction >> 127 != 0
	if negative {
		count += 1
		fraction = -fraction
	}
	zeroes := int(intrinsics.count_leading_zeros(fraction))
	QUARTER :: 0xc90fdaa22168c234 // PI/2, times 2^63
	angle := u64(u128(u64(fraction << uint(zeroes) >> 64)) * QUARTER >> 64)
	rest.high = ldexp(f64(angle &~ 0xFFF), -63 - zeroes)
	rest.low = ldexp(f64(angle & 0xFFF), -63 - zeroes)
	if negative != (x < 0) {
		rest = {-rest.high, -rest.low}
	}
	return -count if x < 0 else count, rest
}

// For abs(x) <= PI/4, where the Taylor series converge fast. https://dlmf.nist.gov/4.19#E1 and #E2
@(private)
sincos_near :: proc "contextless" (x: Pair) -> (sine, cosine: f64) {
	@(static, rodata) SINE := [?]f64 {
		-1.0 / 6, 1.0 / 120, -1.0 / 5040, 1.0 / 362880, -1.0 / 39916800, 1.0 / 6227020800,
		-1.0 / 1307674368000, 1.0 / 355687428096000,
	}
	@(static, rodata) COSINE := [?]f64 {
		1.0 / 24, -1.0 / 720, 1.0 / 40320, -1.0 / 3628800, 1.0 / 479001600, -1.0 / 87178291200,
		1.0 / 20922789888000,
	}
	square := x.high * x.high
	half := square / 2
	sine = x.high + (x.high * square * polynomial(square, SINE[:]) + x.low * (1 - half))
	begun := pair_sum(1, -half)
	cosine = begun.high + (begun.low + (square * square * polynomial(square, COSINE[:]) - x.high * x.low))
	return
}

// atan(y / x) for 0 <= y <= x. Takes atan(k / 4) for the nearest k from a table, so that the series only has to cover
// ratios up to 1/8. https://dlmf.nist.gov/4.24#E3 and #E15
@(private)
atan_ratio :: proc "contextless" (y, x: f64) -> f64 {
	@(static, rodata) KNOWN := [5]Pair { // atan(k / 4)
		{},
		{0h3fcf5b75f92c80dd, 0h3c68ab6e3cf7afbd},
		{0h3fddac670561bb4f, 0h3c7a2b7f222f65e2},
		{0h3fe4978fa3269ee1, 0h3c72419a87f2a458},
		{0h3fe921fb54442d18, 0h3c81a62633145c07},
	}
	@(static, rodata) SERIES := [?]f64{-1.0 / 3, 1.0 / 5, -1.0 / 7, 1.0 / 9, -1.0 / 11, 1.0 / 13, -1.0 / 15, 1.0 / 17}
	ratio := y / x
	k := int(ratio * 4 + 0.5)
	if k > 0 {
		_, exponent := frexp(x) // scale both, so that nothing below overflows
		small, large := ldexp(y, -exponent), ldexp(x, -exponent)
		near := f64(k) / 4
		ratio = (small - near * large) / (large + near * small)
	}
	square := ratio * ratio
	return KNOWN[k].high + (ratio + (ratio * square * polynomial(square, SERIES[:]) + KNOWN[k].low))
}
