package files

import "lib:app"
import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:ui"
import "lib:walk"
import "lib:zip"

// What is done with several files and folders at once, or with all that is in a folder. It is done in one go, and
// job_breathe looks at the window now and then, so that the user can stop it. Services 23.7

// Our choices
JOB_BYTES     :: 2 << 20 // for the names of what it is done with
JOB_WALK      :: 1 << 20
JOB_LIST      :: 4 << 20 // the central directory of an archive
JOB_FILE      :: 4 << 20 // a file up to here is packed in memory
JOB_LOOK_US   :: u64(100_000)
JOB_SHOWN_US  :: u64(300_000) // before it says that it works
NAMES_TRIED   :: 1000

Job :: struct {
	what:            string, // for the status line, or "" if there is none
	stopped, failed: bool,
	done:            u64, // files and folders
	began_us, look_us: u64,
}

g_job: Job

// What was marked, or else what is picked: names in the folder that is shown.
Picks :: struct {
	bytes:  []u8, // each with a 0 behind it
	count:  int,
	at:     int, // of the folders that were given
	folder: [PATH_MOST]u8, // the path there
	folder_count: int,
}

g_picks: Picks // for the job that is running
g_held: Picks // for a paste: copied or cut
g_held_cut: bool

g_marks: [ENTRIES_MOST]bool // of g_entries
g_mark_count: int
g_anchor: int // the row that Shift goes from

// -- Marks --

marks_clear :: proc "contextless" () {
	g_marks, g_mark_count = {}, 0
}

mark_set :: proc "contextless" (row: int, on: bool) {
	entry := g_shown[row]
	if g_marks[entry] != on {
		g_marks[entry] = on
		g_mark_count += 1 if on else -1
	}
}

mark_toggle :: proc "contextless" (row: int) {
	if g_at != TOP && row < g_list.count {
		mark_set(row, !g_marks[g_shown[row]])
		g_anchor = row
	}
}

// All in the list, or none if all are.
marks_all :: proc "contextless" () {
	if g_at == TOP {
		return
	}
	on := false
	for row in 0 ..< g_list.count {
		on ||= !g_marks[g_shown[row]]
	}
	for row in 0 ..< g_list.count {
		mark_set(row, on)
	}
}

// A click with Control or Shift. False if neither is down.
mark_click :: proc "contextless" (before: int) -> bool {
	switch {
	case g_at == TOP:
		return false
	case app.control_held():
		if g_mark_count == 0 && before < g_list.count && before != g_list.picked { // the one that was picked belongs to it
			mark_set(before, true)
		}
		mark_toggle(g_list.picked)
		return true
	case app.shift_held():
		from := g_anchor if g_mark_count > 0 else before
		marks_clear()
		for row in min(from, g_list.picked) ..= min(max(from, g_list.picked), g_list.count - 1) {
			mark_set(row, true)
		}
		g_anchor = from
		return true
	}
	g_anchor = g_list.picked
	return false
}

// Keeps the names, as the list changes meanwhile. False if there are none.
picks_take :: proc "contextless" (p: ^Picks) -> bool {
	if g_at == TOP || g_list.count == 0 {
		message_set("Open a folder first" if g_at == TOP else "There is nothing here")
		return false
	}
	if p.bytes == nil {
		p.bytes = ipc.memory_new(JOB_BYTES)[:JOB_BYTES]
	}
	p.at, p.folder_count, p.count = g_at, copy(p.folder[:], path_now()), 0
	add :: proc "contextless" (p: ^Picks, entry: ^Entry) {
		p.count += copy(p.bytes[p.count:], ui.field_text(&entry.name))
		p.bytes[p.count] = 0
		p.count += 1
	}
	#assert(ENTRIES_MOST * (NAME_MOST + 1) <= JOB_BYTES)
	if g_mark_count == 0 {
		add(p, picked_entry())
		return true
	}
	for entry in g_order[:g_count] {
		if g_marks[entry] {
			add(p, &g_entries[entry])
		}
	}
	return true
}

picks_next :: proc "contextless" (p: ^Picks, at: ^int) -> (name: string, ok: bool) {
	from := at^
	if from >= p.count {
		return
	}
	for p.bytes[at^] != 0 {
		at^ += 1
	}
	at^ += 1
	return string(p.bytes[from:at^ - 1]), true
}

