#+vet !unused-procedures
/*
ML-KEM-768, a key exchange that also withstands quantum computers. FIPS 203. It is constant time: no branch and no index
depends on a secret, and nothing is divided. It works in a global buffer, which it wipes afterwards, so only one thread of
a program can use it. Services 25
*/
// [spec:fips-203] [doc:services/25#25]
package kem

import "base:intrinsics"
import "../secret"

// [spec:fips-203#8], table 2
@(private)
Q :: 3329
@(private)
K :: 3
@(private)
DU :: 10 // bits for each number of the vector of a ciphertext
@(private)
DV :: 4 // and of the rest

// [spec:fips-203#8], table 3
PUBLIC_KEY_BYTES  :: 384 * K + 32
PRIVATE_KEY_BYTES :: 768 * K + 96
CIPHERTEXT_BYTES  :: 32 * (DU * K + DV)
#assert(PUBLIC_KEY_BYTES == 1184 && PRIVATE_KEY_BYTES == 2400 && CIPHERTEXT_BYTES == 1088)

// What the standard calls the encapsulation key and the decapsulation key.
Public_Key  :: [PUBLIC_KEY_BYTES]u8
Private_Key :: [PRIVATE_KEY_BYTES]u8 // for decryption, then the public key, its hash, and what is used for bad ciphertexts
Ciphertext  :: [CIPHERTEXT_BYTES]u8

@(private)
Poly :: [256]u16 // each below Q
@(private)
Vector :: [K]Poly

// In one place, so that one call wipes it.
@(private)
g_work: struct {
	s, e, t: Vector,
	v, one:  Poly,
	again:   Ciphertext,
}

// What `stack_wipe` has to reach below the three operations: seeds, messages, and the states of hashes
@(private)
STACK_BYTES :: 4096

// [spec:fips-203#3.3]: of what was worked out on the way nothing may stay.
@(private)
traces_wipe :: proc "contextless" () {
	secret.wipe(&g_work)
	secret.stack_wipe(STACK_BYTES)
}

// -- The three operations --

// Makes a pair of keys. The caller brings the random bytes. [spec:fips-203], algorithms 16 and 19
key_make :: proc "contextless" (d, z: [32]u8, public: ^Public_Key, private: ^Private_Key) {
	key_make_from(d, z, public, private)
	traces_wipe()
}

@(private)
key_make_from :: #force_no_inline proc "contextless" (d, z: [32]u8, public: ^Public_Key, private: ^Private_Key) {
	d, z, w := d, z, &g_work
	seeds := hash_512(d[:], {K}) // for the matrix, and for the secrets. Algorithm 13
	rho, sigma := seeds[:32], seeds[32:]
	for i in 0 ..< K {
		noise_sample(&w.s[i], sigma, u8(i))
		noise_sample(&w.e[i], sigma, u8(K + i))
		ntt(&w.s[i])
		ntt(&w.e[i])
	}
	for i in 0 ..< K {
		for j in 0 ..< K {
			matrix_sample(&w.one, rho, u8(j), u8(i))
			product_add(&w.e[i], &w.one, &w.s[j])
		}
		encode(&w.e[i], 12, public[384 * i:][:384])
		encode(&w.s[i], 12, private[384 * i:][:384])
	}
	copy(public[384 * K:], rho)
	rest := private[384 * K:]
	copy(rest, public[:])
	digest := hash_256(public[:])
	copy(rest[PUBLIC_KEY_BYTES:], digest[:])
	copy(rest[PUBLIC_KEY_BYTES + 32:], z[:])
}

// Makes a secret, and what tells it to the holder of the private key. The caller brings the random bytes.
// Not ok if that is no public key. [spec:fips-203#7.2] and algorithm 17
encapsulate :: proc "contextless" (public: []u8, m: [32]u8, ciphertext: ^Ciphertext) -> (shared: [32]u8, ok: bool) {
	ok = encapsulate_to(public, m, ciphertext, &shared)
	traces_wipe()
	return
}

