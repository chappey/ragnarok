package tools

// Tools that take lines apart: cut and sort.

FIELD_RANGES_MOST :: 32 // our choice

cut :: proc "contextless" () {
	characters := g_values['c'] != ""
	list := g_values['c'] if characters else g_values['f']
	ranges: [FIELD_RANGES_MOST][2]int
	count := 0
	for list != "" {
		end := 0
		for end < len(list) && list[end] != ',' {
			end += 1
		}
		if count == len(ranges) {
			fail("too many fields")
		}
		ok: bool
		if ranges[count], ok = range_read(list[:end]); !ok {
			fail("not a field or a range like 2-4: ", list[:end])
		}
		count += 1
		list = list[min(end + 1, len(list)):]
	}
	if count == 0 {
		fail("needs -f 1,3-5 for fields or -c for characters")
	}
	mark := u8('\t')
	if d := g_values['d']; len(d) > 1 {
		fail("-d needs one character")
	} else if d != "" {
		mark = d[0]
	}
	wanted :: proc "contextless" (ranges: [][2]int, number: int) -> bool {
		for r in ranges {
			if number >= r[0] && number <= r[1] {
				return true
			}
		}
		return false
	}
	for file_next() {
		for {
			text, whole := line() or_break
			first := true
			at := 0
			if !characters && !g_flags['w'] { // POSIX.1-2024, cut: a line without the mark stays whole
				for at < len(text) && text[at] != mark {
					at += 1
				}
				if at == len(text) {
					put_line(text, whole)
					continue
				}
				at = 0
			}
			for number := 1; ; number += 1 {
				if g_flags['w'] {
					for at < len(text) && is_blank(text[at]) {
						at += 1
					}
				}
				if at > len(text) || (at == len(text) && (characters || g_flags['w'])) {
					break
				}
				start := at
				if characters {
					at += 1
					for at < len(text) && text[at] & 0xC0 == 0x80 {
						at += 1
					}
				} else {
					for at < len(text) && !(is_blank(text[at]) if g_flags['w'] else text[at] == mark) {
						at += 1
					}
				}
				if wanted(ranges[:count], number) {
					if !first && !characters {
						put([]u8{' ' if g_flags['w'] else mark})
					}
					put(text[start:at])
					first = false
				}
				at += 0 if characters else 1
			}
			put_line(nil, whole)
		}
	}
}

range_read :: proc "contextless" (text: string) -> (r: [2]int, ok: bool) {
	dash := 0
	for dash < len(text) && text[dash] != '-' {
		dash += 1
	}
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
	return order < 0 || (order == 0 && a.at < b.at) || (order == 0 && a.at == b.at && a.count < b.count)
}

compare :: proc "contextless" (a, b: Line) -> int {
	x, y := key(g_text[a.at:][:a.count]), key(g_text[b.at:][:b.count])
	return compare_numbers(x, y) if g_flags['n'] else compare_bytes(x, y)
}

key :: proc "contextless" (text: []u8) -> []u8 {
	at := 0
	for field := 1; g_key > 0; field += 1 {
		for at < len(text) && is_blank(text[at]) {
			at += 1
		}
		if field == g_key {
			break
		}
		for at < len(text) && !is_blank(text[at]) {
			at += 1
		}
		if at == len(text) {
			break
		}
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

// By the decimal number each begins with, however long that is; without one it is 0.
compare_numbers :: proc "contextless" (a, b: []u8) -> int {
	Number :: struct {
		negative:        bool,
		whole, fraction: []u8, // digits, without zeroes that mean nothing
	}
	parse :: proc "contextless" (text: []u8) -> (n: Number) {
		digits :: proc "contextless" (text: []u8, at: int) -> int {
			end := at
			for end < len(text) && text[end] >= '0' && text[end] <= '9' {
				end += 1
			}
			return end
		}
		at := 0
		for at < len(text) && is_blank(text[at]) {
			at += 1
		}
		if at < len(text) && text[at] == '-' {
			n.negative = true
			at += 1
		}
		end := digits(text, at)
		n.whole = text[at:end]
		if end < len(text) && text[end] == '.' {
			n.fraction = text[end + 1:digits(text, end + 1)]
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
	x, y := parse(a), parse(b)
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