picks_folder :: proc "contextless" (p: ^Picks) -> string {
	return string(p.folder[:p.folder_count])
}

// How many there are, for a question: the name of the only one, or their number.
picks_text :: proc "contextless" (text: ^ui.Phrase) {
	text.count = 0
	if g_mark_count == 0 {
		ui.phrase_add(text, ui.field_text(&picked_entry().name))
		return
	}
	ui.phrase_number(text, u64(g_mark_count))
	ui.phrase_add(text, " marked" if g_mark_count > 1 else " marked one")
}

// -- The job --

job_begin :: proc "contextless" (what: string) {
	g_message_count = 0
	now := ipc.now_us()
	g_job = {what = what, began_us = now, look_us = now + JOB_LOOK_US}
}

job_end :: proc "contextless" () {
	if g_job.stopped {
		message_set("Stopped")
	}
	g_job.what = ""
	marks_clear()
	folder_reread()
}

// False to go no further: the user has stopped it, or something has failed.
job_breathe :: proc "contextless" () -> bool {
	if now := ipc.now_us(); now >= g_job.look_us {
		for event, key in app.next() {
			if event.kind == .Key && key == keys.ESCAPE {
				g_job.stopped = true
			}
			if event.kind == .Drop {
				app.dropped_forget()
			}
		}
		if now >= g_job.began_us + JOB_SHOWN_US {
			view_draw()
		}
		g_job.look_us = ipc.now_us() + JOB_LOOK_US
	}
	return !g_job.stopped && !g_job.failed
}

// Notes why it cannot go on. Returns false, for the caller to do as well.
job_fail :: proc "contextless" (what: string, error: ipc.Fs_Error, name := "") -> bool {
	message_set(what, name, ": " if name != "" else "", ipc.fs_error_text(error))
	g_job.failed = true
	return false
}

Path_Text :: struct {
	bytes: [PATH_MOST]u8,
	count: int,
}

path_text :: proc "contextless" (p: ^Path_Text) -> string {
	return string(p.bytes[:p.count])
}

// Puts names behind each other, with a slash between them. False, and the job has failed, if no path is that long.
path_make :: proc "contextless" (into: ^Path_Text, parts: ..string) -> bool {
	into.count = 0
	for part in parts {
		if part == "" {
			continue
		}
		if into.count + 1 + len(part) > len(into.bytes) {
			return job_fail("A path would be too long: ", .Refused, part)
		}
		if into.count > 0 {
			into.bytes[into.count] = '/'
			into.count += 1
		}
		into.count += copy(into.bytes[into.count:], part)
	}
	return true
}

// Finds a name in a folder that nothing has yet: the wanted one, or with a number in front of its ending.
free_name :: proc "contextless" (files: ^ipc.Files, folder, name: string, into: ^Path_Text) -> bool {
	dot := len(name)
	for i := len(name) - 1; i > 0; i -= 1 {
		if name[i] == '.' {
			dot = i
			break
		}
	}
	for number in 1 ..= NAMES_TRIED {
		text: [NAME_MOST + 8]u8
		tried := name if number == 1 else fmt.bprintf(text[:], "%s-%i%s", name[:dot], number, name[dot:])
		path_make(into, folder, tried) or_return
		error := ipc.fs_call(files, .Open, path_text(into))
		if error == .Not_Found {
			return true
		}
		if error != .None {
			return job_fail("Cannot look at ", error, tried)
		}
	}
	return job_fail("There are too many files with the name ", .Exists, name)
}

// Copies one file. The source and the target can be the same connection: what is written and what is open are two
// things to the service.
file_copy :: proc "contextless" (from: ^ipc.Files, source: string, to: ^ipc.Files, target: string) -> bool {
	@(static) chunk: [ipc.FILE_BYTES]u8
	if error := ipc.fs_call(from, .Open, source); error != .None {
		return job_fail("Cannot read ", error, source)
	}
	if error := ipc.fs_call(to, .Create, target); error != .None {
		return job_fail("Cannot write ", error, target)
	}
	error := ipc.Fs_Error.None
	offset := u64(0)
	for {
		data: []u8
		if data, error = ipc.fs_read(from, offset); error != .None {
			break
		}
		count := copy(chunk[:], data)
		offset += u64(count)
		to.channel.count = u32(copy(to.channel.data.bytes[:], chunk[:count]))
		if error = ipc.fs_call(to, .Write); error != .None || count < len(chunk) {
			break
		}
		if !job_breathe() {
			break
		}
	}
	if error != .None || g_job.stopped {
		ipc.fs_call(to, .Forget)
		return job_fail("Cannot copy ", error, source) if error != .None else false
	}
	if error = ipc.fs_call(to, .Keep); error != .None {
		return job_fail("Cannot write ", error, target)
	}
	g_job.done += 1
	return true
}

