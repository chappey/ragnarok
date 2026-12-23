package html

// From the bytes of a page to UTF-8. https://html.spec.whatwg.org/multipage/parsing.html#the-input-byte-stream

Charset :: enum u8 {
	Unknown,
	Utf8,
	Windows_1252,
}

// https://encoding.spec.whatwg.org/#names-and-labels. Of others the letters of ASCII are right, at least.
charset_find :: proc "contextless" (label: string) -> Charset {
	name := label
	for len(name) > 0 && (is_space(name[0]) || name[0] == '"' || name[0] == '\'') {
		name = name[1:]
	}
	end := 0
	for end < len(name) && !is_space(name[end]) && name[end] != ';' && name[end] != '"' && name[end] != '\'' {
		end += 1
	}
	name = name[:end]
	switch {
	case name == "": return .Unknown
	case same(name, "utf-8") || same(name, "utf8"): return .Utf8
	case len(name) >= 9 && same(name[:9], "iso-8859-") || same(name, "latin1") || same(name, "us-ascii") || same(name, "ascii") ||
	     (len(name) >= 8 && same(name[:8], "windows-")) || same(name, "cp1252"): return .Windows_1252
	}
	return .Utf8
}

// Looks for charset= in a value such as text/html; charset=utf-8.
// https://html.spec.whatwg.org/multipage/urls-and-fetching.html#extracting-character-encodings-from-meta-elements
charset_in :: proc "contextless" (value: string) -> Charset {
	NAME :: "charset"
	for i := 0; i + len(NAME) < len(value); i += 1 {
		if !same(value[i:][:len(NAME)], NAME) {
			continue
		}
		at := i + len(NAME)
		for at < len(value) && is_space(value[at]) {
			at += 1
		}
		if at < len(value) && value[at] == '=' {
			return charset_find(value[at + 1:])
		}
	}
	return .Unknown
}

// https://html.spec.whatwg.org/multipage/parsing.html#determining-the-character-encoding, where the first 1024 bytes
// are searched for a <meta>. Here any charset= in one of them counts, whatever stands around it.
@(private)
charset_guess :: proc "contextless" (data: []u8) -> Charset {
	start := string(data[:min(len(data), 1024)])
	for i := 0; i + 6 < len(start); i += 1 {
		if start[i] != '<' || !same(start[i + 1:][:4], "meta") {
			continue
		}
		end := i
		for end < len(start) && start[end] != '>' {
			end += 1
		}
		if found := charset_in(start[i:end]); found != .Unknown {
			return found
		}
	}
	// A page that says nothing is an old one, unless all in it is valid.
	return .Utf8 if is_utf8(data) else .Windows_1252
}

@(private)
is_utf8 :: proc "contextless" (data: []u8) -> bool {
	for at := 0; at < len(data); {
		_, size, ok := utf8_read(data[at:])
		if !ok {
			return len(data) - at < 4 // cut off in the middle of one
		}
		at += size
	}
	return true
}

// https://encoding.spec.whatwg.org/#utf-8-decoder. Of a bad one, `size` bytes stand for one U+FFFD.
@(private)
utf8_read :: proc "contextless" (data: []u8) -> (c: rune, size: int, ok: bool) {
	first := data[0]
	needed: int
	least, most := u8(0x80), u8(0xBF)
	switch first {
	case 0 ..= 0x7F: return rune(first), 1, true
	case 0xC2 ..= 0xDF: needed, c = 1, rune(first & 0x1F)
	case 0xE0 ..= 0xEF:
		needed, c = 2, rune(first & 0x0F)
		least = 0xA0 if first == 0xE0 else 0x80
		most = 0x9F if first == 0xED else 0xBF
	case 0xF0 ..= 0xF4:
		needed, c = 3, rune(first & 0x07)
		least = 0x90 if first == 0xF0 else 0x80
		most = 0x8F if first == 0xF4 else 0xBF
	case: return 0xFFFD, 1, false
	}
	for i in 1 ..= needed {
		if i >= len(data) || data[i] < least || data[i] > most {
			return 0xFFFD, i, false
		}
		c = c << 6 | rune(data[i] & 0x3F)
		least, most = 0x80, 0xBF
	}
	return c, needed + 1, true
}

// https://encoding.spec.whatwg.org/index-windows-1252.txt, from 0x80 to 0x9F, which is also the table of
// https://html.spec.whatwg.org/multipage/parsing.html#numeric-character-reference-end-state
@(private, rodata)
WINDOWS_1252 := [32]u16 {
	0x20AC, 0x81, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x8D, 0x017D, 0x8F,
	0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x9D, 0x017E, 0x0178,
}

// Puts a file into d.bytes as UTF-8, with \n at the end of each line.
// https://html.spec.whatwg.org/multipage/parsing.html#preprocessing-the-input-stream
@(private)
input_take :: proc "contextless" (d: ^Document, data: []u8, charset: Charset) {
	data := data
	kind := charset
	if len(data) >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF { // https://encoding.spec.whatwg.org/#bom-sniff
		data, kind = data[3:], .Utf8
	}
	if kind == .Unknown {
		kind = charset_guess(data)
	}
	for at := 0; at < len(data); {
		c := data[at]
		if c < 0x80 {
			at += 1
			if c == '\r' {
				if at < len(data) && data[at] == '\n' {
					continue
				}
				c = '\n'
			}
			if d.used == len(d.bytes) {
				d.cut = true
				return
			}
			d.bytes[d.used] = c
			d.used += 1
			continue
		}
		character, size := rune(c), 1
		if kind == .Windows_1252 {
			character = rune(WINDOWS_1252[c - 0x80]) if c < 0xA0 else rune(c)
		} else {
			character, size, _ = utf8_read(data[at:])
		}
		at += size
		rune_add(d, character)
	}
}

// Adds a character behind all others.
@(private)
rune_add :: proc "contextless" (d: ^Document, c: rune) {
	bytes: [4]u8
	size: int
	switch {
	case c < 0x80:    bytes[0], size = u8(c), 1
	case c < 0x800:   bytes[0], bytes[1], size = u8(0xC0 | c >> 6), u8(0x80 | c & 0x3F), 2
	case c < 0x10000: bytes[0], bytes[1], bytes[2], size = u8(0xE0 | c >> 12), u8(0x80 | c >> 6 & 0x3F), u8(0x80 | c & 0x3F), 3
	case:
		bytes = {u8(0xF0 | c >> 18), u8(0x80 | c >> 12 & 0x3F), u8(0x80 | c >> 6 & 0x3F), u8(0x80 | c & 0x3F)}
		size = 4
	}
	bytes_add(d, bytes[:size])
}

@(private)
bytes_add :: proc "contextless" (d: ^Document, bytes: []u8) {
	if d.used + len(bytes) > len(d.bytes) {
		d.cut = true
		return
	}
	d.used += copy(d.bytes[d.used:], bytes)
}
