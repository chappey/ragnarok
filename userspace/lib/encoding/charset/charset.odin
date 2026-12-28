#+vet !unused-procedures
/*
Texts that are not UTF-8: which encoding a label or the first bytes name, and their characters. Pure: it needs nothing
and keeps nothing. https://encoding.spec.whatwg.org/. Services 61.2
*/
package charset

import "lib:fmt"

// https://encoding.spec.whatwg.org/#concept-encoding-get. `other` is for a label that is not among ours: with UTF-8 the
// letters of ASCII are right, at least. What stands around it in a value, such as quotes and a semicolon, does not count.
encoding_find :: proc "contextless" (label: string, other := Encoding.Utf8) -> Encoding {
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
	for labels, encoding in g_labels {
		from := 0
		for i in 0 ..= len(labels) {
			if i == len(labels) || labels[i] == ' ' {
				if fmt.equal_fold(name, labels[from:i]) {
					return encoding
				}
				from = i + 1
			}
		}
	}
	return other
}

@(private)
is_space :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c >= '\t' && c <= '\r' && c != '\v'
}

// What the first bytes say, and how many those are. https://encoding.spec.whatwg.org/#bom-sniff
bom_read :: proc "contextless" (data: []u8) -> (encoding: Encoding, size: int) {
	switch {
	case len(data) >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF: return .Utf8, 3
	case len(data) >= 2 && data[0] == 0xFE && data[1] == 0xFF: return .Utf16_Be, 2
	case len(data) >= 2 && data[0] == 0xFF && data[1] == 0xFE: return .Utf16_Le, 2
	}
	return
}

// With `may_be_cut` the last character may lack its last bytes, as in the first part of a file.
is_utf8 :: proc "contextless" (data: []u8, may_be_cut := false) -> bool {
	for at := 0; at < len(data); {
		_, size, ok := utf8_read(data[at:])
		if !ok {
			return may_be_cut && size == len(data) - at && data[at] >= 0xC2 && data[at] <= 0xF4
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

// The first character of a text that is not empty, and its bytes. What is none is U+FFFD.
read :: proc "contextless" (data: []u8, encoding: Encoding) -> (c: rune, size: int) {
	#partial switch encoding {
	case .Utf16_Le, .Utf16_Be: return utf16_read(data, encoding == .Utf16_Be)
	case .Utf8, .Unknown:
		c, size, _ = utf8_read(data)
		return
	}
	return rune(data[0]) if data[0] < 0x80 else rune(g_tables[encoding][data[0] - 0x80]), 1
}

// A character in an encoding. `size` is 0 if that has no place for it. https://encoding.spec.whatwg.org/#single-byte-encoder
put :: proc "contextless" (c: rune, encoding: Encoding) -> (bytes: [4]u8, size: int) {
	#partial switch encoding {
	case .Utf8, .Unknown: return fmt.utf8_put(c)
	case .Utf16_Le, .Utf16_Be:
		units: [2]u16
		count := 1
		if units[0] = u16(c); c >= 0x10000 {
			units, count = {u16(0xD800 + (c - 0x10000) >> 10), u16(0xDC00 + (c - 0x10000) & 0x3FF)}, 2
		}
		for unit, i in units[:count] {
			low, high := u8(unit), u8(unit >> 8)
			bytes[2 * i], bytes[2 * i + 1] = high if encoding == .Utf16_Be else low, low if encoding == .Utf16_Be else high
		}
		return bytes, 2 * count
	}
	if c < 0x80 {
		return {0 = u8(c)}, 1
	}
	if c != 0xFFFD { // it stands for the bytes that mean nothing
		for other, i in g_tables[encoding] {
			if rune(other) == c {
				return {0 = u8(0x80 + i)}, 1
			}
		}
	}
	return
}

// Writes UTF-8 in another encoding. `wrong` is where the first character is that it has no place for, or that is none, or
// -1; then nothing in `into` counts. It may need twice as many bytes as the text has.
encode :: proc "contextless" (into: []u8, text: []u8, encoding: Encoding) -> (count, wrong: int) {
	for at := 0; at < len(text); {
		c, size := fmt.utf8_read(text[at:])
		if size == 0 {
			return count, at
		}
		bytes, wide := put(c, encoding)
		if wide == 0 || count + wide > len(into) {
			return count, at
		}
		count += copy(into[count:], bytes[:wide])
		at += size
	}
	return count, -1
}

// Whether a text in UTF-8, written in an encoding, is these bytes and no others.
is_same :: proc "contextless" (data, text: []u8, encoding: Encoding) -> bool {
	done := 0
	for at := 0; at < len(text); {
		c, size := fmt.utf8_read(text[at:])
		if size == 0 {
			return false
		}
		bytes, wide := put(c, encoding)
		if wide == 0 || done + wide > len(data) || string(data[done:][:wide]) != string(bytes[:wide]) {
			return false
		}
		done += wide
		at += size
	}
	return done == len(data)
}

// Writes a text as UTF-8, with \n at the end of each line unless it keeps them. `cut` if there is no room for all of it.
decode :: proc "contextless" (into: []u8, data: []u8, encoding: Encoding, keeps_lines := false) -> (count: int, cut: bool) {
	step := 2 if encoding == .Utf16_Le || encoding == .Utf16_Be else 1
	for at := 0; at < len(data); {
		c, size := rune(data[at]), 1
		if c >= 0x80 || step == 2 {
			c, size = read(data[at:], encoding)
		}
		at += size
		if c == '\r' && !keeps_lines {
			if at + step <= len(data) {
				if after, _ := read(data[at:], encoding); after == '\n' {
					continue
				}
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
		bytes, wide := fmt.utf8_put(c)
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
