/*
A text editor with the essentials of Helix: select first, then act. It edits one file, in one window,
and can reach nothing else. Services 8
*/
package edit

import "base:intrinsics"
import "lib:app"
import "lib:fmt"
import "lib:keys"
import "lib:proto"

Mode :: enum u8 {
	Normal,
	Insert,
	Select, // moving extends the selection
	Command, // typing after ':'
	Search, // typing after '/'
}

g_file: proto.Files
g_path: string
g_mode: Mode
g_typing: keys.State

// The selection is from the one to the other, with both characters. The cursor is on g_head.
g_anchor, g_head: int
g_column: int // where moving up and down wants to be
g_pending: u8 // such as 'g', if the next key completes it
g_times: int // the number that was typed before a key, or 0

g_prompt: [256]u8 // after ':' or '/'
g_prompt_count: int
g_yanked: [TEXT_MOST]u8
g_yanked_count: int
g_paste_before: bool // the selection, once what was asked for comes from the clipboard
g_message: string // on the last line until the next key
g_dragging: bool
g_dirty := true
g_last_width, g_last_height, g_last_text: u32

@(export, link_name="program_main")
program_main :: proc "c" (start: ^proto.Start) -> ! {
	app.open(start, "edit")
	if app.g_folder_count == 0 {
		proto.exit("It needs a file")
	}
	at := 0
	g_path, _ = proto.arg_next(&at)
	g_file = app.g_folders[0].files
	file_load()
	for {
		for event in proto.event_pop(&proto.g_window.events) {
			handle(event)
		}
		if byte := keys.text_repeat(&g_typing, proto.now_us()); byte != 0 {
			key(byte)
		}
		w := proto.g_window.width
		h := proto.g_window.height
		ts := proto.g_window.text_size
		msg := proto.g_start.messages.popped != intrinsics.atomic_load(&proto.g_start.messages.pushed)
		if g_dirty || msg || w != g_last_width || h != g_last_height || ts != g_last_text {
			g_dirty, g_last_width, g_last_height, g_last_text = false, w, h, ts
			view_draw()
		}
		proto.wake_wait(g_typing.repeat_us)
	}
}

status_set :: proc "contextless" (message: string) {
	g_message = message
}

handle :: proc "contextless" (event: proto.Event) {
	#partial switch event.kind {
	case .Key:
		if byte := keys.text(&g_typing, event.code, event.down, proto.now_us()); byte != 0 {
			key(byte)
		}
	case .Blur:
		keys.release(&g_typing)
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
		g_dirty = true
	case .Paste:
		text := string(proto.clip_pasted())
		if g_mode == .Insert {
			insert(text)
		} else {
			paste(text, g_paste_before)
		}
		g_paste_before = false
		g_dirty = true
	}
}

point :: proc "contextless" (event: proto.Event, extend: bool) {
	if g_mode == .Command || g_mode == .Search {
		g_mode = .Normal
	}
	g_head = view_place(int(event.x), int(event.y))
	if !extend {
		g_anchor = g_head
	}
	g_column = column_of(g_head)
	g_dirty = true
}

key :: proc "contextless" (byte: u8) {
	g_dirty = true
	g_message = ""
	switch g_mode {
	case .Insert:           insert_key(byte)
	case .Command, .Search: prompt_key(byte)
	case .Normal, .Select:
		pending := g_pending
		g_pending = 0
		if pending == 0 && (byte >= '1' && byte <= '9' || byte == '0' && g_times > 0) {
			g_times = min(g_times * 10 + int(byte - '0'), TEXT_MOST)
			return
		}
		switch pending {
		case 'g':                goto_key(byte)
		case 'Z':                close_key(byte)
		case ' ':                space_key(byte)
		case 'f', 't', 'F', 'T': character_select(pending, byte, g_times)
		case:                    normal_keys(byte)
		}
		if g_pending == 0 {
			g_times = 0
		}
	}
}

