package notes

import "lib:app"
import "lib:dsa"
import "lib:fmt"
import "lib:ipc"
import "lib:ui"

/*
The folder: which notes there are, which of them a filter lets through, and the one that is open. Others can change
all of it at any time, so a change is only saved over what was read.
*/

NOTES_MOST   :: 1024 // our choice
ENTRIES_MOST :: 4096 // our choice: looked at in the folder, as a damaged one may have no end

Name :: ui.Field
#assert(ui.FIELD_BYTES == ipc.NAME_BYTES_MOST)

Note :: struct {
	name:     string, // in g_names
	size:     u64,
	modified: i64, // as in ipc.Fs_Channel
	text:     int, // where it is in g_texts, for the filter
	count:    int, // -1: it is not there
}

Buffer :: struct {
	bytes: [NOTE_BYTES]u8,
	count: int,
}

g_notes: [NOTES_MOST]Note
g_notes_before: [NOTES_MOST]Note // while the folder is read again
g_names: [2]ipc.Names // of the one and the other, by turns
g_names_now: int
#assert(NOTES_MOST <= ipc.NAMES_MOST)
g_count: int
g_seen: u64 // changes in the folder that we know of
g_more: bool // there are notes that found no room
g_shown: [NOTES_MOST]u16 // those that pass the filter
g_list: ui.List // of g_shown

// The note that is open
g_open: struct {
	is_open:  bool,
	name:     Name,
	size:     u64, // this and the next as of when it was read or saved
	modified: i64,
	is_whole: bool, // or else it is only shown, as saving it would cut it
	error:    ipc.Fs_Error, // it could not be read
}
g_buffers: [3]Buffer
g_now, g_before, g_next := 0, 1, 2 // which of those has the text, the one that undo goes back to, and the one being made
g_can_undo: bool
g_page: Page // of the text
g_width := 80 // columns that g_page is made for
g_rows: ui.List // of its rows
g_line: int // the one that is picked

files_of :: proc "contextless" () -> ^ipc.Files {
	return &app.g_folders[0].files
}

text_now :: proc "contextless" () -> string {
	b := &g_buffers[g_now]
	return string(b.bytes[:b.count])
}

line_text :: proc "contextless" (index: int) -> string {
	line := g_page.lines[index]
	return text_now()[line.start:line.end]
}

// The first row of a line, and the one after its last.
line_rows :: proc "contextless" (index: int) -> (first, after: int) {
	p := &g_page
	return int(p.lines[index].row), int(p.lines[index + 1].row) if index + 1 < p.line_count else p.row_count
}

is_note :: proc "contextless" (name: string) -> bool {
	return fmt.ends_fold(name, ".md") || fmt.ends_fold(name, ".txt")
}

name_of :: proc "contextless" (text: string) -> (name: Name) {
	name.count = copy(name.bytes[:], text)
	return
}

// -- The list --

// Reads the folder, and picks the note of that name, or else the one at the same place as before.
list_read :: proc "contextless" (pick: string) {
	kept := name_of(pick) // it may be of an entry that is about to be overwritten
	g_notes_before = g_notes
	g_names_now = 1 - g_names_now
	names := &g_names[g_names_now]
	ipc.names_clear(names)
	before := g_count
	g_count, g_more = 0, false
	files := files_of()
	error := ipc.fs_call(files, .Open)
	for _ in 0 ..< ENTRIES_MOST {
		if error == .None {
			error = ipc.fs_call(files, .Next)
		}
		if error != .None {
			break
		}
		c := files.channel
		name := string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
		if c.is_directory || !is_note(name) {
			continue
		}
		if g_count == NOTES_MOST {
			g_more = true
			break
		}
		g_notes[g_count] = {name = ipc.names_add(names, name), size = c.size, modified = c.modified, count = -1}
		g_count += 1
	}
	g_more |= error == .None
	if error != .None && error != .Not_Found { // that is the end of the folder
		message_set("Cannot read the folder: ", ipc.fs_error_text(error))
	}
	dsa.sort(g_notes[:g_count], proc "contextless" (a, b: ^Note) -> bool {
		return fmt.before_fold(a.name, b.name)
	})
	// The texts of those that are still the same need no reading. Both lists have the same order.
	at := 0
	for &note in g_notes[:g_count] {
		name := note.name
		for at < before && fmt.before_fold(g_notes_before[at].name, name) {
			at += 1
		}
		if at == before {
			break
		}
		old := &g_notes_before[at]
		if old.name == name && old.size == note.size && old.modified == note.modified {
			note.text, note.count = old.text, old.count
		}
	}
	g_texts_next, g_texts_holes = 0, true
	g_tags_next, g_tags_known = 0, false
	if g_filter.count > 0 {
		texts_read(ipc.now_us() + TEXTS_READ_US)
	}
	filter_apply(ui.field_text(&kept))
}

