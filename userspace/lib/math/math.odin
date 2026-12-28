#+vet !unused-procedures
/*
What math.h is to C, and what games need besides. The functions of numbers are worked out in 64 bits, and
nothing depends on the machine. abs, min, max and clamp are in the language. Services 29

  math.odin          rounding, and the parts of a number
  trigonometry.odin  sin, atan2 and their relatives
  exponent.odin      exp, log, pow, roots and the hyperbolic ones
  vector.odin        dot, length and others, for arrays of numbers
  matrix.odin        moving, turning, scaling, and cameras
  quaternion.odin    turns in space
  curve.odin         splines, and easing
  shape.odin         boxes, spheres, segments, triangles and rays: what touches, and where
  random.odin        random numbers and noise
  decimal.odin       an f64 from decimal digits, and its first ones
  pair.odin          sums and products that keep what rounding loses

What has a name in the literature is called that in its comment, with where to read about it, and with what
is different here. Two sources come up again and again:

  Primer  Dunn and Parberry, 3D Math Primer for Graphics and Game Development, https://gamemath.com/book/
          Its vectors are rows and its z points the other way, so its matrices are transposed here.
  GLSL    The OpenGL Shading Language 4.60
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

// Neither of these two
is_finite :: proc "contextless" (x: $T) -> bool where intrinsics.type_is_float(T) {
	return x - x == 0
}

// True for -0 too, which is not below 0.
sign_bit :: proc "contextless" (x: $T) -> bool where intrinsics.type_is_float(T) {
	return transmute(u64)f64(x) >> 63 != 0
}

copy_sign :: proc "contextless" (x, sign: $T) -> T where intrinsics.type_is_float(T) {
	return -abs(x) if sign_bit(sign) else abs(x)
}

// -- Rounding: of a number, or of each in an array --

// Towards 0
trunc :: proc "contextless" (x: $T) -> (whole: T) where intrinsics.type_is_float(intrinsics.type_elem_type(T)) {
	when intrinsics.type_is_array(T) {
		for number, i in x {
			whole[i] = trunc(number)
		}
		return
	} else {
		if !(abs(f64(x)) < 1 << MANTISSA_BITS) { // no fraction fits into such a number, or it is none
			return x
		}
		return copy_sign(T(i64(x)), x)
	}
}

// Down
floor :: proc "contextless" (x: $T) -> (whole: T) where intrinsics.type_is_float(intrinsics.type_elem_type(T)) {
	when intrinsics.type_is_array(T) {
		for number, i in x {
			whole[i] = floor(number)
		}
		return
	} else {
		whole = trunc(x)
		return whole - 1 if whole > x else whole
	}
}

// Up
ceil :: proc "contextless" (x: $T) -> (whole: T) where intrinsics.type_is_float(intrinsics.type_elem_type(T)) {
	when intrinsics.type_is_array(T) {
		for number, i in x {
			whole[i] = ceil(number)
		}
		return
	} else {
		return -floor(-x)
	}
}

// To the nearest, and away from 0 from the middle
round :: proc "contextless" (x: $T) -> (whole: T) where intrinsics.type_is_float(intrinsics.type_elem_type(T)) {
	when intrinsics.type_is_array(T) {
		for number, i in x {
			whole[i] = round(number)
		}
		return
	} else {
		whole = trunc(x)
		return whole + copy_sign(T(1), x) if abs(x - whole) >= 0.5 else whole
	}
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

// -- Division of whole numbers, which the language rounds towards 0. For the rest it has %%. --

// Down, for b above 0: which cell of a grid something is in, on either side of 0
floor_div :: proc "contextless" (a, b: $T) -> T where intrinsics.type_is_integer(T) {
	return a / b - (1 if a % b < 0 else 0)
}

// Up, for b above 0: how many of size b hold a
ceil_div :: proc "contextless" (a, b: $T) -> T where intrinsics.type_is_integer(T) {
	return a / b + (1 if a % b > 0 else 0)
}

// The greatest common divisor: Euclid's algorithm
gcd :: proc "contextless" (a, b: $T) -> T where intrinsics.type_is_integer(T) {
	x, y := a, b
	for y != 0 {
		x, y = y, x % y
	}
	return x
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

// Whether two are the same but for what rounding does to 32 bits
is_close :: proc {
	is_close_number,
	is_close_array,
	is_close_quaternion,
}

is_close_number :: proc "contextless" (a, b: $T, tolerance: T = 1e-6) -> bool where intrinsics.type_is_float(T) {
	return a == b || abs(a - b) < tolerance * max(1, abs(a), abs(b)) // with <= an infinity would be close to all
}

// 1, 0 or -1
sign :: proc "contextless" (x: $T) -> T where intrinsics.type_is_numeric(T) {
	return T(int(x > 0) - int(x < 0))
}

// What is behind the point, counted upwards: 0.75 for -0.25
fract :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	return x - floor(x)
}

// The nearest multiple of `size`, as on a grid
snap :: proc "contextless" (x, size: $T) -> T where intrinsics.type_is_float(T) {
	return round(x / size) * size
}

// As wrap, but from `low` up to `high`
wrap_between :: proc "contextless" (x, low, high: $T) -> T where intrinsics.type_is_float(T) {
	return low + wrap(x - low, high - low)
}

// Up from 0 to `size` and back down again, for an x that goes on
ping_pong :: proc "contextless" (x, size: $T) -> T where intrinsics.type_is_float(T) {
	return size - abs(wrap(x, 2 * size) - size)
}

// From 0 to 1 while x goes from `low` to `high`, without a corner at either end. GLSL 8.3
smoothstep :: proc "contextless" (low, high, x: $T) -> T where intrinsics.type_is_float(T) {
	t := clamp(unlerp(low, high, x), 0, 1)
	return t * t * (3 - 2 * t)
}

// Closer to b by the same share in the same time, however long the frames are. With a rate of 1, a second
// leaves 1/e of the way. Also for arrays of numbers.
damp :: proc "contextless" (a, b: $T, rate, seconds: $E) -> T where intrinsics.type_is_float(E) {
	return lerp(a, b, -expm1(-rate * seconds))
}

// The shorter way round from one angle to another, from -PI up to PI
angle_difference :: proc "contextless" (from, to: $T) -> T where intrinsics.type_is_float(T) {
	return wrap(to - from + PI, TAU) - PI
}

lerp_angle :: proc "contextless" (from, to, t: $T) -> T where intrinsics.type_is_float(T) {
	return from + angle_difference(from, to) * t
}
