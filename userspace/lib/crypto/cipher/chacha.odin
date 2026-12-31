// ChaCha20, four blocks side by side: each vector holds one word of all four. [spec:rfc-8439]
package cipher

import "base:intrinsics"
import "../secret"

Lanes :: #simd[4]u32

rotate_left :: #force_inline proc "contextless" (x: Lanes, $COUNT: u32) -> Lanes {
	return intrinsics.simd_shl(x, Lanes(COUNT)) | intrinsics.simd_shr(x, Lanes(32 - COUNT))
}

// [spec:rfc-8439#2.1]
quarter_round :: #force_inline proc "contextless" (x: ^[16]Lanes, a, b, c, d: int) {
	x[a] = intrinsics.simd_add(x[a], x[b])
	x[d] = rotate_left(x[d] ~ x[a], 16)
	x[c] = intrinsics.simd_add(x[c], x[d])
	x[b] = rotate_left(x[b] ~ x[c], 12)
	x[a] = intrinsics.simd_add(x[a], x[b])
	x[d] = rotate_left(x[d] ~ x[a], 8)
	x[c] = intrinsics.simd_add(x[c], x[d])
	x[b] = rotate_left(x[b] ~ x[c], 7)
}

// The key stream of the blocks `counter` to `counter` + 3. [spec:rfc-8439#2.3]
chacha_blocks :: proc "contextless" (key: ^[8]u32, counter: u32, nonce: [12]u8) -> (stream: [4][16]u32) {
	start: [16]Lanes
	start[0], start[1] = Lanes(0x61707865), Lanes(0x3320646e)
	start[2], start[3] = Lanes(0x79622d32), Lanes(0x6b206574)
	for word, i in key {
		start[4 + i] = Lanes(word)
	}
	start[12] = intrinsics.simd_add(Lanes(counter), Lanes{0, 1, 2, 3})
	for word, i in transmute([3]u32)nonce {
		start[13 + i] = Lanes(word)
	}

	x := start
	for _ in 0 ..< 10 {
		quarter_round(&x, 0, 4, 8, 12)
		quarter_round(&x, 1, 5, 9, 13)
		quarter_round(&x, 2, 6, 10, 14)
		quarter_round(&x, 3, 7, 11, 15)
		quarter_round(&x, 0, 5, 10, 15)
		quarter_round(&x, 1, 6, 11, 12)
		quarter_round(&x, 2, 7, 8, 13)
		quarter_round(&x, 3, 4, 9, 14)
	}
	for i in 0 ..< 16 {
		word := transmute([4]u32)intrinsics.simd_add(x[i], start[i])
		for block in 0 ..< 4 {
			stream[block][i] = word[block]
		}
	}
	return
}

// [spec:rfc-8439#2.4]
chacha_xor :: proc "contextless" (key: ^[8]u32, counter: u32, nonce: [12]u8, data: []u8) {
	xor(key, counter, nonce, data)
	secret.stack_wipe(STACK_BYTES)

	xor :: #force_no_inline proc "contextless" (key: ^[8]u32, counter: u32, nonce: [12]u8, data: []u8) {
		data := data
		for counter := counter; len(data) > 0; counter += 4 {
			stream := chacha_blocks(key, counter, nonce)
			data = stream_xor(data, ([^]u8)(&stream)[:size_of(stream)])
		}
	}
}
