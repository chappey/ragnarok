package edit

import "lib:app"
import "lib:ipc"

/*
The files that are open, each in a tab with a text, a selection and an undo log of its own. A tab reaches its file
through the connection that the editor was given for it, or for the folder that it is in. There is no other way to
a file. Services 8.2, 8.12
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

	text:     [^]u8,
	room:     int, // bytes in `text`
	count:    int,
	modified: bool,
	line: struct { // a place whose line number is known; the next one asked for is usually near
		at, number: int,
	},

	undo:      []u8,
	undo_end:  int,
	undo_last: int, // the edit that undo takes back, or -1
	undo_next: int, // the one that redo does again, if it is before the end
	group:     int,

	// The selection is from the one to the other, with both characters. The cursor is on `head`.
	anchor, head: int,
	column:       int, // where moving up and down wants to be
	top:          int, // the start of the first line on show
	left:         int, // the first column on show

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
g: ^Buffer // the one on show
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
	g_message = trouble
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

// A text without a file, for an editor that has only folders.
blank_open :: proc "contextless" () {
	if tab_new() {
		text_open()
		g.path = "no file"
		prompt_begin(.Open)
	}
}

// Takes a free place for a tab, and shows it. The caller fills it.
tab_new :: proc "contextless" () -> bool {
	for &b in g_buffers {
		if !b.used {
			b = {used = true, undo_last = -1, known_count = 1}
			g_tabs[g_tab_count] = &b
			g_tab_count += 1
			tab_show(g_tab_count - 1)
			return true
		}
	}
	return false
}

tab_show :: proc "contextless" (index: int) {
	g_tab = clamp(index, 0, g_tab_count - 1)
	g = g_tabs[g_tab]
	g_mode, g_pending, g_times, g_dragging, g_typed = .Normal, 0, 0, false, false
	g_dirty = true
	if g.stale {
		status_set(STALE)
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
	if trouble := disk_read(); trouble != "" {
		g.modified = false
		if !blank {
			tab_drop()
			tab_show(was)
		} else {
			g.slot, g.path = nil, "no file"
		}
		return trouble
	}
	g.undo_end, g.undo_last, g.undo_next = 0, -1, 0 // it began like this
	g.anchor, g.head = 0, 0
	g_mode = .Normal
	if !g.there {
		status_set("A new file")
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
	language_set(g.path)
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
	at := g_tab
	tab_drop()
	tab_show(at)
}

// Gives back all that the tab on show has.
@(private="file")
tab_drop :: proc "contextless" () {
	text_close()
	if g.slot != nil && g.below_count == 0 {
		ipc.files_leave(&g.slot.files)
	}
	g.used = false
	copy(g_tabs[g_tab:], g_tabs[g_tab + 1:g_tab_count])
	g_tab_count -= 1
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
		index := 0
		for index < app.g_folder_count && app.g_folders[index].channel != nil {
			index += 1
		}
		if index == len(app.g_folders) {
			ipc.files_leave(&f.files)
			status_set("There is no room for more files")
			continue
		}
		app.g_folders[index] = f
		app.g_folder_count = max(app.g_folder_count, index + 1)
		if trouble := slot_open(index); trouble != "" {
			status_set(trouble)
		} else if g_is_folder[index] {
			status_set("Ctrl+T opens files from that folder now")
		}
	}
	app.g_dropped_count = 0
}

// -- The disk --

STALE :: "Changed on the disk: ':e!' reads it, ':w!' overwrites"

// Looks after files that somebody else has changed. A text without changes of its own follows the file.
disk_follow :: proc "contextless" () {
	shown := g
	for b in g_tabs[:g_tab_count] {
		g = b
		if b.slot != nil && ipc.fs_changed(&b.slot.files, &b.seen) && disk_differs() {
			g_dirty = true
			if b.modified {
				b.stale = true
			} else if trouble := disk_read(); trouble != "" {
				b.there = false
				if b == shown {
					status_set("The file is gone: ':w' makes it again")
				}
			} else if b == shown {
				status_set("Read again, as it has changed on the disk")
			}
			if b.stale && b == shown {
				status_set(STALE)
			}
		}
	}
	g = shown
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
	if g.modified || g.size != u64(g.count) {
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
// it was and undo brings back the text. Returns what is wrong.
disk_read :: proc "contextless" () -> string {
	c := g.slot.channel
	g.seen = ipc.fs_watch(&g.slot.files)
	error := ipc.fs_call(&g.slot.files, .Open, below_of(g))
	if error == .Not_Found && g.count == 0 && !g.there {
		g.modified, g.stale = false, false
		return ""
	}
	switch {
	case error != .None: return ipc.fs_error_text(error)
	case bool(c.is_directory): return "That is a folder"
	case c.size > TEXT_MOST: return "The file is larger than 4 MiB"
	}
	size, time := int(c.size), c.modified
	if size > 0 || g.count > 0 {
		file := ipc.memory_new(max(size, 1))
		defer ipc.memory_free(file, max(size, 1))
		if count, _ := ipc.fs_load(&g.slot.files, file[:size]); count < size {
			return ipc.fs_error_text(.Broken)
		}
		same := 0
		for same < min(size, g.count) && file[same] == g.text[same] {
			same += 1
		}
		tail := 0
		for tail < min(size, g.count) - same && file[size - 1 - tail] == g.text[g.count - 1 - tail] {
			tail += 1
		}
		end := g.count - tail
		g.group += 1
		if !replace(same, end, string(file[same:size - tail])) {
			return "There is no room for the file"
		}
		for place in ([2]^int{&g.anchor, &g.head}) {
			if place^ >= end {
				place^ += size - tail - end
			} else if place^ > same {
				place^ = same
			}
			place^ = whole(clamp(place^, 0, g.count))
		}
	}
	g.there, g.size, g.time = true, u64(size), time
	g.modified, g.stale = false, false
	return ""
}

// The file on the disk stays as it was until the new one is complete.
save :: proc "contextless" (force := false) -> bool {
	if g.slot == nil {
		status_set("This text has no file yet: ':w name' gives it one")
		return false
	}
	disk_follow()
	if g.stale && !force {
		status_set(STALE)
		return false
	}
	files := &g.slot.files
	error := ipc.fs_call(files, .Create, below_of(g))
	if error == .None {
		for at := 0; error == .None; {
			c := files.channel
			count := copy(c.data.bytes[:], g.text[at:g.count])
			c.count = u32(count)
			error = ipc.fs_call(files, .Write)
			at += count
			if count < ipc.FILE_BYTES {
				break
			}
		}
		end := ipc.fs_call(files, .Keep if error == .None else .Forget)
		error = end if error == .None else error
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
	g.modified, g.stale = false, false
	return true
}

// Gives a text without a file one, which must not be there yet.
save_as :: proc "contextless" (path: string) {
	if g.slot != nil {
		status_set("It has a file already")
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
	file_of(slot, below)
	g.known_count, g.last_lex.valid = 1, false
	g.seen = ipc.fs_watch(&slot.files)
	save()
}
