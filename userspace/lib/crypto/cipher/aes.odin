// AES-128, AES-192 and AES-256 with the processor's AES instructions, which use no tables. Services 12.2
// [doc:services/12#12]
package cipher

import "base:intrinsics"

Block :: #simd[2]i64 // 16 bytes in an XMM register. Signed only because core:simd/x86 has it so, and meta uses both

// Intel SDM Vol. 1, 12.13 "Intel AES-NI Overview"
@(private = "file", default_calling_convention = "none")
foreign _ {
	@(link_name = "llvm.x86.aesni.aesenc")
	aesenc :: proc(state, round_key: Block) -> Block ---
	@(link_name = "llvm.x86.aesni.aesenclast")
	aesenclast :: proc(state, round_key: Block) -> Block ---
	@(link_name = "llvm.x86.aesni.aesdec")
	aesdec :: proc(state, round_key: Block) -> Block ---
	@(link_name = "llvm.x86.aesni.aesdeclast")
	aesdeclast :: proc(state, round_key: Block) -> Block ---
	@(link_name = "llvm.x86.aesni.aesimc")
	aesimc :: proc(round_key: Block) -> Block ---
}

ROUND_KEYS_MOST :: 15 // of AES-256: 14 rounds, and one before them. [spec:fips-197#5]

// [spec:fips-197#5.2] "KeyExpansion()", with words as the bytes lie in memory. The secret has 16, 24 or 32 bytes.
@(enable_target_feature = "aes")
aes_expand :: proc "contextless" (k: ^Key, secret: []u8) {
	words := len(secret) / 4
	k.last = words + 6
	w := ([^]u32)(&k.rounds)[:4 * (k.last + 1)]
	intrinsics.mem_copy_non_overlapping(raw_data(w), raw_data(secret), len(secret))
	constant := u32(1)
	for i in words ..< len(w) {
		t := w[i - 1]
		if i % words == 0 {
			t = word_substitute(t >> 8 | t << 24, constant) // RotWord
			constant = (constant << 1 ~ (constant >> 7) * 0x1B) & 0xFF
		} else if words > 6 && i % words == 4 {
			t = word_substitute(t, 0)
		}
		w[i] = w[i - words] ~ t
	}
}

// AESENCLAST does SubWord, without a table. With four equal columns its ShiftRows changes nothing, and it
// adds the round constant too.
@(private = "file", enable_target_feature = "aes")
word_substitute :: proc "contextless" (t, constant: u32) -> u32 {
	columns := [4]u32{t, t, t, t}
	added := [4]u32{constant, 0, 0, 0}
	return (transmute([4]u32)aesenclast(transmute(Block)columns, transmute(Block)added))[0]
}

// Encrypts blocks side by side, as the processor works on several at once. [spec:fips-197#5.1] "Cipher()"
@(enable_target_feature = "aes")
aes_encrypt :: proc "contextless" (k: ^Key, blocks: ^[$N]Block) {
	for &block in blocks {
		block ~= k.rounds[0]
	}
	for &round in k.rounds[1:k.last] {
		for &block in blocks {
			block = aesenc(block, round)
		}
	}
	for &block in blocks {
		block = aesenclast(block, k.rounds[k.last])
	}
}

// The round keys of the equivalent inverse cipher. [spec:fips-197#5.3.5]
@(private, enable_target_feature = "aes")
key_inverse :: proc "contextless" (k: ^Key, rounds: ^[ROUND_KEYS_MOST]Block) {
	rounds[0], rounds[k.last] = k.rounds[k.last], k.rounds[0]
	for i in 1 ..< k.last {
		rounds[i] = aesimc(k.rounds[k.last - i])
	}
}

@(private, enable_target_feature = "aes")
aes_decrypt :: proc "contextless" (rounds: ^[ROUND_KEYS_MOST]Block, last: int, block: Block) -> Block {
	x := block ~ rounds[0]
	for i in 1 ..< last {
		x = aesdec(x, rounds[i])
	}
	return aesdeclast(x, rounds[last])
}
