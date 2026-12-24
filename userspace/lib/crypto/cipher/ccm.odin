#+vet !unused-procedures
// AES-128 in CCM as Wi-Fi uses it, with a tag of 8 bytes and lengths of 2, and the AES key wrap. SP 800-38C, RFC 3394.
// Services 12.4
package cipher

import "base:intrinsics"
import "../secret"

// Intel SDM Vol. 1, 12.13 "Intel AES-NI Overview"
@(private = "file", default_calling_convention = "none")
foreign _ {
	@(link_name = "llvm.x86.aesni.aesdec")
	aesdec :: proc(state, round_key: Block) -> Block ---
	@(link_name = "llvm.x86.aesni.aesdeclast")
	aesdeclast :: proc(state, round_key: Block) -> Block ---
	@(link_name = "llvm.x86.aesni.aesimc")
	aesimc :: proc(round_key: Block) -> Block ---
}

CCM_DATA_MOST  :: 1 << 16 - 1 // what a length of 2 bytes can say
CCM_EXTRA_MOST :: 32 // our choice: Wi-Fi has at most 30

// Encrypts `data` in place. A nonce must never be used twice with one key.
ccm_seal :: proc "contextless" (k: ^Key, nonce: [13]u8, extra, data: []u8) -> (tag: [8]u8) {
	if len(data) > CCM_DATA_MOST || len(extra) > CCM_EXTRA_MOST {
		intrinsics.trap() // the length would not say so
	}
	tag = ccm_tag(k, nonce, extra, data)
	ccm_xor(k, nonce, data, &tag)
	return
}

// Decrypts `data` in place. False if the tag is wrong, and then `data` is all zeroes, as nobody may see what it would
// have been. SP 800-38C, 6.2
ccm_open :: proc "contextless" (k: ^Key, nonce: [13]u8, extra, data: []u8, tag: [8]u8) -> bool {
	if len(data) > CCM_DATA_MOST || len(extra) > CCM_EXTRA_MOST {
		return false
	}
	tag := tag
	ccm_xor(k, nonce, data, &tag)
	if !secret.equal(ccm_tag(k, nonce, extra, data), tag) {
		secret.wipe_bytes(data)
		return false
	}
	return true
}

// The CBC-MAC of the plaintext. SP 800-38C, 6.1 and A.2
@(private = "file")
ccm_tag :: proc "contextless" (k: ^Key, nonce: [13]u8, extra, data: []u8) -> [8]u8 {
	first: [16]u8
	first[0] = (1 << 6 if len(extra) > 0 else 0) | (8 - 2) / 2 << 3 | (2 - 1)
	nonce := nonce
	copy(first[1:], nonce[:])
	first[14], first[15] = u8(len(data) >> 8), u8(len(data))
	x := [1]Block{transmute(Block)first}
	defer secret.wipe(&x)
	aes_encrypt(k, &x)
	if len(extra) > 0 {
		padded: [48]u8
		padded[1] = u8(len(extra))
		copy(padded[2:], extra)
		mac_add(k, &x, padded[:(2 + len(extra) + 15) / 16 * 16])
	}
	whole := len(data) / 16 * 16
	mac_add(k, &x, data[:whole])
	if whole < len(data) {
		last: [16]u8
		copy(last[:], data[whole:])
		mac_add(k, &x, last[:])
	}
	return (transmute([2][8]u8)x[0])[0]
}

@(private = "file")
mac_add :: proc "contextless" (k: ^Key, x: ^[1]Block, data: []u8) {
	for i := 0; i < len(data); i += 16 {
		x[0] ~= intrinsics.unaligned_load((^Block)(&data[i]))
		aes_encrypt(k, x)
	}
}

// Counter 0 is for the tag, and the data begins at 1. SP 800-38C, A.3
@(private = "file")
ccm_xor :: proc "contextless" (k: ^Key, nonce: [13]u8, data: []u8, tag: ^[8]u8) {
	counter: [16]u8
	counter[0] = 2 - 1
	nonce := nonce
	copy(counter[1:], nonce[:])
	number := 0
	blocks: [4]Block
	defer secret.wipe(&blocks)
	next :: proc "contextless" (k: ^Key, counter: ^[16]u8, number: ^int, blocks: ^[4]Block) {
		for &block in blocks {
			counter[14], counter[15] = u8(number^ >> 8), u8(number^)
			block = transmute(Block)counter^
			number^ += 1
		}
		aes_encrypt(k, blocks)
	}
	next(k, &counter, &number, &blocks)
	tag^ = transmute([8]u8)(transmute(u64)tag^ ~ (transmute([2]u64)blocks[0])[0])
	stream := (^[64]u8)(&blocks)
	rest := stream_xor(data, stream[16:])
	for len(rest) > 0 {
		next(k, &counter, &number, &blocks)
		rest = stream_xor(rest, stream[:])
	}
}

// The unwrapped key, which is 8 bytes shorter than `data` and lies in its front. RFC 3394, section 2.2.2, by indexes.
// False if it was not wrapped with this key, and then `data` is all zeroes.
key_unwrap :: proc "contextless" (k: ^Key, data: []u8) -> (key: []u8, ok: bool) {
	n := len(data) / 8 - 1
	if len(data) % 8 != 0 || n < 2 {
		return
	}
	inverse: [ROUND_KEYS_MOST]Block
	defer secret.wipe(&inverse)
	key_inverse(k, &inverse)
	a := intrinsics.unaligned_load((^u64)(&data[0]))
	for j := 5; j >= 0; j -= 1 {
		for i := n; i >= 1; i -= 1 {
			r := (^u64)(&data[i * 8])
			t := intrinsics.byte_swap(u64(n * j + i))
			b := transmute([2]u64)aes_decrypt(&inverse, k.last, transmute(Block)[2]u64{a ~ t, intrinsics.unaligned_load(r)})
			a = b[0]
			intrinsics.unaligned_store(r, b[1])
		}
	}
	if a != 0xA6A6A6A6A6A6A6A6 { // section 2.2.3.1
		secret.wipe_bytes(data)
		return
	}
	copy(data, data[8:])
	secret.wipe_bytes(data[n * 8:])
	return data[:n * 8], true
}

// The round keys of the equivalent inverse cipher. FIPS 197, 5.3.5
@(private = "file", enable_target_feature = "aes")
key_inverse :: proc "contextless" (k: ^Key, rounds: ^[ROUND_KEYS_MOST]Block) {
	rounds[0], rounds[k.last] = k.rounds[k.last], k.rounds[0]
	for i in 1 ..< k.last {
		rounds[i] = aesimc(k.rounds[k.last - i])
	}
}

@(private = "file", enable_target_feature = "aes")
aes_decrypt :: proc "contextless" (rounds: ^[ROUND_KEYS_MOST]Block, last: int, block: Block) -> Block {
	x := block ~ rounds[0]
	for i in 1 ..< last {
		x = aesdec(x, rounds[i])
	}
	return aesdeclast(x, rounds[last])
}