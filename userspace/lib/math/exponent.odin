#+vet !unused-procedures
package lib_math

import "base:intrinsics"

sqrt :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	return intrinsics.sqrt(x)
}

// The cube root, of numbers below 0 too
cbrt :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	if x == 0 || is_inf(x) || is_nan(x) {
		return x
	}
	size := abs(f64(x))
	root := exp(log(size) / 3)
	root -= (root - size / (root * root)) / 3 // one step of Newton's method, for the last bits
	return T(copy_sign(root, f64(x)))
}

// sqrt(x*x + y*y), where the squares may be too large or too small for a number
hypot :: proc "contextless" (x, y: $T) -> T where intrinsics.type_is_float(T) {
	if is_inf(x) || is_inf(y) {
		return T(INF)
	}
	large, small := max(abs(f64(x)), abs(f64(y))), min(abs(f64(x)), abs(f64(y)))
	if is_nan(x) || is_nan(y) || large == 0 {
		return abs(x) + abs(y)
	}
	_, exponent := frexp(large)
	large, small = ldexp(large, -exponent), ldexp(small, -exponent)
	a, b := pair_product(large, large), pair_product(small, small)
	sum := pair_sum(a.high, b.high)
	return T(ldexp(sqrt(sum.high + (sum.low + a.low + b.low)), exponent))
}

exp :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	return T(exp_pair({f64(x), 0}))
}

// 2^x
exp2 :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	v := f64(x)
	if is_nan(v) {
		return T(v)
	}
	v = clamp(v, -1100, 1100)
	whole := round(v)
	return T(ldexp(exp_pair(pair_multiply({v - whole, 0}, {LN2.high, LN2.low})), int(whole)))
}

// exp(x) - 1, which for an x close to 0 has the bits that a subtraction would lose
expm1 :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	v := f64(x)
	if v == 0 || is_nan(v) || v > EXP_MOST {
		return T(v if v <= EXP_MOST || is_nan(v) else INF)
	}
	if v < -40 {
		return -1
	}
	whole, rest := halvings({v, 0})
	near := expm1_near(rest)
	if whole > MANTISSA_BITS + 1 {
		return T(ldexp(1 + near, whole))
	}
	power := ldexp(f64(1), whole)
	return T((power - 1) + power * near)
}

// To the base e
log :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	v := f64(x)
	if special, ok := log_special(v); ok {
		return T(special)
	}
	return T(log_pair(v).high)
}

log2 :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	v := f64(x)
	if special, ok := log_special(v); ok {
		return T(special)
	}
	exponent, rest := log_parts(v)
	rest = pair_multiply(rest, {0h3ff71547652b82fe, 0h3c7777d0ffda0d24}) // 1 / ln 2
	sum := pair_sum(exponent, rest.high)
	return T(sum.high + (sum.low + rest.low))
}

log10 :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	v := f64(x)
	if special, ok := log_special(v); ok {
		return T(special)
	}
	return T(pair_multiply(log_pair(v), {0h3fdbcb7b1526e50e, 0h3c695355baaafad3}).high) // 1 / ln 10
}

// log(1 + x), which for an x close to 0 has the bits that the sum would lose
log1p :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	v := f64(x)
	sum := 1 + v
	if v == 0 || sum == 1 {
		return T(v)
	}
	if special, ok := log_special(sum); ok {
		return T(special)
	}
	lost := v - (sum - 1) if v < 1 else 1 - (sum - v)
	l := log_pair(sum)
	return T(l.high + (l.low + lost / sum))
}

// x^y. As in C, x^0 and 1^y are 1 for every other number, even for one that is none.
pow :: proc "contextless" (x, y: $T) -> T where intrinsics.type_is_float(T) {
	v, w := f64(x), f64(y)
	if w == 0 || v == 1 {
		return 1
	}
	if is_nan(v) || is_nan(w) || v < 0 && !is_inf(v) && trunc(w) != w {
		return T(NAN)
	}
	size := abs(v)
	result: f64
	switch {
	case size == 1:                result = 1
	case size == 0 || size == INF: result = INF if (size == 0) == (w < 0) else 0
	case is_inf(w):                result = INF if (size > 1) == (w > 0) else 0
	case:
		l := log_pair(size)
		if about := l.high * w; abs(about) > -EXP_LEAST {
			result = INF if about > 0 else 0
		} else {
			result = exp_pair(pair_multiply(l, {w, 0}))
		}
	}
	odd := abs(w) < 1 << (MANTISSA_BITS + 1) && trunc(w) == w && i64(w) % 2 != 0
	return T(-result if odd && sign_bit(v) else result)
}

