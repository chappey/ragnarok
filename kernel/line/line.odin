/*
Edits one line of text with the keys of readline, and remembers earlier lines.
Others feed keys to edit, call draw after each, and read text when it says Done.

A key is one byte: a character, a control code as readline names it, or a
character plus ALT. Arrows and the like arrive as the control code that does the
same. Nothing here knows where keys come from or where the text is shown.
*/
package line

BYTES_MOST :: 64 // with a short prompt, one row on the smallest screen
@(private)
LINES_MOST :: 16 // our choice

ALT :: u8(0x80)
@(private)
CONTROL :: u8(0x1F) // what a letter keeps of itself together with Control

Result :: enum u8 {
	None,
	Done, // text is complete
	Cancelled,
	Clear, // asks for an empty screen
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
	shown:      Text, // what draw has put out
	shown_at:   int,
}

text :: proc "contextless" (e: ^Editor) -> string {
	return string(e.bytes[:e.count])
}

// Starts an empty line. Call it after printing the prompt.
begin :: proc "contextless" (e: ^Editor) {
	e.count, e.at = 0, 0
	e.looking = e.lines
	redraw(e)
}

// Makes the next draw put out everything, for a prompt that was printed anew.
redraw :: proc "contextless" (e: ^Editor) {
	e.shown.count, e.shown_at = 0, 0
}

edit :: proc "contextless" (e: ^Editor, key: u8) -> Result {
	switch key {
	case '\r', '\n':
		e.at = e.count
		remember(e)
		return .Done
	case CONTROL & 'C': return .Cancelled
	case CONTROL & 'L': return .Clear
	case CONTROL & 'A': e.at = 0
	case CONTROL & 'E': e.at = e.count
	case CONTROL & 'B': e.at = max(e.at - 1, 0)
	case CONTROL & 'F': e.at = min(e.at + 1, e.count)
	case ALT | 'b':    e.at = word_start(e)
	case ALT | 'f':    e.at = word_end(e)
	case CONTROL & 'H', 0x7F:
		if e.at > 0 {
			remove(e, e.at - 1, e.at)
		}
	case CONTROL & 'D':
		if e.at < e.count {
			remove(e, e.at, e.at + 1)
		}
	case CONTROL & 'K': kill(e, e.at, e.count)
	case CONTROL & 'U': kill(e, 0, e.at)
	case CONTROL & 'W', ALT | (CONTROL & 'H'), ALT | 0x7F:
		kill(e, word_start(e), e.at)
	case ALT | 'd':    kill(e, e.at, word_end(e))
	case CONTROL & 'Y':
		for c in e.killed.bytes[:e.killed.count] {
			insert(e, c)
		}
	case CONTROL & 'T':
		if e.at > 0 && e.count > 1 {
			e.at = min(e.at + 1, e.count)
			e.bytes[e.at - 1], e.bytes[e.at - 2] = e.bytes[e.at - 2], e.bytes[e.at - 1]
		}
	case CONTROL & 'P': look(e, e.looking - 1)
	case CONTROL & 'N': look(e, e.looking + 1)
	case ' ' ..= '~':  insert(e, key)
	}
	return .None
}

// Puts out what changed since the last call, as characters and backspaces only.
draw :: proc "contextless" (e: ^Editor, put: proc "contextless" (c: u8)) {
	same := 0
	for same < min(e.count, e.shown.count) && e.bytes[same] == e.shown.bytes[same] {
		same += 1
	}
	if same < max(e.count, e.shown.count) {
		draw_move(e, same, put)
		for c in e.bytes[same:e.count] {
			put(c)
		}
		for _ in e.count ..< e.shown.count {
			put(' ')
		}
		e.shown_at = max(e.count, e.shown.count)
		e.shown = e.line
	}
	draw_move(e, e.at, put)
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