// A key as often as the number before it says, or until it changes nothing, or takes too long.
normal_keys :: proc "contextless" (byte: u8) {
	times := 1
	switch byte {
	case 'h', 'l', 'w', 'e', 'b', 'x', 'n', 'N', 'u', 'U', keys.LEFT, keys.RIGHT, keys.DELETE, keys.CONTROL_U:
		times = max(g_times, 1)
	}
	end_us := proto.now_us() + SEARCH_US
	for _ in 0 ..< times {
		was := [?]int{g_anchor, g_head, g_count, g_undo_last}
		normal_key(byte)
		if was == {g_anchor, g_head, g_count, g_undo_last} || proto.now_us() > end_us {
			break
		}
	}
}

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
	case 'h', keys.LEFT:  move(previous(g_head))
	case 'l', keys.RIGHT: move(next(g_head))
	case 'j', keys.DOWN:  move_lines(max(g_times, 1))
	case 'k', keys.UP:    move_lines(-max(g_times, 1))
	case keys.DELETE:     move_lines(view_rows() / 2)
	case keys.CONTROL_U:  move_lines(-view_rows() / 2)
	case keys.HOME:       move(line_start(g_head))
	case keys.END:        move(line_last(g_head))
	case 'w':             word_next(to_end = false)
	case 'e':             word_next(to_end = true)
	case 'b':             word_previous()
	case 'x':             select_lines()
	case '%':             select(0, g_count)
	case ';':             g_anchor = g_head
	case 'g', 'Z', ' ', 'f', 't', 'F', 'T':
		g_pending = byte
	case 'G':
		if g_times > 0 {
			goto_key('g')
		} else {
			goto_key('e')
		}
	case 'v':             g_mode = .Normal if g_mode == .Select else .Select
	case keys.ESCAPE:     g_mode, g_marking = .Normal, false
	case 'i':             insert_at(from)
	case 'a':             insert_at(to)
	case 'I':             insert_at(text_start(g_head))
	case 'A':             insert_at(line_end(g_head))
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
		status_set("Yanked")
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
		paste(string(g_yanked[:g_yanked_count]), byte == 'P')
	case 'u': changed(undo())
	case 'U': changed(redo())
	case 'n': search(forward = true)
	case 'N': search(forward = false)
	case '/', ':':
		g_mode = .Search if byte == '/' else .Command
		g_prompt_count = 0
	}
}

// Puts text next to the selection; whole lines go between lines.
paste :: proc "contextless" (text: string, before: bool) {
	from, to := selected()
	at := from if before else to
	whole := len(text) > 0 && text[len(text) - 1] == '\n'
	if whole {
		at = line_start(from) if before else min(line_end(max(previous(to), from)) + 1, g_count)
	}
	g_group += 1
	if whole && at == g_count && at > 0 && g_text[at - 1] != '\n' && replace(at, at, "\n") {
		at += 1
	}
	g_mode = .Normal
	if replace(at, at, text) {
		select(at, at + len(text))
	}
}

close_key :: proc "contextless" (byte: u8) {
	switch byte {
	case 'Z':
		if save() {
			quit(discard = false)
		}
	case 'Q': quit(discard = true)
	}
}

// The clipboard that all programs share.
space_key :: proc "contextless" (byte: u8) {
	switch byte {
	case 'y':
		from, to := selected()
		proto.clip_copy(g_text[from:to])
		status_set("Copied")
		g_mode = .Normal
	case 'p', 'P':
		g_paste_before = byte == 'P'
		proto.clip_request()
	}
}

goto_key :: proc "contextless" (byte: u8) {
	switch byte {
	case 'g': move(line_move(0, g_times - 1))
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
		status_set("Nothing there")
		return
	}
	g_mode = .Normal
	select(from, to)
}

// -- Insert mode --

insert_at :: proc "contextless" (at: int) {
	g_mode = .Insert
	g_group += 1
	move(at)
}

// A line feed at `at`, and the indentation of the line of `like`; one more behind an opening bracket.
line_open :: proc "contextless" (at, like: int) {
	start := line_start(like)
	indent := min(text_start(like), at) - start
	last := at - 1
	for last > start && class(last) == .Space {
		last -= 1
	}
	opened := last >= start && proto.has("([{", g_text[last]) && (at == g_count || !proto.has(")]}", g_text[at]))
	if replace(at, at, "\n") {
		g_mode = .Insert
		indent_copy(at + 1, start, indent)
		if opened {
			insert("    " if indent > 0 && g_text[start] == ' ' else "\t")
		}
	}
}

// The closing bracket before the cursor, if it is the first in its line, goes below the start of the line
// with the opening one.
bracket_align :: proc "contextless" () {
	at := g_head - 1
	start, other := line_start(at), bracket_find(at)
	if other < 0 || other >= start || text_start(at) != at {
		return
	}
	like := line_start(other)
	indent: [64]u8
	n := copy(indent[:], g_text[like:text_start(other)])
	if string(indent[:n]) != string(g_text[start:at]) && replace(start, at, string(indent[:n])) {
		move(start + n + 1)
	}
}

