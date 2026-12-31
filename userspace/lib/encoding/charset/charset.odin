#+vet !unused-procedures
/*
Converts between UTF-8, UTF-16, EUC-KR, Big5, Shift_JIS, EUC-JP, ISO-2022-JP, and the encodings with one byte per character, and
finds an encoding by its label or byte order mark. https://encoding.spec.whatwg.org/. Services 61.2
*/
// [doc:services/61#61]
package charset

import "lib:encoding/hex"
import "lib:strings"
import "lib:text/utf8"

// What the part of a text that was read or written so far means for the rest. Only ISO-2022-JP has such a thing. It begins as {}.
State :: struct {
	set:      Jis_Set,
	is_fresh: bool, // what was read last only went over to that, and to do so again right away is an error
}

// What `read` returns for bytes that only change the state
NOTHING :: rune(-1)

// https://encoding.spec.whatwg.org/#concept-encoding-get. Returns `other` for an unknown label;
// as UTF-8, at least its ASCII is right. Quotes around the label, and anything after a semicolon, are ignored.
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
				if strings.equal_fold(name, labels[from:i]) {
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

// Detects a byte order mark and returns its size, or 0. https://encoding.spec.whatwg.org/#bom-sniff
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

// https://encoding.spec.whatwg.org/#utf-8-decoder. If not ok, `size` bytes become one U+FFFD.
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

// Decodes the first character of `data`, which must not be empty. An invalid one is U+FFFD. `mark` is an accent that comes after
// it, or 0: Big5 has letters that are two characters in Unicode. Without a `state` the text begins here, and with one `c` can be
// NOTHING.
read :: proc "contextless" (data: []u8, encoding: Encoding, state: ^State = nil) -> (c: rune, size: int, mark: rune) {
	#partial switch encoding {
	case .Utf16_Le, .Utf16_Be:
		c, size = utf16_read(data, encoding == .Utf16_Be)
		return
	case .Utf8, .Unknown:
		c, size, _ = utf8_read(data)
		return
	case .Euc_Kr:
		if data[0] >= 0x80 {
			c, size = euc_kr_read(data)
			return
		}
		return rune(data[0]), 1, 0
	case .Big5:
		if data[0] >= 0x80 {
			return big5_read(data)
		}
		return rune(data[0]), 1, 0
	case .Shift_Jis:
		if data[0] >= 0x80 {
			c, size = shift_jis_read(data)
			return
		}
		return rune(data[0]), 1, 0
	case .Euc_Jp:
		if data[0] >= 0x80 {
			c, size = euc_jp_read(data)
			return
		}
		return rune(data[0]), 1, 0
	case .Iso_2022_Jp:
		start: State
		c, size = iso_2022_jp_read(data, state if state != nil else &start)
		return
	}
	return rune(data[0]) if data[0] < 0x80 else rune(g_tables[encoding][data[0] - 0x80]), 1, 0
}

// Whether these bytes, one or more, are only the beginning of a character, which can go on in the next part of a text. For the
// encodings that have two or three bytes for most.
is_begun :: proc "contextless" (data: []u8, encoding: Encoding, state := State{}) -> bool {
	first := data[0]
	#partial switch encoding {
	case .Euc_Kr, .Big5: return len(data) == 1 && first >= 0x81 && first <= 0xFE
	case .Shift_Jis:     return len(data) == 1 && (first >= 0x81 && first <= 0x9F || first >= 0xE0 && first <= 0xFC)
	case .Euc_Jp:
		if len(data) == 2 {
			return first == 0x8F && data[1] >= 0xA1 && data[1] <= 0xFE
		}
		return len(data) == 1 && (first == 0x8E || first == 0x8F || first >= 0xA1 && first <= 0xFE)
	case .Iso_2022_Jp:   return iso_2022_jp_is_begun(data, state.set)
	}
	return false
}

// Encodes a character. `size` is 0 if the encoding lacks it. Without a `state` it is the first of a text, and with one `end_put` has
// to come after the last.
put :: proc "contextless" (c: rune, encoding: Encoding, state: ^State = nil) -> (bytes: [8]u8, size: int) {
	if encoding == .Iso_2022_Jp {
		start: State
		return iso_2022_jp_put(c, state if state != nil else &start)
	}
	few: [4]u8
	few, size = free_put(c, encoding)
	copy(bytes[:], few[:])
	return
}

