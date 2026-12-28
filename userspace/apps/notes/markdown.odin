package notes

import "lib:fmt"

/*
A note as it is meant to look: what becomes of each of its bytes, and the rows that those make. Nothing is copied, so
every place on the sheet is one in the text. Code, emphasis, links and rules are those of CommonMark 0.31.2 (6.1 to
6.5, 4.1), what is struck through is GitHub's (GFM 0.29, 6.5), links between notes and tags are written as in Obsidian.
As in text.odin each line is looked at alone, and stays one: a line break in the file is one on the sheet.
*/

RUNS_MOST  :: 64 // our choice: * _ and ~ of a line that are still open. The rest are only signs
LINKS_MOST :: 4096 // our choice: of a note. The rest are only text
SCAN_MOST  :: 8 << 20 // our choice: bytes looked at to find the ends of links and code, so no text can hold us up
TAG_BYTES  :: 48 // our choice: longer ones are none

// What becomes of a byte
Look :: enum u8 {
	Hidden, // it is only a sign
	Strong,
	Emphasis,
	Code,
	Struck,
	Link,
	Tag,
}

Looks :: bit_set[Look; u8]

Link_Kind :: enum u8 {
	Note, // [[so]]: the name of a note, and maybe a heading in it
	Address, // [so](there)
}

// By places in the text
Link :: struct {
	from, to:           u32, // what is shown
	target, target_end: u32,
	kind:               Link_Kind,
}

// How a row looks. The height is up to the window.
Shape :: enum u8 {
	Text,
	Title, // a heading of the first level
	Heading, // and of the second one
	Gap, // an empty line
	Rule, // a line across
	Code,
}

Sheet_Row :: struct {
	start, end: u32,
	line:       u32,
	shape:      Shape,
	is_first:   bool, // of its line, so it has the mark
}

// Every row has a byte of its own, as in Page.
Sheet :: struct {
	looks:      [NOTE_BYTES]Looks,
	rows:       []Sheet_Row, // see table_fit
	row_count:  int,
	links:      [LINKS_MOST]Link, // in the order of the text
	link_count: int,
	scan_left:  int,
}

@(private = "file")
Run :: struct {
	at, count, length: int, // what is left of it, and what it was
	sign:              u8,
	opens, closes:     bool,
}

is_punctuation :: proc "contextless" (c: u8) -> bool {
	switch c {
	case '!' ..= '/', ':' ..= '@', '[' ..= '`', '{' ..= '~': return true
	}
	return false
}

// A line of three or more * - or _, and nothing else but blanks
is_rule :: proc "contextless" (line: string) -> bool {
	at := blanks_skip(line, 0)
	if at == len(line) || (line[at] != '*' && line[at] != '-' && line[at] != '_') {
		return false
	}
	sign, count := line[at], 0
	for i in at ..< len(line) {
		if line[i] == sign {
			count += 1
		} else if !is_blank(line[i]) {
			return false
		}
	}
	return count >= 3
}

// -- Tags --

// Where a tag ends that begins at `at`, or `at` if there is none: a # at the start of a word, and letters, digits, _, -
// or / behind it, but not only digits.
tag_end :: proc "contextless" (line: string, at: int) -> int {
	if at >= len(line) || line[at] != '#' || (at > 0 && !is_blank(line[at - 1])) {
		return at
	}
	end, has_letter := at + 1, false
	for ; end < len(line); end += 1 {
		switch c := line[end]; c {
		case '0' ..= '9', '-', '/':
		case 'a' ..= 'z', 'A' ..= 'Z', '_', 0x80 ..= 0xFF: has_letter = true
		case: return end if has_letter && end - at - 1 <= TAG_BYTES else at
		}
	}
	return end if has_letter && end - at - 1 <= TAG_BYTES else at
}

