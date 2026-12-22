// AES-128-GCM and ChaCha20-Poly1305, in place, with a 16 byte tag. The caller owns the key.
// Services 12
package cipher

import "base:intrinsics"

Kind :: enum u8 {Aes_128_Gcm, Chacha20_Poly1305}

// A secret made ready for one of the two.
Key :: struct {
	kind:   Kind,
	rounds: [11]Block, // AES round keys
	powers: [4]Block, // of the GHASH key, the first power first
	chacha: [8]u32,
}

// SP 800-38D, 5.2.1.1: the block counter of GCM allows no more. ChaCha20 allows more than this.
DATA_MOST :: (1 << 32 - 2) * 16

// False, with `k` unchanged, if the secret does not have the length of its kind: 16 or 32 bytes.
key_set :: proc "contextless" (k: ^Key, kind: Kind, secret: []u8) -> bool {
	switch kind {
	case .Aes_128_Gcm:
		if len(secret) != 16 {
			return false
		}
		k^ = {kind = kind}
		aes_expand(&k.rounds, secret)
		ghash_key(k)
		return true
	case .Chacha20_Poly1305:
		if len(secret) != 32 {
			return false
		}
		k^ = {kind = kind}
		intrinsics.mem_copy_non_overlapping(&k.chacha, raw_data(secret), 32)
		return true
	}
	return false
}

// A nonce must never be used twice with one key.
seal :: proc "contextless" (k: ^Key, nonce: [12]u8, extra, data: []u8) -> (tag: [16]u8) {
	if len(data) > DATA_MOST {
		intrinsics.trap() // the counter would repeat, and nothing here could say so
	}
	data_xor(k, nonce, data)
	return tag_make(k, nonce, extra, data)
}

// False, with `data` unchanged, if the tag is wrong. Services 12.3
open :: proc "contextless" (k: ^Key, nonce: [12]u8, extra, data: []u8, tag: [16]u8) -> bool {
	if len(data) > DATA_MOST {
		return false
	}
	// One comparison of all 128 bits, so that the time does not tell where they differ.
	if transmute(u128)tag_make(k, nonce, extra, data) ~ transmute(u128)tag != 0 {
		return false
	}
	data_xor(k, nonce, data)
	return true
}

data_xor :: proc "contextless" (k: ^Key, nonce: [12]u8, data: []u8) {
	switch k.kind {
	case .Aes_128_Gcm:
		gcm_xor(k, nonce, data)
	case .Chacha20_Poly1305:
		chacha_xor(&k.chacha, 1, nonce, data) // RFC 8439, section 2.8: block 0 is for the tag
	}
}

// The tag of the ciphertext in `data`.
tag_make :: proc "contextless" (k: ^Key, nonce: [12]u8, extra, data: []u8) -> (tag: [16]u8) {
	switch k.kind {
	case .Aes_128_Gcm:
		tag = gcm_tag(k, nonce, extra, data)
	case .Chacha20_Poly1305:
		tag = poly_tag(&k.chacha, nonce, extra, data)
	}
	return
}

// XORs the key stream onto the front of `data` and returns the rest of it.
stream_xor :: proc "contextless" (data, stream: []u8) -> []u8 {
	count := min(len(data), len(stream))
	i := 0
	for ; i + 8 <= count; i += 8 {
		word := (^u64)(&data[i])
		intrinsics.unaligned_store(word, intrinsics.unaligned_load(word) ~ intrinsics.unaligned_load((^u64)(&stream[i])))
	}
	for ; i < count; i += 1 {
		data[i] ~= stream[i]
	}
	return data[count:]
}
