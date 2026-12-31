/*
A hex editor. It writes over the bytes of one file, which keeps its length, and can reach nothing else.
[doc:services/46-inspect#46]

  inspect.odin                          the keys, the mouse, and the work in between
  file.odin, bytes.odin                 the file, and what of it is in memory
  view.odin, tree.odin                  the window
  decode.odin                           what bytes are as numbers
  templates.odin, names.odin            what the parts of a file are, and
  pe, png, jpeg, ebml, zip, wasm, pdf   a file for each format
*/
package inspect

import "base:intrinsics"
import "lib:encoding/hex"
import "lib:ipc"
import "lib:system/settings"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"

Mode :: enum u8 {
	Move,
	Edit, // what is typed goes into the file
	Command, // typing after ':'
	Search, // typing after '/'
}

Column :: enum u8 {
	Hex,
	Text,
}

// Our choices: work between two looks at the keys, and the time between two pictures as long as there is more of it
WORK_US    :: 6_000
PICTURE_US :: 100_000
MARKS_MOST :: 64
JUMPS_MOST :: 32

g_ui: ui.Context
g_path: string // "": nothing is open yet
g_mode: Mode
g_column: Column
g_typing: keys.State
g_at: int // the cursor
g_half: bool // the first digit of the byte there is typed
g_full: bool // the last byte of the file is typed, so nothing more has a place
g_line: ui.Field // after ':' or '/'
g_pattern: Pattern
g_marking: bool // what was found is marked
g_search: Search
g_marks: [MARKS_MOST]int // bookmarks, in order
g_mark_count: int
g_jumps: [JUMPS_MOST]int // where the cursor was before it went far away
g_jump_count: int
g_is_changed: bool // bytes, since the tree was made
g_message: string // until the next key
g_message_good: bool

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "inspect")
	at := 0
	g_path, _ = ipc.arg_next(&at)
	g_file = &app.g_folders[0].files
	g_read = file_read
	if app.g_folder_count > 0 {
		file_show()
	}
	due := true
	size: [3]u32
	drawn_us: u64
	version: int // of the tree in the last picture
	for {
		due |= settings.follow(&g_typing)
		// Not app.next: that ends the program when the window is closed, and with it what is not saved.
		for event in ipc.event_pop(&ipc.g_window.events) {
			due |= ui.event(&g_ui, event)
			#partial switch event.kind {
			case .Key:
				if pressed := keys.take(&g_typing, event.code, event.down, ipc.now_us()); pressed != 0 {
					key_take(pressed)
				}
			case .Focus:  keys.locks_set(&g_typing, event.code)
			case .Blur:   keys.release(&g_typing)
			case .Close:  quit(discard = false)
			case .Paste:
				if g_mode == .Command || g_mode == .Search {
					ui.field_paste(&g_line, ipc.clip_pasted())
					due = true
				}
			case .Chosen:
				if app.chosen_counts(event) {
					chosen_take()
					due = true
				}
			case .Button:
				if event.code == 1 && event.down {
					press({int(event.x), int(event.y)})
				}
				view_draw()
			}
		}
		if pressed := keys.take_repeat(&g_typing, ipc.now_us()); pressed != 0 {
			key_take(pressed)
			due = true
		}
		w := ipc.g_window
		now := [3]u32{w.width, w.height, w.text_size}
		told := ipc.g_start.messages.popped != intrinsics.atomic_load(&ipc.g_start.messages.pushed)
		more := work()
		if (g_search.is_on || version != g_tree_version) && (!more || ipc.now_us() - drawn_us > PICTURE_US) {
			due = true
		}
		if due || told || ipc.shown_is_asked() || now != size {
			due, size = false, now
			version = g_tree_version
			view_draw()
			drawn_us = ipc.now_us()
		}
		if !more && version == g_tree_version && g_active_count == 0 { // the picture can ask for more
			ipc.wake_wait(g_typing.repeat_us)
		}
	}
}

// A short part of a search, or else of the tree. False once nothing is left to do.
work :: proc "contextless" () -> bool {
	if g_is_changed && g_mode != .Edit {
		g_is_changed = false
		file_changed()
	}
	until := ipc.now_us() + WORK_US
	for ipc.now_us() < until {
		if g_search.is_on {
			state, found := search_step(&g_search, &g_pattern)
			switch state {
			case .Going_On:
			case .Found:
				jump(found)
				g_marking = true
				if g_search.wrapped {
					status_set("Went on from the start" if g_search.forward else "Went on from the end", good = true)
				}
				g_tree_version += 1 // for a new picture
			case .Nowhere:
				g_marking = false
				status_set("Not found")
				g_tree_version += 1
			}
			continue
		}
		if !tree_step() {
			return false
		}
	}
	return true
}

status_set :: proc "contextless" (message: string, good := false) {
	g_message, g_message_good = message, good
}

// -- The cursor --

