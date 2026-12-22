/*
A text editor with the essentials of Helix: select first, then act. It edits one file, in one window.
The kernel gives it the text and writes it back; the desktop gives it keys and shows its picture.
Nuggets 11
*/
package edit

import "base:intrinsics"
import "lib:sys"
import "lib:font"
import "lib:keys"
import "lib:proto/window"
import edit_shared "lib:proto/edit"

Mode :: enum u8 {
	Normal,
	Insert,
	Select, // moving extends the selection
	Command, // typing after ':'
	Search, // typing after '/'
}

d: ^edit_shared.Document
w: ^window.Window
g_draw: font.Text
g_mode: Mode
g_typing: keys.State

// The selection is from the one to the other, with both characters. The cursor is on g_head.
g_anchor, g_head: int
g_column: int // where moving up and down wants to be
g_pending: u8 // 'g', if the next key completes it

g_prompt: [256]u8 // after ':' or '/'
g_prompt_count: int
g_search: [256]u8
g_search_count: int
g_yanked: [TEXT_MOST]u8
g_yanked_count: int
g_message: string // on the last line until the next key
g_dragging: bool

@(export, link_name="program_main")
program_main :: proc "c" (memory: ^edit_shared.Document) -> ! {
	d = memory
	for intrinsics.atomic_load(&d.step) != .Edit {
		sys.event_wait(window.ASKED)
	}
	w = (^window.Window)(uintptr(d) + uintptr(d.window_at))
	for intrinsics.atomic_load(&w.text_size) == 0 { // until it has a tile
		sys.event_wait(window.ASKED)
	}
	text_open(&d.text.bytes[0], int(d.size))
	view_open()
	for {
		for event in window.pop(&w.events) {
			handle(event)
		}
		if byte := keys.text_repeat(&g_typing, clock_us()); byte != 0 {
			key(byte)
		}
		view_draw()
		sys.event_wait(window.ASKED, g_typing.repeat_us)
	}
}

clock_us :: proc "contextless" () -> u64 {
	return (u64(intrinsics.read_cycle_counter()) - d.clock_start) * 1000 / d.clock_khz
}

say :: proc "contextless" (message: string) {
	g_message = message
}

handle :: proc "contextless" (event: window.Event) {
	switch event.kind {
	case .Key:
		if byte := keys.text(&g_typing, event.code, event.down, clock_us()); byte != 0 {
			key(byte)
		}
	case .Blur:
		g_typing.modifiers, g_typing.held, g_typing.repeat_us = 0, 0, 0
		g_dragging = false
	case .Close:
		quit(discard = false)
	case .Button:
		if event.code == 1 {
			g_dragging = event.down
			if event.down {
				point(event, extend = false)
			}
		}
	case .Motion:
		if g_dragging {
			point(event, extend = true)
		}
	case .Wheel:
		view_scroll(-3 * int(event.y))
	case .None:
	}
}

point :: proc "contextless" (event: window.Event, extend: bool) {
	if g_mode == .Command || g_mode == .Search {
		g_mode = .Normal
	}
	g_head = view_place(int(event.x), int(event.y))
	if !extend {
		g_anchor = g_head
	}
	g_column = column_of(g_head)
}

key :: proc "contextless" (byte: u8) {
	g_message = ""
	switch g_mode {
	case .Insert:           insert_key(byte)
	case .Command, .Search: prompt_key(byte)
	case .Normal, .Select:
		pending := g_pending
		g_pending = 0
		if pending == 'g' {
			goto_key(byte)
		} else {
			normal_key(byte)
		}
	}
}

ESCAPE :: 0x1B

// Arrows and the like come as the control codes of readline. Drivers 3.3
LEFT   :: 0x02
RIGHT  :: 0x06
DOWN   :: 0x0E
UP     :: 0x10
HOME   :: 0x01
END    :: 0x05
DELETE :: 0x04 // and Control-D
PAGE_UP :: 0x15 // Control-U

// -- Selecting --

// The selection as a range of bytes.
selected :: proc "contextless" () -> (from, to: int) {
	return min(g_anchor, g_head), next(max(g_anchor, g_head))
}

// Puts the cursor there. The selection is that one character, unless moving extends it.
move :: proc "contextless" (to: int, column := true) {
	g_head = whole(clamp(to, 0, g_count))
	if g_mode != .Select {
		g_anchor = g_head
	}
	if column {
		g_column = column_of(g_head)
	}
}

select :: proc "contextless" (from, to: int) { // up to but without `to`
	g_anchor, g_head = whole(from), whole(max(previous(to), from))
	g_column = column_of(g_head)
}

move_lines :: proc "contextless" (lines: int) {
	move(column_find(line_move(g_head, lines), g_column), column = false)
}

Class :: enum u8 {
	Space,
	Line,
	Word,
	Sign,
}

class :: proc "contextless" (at: int) -> Class {
	c, _ := character(at)
	switch c {
	case '\n', 0:                                     return .Line
	case ' ', '\t', '\r':                             return .Space
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_':  return .Word
	}
	return .Word if c >= 0x80 else .Sign
}

