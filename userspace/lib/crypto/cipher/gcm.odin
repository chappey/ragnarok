#+vet !unused-procedures
// Galois/Counter Mode, with GHASH by carry-less multiplication. [spec:sp800-38d]
package cipher

import "base:intrinsics"
import "../secret"

// Intel SDM Vol. 1, 12.13.3 "PCLMULQDQ"
@(private = "file", default_calling_convention = "none")
foreign _ {
	@(link_name = "llvm.x86.pclmulqdq")
	pclmulqdq :: proc(a, b: Block, #const halves: u8) -> Block ---
}

/*
GCM numbers the bits of a block from the other end than the processor does (SP 800-38D, 6.3).
With its bytes reversed, a product in GCM's field is a * b * x^-128 modulo
x^128 + x^127 + x^126 + x^121 + 1, provided that the key is first multiplied by x. That is how all
values are held here: reversed, and the key and its powers already times x.
*/
// [spec:sp800-38d#6.3]

@(enable_target_feature = "ssse3")
reverse :: proc "contextless" (block: [16]u8) -> Block {
	v := transmute(#simd[16]u8)block
	return transmute(Block)intrinsics.simd_shuffle(v, v, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0)
}

// Adds the 256-bit product a * b to `sum`, which is its low, middle and high part.
@(enable_target_feature = "pclmul")
product_add :: proc "contextless" (sum: ^[3]Block, a, b: Block) {
	sum[0] ~= pclmulqdq(a, b, 0x00)
	sum[1] ~= pclmulqdq(a, b, 0x01) ~ pclmulqdq(a, b, 0x10)
	sum[2] ~= pclmulqdq(a, b, 0x11)
}

// Multiplies a sum of products by x^-128 and reduces it: 64 bits at a time, twice.
@(enable_target_feature = "pclmul")
product_reduce :: proc "contextless" (sum: [3]Block) -> Block {
	zero: Block
	low := sum[0] ~ intrinsics.simd_shuffle(zero, sum[1], 0, 2)
	high := sum[2] ~ intrinsics.simd_shuffle(sum[1], zero, 1, 2)
	polynomial := transmute(Block)[2]u64{1, 0xC200_0000_0000_0000}
	for _ in 0 ..< 2 {
		folded := pclmulqdq(low, polynomial, 0x10)
		low = intrinsics.simd_shuffle(low, low, 1, 0) ~ folded
	}
	return high ~ low
}

@(enable_target_feature = "pclmul")
multiply :: proc "contextless" (a, b: Block) -> Block {
	sum: [3]Block
	product_add(&sum, a, b)
	return product_reduce(sum)
}

// [spec:sp800-38d#7.1] step 1: the hash key is the encryption of zero.
ghash_key :: proc "contextless" (k: ^Key) {
	zero: [1]Block
	defer secret.wipe(&zero)
	aes_encrypt(k, &zero)
	h := transmute([2]u64)reverse(transmute([16]u8)zero[0])
	// Times x, without a branch on the bit that falls out.
	out := -(h[1] >> 63)
	k.powers[0] = transmute(Block)[2]u64{h[0] << 1 ~ (out & 1), h[1] << 1 | h[0] >> 63 ~ (out & 0xC200_0000_0000_0000)}
	for i in 1 ..< 4 {
		k.powers[i] = multiply(k.powers[i - 1], k.powers[0])
	}
}

// Takes `data` into the hash `y`, filled up with zeroes to whole blocks. [spec:sp800-38d#6.4]
@(enable_target_feature = "pclmul")
ghash :: proc "contextless" (k: ^Key, y: Block, data: []u8) -> Block {
	y, data := y, data
	// Four blocks at once need one reduction: ((y + a) H^4 + b H^3 + c H^2 + d H).
	for len(data) >= 64 {
		sum: [3]Block
		for i in 0 ..< 4 {
			x := reverse(intrinsics.unaligned_load((^[16]u8)(&data[16 * i])))
			if i == 0 {
				x ~= y
			}
			product_add(&sum, x, k.powers[3 - i])
		}
		y = product_reduce(sum)
		data = data[64:]
	}
	for len(data) > 0 {
		block: [16]u8
		count := copy(block[:], data)
		data = data[count:]
		y = multiply(y ~ reverse(block), k.powers[0])
	}
	return y
}

// The block of the counter. [spec:sp800-38d#7.1] step 2: a 96-bit nonce, then 32 bits, big-endian.
counter_block :: proc "contextless" (nonce: [12]u8, counter: u32) -> Block {
	words := transmute([3]u32)nonce
	return transmute(Block)[4]u32{words[0], words[1], words[2], intrinsics.byte_swap(counter)}
}

// A nonce of any length but 0, as the 96 bits and the first counter that stand for it. [spec:sp800-38d#7.1] step 2
@(private="file", enable_target_feature = "pclmul")
gcm_start :: proc "contextless" (k: ^Key, nonce: []u8) -> (front: [12]u8, first: u32) {
	if len(nonce) == 12 {
		copy(front[:], nonce)
		return front, 1
	}
	length := transmute(Block)[2]u64{u64(len(nonce)) * 8, 0} // already reversed
	block := transmute([16]u8)reverse(transmute([16]u8)multiply(ghash(k, {}, nonce) ~ length, k.powers[0]))
	copy(front[:], block[:])
	return front, intrinsics.byte_swap((transmute([4]u32)block)[3])
}

// As `seal` with a key of AES-GCM, but the nonce can have any length except 0. The caller may keep only the front of the tag.
gcm_seal_sized :: proc "contextless" (k: ^Key, nonce, extra, data: []u8) -> [16]u8 {
	if len(data) > DATA_MOST {
		intrinsics.trap() // as in `seal`
	}
	front, first := gcm_start(k, nonce)
	gcm_xor(k, front, data, first)
	return gcm_tag(k, front, extra, data, first)
}

// As `open`, for what gcm_seal_sized made. The tag has up to 16 bytes.
gcm_open_sized :: proc "contextless" (k: ^Key, nonce, extra, data, tag: []u8) -> bool {
	if len(data) > DATA_MOST || len(tag) == 0 || len(tag) > 16 {
		return false
	}
	front, first := gcm_start(k, nonce)
	wanted := gcm_tag(k, front, extra, data, first)
	differs: u8
	for b, i in tag {
		differs |= b ~ wanted[i]
	}
	if differs != 0 {
		return false
	}
	gcm_xor(k, front, data, first)
	return true
}

// [spec:sp800-38d#6.5] "GCTR Function". The first counter is for the tag, so the data starts at the next.
gcm_xor :: proc "contextless" (k: ^Key, nonce: [12]u8, data: []u8, first: u32 = 1) {
	data := data
	stream: [4]Block
	defer secret.wipe(&stream)
	for counter := first + 1; len(data) > 0; counter += 4 {
		for &block, i in stream {
			block = counter_block(nonce, counter + u32(i))
		}
		aes_encrypt(k, &stream)
		data = stream_xor(data, ([^]u8)(&stream)[:size_of(stream)])
	}
}

// [spec:sp800-38d#7.1] steps 4 to 6
@(enable_target_feature = "pclmul")
gcm_tag :: proc "contextless" (k: ^Key, nonce: [12]u8, extra, data: []u8, first: u32 = 1) -> [16]u8 {
	y := ghash(k, ghash(k, {}, extra), data)
	lengths := transmute(Block)[2]u64{u64(len(data)) * 8, u64(len(extra)) * 8} // already reversed
	y = multiply(y ~ lengths, k.powers[0])
	mask := [1]Block{counter_block(nonce, first)}
	defer secret.wipe(&mask)
	aes_encrypt(k, &mask)
	return transmute([16]u8)(reverse(transmute([16]u8)y) ~ mask[0])
}