g_walk: walk.Walk
g_walk_memory: []u8

walk_start :: proc "contextless" (files: ^ipc.Files, folder: string) {
	if g_walk_memory == nil {
		g_walk_memory = ipc.memory_new(JOB_WALK)[:JOB_WALK]
	}
	walk.begin(&g_walk, files, folder, g_walk_memory, hidden = true)
}

// Whether the walk has seen all there is.
walk_whole :: proc "contextless" () -> bool {
	if g_walk.failed > 0 {
		return job_fail("A folder cannot be read: ", g_walk.error)
	}
	if g_walk.is_cut {
		message_set("There is too much in that folder")
		g_job.failed = true
		return false
	}
	return true
}

is_directory :: proc "contextless" (files: ^ipc.Files, path: string) -> (is, ok: bool) {
	error := ipc.fs_call(files, .Open, path)
	if error != .None {
		return false, job_fail("Cannot open ", error, path)
	}
	return bool(files.channel.is_directory), true
}

// Copies a file, or a folder and all in it. What is there already is never written over: `target` is a free name.
tree_copy :: proc "contextless" (from: ^ipc.Files, source: string, to: ^ipc.Files, target: string) -> bool {
	if !(is_directory(from, source) or_return) {
		return file_copy(from, source, to, target)
	}
	if error := ipc.fs_call(to, .Make_Directory, target); error != .None {
		return job_fail("Cannot make the folder ", error, target)
	}
	walk_start(from, source)
	@(static) path: Path_Text
	for entry in walk.next(&g_walk) {
		job_breathe() or_return
		path_make(&path, target, entry.path[len(source) + (1 if source != "" else 0):]) or_return
		if !entry.is_folder {
			file_copy(from, entry.path, to, path_text(&path)) or_return
			continue
		}
		if error := ipc.fs_call(to, .Make_Directory, path_text(&path)); error != .None {
			return job_fail("Cannot make the folder ", error, path_text(&path))
		}
	}
	return walk_whole()
}

// Removes a file, or a folder and all in it. The path that it is at is all it has to remember.
tree_remove :: proc "contextless" (files: ^ipc.Files, path: string) -> bool {
	@(static) at: Path_Text
	path_make(&at, path) or_return
	if !(is_directory(files, path) or_return) {
		return entry_remove(files, path)
	}
	for {
		job_breathe() or_return
		if error := ipc.fs_call(files, .Open, path_text(&at)); error != .None {
			return job_fail("Cannot open ", error, path_text(&at))
		}
		down := false
		for {
			error := ipc.fs_call(files, .Next)
			if error == .Not_Found {
				break
			}
			if error != .None {
				return job_fail("Cannot read ", error, path_text(&at))
			}
			c := files.channel
			name := string(c.name[:min(c.name_count, NAME_MOST)])
			if at.count + 1 + len(name) > len(at.bytes) {
				return job_fail("A path is too long: ", .Refused, name)
			}
			up := at.count
			at.bytes[at.count] = '/'
			at.count += 1 + copy(at.bytes[at.count + 1:], name)
			if c.is_directory {
				down = true
				break
			}
			entry_remove(files, path_text(&at)) or_return // the place in the folder stays, as it is a number of ours
			at.count = up
			job_breathe() or_return
		}
		if down {
			continue
		}
		entry_remove(files, path_text(&at)) or_return
		if at.count <= len(path) {
			return true
		}
		for at.bytes[at.count - 1] != '/' {
			at.count -= 1
		}
		at.count -= 1
	}
}

entry_remove :: proc "contextless" (files: ^ipc.Files, path: string) -> bool {
	if error := ipc.fs_call(files, .Remove, path); error != .None {
		return job_fail("Cannot remove ", error, path)
	}
	g_job.done += 1
	return true
}

