/*
A text editor with the essentials of Helix: select first, then act. It edits the files that it was given, each in
a tab, and can reach nothing else. Services 8
*/
package edit

import "base:intrinsics"
import "lib:app"
import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:pattern"
import "lib:settings"

Mode :: enum u8 {
	Normal,
	Insert,
	Select, // moving extends the selection
	Command, // typing after ':'
	Search, // typing after '/'
	Line, // typing the number of a line
	Open, // typing a path
	Find, // typing what to replace
	With, // typing what to put in its place
	Ask, // whether to replace the match that is selected
}

g_mode: Mode
g_typing: keys.State

g_typed: bool // something, since insert mode began or the cursor moved in it
g_pending: keys.Key // such as 'g', if the next key completes it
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
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "edit")
	ipc.drop_accept(.Writes)
	if app.g_folder_count == 0 {
		ipc.exit("It needs a file")
	}
	tabs_open()
	for {
		g_dirty |= settings.follow(&g_typing)
		for event in ipc.event_pop(&ipc.g_window.events) {
			handle(event)
		}
		disk_follow()
		if pressed := keys.take_repeat(&g_typing, ipc.now_us()); pressed != 0 {
			key(pressed)
		}
		w := ipc.g_window.width
		h := ipc.g_window.height
		ts := ipc.g_window.text_size
		msg := ipc.g_start.messages.popped != intrinsics.atomic_load(&ipc.g_start.messages.pushed)
		if g_dirty || msg || w != g_last_width || h != g_last_height || ts != g_last_text {
			g_dirty, g_last_width, g_last_height, g_last_text = false, w, h, ts
			view_draw()
		}
		ipc.wake_wait(g_typing.repeat_us)
	}
}

status_set :: proc "contextless" (message: string) {
	g_message = message
}

handle :: proc "contextless" (event: ipc.Event) {
	#partial switch event.kind {
	case .Key:
		if pressed := keys.take(&g_typing, event.code, event.down, ipc.now_us()); pressed != 0 {
			key(pressed)
		}
	case .Blur:
		keys.release(&g_typing)
		g_dragging = false
	case .Close: tabs_close()
	case .Button:
		if tab := bar_place(int(event.x), int(event.y)); tab >= 0 && event.down && event.code <= 3 {
			tab_show(tab)
			if event.code != 1 { // the wheel or the right one
				tab_close(discard = false)
			}
		} else if event.code == 1 {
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
	case .Drop: files_drop()
	case .Paste:
		text := string(ipc.clip_pasted())
		if g_mode in PROMPTS {
			for i in 0 ..< len(text) {
				if text[i] >= ' ' && text[i] != 0x7F {
					prompt_put(text[i])
				}
			}
		} else if g_mode == .Insert {
			g.group += 1
			insert(text)
			g.group += 1
		} else {
			paste(text, g_paste_before)
		}
		g_paste_before = false
		g_dirty = true
	}
}

point :: proc "contextless" (event: ipc.Event, extend: bool) {
	if g_mode in PROMPTS || g_mode == .Ask {
		g_mode = .Normal
	}
	g_typed = false
	g.head = view_place(int(event.x), int(event.y))
	if !extend {
		g.anchor = g.head
	}
	g.column = column_of(g.head)
	g_dirty = true
}

key :: proc "contextless" (pressed: keys.Key) {
	g_dirty = true
	g_message = ""
	if control_key(pressed) {
		return
	}
	switch g_mode {
	case .Insert: insert_key(pressed)
	case .Ask:    ask_key(pressed)
	case .Command, .Search, .Line, .Open, .Find, .With:
		prompt_key(pressed)
	case .Normal, .Select:
		pending := g_pending
		g_pending = 0
		if pending == 0 && (pressed >= '1' && pressed <= '9' || pressed == '0' && g_times > 0) {
			g_times = min(g_times * 10 + int(pressed - '0'), TEXT_MOST)
			return
		}
		switch pending {
		case 'g':                goto_key(pressed)
		case 'Z':                close_key(pressed)
		case ' ':                space_key(pressed)
		case 'f', 't', 'F', 'T': character_select(pending, pressed, g_times)
		case:                    normal_keys(pressed)
		}
		if g_pending == 0 {
			g_times = 0
		}
	}
}

