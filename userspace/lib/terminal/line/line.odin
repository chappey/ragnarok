/*
Edits one line of text with the keys of readline, and remembers earlier lines. Others feed keys to
edit, call draw after each, and read text when it says Done. Nothing here knows where keys come from
or where the text is shown.
*/
package line

import "lib:ui/keys"

BYTES_MOST :: 256 // our choice
@(private)
LINES_MOST :: 256 // our choice

Result :: enum u8 {
	None,
	Done, // text is complete
	Cancelled,
	Clear, // asks for an empty screen
	End, // Ctrl+D on an empty line
}

Text :: struct {
	bytes: [BYTES_MOST]u8,
	count: int,
}

Editor :: struct {
	using line: Text,
	at:         int, // where the next character goes
	killed:     Text,
	history:    [LINES_MOST]Text, // a line's number, wrapped, is its place
	lines:      int, // number of the next line
	looking:    int, // number of the line on show; `lines` is the new one
	draft:      Text, // the new one, while an older one is on show
	shown:      View, // what draw has put out
	shown_at:   int,
	// While looking for an older line by a part of it
	searching:  bool,
	missing:    bool, // no line further back has it
	query:      Text,
	found:      int, // number of the line on show, or where to look from
	origin:     Text, // the line on show before
	began:      int, // number of that line
}

// In front of what is looked for, and SEARCH_CLOSE behind it
@(private)
SEARCH_OPEN    :: "(search: "
@(private)
SEARCH_MISSING :: "(nothing older: "
@(private)
SEARCH_CLOSE   :: ") "

// A line, and in front of it what is looked for.
@(private)
View :: struct {
	bytes: [max(len(SEARCH_OPEN), len(SEARCH_MISSING)) + BYTES_MOST + len(SEARCH_CLOSE) + BYTES_MOST]u8,
	count: int,
}

text :: proc "contextless" (e: ^Editor) -> string {
	return string(e.bytes[:e.count])
}

// Starts an empty line. Call it after printing the prompt.
begin :: proc "contextless" (e: ^Editor) {
	e.count, e.at = 0, 0
	e.looking = e.lines
	e.searching = false
	redraw(e)
}

// Makes the next draw put out everything, for a prompt that was printed anew.
redraw :: proc "contextless" (e: ^Editor) {
	e.shown.count, e.shown_at = 0, 0
}

edit :: proc "contextless" (e: ^Editor, key: keys.Key) -> Result {
	if e.searching && search_key(e, key) {
		return .None
	}
	switch key {
	case keys.ENTER, keys.CONTROL | 'j', keys.CONTROL | 'm':
		e.at = e.count
		remember(e)
		return .Done
	case keys.CONTROL | 'c':                        return .Cancelled
	case keys.CONTROL | 'l':                        return .Clear
	case keys.CONTROL | 'a', keys.HOME:             e.at = 0
	case keys.CONTROL | 'e', keys.END:              e.at = e.count
	case keys.CONTROL | 'b', keys.LEFT:             e.at = max(e.at - 1, 0)
	case keys.CONTROL | 'f', keys.RIGHT:            e.at = min(e.at + 1, e.count)
	case keys.ALT | 'b', keys.CONTROL | keys.LEFT:  e.at = word_start(e)
	case keys.ALT | 'f', keys.CONTROL | keys.RIGHT: e.at = word_end(e)
	case keys.BACKSPACE, keys.CONTROL | 'h':
		if e.at > 0 {
			remove(e, e.at - 1, e.at)
		}
	case keys.DELETE:
		if e.at < e.count {
			remove(e, e.at, e.at + 1)
		}
	case keys.CONTROL | 'd':
		if e.count == 0 {
			return .End
		}
		if e.at < e.count {
			remove(e, e.at, e.at + 1)
		}
	case keys.CONTROL | 'k': kill(e, e.at, e.count)
	case keys.CONTROL | 'u': kill(e, 0, e.at)
	case keys.CONTROL | 'w', keys.ALT | keys.BACKSPACE, keys.CONTROL | keys.BACKSPACE:
		kill(e, word_start(e), e.at)
	case keys.ALT | 'd': kill(e, e.at, word_end(e))
	case keys.CONTROL | 'y':
		for c in e.killed.bytes[:e.killed.count] {
			insert(e, c)
		}
	case keys.CONTROL | 't':
		if e.at > 0 && e.count > 1 {
			e.at = min(e.at + 1, e.count)
			e.bytes[e.at - 1], e.bytes[e.at - 2] = e.bytes[e.at - 2], e.bytes[e.at - 1]
		}
	case keys.CONTROL | 'p', keys.UP:   look(e, e.looking - 1)
	case keys.CONTROL | 'n', keys.DOWN: look(e, e.looking + 1)
	case keys.CONTROL | 'r':            search_begin(e)
	case ' ' ..= '~':                   insert(e, u8(key))
	}
	return .None
}

