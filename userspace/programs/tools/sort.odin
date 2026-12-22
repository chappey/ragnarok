package tools

// Tools that take lines apart: cut and sort.

FIELD_RANGES_MOST :: 32 // our choice

cut :: proc "contextless" () {
	characters, blanks := g_values['c'] != "", g_flags['w']
	storage: [FIELD_RANGES_MOST][2]int
	ranges := ranges_read(g_values['c'] if characters else g_values['f'], storage[:])
	mark := u8('\t')
	if d := g_values['d']; len(d) > 1 {
		fail("-d needs one character")
	} else if d != "" {
		mark = d[0]
	}
	for file_next() {
		for {
			text, whole := line() or_break
			// POSIX.1-2024, cut: a line without the mark stays whole
			if !characters && !blanks && byte_find(string(text), 0, mark) == len(text) {
				put_line(text, whole)
				continue
			}
			first := true
			at := 0
			for number := 1; ; number += 1 {
				if blanks {
					at = blanks_end(text, at)
				}
				if at > len(text) || (at == len(text) && (characters || blanks)) {
					break
				}
				end: int
				switch {
				case characters: end = character_end(text, at)
				case blanks:     end = word_end(text, at)
				case:            end = byte_find(string(text), at, mark)
				}
				if in_ranges(ranges, number) {
					if !first && !characters {
						put([]u8{' ' if blanks else mark})
					}
					put(text[at:end])
					first = false
				}
				at = end if characters else end + 1
			}
			put_line(nil, whole)
		}
	}
}

in_ranges :: proc "contextless" (ranges: [][2]int, number: int) -> bool {
	for r in ranges {
		if number >= r[0] && number <= r[1] {
			return true
		}
	}
	return false
}

// The fields or characters that a list such as 1,3-5 names
ranges_read :: proc "contextless" (list: string, storage: [][2]int) -> [][2]int {
	count := 0
	for at := 0; at < len(list); {
		end := byte_find(list, at, ',')
		if count == len(storage) {
			fail("too many fields")
		}
		ok: bool
		if storage[count], ok = range_read(list[at:end]); !ok {
			fail("not a field or a range like 2-4: ", list[at:end])
		}
		count += 1
		at = end + 1
	}
	if count == 0 {
		fail("needs -f 1,3-5 for fields or -c for characters")
	}
	return storage[:count]
}

range_read :: proc "contextless" (text: string) -> (r: [2]int, ok: bool) {
	dash := byte_find(text, 0, '-')
	if dash == len(text) {
		r[0], ok = number_read(text)
		r[1] = r[0]
	} else {
		r = {1, max(int)}
		ok = text != "-"
		if ok && dash > 0 {
			r[0], ok = number_read(text[:dash])
		}
		if ok && dash + 1 < len(text) {
			r[1], ok = number_read(text[dash + 1:])
		}
	}
	return r, ok && r[0] > 0 && r[1] >= r[0]
}

Line :: struct {
	at, count: u32, // in the text
}

g_text: []u8
g_key: int // the field to sort by; 0: the whole line

/*
Holds all lines at once: the text from the start of the memory, and a list of its lines from the end.
A heap sort needs no more than that, and lines that are alike keep their order as their places decide.
*/
sort :: proc "contextless" () {
	if k := g_values['k']; k != "" {
		ok: bool
		if g_key, ok = number_read(k); !ok || g_key == 0 {
			fail("-k needs the number of a field, not ", k)
		}
	}
	g_text = g.work[REST_AT:]
	room := len(g_text) / size_of(Line)
	all := ([^]Line)(raw_data(g_text))
	used, count := 0, 0
	for file_next() {
		for {
			text, _ := line() or_break
			if used + len(text) > (room - count - 1) * size_of(Line) {
				fail("more than 7 MiB of lines, with 8 bytes for each")
			}
			count += 1
			all[room - count] = {u32(used), u32(len(text))}
			used += copy(g_text[used:], text)
		}
	}
	lines := all[room - count:room]
	for i := count / 2 - 1; i >= 0; i -= 1 {
		sink(lines, i)
	}
	for end := count - 1; end > 0; end -= 1 {
		lines[0], lines[end] = lines[end], lines[0]
		sink(lines[:end], 0)
	}
	for l, i in lines {
		if i > 0 && g_flags['u'] && compare(lines[i - 1], l) == 0 {
			continue
		}
		put_line(g_text[l.at:][:l.count])
	}
}

sink :: proc "contextless" (lines: []Line, from: int) {
	at := from
	for {
		child := at * 2 + 1
		if child >= len(lines) {
			return
		}
		if child + 1 < len(lines) && before(lines[child], lines[child + 1]) {
			child += 1
		}
		if !before(lines[at], lines[child]) {
			return
		}
		lines[at], lines[child] = lines[child], lines[at]
		at = child
	}
}

before :: proc "contextless" (a, b: Line) -> bool {
	order := compare(a, b)
	if g_flags['r'] {
		order = -order
	}
	if order == 0 {
		order = int(a.at) - int(b.at)
	}
	if order == 0 { // an empty line is at the place of the one behind it
		order = int(a.count) - int(b.count)
	}
	return order < 0
}

compare :: proc "contextless" (a, b: Line) -> int {
	x, y := key(g_text[a.at:][:a.count]), key(g_text[b.at:][:b.count])
	return compare_numbers(x, y) if g_flags['n'] else compare_bytes(x, y)
}

// The line from the field on that it is sorted by
key :: proc "contextless" (text: []u8) -> []u8 {
	if g_key == 0 {
		return text
	}
	at := blanks_end(text, 0)
	for field := 1; field < g_key && at < len(text); field += 1 {
		at = blanks_end(text, word_end(text, at))
	}
	return text[at:]
}

compare_bytes :: proc "contextless" (a, b: []u8) -> int {
	for i in 0 ..< min(len(a), len(b)) {
		if a[i] != b[i] {
			return -1 if a[i] < b[i] else 1
		}
	}
	return len(a) - len(b)
}

Number :: struct {
	negative:        bool,
	whole, fraction: []u8, // digits, without zeroes that mean nothing
}

// The decimal number that the text begins with, however long that is; without one it is 0.
number_split :: proc "contextless" (text: []u8) -> (n: Number) {
	at := blanks_end(text, 0)
	if at < len(text) && text[at] == '-' {
		n.negative = true
		at += 1
	}
	end := digits_end(string(text), at)
	n.whole = text[at:end]
	if end < len(text) && text[end] == '.' {
		n.fraction = text[end + 1:digits_end(string(text), end + 1)]
	}
	for len(n.whole) > 0 && n.whole[0] == '0' {
		n.whole = n.whole[1:]
	}
	for len(n.fraction) > 0 && n.fraction[len(n.fraction) - 1] == '0' {
		n.fraction = n.fraction[:len(n.fraction) - 1]
	}
	n.negative &&= len(n.whole) + len(n.fraction) > 0
	return
}

compare_numbers :: proc "contextless" (a, b: []u8) -> int {
	x, y := number_split(a), number_split(b)
	if x.negative != y.negative {
		return -1 if x.negative else 1
	}
	order := len(x.whole) - len(y.whole)
	if order == 0 {
		order = compare_bytes(x.whole, y.whole)
	}
	if order == 0 {
		order = compare_bytes(x.fraction, y.fraction)
	}
	return -order if x.negative else order
}
