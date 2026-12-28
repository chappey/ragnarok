package compare

import "lib:fmt"
import "lib:ipc"
import "lib:text/diff"
import "lib:ui/app"

// The two texts. A file is only ever saved over what was read from it: if anything else has changed it, it stays.

BYTES_MOST :: 16 << 20 // our choice: of one file
LINES_MOST :: 1 << 20 // our choice: of both, so that all fits into the 128 MiB of a task
STEPS_MOST :: 1 << 26 // our choice: one to three seconds, the more the larger the files are
// Between two changes there is an equal line in both texts, so there are at most a third as many as lines.
#assert(2 * BYTES_MOST + LINES_MOST * (size_of(diff.Line) + 2 * size_of(i32) + size_of(Row)) + LINES_MOST / 3 * size_of(Hunk) < 88 << 20)

// What tells one state of a file from another
Stamp :: struct {
	size:     u64,
	modified: i64,
}

File :: struct {
	using text: diff.Text,
	measure:    Measure,
	room:       []diff.Line, // of the lines
	refused:    string, // why it cannot be shown
	files:      ^ipc.Files,
	path:       string, // from what the program was given on
	stamp:      Stamp,
	is_missing: bool, // the other folder has it. It is made once something was copied to it
	path_bytes: [ipc.PATH_BYTES_MOST]u8,
	name_bytes: [2 * ipc.PATH_BYTES_MOST + 24]u8,
	name:       string,
}

g_files: [2]File // the old and the new one
g_merge: Merge
g_changed: [2]int // lines that are only in this text

// Whether something was copied that can still be saved.
is_unsaved :: proc "contextless" () -> bool {
	for file, side in g_files {
		if g_merge.changed[side] > 0 && file.files != nil {
			return true
		}
	}
	return false
}

pair_close :: proc "contextless" () {
	for &file in g_files {
		if file.bytes != nil {
			ipc.memory_free(raw_data(file.bytes), max(len(file.bytes), 1))
		}
		if file.room != nil {
			ipc.memory_free(([^]u8)(raw_data(file.room)), len(file.room) * size_of(diff.Line))
		}
		file.text, file.room, file.measure = {}, nil, {}
		file.refused, file.name, file.path, file.files, file.is_missing = "", "", "", nil, false
	}
	if g_rows != nil {
		ipc.memory_free(([^]u8)(raw_data(g_rows)), len(g_rows) * size_of(Row))
	}
	if g_merge.hunks != nil {
		ipc.memory_free(([^]u8)(raw_data(g_merge.hunks)), len(g_merge.hunks) * size_of(Hunk))
	}
	merge_begin(&g_merge, nil, nil, nil)
	g_rows, g_count, g_hunk, g_changed = nil, 0, 0, {}
	g_top, g_left, g_columns_most, g_map_height = 0, 0, 0, 0
	marks_forget()
}

// Loads both, by what the program was given and the path from there on, and shows the first change. Returns why there is
// nothing to show, or "".
pair_compare :: proc "contextless" (path: string, missing: [2]bool) -> string {
	pair_close()
	for &file, side in g_files {
		f := &app.g_folders[side]
		file.files, file.is_missing = &f.files, missing[side]
		file.path = string(file.path_bytes[:copy(file.path_bytes[:], path)])
		root := string(f.root[:f.root_count])
		file.name = fmt.bprintf(file.name_bytes[:], "%i:/%s%s%s", int(f.volume), root, "/" if root != "" && path != "" else "", path)
		file.refused = file_load(&file)
	}
	old, new := &g_files[0], &g_files[1]
	if old.refused != "" || new.refused != "" {
		return "These cannot be compared"
	}
	if string(old.bytes) == string(new.bytes) {
		return "One is not there, and the other one is empty" if missing != {} else "The files are the same"
	}
	lines := old.measure.lines + new.measure.lines
	if lines > LINES_MOST {
		return "Both files together have more than a million lines"
	}
	for &file in g_files {
		count := file.measure.lines
		room := ([^]diff.Line)(ipc.memory_new(max(count, 1) * size_of(diff.Line)))
		file.room = room[:max(count, 1)]
		file.text, _ = diff.text_split(file.bytes, room[:count])
	}
	work := diff.work_count(old, new)
	memory := ipc.memory_new(work * size_of(i32))
	diff.compare(old, new, ([^]i32)(memory)[:work], STEPS_MOST)
	ipc.memory_free(memory, work * size_of(i32))
	for file, i in g_files {
		for line in file.lines[:file.count] {
			g_changed[i] += 1 if line.changed else 0
		}
	}
	g_columns_most = max(old.measure.columns, new.measure.columns)
	if ends := old.measure.ends + new.measure.ends; card(ends) > 1 {
		g_columns_most += END_COLUMNS
	}
	count := hunks_make(old, new, nil)
	hunks := ([^]Hunk)(ipc.memory_new(count * size_of(Hunk)))[:count]
	hunks_make(old, new, hunks)
	merge_begin(&g_merge, old, new, hunks)
	g_rows = ([^]Row)(ipc.memory_new(lines * size_of(Row)))[:lines]
	rows_make()
	hunk_show(1)
	return ""
}

