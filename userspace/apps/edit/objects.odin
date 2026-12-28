package edit

import "lib:dsa"
import "lib:strings"
import "lib:ui/keys"

// Things in the text that can be selected as a whole: words, paragraphs, what is in brackets or quotes, functions.

// -- Words and paragraphs --

object_word :: proc "contextless" (at: int, long: bool) -> (from, to: int, ok: bool) {
	kind := class(at, long)
	if at >= g.count || kind == .Line {
		return at, at, false
	}
	from, to = at, next(at)
	for from > 0 && class(previous(from), long) == kind {
		from = previous(from)
	}
	for to < g.count && class(to, long) == kind {
		to = next(to)
	}
	return from, to, true
}

@(private="file")
is_empty_line :: proc "contextless" (line: int) -> bool {
	at := text_start(line)
	return at >= g.count || g.text[at] == '\n'
}

@(private="file")
object_paragraph :: proc "contextless" (at: int, around: bool) -> (from, to: int, ok: bool) {
	from = line_start(at)
	empty := is_empty_line(from)
	to = from
	for from > 0 {
		before := line_start(from - 1)
		if is_empty_line(before) != empty {
			break
		}
		from = before
	}
	for to < g.count && is_empty_line(to) == empty {
		to = min(line_end(to) + 1, g.count)
	}
	if around && !empty {
		for to < g.count && is_empty_line(to) {
			to = min(line_end(to) + 1, g.count)
		}
	}
	return from, to, to > from
}

// The start of the next paragraph, or of this one or the one before it.
paragraph_go :: proc "contextless" (at: int, forward: bool) -> int {
	line := line_start(at)
	if forward {
		for line < g.count && !is_empty_line(line) {
			line = min(line_end(line) + 1, g.count)
		}
		for line < g.count && is_empty_line(line) {
			line = min(line_end(line) + 1, g.count)
		}
		return line
	}
	line = line if line < at else line_start(max(line - 1, 0))
	for line > 0 && is_empty_line(line) {
		line = line_start(line - 1)
	}
	for line > 0 && !is_empty_line(line_start(line - 1)) {
		line = line_start(line - 1)
	}
	return line
}

// -- Brackets and quotes --

// The two characters that a key stands for, such as ( and ) for either of them. For any other it is twice itself.
@(private="file")
pair_of :: proc "contextless" (key: keys.Key) -> (open, close: u8, ok: bool) {
	if key < ' ' || key > '~' {
		return
	}
	switch key {
	case '(', ')': return '(', ')', true
	case '[', ']': return '[', ']', true
	case '{', '}': return '{', '}', true
	case '<', '>': return '<', '>', true
	}
	return u8(key), u8(key), true
}

// The brackets around a place, or at it, so many levels further out. Up to but without `limit` bytes away.
@(private="file")
brackets_around :: proc "contextless" (at: int, open, close: u8, level: int) -> (from, to: int, ok: bool) {
	level := level
	from = min(at, g.count - 1)
	least := max(at - BRACKET_BYTES, 0)
	depth := 0
	for first := true; from >= least; from, first = from - 1, false {
		if c := g.text[from]; c == open {
			if depth == 0 {
				level -= 1
				if level == 0 {
					break
				}
			} else {
				depth -= 1
			}
		} else if c == close && !first {
			depth += 1
		}
	}
	if from < least || from < 0 {
		return
	}
	depth = 0
	for to = from; to < min(g.count, at + BRACKET_BYTES); to += 1 {
		if c := g.text[to]; c == open {
			depth += 1
		} else if c == close {
			depth -= 1
			if depth == 0 {
				return from, to, true
			}
		}
	}
	return
}

