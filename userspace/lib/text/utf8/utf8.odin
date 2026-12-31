#+vet !unused-procedures
// UTF-8. [spec:rfc-3629#3] and [spec:rfc-3629#4]
package lib_utf8 // not utf8: meta/ also uses core:unicode/utf8, and package names must be unique

// Decodes the first character. `count` is 0 if there is none or it is not valid UTF-8; overlong forms are not.
decode_rune :: #force_no_inline proc "contextless" (bytes: []u8) -> (c: rune, count: int) {
	if len(bytes) == 0 {
		return
	}
	first := bytes[0]
	least := rune(0)
	switch {
	case first < 0x80:         return rune(first), 1
	case first & 0xE0 == 0xC0: c, count, least = rune(first & 0x1F), 2, 0x80
	case first & 0xF0 == 0xE0: c, count, least = rune(first & 0x0F), 3, 0x800
	case first & 0xF8 == 0xF0: c, count, least = rune(first & 0x07), 4, 0x10000
	}
	if count == 0 || count > len(bytes) {
		return 0, 0
	}
	for b in bytes[1:count] {
		if b & 0xC0 != 0x80 {
			return 0, 0
		}
		c = c << 6 | rune(b & 0x3F)
	}
	if c < least || c > 0x10FFFF || (c >= 0xD800 && c <= 0xDFFF) {
		return 0, 0
	}
	return
}

encode_rune :: proc "contextless" (c: rune) -> (bytes: [4]u8, count: int) {
	if c < 0x80 {
		return {0 = u8(c)}, 1
	}
	count = 2 if c < 0x800 else 3 if c < 0x10000 else 4
	for i in 0 ..< count {
		bytes[i] = 0x80 | u8(c >> uint(6 * (count - 1 - i))) & 0x3F
	}
	bytes[0] = u8(u32(0xF00) >> uint(count)) | u8(c >> uint(6 * (count - 1)))
	return
}
