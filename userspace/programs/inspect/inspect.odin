/*
A hex editor. It writes over the bytes of one file, which keeps its length, and can reach nothing else.
Services 46
*/
package inspect

import "base:intrinsics"
import "lib:app"
import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:settings"
import "lib:ui"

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

// What tells one state of the file on the disk from another
Stamp :: struct {
	size:     u64,
	modified: i64,
}

g_ui: ui.Context
g_file: ^ipc.Files
g_path: string
g_stamp: Stamp // of what was loaded or saved
g_mode: Mode
g_column: Column
g_typing: keys.State
g_at: int // the cursor
g_half: bool // the first digit of the byte there is typed
g_full: bool // the last byte of the file is typed, so nothing more has a place
g_line: ui.Field // after ':' or '/'
g_pattern: Pattern
g_marking: bool // what was found is marked
g_message: string // until the next key
g_message_good: bool

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "inspect")
	if app.g_folder_count == 0 {
		ipc.exit("It needs a file")
	}
	at := 0
	g_path, _ = ipc.arg_next(&at)
	g_file = &app.g_folders[0].files
	file_load()
	if !g_file.writable {
		status_set("This file can only be read")
	}
	due := true
	size: [3]u32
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
			case .Blur:   keys.release(&g_typing)
			case .Close:  quit(discard = false)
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
		if due || told || now != size {
			due, size = false, now
			view_draw()
		}
		ipc.wake_wait(g_typing.repeat_us)
	}
}

status_set :: proc "contextless" (message: string, good := false) {
	g_message, g_message_good = message, good
}

// -- The cursor --

move :: proc "contextless" (to: int) {
	g_at = clamp(to, 0, max(len(g_bytes) - 1, 0))
	g_half, g_full = false, false
}

// By whole rows. The cursor stays in its column, so it stops at the first or last row that has it.
move_rows :: proc "contextless" (rows: int) {
	each := g_layout.bytes
	column := g_at % each
	last := (len(g_bytes) - 1 - column) / each if len(g_bytes) > column else 0
	move(clamp(g_at / each + rows, 0, last) * each + column)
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
	g_column = column
	move(at)
	if again {
		edit_begin()
	}
}

// -- Keys --

