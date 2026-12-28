package edit

import "lib:ipc"
import "lib:strings"
import "lib:text/regex"
import "lib:ui/keys"

// Finding things: a pattern in the whole text or in what is selected, a character, the other one of two brackets.

SEARCH_US     :: u64(1_000_000) // our choice: nobody waits longer for a key
PREVIEW_US    :: u64(100_000) // our choice: the same while a pattern is typed
MARKING_US    :: u64(50_000) // our choice: of a picture, for marking matches
MARKED_BYTES  :: 4096 // our choice: of a line, in which matches are marked
BRACKET_BYTES :: 256 * 1024 // our choice: how far away the other one is looked for

g_search: [PROMPT_BYTES]u8 // the last pattern that was looked for
g_search_count: int
g_pattern: regex.Pattern
g_machine: regex.Machine
g_marking: bool // g_pattern is good, and what it matches is marked
g_last_find: struct { // the last f, t, F or T
	how, key: keys.Key,
}

// Returns what is wrong with the pattern.
pattern_set :: proc "contextless" (text: string) -> (error: regex.Error) {
	error = pattern_make(&g_pattern, text)
	g_marking = error == .None && text != ""
	return
}

// Without a capital letter in it, all letters are alike.
pattern_make :: proc "contextless" (p: ^regex.Pattern, text: string) -> regex.Error {
	exact, escaped := false, false
	for i in 0 ..< len(text) {
		exact ||= !escaped && text[i] >= 'A' && text[i] <= 'Z'
		escaped = !escaped && text[i] == '\\'
	}
	return regex.compile(p, text, any_case = !exact)
}

search_again :: proc "contextless" (forward: bool, times: int) {
	jump_note()
	for _ in 0 ..< min(times, 10_000) {
		search(forward) or_break
	}
}

// Looks for what is selected from now on.
search_selected :: proc "contextless" () {
	from, to := selected()
	count := 0
	for at in from ..< to {
		if g.text[at] == '\n' {
			break
		}
		special := strings.contains_byte("\\^$.|?*+()[]{}", g.text[at])
		if count + 2 > len(g_search) {
			status_set("That is too long to look for")
			return
		}
		if special {
			g_search[count] = '\\'
			count += 1
		}
		g_search[count] = g.text[at]
		count += 1
	}
	g_search_count = count
	pattern_set(string(g_search[:count]))
	status_set("'n' goes to the next one")
}

// Selects the next match that begins behind the start of the selection, or the one before it, and goes on
// at the other end of the text. A match is never longer than a line. In select mode the ones before stay selected.
search :: proc "contextless" (forward: bool, us := SEARCH_US) -> bool {
	if !g_marking {
		pattern_set(string(g_search[:g_search_count]))
	}
	if !g_marking {
		status_set("There is nothing to look for")
		return false
	}
	from, _ := selected()
	from = min(from, g.count)
	first, end_us := line_start(from), ipc.now_us() + us
	line, wrapped := first, false
	for ipc.now_us() < end_us {
		end := line_end(line)
		at, to: int
		ok: bool
		if forward {
			at, to, ok = match_next(line, end, next(from) if line == first && !wrapped else line)
		} else {
			at, to, ok = match_last(line, end, from if line == first && !wrapped else g.count + 1, end_us)
		}
		if ipc.now_us() >= end_us {
			break
		}
		if ok {
			match_select(range_of(at, to))
			return true
		}
		if wrapped && line == first {
			status_set("Not found")
			return false
		}
		switch {
		case forward && end < g.count: line = end + 1
		case forward:                  line, wrapped = 0, true
		case line > 0:                 line = line_start(line - 1)
		case:                          line, wrapped = line_start(g.count), true
		}
	}
	status_set(TOO_LONG)
	return false
}

@(private="file")
match_select :: proc "contextless" (r: Range) {
	s := selections()
	if g_mode == .Select && s.count < len(s.ranges) {
		s.ranges[s.count], s.primary = r, s.count
		s.count += 1
	} else {
		s.ranges[s.primary] = r
	}
	selections_fix(s)
}

// -- In what is selected --

/*
Selects all matches in the selections, or all that is between them, or leaves only the selections with a match, or
without one. A match is in one line, unless the pattern has a line feed in it. False if nothing is left of them.
*/
selections_match :: proc "contextless" (how: Mode, text: string, us: u64) -> bool {
	fresh_begin()
	p := patience(us)
	across := has_line_feed(text)
	outer: for r, i in ranges() {
		from, to := span(r)
		to = min(to, g.count)
		kept := from // up to where Split has gone
		found := false
		inner: for line := from; line < to || line == from; {
			end := to if across else min(line_end(line), to)
			part := g.text[line:end]
			for at := 0; at <= len(part); {
				if is_late(&p, 16) {
					break outer
				}
				m := regex.find(&g_pattern, &g_machine, part, at) or_break
				a, b := line + int(m[0]), line + int(m[1])
				at = regex.after(part, m)
				if a == b {
					found = true
					continue
				}
				found = true
				#partial switch how {
				case .Narrow: fresh_add(range_of(a, b)) or_break outer
				case .Split:
					if a > kept {
						fresh_add(range_of(kept, a)) or_break outer
					}
					kept = b
				case: break inner
				}
			}
			line = end + 1
			if across {
				break
			}
		}
		#partial switch how {
		case .Split:
			if to > kept {
				fresh_add(range_of(kept, to)) or_break outer
			}
		case .Keep, .Drop:
			if found == (how == .Keep) {
				fresh_add(r, is_primary(i)) or_break outer
			}
		}
	}
	return fresh_take()
}