// The next tag of a line from `at` on, without its #. Those in code do not count.
tag_next :: proc "contextless" (line: string, at: ^int) -> (tag: string, ok: bool) {
	for at^ < len(line) {
		start := at^
		switch line[start] {
		case '`':
			at^ = start + run_length(line, start)
			at^ = code_end(line, start, at^ - start, len(line)) if at^ < len(line) else at^
		case '\\': at^ = start + 2
		case '#':
			if end := tag_end(line, start); end > start {
				at^ = end
				return line[start + 1:end], true
			}
			at^ = start + 1
		case: at^ = start + 1
		}
	}
	return
}

@(private = "file")
run_length :: proc "contextless" (text: string, at: int) -> int {
	end := at
	for end < len(text) && text[end] == text[at] {
		end += 1
	}
	return end - at
}

// Behind the code that `count` backticks at `at` begin, or behind those if nothing ends it.
@(private = "file")
code_end :: proc "contextless" (text: string, at, count, to: int) -> int {
	for i := at + count; i < to; {
		if text[i] != '`' {
			i += 1
			continue
		}
		run := run_length(text[:to], i)
		i += run
		if run == count {
			return i
		}
	}
	return at + count
}

// -- One line --

@(private = "file")
hide :: proc "contextless" (s: ^Sheet, from, to: int) {
	for &look in s.looks[from:to] {
		look += {.Hidden}
	}
}

@(private = "file")
look_add :: proc "contextless" (s: ^Sheet, from, to: int, look: Look) {
	for &one in s.looks[from:to] {
		one += {look}
	}
}

@(private = "file")
link_add :: proc "contextless" (s: ^Sheet, l: Link) -> bool {
	if s.link_count == len(s.links) {
		return false
	}
	s.links[s.link_count] = l
	s.link_count += 1
	return true
}

// Where the part is in text[from:to], or -1. It counts what it has looked at.
@(private = "file")
part_find :: proc "contextless" (s: ^Sheet, text: string, from, to: int, part: string) -> int {
	for i := from; i + len(part) <= to && s.scan_left > 0; i += 1 {
		s.scan_left -= 1
		if text[i:][:len(part)] == part {
			return i
		}
	}
	return -1
}

// [[note#heading|shown]]. Returns where it ends, or `at`.
@(private = "file")
note_link_read :: proc "contextless" (s: ^Sheet, text: string, at, to: int) -> int {
	end := part_find(s, text, at + 2, to, "]]")
	if end <= at + 2 {
		return at
	}
	bar := part_find(s, text, at + 2, end, "|")
	from, target_end := at + 2, end
	if bar >= 0 {
		target_end = bar
		from = bar + 1 if bar + 1 < end else from
	}
	if blanks_skip(text[:target_end], at + 2) == target_end {
		return at
	}
	shown_end := end if from > at + 2 else target_end
	if !link_add(s, {u32(from), u32(shown_end), u32(at + 2), u32(target_end), .Note}) {
		return at
	}
	hide(s, at, from)
	hide(s, shown_end, end + 2)
	look_add(s, from, shown_end, .Link)
	return end + 2
}

// [shown](address "title"). Returns where what is shown ends and where all of it does; both are `at` if it is none.
@(private = "file")
address_link_read :: proc "contextless" (s: ^Sheet, text: string, at, to: int) -> (shown_end, end: int) {
	depth := 0
	i := at
	for ; i < to && s.scan_left > 0; i += 1 {
		s.scan_left -= 1
		if text[i] == '\\' {
			i += 1
		} else if text[i] == '[' {
			depth += 1
		} else if text[i] == ']' {
			if depth -= 1; depth == 0 {
				break
			}
		}
	}
	if depth != 0 || i + 1 >= to || text[i] != ']' || text[i + 1] != '(' || i == at + 1 {
		return at, at
	}
	from := blanks_skip(text[:to], i + 2)
	target, target_end := from, from
	if from < to && text[from] == '<' {
		target = from + 1
		target_end = part_find(s, text, target, to, ">")
		if target_end < 0 {
			return at, at
		}
		end = target_end + 1
	} else {
		open := 0
		for target_end < to && !is_blank(text[target_end]) && s.scan_left > 0 {
			s.scan_left -= 1
			open += 1 if text[target_end] == '(' else 0
			if text[target_end] == ')' {
				if open == 0 {
					break
				}
				open -= 1
			}
			target_end += 1
		}
		end = target_end
	}
	end = blanks_skip(text[:to], end)
	if end < to && (text[end] == '"' || text[end] == '\'') { // a title, which nobody sees here
		quote := part_find(s, text, end + 1, to, text[end:][:1])
		if quote < 0 {
			return at, at
		}
		end = blanks_skip(text[:to], quote + 1)
	}
	if end >= to || text[end] != ')' || !link_add(s, {u32(at + 1), u32(i), u32(target), u32(target_end), .Address}) {
		return at, at
	}
	hide(s, at, at + 1)
	hide(s, i, end + 1)
	look_add(s, at + 1, i, .Link)
	return i, end + 1
}

