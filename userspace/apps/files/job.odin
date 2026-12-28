package files

import "lib:compress/zip"
import "lib:draw"
import "lib:fmt"
import "lib:fs/walk"
import "lib:ipc"
import "lib:strings"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"

// What is done with several files and folders at once, or with all that is in a folder. It is done in one go, and
// job_breathe looks at the window now and then, so that the user can stop it. Services 23.7

// Our choices
JOB_BYTES     :: 64 << 10 // the least for the names of what it is done with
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
	items_all:       u64, // 0: nobody knows
	bytes, bytes_all: u64, // the same, if it is about bytes
	needs:           u64, // room for all that, on the volume that it goes to
	source:          ^ipc.Files, // a read there can be given up, as nothing is being written by the same connection
	drops:           int, // of what was dropped, those that it is about
	name:            Name, // what it is at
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

// -- Marks --

marks_clear :: proc "contextless" () {
	g.marks, g.mark_count = {}, 0
}

mark_set :: proc "contextless" (row: int, on: bool) {
	entry := g.shown[row]
	if g.marks[entry] != on {
		g.marks[entry] = on
		g.mark_count += 1 if on else -1
	}
}

mark_toggle :: proc "contextless" (row: int) {
	if g.at != TOP && row < g.list.count {
		mark_set(row, !g.marks[g.shown[row]])
		g.anchor = row
	}
}

// All in the list, or none if all are.
marks_all :: proc "contextless" () {
	if g.at == TOP {
		return
	}
	on := false
	for row in 0 ..< g.list.count {
		on ||= !g.marks[g.shown[row]]
	}
	for row in 0 ..< g.list.count {
		mark_set(row, on)
	}
}

// A click with Control or Shift. False if neither is down.
mark_click :: proc "contextless" (before: int) -> bool {
	switch {
	case g.at == TOP:
		return false
	case app.control_held():
		if g.mark_count == 0 && before < g.list.count && before != g.list.picked { // the one that was picked belongs to it
			mark_set(before, true)
		}
		mark_toggle(g.list.picked)
		return true
	case app.shift_held():
		from := g.anchor if g.mark_count > 0 else before
		marks_clear()
		for row in min(from, g.list.picked) ..= min(max(from, g.list.picked), g.list.count - 1) {
			mark_set(row, true)
		}
		g.anchor = from
		return true
	}
	g.anchor = g.list.picked
	return false
}

