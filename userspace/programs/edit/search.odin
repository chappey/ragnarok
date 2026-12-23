package edit

import "lib:ipc"
import "lib:keys"
import "lib:pattern"

// Finding things: a pattern in the whole text, a character in the line, the other one of two brackets.

SEARCH_US     :: u64(1_000_000) // our choice: nobody waits longer for a key
MARKING_US    :: u64(50_000) // our choice: of a picture, for marking matches
MARKED_BYTES  :: 4096 // our choice: of a line, in which matches are marked
BRACKET_BYTES :: 256 * 1024 // our choice: how far away the other one is looked for

g_search: [256]u8 // the last pattern that was looked for
g_search_count: int
g_pattern: pattern.Pattern
g_machine: pattern.Machine
g_marking: bool // g_pattern is good, and what it matches is marked

// Returns what is wrong with the pattern. Without a capital letter in it, all letters are alike.
pattern_set :: proc "contextless" (text: string) -> (error: pattern.Error) {
	exact, escaped := false, false
	for i in 0 ..< len(text) {
		exact ||= !escaped && text[i] >= 'A' && text[i] <= 'Z'
		escaped = !escaped && text[i] == '\\'
	}
	error = pattern.compile(&g_pattern, text, any_case = !exact)
	g_marking = error == .None && text != ""
	return
}

// Selects the next match that begins behind the start of the selection, or the one before it, and goes on
// at the other end of the text. A match is never longer than a line.
search :: proc "contextless" (forward: bool) {
	if !g_marking {
		pattern_set(string(g_search[:g_search_count]))
	}
	if !g_marking {
		status_set("There is nothing to look for")
		return
	}
	from, _ := selected()
	from = min(from, g_count)
	first, end_us := line_start(from), ipc.now_us() + SEARCH_US
	line, wrapped := first, false
	for ipc.now_us() < end_us {
		end := line_end(line)
		at, to: int
		ok: bool
		if forward {
			at, to, ok = match_next(line, end, next(from) if line == first && !wrapped else line)
		} else {
			at, to, ok = match_last(line, end, from if line == first && !wrapped else g_count + 1, end_us)
		}
		if ipc.now_us() >= end_us {
			break
		}
		if ok {
			g_mode = .Normal
			select(at, to)
			return
		}
		if wrapped && line == first {
			status_set("Not found")
			return
		}
		switch {
		case forward && end < g_count: line = end + 1
		case forward:                  line, wrapped = 0, true
		case line > 0:                 line = line_start(line - 1)
		case:                          line, wrapped = line_start(g_count), true
		}
	}
	status_set("That takes too long")
}

// The first match in a line that begins at `from` or later.
match_next :: proc "contextless" (line, end, from: int) -> (at, to: int, ok: bool) {
	found := pattern.find(&g_pattern, &g_machine, g_text[line:end], from - line) or_return
	return line + int(found[0]), line + int(found[1]), true
}

// The last one that begins before `limit`.
match_last :: proc "contextless" (line, end, limit: int, end_us: u64) -> (at, to: int, ok: bool) {
	text := g_text[line:end]
	for from := 0; ipc.now_us() < end_us; {
		match := pattern.find(&g_pattern, &g_machine, text, from) or_break
		if line + int(match[0]) >= limit {
			break
		}
		at, to, ok = line + int(match[0]), line + int(match[1]), true
		from = pattern.after(text, match)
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

// Selects from the cursor to a character further on in the line (f), or to just before it (t), or back
// (F and T).
character_select :: proc "contextless" (how, key: keys.Key, times: int) {
	if key != '\t' && (key < ' ' || key > '~') {
		return
	}
	wanted := u8(key)
	start, end := line_start(g_head), line_end(g_head)
	till := how == 't' || how == 'T'
	left := max(times, 1)
	at := g_head
	if how == 'f' || how == 't' {
		if till && next(at) < end && g_text[next(at)] == wanted { // it is there already, so go on
			at = next(at)
		}
		for left > 0 && next(at) < end {
			at = next(at)
			left -= 1 if g_text[at] == wanted else 0
		}
		at = previous(at) if till else at
	} else {
		if till && at > start && g_text[previous(at)] == wanted {
			at = previous(at)
		}
		for left > 0 && at > start {
			at = previous(at)
			left -= 1 if g_text[at] == wanted else 0
		}
		at = next(at) if till else at
	}
	if left > 0 {
		status_set("Not in this line")
		return
	}
	word_select(g_head, at)
}

// The place of the bracket that belongs to the one at a place, or -1. It knows nothing of strings and
// comments.
bracket_find :: proc "contextless" (at: int) -> int {
	if at < 0 || at >= g_count {
		return -1
	}
	brackets := "()[]{}"
	for i in 0 ..< len(brackets) {
		if g_text[at] != brackets[i] {
			continue
		}
		step := 1 if i % 2 == 0 else -1
		depth := 0
		for other := at; other >= 0 && other < g_count && abs(other - at) < BRACKET_BYTES; other += step {
			switch g_text[other] {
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
