package charset

// Shift_JIS, EUC-JP and ISO-2022-JP as the web has them: https://encoding.spec.whatwg.org/#legacy-multi-byte-japanese-encodings. All
// write the characters of JIS X 0208 in two bytes, which say the place in one table. EUC-JP has those of JIS X 0212 too, in three
// bytes, but they are only read. `odin run meta/gen -- jis <folder>` makes the tables.

// The character of each place of JIS X 0208, or 0, those of JIS X 0212, and the first place of each character of the former, in the
// order of the characters
@(private="file", rodata)
DATA := #load("japanese.bin")

@(private="file")
PLACES :: 60 * 188 // as many as Shift_JIS can say. EUC-JP has only the first 94 * 94.

@(private="file")
PLACES_0212 :: 77 * 94

@(private="file")
ORDER_AT :: PLACES + PLACES_0212

@(private="file")
ORDERED := len(DATA) / 2 - ORDER_AT

// Shift_JIS has these places for what users make themselves, which is U+E000 and what follows
@(private="file")
OWN_FROM :: 8836

@(private="file")
OWN_TO :: 10715

// Characters of NEC that are there again at the end, as IBM has them. Shift_JIS writes them as that.
@(private="file")
NEC_FROM :: 8272

@(private="file")
NEC_TO :: 8835

@(private="file")
unit_at :: #force_inline proc "contextless" (at: int) -> int {
	return int(DATA[2 * at]) | int(DATA[2 * at + 1]) << 8
}

// https://encoding.spec.whatwg.org/#shift_jis-decoder, for what is not ASCII. A second byte of ASCII that does not fit is read
// again by itself.
@(private)
shift_jis_read :: proc "contextless" (data: []u8) -> (c: rune, size: int) {
	first := int(data[0])
	switch first {
	case 0x80:          return 0x80, 1
	case 0xA1 ..= 0xDF: return rune(0xFF61 + first - 0xA1), 1
	}
	if !is_begun(data[:1], .Shift_Jis) || len(data) < 2 {
		return 0xFFFD, 1
	}
	switch second := int(data[1]); second {
	case 0x40 ..= 0x7E, 0x80 ..= 0xFC:
		place := (first - (0x81 if first < 0xA0 else 0xC1)) * 188 + second - (0x40 if second < 0x7F else 0x41)
		if place >= OWN_FROM && place <= OWN_TO {
			return rune(0xE000 + place - OWN_FROM), 2
		}
		if unit := unit_at(place); unit != 0 {
			return rune(unit), 2
		}
	}
	return 0xFFFD, 1 if data[1] < 0x80 else 2
}

// https://encoding.spec.whatwg.org/#euc-jp-decoder, for what is not ASCII. A byte of ASCII that does not fit is read again by itself.
@(private)
euc_jp_read :: proc "contextless" (data: []u8) -> (c: rune, size: int) {
	size = 1
	for size < len(data) && is_begun(data[:size], .Euc_Jp) {
		size += 1
	}
	if is_begun(data[:size], .Euc_Jp) { // the text ends in it
		return 0xFFFD, size
	}
	last := int(data[size - 1])
	if size > 1 && last >= 0xA1 && last <= 0xFE {
		lead := int(data[size - 2])
		if lead == 0x8E {
			return rune(0xFF61 + last - 0xA1) if last <= 0xDF else 0xFFFD, size
		}
		place := (lead - 0xA1) * 94 + last - 0xA1
		unit := 0
		if size == 2 {
			unit = unit_at(place)
		} else if place < PLACES_0212 {
			unit = unit_at(PLACES + place)
		}
		if unit != 0 {
			return rune(unit), size
		}
	}
	return 0xFFFD, size - 1 if last < 0x80 else size
}

