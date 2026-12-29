package gen

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"

// Tables for the encodings of lib:encoding/charset that have two bytes for most characters

EUC_KR :: "userspace/lib/encoding/charset/euc_kr.bin"
BIG5 :: "userspace/lib/encoding/charset/big5.bin"
JAPANESE :: "userspace/lib/encoding/charset/japanese.bin"

/*
The character of each place, or 0, from an index of https://encoding.spec.whatwg.org/#indexes, whose lines are a pointer, a code
point and a comment, with tabs between them
*/
@(private="file")
index_read :: proc(path: string, places: int) -> []rune {
	codes := make([]rune, places)
	text := string(read_file(path))
	for line in strings.split_lines_iterator(&text) {
		if line == "" || line[0] == '#' {
			continue
		}
		fields := strings.split(line, "\t")
		if len(fields) < 2 {
			fail("no index has this line: %s", line)
		}
		place, is_place := strconv.parse_int(strings.trim_space(fields[0]), 10)
		code, is_code := strconv.parse_int(strings.trim_space(fields[1]))
		if !is_place || !is_code || place < 0 || place >= places || code < 0x80 || code > 0x10FFFF || codes[place] != 0 {
			fail("the index for this encoding cannot have this line: %s", line)
		}
		codes[place] = rune(code)
	}
	return codes
}

// Adds the places in the order of their characters, each in two bytes with the lowest first. None may have the same character.
@(private="file")
order_put :: proc(out: ^[dynamic]u8, codes: []rune, order: []u16) {
	codes := codes
	context.user_ptr = &codes
	slice.sort_by(order, proc(a, b: u16) -> bool {
		codes := (^[]rune)(context.user_ptr)^
		return codes[a] < codes[b]
	})
	for place, i in order[1:] {
		if codes[place] == codes[order[i]] {
			fail("U+%4X is there twice", codes[place])
		}
	}
	for place in order {
		number_put(out, int(place), 2)
	}
}

/*
Makes the table for EUC-KR from https://encoding.spec.whatwg.org/index-euc-kr.txt: the character of each place, or 0, in two
bytes with the lowest first, and then all places in the order of their characters. userspace/lib/encoding/charset/euc_kr.odin
reads it.
*/
euc_kr_make :: proc(path: string) {
	codes := index_read(path, 126 * 190)
	out: [dynamic]u8
	order: [dynamic]u16
	for code, place in codes {
		if code > 0xFFFF {
			fail("U+%X does not fit in two bytes", code)
		}
		number_put(&out, int(code), 2)
		if code != 0 {
			append(&order, u16(place))
		}
	}
	order_put(&out, codes, order[:])
	write_file(EUC_KR, out[:])
}

/*
Makes the table for Big5 from https://encoding.spec.whatwg.org/index-big5.txt: the lowest 16 bits of the character of each place,
or 0, then a bit for each place that is set if its character is from U+20000 on, and then the places that characters are written
with, in the order of these. userspace/lib/encoding/charset/big5.odin reads it.
*/
big5_make :: proc(path: string) {
	PLACES :: 126 * 157
	WRITTEN_FROM :: (0xA1 - 0x81) * 157 // those before are from Hong Kong, and are only read
	codes := index_read(path, PLACES)
	out: [dynamic]u8
	is_high: [(PLACES + 7) / 8]u8
	place_of: map[rune]u16
	for code, place in codes {
		if code >> 16 != 0 && code >> 16 != 2 || code != 0 && code & 0xFFFF == 0 {
			fail("there is no way to write U+%X in the table", code)
		}
		number_put(&out, int(code & 0xFFFF), 2)
		if code > 0xFFFF {
			is_high[place / 8] |= 1 << uint(place % 8)
		}
		if code == 0 || place < WRITTEN_FROM {
			continue
		}
		// Some are there twice: https://encoding.spec.whatwg.org/#index-big5-pointer
		switch code {
		case 0x2550, 0x255E, 0x2561, 0x256A, 0x5341, 0x5345: place_of[code] = u16(place)
		case:
			if code not_in place_of {
				place_of[code] = u16(place)
			}
		}
	}
	append(&out, ..is_high[:])
	order: [dynamic]u16
	for _, place in place_of {
		append(&order, place)
	}
	order_put(&out, codes, order[:])
	write_file(BIG5, out[:])
}

/*
Makes the tables for Shift_JIS and EUC-JP from https://encoding.spec.whatwg.org/index-jis0208.txt and index-jis0212.txt: the
character of each place of both, or 0, in two bytes, and then the first place of each character of JIS X 0208, in the order of
these. userspace/lib/encoding/charset/japanese.odin reads them.
*/
jis_make :: proc(folder: string) {
	codes := index_read(fmt.tprintf("%s/index-jis0208.txt", folder), 60 * 188)
	more := index_read(fmt.tprintf("%s/index-jis0212.txt", folder), 77 * 94)
	out: [dynamic]u8
	for table in ([2][]rune{codes, more}) {
		for code in table {
			if code > 0xFFFF {
				fail("U+%X does not fit in two bytes", code)
			}
			number_put(&out, int(code), 2)
		}
	}
	order: [dynamic]u16
	seen: map[rune]bool
	for code, place in codes {
		if code == 0 || code in seen {
			continue
		}
		if place >= 94 * 94 {
			fail("EUC-JP cannot write U+%X", code)
		}
		seen[code] = true
		append(&order, u16(place))
	}
	order_put(&out, codes, order[:])
	write_file(JAPANESE, out[:])
}
