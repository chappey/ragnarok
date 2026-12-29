package gen

import "core:fmt"
import "core:slice"
import "core:strings"

FORMS :: "userspace/lib/text/unicode/forms.bin"

/*
What is there for changing whole texts: in unicode.bin characters that become several in another case, and in forms.bin what the
forms of https://www.unicode.org/reports/tr15/ need. A record begins with 21 bits for its character, and all are in the order of these.
*/
@(private)
case_longer_put :: proc(u: ^Unicode, out: ^[Section][dynamic]u8) {
	longer: [dynamic]Longer
	for line in lines_read(u, "SpecialCasing.txt") {
		if len(line) > 5 { // only in some places
			continue
		}
		for text, i in ([2]string{line[3], line[1]}) {
			if strings.contains(text, " ") {
				append(&longer, Longer{&out[.Upper_Longer if i == 0 else .Lower_Longer], code_read(line[0]), codes_read(text)})
			}
		}
	}

	longer_put(longer[:], &out[.Longer_Units])
}

// Makes forms.bin from UnicodeData.txt and DerivedNormalizationProps.txt of https://www.unicode.org/Public/18.0.0/ucd/. It is apart
// from unicode.bin as the two can be of different versions: the forms of a character never change once it is there.
forms_make :: proc(folder: string) {
	u := Unicode{folder = folder}
	forms: [Form][dynamic]u8
	forms_put(&u, &forms)
	fmt.printfln("From %s:", u.version)
	sections_write(FORMS, forms)
}

@(private="file")
forms_put :: proc(u: ^Unicode, forms: ^[Form][dynamic]u8) {
	longer: [dynamic]Longer
	pairs: [dynamic]Pair
	single: Run
	class: Run // `to` is the class
	for line in lines_read(u, "UnicodeData.txt") {
		c := code_read(line[0])
		if n := int_read(line[3]); n > 0 {
			run_add(&class, c, n, 0, 8, &forms[.Classes])
		}
		text := line[5]
		if text == "" {
			continue
		}
		is_compatible := text[0] == '<'
		if is_compatible {
			text = text[strings.index_byte(text, '>') + 2:]
		}
		to := codes_read(text)
		switch {
		case len(to) == 1:  run_add(&single, c, to[0], int(is_compatible), 32, &forms[.Singles])
		case is_compatible: append(&longer, Longer{&forms[.Longer], c, to})
		case:               append(&pairs, Pair{c = c, first = to[0], second = to[1]})
		}
	}
	run_put(class, &forms[.Classes])
	run_put(single, &forms[.Singles])
	pairs_of_two_put(u, pairs[:], forms)
	longer_put(longer[:], &forms[.Units])
}

@(private="file")
Longer :: struct {
	section: ^[dynamic]u8,
	c:       int,
	to:      []int,
}

@(private="file")
Pair :: struct {
	c, first, second: int,
	number:           int, // of the second in the list of all that there are
	is_only_split:    bool, // and never put together
}

@(private="file")
codes_read :: proc(text: string) -> []int {
	codes: [dynamic]int
	for part in strings.split(text, " ") {
		append(&codes, code_read(part))
	}
	return codes[:]
}

@(private="file")
int_read :: proc(text: string) -> (n: int) {
	for digit in text {
		n = n * 10 + int(digit - '0')
	}
	return
}

// Characters in a row
@(private="file")
Run :: struct {
	first, count: int,
	to:           int, // what the first becomes, and the next of it the second, or the class of all
	flag:         int,
	is_class:     bool,
}

@(private="file")
run_add :: proc(r: ^Run, c, to, flag, most: int, out: ^[dynamic]u8) {
	is_class := most == 8
	if r.count > 0 && r.count < most && c == r.first + r.count && flag == r.flag && to == r.to + (0 if is_class else r.count) {
		r.count += 1
		return
	}
	run_put(r^, out)
	r^ = {first = c, count = 1, to = to, flag = flag, is_class = is_class}
}

