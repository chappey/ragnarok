package edit

import "base:intrinsics"
import "lib:encoding/charset"
import "lib:ipc"
import "lib:ui/app"

/*
The files that are open, each in a tab with a text, a selection and an undo log of its own. A tab reaches its file
through the connection that the editor was given for it, or for the folder that it is in. There is no other way to
a file than to ask the user for one. Services 8.2, 8.12, 8.16
*/

TABS_MOST :: 8 // our choice

Buffer :: struct {
	used:        bool,
	slot:        ^app.Folder, // the connection, or nil: this text has no file yet
	below_bytes: [ipc.PATH_BYTES_MOST]u8, // where the file is in it; nothing if it is the file itself
	below_count: int,
	path_bytes:  [ipc.PATH_BYTES_MOST + 16]u8,
	path:        string,

	// The file as it was when it was read or saved.
	there:  bool,
	size:   u64,
	time:   i64,
	seen:   u64, // for fs_changed
	stale:  bool, // it is another one by now, and there are changes here

	using written: Written,
	chosen:     charset.Encoding, // that the user wants it read as, or .Unknown
	is_recoded: bool, // the next time that it is saved, the encoding is another one

	text:     [^]u8,
	room:     int, // bytes in `text`
	count:    int,
	modified: bool,
	revision: int, // another one after each edit
	last_change: int, // where that was
	line: struct { // a place whose line number is known; the next one asked for is usually near
		at, number: int,
	},
	column_known: struct { // the same for a column
		revision, width, at, column: int,
	},
	indent:   int, // spaces for one step of indentation, or 0: a tab

	undo:       [^]u8,
	undo_room:  int,
	undo_end:   int,
	undo_last:  int, // the edit that undo takes back, or -1
	undo_next:  int, // the one that redo does again, if it is before the end
	undo_clean: int, // what undo_next was when the text was the same as the file, or -1
	group:      int,

	kept:     Selections, // while no view shows it, and to begin with in the next one
	kept_top: int,

	saved_text:  [^]u8, // what is in the file, to mark what has changed
	saved_room:  int,
	saved_count: int, // -1: that is not known, or too much
	marks:       Marks_Known,
	language: Language,
	known: [TEXT_MOST / MARK_BYTES + 1]struct { // the first line that starts at this number of MARK_BYTES, or later
		at:    int,
		state: State,
	},
	known_count: int, // those that are known; the first is the start of the text
	last_lex: struct {
		valid: bool,
		at:    int,
		state: State,
	},
}

g_buffers: [TABS_MOST]Buffer
g_tabs: [TABS_MOST]^Buffer // from left to right
g_tab_count, g_tab: int
g: ^Buffer // the one that is worked on: that of the view with the keys, but for a moment
g_last_shown: ^Buffer // the one before that
g_is_folder: [app.FOLDERS_MOST]bool // of app.g_folders

// Opens what the program was given.
tabs_open :: proc "contextless" () {
	trouble := ""
	for i in 0 ..< app.g_folder_count {
		if text := slot_open(i); text != "" {
			trouble = text
		}
	}
	if g_tab_count > 0 {
		tab_show(0)
	} else if trouble != "" {
		ipc.exit(trouble)
	} else {
		blank_open()
	}
	if trouble != "" {
		g_message = trouble
	}
}

// A connection that is new: a file gets a tab, and a folder is where Ctrl+T looks. Returns what is wrong.
slot_open :: proc "contextless" (index: int) -> string {
	slot := &app.g_folders[index]
	error := ipc.fs_call(&slot.files, .Open)
	g_is_folder[index] = error == .None && bool(slot.channel.is_directory)
	if g_is_folder[index] {
		return ""
	}
	trouble := tab_open(slot, "")
	if trouble != "" {
		ipc.files_leave(&slot.files)
	}
	return trouble
}

// A text without a file, for an editor that has none or only folders.
blank_open :: proc "contextless" () {
	if tab_new() {
		text_open()
		g.path = "no file"
		if has_folder() {
			picker_open(.Files)
		} else {
			status_set("Ctrl+Shift+O opens a file, Ctrl+S saves this one")
		}
	}
}