// -- The note --

// Shows the note that is picked in the list, if it is another one than now.
picked_open :: proc "contextless" () {
	name := ""
	if g_list.count > 0 {
		name = g_notes[g_shown[g_list.picked]].name
		if g_open.is_open && name == ui.field_text(&g_open.name) {
			return
		}
	}
	if g_open.is_open && (g_mode == .Add || g_mode == .Change) && note_find(ui.field_text(&g_open.name)) >= 0 {
		return // the filter may not find it any more, but what is being typed belongs there
	}
	if g_mode == .Add || g_mode == .Change || g_mode == .Delete || g_mode == .Follow { // that was about the other one
		g_mode = .Panes
	}
	if g_list.count == 0 {
		g_open.is_open = false
		return
	}
	g_open = {is_open = true, name = name_of(name)}
	g_line, g_sheet_top, g_sheet_line = 0, 0, -1
	note_read()
	found_pick()
}

note_read :: proc "contextless" () {
	b := &g_buffers[g_now]
	b.count, g_can_undo = 0, false
	files := files_of()
	o := &g_open
	o.error = ipc.fs_call(files, .Open, ui.field_text(&o.name))
	if o.error == .None {
		o.size, o.modified = files.channel.size, files.channel.modified
		b.count, o.error = ipc.fs_load(files, b.bytes[:])
	}
	o.is_whole = o.error == .None && o.size <= NOTE_BYTES
	page_fit(g_width)
}

// Cuts the text into rows again. The same line stays picked.
page_fit :: proc "contextless" (width: int) {
	g_width = width
	page_make(&g_page, text_now(), width)
	g_sheet_stale = true
	g_rows = {count = g_page.row_count, top = g_rows.top}
	line_pick(g_line)
}

line_pick :: proc "contextless" (index: int) {
	if g_mode == .Follow { // the links to choose from are those of the line before
		g_mode = .Panes
	}
	g_line = clamp(index, 0, max(g_page.line_count - 1, 0))
	if g_page.line_count > 0 {
		g_rows.picked = int(g_page.lines[g_line].row)
	}
}

// Looks if somebody else has changed the note that is open, and shows what there is now. `closely`: also compares its
// text, as the time of a file only counts seconds.
note_look :: proc "contextless" (closely: bool) -> (changed: bool) {
	o := &g_open
	if !o.is_open {
		return false
	}
	files := files_of()
	error := ipc.fs_call(files, .Open, ui.field_text(&o.name))
	if error == .Not_Found {
		message_set("It is not there any more: ", ui.field_text(&o.name))
		o.is_open = false
		list_read("")
		return true
	}
	if error == o.error && (error != .None || (files.channel.size == o.size && files.channel.modified == o.modified)) {
		if error != .None || !closely || !o.is_whole {
			return false
		}
		if same, wrong := file_is_same(); same || wrong != .None {
			return false
		}
	}
	note_read()
	text_update()
	if g_mode == .Change { // the line may not be there any more, so what was typed becomes a new one
		g_mode, g_add_at = .Add, g_line + 1
	}
	return true
}

// If the file that is open has the text that we know.
file_is_same :: proc "contextless" () -> (same: bool, error: ipc.Fs_Error) {
	files, text := files_of(), text_now()
	if files.channel.size != u64(len(text)) {
		return false, .None
	}
	for at := 0; at < len(text); {
		data := ipc.fs_read(files, u64(at)) or_return
		if len(data) == 0 || at + len(data) > len(text) || string(data) != text[at:][:len(data)] {
			return false, .None
		}
		at += len(data)
	}
	return true, .None
}

// The service also tells of what we have changed ourselves, which is on show already.
changes_forget :: proc "contextless" () {
	ipc.fs_changed(files_of(), &g_seen)
}