// An address that stands there by itself ends in front of a blank, and signs at its end are not part of it.
// GFM 0.29, 6.9
@(private = "file")
bare_end :: proc "contextless" (text: string, at: int) -> int {
	rest := text[at:]
	begin := 8 if fmt.starts_fold(rest, "https://") else 7 if fmt.starts_fold(rest, "http://") else 0
	if begin == 0 || (at > 0 && !is_blank(text[at - 1]) && !is_before_address(text[at - 1])) {
		return at
	}
	end := at + begin
	for end < len(text) && text[end] > ' ' && text[end] != '<' {
		end += 1
	}
	for end > at + begin {
		switch text[end - 1] {
		case '.', ',', ':', ';', '!', '?', '"', '\'', ')', ']', '*', '_', '~':
			end -= 1
			continue
		}
		break
	}
	return end if end > at + begin else at
}

@(private = "file")
is_before_address :: proc "contextless" (c: u8) -> bool {
	return c == '(' || c == '*' || c == '_' || c == '~'
}

// Says how text[from:to], a line without its mark, is to look.
line_look :: proc "contextless" (s: ^Sheet, text: string, from, to: int) {
	for &look in s.looks[from:to] {
		look = {}
	}
	runs: [RUNS_MOST]Run
	run_count, floor := 0, 0 // `floor`: the first run inside of the link that we are in
	jump_at, jump_to := -1, 0
	for at := from; at < to; {
		if at == jump_at {
			at, jump_at, run_count, floor = jump_to, -1, floor, 0
			continue
		}
		stop := jump_at if jump_at >= 0 else to
		c := text[at]
		switch c {
		case '\\':
			if at + 1 < stop && is_punctuation(text[at + 1]) {
				hide(s, at, at + 1)
				at += 1
			}
		case '`':
			count := run_length(text[:stop], at)
			end := at + count
			if s.scan_left > 0 {
				end = code_end(text, at, count, stop)
				s.scan_left -= end - at if end > at + count else stop - at
			}
			if end > at + count {
				first, last := at + count, end - count
				hide(s, at, first)
				hide(s, last, end)
				if last - first > 2 && text[first] == ' ' && text[last - 1] == ' ' && blanks_skip(text[:last], first) < last {
					hide(s, first, first + 1)
					hide(s, last - 1, last)
				}
				look_add(s, first, last, .Code)
			}
			at = end
			continue
		case '!':
			if at + 1 < stop && text[at + 1] == '[' && jump_at < 0 { // a picture is a link to it
				before := s.link_count
				end := note_link_read(s, text, at + 1, to) if at + 2 < to && text[at + 2] == '[' else at + 1
				if end == at + 1 {
					jump_at, jump_to = address_link_read(s, text, at + 1, to)
					end = at + 2
				}
				if s.link_count == before {
					jump_at = -1
					break
				}
				hide(s, at, at + 1)
				at = end
				floor = run_count if jump_at >= 0 else 0
				continue
			}
		case '[':
			if jump_at >= 0 {
				break
			}
			if at + 1 < to && text[at + 1] == '[' {
				if end := note_link_read(s, text, at, to); end > at {
					at = end
					continue
				}
			}
			shown_end, end := address_link_read(s, text, at, to)
			if end > at {
				jump_at, jump_to, floor = shown_end, end, run_count
			}
		case '<':
			if at + 1 >= stop || jump_at >= 0 {
				break
			}
			end := angle_end(s, text, at, stop)
			if end > at && link_add(s, {u32(at + 1), u32(end), u32(at + 1), u32(end), .Address}) {
				hide(s, at, at + 1)
				hide(s, end, end + 1)
				look_add(s, at + 1, end, .Link)
				at = end + 1
				continue
			}
		case 'h', 'H':
			if jump_at >= 0 {
				break
			}
			if end := from + bare_end(text[from:to], at - from); end > at && link_add(s, {u32(at), u32(end), u32(at), u32(end), .Address}) {
				look_add(s, at, end, .Link)
				at = end
				continue
			}
		case '#':
			if jump_at >= 0 {
				break
			}
			if end := from + tag_end(text[from:to], at - from); end > at {
				look_add(s, at, end, .Tag)
				at = end
				continue
			}
		case '*', '_', '~':
			at = run_read(s, text, runs[:], &run_count, floor, from, at, stop)
			continue
		}
		at += 1
	}
}