// The keys that do the same in every mode.
control_key :: proc "contextless" (pressed: keys.Key) -> bool {
	shift := g_typing.modifiers & keys.SHIFT_BITS != 0
	switch pressed {
	case keys.CONTROL | keys.TAB: tab_show((g_tab + (g_tab_count - 1 if shift else 1)) % g_tab_count)
	case keys.CONTROL | 't':
		if !has_folder() {
			status_set("Drop a file here, or start the editor with a folder too")
			return true
		}
		prompt_begin(.Open)
	case keys.CONTROL | 'w': tab_close(discard = false)
	case keys.CONTROL | 's': save()
	case keys.CONTROL | 'g': prompt_begin(.Line)
	case keys.CONTROL | 'h': prompt_begin(.Find)
	case keys.CONTROL | 'z': undo_key(again = shift)
	case keys.CONTROL | 'y': undo_key(again = true)
	case keys.CONTROL | 'v': ipc.clip_request()
	case keys.CONTROL | '/': comment_change()
	case keys.CONTROL | 'd':
		if !shift {
			return false
		}
		lines_repeat()
	case: return false
	}
	return true
}

// Undo in insert mode stays there.
undo_key :: proc "contextless" (again: bool) {
	inserting := g_mode == .Insert
	from, to: int
	ok: bool
	if again {
		from, to, ok = redo()
	} else {
		from, to, ok = undo()
	}
	changed(from, to, ok)
	if inserting {
		insert_at(to if ok else g.head)
	}
}

// A key as often as the number before it says, or until it changes nothing, or takes too long.
normal_keys :: proc "contextless" (pressed: keys.Key) {
	times := 1
	switch pressed {
	case 'h', 'l', 'w', 'e', 'b', 'x', 'n', 'N', 'u', 'U', keys.LEFT, keys.RIGHT, keys.CONTROL | 'd', keys.CONTROL | 'u':
		times = max(g_times, 1)
	}
	end_us := ipc.now_us() + SEARCH_US
	for _ in 0 ..< times {
		was := [?]int{g.anchor, g.head, g.count, g.undo_last}
		normal_key(pressed)
		if was == {g.anchor, g.head, g.count, g.undo_last} || ipc.now_us() > end_us {
			break
		}
	}
}

// -- Selecting --

// The selection as a range of bytes.
selected :: proc "contextless" () -> (from, to: int) {
	return min(g.anchor, g.head), next(max(g.anchor, g.head))
}

// Puts the cursor there. The selection is that one character, unless moving extends it.
move :: proc "contextless" (to: int, column := true) {
	g.head = whole(clamp(to, 0, g.count))
	if g_mode != .Select {
		g.anchor = g.head
	}
	if column {
		g.column = column_of(g.head)
	}
}

select :: proc "contextless" (from, to: int) { // up to but without `to`
	g.anchor, g.head = whole(from), whole(max(previous(to), from))
	g.column = column_of(g.head)
}

move_lines :: proc "contextless" (lines: int) {
	move(column_find(line_move(g.head, lines), g.column), column = false)
}

Class :: enum u8 {
	Space,
	Line,
	Word,
	Sign,
}

class :: proc "contextless" (at: int) -> Class {
	c, _ := character(at)
	return class_of(c)
}

class_of :: proc "contextless" (c: rune) -> Class {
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
	from := g.head
	ends :: proc "contextless" (at: int, to_end: bool) -> bool {
		a, b := class(at), class(next(at))
		return a != b && (a != .Space && a != .Line if to_end else b != .Space)
	}
	if ends(from, to_end) {
		from = next(from)
	}
	for from < g.count && class(from) == .Line {
		from = next(from)
	}
	at := from
	for at < g.count && !ends(at, to_end) {
		at = next(at)
	}
	word_select(from, at)
}

word_previous :: proc "contextless" () {
	starts :: proc "contextless" (at: int) -> bool {
		a, b := class(previous(at)), class(at)
		return at == 0 || (a != b && b != .Space && b != .Line)
	}
	from := g.head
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
		g.anchor = min(from, g.count)
	}
	g.head = min(at, g.count)
	g.column = column_of(g.head)
}

// Whole lines; one more if it is whole lines already.
select_lines :: proc "contextless" () {
	from, to := selected()
	start := line_start(from)
	end := min(line_end(max(previous(to), from)) + 1, g.count)
	if from == start && to == end {
		end = min(line_end(end) + 1, g.count)
	}
	select(start, end)
}

// -- Keys in normal and select mode --

