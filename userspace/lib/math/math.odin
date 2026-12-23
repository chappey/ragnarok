#+vet !unused-procedures
/*
What math.h is to C: the functions that everybody expects, for numbers of 32 and 64 bits. All of it is
worked out in 64 bits, and nothing depends on the machine. abs, min, max and clamp are in the language.

  math.odin          rounding, and the parts of a number
  trigonometry.odin  sin, atan2 and their relatives
  exponent.odin      exp, log, pow, roots and the hyperbolic ones
  vector.odin        dot, length and others, for arrays of numbers
  pair.odin          sums and products that keep what rounding loses
*/
package lib_math // core:math is in meta/ too, and no two packages can have one name

import "base:intrinsics"

PI  :: 3.14159265358979323846264338327950288
TAU :: 2 * PI
E   :: 2.71828182845904523536028747135266250

INF :: f64(0h7ff0000000000000)
NAN :: f64(0h7ff8000000000000)

@(private) MANTISSA_BITS :: 52
@(private) BIAS          :: 1023

is_nan :: proc "contextless" (x: $T) -> bool where intrinsics.type_is_float(T) {
	return x != x
}

is_inf :: proc "contextless" (x: $T) -> bool where intrinsics.type_is_float(T) {
	return abs(f64(x)) == INF
}

// True for -0 too, which is not below 0.
sign_bit :: proc "contextless" (x: $T) -> bool where intrinsics.type_is_float(T) {
	return transmute(u64)f64(x) >> 63 != 0
}

copy_sign :: proc "contextless" (x, sign: $T) -> T where intrinsics.type_is_float(T) {
	return -abs(x) if sign_bit(sign) else abs(x)
}

// -- Rounding --

// Towards 0
trunc :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	if !(abs(f64(x)) < 1 << MANTISSA_BITS) { // no fraction fits into such a number, or it is none
		return x
	}
	return copy_sign(T(i64(x)), x)
}

// Down
floor :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	whole := trunc(x)
	return whole - 1 if whole > x else whole
}

// Up
ceil :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	return -floor(-x)
}

// To the nearest, and away from 0 from the middle
round :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	whole := trunc(x)
	return whole + copy_sign(T(1), x) if abs(x - whole) >= 0.5 else whole
}

// The part in front of the point and the one behind it, both with the sign of x
modf :: proc "contextless" (x: $T) -> (whole, fraction: T) where intrinsics.type_is_float(T) {
	whole = trunc(x)
	return whole, copy_sign(T(0) if is_inf(x) else x - whole, x)
}

// What is left of x once y was taken from it as often as it fits, with the sign of x. It is exact.
mod :: proc "contextless" (x, y: $T) -> T where intrinsics.type_is_float(T) {
	rest, by := abs(f64(x)), abs(f64(y))
	if by == 0 || is_inf(rest) || is_nan(rest) || is_nan(by) {
		return T(NAN)
	}
	_, by_exponent := frexp(by)
	for rest >= by { // each turn takes at least one bit off
		_, exponent := frexp(rest)
		part := ldexp(by, exponent - by_exponent)
		rest -= part if part <= rest else part / 2
	}
	return T(copy_sign(rest, f64(x)))
}

// The same, but from 0 up to y for x below 0 too, as an angle or a place in a pattern needs it
wrap :: proc "contextless" (x, y: $T) -> T where intrinsics.type_is_float(T) {
	rest := mod(x, y)
	if rest != 0 && sign_bit(rest) != sign_bit(y) {
		rest += y
		return rest if rest != y else 0 // it was too close to it for its bits
	}
	return rest
}

// -- The parts of a number --

// x = fraction * 2^exponent, where the fraction is from 0.5 up to 1. 0 and what is not finite stay.
frexp :: proc "contextless" (x: $T) -> (fraction: T, exponent: int) where intrinsics.type_is_float(T) {
	number := f64(x)
	if number == 0 || is_nan(number) || is_inf(number) {
		return x, 0
	}
	if abs(number) < 0h0010000000000000 { // it has fewer bits than others, 2^-1022 and below
		number *= 1 << 54
		exponent = -54
	}
	bits := transmute(u64)number
	exponent += int(bits >> MANTISSA_BITS & 0x7FF) - (BIAS - 1)
	return T(transmute(f64)(bits &~ (0x7FF << MANTISSA_BITS) | (BIAS - 1) << MANTISSA_BITS)), exponent
}

// x * 2^n
ldexp :: proc "contextless" (x: $T, n: int) -> T where intrinsics.type_is_float(T) {
	LARGEST :: 0h7fe0000000000000 // 2^1023
	LEAST   :: 0h0360000000000000 // 2^-969, so that a small result is rounded only once
	result := f64(x)
	left := clamp(n, -2200, 2200)
	for left > BIAS {
		result *= LARGEST
		left -= BIAS
	}
	for left < 1 - BIAS {
		result *= LEAST
		left += 969
	}
	return T(result * transmute(f64)(u64(left + BIAS) << MANTISSA_BITS))
}

// -- Between two numbers --

// From a, with t = 0, to b, with t = 1. Also for arrays of numbers.
lerp :: proc "contextless" (a, b: $T, t: $E) -> T where intrinsics.type_is_float(E) {
	return a * (1 - t) + b * t
}

// Where x is on the way from a to b: the t of lerp
unlerp :: proc "contextless" (a, b, x: $T) -> T where intrinsics.type_is_float(T) {
	return (x - a) / (b - a)
}

// Takes x from one range to the same place in another.
remap :: proc "contextless" (x, from_a, from_b, to_a, to_b: $T) -> T where intrinsics.type_is_float(T) {
	return lerp(to_a, to_b, unlerp(from_a, from_b, x))
}

radians :: proc "contextless" (degrees: $T) -> T where intrinsics.type_is_float(T) {
	return T(f64(degrees) * (PI / 180))
}

degrees :: proc "contextless" (radians: $T) -> T where intrinsics.type_is_float(T) {
	return T(f64(radians) * (180 / PI))
}