// Keeps the names, as the list changes meanwhile. False if there are none.
picks_take :: proc "contextless" (p: ^Picks) -> bool {
	if g.at == TOP || g.list.count == 0 {
		message_set("Open a folder first" if g.at == TOP else "There is nothing here")
		return false
	}
	bytes := len(picked_entry().name) + 1
	for entry, i in g.entries[:g.count] {
		bytes += len(entry.name) + 1 if g.marks[i] else 0
	}
	if bytes > len(p.bytes) {
		if p.bytes != nil {
			ipc.memory_free(raw_data(p.bytes), len(p.bytes))
		}
		bytes = max(2 * len(p.bytes), bytes, JOB_BYTES)
		p.bytes = ipc.memory_new(bytes)[:bytes]
	}
	p.at, p.folder_count, p.count = g.at, copy(p.folder[:], path_now()), 0
	add :: proc "contextless" (p: ^Picks, entry: ^Entry) {
		p.count += copy(p.bytes[p.count:], entry.name)
		p.bytes[p.count] = 0
		p.count += 1
	}
	if g.mark_count == 0 {
		add(p, picked_entry())
		return true
	}
	for entry in g.order[:g.count] {
		if g.marks[entry] {
			add(p, &g.entries[entry])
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

// The path of one of them.
picks_path :: proc "contextless" (p: ^Picks, name: string, into: ^Path_Text) -> bool {
	if g_given_files[p.at] {
		into.count = 0
		return true
	}
	return path_make(into, picks_folder(p), name)
}

// How many there are, for a question: the name of the only one, or their number.
picks_text :: proc "contextless" (text: ^ui.Phrase) {
	text.count = 0
	if g.mark_count == 0 {
		ui.phrase_add(text, picked_entry().name)
		return
	}
	ui.phrase_number(text, u64(g.mark_count))
	ui.phrase_add(text, " marked" if g.mark_count > 1 else " marked one")
}

// -- The job --

job_begin :: proc "contextless" (what: string) {
	g_message_count, g_wait.gave_up = 0, false
	if app.g_closes == .At_Once {
		app.g_closes = .Later // a window that closes does not leave half of it
	}
	now := ipc.now_us()
	g_job = {what = what, began_us = now, look_us = now + JOB_LOOK_US}
}

job_end :: proc "contextless" () {
	if app.g_closes == .Wished {
		if g_job.failed {
			ipc.exit(string(g_message[:g_message_count]))
		}
		ipc.exit()
	}
	app.g_closes = .At_Once
	if g_job.stopped {
		message_set("Stopped")
	}
	g_job.what, g_job.source, g_job.drops = "", nil, 0
	marks_clear()
	folder_reread()
}

// Takes in what the user does meanwhile. Returns whether it is to stop.
job_events :: proc "contextless" () -> bool {
	for event, key in app.next() {
		if event.kind == .Key && key == keys.ESCAPE {
			g_job.stopped = true
		}
		if event.kind == .Drop {
			drops_forget()
		}
	}
	return g_job.stopped
}

// False to go no further: the user has stopped it, or something has failed.
job_breathe :: proc "contextless" () -> bool {
	if now := ipc.now_us(); now >= g_job.look_us {
		job_events()
		if now >= g_job.began_us + JOB_SHOWN_US {
			view_draw()
		}
		g_job.look_us = ipc.now_us() + JOB_LOOK_US
	}
	return !g_job.stopped && !g_job.failed
}

job_name :: proc "contextless" (path: string) {
	from := len(path)
	for from > 0 && path[from - 1] != '/' {
		from -= 1
	}
	g_job.name = name_of(path[from:])
}

// Finds out how much there is, for the bar, and whether there is room at `to`. What cannot be read is told of when its
// turn comes.
job_measure :: proc "contextless" (p: ^Picks, to: int) {
	files := &app.g_folders[p.at].files
	@(static) path: Path_Text
	what := g_job.what
	g_job.what, g_job.source = "Counting", files
	all: Job
	at := 0
	for name in picks_next(p, &at) {
		if !job_breathe() || p.folder_count + 1 + len(name) > PATH_MOST {
			break
		}
		picks_path(p, name, &path)
		tree_measure(files, path_text(&path), to, &all)
	}
	g_job.source = nil
	g_job.what, g_job.items_all, g_job.bytes_all, g_job.needs = what, all.items_all, all.bytes_all, all.needs
}

// Adds a file, or a folder and all in it.
tree_measure :: proc "contextless" (files: ^ipc.Files, path: string, to: int, all: ^Job) {
	if ipc.fs_call(files, .Open, path) != .None {
		return
	}
	if !files.channel.is_directory {
		all.items_all += 1
		all.bytes_all += files.channel.size
		all.needs += room_needed(to, files.channel.size)
		return
	}
	all.needs += room_needed(to, 0, is_folder = true)
	walk_start(files, path)
	for entry in walk.next(&g_walk) {
		if !job_breathe() {
			return
		}
		all.needs += room_needed(to, 0 if entry.is_folder else entry.size, entry.is_folder)
		if !entry.is_folder {
			all.items_all += 1
			all.bytes_all += entry.size
		}
	}
}

job_draw :: proc "contextless" (area: draw.Rect) {
	j := &g_job
	about: ui.Phrase
	ui.phrase_number(&about, min(j.done, j.items_all) if j.items_all > 0 else j.done)
	if j.items_all > 0 {
		ui.phrase_add(&about, " of ")
		ui.phrase_number(&about, j.items_all)
	}
	part, whole := j.done, j.items_all
	if j.bytes_all > 0 {
		part, whole = j.bytes, j.bytes_all
		ui.phrase_add(&about, ", ")
		size_add(&about, j.bytes)
		if past := ipc.now_us() - j.began_us; past > 1_000_000 {
			ui.phrase_add(&about, ", ")
			size_add(&about, j.bytes / (past / 1000) * 1000)
			ui.phrase_add(&about, "/s")
		}
	}
	what: ui.Phrase
	ui.phrase_add(&what, j.what, ", then it closes" if app.g_closes == .Wished else "")
	progress_draw(area, ui.phrase_text(&what), ui.field_text(&j.name), ui.phrase_text(&about), part, whole)
}

// Notes why it cannot go on. Returns false, for the caller to do as well.
job_fail :: proc "contextless" (what: string, error: ipc.Fs_Error, name := "") -> bool {
	message_set(what, name, ": " if name != "" else "", error_text(error))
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

// Finds a name in a folder that nothing has yet: the wanted one, or with a number in front of its ending. It leaves
// room for so many characters behind it.
free_name :: proc "contextless" (files: ^ipc.Files, folder, name: string, into: ^Path_Text, room := 0) -> bool {
	for number in 1 ..= NAMES_TRIED {
		text: [NAME_MOST]u8
		tried := ipc.name_numbered(&text, name, number, room)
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

// Whether all that a file had when it was opened was read, so an early end is never taken for that of the file. One that
// another program replaced meanwhile is an error of the read itself. Services 3.9
is_whole :: proc "contextless" (read, size: u64, path: string) -> bool {
	return read >= size || job_changed("It changed while it was read, so try again: ", path)
}

job_changed :: proc "contextless" (what, path: string) -> bool {
	message_set(what, path)
	g_job.failed = true
	return false
}

// Copies one file. The source and the target can be the same connection: what is written and what is open are two
// things to the service.
file_copy :: proc "contextless" (from: ^ipc.Files, source: string, to: ^ipc.Files, target: string) -> bool {
	@(static) chunk: [ipc.FILE_BYTES]u8
	if error := ipc.fs_call(from, .Open, source); error != .None {
		return job_fail("Cannot read ", error, source)
	}
	size, modified := from.channel.size, from.channel.modified
	if error := ipc.fs_call(to, .Create, target); error != .None {
		return job_fail("Cannot write ", error, target)
	}
	job_name(source if source != "" else target)
	error := ipc.Fs_Error.None
	offset := u64(0)
	for {
		data: []u8
		if data, error = ipc.fs_read(from, offset); error != .None {
			break
		}
		count := copy(chunk[:], data)
		offset += u64(count)
		g_job.bytes += u64(count)
		to.channel.count = u32(copy(to.channel.data.bytes[:], chunk[:count]))
		if error = ipc.fs_call(to, .Write); error != .None || count < len(chunk) {
			break
		}
		if !job_breathe() {
			break
		}
	}
	if error != .None || g_job.stopped || !is_whole(offset, size, source) {
		ipc.fs_call(to, .Forget)
		return job_fail("Cannot copy ", error, source) if error != .None else false
	}
	if error = ipc.fs_call(to, .Keep, modified = modified); error != .None {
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
	if error := ipc.fs_call(to, .Make_Directory, target, modified = from.channel.modified); error != .None {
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
		if error := ipc.fs_call(to, .Make_Directory, path_text(&path), modified = entry.modified); error != .None {
			return job_fail("Cannot make the folder ", error, path_text(&path))
		}
	}
	return walk_whole()
}

// Where what is to be removed was copied to, and when that began.
Moved :: struct {
	to:    ^ipc.Files,
	path:  string,
	since: i64, // even, as the times of files on exFAT are
}

// Whether a file has a copy, and is still what was copied: other programs can save there all the while. A time in the
// future is of another computer and tells nothing. `below` is the path in what was moved.
is_moved :: proc "contextless" (m: ^Moved, below: string, size: u64, modified: i64) -> bool {
	@(static) path: Path_Text
	path_make(&path, m.path, below) or_return
	there := ipc.fs_call(m.to, .Open, path_text(&path)) == .None && !m.to.channel.is_directory && m.to.channel.size == size
	if there && (modified < m.since || modified > ipc.now_unix()) {
		return true
	}
	return job_changed("It changed while it was moved, so the old one stays too: ", path_text(&path))
}

// Removes a file, or a folder and all in it. The path that it is at is all it has to remember. With `moved` only what
// has a copy goes.
tree_remove :: proc "contextless" (files: ^ipc.Files, path: string, moved: ^Moved = nil) -> bool {
	@(static) at: Path_Text
	path_make(&at, path) or_return
	if !(is_directory(files, path) or_return) {
		if moved != nil {
			is_moved(moved, "", files.channel.size, files.channel.modified) or_return
		}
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
			if moved != nil {
				is_moved(moved, path_text(&at)[len(path) + (1 if path != "" else 0):], c.size, c.modified) or_return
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
	job_name(path)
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
	from, to := &app.g_folders[g_held.at].files, &app.g_folders[g.at].files
	if g_held_cut && from == to { // that moves no bytes
		for at := 0; at < g_held.count; g_job.items_all += 1 {
			picks_next(&g_held, &at)
		}
	} else {
		room_read(g.at)
		job_measure(&g_held, g.at)
		if !g_job.stopped && !room_there(g.at) {
			job_end()
			return
		}
	}
	last: Name
	done := u64(0)
	cut := g_held_cut
	at := 0
	for name in picks_next(&g_held, &at) {
		if !job_breathe() || !picks_path(&g_held, name, &source) {
			break
		}
		if paste_one(from, path_text(&source), to, name, &target) {
			last = name_of(path_text(&target)[g.path_count + (1 if g.path_count > 0 else 0):])
			done += 1
		} else {
			break
		}
	}
	if g_held_cut {
		g_held.count = 0
	}
	job_end()
	picked_find(ui.field_text(&last))
	if g_message_count == 0 {
		told_set(done, " moved" if cut else " copied")
	}
}

@(private="file")
paste_one :: proc "contextless" (from: ^ipc.Files, source: string, to: ^ipc.Files, name: string, target: ^Path_Text) -> bool {
	// Into itself it would never end.
	full: [PATH_MOST + 32]u8
	above := string(full[:copy(full[:], path_full(g_held.at, source))])
	here := path_full(g.at, path_now())
	if strings.starts_fold(here, above) && (len(here) == len(above) || here[len(above)] == '/') {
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
		job_name(name)
		g_job.done += 1
		return true
	}
	free_name(to, path_now(), name, target) or_return
	moved := Moved{to, path_text(target), ipc.now_unix() &~ 1}
	g_job.source = from if from != to else nil
	copied := tree_copy(from, source, to, path_text(target))
	g_job.source = nil
	return copied && (!g_held_cut || tree_remove(from, source, &moved))
}

// Removes them for good.
picks_delete :: proc "contextless" () {
	if !picks_take(&g_picks) {
		return
	}
	job_begin("Deleting")
	@(static) path: Path_Text
	files := &app.g_folders[g.at].files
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
	job_measure(&g_picks, g.at) // what it needs is only known once it is packed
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
	z.files, z.count, z.error = &app.g_folders[g.at].files, 0, .None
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
	job_end()
	if ok { // or there may be no name for it at all, where the path is too long
		made := name_of(path_text(&target)[g.path_count + (1 if g.path_count > 0 else 0):])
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
	job_name(path)
	if error := ipc.fs_call(z.files, .Open, path); error != .None {
		return job_fail("Cannot read ", error, path)
	}
	size := z.files.channel.size
	if size <= u64(len(z.bytes)) {
		count, error := ipc.fs_load(z.files, z.bytes[:size])
		if error != .None {
			return job_fail("Cannot read ", error, path)
		}
		is_whole(u64(count), size, path) or_return
		zip_checked(zip.write_whole(&z.writer, name, modified, z.bytes[:count], z.room)) or_return
		g_job.bytes += u64(count)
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
		g_job.bytes += u64(count)
		zip_checked(zip.write_data(&z.writer, z.bytes[:count])) or_return
		job_breathe() or_return
	}
	is_whole(offset, size, path) or_return
	g_job.done += 1
	return zip_checked(zip.write_file_end(&z.writer))
}