// Selects as Helix does: from the cursor, or from the next character if a word ends there, to just
// before the next word, or to the end of this one.
word_next :: proc "contextless" (to_end: bool) {
	from := g_head
	ends :: proc "contextless" (at: int, to_end: bool) -> bool {
		a, b := class(at), class(next(at))
		return a != b && (a != .Space && a != .Line if to_end else b != .Space)
	}
	if ends(from, to_end) {
		from = next(from)
	}
	for from < g_count && class(from) == .Line {
		from = next(from)
	}
	at := from
	for at < g_count && !ends(at, to_end) {
		at = next(at)
	}
	word_select(from, at)
}

word_previous :: proc "contextless" () {
	starts :: proc "contextless" (at: int) -> bool {
		a, b := class(previous(at)), class(at)
		return at == 0 || (a != b && b != .Space && b != .Line)
	}
	from := g_head
	if starts(from) {
		from = previous(from)
	}
	for from > 0 && class(from) == .Line {
		from = previous(from)
	}
	at := from
	for !starts(at) {
		at = previous(at)
	}
	word_select(from, at)
}

word_select :: proc "contextless" (from, at: int) {
	if g_mode != .Select {
		g_anchor = min(from, g_count)
	}
	g_head = min(at, g_count)
	g_column = column_of(g_head)
}

// Whole lines; one more if it is whole lines already.
select_lines :: proc "contextless" () {
	from, to := selected()
	start := line_start(from)
	end := min(line_end(max(previous(to), from)) + 1, g_count)
	if from == start && to == end {
		end = min(line_end(end) + 1, g_count)
	}
	select(start, end)
}

// -- Keys in normal and select mode --

normal_key :: proc "contextless" (byte: u8) {
	from, to := selected()
	switch byte {
	case 'h', LEFT:  move(previous(g_head))
	case 'l', RIGHT: move(next(g_head))
	case 'j', DOWN:  move_lines(1)
	case 'k', UP:    move_lines(-1)
	case DELETE:     move_lines(view_rows() / 2)
	case PAGE_UP:    move_lines(-view_rows() / 2)
	case HOME:       move(line_start(g_head))
	case END:        move(line_last(g_head))
	case 'w':        word_next(to_end = false)
	case 'e':        word_next(to_end = true)
	case 'b':        word_previous()
	case 'x':        select_lines()
	case '%':        select(0, g_count)
	case ';':        g_anchor = g_head
	case 'g':        g_pending = 'g'
	case 'v':        g_mode = .Normal if g_mode == .Select else .Select
	case ESCAPE:     g_mode = .Normal
	case 'i':        insert_at(from)
	case 'a':        insert_at(to)
	case 'I':        insert_at(text_start(g_head))
	case 'A':        insert_at(line_end(g_head))
	case 'o':
		g_group += 1
		line_open(line_end(g_head), g_head)
	case 'O':
		g_group += 1
		start := line_start(g_head)
		indent := text_start(g_head) - start
		if replace(start, start, "\n") {
			g_mode = .Insert
			indent_copy(start, start + 1, indent)
		}
	case 'y':
		yank(from, to)
		say("Yanked")
		g_mode = .Normal
	case 'd':
		yank(from, to)
		g_group += 1
		replace(from, to, "")
		g_mode = .Normal
		move(from)
	case 'c':
		yank(from, to)
		g_group += 1
		if from == line_start(from) && to > from && g_text[to - 1] == '\n' {
			to -= 1 // whole lines stay a line
		}
		replace(from, to, "")
		g_mode = .Insert
		move(from)
	case 'p', 'P':
		whole := g_yanked_count > 0 && g_yanked[g_yanked_count - 1] == '\n'
		at := from if byte == 'P' else to
		if whole {
			at = line_start(from) if byte == 'P' else min(line_end(max(previous(to), from)) + 1, g_count)
		}
		g_group += 1
		if whole && at == g_count && at > 0 && g_text[at - 1] != '\n' && replace(at, at, "\n") {
			at += 1
		}
		if replace(at, at, string(g_yanked[:g_yanked_count])) {
			select(at, at + g_yanked_count)
		}
		g_mode = .Normal
	case 'u': changed(undo())
	case 'U': changed(redo())
	case 'n': search(forward = true)
	case 'N': search(forward = false)
	case '/', ':':
		g_mode = .Search if byte == '/' else .Command
		g_prompt_count = 0
	}
}

goto_key :: proc "contextless" (byte: u8) {
	switch byte {
	case 'g': move(0)
	case 'e': move(line_start(max(g_count - 1, 0)))
	case 'h': move(line_start(g_head))
	case 'l': move(line_last(g_head))
	case 's': move(text_start(g_head))
	}
}

// The last character of a line, before its line feed.
line_last :: proc "contextless" (at: int) -> int {
	start, end := line_start(at), line_end(at)
	return previous(end) if end > start else end
}

// The first character of a line that is no space.
text_start :: proc "contextless" (at: int) -> int {
	at := at
	at = line_start(at)
	for class(at) == .Space {
		at += 1
	}
	return at
}

