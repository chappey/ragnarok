#+vet !unused-procedures
// Poly1305 as the AEAD of ChaCha20 uses it. Sums and products take the same time for all values.
// [spec:rfc-8439#2.5] to [spec:rfc-8439#2.8]
package cipher

import "base:intrinsics"
import "../secret"

// The accumulator is top * 2^128 + h, kept below 2^131. It counts modulo 2^130 - 5.
Poly :: struct {
	r0, r1: u64, // the clamped key, low half first
	h:      u128,
	top:    u64,
}

// accumulator = (accumulator + top * 2^128 + block) * r. `top` is 1 for a whole block.
poly_add :: proc "contextless" (p: ^Poly, block: u128, top: u64) {
	h, carry := intrinsics.overflow_add(p.h, block)
	h0, h1, h2 := u64(h), u64(h >> 64), p.top + top + u64(carry)
	// r1 has its two low bits clear, so r1 * 2^128 is r1 / 4 * 5 modulo 2^130 - 5.
	s1 := p.r1 + p.r1 >> 2
	d0 := u128(h0) * u128(p.r0) + u128(h1) * u128(s1)
	d1 := u128(h0) * u128(p.r1) + u128(h1) * u128(p.r0) + u128(h2) * u128(s1) + d0 >> 64
	d2 := h2 * p.r0 + u64(d1 >> 64)
	// What is at 2^130 and above comes back five times at the bottom.
	p.h, carry = intrinsics.overflow_add(u128(u64(d0)) | d1 << 64, u128((d2 >> 2) * 5))
	p.top = d2 & 3 + u64(carry)
}

// Takes in `data`, filled up with zeroes to whole blocks.
poly_padded :: proc "contextless" (p: ^Poly, data: []u8) {
	data := data
	for len(data) >= 16 {
		poly_add(p, intrinsics.unaligned_load((^u128)(raw_data(data))), 1)
		data = data[16:]
	}
	if len(data) > 0 {
		block: [16]u8
		copy(block[:], data)
		poly_add(p, transmute(u128)block, 1)
	}
}

// The accumulator fully reduced, plus `s`, modulo 2^128.
poly_end :: proc "contextless" (p: ^Poly, s: u128) -> u128 {
	// It is 2^130 - 5 or more exactly if adding 5 reaches 2^130.
	g, carry := intrinsics.overflow_add(p.h, 5)
	over := -u128((p.top + u64(carry)) >> 2)
	return (p.h &~ over | g & over) + s
}

// [spec:rfc-8439#2.6]: block 0 of the key stream is the key of this one message, and `s` its second half.
poly_begin :: proc "contextless" (key: ^[8]u32, nonce: [12]u8) -> (p: Poly, s: u128) {
	stream := chacha_blocks(key, 0, nonce)
	once := intrinsics.unaligned_load((^[2]u128)(&stream))
	p = {
		r0 = u64(once[0]) & 0x0FFF_FFFC_0FFF_FFFF, // the clamp of section 2.5
		r1 = u64(once[0] >> 64) & 0x0FFF_FFFC_0FFF_FFFC,
	}
	return p, once[1]
}

// [spec:rfc-8439#2.8]
poly_tag :: proc "contextless" (key: ^[8]u32, nonce: [12]u8, extra, data: []u8) -> [16]u8 {
	defer secret.stack_wipe(STACK_BYTES)
	return tag(key, nonce, extra, data)

	tag :: #force_no_inline proc "contextless" (key: ^[8]u32, nonce: [12]u8, extra, data: []u8) -> [16]u8 {
		p, s := poly_begin(key, nonce)
		poly_padded(&p, extra)
		poly_padded(&p, data)
		poly_add(&p, u128(len(extra)) | u128(len(data)) << 64, 1)
		return transmute([16]u8)poly_end(&p, s)
	}
}

// Over the data alone, as SSH has it: neither lengths nor zeroes behind it. [spec:rfc-8439#2.5]
poly_tag_plain :: proc "contextless" (key: ^[8]u32, nonce: [12]u8, data: []u8) -> [16]u8 {
	defer secret.stack_wipe(STACK_BYTES)
	return tag(key, nonce, data)

	tag :: #force_no_inline proc "contextless" (key: ^[8]u32, nonce: [12]u8, data: []u8) -> [16]u8 {
		p, s := poly_begin(key, nonce)
		whole := len(data) &~ 15
		poly_padded(&p, data[:whole])
		if whole < len(data) {
			block: [16]u8
			block[copy(block[:], data[whole:])] = 1
			poly_add(&p, transmute(u128)block, 0)
		}
		return transmute([16]u8)poly_end(&p, s)
	}
}