// Takes a free place for a tab, and shows it. The caller fills it.
tab_new :: proc "contextless" () -> bool {
	for &b in g_buffers {
		if !b.used {
			intrinsics.mem_zero(&b, size_of(Buffer)) // it is too large for the stack
			b.used, b.undo_last, b.known_count, b.saved_count, b.encoding = true, -1, 1, -1, .Utf8
			g_tabs[g_tab_count] = &b
			g_tab_count += 1
			tab_show(g_tab_count - 1)
			return true
		}
	}
	return false
}

tab_show :: proc "contextless" (index: int) {
	if g_mode in PROMPTS {
		prompt_leave()
	}
	mode_rest()
	g_tab = clamp(index, 0, g_tab_count - 1)
	if g != g_tabs[g_tab] && g != nil {
		g_last_shown = g
	}
	g = g_tabs[g_tab]
	view_show(g)
	g_mode, g_pending, g_times, g_mouse.is_down, g_typed = .Normal, .None, 0, false, false
	selections_fix(&v.selections)
	insert_when_classic()
	g_dirty = true
	if g.stale {
		status_set(STALE)
	}
}

buffer_show :: proc "contextless" (b: ^Buffer) {
	for other, i in g_tabs[:g_tab_count] {
		if other == b {
			tab_show(i)
		}
	}
}

// Opens a file in a tab, or goes to the one that has it. Returns what is wrong.
tab_open :: proc "contextless" (slot: ^app.Folder, below: string) -> string {
	path: [ipc.PATH_BYTES_MOST + 16]u8
	name := path_make(slot, below, path[:])
	for b, i in g_tabs[:g_tab_count] {
		if b.slot != nil && b.path == name {
			tab_show(i)
			return "" if b.slot == slot else "It is open already"
		}
	}
	error := ipc.fs_call(&slot.files, .Open, below)
	switch {
	case error != .None && error != .Not_Found: return ipc.fs_error_text(error)
	case error == .None && bool(slot.channel.is_directory): return "That is a folder"
	case error == .None && slot.channel.size > TEXT_MOST: return "The file is larger than 4 MiB"
	}
	was := g_tab
	blank := g_tab_count == 1 && g.slot == nil && g.count == 0
	if !blank && !tab_new() {
		return "8 files are open, and that is the most"
	}
	text_open()
	file_of(slot, below)
	if trouble, _ := disk_read(); trouble != "" {
		g.modified = false
		if !blank {
			tab_drop()
			tab_show(was)
			g.group += 1
		} else {
			g.slot, g.path = nil, "no file"
		}
		return trouble
	}
	undo_forget() // it began like this
	undo_clean()
	selection_set(0, 0)
	mode_rest()
	g.last_change = 0
	g.indent = indent_find()
	if !g.there {
		status_set("A new file")
	} else if note := encoding_note(); note != "" {
		status_set(note)
	}
	return ""
}

@(private="file")
path_make :: proc "contextless" (slot: ^app.Folder, below: string, into: []u8) -> string {
	count := len(app.folder_path(slot, into))
	if below != "" {
		if count > 0 && into[count - 1] != '/' {
			count += copy(into[count:], "/")
		}
		count += copy(into[count:], below)
	}
	return string(into[:count])
}

@(private="file")
file_of :: proc "contextless" (slot: ^app.Folder, below: string) {
	g.slot = slot
	g.below_count = copy(g.below_bytes[:], below)
	g.path = path_make(slot, below, g.path_bytes[:])
	g.language = language_of(g.path)
}

// How a text is indented: as the first lines are that begin with a tab or with two spaces or more.
indent_find :: proc "contextless" () -> int {
	LOOKED :: 256 * 1024 // our choice: bytes
	for line := 0; line < min(g.count, LOOKED); line = line_end(line) + 1 {
		if g.text[line] == '\t' {
			return 0
		}
		spaces := text_start(line) - line
		if spaces >= 2 && spaces <= 8 && line + spaces < g.count && g.text[line + spaces] != '\n' && g.text[line + spaces] != '*' {
			return spaces
		}
	}
	return 2 if g.language == .Json || g.language == .Css || g.language == .Html else 0
}