// <https://so>: where the > is, or `at`.
@(private = "file")
angle_end :: proc "contextless" (s: ^Sheet, text: string, at, to: int) -> int {
	colon := false
	for i := at + 1; i < to && s.scan_left > 0; i += 1 {
		s.scan_left -= 1
		switch text[i] {
		case '>':              return i if colon else at
		case 0 ..= ' ', '<':   return at
		case ':':              colon |= i > at + 2
		}
	}
	return at
}

/*
Signs of emphasis, by the rules of CommonMark 6.2: what stands on each side of a run says if it can begin or end some,
and an end takes the nearest beginning that suits it. Returns where the run ends.
*/
@(private = "file")
run_read :: proc "contextless" (s: ^Sheet, text: string, runs: []Run, run_count: ^int, floor, from, at, to: int) -> int {
	length := run_length(text[:to], at)
	r := Run{at = at, count = length, length = length, sign = text[at]}
	before := text[at - 1] if at > from else ' '
	after := text[at + length] if at + length < to else ' '
	blank_before, blank_after := is_blank(before), is_blank(after)
	sign_before, sign_after := is_punctuation(before), is_punctuation(after)
	left := !blank_after && (!sign_after || blank_before || sign_before)
	right := !blank_before && (!sign_before || blank_after || sign_after)
	r.opens, r.closes = left, right
	switch r.sign {
	case '_': r.opens, r.closes = left && (!right || sign_before), right && (!left || sign_after)
	case '~':
		if length > 2 {
			return at + length
		}
	}
	for i := run_count^ - 1; r.closes && r.count > 0 && i >= floor; {
		o := &runs[i]
		fits := o.sign == r.sign && o.opens
		if r.sign == '~' {
			fits &&= o.length == r.length
		} else if (o.closes || r.opens) && (o.length + r.length) % 3 == 0 && (o.length % 3 != 0 || r.length % 3 != 0) {
			fits = false
		}
		if !fits {
			i -= 1
			continue
		}
		use := r.length if r.sign == '~' else 2 if o.count >= 2 && r.count >= 2 else 1
		o.count -= use
		first := o.at + o.count
		hide(s, first, first + use)
		hide(s, r.at, r.at + use)
		look_add(s, first + use, r.at, .Struck if r.sign == '~' else .Strong if use == 2 else .Emphasis)
		r.at += use
		r.count -= use
		run_count^ = i + 1 // what was open in between is only signs
		if o.count == 0 {
			run_count^ = i
			i -= 1
		}
	}
	if r.count > 0 && r.opens && run_count^ < len(runs) {
		runs[run_count^] = r
		run_count^ += 1
	}
	return at + length
}

// -- All of it --

