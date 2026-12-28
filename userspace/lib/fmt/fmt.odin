#+vet !unused-procedures
// Formats and parses numbers, compares ASCII text, and converts UTF-8 and UTF-16. Nothing is allocated.
package lib_fmt // not fmt: meta/ also uses core:fmt, and package names must be unique

format_u64 :: proc "contextless" (buffer: ^[20]u8, value: u64) -> string {
	value, at := value, len(buffer)
	for {
		at -= 1
		buffer[at] = u8('0' + value % 10)
		value /= 10
		if value == 0 {
			return string(buffer[at:])
		}
	}
}

// Reads the decimal number at the start of a text, and returns how many digits it has. Overflow gives max(u64).
read_u64 :: proc "contextless" (text: string) -> (value: u64, digits: int) {
	for digits < len(text) && text[digits] >= '0' && text[digits] <= '9' {
		digit := u64(text[digits] - '0')
		value = value * 10 + digit if value <= (max(u64) - digit) / 10 else max(u64)
		digits += 1
	}
	return
}

// Parses a text that is only decimal digits. Overflow gives max(u64) and is ok, so callers check their own limit.
parse_u64 :: proc "contextless" (text: string) -> (value: u64, ok: bool) {
	digits: int
	value, digits = read_u64(text)
	return value, digits > 0 && digits == len(text)
}

// -- Parts of a text --

// Removes spaces and tabs from both ends.
trim :: proc "contextless" (text: string) -> string {
	first, end := 0, len(text)
	for first < end && (text[first] == ' ' || text[first] == '\t') {
		first += 1
	}
	for end > first && (text[end - 1] == ' ' || text[end - 1] == '\t') {
		end -= 1
	}
	return text[first:end]
}

// Removes spaces and control characters, line ends among them, from both ends.
trim_controls :: proc "contextless" (text: string) -> string {
	first, end := 0, len(text)
	for first < end && text[first] <= ' ' {
		first += 1
	}
	for end > first && text[end - 1] <= ' ' {
		end -= 1
	}
	return text[first:end]
}

// -- Kinds of bytes in ASCII --

is_digit :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9'
}

is_letter :: proc "contextless" (c: u8) -> bool {
	return c | 0x20 >= 'a' && c | 0x20 <= 'z'
}

// The white space of C's isspace: also \t, \n, \v, \f, and \r. Formats that define it differently have their own test.
is_space :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c >= '\t' && c <= '\r'
}

// -- Ignoring the case of ASCII letters --

lower :: proc "contextless" (c: u8) -> u8 {
	return c + 32 if c >= 'A' && c <= 'Z' else c
}

equal_fold :: proc "contextless" (a, b: string) -> bool {
	return len(a) == len(b) && find_fold(a, b) == 0
}

starts_fold :: proc "contextless" (text, start: string) -> bool {
	return len(text) >= len(start) && equal_fold(text[:len(start)], start)
}

ends_fold :: proc "contextless" (text, end: string) -> bool {
	return len(text) >= len(end) && equal_fold(text[len(text) - len(end):], end)
}

// Whether a sorts before b.
before_fold :: proc "contextless" (a, b: string) -> bool {
	for i in 0 ..< min(len(a), len(b)) {
		if lower(a[i]) != lower(b[i]) {
			return lower(a[i]) < lower(b[i])
		}
	}
	return len(a) < len(b)
}

// Natural order, for lists that people read: a2 sorts before a10. A / sorts first, which keeps a folder's paths together.
before_natural :: proc "contextless" (a, b: string) -> bool {
	i, j := 0, 0
	for i < len(a) && j < len(b) {
		if a[i] >= '0' && a[i] <= '9' && b[j] >= '0' && b[j] <= '9' {
			v, v_digits := read_u64(a[i:])
			w, w_digits := read_u64(b[j:])
			if v != w {
				return v < w
			}
			i += v_digits
			j += w_digits
			continue
		}
		p, q := lower(a[i]), lower(b[j])
		if p != q {
			return p == '/' || (q != '/' && p < q)
		}
		i += 1
		j += 1
	}
	return len(a) - i < len(b) - j
}

// The index of the first match, or -1
find_fold :: proc "contextless" (text, part: string) -> int {
	outer: for start in 0 ..= len(text) - len(part) {
		for i in 0 ..< len(part) {
			if lower(text[start + i]) != lower(part[i]) {
				continue outer
			}
		}
		return start
	}
	return -1
}

// -- UTF-8. RFC 3629, 3 and 4 --

// Decodes the first character. `count` is 0 if there is none or it is not valid UTF-8; overlong forms are not.
utf8_read :: #force_no_inline proc "contextless" (bytes: []u8) -> (c: rune, count: int) {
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

// Decodes the first character. A lone surrogate, which names on disks can have, is returned as it is. RFC 2781, 2.2
utf16_read :: proc "contextless" (units: []u16) -> (c: rune, count: int) {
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
utf16_put :: proc "contextless" (text: string, into: []u16) -> (length: int, ok: bool) {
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

utf8_put :: proc "contextless" (c: rune) -> (bytes: [4]u8, count: int) {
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