move :: proc "contextless" (to: int) {
	g_at = clamp(to, 0, max(g_size - 1, 0))
	g_half, g_full = false, false
}

// By whole rows. The cursor stays in its column, so it stops at the first or last row that has it.
move_rows :: proc "contextless" (rows: int) {
	each := g_layout.bytes
	column := g_at % each
	last := (g_size - 1 - column) / each if g_size > column else 0
	move(clamp(g_at / each + rows, 0, last) * each + column)
}

// Goes far away, so that `b` leads back.
jump :: proc "contextless" (to: int) {
	if g_jump_count == JUMPS_MOST { // the oldest gives way
		copy(g_jumps[:], g_jumps[1:])
		g_jump_count -= 1
	}
	g_jumps[g_jump_count] = g_at
	g_jump_count += 1
	move(to)
}

jump_back :: proc "contextless" () {
	if g_jump_count == 0 {
		status_set("The cursor did not go far yet")
		return
	}
	g_jump_count -= 1
	move(g_jumps[g_jump_count])
}

bookmark_find :: proc "contextless" (at: int) -> bool {
	for mark in g_marks[:g_mark_count] {
		if mark == at {
			return true
		}
	}
	return false
}

// Sets one at the cursor, or takes it away.
bookmark_toggle :: proc "contextless" () {
	index := 0
	for index < g_mark_count && g_marks[index] < g_at {
		index += 1
	}
	switch {
	case index < g_mark_count && g_marks[index] == g_at:
		copy(g_marks[index:], g_marks[index + 1:g_mark_count])
		g_mark_count -= 1
	case g_mark_count == MARKS_MOST:
		status_set("There are 64 bookmarks already")
	case:
		copy(g_marks[index + 1:], g_marks[index:g_mark_count])
		g_marks[index] = g_at
		g_mark_count += 1
	}
}

// The next or the previous one, around the ends.
bookmark_go :: proc "contextless" (forward: bool) {
	if g_mark_count == 0 {
		status_set("There are no bookmarks: 'm' sets one")
		return
	}
	to := g_marks[0 if forward else g_mark_count - 1]
	for i in 0 ..< g_mark_count {
		if forward && g_marks[g_mark_count - 1 - i] > g_at {
			to = g_marks[g_mark_count - 1 - i]
		} else if !forward && g_marks[i] < g_at {
			to = g_marks[i]
		}
	}
	move(to)
}

// The first press goes there, and one more on the same place begins to edit.
press :: proc "contextless" (p: [2]int) {
	at, column, ok := view_place(p)
	if !ok {
		return
	}
	again := at == g_at && column == g_column && g_mode == .Move
	if g_mode != .Edit {
		g_mode = .Move
	}
	g_message = ""
	g_focus = .Bytes
	g_column = column
	move(at)
	if again {
		edit_begin()
	}
}

// -- Keys --

key_take :: proc "contextless" (key: keys.Key) {
	g_message = ""
	if g_search.is_on {
		g_search.is_on = false
		if key == keys.ESCAPE {
			status_set("The search was stopped")
			return
		}
	}
	switch g_mode {
	case .Move:             move_key(key)
	case .Edit:             edit_key(key)
	case .Command, .Search: line_key(key)
	}
}

// Those that move in both modes. False if it is none of them.
place_key :: proc "contextless" (key: keys.Key) -> bool {
	each, page := g_layout.bytes, max(g_layout.rows - 1, 1)
	switch key {
	case keys.LEFT:      move(g_at - 1)
	case keys.RIGHT:     move(g_at + 1)
	case keys.UP:        move_rows(-1)
	case keys.DOWN:      move_rows(1)
	case keys.PAGE_UP:   move_rows(-page)
	case keys.PAGE_DOWN: move_rows(page)
	case keys.HOME:      move(g_at / each * each)
	case keys.END:       move(g_at / each * each + each - 1)
	case keys.TAB:
		g_column = .Text if g_column == .Hex else .Hex
		g_half = false
	case: return false
	}
	return true
}

move_key :: proc "contextless" (key: keys.Key) {
	if g_focus == .Tree && tree_key(key) || g_focus == .Bytes && place_key(key) {
		return
	}
	switch key {
	case 'h':                move(g_at - 1)
	case 'l':                move(g_at + 1)
	case 'k':                move_rows(-1)
	case 'j':                move_rows(1)
	case keys.CONTROL | 'u': move_rows(-max(g_layout.rows / 2, 1))
	case keys.CONTROL | 'd': move_rows(max(g_layout.rows / 2, 1))
	case 'g':                jump(0)
	case 'G':                jump(g_size - 1)
	case 't':                focus_change()
	case 'T':
		g_tree_on, g_focus = !g_tree_on, .Bytes
	case 'f':                follow()
	case 'b':                jump_back()
	case 'm':                bookmark_toggle()
	case '[', ']':           bookmark_go(forward = key == ']')
	case '0':                place_key(keys.HOME)
	case '$':                place_key(keys.END)
	case 'i', 'R', '\n':     edit_begin()
	case 'u':                edit_show(undo())
	case 'U':                edit_show(redo())
	case 'O', keys.CONTROL | 'o': open_ask()
	case 'S':                save_ask()
	case 'F':                app.place_show(g_file)
	case 'n':                search(forward = true)
	case 'N':                search(forward = false)
	case '/', ':':
		g_mode = .Search if key == '/' else .Command
		g_line.count = 0
	case 'q': quit(discard = false)
	case keys.ESCAPE:
		if g_marking {
			g_marking = false
		} else {
			quit(discard = false)
		}
	}
}