// Writes what has to stand at the end of a text, which is up to 3 bytes, and returns its size.
end_put :: proc "contextless" (into: []u8, state: ^State) -> int {
	return set_put(into, state, .Ascii)
}

// `put` for the encodings without a state. https://encoding.spec.whatwg.org/#single-byte-encoder
@(private="file")
free_put :: proc "contextless" (c: rune, encoding: Encoding) -> (bytes: [4]u8, size: int) {
	#partial switch encoding {
	case .Utf8, .Unknown: return utf8.encode_rune(c)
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
	#partial switch encoding {
	case .Euc_Kr:    return euc_kr_put(c)
	case .Big5:      return big5_put(c)
	case .Shift_Jis: return shift_jis_put(c)
	case .Euc_Jp:    return euc_jp_put(c)
	}
	if c != 0xFFFD { // in the tables it marks undefined bytes
		for other, i in g_tables[encoding] {
			if rune(other) == c {
				return {0 = u8(0x80 + i)}, 1
			}
		}
	}
	return
}

// The encoding of what a page in this one sends. https://encoding.spec.whatwg.org/#get-an-output-encoding
for_output :: proc "contextless" (encoding: Encoding) -> Encoding {
	return .Utf8 if encoding == .Unknown || encoding == .Utf16_Le || encoding == .Utf16_Be else encoding
}

// As `put`, but what the encoding lacks becomes a reference such as &#9731;, as forms and addresses have it. That begins at
// `reference`, which is `size` if there is none. https://encoding.spec.whatwg.org/#error-mode
put_html :: proc "contextless" (c: rune, encoding: Encoding, state: ^State) -> (bytes: [16]u8, size, reference: int) {
	plain, count := put(c, encoding, state)
	if count > 0 {
		size = copy(bytes[:], plain[:count])
		return bytes, size, size
	}
	c := c
	if state.set == .Kanji { // where ASCII would be something else
		size = set_put(bytes[:], state, .Ascii)
	}
	if c < 0x80 { // it must not be in the text in any form
		c = 0xFFFD
	}
	reference = size
	digits: [7]u8
	at := len(digits)
	for rest := u32(c); rest > 0 || at == len(digits); rest /= 10 {
		at -= 1
		digits[at] = '0' + u8(rest % 10)
	}
	size += copy(bytes[size:], "&#")
	size += copy(bytes[size:], digits[at:])
	size += copy(bytes[size:], ";")
	return bytes, size, reference
}

/*
An address as a page in this encoding means it: in its query, what is not ASCII stands for the bytes that the page would have for
it, and not for UTF-8 as anywhere else. The result can be `address` itself. Not ok if `into` is too small.
https://url.spec.whatwg.org/#query-state
*/
query_encode :: proc "contextless" (into: []u8, address: string, encoding: Encoding) -> (text: string, ok: bool) {
	to := for_output(encoding)
	if to == .Utf8 {
		return address, true
	}
	query, end, scheme := len(address), len(address), -1
	for c, i in transmute([]u8)address {
		if c == ':' && scheme < 0 && query == len(address) {
			scheme = i
		} else if c == '/' && scheme < 0 {
			scheme = 0
		} else if c == '?' && query == len(address) {
			query = i
		} else if c == '#' {
			end = i
			break
		}
	}
	is_plain := true
	for c in transmute([]u8)address[min(query, end):end] {
		is_plain &&= c < 0x80 && (to != .Iso_2022_Jp || c != 0x0E && c != 0x0F && c != 0x1B)
	}
	if is_plain {
		return address, true
	}
	if scheme > 0 { // all others have UTF-8 there
		name := strings.trim_controls(address[:scheme])
		if !strings.equal_fold(name, "http") && !strings.equal_fold(name, "https") && !strings.equal_fold(name, "ftp") && !strings.equal_fold(name, "file") {
			return address, true
		}
	}
	// What ASCII needs is left to who reads the address, but the bytes of other characters can look like the end of the query.
	is_special :: proc "contextless" (byte: u8) -> bool { // https://url.spec.whatwg.org/#special-query-percent-encode-set
		return byte <= ' ' || byte >= 0x7F || byte == '"' || byte == '#' || byte == '<' || byte == '>' || byte == '\''
	}
	byte_put :: proc "contextless" (into: []u8, byte: u8, is_coded: bool) -> int {
		code := hex.percent_encode(byte)
		return copy(into, code[:]) if is_coded else copy(into, string([]u8{byte}))
	}
	state: State
	count := copy(into, address[:query])
	for at := query; at < end; {
		c, size := utf8.decode_rune(transmute([]u8)address[at:end])
		at += max(size, 1)
		if size > 0 && (c == '\t' || c == '\n' || c == '\r') { // no address has these: https://url.spec.whatwg.org/#concept-basic-url-parser
			continue
		}
		bytes, wide, reference := put_html(c if size > 0 else 0xFFFD, to, &state)
		for byte, i in bytes[:wide] {
			is_itself := c < 0x80 && i == wide - 1
			is_coded := (!is_itself && is_special(byte)) if i < reference else (byte < '0' || byte > '9')
			count += byte_put(into[count:], byte, is_coded)
		}
		if len(into) - count < 3 * len(bytes) {
			return "", false
		}
	}
	last: [3]u8
	for byte in last[:end_put(last[:], &state)] {
		count += byte_put(into[count:], byte, is_special(byte))
	}
	if len(into) - count < len(address) - end {
		return "", false
	}
	return string(into[:count + copy(into[count:], address[end:])]), true
}