sinh :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	size := abs(f64(x))
	result: f64
	if size < 700 {
		above := expm1(size)
		result = (above + above / (above + 1)) / 2
	} else { // exp(size) may be too large where half of it is not
		half := exp(size / 2)
		result = half / 2 * half
	}
	return T(copy_sign(result, f64(x)))
}

cosh :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	size := abs(f64(x))
	if size < 700 {
		power := exp(size)
		return T((power + 1 / power) / 2)
	}
	half := exp(size / 2) // as in sinh
	return T(half / 2 * half)
}

tanh :: proc "contextless" (x: $T) -> T where intrinsics.type_is_float(T) {
	size := abs(f64(x))
	if size > 20 { // no number is between it and 1
		return copy_sign(1, x)
	}
	above := expm1(2 * size)
	return T(copy_sign(above / (above + 2), f64(x)))
}

@(private) EXP_MOST  :: 709.79 // exp of more than that is too large for a number
@(private) EXP_LEAST :: -745.14 // and of less than that is 0

// The first has 0 as its last bits, so that a whole number of up to 11 bits times it is exact.
@(private, rodata)
LN2 := Pair{0h3fe62e42fefa3800, 0h3d2ef35793c76730}

// x as a whole number of ln 2, and what is left: at most half of one to either side
@(private)
halvings :: proc "contextless" (x: Pair) -> (count: int, rest: Pair) {
	whole := round(x.high * 1.44269504088896340736)
	return int(whole), pair_sum(x.high - whole * LN2.high, x.low - whole * LN2.low)
}

// For what halvings leaves. https://dlmf.nist.gov/4.2#E19
@(private)
expm1_near :: proc "contextless" (x: Pair) -> f64 {
	@(static, rodata) SERIES := [?]f64 {
		1.0 / 6, 1.0 / 24, 1.0 / 120, 1.0 / 720, 1.0 / 5040, 1.0 / 40320, 1.0 / 362880, 1.0 / 3628800,
		1.0 / 39916800, 1.0 / 479001600, 1.0 / 6227020800,
	}
	square := x.high * x.high
	return x.high + (square / 2 + (square * x.high * polynomial(x.high, SERIES[:]) + x.low * (1 + x.high)))
}

@(private)
exp_pair :: proc "contextless" (x: Pair) -> f64 {
	switch {
	case is_nan(x.high):     return x.high
	case x.high > EXP_MOST:  return INF
	case x.high < EXP_LEAST: return 0
	}
	whole, rest := halvings(x)
	return ldexp(1 + expm1_near(rest), whole)
}

// Those that have no logarithm, or not a finite one
@(private)
log_special :: proc "contextless" (x: f64) -> (result: f64, ok: bool) {
	switch {
	case x == 0:               return -INF, true
	case x < 0 || is_nan(x):   return NAN, true
	case x == INF:             return INF, true
	}
	return
}

// log(x) = exponent * ln 2 + rest, for a finite x above 0. The rest is at most half of ln 2 to either side,
// and has more bits than a number, as pow multiplies its error. https://dlmf.nist.gov/4.6#E4
@(private)
log_parts :: proc "contextless" (x: f64) -> (exponent: f64, rest: Pair) {
	@(static, rodata) SERIES := [?]f64 {
		1.0 / 5, 1.0 / 7, 1.0 / 9, 1.0 / 11, 1.0 / 13, 1.0 / 15, 1.0 / 17, 1.0 / 19, 1.0 / 21, 1.0 / 23,
	}
	m, e := frexp(x)
	if m < 0.70710678118654752440 {
		m, e = m * 2, e - 1
	}
	// s = (m - 1) / (m + 1)
	above, below := m - 1, pair_sum(1, m)
	if m > 1 {
		below = pair_sum(m, 1)
	}
	s: Pair
	s.high = above / below.high
	product := pair_product(s.high, below.high)
	s.low = (above - product.high - product.low - s.high * below.low) / below.high

	square := pair_multiply(s, s)
	third := Pair{0h3fd5555555555555, 0h3c75555555555555}
	series := pair_sum(third.high, square.high * polynomial(square.high, SERIES[:]))
	series.low += third.low
	more := pair_multiply(s, pair_multiply(square, series))
	sum := pair_sum(s.high, more.high)
	return f64(e), {2 * sum.high, 2 * (sum.low + (s.low + more.low))}
}

@(private)
log_pair :: proc "contextless" (x: f64) -> Pair {
	exponent, rest := log_parts(x)
	sum := pair_sum(exponent * LN2.high, rest.high)
	return pair_sum(sum.high, sum.low + (rest.low + exponent * LN2.low))
}