below_of :: proc "contextless" (b: ^Buffer) -> string {
	return string(b.below_bytes[:b.below_count])
}

// What was typed for Ctrl+T: a path in one of the folders that we were given, or all of it from the volume on.
slot_find :: proc "contextless" (path: string) -> (slot: ^app.Folder, below: string) {
	buffer: [ipc.PATH_BYTES_MOST + 16]u8
	whole := ipc.has(path, ':')
	for &f, i in app.g_folders[:app.g_folder_count] {
		if !g_is_folder[i] || f.channel == nil {
			continue
		}
		if !whole {
			return &f, path
		}
		root := app.folder_path(&f, buffer[:])
		if len(path) > len(root) && path[:len(root)] == root {
			rest := path[len(root):]
			if rest[0] == '/' {
				return &f, rest[1:]
			}
			if root[len(root) - 1] == '/' {
				return &f, rest
			}
		}
	}
	return
}

path_open :: proc "contextless" (path: string) {
	slot, below := slot_find(path)
	if slot == nil || below == "" {
		status_set("That is in no folder that this editor was given")
	} else if trouble := tab_open(slot, below); trouble != "" {
		status_set(trouble)
	}
}

has_folder :: proc "contextless" () -> bool {
	for is, i in g_is_folder[:app.g_folder_count] {
		if is && app.g_folders[i].channel != nil {
			return true
		}
	}
	return false
}

// Whether something is lost with the tab. This may be all that is left of a file that is gone.
is_unsaved :: proc "contextless" (b: ^Buffer) -> bool {
	return b.modified || b.slot != nil && !b.there && b.count > 0
}

// Closes the tab on show, and the editor with the last one.
tab_close :: proc "contextless" (discard: bool) {
	if is_unsaved(g) && !discard {
		status_set("There are changes: ':w' saves them, ':q!' drops them")
		return
	}
	if g_tab_count == 1 {
		ipc.exit()
	}
	tab_drop()
	if g_last_shown != nil && g_last_shown.used && g_last_shown != g {
		buffer_show(g_last_shown)
	}
}

// Closes the view with the keys if there are others, or else the tab.
close :: proc "contextless" (discard: bool) {
	if !view_close() {
		tab_close(discard)
	}
}

// Gives back all that the tab on show has.
@(private="file")
tab_drop :: proc "contextless" () {
	mode_rest()
	jumps_forget(g)
	if g_last_shown == g {
		g_last_shown = nil
	}
	text_close()
	if g.slot != nil && g.below_count == 0 {
		ipc.files_leave(&g.slot.files)
	}
	gone := g
	gone.used = false
	copy(g_tabs[g_tab:], g_tabs[g_tab + 1:g_tab_count])
	g_tab_count -= 1
	// Whoever had it shows the next one.
	focus := v
	for &view in g_views {
		if view.is_used && view.b == gone {
			v, view.b, g = &view, nil, nil
			tab_show(g_tab)
		}
	}
	v = focus
	g = v.b
	for b, i in g_tabs[:g_tab_count] {
		g_tab = i if b == g else g_tab
	}
}

// The user wants the window closed, or `:qa`: nothing may be lost by that.
tabs_close :: proc "contextless" () {
	for b, i in g_tabs[:g_tab_count] {
		if is_unsaved(b) {
			tab_show(i)
			status_set("There are changes: ':w' saves them, ':q!' drops them")
			return
		}
	}
	ipc.exit()
}

// What was let go over the window gets tabs of its own.
files_drop :: proc "contextless" () {
	app.messages_read()
	g_dirty = true
	for &f in app.g_dropped[:app.g_dropped_count] {
		given_open(&f)
	}
	app.g_dropped_count = 0
}

@(private="file")
given_open :: proc "contextless" (f: ^app.Folder) {
	index := slot_take(f)
	if index < 0 {
		return
	}
	if trouble := slot_open(index); trouble != "" {
		status_set(trouble)
	} else if g_is_folder[index] {
		status_set("Ctrl+T opens files from that folder now")
	}
}

