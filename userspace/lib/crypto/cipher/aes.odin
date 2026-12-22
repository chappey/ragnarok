// AES-128 encryption with the processor's AES instructions, which use no tables. Services 12.2
package cipher

import "base:intrinsics"

Block :: #simd[2]u64 // 16 bytes in an XMM register

// Intel SDM Vol. 1, 12.13 "Intel AES-NI Overview"
@(private = "file", default_calling_convention = "none")
foreign _ {
	@(link_name = "llvm.x86.aesni.aesenc")
	aesenc :: proc(state, round_key: Block) -> Block ---
	@(link_name = "llvm.x86.aesni.aesenclast")
	aesenclast :: proc(state, round_key: Block) -> Block ---
}

// FIPS 197, 5.2 "KeyExpansion()", with words as the bytes lie in memory.
@(enable_target_feature = "aes")
aes_expand :: proc "contextless" (rounds: ^[11]Block, secret: []u8) {
	w: [44]u32
	intrinsics.mem_copy_non_overlapping(&w, raw_data(secret), 16)
	constant := u32(1)
	for i in 4 ..< 44 {
		t := w[i - 1]
		if i % 4 == 0 {
			/*
			AESENCLAST does SubWord, without a table. With four equal columns its ShiftRows
			changes nothing, and it adds the round constant too.
			*/
			t = t >> 8 | t << 24 // RotWord
			columns := [4]u32{t, t, t, t}
			added := [4]u32{constant, 0, 0, 0}
			t = (transmute([4]u32)aesenclast(transmute(Block)columns, transmute(Block)added))[0]
			constant = (constant << 1 ~ (constant >> 7) * 0x1B) & 0xFF
		}
		w[i] = w[i - 4] ~ t
	}
	rounds^ = transmute([11]Block)w
}

// Encrypts blocks side by side, as the processor works on several at once. FIPS 197, 5.1 "Cipher()"
@(enable_target_feature = "aes")
aes_encrypt :: proc "contextless" (rounds: ^[11]Block, blocks: ^[$N]Block) {
	for &block in blocks {
		block ~= rounds[0]
	}
	for round in 1 ..< 10 {
		for &block in blocks {
			block = aesenc(block, rounds[round])
		}
	}
	for &block in blocks {
		block = aesenclast(block, rounds[10])
	}
}
