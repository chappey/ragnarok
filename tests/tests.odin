// What the pure libraries have to do, checked on the computer that builds them: `odin run meta -- test`. What is right
// comes from a specification, from another implementation, or from a rule that holds for any input, never from the
// library itself.
package tests

import "core:encoding/hex"
import "core:slice"

// From digits as a specification has them, blanks and all.
unhex :: proc(text: string) -> []u8 {
	digits := make([dynamic]u8, context.temp_allocator)
	for c in transmute([]u8)text {
		if c > ' ' {
			append(&digits, c)
		}
	}
	bytes, err := hex.decode(digits[:], context.temp_allocator)
	assert(err == nil, "not hexadecimal")
	return bytes
}

unhex_32 :: proc(text: string) -> (bytes: [32]u8) {
	copy(bytes[:], unhex(text))
	return
}

// The same numbers each time, so that what fails once fails again.
Dice :: struct {
	state: u64,
}

roll :: proc(d: ^Dice, below: int) -> int {
	if d.state == 0 {
		d.state = 0x9E37_79B9_7F4A_7C15
	}
	d.state ~= d.state << 13
	d.state ~= d.state >> 7
	d.state ~= d.state << 17
	return int(d.state >> 1) % below
}

roll_bytes :: proc(d: ^Dice, count: int) -> []u8 {
	bytes := make([]u8, count, context.temp_allocator)
	for &b in bytes {
		b = u8(roll(d, 256))
	}
	return bytes
}

// Changes a few bytes of something, as a bad disk or a bad person would.
damage :: proc(d: ^Dice, bytes: []u8) {
	for _ in 0 ..= roll(d, 4) {
		bytes[roll(d, len(bytes))] = u8(roll(d, 256))
	}
}

// One element of DER, as certificates and signatures have it. https://www.rfc-editor.org/rfc/rfc5280.html#section-4.1
der :: proc(tag: u8, parts: ..[]u8) -> []u8 {
	body := slice.concatenate(parts, context.temp_allocator)
	n := len(body)
	header := [][]u8{{tag, u8(n)}, {tag, 0x81, u8(n)}, {tag, 0x82, u8(n >> 8), u8(n)}}
	return slice.concatenate([][]u8{header[0 if n < 0x80 else 1 if n < 0x100 else 2], body}, context.temp_allocator)
}

der_text :: proc(tag: u8, text: string) -> []u8 {
	return der(tag, transmute([]u8)text)
}