@(private="file")
has_line_feed :: proc "contextless" (text: string) -> bool {
	for i := 0; i + 1 < len(text); i += 1 {
		if text[i] == '\\' {
			if text[i + 1] == 'n' {
				return true
			}
			i += 1
		}
	}
	return false
}
// The first match in a line that begins at `from` or later.
match_next :: proc "contextless" (line, end, from: int) -> (at, to: int, ok: bool) {
	found := regex.find(&g_pattern, &g_machine, g.text[line:end], from - line) or_return
	return line + int(found[0]), line + int(found[1]), true
}

// The last one that begins before `limit`.
match_last :: proc "contextless" (line, end, limit: int, end_us: u64) -> (at, to: int, ok: bool) {
	text := g.text[line:end]
	for from := 0; ipc.now_us() < end_us; {
		match := regex.find(&g_pattern, &g_machine, text, from) or_break
		if line + int(match[0]) >= limit {
			break
		}
		at, to, ok = line + int(match[0]), line + int(match[1]), true
		from = regex.after(text, match)
	}
	return
}

// The matches in a line, for whoever goes through it from left to right.
Marks :: struct {
	line, end: int,
	at, to:    int, // the next one
	end_us:    u64,
}

marks_begin :: proc "contextless" (line: int, end_us: u64) -> Marks {
	end := min(line_end(line), line + MARKED_BYTES)
	first := line if g_marking else max(int)
	return {line, end, first, first, end_us}
}

is_marked :: proc "contextless" (m: ^Marks, at: int) -> bool {
	for at >= m.to {
		ok: bool
		m.at, m.to, ok = match_next(m.line, m.end, at)
		if !ok || ipc.now_us() > m.end_us {
			m.at, m.to = max(int), max(int)
		} else if m.to == m.at { // empty: it marks nothing, but one may begin behind it
			m.at += 1
			m.to += 1
		}
	}
	return at >= m.at && at < m.to
}

// Selects from each cursor to a character further on (f), or to just before it (t), or back (F and T). As in Helix,
// it can be in another line.
characters_find :: proc "contextless" (how, key: keys.Key, times: int) {
	if key != '\t' && key != '\n' && (key < ' ' || key > '~') {
		return
	}
	g_last_find = {how, key}
	found := false
	p := patience()
	for &r in ranges() {
		if at, ok := character_find(r.head, how, u8(key), times); ok {
			range_reach(&r, r.head, at)
			found = true
		}
		if is_late(&p, 1) {
			break
		}
	}
	selections_fix(selections())
	if !found {
		status_set("There is none")
	}
}

@(private="file")
character_find :: proc "contextless" (from: int, how: keys.Key, wanted: u8, times: int) -> (at: int, ok: bool) {
	till := how == 't' || how == 'T'
	left := times
	at = from
	if how == 'f' || how == 't' {
		if till && next(at) < g.count && g.text[next(at)] == wanted { // it is there already, so go on
			at = next(at)
		}
		for left > 0 && next(at) < g.count {
			at = next(at)
			left -= 1 if g.text[at] == wanted else 0
		}
		return previous(at) if till else at, left == 0
	}
	if till && at > 0 && g.text[previous(at)] == wanted {
		at = previous(at)
	}
	for left > 0 && at > 0 {
		at = previous(at)
		left -= 1 if g.text[at] == wanted else 0
	}
	return next(at) if till else at, left == 0
}
// The place of the bracket that belongs to the one at a place, or -1. It knows nothing of strings and
// comments.
bracket_find :: proc "contextless" (at: int) -> int {
	if at < 0 || at >= g.count {
		return -1
	}
	brackets := "()[]{}"
	for i in 0 ..< len(brackets) {
		if g.text[at] != brackets[i] {
			continue
		}
		step := 1 if i % 2 == 0 else -1
		depth := 0
		for other := at; other >= 0 && other < g.count && abs(other - at) < BRACKET_BYTES; other += step {
			switch g.text[other] {
			case brackets[i]:     depth += 1
			case brackets[i ~ 1]: depth -= 1
			}
			if depth == 0 {
				return other
			}
		}
	}
	return -1
}