@(private)
encapsulate_to :: #force_no_inline proc "contextless" (public: []u8, m: [32]u8, ciphertext: ^Ciphertext, shared: ^[32]u8) -> bool {
	if len(public) != PUBLIC_KEY_BYTES {
		return false
	}
	for i in 0 ..< K { // each number has to be below Q, so that there is one way to write it
		same: [384]u8
		decode(public[384 * i:][:384], 12, &g_work.one)
		encode(&g_work.one, 12, same[:])
		if string(same[:]) != string(public[384 * i:][:384]) {
			return false
		}
	}
	m := m
	digest := hash_256(public)
	keys := hash_512(m[:], digest[:])
	encrypt(public, m[:], keys[32:], ciphertext)
	copy(shared[:], keys[:32])
	return true
}

/*
Finds the secret that a ciphertext tells. Not ok if the ciphertext has a wrong length, or if the key was
damaged. One that was made up is no error: it gives a secret that nobody else knows, so that whoever sent it
learns nothing. FIPS 203, 7.3 and algorithm 18
*/
// [spec:fips-203#7.3]
decapsulate :: proc "contextless" (private: ^Private_Key, ciphertext: []u8) -> (shared: [32]u8, ok: bool) {
	ok = decapsulate_to(private, ciphertext, &shared)
	traces_wipe()
	return
}

@(private)
decapsulate_to :: #force_no_inline proc "contextless" (private: ^Private_Key, ciphertext: []u8, shared: ^[32]u8) -> bool {
	if len(ciphertext) != CIPHERTEXT_BYTES {
		return false
	}
	public := private[384 * K:][:PUBLIC_KEY_BYTES]
	digest, z := private[768 * K + 32:][:32], private[768 * K + 64:][:32]
	if sum := hash_256(public); string(sum[:]) != string(digest) { // both are public
		return false
	}
	m := decrypt(private[:384 * K], ciphertext)
	keys := hash_512(m[:], digest)
	rejected: [32]u8
	s: Sponge
	shake_256_begin(&s)
	sponge_add(&s, z)
	sponge_add(&s, ciphertext)
	sponge_take(&s, rejected[:])

	encrypt(public, m[:], keys[32:], &g_work.again)
	differs := u8(0)
	for b, i in g_work.again {
		differs |= b ~ ciphertext[i]
	}
	good := u8((u32(differs) - 1) >> 8) // all ones if nothing differs, or else 0
	for &b, i in shared {
		b = rejected[i] ~ (good & (keys[i] ~ rejected[i]))
	}
	return true
}

// -- Encryption below them. [spec:fips-203#5] --

// Algorithm 14
@(private)
encrypt :: proc "contextless" (public, m, randomness: []u8, ciphertext: ^Ciphertext) {
	w := &g_work
	rho := public[384 * K:]
	for i in 0 ..< K {
		noise_sample(&w.s[i], randomness, u8(i))
		ntt(&w.s[i])
	}
	w.v = {}
	for i in 0 ..< K {
		w.t[i] = {}
		for j in 0 ..< K {
			matrix_sample(&w.one, rho, u8(i), u8(j)) // the transposed matrix
			product_add(&w.t[i], &w.one, &w.s[j])
		}
		ntt_inverse(&w.t[i])
		noise_sample(&w.one, randomness, u8(K + i))
		add(&w.t[i], &w.one)
		encode(&w.t[i], DU, ciphertext[32 * DU * i:][:32 * DU])

		decode(public[384 * i:][:384], 12, &w.one)
		product_add(&w.v, &w.one, &w.s[i])
	}
	ntt_inverse(&w.v)
	noise_sample(&w.one, randomness, 2 * K)
	add(&w.v, &w.one)
	decode(m, 1, &w.one)
	add(&w.v, &w.one)
	encode(&w.v, DV, ciphertext[32 * DU * K:])
}

