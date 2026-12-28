#+vet !unused-procedures
// Numbers, letters and characters, from text and to text. Nothing is allocated.
package lib_fmt // core:fmt is in meta/ too, and no two packages can have one name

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

// The number that a text begins with, and how many digits it has. One that is too large is the largest.
read_u64 :: proc "contextless" (text: string) -> (value: u64, digits: int) {
	for digits < len(text) && text[digits] >= '0' && text[digits] <= '9' {
		digit := u64(text[digits] - '0')
		value = value * 10 + digit if value <= (max(u64) - digit) / 10 else max(u64)
		digits += 1
	}
	return
}

// A text that is a number and nothing else
parse_u64 :: proc "contextless" (text: string) -> (value: u64, ok: bool) {
	digits: int
	value, digits = read_u64(text)
	return value, digits > 0 && digits == len(text)
}

// -- Parts of a text --

// Without the spaces and tabs around it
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

// Without the spaces, ends of lines and other control characters around it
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

// Space, tab, line feed, vertical tab, form feed, and carriage return, as in C. Formats that differ have their own.
is_space :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c >= '\t' && c <= '\r'
}

// -- Without regard to case, of ASCII letters only --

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

// The order for lists of names, without regard to the case of ASCII letters.
before_fold :: proc "contextless" (a, b: string) -> bool {
	for i in 0 ..< min(len(a), len(b)) {
		if lower(a[i]) != lower(b[i]) {
			return lower(a[i]) < lower(b[i])
		}
	}
	return len(a) < len(b)
}

// The order of names for people: without regard to case, and with 2 in front of 10. Of paths, a folder stays together.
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
// Where the part first is in the text, or -1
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

// The first character of some bytes. `count` is 0 if there is none, or it is not in the one form that UTF-8
// has for it.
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

// The first character of some UTF-16, as names on disks have it. Half of a pair comes out as it is. RFC 2781, 2.2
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

// UTF-8 as UTF-16. False if there is no room for all of it. RFC 2781, 2.1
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