// Converts UTF-8 to another encoding. `wrong` is the index of the first character that is invalid, that the encoding
// lacks, or that no longer fits, or -1. UTF-16 can need twice as many bytes as the text has. A character that would be read as
// another one counts as lacking: those for Japanese write the yen sign as a backslash.
encode :: proc "contextless" (into: []u8, text: []u8, encoding: Encoding) -> (count, wrong: int) {
	state: State
	for at := 0; at < len(text); {
		c, size := utf8.decode_rune(text[at:])
		if size == 0 {
			return count, at
		}
		before := state
		bytes, wide := put(c, encoding, &state)
		if wide == 0 || count + wide > len(into) {
			return count, at
		}
		again, skip, _ := read(bytes[:wide], encoding, &before)
		if again == NOTHING {
			again, _, _ = read(bytes[skip:wide], encoding, &before)
		}
		if again != c {
			return count, at
		}
		count += copy(into[count:], bytes[:wide])
		at += size
	}
	end: [3]u8
	size := end_put(end[:], &state)
	if count + size > len(into) {
		return count, len(text)
	}
	return count + copy(into[count:], end[:size]), -1
}

// Whether `text`, in UTF-8, encodes to exactly `data`
is_same :: proc "contextless" (data, text: []u8, encoding: Encoding) -> bool {
	state: State
	done := 0
	for at := 0; at < len(text); {
		c, size := utf8.decode_rune(text[at:])
		if size == 0 {
			return false
		}
		bytes, wide := put(c, encoding, &state)
		if wide == 0 || done + wide > len(data) || string(data[done:][:wide]) != string(bytes[:wide]) {
			return false
		}
		done += wide
		at += size
	}
	end: [3]u8
	size := end_put(end[:], &state)
	return string(data[done:]) == string(end[:size])
}

// Converts to UTF-8, and every line end to \n unless `keeps_lines`. `cut` if `into` is too small.
decode :: proc "contextless" (into: []u8, data: []u8, encoding: Encoding, keeps_lines := false) -> (count: int, cut: bool) {
	has_ascii := encoding != .Utf16_Le && encoding != .Utf16_Be && encoding != .Iso_2022_Jp // bytes below 0x80 are always that
	state: State
	was_return := false
	for at := 0; at < len(data); {
		c, size, mark := rune(data[at]), 1, rune(0)
		if c >= 0x80 || !has_ascii {
			c, size, mark = read(data[at:], encoding, &state)
		}
		at += size
		if c == NOTHING {
			continue
		}
		if !keeps_lines {
			is_second := was_return && c == '\n'
			was_return = c == '\r'
			if is_second {
				continue
			}
			c = '\n' if was_return else c
		}
		if c < 0x80 {
			if count == len(into) {
				return count, true
			}
			into[count] = u8(c)
			count += 1
			continue
		}
		bytes, wide := utf8.encode_rune(c)
		if count + wide > len(into) {
			return count, true
		}
		count += copy(into[count:], bytes[:wide])
		if mark != 0 {
			bytes, wide = utf8.encode_rune(mark)
			if count + wide > len(into) {
				return count, true
			}
			count += copy(into[count:], bytes[:wide])
		}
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
