#+vet !unused-procedures
// AES in OCB mode, for WebCrypto, with a nonce of 1 to 15 bytes and a tag of up to 16. RFC 7253. Services 12.7
// [doc:services/12#12]
package cipher

import "base:intrinsics"
import "../secret"

OCB_NONCE_BYTES_MOST :: 15

// What is added to the blocks, all made from the encryption of zero. RFC 7253, 4.1
@(private = "file")
Ocb :: struct {
	partial, end: Block, // L_* and L_$
	steps:        [60]Block, // L_i, enough for any length
	inverse:      [ROUND_KEYS_MOST]Block,
}

// Encrypts `data` in place. The first `tag_bytes` bytes of the result are the tag. A nonce must never be used twice with one key.
ocb_seal :: proc "contextless" (k: ^Key, nonce: []u8, tag_bytes: int, extra, data: []u8) -> [16]u8 {
	return ocb_run(k, nonce, tag_bytes, extra, data, true)
}

// Decrypts `data` in place. False if the tag is wrong, and then `data` is all zeroes, as nobody may see what it would have been.
ocb_open :: proc "contextless" (k: ^Key, nonce, extra, data, tag: []u8) -> bool {
	if len(tag) == 0 || len(tag) > 16 {
		return false
	}
	made := ocb_run(k, nonce, len(tag), extra, data, false)
	defer secret.wipe(&made)
	differs: u8
	for b, i in tag {
		differs |= b ~ made[i]
	}
	if differs != 0 {
		secret.wipe_bytes(data)
		return false
	}
	return true
}

// RFC 7253, 4.2 and 4.3, which differ only in which side of a block goes into the sum
@(private = "file")
ocb_run :: proc "contextless" (k: ^Key, nonce: []u8, tag_bytes: int, extra, data: []u8, seals: bool) -> [16]u8 {
	if len(nonce) == 0 || len(nonce) > OCB_NONCE_BYTES_MOST || tag_bytes < 1 || tag_bytes > 16 {
		intrinsics.trap() // another nonce would come to the same, and nothing here could say so
	}
	o: Ocb
	defer secret.wipe(&o)
	o.partial = encrypt(k, Block{})
	o.end = double(o.partial)
	step := o.end
	for &s in o.steps {
		step = double(step)
		s = step
	}
	if !seals {
		key_inverse(k, &o.inverse)
	}

	offset := offset_first(k, nonce, tag_bytes)
	sum: Block
	whole := len(data) / 16 * 16
	for at := 0; at < whole; at += 16 {
		offset ~= o.steps[intrinsics.count_trailing_zeros(at / 16 + 1)]
		place := (^Block)(&data[at])
		given := intrinsics.unaligned_load(place)
		made := offset ~ (encrypt(k, given ~ offset) if seals else aes_decrypt(&o.inverse, k.last, given ~ offset))
		sum ~= given if seals else made
		intrinsics.unaligned_store(place, made)
	}
	if rest := data[whole:]; len(rest) > 0 {
		offset ~= o.partial
		stream := transmute([16]u8)encrypt(k, offset)
		if seals {
			sum ~= padded(rest)
		}
		stream_xor(rest, stream[:])
		if !seals {
			sum ~= padded(rest)
		}
		secret.wipe(&stream)
	}
	return transmute([16]u8)(encrypt(k, sum ~ offset ~ o.end) ~ extra_sum(k, &o, extra))
}

// "HASH(K, A)" of RFC 7253, 4.1
@(private = "file")
extra_sum :: proc "contextless" (k: ^Key, o: ^Ocb, extra: []u8) -> (sum: Block) {
	offset: Block
	whole := len(extra) / 16 * 16
	for at := 0; at < whole; at += 16 {
		offset ~= o.steps[intrinsics.count_trailing_zeros(at / 16 + 1)]
		sum ~= encrypt(k, intrinsics.unaligned_load((^Block)(&extra[at])) ~ offset)
	}
	if whole < len(extra) {
		sum ~= encrypt(k, padded(extra[whole:]) ~ offset ~ o.partial)
	}
	return
}

// "Nonce-dependent and per-encryption variables" of RFC 7253, 4.2
@(private = "file")
offset_first :: proc "contextless" (k: ^Key, nonce: []u8, tag_bytes: int) -> Block {
	block: [16]u8
	block[0] = u8(8 * tag_bytes % 128) << 1
	block[15 - len(nonce)] |= 1
	copy(block[16 - len(nonce):], nonce)
	bottom := uint(block[15] & 63)
	block[15] &~= 63
	top := u128(transmute(u128be)encrypt(k, transmute(Block)block))
	stretch := u64(top >> 64) ~ u64(top >> 56)
	return transmute(Block)u128be(top << bottom | u128(stretch) >> (64 - bottom))
}

// Less than a block, with a 1 bit and zeroes behind it
@(private = "file")
padded :: proc "contextless" (data: []u8) -> Block {
	block: [16]u8
	block[copy(block[:], data)] = 0x80
	return transmute(Block)block
}

// Times x, without a branch on the bit that falls out. RFC 7253, 2
@(private = "file")
double :: proc "contextless" (block: Block) -> Block {
	x := u128(transmute(u128be)block)
	return transmute(Block)u128be(x << 1 ~ (-(x >> 127) & 0x87))
}

@(private = "file")
encrypt :: #force_inline proc "contextless" (k: ^Key, block: Block) -> Block {
	blocks := [1]Block{block}
	aes_encrypt(k, &blocks)
	return blocks[0]
}
