package charset

// Big5 as the web has it, with the characters that Hong Kong added: https://encoding.spec.whatwg.org/#big5. A character is one byte
// of ASCII or two bytes, which say its place in a table. `odin run meta/gen -- big5 <file>` makes that.

@(private="file", rodata)
DATA := #load("big5.bin") // the lowest 16 bits of each place, or 0, a bit for each that is 1 from U+20000 on, and the order

@(private="file")
PLACES :: 126 * 157

@(private="file")
HIGH_AT :: 2 * PLACES

@(private="file")
ORDER_AT :: HIGH_AT + (PLACES + 7) / 8 // the places that characters are written with, in the order of these

@(private="file")
ORDERED := (len(DATA) - ORDER_AT) / 2

// The character of a place, or 0
@(private="file")
code_at :: proc "contextless" (place: int) -> rune {
	is_high := DATA[HIGH_AT + place / 8] >> uint(place % 8) & 1
	return rune(DATA[2 * place]) | rune(DATA[2 * place + 1]) << 8 | rune(is_high) << 17
}

// https://encoding.spec.whatwg.org/#big5-decoder. A second byte of ASCII that does not fit is read again by itself.
@(private)
big5_read :: proc "contextless" (data: []u8) -> (c: rune, size: int, mark: rune) {
	if !is_begun(data[:1], .Big5) || len(data) < 2 {
		return 0xFFFD, 1, 0
	}
	switch second := int(data[1]); second {
	case 0x40 ..= 0x7E, 0xA1 ..= 0xFE:
		place := (int(data[0]) - 0x81) * 157 + second - (0x40 if second < 0x7F else 0x62)
		switch place { // Unicode has no single character for these
		case 1133: return 0xCA, 2, 0x304
		case 1135: return 0xCA, 2, 0x30C
		case 1164: return 0xEA, 2, 0x304
		case 1166: return 0xEA, 2, 0x30C
		}
		if c = code_at(place); c != 0 {
			return c, 2, 0
		}
	}
	return 0xFFFD, 1 if data[1] < 0x80 else 2, 0
}

// https://encoding.spec.whatwg.org/#big5-encoder, for what is not ASCII
@(private)
big5_put :: proc "contextless" (c: rune) -> (bytes: [4]u8, size: int) {
	low, high := 0, ORDERED
	for low < high {
		middle := (low + high) / 2
		at := ORDER_AT + 2 * middle
		place := int(DATA[at]) | int(DATA[at + 1]) << 8
		code := code_at(place)
		if code == c {
			second := place % 157
			return {0 = u8(place / 157 + 0x81), 1 = u8(second + (0x40 if second < 0x3F else 0x62))}, 2
		}
		if code < c {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return
}
