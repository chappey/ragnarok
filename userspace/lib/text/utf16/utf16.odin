#+vet !unused-procedures
// UTF-16, as in the names on FAT and exFAT volumes. RFC 2781
package lib_utf16 // not utf16: package names must be unique, and core has one

// Decodes the first character. A lone surrogate, which names on disks can have, is returned as it is. RFC 2781, 2.2
decode_rune :: proc "contextless" (units: []u16) -> (c: rune, count: int) {
	if len(units) == 0 {
		return
	}
	c, count = rune(units[0]), 1
	if c >= 0xD800 && c < 0xDC00 && len(units) > 1 && units[1] >= 0xDC00 && units[1] <= 0xDFFF {
		c, count = 0x10000 + (c - 0xD800) << 10 + (rune(units[1]) - 0xDC00), 2
	}
	return
}

// Converts UTF-8 to UTF-16. Not ok if `into` is too small. RFC 2781, 2.1
encode_string :: proc "contextless" (into: []u16, text: string) -> (length: int, ok: bool) {
	for c in text {
		pair := [2]u16{u16(c), 0}
		count := 1
		if c >= 0x10000 {
			pair = {u16(0xD800 + (c - 0x10000) >> 10), u16(0xDC00 + (c - 0x10000) & 0x3FF)}
			count = 2
		}
		if length + count > len(into) {
			return length, false
		}
		length += copy(into[length:], pair[:count])
	}
	return length, true
}
