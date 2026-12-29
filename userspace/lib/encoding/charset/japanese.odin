package charset

// Shift_JIS and EUC-JP as the web has them: https://encoding.spec.whatwg.org/#legacy-multi-byte-japanese-encodings. Both write the
// characters of JIS X 0208 in two bytes, which say the place in one table. EUC-JP has those of JIS X 0212 too, in three bytes, but
// they are only read. `odin run meta/gen -- jis <folder>` makes the tables.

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