normal_key :: proc "contextless" (pressed: keys.Key) {
	from, to := selected()
	switch pressed {
	case 'h', keys.LEFT:     move(previous(g.head))
	case 'l', keys.RIGHT:    move(next(g.head))
	case 'j', keys.DOWN:     move_lines(max(g_times, 1))
	case 'k', keys.UP:       move_lines(-max(g_times, 1))
	case keys.CONTROL | 'd': move_lines(view_rows() / 2)
	case keys.CONTROL | 'u': move_lines(-view_rows() / 2)
	case keys.HOME:          move(line_start(g.head))
	case keys.END:           move(line_last(g.head))
	case 'w':                word_next(to_end = false)
	case 'e':                word_next(to_end = true)
	case 'b':                word_previous()
	case 'x':                select_lines()
	case '%':                select(0, g.count)
	case ';':                g.anchor = g.head
	case 'g', 'Z', ' ', 'f', 't', 'F', 'T':
		g_pending = pressed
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
	case 'I':             insert_at(text_start(g.head))
	case 'A':             insert_at(line_end(g.head))
	case 'o':
		g.group += 1
		line_open(line_end(g.head), g.head)
	case 'O':
		g.group += 1
		start := line_start(g.head)
		indent := text_start(g.head) - start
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
		g.group += 1
		replace(from, to, "")
		g_mode = .Normal
		move(from)
	case 'c':
		yank(from, to)
		g.group += 1
		if from == line_start(from) && to > from && g.text[to - 1] == '\n' {
			to -= 1 // whole lines stay a line
		}
		replace(from, to, "")
		g_mode = .Insert
		move(from)
	case 'p', 'P':
		paste(string(g_yanked[:g_yanked_count]), pressed == 'P')
	case 'u': changed(undo())
	case 'U': changed(redo())
	case 'n': search(forward = true)
	case 'N': search(forward = false)
	case '/', ':': prompt_begin(.Search if pressed == '/' else .Command)
	}
}

// Puts text next to the selection; whole lines go between lines.
paste :: proc "contextless" (text: string, before: bool) {
	from, to := selected()
	at := from if before else to
	whole := len(text) > 0 && text[len(text) - 1] == '\n'
	if whole {
		at = line_start(from) if before else min(line_end(max(previous(to), from)) + 1, g.count)
	}
	g.group += 1
	if whole && at == g.count && at > 0 && g.text[at - 1] != '\n' && replace(at, at, "\n") {
		at += 1
	}
	g_mode = .Normal
	if replace(at, at, text) {
		select(at, at + len(text))
	}
}

close_key :: proc "contextless" (pressed: keys.Key) {
	switch pressed {
	case 'Z':
		if save() {
			tab_close(discard = false)
		}
	case 'Q': tab_close(discard = true)
	}
}

// The clipboard that all programs share.
space_key :: proc "contextless" (pressed: keys.Key) {
	switch pressed {
	case 'y':
		from, to := selected()
		ipc.clip_copy(g.text[from:to])
		status_set("Copied")
		g_mode = .Normal
	case 'p', 'P':
		g_paste_before = pressed == 'P'
		ipc.clip_request()
	}
}