// Keeps a connection as long as a tab needs it. Returns its place, or -1, and then it is given back.
@(private="file")
slot_take :: proc "contextless" (f: ^app.Folder) -> int {
	index := 0
	for index < app.g_folder_count && app.g_folders[index].channel != nil {
		index += 1
	}
	if index == len(app.g_folders) {
		ipc.files_leave(&f.files)
		status_set("There is no room for more files")
		return -1
	}
	app.g_folders[index] = f^
	app.g_folder_count = max(app.g_folder_count, index + 1)
	return index
}

// -- Files that the user chooses, from anywhere --

@(private="file")
g_saves: ^Buffer // the text that a place is asked for

choose_open :: proc "contextless" () {
	app.choose_open(writes = true, many = true)
}

// Asks where to put the text on show, also if it has a file.
choose_save :: proc "contextless" () {
	name := "untitled.txt"
	if g.slot != nil {
		name = g.path
		for i := len(name) - 1; i >= 0; i -= 1 {
			if name[i] == '/' {
				name = name[i + 1:]
				break
			}
		}
	}
	if app.choose_save(name) {
		g_saves = g
	}
}

chosen_take :: proc "contextless" () {
	g_dirty = true
	for f in app.chosen_take() {
		f := f
		if app.g_choosing != .Save {
			given_open(&f)
			continue
		}
		index := -1
		if g_saves != nil && g_saves.used {
			index = slot_take(&f)
		} else {
			ipc.files_leave(&f.files)
		}
		if index < 0 {
			continue
		}
		buffer_show(g_saves)
		g_is_folder[index] = false
		if g.slot != nil && g.below_count == 0 {
			ipc.files_leave(&g.slot.files)
		}
		file_set(&app.g_folders[index], "")
		save(force = true) // the user was asked if there is one
	}
	g_saves = nil
}

// The text on show belongs to another file from now on, which it is not in yet.
@(private="file")
file_set :: proc "contextless" (slot: ^app.Folder, below: string) {
	file_of(slot, below)
	g.known_count, g.last_lex.valid = 1, false
	g.there, g.stale, g.modified = false, false, true
	g.seen = ipc.fs_watch(&slot.files)
}

// -- The disk --

NOT_READ :: "No memory to read the file: close another one first"
STALE :: "Changed on the disk: ':e!' reads it, ':w!' overwrites"

// Looks after files that somebody else has changed. A text without changes of its own follows the file.
disk_follow :: proc "contextless" () {
	shown := g
	defer g = shown
	for b in g_tabs[:g_tab_count] {
		g = b
		if b.slot != nil && ipc.fs_changed(&b.slot.files, &b.seen) && disk_differs() {
			g_dirty = true
			if b.modified || g_mode == .Ask && b == shown { // it would change below the question
				b.stale, b.modified = true, true
			} else if trouble, is_gone := disk_read(); is_gone {
				b.there = false
				if b == shown {
					status_set("The file is gone: ':w' makes it again")
				}
			} else if trouble != "" { // it is another one, but we do not know what is in it
				b.stale, b.modified = true, true
				if b == shown {
					status_set(trouble)
				}
				continue
			} else if b == shown {
				status_set(encoding_note() if b.is_unsound else "Read again, as it has changed on the disk")
			}
			if b.stale && b == shown {
				status_set(STALE)
			}
		}
	}
}

// Whether the file is another one than what was read or saved. Its time only counts seconds, so if that and the size
// are the same, a text without changes is compared.
@(private="file")
disk_differs :: proc "contextless" () -> bool {
	c := g.slot.channel
	error := ipc.fs_call(&g.slot.files, .Open, below_of(g))
	if error != .None || !g.there {
		return (error == .None) != g.there
	}
	if c.size != g.size || c.modified != g.time {
		return true
	}
	if g.modified {
		return false
	}
	if g.encoding != .Utf8 || g.has_mark {
		size := int(c.size)
		file, no_memory := ipc.memory_try(max(size, 1))
		if no_memory != .None {
			return true // disk_read says so
		}
		defer ipc.memory_free(file, max(size, 1))
		count, _ := ipc.fs_load(&g.slot.files, file[:size])
		return !is_in_file(file[:count])
	}
	if g.size != u64(g.count) {
		return false
	}
	for at := 0; at < g.count; {
		data, broken := ipc.fs_read(&g.slot.files, u64(at), min(g.count - at, ipc.FILE_BYTES))
		if broken != .None || len(data) == 0 || string(data) != string(g.text[at:][:len(data)]) {
			return true
		}
		at += len(data)
	}
	return false
}