// The first place of a character in JIS X 0208, or -1
@(private="file")
place_find :: proc "contextless" (c: rune) -> int {
	low, high := 0, ORDERED
	for low < high {
		middle := (low + high) / 2
		place := unit_at(ORDER_AT + middle)
		unit := rune(unit_at(place))
		if unit == c {
			return place
		}
		if unit < c {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return -1
}

// https://encoding.spec.whatwg.org/#shift_jis-encoder, for what is not ASCII
@(private)
shift_jis_put :: proc "contextless" (c: rune) -> (bytes: [4]u8, size: int) {
	switch c {
	case 0x80:              return {0 = 0x80}, 1
	case 0xA5:              return {0 = 0x5C}, 1
	case 0x203E:            return {0 = 0x7E}, 1
	case 0xFF61 ..= 0xFF9F: return {0 = u8(c - 0xFF61 + 0xA1)}, 1
	}
	place := place_find(0xFF0D if c == 0x2212 else c)
	if place >= NEC_FROM && place <= NEC_TO {
		place = -1
		for other in OWN_TO + 1 ..< PLACES {
			if rune(unit_at(other)) == c {
				place = other
				break
			}
		}
	}
	if place < 0 {
		return
	}
	first, second := place / 188, place % 188
	return {0 = u8(first + (0x81 if first < 0x1F else 0xC1)), 1 = u8(second + (0x40 if second < 0x3F else 0x41))}, 2
}

// https://encoding.spec.whatwg.org/#euc-jp-encoder, for what is not ASCII
@(private)
euc_jp_put :: proc "contextless" (c: rune) -> (bytes: [4]u8, size: int) {
	switch c {
	case 0xA5:              return {0 = 0x5C}, 1
	case 0x203E:            return {0 = 0x7E}, 1
	case 0xFF61 ..= 0xFF9F: return {0 = 0x8E, 1 = u8(c - 0xFF61 + 0xA1)}, 2
	}
	place := place_find(0xFF0D if c == 0x2212 else c)
	if place < 0 {
		return
	}
	return {0 = u8(place / 94 + 0xA1), 1 = u8(place % 94 + 0xA1)}, 2
}

// -- ISO-2022-JP --

// What its bytes stand for, all of which are below 0x80. An escape and two more bytes go over to another of these.
@(private)
Jis_Set :: enum u8 {
	Ascii,
	Roman, // ASCII, but with a yen sign and an overline
	Katakana, // of half the width, which are only read
	Kanji, // JIS X 0208, in two bytes
}

@(private="file")
ESCAPE :: 0x1B

@(private="file", rodata)
ESCAPES := [Jis_Set]string{.Ascii = "\e(B", .Roman = "\e(J", .Katakana = "\e(I", .Kanji = "\e$B"}

// What is written for U+FF61 to U+FF9F: https://encoding.spec.whatwg.org/index-iso-2022-jp-katakana.txt
@(private="file", rodata)
KATAKANA := [63]u16 {
	0x3002, 0x300C, 0x300D, 0x3001, 0x30FB, 0x30F2, 0x30A1, 0x30A3, 0x30A5, 0x30A7, 0x30A9, 0x30E3, 0x30E5, 0x30E7, 0x30C3, 0x30FC,
	0x30A2, 0x30A4, 0x30A6, 0x30A8, 0x30AA, 0x30AB, 0x30AD, 0x30AF, 0x30B1, 0x30B3, 0x30B5, 0x30B7, 0x30B9, 0x30BB, 0x30BD, 0x30BF,
	0x30C1, 0x30C4, 0x30C6, 0x30C8, 0x30CA, 0x30CB, 0x30CC, 0x30CD, 0x30CE, 0x30CF, 0x30D2, 0x30D5, 0x30D8, 0x30DB, 0x30DE, 0x30DF,
	0x30E0, 0x30E1, 0x30E2, 0x30E4, 0x30E6, 0x30E8, 0x30E9, 0x30EA, 0x30EB, 0x30EC, 0x30ED, 0x30EF, 0x30F3, 0x309B, 0x309C,
}

// Whether a byte is one of the two of a character of JIS X 0208
@(private="file")
is_half :: #force_inline proc "contextless" (byte: u8) -> bool {
	return byte >= 0x21 && byte <= 0x7E
}

@(private)
iso_2022_jp_is_begun :: proc "contextless" (data: []u8, set: Jis_Set) -> bool {
	if data[0] == ESCAPE {
		return len(data) == 1 || len(data) == 2 && (data[1] == '$' || data[1] == '(')
	}
	return len(data) == 1 && set == .Kanji && is_half(data[0])
}

// https://encoding.spec.whatwg.org/#iso-2022-jp-decoder. After an escape that means nothing, what follows it is read by itself.
@(private)
iso_2022_jp_read :: proc "contextless" (data: []u8, state: ^State) -> (c: rune, size: int) {
	was_fresh := state.is_fresh
	state.is_fresh = false
	first := data[0]
	if first == ESCAPE {
		if len(data) >= 3 {
			set: Jis_Set
			switch string(data[1:3]) {
			case "(B":       set = .Ascii
			case "(J":       set = .Roman
			case "(I":       set = .Katakana
			case "$@", "$B": set = .Kanji
			case:            return 0xFFFD, 1
			}
			state.set, state.is_fresh = set, true
			return 0xFFFD if was_fresh else NOTHING, 3
		}
		return 0xFFFD, 1
	}
	switch state.set {
	case .Ascii, .Roman:
		switch {
		case first >= 0x80 || first == 0x0E || first == 0x0F:
		case state.set == .Roman && first == '\\': return 0xA5, 1
		case state.set == .Roman && first == '~':  return 0x203E, 1
		case:                                      return rune(first), 1
		}
	case .Katakana:
		if first >= 0x21 && first <= 0x5F {
			return 0xFF61 + rune(first - 0x21), 1
		}
	case .Kanji:
		if !is_half(first) || len(data) < 2 || data[1] == ESCAPE {
			return 0xFFFD, 1
		}
		if is_half(data[1]) {
			if unit := unit_at(int(first - 0x21) * 94 + int(data[1] - 0x21)); unit != 0 {
				return rune(unit), 2
			}
		}
		return 0xFFFD, 2
	}
	return 0xFFFD, 1
}

// The escape for what comes next, or nothing if it is not needed. Returns its size.
@(private)
set_put :: proc "contextless" (into: []u8, state: ^State, set: Jis_Set) -> int {
	if state.set == set {
		return 0
	}
	state.set = set
	return copy(into, ESCAPES[set])
}

// https://encoding.spec.whatwg.org/#iso-2022-jp-encoder. It has no place for the bytes that go over to another set.
@(private)
iso_2022_jp_put :: proc "contextless" (c: rune, state: ^State) -> (bytes: [8]u8, size: int) {
	switch c {
	case 0x0E, 0x0F, ESCAPE:
		return
	case 0 ..< 0x80:
		size = set_put(bytes[:], state, .Roman if state.set == .Roman && c != '\\' && c != '~' else .Ascii)
		bytes[size] = u8(c)
		return bytes, size + 1
	case 0xA5, 0x203E:
		size = set_put(bytes[:], state, .Roman)
		bytes[size] = '\\' if c == 0xA5 else '~'
		return bytes, size + 1
	}
	c := c
	switch c {
	case 0x2212:            c = 0xFF0D
	case 0xFF61 ..= 0xFF9F: c = rune(KATAKANA[c - 0xFF61])
	}
	place := place_find(c)
	if place < 0 {
		return
	}
	size = set_put(bytes[:], state, .Kanji)
	bytes[size], bytes[size + 1] = u8(place / 94 + 0x21), u8(place % 94 + 0x21)
	return bytes, size + 2
}