// As row_end in text.odin, but what is hidden takes no room.
@(private = "file")
sheet_row_end :: proc "contextless" (s: ^Sheet, text: string, at, to, width: int) -> int {
	i, column, broken := at, 0, at
	for i < to {
		c, bytes := character(text[i:to])
		if .Hidden in s.looks[i] {
			i += bytes
			continue
		}
		column = column_after(column, c)
		if column > width && i > at {
			if is_blank(text[i]) {
				return blanks_skip(text[:to], i)
			}
			return broken if broken > at else i
		}
		i += bytes
		if is_blank(text[i - 1]) {
			broken = i
		}
	}
	return i
}

// The rows of a text that `p` was made of. `widths` are the columns that there are for the rows of each shape.
sheet_make :: proc "contextless" (s: ^Sheet, p: ^Page, text: string, widths: [Shape]int) {
	s.row_count, s.link_count, s.scan_left = 0, 0, SCAN_MOST
	table_fit(&s.rows, 0)
	fence: Fence
	for &line, index in p.lines[:p.line_count] {
		start, end := int(line.start), int(line.end)
		was_open := fence.count > 0
		line_parse(text[start:end], &fence)
		if was_open != (fence.count > 0) { // a fence itself is not to be seen
			continue
		}
		row := Sheet_Row{start = u32(end), end = u32(end), line = u32(index), is_first = true}
		at := int(line.content)
		switch {
		case line.kind == .Code:
			row.shape, at = .Code, start
			for &look in s.looks[start:end] {
				look = {}
			}
		case blanks_skip(text[start:end], 0) == end - start:                          row.shape = .Gap
		case (line.kind == .Text || line.kind == .Item) && is_rule(text[start:end]): row.shape = .Rule
		case line.kind == .Heading:
			switch line.column {
			case 2: row.shape = .Title
			case 3: row.shape = .Heading
			}
			// A run of # at the end is not of the heading. 4.2
			last := end
			for last > at && is_blank(text[last - 1]) {
				last -= 1
			}
			signs := last
			for signs > at && text[signs - 1] == '#' {
				signs -= 1
			}
			end = signs if signs < last && (signs == at || is_blank(text[signs - 1])) else end
		}
		if row.shape == .Gap || row.shape == .Rule {
			table_fit(&s.rows, s.row_count)
			s.rows[s.row_count] = row
			s.row_count += 1
			continue
		}
		if row.shape != .Code {
			line_look(s, text, at, end)
		}
		width := widths[row.shape]
		if line.kind != .Heading && row.shape != .Code {
			width -= min(int(line.indent), width / 2) + int(line.column)
		}
		for {
			next := sheet_row_end(s, text, at, end, max(width, 1))
			row.start, row.end = u32(at), u32(next)
			table_fit(&s.rows, s.row_count)
			s.rows[s.row_count] = row
			s.row_count += 1
			row.is_first = false
			at = next
			if at >= end {
				break
			}
		}
	}
}

// The first row of a line, or of the one behind it if it has none.
sheet_row_of :: proc "contextless" (s: ^Sheet, line: int) -> int {
	low, high := 0, s.row_count
	for low < high {
		middle := (low + high) / 2
		if int(s.rows[middle].line) < line {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return min(low, max(s.row_count - 1, 0))
}

// The link that has this place of the text, or -1.
link_at :: proc "contextless" (s: ^Sheet, at: int) -> int {
	low, high := 0, s.link_count
	for low < high {
		middle := (low + high) / 2
		if int(s.links[middle].to) <= at {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return low if low < s.link_count && int(s.links[low].from) <= at else -1
}

// Takes a link between notes apart: the name, without folders in front of it, and the heading.
target_split :: proc "contextless" (target: string) -> (name, heading: string) {
	name = target
	for i in 0 ..< len(target) {
		if target[i] == '#' {
			name, heading = target[:i], target[i + 1:]
			break
		}
	}
	for i in 0 ..< len(name) {
		if name[len(name) - 1 - i] == '/' {
			name = name[len(name) - i:]
			break
		}
	}
	return blanks_trim(name), blanks_trim(heading)
}

blanks_trim :: proc "contextless" (text: string) -> string {
	from, to := blanks_skip(text, 0), len(text)
	for to > from && is_blank(text[to - 1]) {
		to -= 1
	}
	return text[from:to]
}