// -- What the user asks for --

// Remembers them for a paste.
held_take :: proc "contextless" (cut: bool) {
	if cut && !change_allowed() {
		return
	}
	if !picks_take(&g_held) {
		return
	}
	g_held_cut = cut
	g_told.count = 0
	picks_text(&g_told)
	ui.phrase_add(&g_told, ": Ctrl+V moves here" if cut else ": Ctrl+V copies here")
}

held_paste :: proc "contextless" () {
	if g_held.count == 0 {
		message_set("Nothing was copied or cut")
		return
	}
	if !change_allowed() {
		return
	}
	job_begin("Moving" if g_held_cut else "Copying")
	@(static) source, target: Path_Text
	from, to := &app.g_folders[g_held.at].files, &app.g_folders[g_at].files
	last: Name
	at := 0
	for name in picks_next(&g_held, &at) {
		if !job_breathe() || !path_make(&source, picks_folder(&g_held), name) {
			break
		}
		if paste_one(from, path_text(&source), to, name, &target) {
			last = name_of(path_text(&target)[g_path_count + (1 if g_path_count > 0 else 0):])
		} else {
			break
		}
	}
	if g_held_cut {
		g_held.count = 0
	}
	job_end()
	picked_find(ui.field_text(&last))
}

@(private="file")
paste_one :: proc "contextless" (from: ^ipc.Files, source: string, to: ^ipc.Files, name: string, target: ^Path_Text) -> bool {
	// Into itself it would never end.
	full: [PATH_MOST + 32]u8
	above := string(full[:copy(full[:], path_full(g_held.at, source))])
	here := path_full(g_at, path_now())
	if fmt.starts_fold(here, above) && (len(here) == len(above) || here[len(above)] == '/') {
		return job_fail("A folder cannot go into itself: ", .Refused, name)
	}
	if g_held_cut && from == to {
		path_make(target, path_now(), name) or_return
		if source == path_text(target) { // it is here already
			return true
		}
		free_name(to, path_now(), name, target) or_return
		if error := ipc.fs_move(to, source, path_text(target)); error != .None {
			return job_fail("Cannot move ", error, name)
		}
		g_job.done += 1
		return true
	}
	free_name(to, path_now(), name, target) or_return
	tree_copy(from, source, to, path_text(target)) or_return
	return !g_held_cut || tree_remove(from, source)
}

// Removes them for good.
picks_delete :: proc "contextless" () {
	if !picks_take(&g_picks) {
		return
	}
	job_begin("Deleting")
	@(static) path: Path_Text
	files := &app.g_folders[g_at].files
	at := 0
	for name in picks_next(&g_picks, &at) {
		if !job_breathe() || !path_make(&path, path_now(), name) || !tree_remove(files, path_text(&path)) {
			break
		}
		if trash_shown() {
			trash_note_remove(files, name)
		}
	}
	job_end()
}

// -- Packing --

g_zip: struct {
	writer: zip.Writer,
	list:   []u8,
	bytes:  []u8, // a file
	room:   []u8, // and the same packed
	files:  ^ipc.Files, // where the archive goes
	chunk:  [ipc.FILE_BYTES]u8,
	count:  int,
	error:  ipc.Fs_Error,
}

// The service wants whole chunks.
@(private="file")
zip_put :: proc "contextless" (_: rawptr, bytes: []u8) -> bool {
	z := &g_zip
	for rest := bytes; len(rest) > 0; {
		n := copy(z.chunk[z.count:], rest)
		z.count += n
		rest = rest[n:]
		if z.count == len(z.chunk) {
			zip_flush() or_return
		}
	}
	return true
}

@(private="file")
zip_flush :: proc "contextless" () -> bool {
	z := &g_zip
	z.files.channel.count = u32(copy(z.files.channel.data.bytes[:], z.chunk[:z.count]))
	z.count = 0
	z.error = ipc.fs_call(z.files, .Write)
	return z.error == .None
}