// Puts out what changed since the last call, as characters and backspaces only.
draw :: proc "contextless" (e: ^Editor, put: proc "contextless" (c: u8)) {
	v: View
	if e.searching {
		v.count = copy(v.bytes[:], SEARCH_MISSING if e.missing else SEARCH_OPEN)
		v.count += copy(v.bytes[v.count:], e.query.bytes[:e.query.count])
		v.count += copy(v.bytes[v.count:], SEARCH_CLOSE)
	}
	at := v.count + e.at
	v.count += copy(v.bytes[v.count:], e.bytes[:e.count])
	same := 0
	for same < min(v.count, e.shown.count) && v.bytes[same] == e.shown.bytes[same] {
		same += 1
	}
	if same < max(v.count, e.shown.count) {
		draw_move(e, same, put)
		for c in v.bytes[same:v.count] {
			put(c)
		}
		for _ in v.count ..< e.shown.count {
			put(' ')
		}
		e.shown_at = max(v.count, e.shown.count)
		e.shown = v
	}
	draw_move(e, at, put)
}

// Puts `with` in place of what is from `from` up to the cursor. False if there is no room.
replace :: proc "contextless" (e: ^Editor, from: int, with: string) -> bool {
	if e.count - (e.at - from) + len(with) > len(e.bytes) {
		return false
	}
	remove(e, from, e.at)
	for i in 0 ..< len(with) {
		insert(e, with[i])
	}
	return true
}

@(private)
search_begin :: proc "contextless" (e: ^Editor) {
	if e.looking == e.lines {
		e.draft = e.line
	}
	e.searching, e.missing = true, false
	e.origin, e.began = e.line, e.looking
	e.query.count, e.found = 0, e.lines - 1
}

// False if the key ends the search and does what it always does, with the line that was found.
@(private)
search_key :: proc "contextless" (e: ^Editor, key: keys.Key) -> bool {
	switch key {
	case keys.CONTROL | 'r':
		search(e, e.found - 1, other = true)
	case keys.BACKSPACE, keys.CONTROL | 'h': // looks from the newest again
		e.query.count = max(e.query.count - 1, 0)
		search(e, e.lines - 1)
	case ' ' ..= '~':
		if e.query.count < len(e.query.bytes) {
			e.query.bytes[e.query.count] = u8(key)
			e.query.count += 1
		}
		search(e, e.found)
	case keys.CONTROL | 'g', keys.ESCAPE:
		e.line, e.at, e.looking = e.origin, e.origin.count, e.began
		e.searching = false
	case:
		e.searching = false
		return false
	}
	return true
}

// Shows the newest line up to number `from` that has the query in it, or the newest `other` than now.
@(private)
search :: proc "contextless" (e: ^Editor, from: int, other := false) {
	query := e.query.bytes[:e.query.count]
	e.missing = false
	if len(query) == 0 {
		e.found = e.lines - 1
		e.line, e.at, e.looking = e.origin, e.origin.count, e.began
		return
	}
	for number := from; number >= max(e.lines - LINES_MOST, 0); number -= 1 {
		older := &e.history[number % LINES_MOST]
		if other && string(older.bytes[:older.count]) == text(e) {
			continue
		}
		for at in 0 ..= older.count - len(query) {
			if string(older.bytes[at:][:len(query)]) == string(query) {
				e.line, e.at, e.looking, e.found = older^, at, number, number
				return
			}
		}
	}
	e.missing = true
}

// Going right means printing what is already there.
@(private)
draw_move :: proc "contextless" (e: ^Editor, to: int, put: proc "contextless" (c: u8)) {
	for ; e.shown_at > to; e.shown_at -= 1 {
		put('\b')
	}
	for ; e.shown_at < to; e.shown_at += 1 {
		put(e.shown.bytes[e.shown_at])
	}
}

@(private)
insert :: proc "contextless" (e: ^Editor, c: u8) {
	if e.count == len(e.bytes) {
		return
	}
	copy(e.bytes[e.at + 1:], e.bytes[e.at:e.count])
	e.bytes[e.at] = c
	e.at += 1
	e.count += 1
}

@(private)
remove :: proc "contextless" (e: ^Editor, from, to: int) {
	copy(e.bytes[from:], e.bytes[to:e.count])
	e.count -= to - from
	e.at = from
}

@(private)
kill :: proc "contextless" (e: ^Editor, from, to: int) {
	if from < to {
		e.killed.count = copy(e.killed.bytes[:], e.bytes[from:to])
		remove(e, from, to)
	}
}

@(private)
word_start :: proc "contextless" (e: ^Editor) -> int {
	at := e.at
	for at > 0 && e.bytes[at - 1] == ' ' {
		at -= 1
	}
	for at > 0 && e.bytes[at - 1] != ' ' {
		at -= 1
	}
	return at
}

@(private)
word_end :: proc "contextless" (e: ^Editor) -> int {
	at := e.at
	for at < e.count && e.bytes[at] == ' ' {
		at += 1
	}
	for at < e.count && e.bytes[at] != ' ' {
		at += 1
	}
	return at
}

// Keeps the line, unless it is empty or the same as the one before.
@(private)
remember :: proc "contextless" (e: ^Editor) {
	if e.count == 0 {
		return
	}
	if e.lines > 0 {
		last := &e.history[(e.lines - 1) % LINES_MOST]
		if string(last.bytes[:last.count]) == text(e) {
			return
		}
	}
	e.history[e.lines % LINES_MOST] = e.line
	e.lines += 1
}

@(private)
look :: proc "contextless" (e: ^Editor, number: int) {
	if number < max(e.lines - LINES_MOST, 0) || number > e.lines {
		return
	}
	if e.looking == e.lines {
		e.draft = e.line
	}
	e.looking = number
	e.line = e.draft if number == e.lines else e.history[number % LINES_MOST]
	e.at = e.count
}