// The quotes around a place. Those of a line belong together two by two; in a text of several lines, the nearest ones.
@(private="file")
quotes_around :: proc "contextless" (at: int, quote: u8) -> (from, to: int, ok: bool) {
	from = -1
	end := line_end(at)
	for i := line_start(at); i < end; i += 1 {
		if g.text[i] == '\\' && quote != '`' {
			i += 1
		} else if g.text[i] == quote {
			if from < 0 {
				from = i
			} else if i >= at {
				if from <= at {
					return from, i, true
				}
				break
			} else {
				from = -1
			}
		}
	}
	from, to = min(at, g.count) - 1, at
	least, most := max(at - BRACKET_BYTES, 0), min(g.count, at + BRACKET_BYTES)
	for from >= least && g.text[from] != quote {
		from -= 1
	}
	for to < most && g.text[to] != quote {
		to += 1
	}
	return from, to, from >= least && to < most && from >= 0
}

@(private="file")
pair_around :: proc "contextless" (at: int, key: keys.Key, level: int) -> (from, to: int, ok: bool) {
	if g.count == 0 {
		return
	}
	if key == 'm' { // the nearest brackets of any kind
		for open in ([?]keys.Key{'(', '[', '{'}) {
			if a, b, found := pair_around(at, open, level); found && (!ok || a > from) {
				from, to, ok = a, b, true
			}
		}
		return
	}
	open, close := pair_of(key) or_return
	if open == close {
		return quotes_around(at, open)
	}
	return brackets_around(at, open, close, level)
}

// To the bracket that belongs to the one at the cursor, or to the end of those around it.
brackets_go :: proc "contextless" () {
	for &r in ranges() {
		other := bracket_find(r.head)
		if other < 0 {
			if _, to, ok := pair_around(r.head, 'm', 1); ok {
				other = to
			}
		}
		if other >= 0 {
			range_move(&r, other)
		}
	}
	selections_fix(selections())
}

surround_add :: proc "contextless" (key: keys.Key) {
	open, close, ok := pair_of(key)
	if !ok {
		return
	}
	pair := [2]u8{open, close}
	g.group += 1
	edit_begin()
	g_mode = .Normal
	for r, i in ranges() {
		from, to := span(r)
		start := from + g_edit.delta
		edit_add(from, from, string(pair[:1]))
		edit_add(to, to, string(pair[1:]))
		last := to + g_edit.delta - 1
		fresh_add({last, start, -1} if r.head < r.anchor else {start, last, -1}, is_primary(i))
	}
	edit_end()
}

@(private="file")
g_places: struct {
	items: [2 * RANGES_MOST]Place,
	count: int,
}

@(private="file")
Place :: struct {
	at:   int,
	with: u8, // what comes there, or 0
}

// Takes the two characters away that a key stands for, where they are around a cursor, or puts others there.
surround_change :: proc "contextless" (what, with: keys.Key, times: int) {
	open, close: u8
	if with != 0 {
		ok: bool
		if open, close, ok = pair_of(with); !ok {
			return
		}
	}
	places := &g_places
	places.count = 0
	p := patience()
	for r in ranges() {
		if from, to, ok := pair_around(r.head, what, times); ok {
			places.items[places.count] = {from, open}
			places.items[places.count + 1] = {to, close}
			places.count += 2
		}
		if is_late(&p, 1) {
			return
		}
	}
	if places.count == 0 {
		status_set("There is no such pair around the cursor")
		return
	}
	// The pairs of two cursors can be in each other
	dsa.sort(places.items[:places.count], proc "contextless" (a, b: ^Place) -> bool {return a.at < b.at})
	g.group += 1
	edit_begin()
	last := -1
	for &place in places.items[:places.count] {
		if place.at != last {
			edit_add(place.at, place.at + 1, string(([^]u8)(&place.with)[:1]) if with != 0 else "")
		}
		last = place.at
	}
	edit_end()
	g_mode = .Normal
}

