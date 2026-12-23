#+private
package lib_math

// A number as the sum of two, where the second is what does not fit into the first: about 106 bits.
// The ways to add and multiply without a loss are known by the name of Dekker.
Pair :: struct {
	high, low: f64,
}

// Exact if a is 0 or not smaller than b
pair_sum :: proc "contextless" (a, b: f64) -> Pair {
	high := a + b
	return {high, b - (high - a)}
}

// Exact for numbers below 2^996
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
