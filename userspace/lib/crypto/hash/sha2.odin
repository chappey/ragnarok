#+vet !unused-procedures
// SHA-256, SHA-384, and SHA-512, fed chunk by chunk. The caller owns the state, which may be copied.
// Services 11.1 [doc:services/11#11]
package lib_crypto_hash

import "base:intrinsics"
import "../secret"

// SHA-256 works on words of 32 bits, SHA-384 on words of 64. All else is shared.
Sha2 :: struct($Word: typeid) {
	state:  [8]Word,
	block:  [16 * size_of(Word)]u8, // input that does not fill a block yet
	length: u64, // of all that was added, in bytes
}

Sha256 :: Sha2(u32)
Sha384 :: Sha2(u64)
Sha512 :: Sha2(u64)

sha256_begin :: proc "contextless" (h: ^Sha256) {
	// [spec:fips-180-4#5.3.3]
	h^ = {state = {
		0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
		0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
	}}
}

sha384_begin :: proc "contextless" (h: ^Sha384) {
	// [spec:fips-180-4#5.3.4]
	h^ = {state = {
		0xcbbb9d5dc1059ed8, 0x629a292a367cd507, 0x9159015a3070dd17, 0x152fecd8f70e5939,
		0x67332667ffc00b31, 0x8eb44a8768581511, 0xdb0c2e0d64f98fa7, 0x47b5481dbefa4fa4,
	}}
}

sha512_begin :: proc "contextless" (h: ^Sha512) {
	// [spec:fips-180-4#5.3.5]
	h^ = {state = {
		0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1,
		0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179,
	}}
}

sha256_add :: proc "contextless" (h: ^Sha256, data: []u8) {
	sha2_add(h, data)
}

sha384_add :: proc "contextless" (h: ^Sha384, data: []u8) {
	sha2_add(h, data)
}

// Wipes the state. To get the digest so far and go on adding, end a copy.
sha256_end :: proc "contextless" (h: ^Sha256) -> (digest: [32]u8) {
	sha2_end(h, digest[:])
	return
}

sha512_end :: proc "contextless" (h: ^Sha512) -> (digest: [64]u8) {
	sha2_end(h, digest[:])
	return
}

// [spec:fips-180-4#6.5]: the leftmost 384 bits of the state.
sha384_end :: proc "contextless" (h: ^Sha384) -> (digest: [48]u8) {
	sha2_end(h, digest[:])
	return
}

sha2_add :: proc "contextless" (h: ^Sha2($Word), data: []u8) {
	data := data
	at := int(h.length % size_of(h.block))
	h.length += u64(len(data))
	if at > 0 {
		count := copy(h.block[at:], data)
		data = data[count:]
		if at + count < size_of(h.block) {
			return
		}
		sha2_compress(&h.state, h.block[:])
	}
	for len(data) >= size_of(h.block) {
		sha2_compress(&h.state, data)
		data = data[size_of(h.block):]
	}
	copy(h.block[:], data)
}

// [spec:fips-180-4#5.1.1] and [spec:fips-180-4#5.1.2]: a one bit, zeroes, then the length in bits, big-endian, in two
// words.
sha2_end :: proc "contextless" (h: ^Sha2($Word), digest: []u8) {
	at := int(h.length % size_of(h.block))
	h.block[at] = 0x80
	for &b in h.block[at + 1:] {
		b = 0
	}
	if at >= size_of(h.block) - 2 * size_of(Word) { // no room for the length
		sha2_compress(&h.state, h.block[:])
		h.block = {}
	}
	when Word == u64 {
		intrinsics.unaligned_store((^u64)(&h.block[size_of(h.block) - 16]), intrinsics.byte_swap(h.length >> 61))
	}
	intrinsics.unaligned_store((^u64)(&h.block[size_of(h.block) - 8]), intrinsics.byte_swap(h.length << 3))
	sha2_compress(&h.state, h.block[:])
	for i in 0 ..< len(digest) / size_of(Word) {
		intrinsics.unaligned_store((^Word)(&digest[i * size_of(Word)]), intrinsics.byte_swap(h.state[i]))
	}
	secret.wipe(h)
}

rotate_right :: #force_inline proc "contextless" (x: $Word, count: uint) -> Word {
	return x >> count | x << (8 * size_of(Word) - count)
}