// Selects what a key stands for at each cursor, with what belongs to it, or only what is in it.
objects_select :: proc "contextless" (key: keys.Key, around: bool, times: int) {
	found := false
	p := patience()
	for &r in ranges() {
		from, to: int
		ok: bool
		switch key {
		case 'w', 'W':
			from, to, ok = object_word(r.head, long = key == 'W')
			if ok && around {
				before := to
				for to < g.count && class(to) == .Space {
					to = next(to)
				}
				for to == before && from > line_start(from) && class(previous(from)) == .Space {
					from = previous(from)
				}
			}
		case 'p': from, to, ok = object_paragraph(r.head, around)
		case 'f': from, to, ok = function_around(r.head, around)
		case 'g': from, to, ok = hunk_around(r.head)
		case:
			if from, to, ok = pair_around(r.head, key, times); ok {
				if around {
					to += 1
				} else {
					from += 1
				}
			}
		}
		if ok {
			found = true
			if to > from {
				if g_mode == .Select {
					a, b := span(r)
					from, to = min(from, a), max(to, b)
				}
				r = range_of(from, to)
			}
		}
		if is_late(&p, 1) {
			break
		}
	}
	selections_fix(selections())
	if !found {
		status_set("There is nothing like that around the cursor")
	}
}

// -- Functions --

// Whether a line begins something with a body in braces that is called a function here, and its name.
@(private="file")
function_begins :: proc "contextless" (line: int) -> (name_from, name_to: int, ok: bool) {
	#partial switch g.language {
	case .Odin, .Shell:
		from := text_start(line)
		name, end := definition(from)
		if name == "" {
			return
		}
		at := end
		for starts(g.text[:g.count], at, "#") { // such as #force_inline
			at = name_end(g.text[:g.count], at + 1)
			for class(at) == .Space {
				at += 1
			}
		}
		return from, from + len(name), starts(g.text[:g.count], at, "proc")
	case .C:
		c, _ := character(line)
		if class(line) != .Word || c >= '0' && c <= '9' {
			return
		}
		end := line_end(line)
		at := line
		for at < end && g.text[at] != '(' && g.text[at] != ';' && g.text[at] != '=' {
			at += 1
		}
		if at == end || g.text[at] != '(' {
			return
		}
		name_to = at
		for name_to > line && class(name_to - 1) == .Space {
			name_to -= 1
		}
		name_from = name_to
		for name_from > line && is_name(g.text[name_from - 1]) {
			name_from -= 1
		}
		// It is only declared if a semicolon comes before the body
		for stop := min(g.count, at + 4096); at < stop; at += 1 {
			if g.text[at] == ';' {
				return
			}
			if g.text[at] == '{' {
				return name_from, name_to, name_to > name_from
			}
		}
	}
	return
}

// What is defined at a place, as in `name :: something`, and where the something begins.
@(private="file")
definition :: proc "contextless" (from: int) -> (name: string, behind: int) {
	text := g.text[:g.count]
	end := name_end(text, from)
	at := end
	for at < len(text) && text[at] == ' ' {
		at += 1
	}
	if end == from || !starts(text, at, "::") {
		return
	}
	at += 2
	for at < len(text) && text[at] == ' ' {
		at += 1
	}
	return string(text[from:end]), at
}

// The braces around the body of what begins in a line. Not ok if there are none.
@(private="file")
function_body :: proc "contextless" (line: int) -> (open, close: int, ok: bool) {
	depth := 0
	for at := line; at < min(g.count, line + BRACKET_BYTES); at += 1 {
		switch g.text[at] {
		case '(': depth += 1
		case ')': depth -= 1
		case '{':
			if depth <= 0 {
				close = bracket_find(at)
				return at, close, close >= 0
			}
		case '\n':
			if depth <= 0 && g.language == .Odin && at + 1 < g.count && class(at + 1) == .Line { // it has no body
				return
			}
		}
	}
	return
}

// Of all the functions around a place, the innermost one.
@(private="file")
function_around :: proc "contextless" (at: int, around: bool) -> (from, to: int, ok: bool) {
	line := line_start(at)
	for left := BRACKET_BYTES; left > 0; {
		if _, _, begins := function_begins(line); begins {
			if open, close, whole := function_body(line); whole && close >= at || whole && line_end(close) >= at {
				if around {
					return line, min(line_end(close) + 1, g.count), true
				}
				from, to = open + 1, close
				if from < to && g.text[from] == '\n' { // whole lines
					from += 1
					to = max(line_start(to), from)
				}
				return from, to, true
			}
		}
		if line == 0 {
			break
		}
		was := line
		line = line_start(line - 1)
		left -= was - line
	}
	return
}

