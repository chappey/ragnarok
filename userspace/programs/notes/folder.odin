package notes

import "lib:app"
import "lib:dsa"
import "lib:fmt"
import "lib:ipc"
import "lib:pattern"
import "lib:ui"

/*
The folder: which notes there are, which of them a filter lets through, and the one that is open. Others can change
all of it at any time, so a change is only saved over what was read.
*/

NOTES_MOST    :: 1024 // our choice
ENTRIES_MOST  :: 4096 // our choice: looked at in the folder, as a damaged one may have no end
SEARCH_BYTES  :: 4 * 1024 * 1024 // our choice: of all texts that the filter looks into
CHUNK_BYTES   :: 4096 // our choice: of a line, which is searched in such parts
TEXTS_READ_US :: u64(500_000) // our choice, as is the next one: how long a key may take
SEARCH_US     :: u64(100_000)

Name :: ui.Field
#assert(ui.FIELD_BYTES == ipc.NAME_BYTES_MOST)

Note :: struct {
	name:     Name,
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
g_count: int
g_more: bool // there are notes that found no room
g_shown: [NOTES_MOST]u16 // those that pass the filter
g_list: ui.List // of g_shown
g_filter: Name
g_pattern: pattern.Pattern
g_machine: pattern.Machine
g_filters: bool // g_pattern counts
g_texts: [^]u8 // SEARCH_BYTES, once there was a filter
g_unsearched: bool // some texts were not looked into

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
		g_notes[g_count] = {name = name_of(name), size = c.size, modified = c.modified, count = -1}
		g_count += 1
	}
	g_more |= error == .None
	if error != .None && error != .Not_Found { // that is the end of the folder
		message_set("Cannot read the folder: ", ipc.fs_error_text(error))
	}
	dsa.sort(g_notes[:g_count], proc "contextless" (a, b: ^Note) -> bool {
		x, y := ui.field_text(&a.name), ui.field_text(&b.name)
		for i in 0 ..< min(len(x), len(y)) {
			if fmt.lower(x[i]) != fmt.lower(y[i]) {
				return fmt.lower(x[i]) < fmt.lower(y[i])
			}
		}
		return len(x) < len(y)
	})
	if g_filter.count > 0 {
		texts_read()
	}
	filter_apply(ui.field_text(&kept))
}

// Takes the texts into memory, so that each key of the filter goes through them at once.
texts_read :: proc "contextless" () {
	if g_texts == nil {
		g_texts = ipc.memory_new(SEARCH_BYTES)
	}
	files := files_of()
	used, end_us := 0, ipc.now_us() + TEXTS_READ_US
	for &note in g_notes[:g_count] {
		note.count = -1
		if note.size > NOTE_BYTES || used + int(note.size) > SEARCH_BYTES || ipc.now_us() > end_us {
			continue
		}
		if ipc.fs_call(files, .Open, ui.field_text(&note.name)) != .None {
			continue
		}
		if count, error := ipc.fs_load(files, g_texts[used:][:int(note.size)]); error == .None {
			note.text, note.count = used, count
			used += count
		}
	}
}

// Finds the notes with the filter in their name or text, and picks as list_read does.
filter_apply :: proc "contextless" (pick: string) {
	kept := name_of(pick)
	text := ui.field_text(&g_filter)
	exact := false
	for i in 0 ..< len(text) {
		exact ||= text[i] >= 'A' && text[i] <= 'Z'
	}
	g_filters = text != ""
	if g_filters && pattern.compile(&g_pattern, text, any_case = !exact) != .None { // it may not be typed to its end
		g_filters = pattern.compile(&g_pattern, text, any_case = !exact, plain = true) == .None
	}
	g_unsearched = false
	g_list = {picked = g_list.picked}
	place, end_us := -1, ipc.now_us() + SEARCH_US
	for &note, i in g_notes[:g_count] {
		name := ui.field_text(&note.name)
		if g_filters {
			_, found := pattern.find(&g_pattern, &g_machine, note.name.bytes[:note.name.count])
			if !found && note.count >= 0 {
				found = text_has(g_texts[note.text:][:note.count], end_us)
			}
			g_unsearched |= !found && (note.count < 0 || ipc.now_us() > end_us)
			if !found {
				continue
			}
		}
		if name == ui.field_text(&kept) {
			place = g_list.count
		}
		g_shown[g_list.count] = u16(i)
		g_list.count += 1
	}
	g_list.picked = clamp(place if place >= 0 else g_list.picked, 0, max(g_list.count - 1, 0))
	picked_open()
}

text_has :: proc "contextless" (text: []u8, end_us: u64) -> bool {
	for start := 0; start < len(text) && ipc.now_us() <= end_us; {
		end := start
		for end < len(text) && end - start < CHUNK_BYTES && text[end] != '\n' {
			end += 1
		}
		if _, found := pattern.find(&g_pattern, &g_machine, text[start:end]); found {
			return true
		}
		start = end + 1 if end < len(text) && text[end] == '\n' else end
	}
	return false
}

// -- The note --

// Shows the note that is picked in the list, if it is another one than now.
picked_open :: proc "contextless" () {
	name: ^Name
	if g_list.count > 0 {
		name = &g_notes[g_shown[g_list.picked]].name
		if g_open.is_open && ui.field_text(name) == ui.field_text(&g_open.name) {
			return
		}
	}
	if g_mode == .Add || g_mode == .Change || g_mode == .Delete { // that was about the other one
		g_mode = .Panes
	}
	if name == nil {
		g_open.is_open = false
		return
	}
	g_open = {is_open = true, name = name^}
	g_line = 0
	note_read()
	found_pick()
}

// Picks the first line that has what the filter looks for.
found_pick :: proc "contextless" () {
	if !g_filters || !g_open.is_open {
		return
	}
	end_us := ipc.now_us() + SEARCH_US
	for i := 0; i < g_page.line_count && ipc.now_us() < end_us; i += 1 {
		line := transmute([]u8)line_text(i)
		if _, found := pattern.find(&g_pattern, &g_machine, line[:min(len(line), CHUNK_BYTES)]); found {
			line_pick(i)
			return
		}
	}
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
	g_rows = {count = g_page.row_count, top = g_rows.top}
	line_pick(g_line)
}

line_pick :: proc "contextless" (index: int) {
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
		for &note in g_notes[:g_count] {
			if ui.field_text(&note.name) == name {
				note.size, note.modified = o.size, o.modified
			}
		}
	}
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
		if len(text) + 3 > ipc.NAME_BYTES_MOST {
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
	g_filter.count = 0
	list_read(ui.field_text(&name))
	return true
}

note_remove :: proc "contextless" () {
	if error := ipc.fs_call(files_of(), .Remove, ui.field_text(&g_open.name)); error != .None {
		message_set("Cannot delete: ", ipc.fs_error_text(error))
		return
	}
	g_open.is_open = false
	list_read("")
}