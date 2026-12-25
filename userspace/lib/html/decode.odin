package html

// From the bytes of a page to UTF-8. https://html.spec.whatwg.org/multipage/parsing.html#the-input-byte-stream

// https://encoding.spec.whatwg.org/#concept-encoding-get. Of others the letters of ASCII are right, at least.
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
	if name == "" {
		return .Unknown
	}
	for labels, charset in charset_labels {
		from := 0
		for i in 0 ..= len(labels) {
			if i == len(labels) || labels[i] == ' ' {
				if same(name, labels[from:i]) {
					return charset
				}
				from = i + 1
			}
		}
	}
	return .Windows_1252 if len(name) >= 9 && same(name[:9], "iso-8859-") else .Utf8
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
			return .Utf8 if found == .Utf16_Le || found == .Utf16_Be else found // it could be read as it is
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

// What the first bytes say, and how many those are. https://encoding.spec.whatwg.org/#bom-sniff
charset_marked :: proc "contextless" (data: []u8) -> (charset: Charset, size: int) {
	switch {
	case len(data) >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF: return .Utf8, 3
	case len(data) >= 2 && data[0] == 0xFE && data[1] == 0xFF: return .Utf16_Be, 2
	case len(data) >= 2 && data[0] == 0xFF && data[1] == 0xFE: return .Utf16_Le, 2
	}
	return
}

// Puts a file into d.bytes. https://html.spec.whatwg.org/multipage/parsing.html#preprocessing-the-input-stream
@(private)
input_take :: proc "contextless" (d: ^Document, data: []u8, charset: Charset) {
	kind, size := charset_marked(data)
	if size == 0 {
		kind = charset if charset != .Unknown else charset_guess(data)
	}
	d.charset = kind
	count: int
	count, d.cut = decode(d.bytes[d.used:], data[size:], kind)
	d.used += count
}

// Writes a text as UTF-8, with \n at the end of each line. `cut` if there is no room for all of it.
decode :: proc "contextless" (into: []u8, data: []u8, charset: Charset) -> (count: int, cut: bool) {
	for at := 0; at < len(data); {
		c := rune(data[at])
		size := 1
		#partial switch charset {
		case .Utf16_Le, .Utf16_Be: c, size = utf16_read(data[at:], charset == .Utf16_Be)
		case .Utf8, .Unknown:
			if c >= 0x80 {
				c, size, _ = utf8_read(data[at:])
			}
		case:
			if c >= 0x80 {
				c = rune(charset_tables[charset][c - 0x80])
			}
		}
		at += size
		if c == '\r' {
			step := 2 if charset == .Utf16_Le || charset == .Utf16_Be else 1
			if at + step <= len(data) && data[at if charset != .Utf16_Be else at + 1] == '\n' && (step == 1 || data[at + 1 if charset == .Utf16_Le else at] == 0) {
				continue
			}
			c = '\n'
		}
		if c < 0x80 {
			if count == len(into) {
				return count, true
			}
			into[count] = u8(c)
			count += 1
			continue
		}
		bytes, wide := utf8_make(c)
		if count + wide > len(into) {
			return count, true
		}
		count += copy(into[count:], bytes[:wide])
	}
	return
}

// https://encoding.spec.whatwg.org/#shared-utf-16-decoder
@(private)
utf16_read :: proc "contextless" (data: []u8, big: bool) -> (c: rune, size: int) {
	unit :: proc "contextless" (data: []u8, big: bool) -> rune {
		return rune(data[0]) << 8 | rune(data[1]) if big else rune(data[1]) << 8 | rune(data[0])
	}
	if len(data) < 2 {
		return 0xFFFD, len(data)
	}
	c = unit(data, big)
	if c < 0xD800 || c > 0xDFFF {
		return c, 2
	}
	if c < 0xDC00 && len(data) >= 4 {
		if low := unit(data[2:], big); low >= 0xDC00 && low <= 0xDFFF {
			return 0x10000 + (c - 0xD800) << 10 + (low - 0xDC00), 4
		}
	}
	return 0xFFFD, 2
}
// Adds a character behind all others.
@(private)
rune_add :: proc "contextless" (d: ^Document, c: rune) {
	bytes, size := utf8_make(c)
	bytes_add(d, bytes[:size])
}

@(private)
utf8_make :: proc "contextless" (c: rune) -> (bytes: [4]u8, size: int) {
	switch {
	case c < 0x80:    bytes[0], size = u8(c), 1
	case c < 0x800:   bytes[0], bytes[1], size = u8(0xC0 | c >> 6), u8(0x80 | c & 0x3F), 2
	case c < 0x10000: bytes[0], bytes[1], bytes[2], size = u8(0xE0 | c >> 12), u8(0x80 | c >> 6 & 0x3F), u8(0x80 | c & 0x3F), 3
	case:
		bytes = {u8(0xF0 | c >> 18), u8(0x80 | c >> 12 & 0x3F), u8(0x80 | c >> 6 & 0x3F), u8(0x80 | c & 0x3F)}
		size = 4
	}
	return
}
@(private)
bytes_add :: proc "contextless" (d: ^Document, bytes: []u8) {
	if d.used + len(bytes) > len(d.bytes) {
		d.cut = true
		return
	}
	d.used += copy(d.bytes[d.used:], bytes)
}