yank :: proc "contextless" (from, to: int) {
	g_yanked_count = copy(g_yanked[:], g_text[from:to])
}

changed :: proc "contextless" (from, to: int, ok: bool) {
	if !ok {
		say("Nothing there")
		return
	}
	g_mode = .Normal
	select(from, to)
}

// Finds the text of the last search from the cursor on, or back from it, and around the end. Without
// a capital letter in it, all letters are alike.
search :: proc "contextless" (forward: bool) {
	what := g_search[:g_search_count]
	exact := false
	for c in what {
		exact ||= c >= 'A' && c <= 'Z'
	}
	if len(what) == 0 || len(what) > g_count {
		say("Not found")
		return
	}
	places := g_count - len(what) + 1
	from, _ := selected()
	at := min(from, places - 1)
	next: for _ in 0 ..< places {
		at = (at + 1) % places if forward else (at + places - 1) % places
		for c, i in what {
			have := g_text[at + i]
			if !exact && have >= 'A' && have <= 'Z' {
				have += 'a' - 'A'
			}
			if have != c {
				continue next
			}
		}
		g_mode = .Normal
		select(at, at + len(what))
		return
	}
	say("Not found")
}

// -- Insert mode --

insert_at :: proc "contextless" (at: int) {
	g_mode = .Insert
	g_group += 1
	move(at)
}

// A line feed at `at`, and the indentation of the line of `like`.
line_open :: proc "contextless" (at, like: int) {
	start := line_start(like)
	indent := min(text_start(like), at) - start
	if replace(at, at, "\n") {
		g_mode = .Insert
		indent_copy(at + 1, start, indent)
	}
}

// Copies `count` bytes at `from` to `to`, and goes behind them.
indent_copy :: proc "contextless" (to, from, count: int) {
	indent: [64]u8
	n := copy(indent[:], g_text[from:][:count])
	replace(to, to, string(indent[:n]))
	move(to + n)
}

insert_key :: proc "contextless" (byte: u8) {
	byte := byte
	g_anchor = g_head // the mouse may have selected something
	switch byte {
	case ESCAPE:
		g_mode = .Normal
		return
	case LEFT:  insert_at(previous(g_head))
	case RIGHT: insert_at(next(g_head))
	case HOME:  insert_at(line_start(g_head))
	case END:   insert_at(line_end(g_head))
	case DOWN, UP:
		g_group += 1
		move_lines(1 if byte == DOWN else -1)
	case 0x08: // backspace
		before := previous(g_head)
		replace(before, g_head, "")
		move(before)
	case DELETE:
		replace(g_head, next(g_head), "")
		move(g_head)
	case '\n':
		line_open(g_head, g_head)
	case '\t', ' ' ..= '~':
		if replace(g_head, g_head, string(([^]u8)(&byte)[:1])) {
			move(g_head + 1)
		}
	}
}

// -- The last line: commands and what to search for --

prompt_key :: proc "contextless" (byte: u8) {
	switch byte {
	case ESCAPE:
		g_mode = .Normal
	case 0x08:
		if g_prompt_count == 0 {
			g_mode = .Normal
		}
		g_prompt_count = max(g_prompt_count - 1, 0)
	case '\n':
		was := g_mode
		g_mode = .Normal
		if was == .Search {
			g_search_count = copy(g_search[:], g_prompt[:g_prompt_count])
			search(forward = true)
		} else {
			command(string(g_prompt[:g_prompt_count]))
		}
	case ' ' ..= '~':
		if g_prompt_count < len(g_prompt) {
			g_prompt[g_prompt_count] = byte
			g_prompt_count += 1
		}
	}
}

command :: proc "contextless" (text: string) {
	switch text {
	case "":        return
	case "w":       save()
	case "q":       quit(discard = false)
	case "q!":      quit(discard = true)
	case "wq", "x":
		if save() {
			quit(discard = false)
		}
	case:
		line := 0
		for c in transmute([]u8)text {
			if c < '0' || c > '9' {
				say("There is no such command")
				return
			}
			line = min(line * 10 + int(c - '0'), TEXT_MOST)
		}
		move(line_move(0, line - 1))
	}
}

save :: proc "contextless" () -> bool {
	d.size = u32(g_count)
	kernel_ask(.Save)
	#partial switch d.error {
	case .None:
		say("Saved")
		g_modified = false
		return true
	case .Refused:   say("No file can be written there, or not with that name")
	case .Full:      say("The volume is full")
	case .Not_Found: say("There is no such directory")
	case:            say("The volume is damaged or the disk failed")
	}
	return false
}

quit :: proc "contextless" (discard: bool) {
	if g_modified && !discard {
		say("There are changes: ':w' saves them, ':q!' drops them")
		return
	}
	kernel_ask(.Close)
}

kernel_ask :: proc "contextless" (step: edit_shared.Step) {
	intrinsics.atomic_store(&d.step, step)
	sys.event_raise(edit_shared.KERNEL)
	for intrinsics.atomic_load(&d.step) != .Edit {
		sys.event_wait(window.ASKED)
	}
}