// Puts what is in the file in the place of the text, as one edit of the part that differs, so the cursor stays where
// it was and undo brings back the text. Returns what is wrong, and then the text stays; and whether there is no file.
disk_read :: proc "contextless" () -> (trouble: string, is_gone: bool) {
	c := g.slot.channel
	g.seen = ipc.fs_watch(&g.slot.files)
	error := ipc.fs_call(&g.slot.files, .Open, below_of(g))
	if error == .Not_Found && g.count == 0 && !g.there {
		g.stale = false
		undo_clean()
		saved_keep()
		return
	}
	switch {
	case error != .None: return ipc.fs_error_text(error), error == .Not_Found
	case bool(c.is_directory): return "That is a folder", true
	case c.size > TEXT_MOST: return "The file is larger than 4 MiB", false
	}
	size, file_size, time := int(c.size), c.size, c.modified
	if size > 0 || g.count > 0 {
		file, no_memory := ipc.memory_try(max(size, 1))
		if no_memory != .None {
			return NOT_READ, false
		}
		defer ipc.memory_free(file, max(size, 1))
		if count, _ := ipc.fs_load(&g.slot.files, file[:size]); count < size {
			return ipc.fs_error_text(.Broken), false
		}
		text, how, memory, room, wrong := text_in(file[:size])
		defer if memory != nil {
			ipc.memory_free(memory, room)
		}
		if wrong != "" {
			return wrong, false
		}
		size = len(text)
		same := 0
		for same < min(size, g.count) && text[same] == g.text[same] {
			same += 1
		}
		tail := 0
		for tail < min(size, g.count) - same && text[size - 1 - tail] == g.text[g.count - 1 - tail] {
			tail += 1
		}
		g.group += 1
		if !replace(same, g.count - tail, string(text[same:size - tail])) {
			return NOT_READ, false
		}
		g.written = how
	}
	g.there, g.size, g.time = true, file_size, time
	g.is_recoded = false
	g.stale = false
	undo_clean()
	saved_keep()
	return
}

// The file on the disk stays as it was until the new one is complete.
save :: proc "contextless" (force := false) -> bool {
	if g.slot == nil {
		choose_save()
		return false
	}
	files := &g.slot.files
	error := ipc.replace_begin(files, below_of(g)) // from here on nobody else can change it
	if error == .None {
		disk_follow()
		if g.stale && !force {
			ipc.fs_call(files, .Forget)
			status_set(STALE)
			return false
		}
		file, memory, room, trouble := file_of_text()
		defer if memory != nil {
			ipc.memory_free(memory, room)
		}
		if trouble != "" {
			ipc.fs_call(files, .Forget)
			status_set(trouble)
			return false
		}
		error = ipc.replace_end(files, file)
	}
	if error != .None {
		status_set(ipc.fs_error_text(error))
		return false
	}
	g.seen = ipc.fs_watch(files)
	if ipc.fs_call(files, .Open, below_of(g)) == .None {
		g.there, g.size, g.time = true, files.channel.size, files.channel.modified
	}
	status_set("Saved")
	if g.is_recoded { // it is read as this from now on
		g.chosen = .Unknown if g.encoding == .Utf8 || g.has_mark else g.encoding
		g.is_recoded = false
	}
	g.stale = false
	g_typed = false
	undo_clean()
	saved_keep()
	return true
}

// Gives a text without a file one, which must not be there yet.
save_as :: proc "contextless" (path: string) {
	if g.slot != nil {
		status_set("It has a file already: Ctrl+Shift+S takes another")
		return
	}
	slot, below := slot_find(path)
	if slot == nil || below == "" {
		status_set("That is in no folder that this editor was given")
		return
	}
	if error := ipc.fs_call(&slot.files, .Open, below); error != .Not_Found {
		status_set("That is there already" if error == .None else ipc.fs_error_text(error))
		return
	}
	file_set(slot, below)
	save()
}
