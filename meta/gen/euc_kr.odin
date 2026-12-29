package gen

import "core:slice"
import "core:strconv"
import "core:strings"

EUC_KR :: "userspace/lib/encoding/charset/euc_kr.bin"

/*
Makes the table for EUC-KR from https://encoding.spec.whatwg.org/index-euc-kr.txt, whose lines are a pointer, a code point and
a comment, with tabs between them. First comes the character of each pointer, or 0, and then all pointers in the order of their
characters, each in two bytes with the lowest first. userspace/lib/encoding/charset/euc_kr.odin reads it.
*/
euc_kr_make :: proc(path: string) {
	PLACES :: 126 * 190
	units: [PLACES]u16
	order: [dynamic]u16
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
		if !is_place || !is_code || place >= PLACES || code < 0x80 || code > 0xFFFF || units[place] != 0 {
			fail("no index for EUC-KR has this line: %s", line)
		}
		units[place] = u16(code)
		append(&order, u16(place))
	}
	context.user_ptr = &units
	slice.sort_by(order[:], proc(a, b: u16) -> bool {
		units := (^[PLACES]u16)(context.user_ptr)
		return units[a] < units[b]
	})
	for place, i in order[1:] {
		if units[place] == units[order[i]] {
			fail("U+%4X is there twice", units[place])
		}
	}
	out: [dynamic]u8
	for unit in units {
		number_put(&out, int(unit), 2)
	}
	for place in order {
		number_put(&out, int(place), 2)
	}
	write_file(EUC_KR, out[:])
}