folder_can_change :: proc "contextless" () -> bool {
	if !files_of().writable {
		message_set("This folder can only be read")
	}
	return files_of().writable
}

note_can_change :: proc "contextless" () -> bool {
	folder_can_change() or_return
	switch {
	case !g_open.is_open:       message_set("There is no note: n makes one")
	case g_open.error != .None: message_set("The note could not be read")
	case !g_open.is_whole:      message_set("Too large to change here: e opens it in edit")
	case:                       return true
	}
	return false
}

/*
Puts the text in g_buffers[g_next] in place of the file, all of it or nothing. As long as we write, nobody else
can, so what edit has saved is found before anything is put over it: then that is shown, and nothing is saved.
*/
note_save :: proc "contextless" () -> bool {
	files, o := files_of(), &g_open
	name := ui.field_text(&o.name)
	error := ipc.fs_call(files, .Create, name)
	if error == .None {
		same: bool
		if error = ipc.fs_call(files, .Open, name); error == .None {
			same, error = file_is_same()
		}
		if error == .Not_Found || (error == .None && !same) {
			ipc.fs_call(files, .Forget)
			if note_look(true); o.is_open && g_message_count == 0 {
				message_set("Not saved: it was changed elsewhere, see above")
			}
			return false
		}
		if error == .None {
			error = file_write(files, g_buffers[g_next].bytes[:g_buffers[g_next].count])
		} else {
			ipc.fs_call(files, .Forget)
		}
	}
	if error != .None {
		message_set("Not saved: ", ipc.fs_error_text(error))
		return false
	}
	g_now, g_before, g_next = g_next, g_now, g_before
	g_can_undo = true
	o.size = u64(g_buffers[g_now].count)
	if ipc.fs_call(files, .Open, name) == .None {
		o.modified = files.channel.modified
	}
	text_update()
	changes_forget()
	page_fit(g_width)
	return true
}

// After Create: all of the file, and its end.
file_write :: proc "contextless" (files: ^ipc.Files, bytes: []u8) -> (error: ipc.Fs_Error) {
	for at := 0; error == .None; {
		c := files.channel
		count := copy(c.data.bytes[:], bytes[at:])
		c.count = u32(count)
		error = ipc.fs_call(files, .Write)
		at += count
		if count < ipc.FILE_BYTES {
			break
		}
	}
	end := ipc.fs_call(files, .Keep if error == .None else .Forget)
	return end if error == .None else error
}

// Saves what one of the procedures in text.odin has made in g_buffers[g_next].
change_save :: proc "contextless" (count: int, fits: bool) -> bool {
	if !fits {
		message_set("The note would be larger than 256 KiB")
		return false
	}
	g_buffers[g_next].count = count
	return note_save()
}

note_undo :: proc "contextless" () {
	if !note_can_change() {
		return
	}
	if !g_can_undo {
		message_set("There is nothing to undo")
		return
	}
	g_before, g_next = g_next, g_before
	if !note_save() { // unless it was read again, there still is something to undo
		g_before, g_next = g_next, g_before
	}
}

// An empty note. One that is there stays: Create would replace it.
note_make :: proc "contextless" (text: string) -> bool {
	name := name_of(text)
	if !is_note(text) {
		if ipc.name_units(text) + 3 > ipc.NAME_UNITS_MOST {
			message_set("The name is too long")
			return false
		}
		name.count += copy(name.bytes[name.count:], ".md")
	}
	if ipc.has(text, '/') {
		message_set("A name cannot have a slash")
		return false
	}
	files := files_of()
	error := ipc.fs_call(files, .Open, ui.field_text(&name))
	if error == .None {
		error = .Exists
	} else if error == .Not_Found {
		if error = ipc.fs_call(files, .Create, ui.field_text(&name)); error == .None {
			error = file_write(files, nil)
		}
	}
	if error != .None {
		message_set("Cannot make it: ", ipc.fs_error_text(error))
		return false
	}
	changes_forget()
	g_filter.count = 0
	list_read(ui.field_text(&name))
	return true
}

note_remove :: proc "contextless" () {
	if error := ipc.fs_call(files_of(), .Remove, ui.field_text(&g_open.name)); error != .None {
		message_set("Cannot delete: ", ipc.fs_error_text(error))
		return
	}
	changes_forget()
	g_open.is_open = false
	list_read("")
}
