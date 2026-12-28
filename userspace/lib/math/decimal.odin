#+vet !unused-procedures
package lib_math

import "base:intrinsics"

// -- Between an f64 and decimal digits --

DECIMAL_DIGITS :: 15 // the decimal digits that always survive conversion to f64 and back
DECIMAL_LIMIT  :: u64(1e15) // 10^DECIMAL_DIGITS

// The number bits * 2^exponent, with the highest bit set. Each multiplication or division by ten has a relative error below
// 2^-124. A conversion takes at most 400 of them, so far more than the 53 bits of an f64 stay correct.
@(private="file")
Wide :: struct {
	bits:     u128,
	exponent: int,
}

@(private="file")
wide_make :: proc "contextless" (bits: u128, exponent: int) -> Wide {
	zeroes := int(intrinsics.count_leading_zeros(bits))
	return {bits << uint(zeroes), exponent - zeroes}
}

@(private="file")
ten_multiply :: proc "contextless" (w: Wide) -> Wide {
	eighth := w.bits >> 3 // so that five times this does not overflow
	return wide_make(eighth + eighth << 2, w.exponent + 4)
}

// Long division by 5, with digits of 32 bits
@(private="file")
ten_divide :: proc "contextless" (w: Wide) -> Wide {
	quotient: u128
	rest: u64
	for shift := 96; shift >= 0; shift -= 32 {
		part := rest << 32 | u64(w.bits >> uint(shift)) & 0xFFFF_FFFF
		quotient |= u128(part / 5) << uint(shift)
		rest = part % 5
	}
	return wide_make(quotient, w.exponent - 1)
}

// digits * 10^exponent, or infinity
from_decimal :: proc "contextless" (digits: u64, exponent: int) -> f64 {
	if digits == 0 {
		return 0
	}
	left := clamp(exponent, -400, 400) // beyond that it is 0 or infinity for any digits
	w := wide_make(u128(digits), 0)
	for ; left > 0; left -= 1 {
		w = ten_multiply(w)
	}
	for ; left < 0; left += 1 {
		w = ten_divide(w)
	}
	top := u64(w.bits >> 64) | (1 if u64(w.bits) != 0 else 0) // a sticky bit: the last bit is set if any bit below was, for correct rounding
	power := w.exponent + 64
	drop := uint(max(-1074 - power, 0)) // how many of the 64 bits are below the smallest subnormal, 2^-1074
	if drop <= 11 {
		return ldexp(f64(top), power)
	}
	if drop > 64 {
		return 0
	}
	// A subnormal result has fewer than 53 bits. Round to them here, half to even, as f64() would round to 53 first.
	kept, behind := top >> drop, top << (64 - drop)
	if behind > 1 << 63 || behind == 1 << 63 && kept & 1 == 1 {
		kept += 1
	}
	return ldexp(f64(kept), -1074)
}

// The first DECIMAL_DIGITS digits of a number above 0, rounded: number = digits / 10^(DECIMAL_DIGITS - 1) * 10^exponent.
// Infinity and NaN return the largest digits and exponent.
to_decimal :: proc "contextless" (number: f64) -> (digits: u64, exponent: int) {
	if !is_finite(number) {
		return DECIMAL_LIMIT - 1, 308
	}
	fraction, power := frexp(number)
	w := wide_make(u128(u64(fraction * (1 << 53))), power - 53)
	exponent = DECIMAL_DIGITS - 1
	for w.exponent + 128 > 50 || whole_of(w) >= DECIMAL_LIMIT { // 10^15 has 50 bits
		w = ten_divide(w)
		exponent += 1
	}
	for whole_of(w) < DECIMAL_LIMIT / 10 {
		w = ten_multiply(w)
		exponent -= 1
	}
	digits = whole_of(w)
	behind := u64(w.bits << uint(w.exponent + 128) >> 64)
	if behind >= 1 << 63 - 1 << 8 { // at least a half, allowing for the error of the steps above
		digits += 1
	}
	if digits == DECIMAL_LIMIT {
		digits, exponent = digits / 10, exponent + 1
	}
	return
}

// The whole part of a number below 2^64
@(private="file")
whole_of :: proc "contextless" (w: Wide) -> u64 {
	shift := -w.exponent
	return u64(w.bits >> uint(shift)) if shift < 128 else 0
}
