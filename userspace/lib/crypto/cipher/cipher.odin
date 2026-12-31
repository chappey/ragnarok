#+vet !unused-procedures
// AES-GCM and ChaCha20-Poly1305, in place, with a 16 byte tag. The caller owns the key.
// Services 12 [doc:services/12#12]
package cipher

import "base:intrinsics"
import "../secret"

Kind :: enum u8 {Aes_128_Gcm, Chacha20_Poly1305, Aes_256_Gcm, Aes_192_Gcm}

// A secret made ready for one of them.
Key :: struct {
	kind:   Kind,
	rounds: [ROUND_KEYS_MOST]Block, // AES round keys
	last:   int, // index of the last round key in use
	powers: [4]Block, // of the GHASH key, the first power first
	chacha: [8]u32,
}

// What `stack_wipe` has to reach below ChaCha20 and Poly1305: the key, and the stream it makes
@(private)
STACK_BYTES :: 2048

// [spec:sp800-38d#5.2.1.1]: the block counter of GCM allows no more. ChaCha20 allows more than this.
DATA_MOST :: (1 << 32 - 2) * 16

secret_bytes :: proc "contextless" (kind: Kind) -> int {
	switch kind {
	case .Aes_128_Gcm: return 16
	case .Aes_192_Gcm: return 24
	case .Aes_256_Gcm, .Chacha20_Poly1305: return 32
	}
	return 0
}

// False, with `k` unchanged, if the secret does not have the length of its kind.
key_set :: proc "contextless" (k: ^Key, kind: Kind, secret: []u8) -> bool {
	if len(secret) != secret_bytes(kind) {
		return false
	}
	k^ = {kind = kind}
	switch kind {
	case .Aes_128_Gcm, .Aes_192_Gcm, .Aes_256_Gcm:
		aes_expand(k, secret)
		ghash_key(k)
	case .Chacha20_Poly1305:
		intrinsics.mem_copy_non_overlapping(&k.chacha, raw_data(secret), 32)
	}
	return true
}

// A nonce must never be used twice with one key.
seal :: proc "contextless" (k: ^Key, nonce: [12]u8, extra, data: []u8) -> (tag: [16]u8) {
	if len(data) > DATA_MOST {
		intrinsics.trap() // the counter would repeat, and nothing here could say so
	}
	data_xor(k, nonce, data)
	return tag_make(k, nonce, extra, data)
}

// False, with `data` unchanged, if the tag is wrong. Services 12.3 [doc:services/12#12]
open :: proc "contextless" (k: ^Key, nonce: [12]u8, extra, data: []u8, tag: [16]u8) -> bool {
	if len(data) > DATA_MOST {
		return false
	}
	if !secret.equal(tag_make(k, nonce, extra, data), tag) {
		return false
	}
	data_xor(k, nonce, data)
	return true
}

data_xor :: proc "contextless" (k: ^Key, nonce: [12]u8, data: []u8) {
	switch k.kind {
	case .Aes_128_Gcm, .Aes_192_Gcm, .Aes_256_Gcm:
		gcm_xor(k, nonce, data)
	case .Chacha20_Poly1305:
		chacha_xor(&k.chacha, 1, nonce, data) // [spec:rfc-8439#2.8]: block 0 is for the tag
	}
}

// The tag of the ciphertext in `data`.
tag_make :: proc "contextless" (k: ^Key, nonce: [12]u8, extra, data: []u8) -> (tag: [16]u8) {
	switch k.kind {
	case .Aes_128_Gcm, .Aes_192_Gcm, .Aes_256_Gcm:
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
