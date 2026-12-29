package charset

// EUC-KR as the web has it, with all that Windows-949 added: https://encoding.spec.whatwg.org/#euc-kr. A character is one byte of
// ASCII or two bytes, which say its place in a table. `odin run meta/gen -- euc-kr <file>` makes that.

@(private="file", rodata)
DATA := #load("euc_kr.bin") // the character of each place, or 0, and then the places in the order of their characters

@(private="file")
PLACES :: 126 * 190

@(private="file")
ORDERED := len(DATA) / 2 - PLACES

@(private="file")
unit_at :: #force_inline proc "contextless" (at: int) -> int {
	return int(DATA[2 * at]) | int(DATA[2 * at + 1]) << 8
}

// https://encoding.spec.whatwg.org/#euc-kr-decoder. A second byte of ASCII that does not fit is read again by itself.
@(private)
euc_kr_read :: proc "contextless" (data: []u8) -> (c: rune, size: int) {
	if !is_begun(data[:1], .Euc_Kr) || len(data) < 2 {
		return 0xFFFD, 1
	}
	if data[1] >= 0x41 && data[1] <= 0xFE {
		if unit := unit_at((int(data[0]) - 0x81) * 190 + int(data[1]) - 0x41); unit != 0 {
			return rune(unit), 2
		}
	}
	return 0xFFFD, 1 if data[1] < 0x80 else 2
}

// https://encoding.spec.whatwg.org/#euc-kr-encoder, for what is not ASCII
@(private)
euc_kr_put :: proc "contextless" (c: rune) -> (bytes: [4]u8, size: int) {
	low, high := 0, ORDERED
	for low < high {
		middle := (low + high) / 2
		place := unit_at(PLACES + middle)
		unit := rune(unit_at(place))
		if unit == c {
			return {0 = u8(place / 190 + 0x81), 1 = u8(place % 190 + 0x41)}, 2
		}
		if unit < c {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return
}
