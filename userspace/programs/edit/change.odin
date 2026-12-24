package edit

import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:pattern"

/*
Larger changes: whole lines, comments, and replacing what a pattern matches. What is new is put together elsewhere and
then takes the place of the old in one edit, however much it is.
*/

g_with: [256]u8 // what takes the place of a match, as it was typed
g_with_count: int
g_ask: struct {
	start, end: int, // where it began, and up to where to look: to the start, once it went on from the top
	wrapped:    bool,
	found:      bool, // any
	done:       int,
	line:       int, // of the match that is asked about,
	from, to:   int, // and it
	m:          pattern.Places,
}

// Bytes that are put together.
Making :: struct {
	bytes: [^]u8,
	room:  int,
	count: int,
	full:  bool,
}

@(private="file")
making_begin :: proc "contextless" (room: int) -> Making {
	return {bytes = ipc.memory_new(max(room, 1)), room = room}
}

@(private="file")
making_end :: proc "contextless" (m: ^Making) {
	ipc.memory_free(m.bytes, max(m.room, 1))
}

@(private="file")
add :: proc "contextless" (m: ^Making, text: string) {
	n := copy(m.bytes[m.count:m.room], text)
	m.count += n
	m.full ||= n < len(text)
}

@(private="file")
made :: proc "contextless" (m: ^Making) -> string {
	return string(m.bytes[:m.count])
}

@(private="file")
text_of :: proc "contextless" (from, to: int) -> string {
	return string(g.text[from:to])
}

// -- Lines --

// All lines that the selection has a part in, without the last line feed.
@(private="file")
lines_selected :: proc "contextless" () -> (from, to: int) {
	first, last := selected()
	return line_start(first), line_end(max(previous(last), first))
}

// Puts the selected lines below themselves once more, and goes there.
lines_repeat :: proc "contextless" () {
	from, to := lines_selected()
	m := making_begin(to - from + 1)
	defer making_end(&m)
	add(&m, "\n")
	add(&m, text_of(from, to))
	g.group += 1
	if replace(to, to, made(&m)) {
		g.anchor += m.count
		g.head += m.count
	}
	g.group += 1
}

// Makes the selected lines comments, or no comments if all of them are.
comment_change :: proc "contextless" () {
	open, close := comment_marks()
	if open == "" {
		status_set("There are no comments in this language, or it is not known")
		return
	}
	from, to := lines_selected()
	all, any, lines, indent := true, false, 0, max(int)
	for at := from; at <= to; at = line_end(at) + 1 {
		lines += 1
		if start, end := inner(at); start < end {
			any = true
			indent = min(indent, start - at)
			all &&= is_comment(start, end, open, close)
		}
	}
	if !any {
		return
	}
	m := making_begin(to - from + lines * (len(open) + len(close) + 2))
	defer making_end(&m)
	places := [2]int{g.anchor, g.head}
	was := places
	keep :: proc "contextless" (m: ^Making, base, from, to: int, was: [2]int, places: ^[2]int) {
		for place, i in was {
			if place >= from && place <= to {
				places[i] = base + m.count + place - from
			}
		}
		add(m, text_of(from, to))
	}
	for at := from; at <= to; {
		start, end := inner(at)
		line := line_end(at)
		switch {
		case start == end: keep(&m, from, at, line, was, &places)
		case all:
			keep(&m, from, at, start, was, &places)
			start += len(open)
			start += 1 if start < end && g.text[start] == ' ' else 0
			if close != "" {
				end -= len(close)
				end -= 1 if end > start && g.text[end - 1] == ' ' else 0
			}
			keep(&m, from, start, max(start, end), was, &places)
			keep(&m, from, end + len(close) if close == "" else line, line, was, &places)
		case:
			keep(&m, from, at, at + indent, was, &places)
			add(&m, open)
			add(&m, " ")
			keep(&m, from, at + indent, end, was, &places)
			if close != "" {
				add(&m, " ")
				add(&m, close)
			}
			keep(&m, from, end, line, was, &places)
		}
		at = line + 1
		if at <= to {
			add(&m, "\n")
		}
	}
	g.group += 1
	if replace(from, to, made(&m)) {
		g.anchor, g.head = whole(min(places[0], g.count)), whole(min(places[1], g.count))
		g.column = column_of(g.head)
	}
	g.group += 1
}

// A line without the space around what is in it.
@(private="file")
inner :: proc "contextless" (line: int) -> (start, end: int) {
	start, end = line, line_end(line)
	for start < end && class(start) == .Space {
		start += 1
	}
	for end > start && class(end - 1) == .Space {
		end -= 1
	}
	return
}

@(private="file")
is_comment :: proc "contextless" (start, end: int, open, close: string) -> bool {
	return end - start >= len(open) + len(close) && text_of(start, start + len(open)) == open && text_of(end - len(close), end) == close
}

// -- Replacing --

find_take :: proc "contextless" (text: string) {
	if text == "" {
		g_marking = false
		return
	}
	if error := pattern_set(text); error != .None {
		status_set(pattern.error_text(error))
		return
	}
	g_search_count = copy(g_search[:], text)
	prompt_begin(.With)
}

with_take :: proc "contextless" (text: string) {
	g_with_count = copy(g_with[:], text)
	from, _ := selected()
	g_ask = {start = min(from, g.count), end = g.count + 1}
	g.group += 1
	ask_next(g_ask.start, -1)
}

