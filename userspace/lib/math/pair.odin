#+private
package lib_math

// Double-double arithmetic: a number as the unrounded sum of two f64, with `low` the rounding error of `high`. That gives
// about 106 bits. The algorithms are Dekker's.
Pair :: struct {
	high, low: f64,
}

// a + b, exact if a is 0 or abs(a) >= abs(b)
pair_sum :: proc "contextless" (a, b: f64) -> Pair {
	high := a + b
	return {high, b - (high - a)}
}

// a * b, exact for factors below 2^996
pair_product :: proc "contextless" (a, b: f64) -> Pair {
	halves :: proc "contextless" (x: f64) -> (upper, lower: f64) {
		shifted := x * (1 << 27 + 1)
		upper = shifted - (shifted - x)
		return upper, x - upper
	}
	a_upper, a_lower := halves(a)
	b_upper, b_lower := halves(b)
	high := a * b
	return {high, ((a_upper * b_upper - high) + a_upper * b_lower + a_lower * b_upper) + a_lower * b_lower}
}

pair_multiply :: proc "contextless" (a, b: Pair) -> Pair {
	p := pair_product(a.high, b.high)
	return pair_sum(p.high, p.low + (a.high * b.low + a.low * b.high))
}

// The sum of c[i] * x^i
polynomial :: proc "contextless" (x: f64, c: []f64) -> (sum: f64) {
	#reverse for factor in c {
		sum = sum * x + factor
	}
	return
}