goto_key :: proc "contextless" (pressed: keys.Key) {
	switch pressed {
	case 'g': move(line_move(0, g_times - 1))
	case 'e': move(line_start(max(g.count - 1, 0)))
	case 'h': move(line_start(g.head))
	case 'l': move(line_last(g.head))
	case 's': move(text_start(g.head))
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
	g_yanked_count = copy(g_yanked[:], g.text[from:to])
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
	g_mode, g_typed = .Insert, false
	g.group += 1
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
	opened := last >= start && ipc.has("([{", g.text[last]) && (at == g.count || !ipc.has(")]}", g.text[at]))
	if replace(at, at, "\n") {
		g_mode = .Insert
		indent_copy(at + 1, start, indent)
		if opened {
			insert("    " if indent > 0 && g.text[start] == ' ' else "\t")
		}
	}
}

// The closing bracket before the cursor, if it is the first in its line, goes below the start of the line
// with the opening one.
bracket_align :: proc "contextless" () {
	at := g.head - 1
	start, other := line_start(at), bracket_find(at)
	if other < 0 || other >= start || text_start(at) != at {
		return
	}
	like := line_start(other)
	indent: [64]u8
	n := copy(indent[:], g.text[like:text_start(other)])
	if string(indent[:n]) != string(g.text[start:at]) && replace(start, at, string(indent[:n])) {
		move(start + n + 1)
	}
}

// Copies `count` bytes at `from` to `to`, and goes behind them.
indent_copy :: proc "contextless" (to, from, count: int) {
	indent: [64]u8
	n := copy(indent[:], g.text[from:][:count])
	replace(to, to, string(indent[:n]))
	move(to + n)
}

// Puts text before the cursor.
insert :: proc "contextless" (text: string) {
	if replace(g.head, g.head, text) {
		move(g.head + len(text))
	}
}

insert_key :: proc "contextless" (pressed: keys.Key) {
	g.anchor = g.head // the mouse may have selected something
	switch pressed {
	case keys.ESCAPE:
		g_mode = .Normal
		return
	case keys.LEFT:  insert_at(previous(g.head))
	case keys.RIGHT: insert_at(next(g.head))
	case keys.HOME:  insert_at(line_start(g.head))
	case keys.END:   insert_at(line_end(g.head))
	case keys.DOWN, keys.UP:
		g.group += 1
		g_typed = false
		move_lines(1 if pressed == keys.DOWN else -1)
	case keys.BACKSPACE:
		before := previous(g.head)
		replace(before, g.head, "")
		move(before)
	case keys.DELETE:
		replace(g.head, next(g.head), "")
		move(g.head)
	case '\n':
		g.group += 1 if g_typed else 0
		line_open(g.head, g.head)
	case '\t', ' ' ..= '~':
		character := u8(pressed)
		if g_typed && class_of(rune(character)) == .Word && class(previous(g.head)) != .Word {
			g.group += 1 // each word is undone by itself
		}
		g_typed = true
		insert(string(([^]u8)(&character)[:1]))
		if pressed == ')' || pressed == ']' || pressed == '}' {
			bracket_align()
		}
	}
}

// -- The last line: commands, and what else is typed there --

PROMPTS :: bit_set[Mode]{.Command, .Search, .Line, .Open, .Find, .With}

prompt_begin :: proc "contextless" (mode: Mode) {
	g_mode, g_prompt_count = mode, 0
	if mode == .Find { // most often it is what was looked for just now
		g_prompt_count = copy(g_prompt[:], g_search[:g_search_count])
		pattern_set(string(g_prompt[:g_prompt_count]))
	}
}

prompt_put :: proc "contextless" (byte: u8) {
	if g_prompt_count < len(g_prompt) {
		g_prompt[g_prompt_count] = byte
		g_prompt_count += 1
	}
}

prompt_key :: proc "contextless" (pressed: keys.Key) {
	defer if g_mode == .Search || g_mode == .Find { // what it matches so far is marked at once
		pattern_set(string(g_prompt[:g_prompt_count]))
	}
	switch pressed {
	case keys.ESCAPE:
		g_mode, g_marking = .Normal, false
	case keys.BACKSPACE:
		if g_prompt_count == 0 {
			g_mode, g_marking = .Normal, false
		}
		g_prompt_count = max(g_prompt_count - 1, 0)
	case '\n':
		was, text := g_mode, string(g_prompt[:g_prompt_count])
		g_mode = .Normal
		#partial switch was {
		case .Line:
			if text != "" {
				line_go(text)
			}
		case .Open:
			if text != "" {
				path_open(text)
			}
		case .Find: find_take(text)
		case .With: with_take(text)
		case .Search:
			if g_prompt_count == 0 { // the last one again
				g_marking = false
			} else if error := pattern_set(string(g_prompt[:g_prompt_count])); error != .None {
				status_set(pattern.error_text(error))
				return
			} else {
				g_search_count = copy(g_search[:], g_prompt[:g_prompt_count])
			}
			search(forward = true)
		case: command(text)
		}
	case ' ' ..= '~': prompt_put(u8(pressed))
	}
}

command :: proc "contextless" (text: string) {
	if len(text) > 2 && text[1] == ' ' {
		switch text[0] {
		case 'o':
			path_open(text[2:])
			return
		case 'w':
			save_as(text[2:])
			return
		}
	}
	switch text {
	case "":        return
	case "w":       save()
	case "w!":      save(force = true)
	case "wa":
		was := g_tab
		for i in 0 ..< g_tab_count {
			tab_show(i)
			if is_unsaved(g) && !save() {
				return // to see which it was
			}
		}
		tab_show(was)
		status_set("Saved all")
	case "e!":
		if g.slot == nil {
			return
		}
		if trouble := disk_read(); trouble != "" {
			status_set(trouble)
		}
	case "q":       tab_close(discard = false)
	case "q!":      tab_close(discard = true)
	case "qa":      tabs_close()
	case "qa!":     ipc.exit()
	case "wq", "x":
		if save() {
			tab_close(discard = false)
		}
	case: line_go(text)
	}
}

line_go :: proc "contextless" (text: string) {
	line, ok := fmt.parse_u64(text)
	if !ok {
		status_set("That is no number, and no command")
		return
	}
	move(line_move(0, int(min(line, TEXT_MOST)) - 1))
}