// The first match that begins at `from` or later, and before `limit`. One of nothing at `never` does not count: it
// would be right behind another.
@(private="file")
match_find :: proc "contextless" (from, limit, never: int, end_us: u64) -> (line: int, m: pattern.Places, ok, late: bool) {
	from := from
	for from <= g.count && from < limit {
		if ipc.now_us() > end_us {
			return 0, {}, false, true
		}
		line = line_start(from)
		end := line_end(line)
		if m, ok = pattern.find(&g_pattern, &g_machine, g.text[line:end], from - line); !ok {
			from = end + 1
			continue
		}
		at := line + int(m[0])
		if m[0] == m[1] && at == never {
			from = behind(at)
			continue
		}
		return line, m, at < limit, false
	}
	return 0, {}, false, false
}

// The next place, also at the end of the text
@(private="file")
behind :: proc "contextless" (at: int) -> int {
	return next(at) if at < g.count else at + 1
}

// Selects the next match, and asks.
@(private="file")
ask_next :: proc "contextless" (from, never: int) {
	from, never := from, never
	end_us := ipc.now_us() + SEARCH_US
	for {
		line, m, ok, late := match_find(from, g_ask.end, never, end_us)
		if ok {
			g_ask.from, g_ask.to, g_ask.line, g_ask.m, g_ask.found = line + int(m[0]), line + int(m[1]), line, m, true
			g.anchor, g.head = g_ask.from, max(g_ask.from, previous(g_ask.to))
			g.column = column_of(g.head)
			g_mode = .Ask
			return
		}
		if late || g_ask.wrapped {
			ask_end(TOO_LONG if late else "")
			return
		}
		g_ask.wrapped, g_ask.end, from, never = true, g_ask.start, 0, -1
	}
}

@(private="file")
TOO_LONG :: "That takes too long"

@(private="file")
ask_end :: proc "contextless" (trouble: string) {
	@(static) text: [48]u8
	g_mode = .Normal
	g.group += 1
	g.anchor = g.head
	switch {
	case trouble != "":  status_set(trouble)
	case !g_ask.found:   status_set("Not found")
	case:                status_set(fmt.bprintf(text[:], "Replaced: %i", g_ask.done))
	}
}

ask_key :: proc "contextless" (pressed: keys.Key) {
	from, to := g_ask.from, g_ask.to
	switch pressed {
	case 'y':
		m := making_begin(min((to - from + 1) * len(g_with), TEXT_MOST))
		defer making_end(&m)
		with_add(&m, g_ask.line, g_ask.m)
		if m.full || !replace(from, to, made(&m)) {
			ask_end("There is no room for that")
			return
		}
		g_ask.done += 1
		if g_ask.wrapped {
			g_ask.end += m.count - (to - from)
		} else {
			g_ask.end = g.count + 1
		}
		after := from + m.count
		g.anchor, g.head = whole(after), whole(after)
		ask_next(behind(after) if from == to else after, after)
	case 'n', ' ':
		ask_next(behind(to) if from == to else to, to)
	case 'a':
		trouble := rest_replace(from, g_ask.end)
		if trouble == "" && !g_ask.wrapped {
			trouble = rest_replace(0, g_ask.start)
		}
		g.anchor, g.head = whole(min(g.anchor, g.count)), whole(min(g.head, g.count))
		ask_end(trouble)
	case keys.ESCAPE, 'q': ask_end("")
	}
}

// Replaces all matches in a part of the text, or none. Returns what is wrong.
@(private="file")
rest_replace :: proc "contextless" (from, limit: int) -> string {
	end_us := ipc.now_us() + SEARCH_US
	line, m, ok, late := match_find(from, limit, -1, end_us)
	if !ok {
		return TOO_LONG if late else ""
	}
	new := making_begin(TEXT_MOST)
	defer making_end(&new)
	first := line + int(m[0])
	done, count := first, 0
	for ok {
		at, to := line + int(m[0]), line + int(m[1])
		add(&new, text_of(done, at))
		with_add(&new, line, m)
		done = to
		count += 1
		line, m, ok, late = match_find(behind(to) if at == to else to, limit, to, end_us)
	}
	if late || new.full {
		return TOO_LONG if late else "The text would be larger than 4 MiB"
	}
	if !replace(first, done, made(&new)) {
		return "There is no room for that"
	}
	g_ask.done += count
	return ""
}

// What takes the place of a match: g_with, with & and \0 for all of it, \1 to \9 for its groups, and \n and \t.
@(private="file")
with_add :: proc "contextless" (into: ^Making, line: int, m: pattern.Places) {
	with := string(g_with[:g_with_count])
	for i := 0; i < len(with) && !into.full; i += 1 {
		group := -1
		if with[i] == '&' {
			group = 0
		} else if with[i] == '\\' && i + 1 < len(with) {
			i += 1
			switch with[i] {
			case '0' ..= '9': group = int(with[i] - '0')
			case 'n':         add(into, "\n")
			case 't':         add(into, "\t")
			case:             add(into, with[i:][:1])
			}
		} else {
			add(into, with[i:][:1])
		}
		if group >= 0 && group * 2 + 1 < len(m) && m[group * 2] >= 0 && m[group * 2 + 1] >= m[group * 2] {
			add(into, text_of(line + int(m[group * 2]), line + int(m[group * 2 + 1])))
		}
	}
}