// Algorithm 15
@(private)
decrypt :: proc "contextless" (private, ciphertext: []u8) -> (m: [32]u8) {
	w := &g_work
	w.v = {}
	for i in 0 ..< K {
		decode(ciphertext[32 * DU * i:][:32 * DU], DU, &w.t[i])
		ntt(&w.t[i])
		decode(private[384 * i:][:384], 12, &w.one)
		product_add(&w.v, &w.one, &w.t[i])
	}
	ntt_inverse(&w.v)
	decode(ciphertext[32 * DU * K:], DV, &w.one)
	for &c, i in w.one {
		c = reduce_once(c + Q - w.v[i])
	}
	encode(&w.one, 1, m[:])
	return
}

// -- Hashes. [spec:fips-203#4.1] --

@(private)
hash_256 :: proc "contextless" (data: []u8) -> (digest: [32]u8) {
	s: Sponge
	sha3_256_begin(&s)
	sponge_add(&s, data)
	sponge_take(&s, digest[:])
	return
}

@(private)
hash_512 :: proc "contextless" (a, b: []u8) -> (digest: [64]u8) {
	s: Sponge
	sha3_512_begin(&s)
	sponge_add(&s, a)
	sponge_add(&s, b)
	sponge_take(&s, digest[:])
	return
}

// -- Sampling. [spec:fips-203#4.2.2] --

// Algorithm 7. The matrix is public, so the time may depend on it.
@(private)
matrix_sample :: proc "contextless" (f: ^Poly, rho: []u8, column, row: u8) {
	s: Sponge
	shake_128_begin(&s)
	sponge_add(&s, rho)
	sponge_add(&s, {column, row})
	for count := 0; count < len(f); {
		b: [3]u8
		sponge_take(&s, b[:])
		for value in ([2]u16{u16(b[0]) | u16(b[1] & 15) << 8, u16(b[1] >> 4) | u16(b[2]) << 4}) {
			if value < Q && count < len(f) {
				f[count] = value
				count += 1
			}
		}
	}
}

// Algorithm 8: small numbers, each the difference of two sums of two random bits.
@(private)
noise_sample :: proc "contextless" (f: ^Poly, seed: []u8, number: u8) {
	bytes: [128]u8
	s: Sponge
	shake_256_begin(&s)
	sponge_add(&s, seed)
	sponge_add(&s, {number})
	sponge_take(&s, bytes[:])
	for b, i in bytes {
		sums := u16(b & 0x55 + b >> 1 & 0x55) // four of them, of two bits each
		f[2 * i] = reduce_once(sums & 3 + Q - sums >> 2 & 3)
		f[2 * i + 1] = reduce_once(sums >> 4 & 3 + Q - sums >> 6)
	}
}

// -- Numbers modulo Q --

// For a value below 2 Q
@(private)
reduce_once :: #force_inline proc "contextless" (a: u16) -> u16 {
	less := a - Q // wraps if it was below, which sets the highest bit
	return less + (less >> 15) * Q
}

// For a value below 2 Q^2. The quotient comes from a multiplication (Barrett) and is at most one too small.
@(private)
reduce :: #force_inline proc "contextless" (a: u32) -> u16 {
	quotient := u32(u64(a) * (1 << 24 / Q) >> 24)
	return reduce_once(u16(a - quotient * Q))
}

@(private)
add :: proc "contextless" (sum, other: ^Poly) {
	for &c, i in sum {
		c = reduce_once(c + other[i])
	}
}

// -- Bytes. [spec:fips-203#4.2.1] --

// (2^bits / Q) x, rounded. The quotient is as in `reduce`, and what is left of it rounds it up.
@(private)
compress :: proc "contextless" (x: u16, bits: uint) -> u32 {
	a := u32(x) << bits
	quotient := u32(u64(a) * (1 << 24 / Q) >> 24)
	rest := a - quotient * Q
	quotient += (Q / 2 - rest) >> 31
	quotient += (Q + Q / 2 - rest) >> 31
	return quotient & (1 << bits - 1)
}

// Algorithm 5. With fewer than 12 bits each number is compressed first.
@(private)
encode :: proc "contextless" (f: ^Poly, bits: uint, out: []u8) {
	held, count, at := u32(0), uint(0), 0
	for c in f {
		held |= (compress(c, bits) if bits < 12 else u32(c)) << count
		for count += bits; count >= 8; count -= 8 {
			out[at] = u8(held)
			held >>= 8
			at += 1
		}
	}
}

