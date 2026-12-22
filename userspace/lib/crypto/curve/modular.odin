/*
Arithmetic modulo an odd number, on 64 bit limbs, least significant first, for the signature checks.
It handles nothing secret and takes its time as the values have it. Services 13.2
*/
package curve

import "base:intrinsics"

LIMBS_MOST :: 4096 / 64

Limbs :: [LIMBS_MOST]u64

/*
In Montgomery form a number a is kept as a * R mod n, where R = 2^(64 * len(n)), so that a product
can be reduced without dividing. All numbers given to one Modulus have len(n) limbs.
*/
Modulus :: struct {
	n:    []u64, // odd, the top limb not 0
	down: u64, // -1 / n mod 2^64
}

modulus_make :: proc "contextless" (n: []u64) -> Modulus {
	// Newton's iteration. An odd number is its own inverse to 3 bits, and each step doubles them.
	inverse := n[0]
	for _ in 0 ..< 5 {
		inverse *= 2 - n[0] * inverse
	}
	return {n, -inverse}
}

/*
r = a * b / R mod n, for b below n and any a. r may be a or b.
Koc, Acar and Kaliski, "Analyzing and Comparing Montgomery Multiplication Algorithms", CIOS.
Without bounds checks, which more than double the time of a check as programs are built: every index
is below len(n) + 2, and a, b and r have len(n) limbs as all numbers here do.
*/
mod_mul :: proc "contextless" (m: Modulus, r, a, b: []u64) #no_bounds_check {
	count := len(m.n)
	t: [LIMBS_MOST + 2]u64
	for i in 0 ..< count {
		carry: u64
		for j in 0 ..< count {
			sum := u128(a[j]) * u128(b[i]) + u128(t[j]) + u128(carry)
			t[j], carry = u64(sum), u64(sum >> 64)
		}
		top := u128(t[count]) + u128(carry)
		t[count], t[count + 1] = u64(top), u64(top >> 64)

		// Add the multiple of n that clears the lowest limb, and drop that limb.
		q := t[0] * m.down
		carry = u64((u128(q) * u128(m.n[0]) + u128(t[0])) >> 64)
		for j in 1 ..< count {
			sum := u128(q) * u128(m.n[j]) + u128(t[j]) + u128(carry)
			t[j - 1], carry = u64(sum), u64(sum >> 64)
		}
		top = u128(t[count]) + u128(carry)
		t[count - 1], t[count] = u64(top), t[count + 1] + u64(top >> 64)
	}
	// What is left is below 2n.
	if t[count] != 0 || !big_less(t[:count], m.n) {
		big_sub(r, t[:count], m.n)
	} else {
		copy(r, t[:count])
	}
}

// r = a + b mod n, for a and b below n
mod_add :: proc "contextless" (m: Modulus, r, a, b: []u64) {
	if big_add(r, a, b) != 0 || !big_less(r, m.n) {
		big_sub(r, r, m.n)
	}
}

// r = a - b mod n, for a and b below n
mod_sub :: proc "contextless" (m: Modulus, r, a, b: []u64) {
	if big_sub(r, a, b) != 0 {
		big_add(r, r, m.n)
	}
}

// r = R^2 mod n: a product with it takes a number into Montgomery form.
mod_square_of_r :: proc "contextless" (m: Modulus, r: []u64) {
	count := len(m.n)
	top := 63 - int(intrinsics.count_leading_zeros(m.n[count - 1]))
	for i in 0 ..< count {
		r[i] = 0
	}
	r[count - 1] = 1 << uint(top) // below n
	// Doubling takes it to R * 2^count, and each of six squarings doubles that exponent of 2.
	for _ in 0 ..< 64 - top + count {
		mod_add(m, r, r, r)
	}
	for _ in 0 ..< 6 {
		mod_mul(m, r, r, r)
	}
}

// r = base^exponent, both in Montgomery form. The exponent is not 0, and r is not base.
mod_power :: proc "contextless" (m: Modulus, r, base, exponent: []u64) {
	bit := 64 * len(exponent) - 1
	for big_bit(exponent, bit) == 0 {
		bit -= 1
	}
	copy(r, base)
	for bit -= 1; bit >= 0; bit -= 1 {
		mod_mul(m, r, r, r)
		if big_bit(exponent, bit) != 0 {
			mod_mul(m, r, r, base)
		}
	}
}

big_bit :: proc "contextless" (a: []u64, bit: int) -> u64 {
	return a[bit / 64] >> uint(bit % 64) & 1
}

big_add :: proc "contextless" (r, a, b: []u64) -> (carry: u64) {
	for i in 0 ..< len(r) {
		sum := u128(a[i]) + u128(b[i]) + u128(carry)
		r[i], carry = u64(sum), u64(sum >> 64)
	}
	return
}

big_sub :: proc "contextless" (r, a, b: []u64) -> (borrow: u64) {
	for i in 0 ..< len(r) {
		difference := u128(a[i]) - u128(b[i]) - u128(borrow)
		r[i], borrow = u64(difference), u64(difference >> 127)
	}
	return
}

big_less :: proc "contextless" (a, b: []u64) -> bool {
	for i := len(a) - 1; i >= 0; i -= 1 {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
	}
	return false
}

big_zero :: proc "contextless" (a: []u64) -> bool {
	for limb in a {
		if limb != 0 {
			return false
		}
	}
	return true
}

bytes_trim :: proc "contextless" (bytes: []u8) -> []u8 {
	at := 0
	for at < len(bytes) && bytes[at] == 0 {
		at += 1
	}
	return bytes[at:]
}

// Reads a big-endian number. False if it does not fit r.
big_load :: proc "contextless" (r: []u64, bytes: []u8) -> bool {
	digits := bytes_trim(bytes)
	if len(digits) > 8 * len(r) {
		return false
	}
	for i in 0 ..< len(r) {
		r[i] = 0
	}
	for i in 0 ..< len(digits) {
		r[i / 8] |= u64(digits[len(digits) - 1 - i]) << uint(8 * (i % 8))
	}
	return true
}

// Writes a big-endian number that fits `bytes`.
big_store :: proc "contextless" (bytes: []u8, a: []u64) {
	for i in 0 ..< len(bytes) {
		bytes[len(bytes) - 1 - i] = u8(a[i / 8] >> uint(8 * (i % 8)))
	}
}