key_take :: proc "contextless" (key: keys.Key) {
	g_message = ""
	switch g_mode {
	case .Move:              move_key(key)
	case .Edit:              edit_key(key)
	case .Command, .Search:  line_key(key)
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
	if place_key(key) {
		return
	}
	switch key {
	case 'h':                move(g_at - 1)
	case 'l':                move(g_at + 1)
	case 'k':                move_rows(-1)
	case 'j':                move_rows(1)
	case keys.CONTROL | 'u': move_rows(-max(g_layout.rows / 2, 1))
	case keys.CONTROL | 'd': move_rows(max(g_layout.rows / 2, 1))
	case 'g':                move(0)
	case 'G':                move(len(g_bytes) - 1)
	case '0':                place_key(keys.HOME)
	case '$':                place_key(keys.END)
	case 'i', 'R', '\n':     edit_begin()
	case 'u':                edit_show(undo())
	case 'U':                edit_show(redo())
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
	case !g_file.writable:  status_set("This file can only be read")
	case len(g_bytes) == 0: status_set("The file is empty, and bytes can only be written over")
	case:                   g_mode = .Edit
	}
}

// Goes where an edit was taken back or done again.
edit_show :: proc "contextless" (at: int, ok: bool) {
	if ok {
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
		byte_write(g_at, u8(key))
		edit_next()
		return
	}
	digit := fmt.hex_digit(u8(key))
	if digit > 15 {
		status_set("Type 0 to 9 or A to F, or change to the text with Tab")
		return
	}
	old := g_bytes[g_at]
	if g_half {
		byte_write(g_at, old & 0xF0 | digit, again = true)
		edit_next()
	} else {
		byte_write(g_at, old & 0x0F | digit << 4)
		g_half = true
	}
}

edit_next :: proc "contextless" () {
	last := g_at == len(g_bytes) - 1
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
	case "wq", "x":
		if save(force = false) {
			quit(discard = false)
		}
	case:
		offset, ok := offset_parse(text)
		switch {
		case !ok:                       status_set("No such command. A place is such as :496 or :0x1F0")
		case offset >= u64(len(g_bytes)): status_set("That is behind the end of the file")
		case:                           move(int(offset))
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
	at, wrapped := pattern_next(&g_pattern, g_bytes, g_at, forward)
	g_marking = at >= 0
	if at < 0 {
		status_set("Not found")
		return
	}
	move(at)
	if wrapped {
		status_set("Went on from the start" if forward else "Went on from the end", good = true)
	}
}

// -- The file --

file_load :: proc "contextless" () {
	if error := ipc.fs_call(g_file, .Open); error != .None {
		ipc.exit(ipc.fs_error_text(error))
	}
	c := g_file.channel
	if c.is_directory {
		ipc.exit("That is a folder")
	}
	g_stamp = {c.size, c.modified}
	if g_stamp.size > BYTES_MOST {
		ipc.exit("The file is larger than 4 MiB")
	}
	size := int(g_stamp.size)
	g_bytes = ipc.memory_new(max(size, 1))[:size]
	g_saved = ipc.memory_new(max(size, 1))[:size]
	count, error := ipc.fs_load(g_file, g_saved)
	if error != .None || count < size {
		ipc.exit(ipc.fs_error_text(.Broken if error == .None else error))
	}
	copy(g_bytes, g_saved)
}

// Whether the file on the disk is still what was loaded. Its time alone does not tell, as that has steps of
// two seconds on exFAT, so the bytes are compared too.
file_same :: proc "contextless" () -> (same: bool, error: ipc.Fs_Error) {
	ipc.fs_call(g_file, .Open) or_return
	c := g_file.channel
	if c.is_directory || g_stamp != {c.size, c.modified} {
		return
	}
	for at := 0; at < len(g_saved); {
		data := ipc.fs_read(g_file, u64(at)) or_return
		if len(data) == 0 || len(data) > len(g_saved) - at || string(data) != string(g_saved[at:][:len(data)]) {
			return
		}
		at += len(data)
	}
	return true, .None
}

// Writes only what has changed, where it is. A file that somebody has changed or removed is written as a whole, and stays
// as it was until that is complete.
save :: proc "contextless" (force: bool) -> bool {
	if !g_file.writable {
		status_set("This file can only be read")
		return false
	}
	same, error := file_same()
	if !force && !same {
		switch {
		case error == .Not_Found: status_set("The file is gone from the disk: ':w!' makes it anew")
		case error != .None:      status_set(ipc.fs_error_text(error))
		case:                     status_set("Something else has changed the file: ':w!' writes over it")
		}
		return false
	}
	error = changes_write() if same else file_write()
	if error != .None {
		status_set(ipc.fs_error_text(error))
		return false
	}
	bytes_saved()
	g_stamp = {}
	if ipc.fs_call(g_file, .Open) == .None {
		g_stamp = {g_file.channel.size, g_file.channel.modified}
	}
	status_set("Saved", good = true)
	return true
}

@(private="file")
file_write :: proc "contextless" () -> ipc.Fs_Error {
	ipc.fs_call(g_file, .Create) or_return
	error := ipc.Fs_Error.None
	for at := 0; error == .None; {
		c := g_file.channel
		count := copy(c.data.bytes[:], g_bytes[at:])
		c.count = u32(count)
		error = ipc.fs_call(g_file, .Write)
		at += count
		if count < ipc.FILE_BYTES {
			break
		}
	}
	end := ipc.fs_call(g_file, .Keep if error == .None else .Forget)
	return end if error == .None else error
}

// What lies close together is one write.
@(private="file")
changes_write :: proc "contextless" () -> ipc.Fs_Error {
	NEAR :: 512 // our choice
	for at := 0; at < len(g_bytes); {
		if g_bytes[at] == g_saved[at] {
			at += 1
			continue
		}
		end := at + 1 // behind the last one that is different
		for i := end; i < min(len(g_bytes), end + NEAR); i += 1 {
			if g_bytes[i] != g_saved[i] {
				end = i + 1
			}
		}
		ipc.fs_write_at(g_file, "", u64(at), g_bytes[at:end]) or_return
		for i in at ..< end { // if the next one fails, this one is there
			g_changed -= 1 if g_bytes[i] != g_saved[i] else 0
			g_saved[i] = g_bytes[i]
		}
		at = end
	}
	return .None
}

quit :: proc "contextless" (discard: bool) {
	if g_changed > 0 && !discard {
		g_mode = .Move // so that these can be typed
		g_half, g_full = false, false
		status_set("Not saved: ':w' saves, ':q!' drops the changes")
		return
	}
	ipc.exit()
}