// Packs them into a new archive beside them.
picks_pack :: proc "contextless" () {
	if !change_allowed() || !picks_take(&g_picks) {
		return
	}
	z := &g_zip
	if z.list == nil {
		z.list = ipc.memory_new(JOB_LIST)[:JOB_LIST]
		z.bytes = ipc.memory_new(JOB_FILE)[:JOB_FILE]
		z.room = ipc.memory_new(JOB_FILE)[:JOB_FILE]
	}
	job_begin("Packing")
	// It is named after the one thing in it, or the folder.
	at := 0
	name, _ := picks_next(&g_picks, &at)
	if at < g_picks.count {
		name = path_now()
		for i := len(name) - 1; i >= 0; i -= 1 {
			if name[i] == '/' {
				name = name[i + 1:]
				break
			}
		}
		name = name if name != "" else "files"
	}
	text: [NAME_MOST + 8]u8
	@(static) target: Path_Text
	z.files, z.count, z.error = &app.g_folders[g_at].files, 0, .None
	ok := free_name(z.files, path_now(), fmt.bprintf(text[:], "%s.zip", name), &target)
	if ok {
		if error := ipc.fs_call(z.files, .Create, path_text(&target)); error != .None {
			ok = job_fail("Cannot make the archive: ", error)
		} else {
			ok = pack_all() && zip_checked(zip.write_end(&z.writer)) && zip_flush()
			if !ok && !g_job.failed && !g_job.stopped {
				job_fail("Cannot write the archive: ", z.error)
			}
			error = ipc.fs_call(z.files, .Keep if ok else .Forget)
			if ok && error != .None {
				ok = job_fail("Cannot write the archive: ", error)
			}
		}
	}
	made := name_of(path_text(&target)[g_path_count + (1 if g_path_count > 0 else 0):])
	job_end()
	if ok {
		picked_find(ui.field_text(&made))
		ipc.window_note("Packed into ", ui.field_text(&made))
	}
}

@(private="file")
zip_checked :: proc "contextless" (error: zip.Write_Error) -> bool {
	if error == .None {
		return true
	}
	if error == .Stopped {
		return job_fail("Cannot write the archive: ", g_zip.error)
	}
	message_set("Cannot pack: ", zip.write_error_text(error))
	g_job.failed = true
	return false
}

@(private="file")
pack_all :: proc "contextless" () -> bool {
	z := &g_zip
	zip.write_begin(&z.writer, zip_put, nil, z.list)
	@(static) path: Path_Text
	at := 0
	for name in picks_next(&g_picks, &at) {
		path_make(&path, path_now(), name) or_return
		source := path_text(&path)
		if !(is_directory(z.files, source) or_return) {
			pack_file(source, name, z.files.channel.modified) or_return
			continue
		}
		zip_checked(zip.write_folder(&z.writer, name, z.files.channel.modified)) or_return
		walk_start(z.files, source)
		above := len(source) - len(name)
		for entry in walk.next(&g_walk) {
			job_breathe() or_return
			if entry.is_folder {
				zip_checked(zip.write_folder(&z.writer, entry.path[above:], entry.modified)) or_return
			} else {
				pack_file(entry.path, entry.path[above:], entry.modified) or_return
			}
		}
		walk_whole() or_return
	}
	return true
}

@(private="file")
pack_file :: proc "contextless" (path, name: string, modified: i64) -> bool {
	z := &g_zip
	if error := ipc.fs_call(z.files, .Open, path); error != .None {
		return job_fail("Cannot read ", error, path)
	}
	size := z.files.channel.size
	if size <= u64(len(z.bytes)) {
		count, error := ipc.fs_load(z.files, z.bytes[:size])
		if error != .None {
			return job_fail("Cannot read ", error, path)
		}
		zip_checked(zip.write_whole(&z.writer, name, modified, z.bytes[:count], z.room)) or_return
		g_job.done += 1
		return job_breathe()
	}
	zip_checked(zip.write_file(&z.writer, name, modified)) or_return
	offset := u64(0)
	for {
		data, error := ipc.fs_read(z.files, offset)
		if error != .None {
			return job_fail("Cannot read ", error, path)
		}
		if len(data) == 0 {
			break
		}
		count := copy(z.bytes, data) // writing uses the same memory of the connection
		offset += u64(count)
		zip_checked(zip.write_data(&z.writer, z.bytes[:count])) or_return
		job_breathe() or_return
	}
	g_job.done += 1
	return zip_checked(zip.write_file_end(&z.writer))
}