// Takes in the block at the start of `block`. [spec:fips-180-4#6.2.2] and [spec:fips-180-4#6.4.2]
sha2_compress :: proc "contextless" (state: ^[8]$Word, block: []u8) {
	// The rotations and shifts of the four functions of [spec:fips-180-4#4.1.2] and [spec:fips-180-4#4.1.3]
	when Word == u32 {
		ROUNDS :: 64
		BIG_0, BIG_1 :: [3]uint{2, 13, 22}, [3]uint{6, 11, 25}
		SMALL_0, SMALL_1 :: [3]uint{7, 18, 3}, [3]uint{17, 19, 10}
	} else {
		ROUNDS :: 80
		BIG_0, BIG_1 :: [3]uint{28, 34, 39}, [3]uint{14, 18, 41}
		SMALL_0, SMALL_1 :: [3]uint{1, 8, 7}, [3]uint{19, 61, 6}
	}
	w: [ROUNDS]Word
	for t in 0 ..< 16 {
		w[t] = intrinsics.byte_swap(intrinsics.unaligned_load((^Word)(&block[t * size_of(Word)])))
	}
	for t in 16 ..< ROUNDS {
		x, y := w[t - 15], w[t - 2]
		s0 := rotate_right(x, SMALL_0[0]) ~ rotate_right(x, SMALL_0[1]) ~ x >> SMALL_0[2]
		s1 := rotate_right(y, SMALL_1[0]) ~ rotate_right(y, SMALL_1[1]) ~ y >> SMALL_1[2]
		w[t] = s1 + w[t - 7] + s0 + w[t - 16]
	}
	a, b, c, d := state[0], state[1], state[2], state[3]
	e, f, g, h := state[4], state[5], state[6], state[7]
	for t in 0 ..< ROUNDS {
		s1 := rotate_right(e, BIG_1[0]) ~ rotate_right(e, BIG_1[1]) ~ rotate_right(e, BIG_1[2])
		s0 := rotate_right(a, BIG_0[0]) ~ rotate_right(a, BIG_0[1]) ~ rotate_right(a, BIG_0[2])
		// SHA-256's constants are the first halves of the first 64 of SHA-384's.
		t1 := h + s1 + (e & f ~ ~e & g) + Word(K[t] >> (64 - 8 * size_of(Word))) + w[t]
		t2 := s0 + (a & b ~ a & c ~ b & c)
		h, g, f, e = g, f, e, d + t1
		d, c, b, a = c, b, a, t1 + t2
	}
	state^ += {a, b, c, d, e, f, g, h}
}

// [spec:fips-180-4#4.2.3], and the first 32 bits of each of the first 64 are those of 4.2.2
@(rodata)
K := [80]u64{
	0x428a2f98d728ae22, 0x7137449123ef65cd, 0xb5c0fbcfec4d3b2f, 0xe9b5dba58189dbbc,
	0x3956c25bf348b538, 0x59f111f1b605d019, 0x923f82a4af194f9b, 0xab1c5ed5da6d8118,
	0xd807aa98a3030242, 0x12835b0145706fbe, 0x243185be4ee4b28c, 0x550c7dc3d5ffb4e2,
	0x72be5d74f27b896f, 0x80deb1fe3b1696b1, 0x9bdc06a725c71235, 0xc19bf174cf692694,
	0xe49b69c19ef14ad2, 0xefbe4786384f25e3, 0x0fc19dc68b8cd5b5, 0x240ca1cc77ac9c65,
	0x2de92c6f592b0275, 0x4a7484aa6ea6e483, 0x5cb0a9dcbd41fbd4, 0x76f988da831153b5,
	0x983e5152ee66dfab, 0xa831c66d2db43210, 0xb00327c898fb213f, 0xbf597fc7beef0ee4,
	0xc6e00bf33da88fc2, 0xd5a79147930aa725, 0x06ca6351e003826f, 0x142929670a0e6e70,
	0x27b70a8546d22ffc, 0x2e1b21385c26c926, 0x4d2c6dfc5ac42aed, 0x53380d139d95b3df,
	0x650a73548baf63de, 0x766a0abb3c77b2a8, 0x81c2c92e47edaee6, 0x92722c851482353b,
	0xa2bfe8a14cf10364, 0xa81a664bbc423001, 0xc24b8b70d0f89791, 0xc76c51a30654be30,
	0xd192e819d6ef5218, 0xd69906245565a910, 0xf40e35855771202a, 0x106aa07032bbd1b8,
	0x19a4c116b8d2d0c8, 0x1e376c085141ab53, 0x2748774cdf8eeb99, 0x34b0bcb5e19b48a8,
	0x391c0cb3c5c95a63, 0x4ed8aa4ae3418acb, 0x5b9cca4f7763e373, 0x682e6ff3d6b2b8a3,
	0x748f82ee5defb2fc, 0x78a5636f43172f60, 0x84c87814a1f0ab72, 0x8cc702081a6439ec,
	0x90befffa23631e28, 0xa4506cebde82bde9, 0xbef9a3f7b2c67915, 0xc67178f2e372532b,
	0xca273eceea26619c, 0xd186b8c721c0c207, 0xeada7dd6cde0eb1e, 0xf57d4f7fee6ed178,
	0x06f067aa72176fba, 0x0a637dc5a2c898a6, 0x113f9804bef90dae, 0x1b710b35131c471b,
	0x28db77f523047d84, 0x32caab7b40c72493, 0x3c9ebe0a15c9bebc, 0x431d67c49c100d4c,
	0x4cc5d4becb3e42b6, 0x597f299cfc657e2a, 0x5fcb6fab3ad6faec, 0x6c44198c4a475817,
}