// Copies `count` bytes at `from` to `to`, and goes behind them.
indent_copy :: proc "contextless" (to, from, count: int) {
	indent: [64]u8
	n := copy(indent[:], g_text[from:][:count])
	replace(to, to, string(indent[:n]))
	move(to + n)
}

// Puts text before the cursor.
insert :: proc "contextless" (text: string) {
	if replace(g_head, g_head, text) {
		move(g_head + len(text))
	}
}

insert_key :: proc "contextless" (byte: u8) {
	byte := byte
	g_anchor = g_head // the mouse may have selected something
	switch byte {
	case keys.ESCAPE:
		g_mode = .Normal
		return
	case keys.LEFT:  insert_at(previous(g_head))
	case keys.RIGHT: insert_at(next(g_head))
	case keys.HOME:  insert_at(line_start(g_head))
	case keys.END:   insert_at(line_end(g_head))
	case keys.DOWN, keys.UP:
		g_group += 1
		move_lines(1 if byte == keys.DOWN else -1)
	case keys.BACKSPACE:
		before := previous(g_head)
		replace(before, g_head, "")
		move(before)
	case keys.DELETE:
		replace(g_head, next(g_head), "")
		move(g_head)
	case '\n':
		line_open(g_head, g_head)
	case '\t', ' ' ..= '~':
		insert(string(([^]u8)(&byte)[:1]))
		if byte == ')' || byte == ']' || byte == '}' {
			bracket_align()
		}
	}
}

// -- The last line: commands and what to search for --

prompt_key :: proc "contextless" (byte: u8) {
	defer if g_mode == .Search { // what it matches so far is marked at once
		pattern_set(string(g_prompt[:g_prompt_count]))
	}
	switch byte {
	case keys.ESCAPE:
		g_mode, g_marking = .Normal, false
	case keys.BACKSPACE:
		if g_prompt_count == 0 {
			g_mode, g_marking = .Normal, false
		}
		g_prompt_count = max(g_prompt_count - 1, 0)
	case '\n':
		was := g_mode
		g_mode = .Normal
		if was == .Search {
			if g_prompt_count == 0 { // the last one again
				g_marking = false
			} else if error := pattern_set(string(g_prompt[:g_prompt_count])); error != "" {
				status_set(error)
				return
			} else {
				g_search_count = copy(g_search[:], g_prompt[:g_prompt_count])
			}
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
		line, ok := fmt.parse_u64(text)
		if !ok {
			status_set("There is no such command")
			return
		}
		move(line_move(0, int(min(line, TEXT_MOST)) - 1))
	}
}

file_load :: proc "contextless" () {
	text_open()
	language_set(g_path)
	error := proto.fs_call(&g_file, .Open)
	size := int(min(g_file.channel.size, TEXT_MOST + 1))
	#partial switch error {
	case .Not_Found: status_set("A new file")
	case .None:
		if g_file.channel.is_directory {
			proto.exit("That is a folder")
		}
		if size > TEXT_MOST {
			proto.exit("The file is larger than 4 MiB")
		}
		for g_count < size {
			data: []u8
			data, error = proto.fs_read(&g_file, u64(g_count))
			if error != .None || len(data) == 0 {
				proto.exit(proto.fs_error_text(.Broken))
			}
			g_count += copy(g_text[g_count:TEXT_MOST], data)
		}
	case:
		proto.exit(proto.fs_error_text(error))
	}
}

// The file on the disk stays as it was until the new one is complete.
save :: proc "contextless" () -> bool {
	error := proto.fs_call(&g_file, .Create)
	if error == .None {
		for at := 0; error == .None; {
			c := g_file.channel
			count := copy(c.data.bytes[:], g_text[at:g_count])
			c.count = u32(count)
			error = proto.fs_call(&g_file, .Write)
			at += count
			if count < proto.FILE_BYTES {
				break
			}
		}
		end := proto.fs_call(&g_file, .Keep if error == .None else .Forget)
		error = end if error == .None else error
	}
	if error != .None {
		status_set(proto.fs_error_text(error))
		return false
	}
	status_set("Saved")
	g_modified = false
	return true
}

quit :: proc "contextless" (discard: bool) {
	if g_modified && !discard {
		status_set("There are changes: ':w' saves them, ':q!' drops them")
		return
	}
	proto.exit()
}
