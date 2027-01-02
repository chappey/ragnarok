#+vet !unused-procedures
/*
What only the owner of an RSA key can do, after RFC 8017, 5.1.2 and 5.2.1, for `crypto.subtle`. Constant time for a key of a
given size. The padding is up to the caller. Services 13.9
*/
// [spec:rfc-8017] [doc:services/13#13]
package curve

import "../secret"

// Big-endian, without leading zeroes. [spec:rfc-8017#3.2]
Rsa_Private :: struct {
	modulus, exponent, prime_1, prime_2, exponent_1, exponent_2, coefficient: []u8,
}

/*
into = given^d mod n, by the Chinese remainder theorem. Both are as long as the modulus. False if `given` is not below the modulus,
or the numbers of the key do not belong together: the result is checked with the public exponent, as a wrong one would tell a prime
(Boneh, DeMillo and Lipton, "On the Importance of Checking Cryptographic Protocols for Faults").
*/
rsa_private :: proc "contextless" (into: []u8, key: Rsa_Private, given: []u8) -> bool {
	size := len(key.modulus)
	if size == 0 || size > RSA_BYTES_MOST || len(given) != size || len(into) != size {
		return false
	}
	for prime in ([2][]u8{key.prime_1, key.prime_2}) {
		if len(prime) == 0 || len(prime) > RSA_BYTES_MOST || prime[len(prime) - 1] & 1 == 0 {
			return false
		}
	}
	count, count_p, count_q := (size + 7) / 8, (len(key.prime_1) + 7) / 8, (len(key.prime_2) + 7) / 8
	if len(key.exponent) > RSA_BYTES_MOST || len(key.exponent_1) > 8 * count_p || len(key.exponent_2) > 8 * count_q || len(key.coefficient) > 8 * count_p {
		return false
	}

	Work :: struct {
		n, c, spare, p, q, power, rr, half_1, half_2, inverse, one: Limbs,
		whole: [2 * LIMBS_MOST]u64,
	}
	w: Work
	defer secret.wipe(&w)
	number_load(w.n[:count], key.modulus)
	number_load(w.c[:count], given)
	number_load(w.p[:count_p], key.prime_1)
	number_load(w.q[:count_q], key.prime_2)
	number_load(w.inverse[:count_p], key.coefficient)
	w.one[0] = 1
	if w.n[0] & 1 == 0 || big_sub(w.spare[:count], w.c[:count], w.n[:count]) == 0 || big_sub(w.spare[:count_p], w.inverse[:count_p], w.p[:count_p]) == 0 {
		return false
	}
	p, q := modulus_make(w.p[:count_p]), modulus_make(w.q[:count_q])

	// half_2 = c^dQ mod q
	mod_square_of_r(q, w.rr[:count_q])
	mod_enter(q, w.spare[:count_q], w.rr[:count_q], w.c[:count])
	number_load(w.power[:count_q], key.exponent_2)
	mod_power_secret(q, w.half_2[:count_q], w.rr[:count_q], w.spare[:count_q], w.power[:count_q])
	mod_mul(q, w.half_2[:count_q], w.half_2[:count_q], w.one[:count_q])

	// half_1 = (c^dP - half_2) * qInv mod p. The first two are in Montgomery form, and the product takes them out of it.
	mod_square_of_r(p, w.rr[:count_p])
	mod_enter(p, w.spare[:count_p], w.rr[:count_p], w.c[:count])
	number_load(w.power[:count_p], key.exponent_1)
	mod_power_secret(p, w.half_1[:count_p], w.rr[:count_p], w.spare[:count_p], w.power[:count_p])
	mod_enter(p, w.spare[:count_p], w.rr[:count_p], w.half_2[:count_q])
	mod_sub(p, w.half_1[:count_p], w.half_1[:count_p], w.spare[:count_p])
	mod_mul(p, w.half_1[:count_p], w.half_1[:count_p], w.inverse[:count_p])

	// whole = half_2 + q * half_1
	copy(w.whole[:], w.half_2[:count_q])
	for i in 0 ..< count_p {
		carry: u64
		for j in 0 ..< count_q {
			sum := u128(w.half_1[i]) * u128(w.q[j]) + u128(w.whole[i + j]) + u128(carry)
			w.whole[i + j], carry = u64(sum), u64(sum >> 64)
		}
		w.whole[i + count_q] = carry
	}
	above: u64
	for limb in w.whole[count:] {
		above |= limb
	}
	m := w.whole[:count]
	if above != 0 || big_sub(w.spare[:count], m, w.n[:count]) == 0 {
		return false
	}

	e := w.power[:(len(key.exponent) + 7) / 8]
	if number_load(e, key.exponent) == 0 {
		return false
	}
	n := modulus_make(w.n[:count])
	mod_square_of_r(n, w.rr[:count])
	mod_mul(n, w.spare[:count], m, w.rr[:count])
	mod_power(n, w.half_1[:count], w.spare[:count], e)
	mod_mul(n, w.half_1[:count], w.half_1[:count], w.one[:count])
	differs: u64
	for limb, i in w.half_1[:count] {
		differs |= limb ~ w.c[i]
	}
	if differs != 0 {
		return false
	}
	big_store(into, m)
	return true
}

// r = a * R mod n, which is the Montgomery form of a, for an a of any length. `rr` is what mod_square_of_r gives. Constant time.
@(private="file")
mod_enter :: proc "contextless" (m: Modulus, r, rr, a: []u64) {
	count := len(m.n)
	part: Limbs
	defer secret.wipe(&part)
	for &limb in r {
		limb = 0
	}
	for at := (len(a) - 1) / count * count; at >= 0; at -= count {
		part = {}
		copy(part[:count], a[at:])
		mod_mul(m, r, r, rr)
		mod_mul(m, part[:count], part[:count], rr)
		mod_add(m, r, r, part[:count])
	}
}

// As mod_power, but constant time in the exponent too, which can be 0: four bits at a time, and each time all of the table is read.
@(private="file")
mod_power_secret :: proc "contextless" (m: Modulus, r, rr, base, exponent: []u64) {
	count := len(m.n)
	table: [16]Limbs
	chosen: Limbs
	defer secret.wipe(&table)
	defer secret.wipe(&chosen)
	chosen[0] = 1
	mod_mul(m, table[0][:count], chosen[:count], rr)
	for i in 1 ..< 16 {
		mod_mul(m, table[i][:count], table[i - 1][:count], base)
	}
	copy(r, table[0][:count])
	for at := 16 * len(exponent) - 1; at >= 0; at -= 1 {
		for _ in 0 ..< 4 {
			mod_mul(m, r, r, r)
		}
		digit := exponent[at / 16] >> uint(4 * (at % 16)) & 15
		chosen = {}
		for &power, i in table {
			mask := secret.mask(((u64(i) ~ digit) - 1) >> 63)
			for limb, j in power[:count] {
				chosen[j] |= limb & mask
			}
		}
		mod_mul(m, r, r, chosen[:count])
	}
}