// Classes are 4 bytes: above the character are 3 bits for how many there are but one, and the class. The others are 6: 5 bits
// for how many there are but one, one for whether it only looks alike, and the character that it becomes.
@(private="file")
run_put :: proc(r: Run, out: ^[dynamic]u8) {
	switch {
	case r.count == 0:
	case r.is_class: number_put(out, r.first | (r.count - 1) << 21 | r.to << 24, 4)
	case:            number_put(out, r.first | (r.count - 1) << 21 | r.flag << 26 | r.to << 27, 6)
	}
}

/*
Characters that are the same as two others, in 6 bytes: above the character are 18 bits for how far the first one is, with a
sign, 7 for the number of the second one in Seconds, and one for whether they are never put together. Order has the numbers of
the pairs that are, by their second and then by their first character.
*/
@(private="file")
pairs_of_two_put :: proc(u: ^Unicode, pairs: []Pair, out: ^[Form][dynamic]u8) {
	only_split: map[int]bool
	for line in lines_read(u, "DerivedNormalizationProps.txt") {
		if line[1] == "Full_Composition_Exclusion" {
			first, last := range_read(line[0])
			for c in first ..= last {
				only_split[c] = true
			}
		}
	}
	seconds: [dynamic]int
	for p in pairs {
		if !slice.contains(seconds[:], p.second) {
			append(&seconds, p.second)
		}
	}
	slice.sort(seconds[:])
	for c in seconds {
		number_put(&out[.Seconds], c, 3)
	}
	order: [dynamic]int
	for &p, i in pairs {
		p.number, _ = slice.linear_search(seconds[:], p.second)
		p.is_only_split = only_split[p.c]
		far := p.first - p.c
		if p.number >= 1 << 7 || far < -(1 << 17) || far >= 1 << 17 {
			fail("no room for the parts of %X", p.c)
		}
		number_put(&out[.Pairs], p.c | (far & 0x3FFFF) << 21 | p.number << 39 | int(p.is_only_split) << 46, 6)
		if !p.is_only_split {
			append(&order, i)
		}
	}
	context.user_ptr = raw_data(pairs)
	slice.sort_by(order[:], proc(a, b: int) -> bool {
		pairs := ([^]Pair)(context.user_ptr)
		x, y := pairs[a], pairs[b]
		return x.first < y.first if x.second == y.second else x.second < y.second
	})
	for i in order {
		number_put(&out[.Order], i, 2)
	}
}

// Characters that become several, in 5 bytes: above the character are 14 bits for where these begin in the units, which are UTF-16,
// and 5 for how many units they have but one.
@(private="file")
longer_put :: proc(all: []Longer, pool_out: ^[dynamic]u8) {
	slice.sort_by(all, proc(a, b: Longer) -> bool { return a.c < b.c })
	texts := make([][]u16, len(all))
	by_length := make([]int, len(all))
	for l, i in all {
		by_length[i] = i
		units: [dynamic]u16
		for c in l.to {
			if c > 0xFFFF {
				append(&units, u16(0xD800 + (c - 0x10000) >> 10), u16(0xDC00 + c & 0x3FF))
			} else {
				append(&units, u16(c))
			}
		}
		texts[i] = units[:]
	}
	context.user_ptr = &texts
	slice.stable_sort_by(by_length, proc(a, b: int) -> bool {
		texts := (^[][]u16)(context.user_ptr)^
		return len(texts[a]) > len(texts[b])
	})
	pool: [dynamic]u16
	places := make([]int, len(all))
	for i in by_length { // the longest first, as the others may be in it
		text := texts[i]
		at := 0
		for at + len(text) <= len(pool) && !slice.equal(pool[at:at + len(text)], text) {
			at += 1
		}
		if at + len(text) > len(pool) {
			at = len(pool)
			append(&pool, ..text)
		}
		places[i] = at
	}
	for l, i in all {
		if places[i] >= 1 << 14 || len(texts[i]) > 32 {
			fail("no room for what %X becomes", l.c)
		}
		number_put(l.section, l.c | places[i] << 21 | (len(texts[i]) - 1) << 35, 5)
	}
	for unit in pool {
		number_put(pool_out, int(unit), 2)
	}
}