edit_begin :: proc "contextless" () {
	switch {
	case g_path == "":     open_ask()
	case !g_file.writable: status_set(READ_ONLY)
	case g_size == 0:      status_set("The file is empty, and bytes can only be written over")
	case:                  g_mode, g_focus = .Edit, .Bytes
	}
}

// Goes where an edit was taken back or done again.
edit_show :: proc "contextless" (at: int, ok: bool) {
	if ok {
		g_is_changed = true
		move(at)
	} else {
		status_set("Nothing there")
	}
}

edit_key :: proc "contextless" (key: keys.Key) {
	if place_key(key) {
		return
	}
	switch key {
	case keys.ESCAPE:
		g_mode = .Move
		g_half, g_full = false, false
		return
	case keys.BACKSPACE:
		if g_half {
			g_half = false
		} else {
			move(g_at if g_full else g_at - 1)
		}
		return
	}
	if key < ' ' || key > '~' {
		return
	}
	if g_full {
		status_set("The file ends here, and its length stays as it is")
		return
	}
	if g_column == .Text {
		if edit_write(u8(key)) {
			edit_next()
		}
		return
	}
	digit := hex.digit_value(u8(key))
	if digit > 15 {
		status_set("Type 0 to 9 or A to F, or change to the text with Tab")
		return
	}
	old, _ := byte_at(g_at)
	if !edit_write(old & 0xF0 | digit if g_half else old & 0x0F | digit << 4, again = g_half) {
		return
	}
	if g_half {
		edit_next()
	} else {
		g_half = true
	}
}

@(private="file")
edit_write :: proc "contextless" (value: u8, again := false) -> bool {
	if !byte_write(g_at, value, again) {
		switch {
		case len(file_bytes(g_at)) == 0:    status_set("That byte cannot be read")
		case g_patch_count == PATCHES_MOST: status_set("Too many bytes are changed: save them first")
		case:                               status_set("Not enough memory for more changes: save them first")
		}
		return false
	}
	g_is_changed = true
	return true
}

edit_next :: proc "contextless" () {
	last := g_at == g_size - 1
	move(g_at + 1)
	g_full = last
}

line_key :: proc "contextless" (key: keys.Key) {
	switch key {
	case keys.ESCAPE:
		g_mode = .Move
	case keys.BACKSPACE:
		if g_line.count == 0 {
			g_mode = .Move
		}
		ui.field_key(&g_line, key)
	case '\n':
		mode := g_mode
		g_mode = .Move
		if mode == .Command {
			command(ui.field_text(&g_line))
			return
		}
		if g_line.count > 0 { // or the last one again
			pattern, error := pattern_parse(ui.field_text(&g_line))
			if error != .None {
				status_set(pattern_error_text(error))
				return
			}
			g_pattern = pattern
		}
		search(forward = true)
	case: ui.field_key(&g_line, key)
	}
}

command :: proc "contextless" (text: string) {
	switch text {
	case "":           return
	case "w":          save(force = false)
	case "w!":         save(force = true)
	case "q":          quit(discard = false)
	case "q!":         quit(discard = true)
	case "e":          file_reload(discard = false)
	case "e!":         file_reload(discard = true)
	case "wq", "x":
		if save(force = false) {
			quit(discard = false)
		}
	case:
		offset, ok := offset_parse(text)
		switch {
		case !ok:                   status_set("No such command. A place is such as :496 or :0x1F0")
		case offset >= u64(g_size): status_set("That is behind the end of the file")
		case:                       jump(int(offset))
		}
	}
}

pattern_error_text :: proc "contextless" (error: Pattern_Error) -> string {
	switch error {
	case .None:
	case .Empty:     return "There is nothing to search for"
	case .Too_Long:  return "That is too long to search for"
	case .Not_Hex:   return "Behind x: come bytes in hexadecimal, such as x:4D 5A"
	case .Half_Byte: return "Each byte needs two digits, such as x:0A"
	}
	return ""
}

search :: proc "contextless" (forward: bool) {
	if g_pattern.count == 0 {
		status_set("Nothing was searched for yet: '/' does")
		return
	}
	g_search = search_begin(g_at, forward) // the rest of it is work
}