// Algorithm 6. With fewer than 12 bits each number is decompressed.
@(private)
decode :: proc "contextless" (data: []u8, bits: uint, f: ^Poly) {
	held, count, at := u32(0), uint(0), 0
	for &c in f {
		for ; count < bits; count += 8 {
			held |= u32(data[at]) << count
			at += 1
		}
		value := held & (1 << bits - 1)
		// Else the compiler sees that a number of one bit is 0 or 1 and jumps on it, and those are the secret message.
		value = intrinsics.volatile_load(&value)
		held >>= bits
		count -= bits
		c = u16((value * Q + 1 << (bits - 1)) >> bits) if bits < 12 else reduce_once(u16(value))
	}
}

// -- The number-theoretic transform. [spec:fips-203#4.3] --

// Algorithm 9
@(private)
ntt :: proc "contextless" (f: ^Poly) {
	i := 1
	for length := 128; length >= 2; length /= 2 {
		for start := 0; start < 256; start += 2 * length {
			zeta := u32(ZETAS[i])
			i += 1
			for j in start ..< start + length {
				t := reduce(zeta * u32(f[j + length]))
				f[j + length] = reduce_once(f[j] + Q - t)
				f[j] = reduce_once(f[j] + t)
			}
		}
	}
}

// Algorithm 10
@(private)
ntt_inverse :: proc "contextless" (f: ^Poly) {
	i := 127
	for length := 2; length <= 128; length *= 2 {
		for start := 0; start < 256; start += 2 * length {
			zeta := u32(ZETAS[i])
			i -= 1
			for j in start ..< start + length {
				t := f[j]
				f[j] = reduce_once(t + f[j + length])
				f[j + length] = reduce(zeta * u32(f[j + length] + Q - t))
			}
		}
	}
	for &c in f {
		c = reduce(u32(c) * 3303) // 1/128
	}
}

// Adds the product of two that are transformed. Algorithms 11 and 12
@(private)
product_add :: proc "contextless" (sum, a, b: ^Poly) {
	for i in 0 ..< 128 {
		zeta := ZETAS[64 + i / 2]
		gamma := u32(zeta if i % 2 == 0 else Q - zeta)
		a0, a1, b0, b1 := u32(a[2 * i]), u32(a[2 * i + 1]), u32(b[2 * i]), u32(b[2 * i + 1])
		c0 := reduce(a0 * b0 + u32(reduce(a1 * b1)) * gamma)
		c1 := reduce(a0 * b1 + a1 * b0)
		sum[2 * i] = reduce_once(sum[2 * i] + c0)
		sum[2 * i + 1] = reduce_once(sum[2 * i + 1] + c1)
	}
}

// 17 to the power of i with its seven bits reversed. [spec:fips-203#A]
@(private, rodata)
ZETAS := [128]u16{
	1, 1729, 2580, 3289, 2642, 630, 1897, 848, 1062, 1919, 193, 797, 2786, 3260, 569, 1746,
	296, 2447, 1339, 1476, 3046, 56, 2240, 1333, 1426, 2094, 535, 2882, 2393, 2879, 1974, 821,
	289, 331, 3253, 1756, 1197, 2304, 2277, 2055, 650, 1977, 2513, 632, 2865, 33, 1320, 1915,
	2319, 1435, 807, 452, 1438, 2868, 1534, 2402, 2647, 2617, 1481, 648, 2474, 3110, 1227, 910,
	17, 2761, 583, 2649, 1637, 723, 2288, 1100, 1409, 2662, 3281, 233, 756, 2156, 3015, 3050,
	1703, 1651, 2789, 1789, 1847, 952, 1461, 2687, 939, 2308, 2437, 2388, 733, 2337, 268, 641,
	1584, 2298, 2037, 3220, 375, 2549, 2090, 1645, 1063, 319, 2773, 757, 2099, 561, 2466, 2594,
	2804, 1092, 403, 1026, 1143, 2150, 2775, 886, 1722, 1212, 1874, 1029, 2110, 2935, 885, 2154,
}