// The next function that begins behind a place, or the last before it.
function_beside :: proc "contextless" (at: int, forward: bool) -> (from, to: int, ok: bool) {
	line := line_start(at)
	p := patience()
	for !is_late(&p, 1024) {
		if forward {
			line = line_end(line) + 1
			if line >= g.count {
				return
			}
		} else if line == 0 {
			return
		} else {
			line = line_start(line - 1)
		}
		if _, _, begins := function_begins(line); begins {
			if _, close, whole := function_body(line); whole {
				return line, min(line_end(close) + 1, g.count), true
			}
			return line, min(line_end(line) + 1, g.count), true
		}
	}
	return
}

// -- What a file has in it --

Symbol :: struct {
	name: string, // in the text
	kind: string, // for people, or ""
	at:   int,
}

// The next one that begins in the line at `line^` or below it, which then is the line after that.
symbol_next :: proc "contextless" (line: ^int, in_code: ^bool) -> (s: Symbol, ok: bool) {
	text := g.text[:g.count]
	for line^ < g.count {
		start := line^
		end := line_end(start)
		line^ = end + 1
		s = {at = start}
		#partial switch g.language {
		case .Odin, .Shell:
			if class(start) != .Word {
				continue
			}
			name, at := definition(start)
			if name == "" {
				continue
			}
			for at < end && (text[at] == '#' || starts(text, at, "distinct ")) {
				at = name_end(text, at + 1)
				for at < end && text[at] == ' ' {
					at += 1
				}
			}
			s.name = name
			s.kind = "constant"
			for word in ([?]string{"proc", "struct", "enum", "union", "bit_set", "bit_field"}) {
				if starts(text, at, word) && (at + len(word) == len(text) || !is_name(text[at + len(word)])) {
					s.kind = word
				}
			}
			return s, true
		case .C:
			if from, to, begins := function_begins(start); begins {
				s.name, s.kind = string(text[from:to]), "function"
				return s, true
			}
			for word in ([?]string{"struct", "union", "enum", "typedef", "#define", "class", "namespace"}) {
				if at := start + len(word); starts(text, start, word) && class(at) == .Space {
					stop := end
					for stop > at && (text[stop - 1] == ' ' || text[stop - 1] == '{' || text[stop - 1] == ';' || text[stop - 1] == '\r') {
						stop -= 1
					}
					if word == "#define" {
						stop = name_end(text, at + 1)
					}
					if stop > at + 1 {
						s.name, s.kind = string(text[at + 1:stop]), word
						return s, true
					}
				}
			}
		case .Markdown, .Typst:
			if starts(text, start, "```") || starts(text, start, "~~~") {
				in_code^ = !in_code^
			}
			if in_code^ {
				continue
			}
			sign := u8('#') if g.language == .Markdown else '='
			at := start
			for at < end && text[at] == sign {
				at += 1
			}
			if at > start && at - start <= 6 && at < end && text[at] == ' ' {
				s.name = string(text[start:end])
				return s, true
			}
		case .Ini:
			if text[start] == '[' {
				s.name, s.kind = string(text[start:end]), "section"
				return s, true
			}
		case .Css:
			if end > start && class(start) != .Space && text[start] != '}' && text[start] != '/' && text[end - 1] == '{' {
				s.name, s.kind = string(text[start:end - 1]), "rule"
				return s, true
			}
		case .Json: // what is in the outermost braces
			at := text_start(start)
			if at < end && text[at] == '"' && at - start <= max(g.indent, 1) {
				stop := at + 1
				for stop < end && text[stop] != '"' {
					stop += 1
				}
				s.name = string(text[at + 1:stop])
				return s, true
			}
		case .Html:
			at := text_start(start)
			if at + 3 < end && text[at] == '<' && strings.contains_byte("hH", text[at + 1]) && text[at + 2] >= '1' && text[at + 2] <= '6' {
				s.name, s.kind = string(text[at:end]), "heading"
				return s, true
			}
		}
	}
	return
}