@(private="file")
file_load :: proc "contextless" (file: ^File) -> string {
	if file.is_missing {
		return ""
	}
	f := file.files
	if error := ipc.fs_call(f, .Open, file.path); error != .None {
		return ipc.fs_error_text(error)
	}
	if f.channel.is_directory {
		return "That is a folder"
	}
	file.stamp = {f.channel.size, f.channel.modified}
	if file.stamp.size > BYTES_MOST {
		return "It has more than 16 MiB"
	}
	size := int(file.stamp.size)
	file.bytes = ipc.memory_new(max(size, 1))[:size]
	if count, error := ipc.fs_load(f, file.bytes); count < size {
		return ipc.fs_error_text(error if error != .None else .Broken)
	}
	error: Text_Error
	file.measure, error = text_measure(file.bytes)
	switch error {
	case .None:
	case .Binary:   return "Not a text file: it has zero bytes"
	case .Not_Utf8: return "Not valid UTF-8"
	}
	return ""
}

pair_reload :: proc "contextless" (discard: bool) {
	if !discard && is_unsaved() {
		message_set("Not saved: 'R' drops the changes and reads both files again")
		return
	}
	if g_files[0].files == nil {
		given_compare()
		return
	}
	path: [ipc.PATH_BYTES_MOST]u8
	count := copy(path[:], g_files[0].path)
	missing: [2]bool
	for &file, side in g_files { // the other side may have been made by now
		missing[side] = file.is_missing && ipc.fs_call(file.files, .Open, file.path) == .Not_Found
	}
	g_refused = "Comparing..."
	window_draw()
	g_refused = pair_compare(string(path[:count]), missing)
	message_set("Read again", good = true)
}

// -- Saving --

g_copied: int // the side that the user is asked about

// Writes each file that something was copied to. For one that can only be read the user says where.
save :: proc "contextless" () {
	saved, waits := 0, 0
	for &file, side in g_files {
		if g_merge.changed[side] == 0 {
			continue
		}
		if !file.files.writable {
			start := len(file.name)
			for start > 0 && file.name[start - 1] != '/' {
				start -= 1
			}
			if app.choose_save(file.name[start:]) {
				g_copied = side
			}
			return
		}
		waits += 1
		if problem := file_save(&file, side); problem != "" {
			message_set(problem)
			return
		}
		saved += 1
	}
	switch {
	case waits == 0: message_set("Nothing has changed: '>' and '<' copy a change")
	case saved == 1: message_set("Saved", good = true)
	case:            message_set("Saved both files", good = true)
	}
}

// Writes the text of a side to where the user wants it. What it was read from stays on show.
copy_save :: proc "contextless" () {
	to, ok := app.chosen_take()
	if !ok {
		return
	}
	defer ipc.files_leave(&to.files)
	if g_merge.changed[g_copied] == 0 { // it was undone while the user looked for a place
		message_set("Nothing was saved, as nothing is changed on that side any more")
		return
	}
	error := ipc.replace_begin(&to.files, "")
	if error == .None {
		error = file_write(&to.files, g_copied)
	}
	if error != .None {
		message_set(ipc.fs_error_text(error))
		return
	}
	merge_saved(&g_merge, g_copied)
	message_set("Saved. 's' again saves the other side" if is_unsaved() else "Saved", good = true)
}

// Returns why it could not be saved, or "".
@(private="file")
file_save :: proc "contextless" (file: ^File, side: int) -> string {
	if error := ipc.replace_begin(file.files, file.path); error != .None { // from here on nobody else can change it
		return ipc.fs_error_text(error)
	}
	same, error := file_same(file, side)
	if error != .None && error != .Not_Found {
		ipc.fs_call(file.files, .Forget)
		return ipc.fs_error_text(error)
	}
	if !same {
		ipc.fs_call(file.files, .Forget)
		return "Something else has changed that file, so it stays as it is: 'R' reads both again"
	}
	if error = file_write(file.files, side); error != .None {
		return ipc.fs_error_text(error)
	}
	merge_saved(&g_merge, side)
	file.is_missing, file.stamp = false, {}
	if ipc.fs_call(file.files, .Open, file.path) == .None {
		file.stamp = {file.files.channel.size, file.files.channel.modified}
	}
	return ""
}

// Whether the file is still what was read or saved last. Its time has steps of two seconds on exFAT, so that alone does
// not tell, and all bytes are compared.
@(private="file")
file_same :: proc "contextless" (file: ^File, side: int) -> (same: bool, error: ipc.Fs_Error) {
	error = ipc.fs_call(file.files, .Open, file.path)
	if file.is_missing {
		return error == .Not_Found, error
	}
	c := file.files.channel
	if error != .None || c.is_directory || file.stamp != {c.size, c.modified} {
		return
	}
	pieces := Pieces{merge = &g_merge, side = side, saved = true}
	rest: []u8
	for at := u64(0); at < file.stamp.size; {
		data := ipc.fs_read(file.files, at) or_return
		if len(data) == 0 {
			return
		}
		at += u64(len(data))
		for len(data) > 0 {
			if len(rest) == 0 {
				ok: bool
				if rest, ok = piece_next(&pieces); !ok {
					return
				}
				continue
			}
			count := min(len(rest), len(data))
			if string(rest[:count]) != string(data[:count]) {
				return
			}
			rest, data = rest[count:], data[count:]
		}
	}
	for piece in piece_next(&pieces) {
		if len(piece) > 0 {
			return
		}
	}
	return len(rest) == 0, .None
}

// After ipc.replace_begin. The old file stays until the new one is complete.
@(private="file")
file_write :: proc "contextless" (f: ^ipc.Files, side: int) -> ipc.Fs_Error {
	pieces := Pieces{merge = &g_merge, side = side}
	rest: []u8
	for {
		count := pieces_read(&pieces, &rest, f.channel.data.bytes[:])
		if count == 0 {
			break
		}
		f.channel.count = u32(count)
		if error := ipc.fs_call(f, .Write); error != .None {
			ipc.fs_call(f, .Forget)
			return error
		}
	}
	return ipc.fs_call(f, .Keep)
}
