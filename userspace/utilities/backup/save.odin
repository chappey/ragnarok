package backup

import "lib:crypto/hash"
import "lib:filepath"
import "lib:fmt"
import "lib:fs/walk"
import "lib:ipc"
import "lib:math"
import "lib:strings"
import "lib:system/utility"

/*
One run: it finds out what has changed since the last one, and only then changes the backup. What leaves now/ goes to
older/<run>/, first what was deleted and then, file by file, what is replaced. A copy gets its name once it was read
back from the disk and is what was read from the source. The list comes last. Services 86.3
*/

TRIES_MOST :: 3 // our choice: for a file that changes while it is read
CLOCK_STEP :: 2 // seconds: the steps in which FAT and exFAT count the time of a change

g_source: ^ipc.Files
g_table: Table
g_put_aside: Table // paths that runs without a list have put aside: what is in now/ is not what the last list says
g_missed: Table // what this run could not save, as far as the names fit in a list
g_missed_count: u64 // all of it that is known
g_is_cut: bool // there is more at the source than the walk had room for
g_run: u64
g_begun: i64 // when this run began
g_counts: struct {
	new, changed, deleted: int,
	bytes: u64, // copied
	is_whole: bool, // all of the source could be looked at
}

save :: proc "contextless" (from, to: utility.Word) {
	_, full := utility.option("full")
	_, from_other := utility.option("from-other")
	root: [ipc.PATH_BYTES_MOST + 16]u8
	place := root_text(root[:], to.text)
	if is_within(place, from.text) {
		utility.fail("that would put the backup into what it is made of. Give it another disk, or another folder")
	}
	if is_within(from.text, place) {
		utility.fail("that is in the backup itself")
	}
	g_source, g_begun = from.files, ipc.now_unix()
	if error := ipc.fs_call(g_source, .Open); error != .None || !g_source.channel.is_directory {
		utility.fail(from.text, ": ", ipc.fs_error_text(error if error != .None else .Not_Found))
	}
	if error := ipc.fs_call(to.files, .Open); error != .None || !to.files.channel.is_directory {
		utility.fail(to.text, ": ", ipc.fs_error_text(error if error != .None else .Not_Found))
	}
	if to.files.writable {
		if error := folders_make(to.files, ROOT); error != .None {
			utility.fail(place, ": ", ipc.fs_error_text(error))
		}
	}
	change_begin(to)
	for folder in ([3]string{NOW, OLDER, LISTS}) {
		target_check(folders_make(g_files, folder), folder)
	}
	if from.files.volume == to.files.volume {
		note_begin()
		utility.put("Both are on one volume: that helps if a file is deleted or changed, but not if the disk fails\n")
	}
	if len(g_runs) == 0 {
		note_begin()
		utility.put("What is saved is not encrypted, and keys and passwords can be among it: whoever has the disk can read all of it\n")
	}

	last := now_read(from.text, from_other)
	source_read()
	changes_find(full)
	work, bytes := changes_count()
	if work == 0 && last != nil && last == &g_runs[len(g_runs) - 1] && list_is_same(last.number) {
		text: [96]u8
		note_begin()
		utility.put(fmt.bprintf(text[:], "Nothing has changed since run %i\n", last.number))
		return
	}
	room_check(bytes)

	// From here on the backup changes. The folder takes the number: it is never used again, whatever happens.
	g_run = g_runs[len(g_runs) - 1].number + 1 if len(g_runs) > 0 else 1
	target_check(ipc.fs_call(g_files, .Make_Directory, older_path(0, g_run)))
	leaves_move()
	for e := g_table.first; e != nil; e = e.next {
		if e.source == .Folder && !e.has_copy {
			folder_copy(e)
		}
	}
	g_doing, g_read, g_to_read = "Copied", 0, bytes
	for e := g_table.first; e != nil; e = e.next {
		if e.copies {
			file_copy(e)
		}
	}
	files, all := list_write(from.text)
	ipc.fs_call(g_files, .Remove, older_path(0, g_run)) // which only goes if nothing is in it. The list has the number
	run_report(files, all)
}

@(private="file")
run_report :: proc "contextless" (files, all: u64) {
	c := &g_counts
	text, copied, size: [128]u8
	note_begin()
	utility.put(fmt.bprintf(text[:], "Run %i: %i new, %i changed, %i deleted, %i as before. ", g_run, c.new, c.changed, c.deleted, max(int(files) - c.new - c.changed, 0)))
	utility.put(fmt.bprintf(text[:], "Copied %s. The backup has %i file%s, %s\n", size_text(copied[:], c.bytes), files, "" if files == 1 else "s", size_text(size[:], all)))
}

// -- What there is --

// Reads what is in now/, and what the last list says of it.
@(private="file")
now_read :: proc "contextless" (folder: string, from_other: bool) -> (last: ^Run) {
	walk.begin(&g_walk, g_files, NOW, g_walk_memory, hidden = true)
	for entry in walk.next(&g_walk) {
		if entry.name == STAGED && !entry.is_folder { // of a run that was cut off
			target_check(ipc.fs_call(g_files, .Remove, entry.path), entry.path)
			continue
		}
		e := add(&g_table, entry.path[len(NOW) + 1:])
		e.has_copy, e.is_folder, e.size, e.modified = true, entry.is_folder, entry.size, entry.modified
	}
	if g_walk.failed > 0 || g_walk.is_cut {
		utility.fail("what is in the backup cannot be read as a whole, so nothing was changed. `check` tells if its disk is damaged")
	}
	last = run_last()
	after := last.number if last != nil else 0
	for run in g_runs {
		if run.number > after {
			text: [96]u8
			note_begin()
			utility.put(fmt.bprintf(text[:], "Run %i was cut off. This one goes on with what it has\n", run.number))
		}
		if run.number > after && run.has_older {
			aside_read(run.number)
		}
	}
	if last == nil {
		return
	}
	l, text, ok := list_load(last.number)
	if !ok {
		path := list_path(last.number)
		note_begin()
		utility.put(path)
		utility.put(" is damaged, so all copies are read again\n")
		return
	}
	if l.folder != folder && !from_other {
		utility.fail("that backup was made of ", l.folder, " and not of ", folder, ". Take another place for this one, or say --from-other if it is the same folder and only its number has changed")
	}
	for line in line_next(&l.entries) {
		e := find(&g_table, line.path)
		if e != nil && line.missed == .No && !e.is_folder && !line.is_folder && e.size == line.size && find(&g_put_aside, line.path) == nil {
			// From here on the date is that of the source, which the disk with the copy may not be able to say.
			e.digest, e.has_digest, e.read = line.digest, date_is_kept(line.modified, e.modified), line.read
			e.modified, e.is_listed = line.modified, true
		}
	}
	list_free(text)
	return
}

@(private="file")
aside_read :: proc "contextless" (run: u64) {
	root := older_path(0, run)
	skip := len(root) + 1
	walk.begin(&g_walk, g_files, root, g_walk_memory, hidden = true)
	for entry in walk.next(&g_walk) {
		if path := entry.path[skip:]; find(&g_put_aside, path) == nil {
			add(&g_put_aside, path)
		}
	}
}

@(private="file")
source_read :: proc "contextless" () {
	TRASH :: ".trash" // of `files`: what is there was thrown away
	walk.begin(&g_walk, g_source, "", g_walk_memory, hidden = true)
	for entry in walk.next(&g_walk) {
		why := ""
		switch {
		case entry.path == TRASH:
		case strings.equal_fold(entry.name, STAGED): why = "nothing of that name can be saved, as the backup uses it itself"
		case !path_is_good(entry.path):          why = "that name cannot be saved"
		case:
			source_add(entry)
			continue
		}
		if entry.is_folder && !g_walk.is_cut {
			g_walk.used -= 2 + len(entry.path) // the last that was put there: nobody goes into it
		}
		if why != "" {
			miss(.Name, entry.path, why, ", and neither can what is in it" if entry.is_folder else "")
		}
	}
	g_is_cut = g_walk.is_cut
	g_counts.is_whole = g_walk.failed == 0 && !g_is_cut
	if !g_counts.is_whole {
		text: [160]u8
		g_missed_count += u64(g_walk.failed)
		failed := fmt.bprintf(text[:], "%i folder%s could not be read", g_walk.failed, "" if g_walk.failed == 1 else "s") if g_walk.failed > 0 else ""
		problem("What is to be saved", failed, ", and " if failed != "" && g_is_cut else "", "there is more than it can go through" if g_is_cut else "", ". So nothing counts as deleted this time")
	}
}

// Something that this run cannot save, which its list then says.
@(private="file")
miss :: proc "contextless" (why: Missed, path: string, parts: ..string) {
	problem(path, ..parts)
	g_missed_count += 1
	if path_is_good(path) && find(&g_missed, path) == nil {
		add(&g_missed, path).missed = why
	}
}

@(private="file")
source_add :: proc "contextless" (entry: walk.Entry) {
	e := find(&g_table, entry.path)
	if e == nil {
		e = add(&g_table, entry.path)
	}
	e.source = .Folder if entry.is_folder else .File
	e.source_size, e.source_modified = entry.size, entry.modified
}

// -- What has changed --

@(private="file")
changes_find :: proc "contextless" (full: bool) {
	for e := g_table.first; e != nil; e = e.next {
		switch e.source {
		case .None:
			e.leaves = e.has_copy && g_counts.is_whole
		case .Folder:
			e.leaves = e.has_copy && !e.is_folder
		case .File:
			switch {
			case !e.has_copy: e.copies = true
			case e.is_folder: e.copies, e.leaves = true, true
			case:             e.copies, e.look = file_compare(e, full)
			}
		}
		g_to_read += e.source_size if e.look else 0
		g_to_read += e.size if e.look && (full || !e.has_digest) else 0
	}
	g_doing = "Compared"
	for e := g_table.first; e != nil; e = e.next {
		if e.look {
			contents_compare(e, full || !e.has_digest)
		}
	}
}

// Whether the date of a copy is what a file of that date has there. There are none for 0, and FAT and exFAT count in steps.
date_is_kept :: proc "contextless" (given, there: i64) -> bool {
	return given == 0 || abs(given - there) < CLOCK_STEP
}

// What size and date tell of a file that has a copy: that it is another one, or that only its contents can say. A date
// that is missing says nothing.
file_compare :: proc "contextless" (e: ^Entry, full: bool) -> (copies, looks: bool) {
	is_dated := e.modified == e.source_modified if e.is_listed else date_is_kept(e.source_modified, e.modified)
	if e.size != e.source_size || e.source_modified != 0 && !is_dated {
		return true, false
	}
	// A file can change twice in the same step of the clock, so its date proves nothing if it was that new when it was
	// read. A clock that goes back only has us read more.
	return false, full || !e.has_digest || e.source_modified == 0 || e.modified > e.read - CLOCK_STEP
}

@(private="file")
contents_compare :: proc "contextless" (e: ^Entry, reads_copy: bool) {
	digest, _, error := digest_file(g_source, e.path)
	if error != .None {
		source_problem(e, error)
		return
	}
	known, saved := e.has_digest, e.digest
	if reads_copy {
		path := now_path(0, e.path)
		found, _, copy_error := digest_file(g_files, path)
		if copy_error != .None && copy_error != .Broken {
			target_check(copy_error, path)
		}
		if copy_error != .None || found != digest {
			e.copies = true
			if known && saved == digest { // it is the copy that is wrong
				e.is_bad = true
				note_begin()
				path_put(e.path)
				utility.put(": the copy was damaged, and is made again\n")
			}
			return
		}
	} else if digest != saved {
		e.copies = true
		return
	}
	e.digest, e.has_digest, e.read = digest, true, g_begun
	if !e.is_listed { // as it would be if it was copied now
		e.modified = e.source_modified
	}
}

// How much there is to do, and how much room that takes: what is replaced stays, so all of it is new.
@(private="file")
changes_count :: proc "contextless" () -> (work: int, bytes: u64) {
	unit := u64(1)
	if room, error := ipc.fs_room(g_files); error == .None {
		unit = room.unit
	}
	for e := g_table.first; e != nil; e = e.next {
		if e.leaves || e.copies || e.source == .Folder && !e.has_copy {
			work += 1
		}
		if e.copies {
			bytes += math.ceil_div(e.source_size, unit) * unit
		} else if e.source == .Folder && !e.has_copy {
			bytes += unit
		}
	}
	return
}

@(private="file")
room_check :: proc "contextless" (bytes: u64) {
	room, error := ipc.fs_room(g_files)
	if error != .None || bytes <= room.free { // a folder is not told how much there is
		return
	}
	free, needed: [64]u8
	utility.fail("there is no room: it needs ", size_text(needed[:], bytes), ", and ", size_text(free[:], room.free), " are free. Nothing was changed. `backup forget` deletes what only old runs need")
}

// Whether the last list has just what is there. If not, there is something to write down even if no file has changed.
@(private="file")
list_is_same :: proc "contextless" (run: u64) -> bool {
	l, text, ok := list_load(run)
	if !ok {
		return false
	}
	defer list_free(text)
	if l.is_old || l.is_cut != g_is_cut || l.missed != g_missed_count {
		return false
	}
	count := 0
	for line in line_next(&l.entries) {
		if line.missed != .No {
			if e := find(&g_missed, line.path); e == nil || e.missed != line.missed {
				return false
			}
			continue
		}
		e := find(&g_table, line.path)
		if e == nil || !e.has_copy || e.is_folder != line.is_folder || !line.is_folder && (!e.has_digest || e.digest != line.digest || e.size != line.size) {
			return false
		}
		count += 1
	}
	return count == g_table.count
}

// -- Changing the backup --

// Puts aside what was deleted, and what became a file or a folder. Those above come before what is in them, and take it
// along.
@(private="file")
leaves_move :: proc "contextless" () {
	for e := g_table.first; e != nil; e = e.next {
		if !e.has_copy {
			continue
		}
		if above := find(&g_table, filepath.dir(e.path)); above != nil && above.left {
			e.left = true
		} else if e.leaves {
			put_aside(g_run, e.path)
			e.left = true
		}
		if e.left {
			g_counts.deleted += 1 if e.source == .None && !e.is_folder else 0
			e.has_copy, e.is_folder, e.has_digest = false, false, false
		}
	}
}

@(private="file")
folder_copy :: proc "contextless" (e: ^Entry) {
	if parent := find(&g_table, filepath.dir(e.path)); parent != nil && !parent.has_copy {
		miss(.Name, e.path, "the folder that it is in is not there")
		return
	}
	path := now_path(0, e.path)
	error := ipc.fs_call(g_files, .Make_Directory, path, modified = e.source_modified)
	if error == .Refused || error == .Exists {
		miss(.Name, e.path, "that folder cannot be made on the disk with the backup: ", ipc.fs_error_text(error))
		return
	}
	target_check(error, path)
	e.has_copy, e.is_folder, e.modified = true, true, e.source_modified
}

@(private="file")
file_copy :: proc "contextless" (e: ^Entry) {
	@(static) buffer: [ipc.PATH_BYTES_MOST]u8
	above := filepath.dir(e.path)
	if parent := find(&g_table, above); parent != nil && !parent.has_copy {
		miss(.Name, e.path, "the folder that it is in is not there")
		return
	}
	staged := fmt.bprintf(buffer[:], "%s/%s%s%s", NOW, above, "/" if above != "" else "", STAGED)
	for _ in 0 ..< TRIES_MOST {
		digest, size, modified, error := file_stage(e.path, staged)
		if error == .Not_Open { // it changed meanwhile
			continue
		}
		if error != .None {
			source_problem(e, error)
			return
		}
		found, _, copy_error := digest_file(g_files, staged, notes = false)
		target_check(copy_error, staged)
		if found != digest {
			ipc.fs_call(g_files, .Remove, staged)
			utility.fail("the disk with the backup does not keep what is written to it: ", e.path, " came back different. Do not trust that disk")
		}
		had := e.has_copy
		if had {
			if e.is_bad { // the source has all that it had
				target_check(ipc.fs_call(g_files, .Remove, now_path(0, e.path)), e.path)
			} else {
				put_aside(g_run, e.path)
			}
			e.has_copy, e.has_digest = false, false
		}
		// In the same folder, so that whatever the power does, no two folders have the same file.
		name := e.path[len(above) + 1 if above != "" else 0:]
		if error = ipc.fs_call(g_files, .Rename, staged, name); error == .Refused || error == .Exists {
			ipc.fs_call(g_files, .Remove, staged)
			miss(.Name, e.path, "it cannot have that name on the disk with the backup: ", ipc.fs_error_text(error))
			return
		}
		target_check(error, e.path)
		g_counts.changed += 1 if had else 0
		g_counts.new += 0 if had else 1
		g_counts.bytes += size
		e.has_copy, e.has_digest, e.is_folder = true, true, false
		e.digest, e.size, e.modified, e.read = digest, size, modified, g_begun
		return
	}
	miss(.Changing, e.path, "it changes all the time, so it was not saved", ". The older copy stays" if e.has_copy else "")
}

// Copies a file of the source to where nothing knows of it yet. Not_Open: it is another one by now.
@(private="file")
file_stage :: proc "contextless" (path, staged: string) -> (digest: [32]u8, size: u64, modified: i64, error: ipc.Fs_Error) {
	ipc.fs_call(g_source, .Open, path) or_return
	if g_source.channel.is_directory {
		return digest, 0, 0, .Not_Open
	}
	all := g_source.channel.size
	modified = g_source.channel.modified
	target_check(ipc.save_begin(&utility.g_save, g_files, staged), staged)
	sum: hash.Sha256
	hash.sha256_begin(&sum)
	for {
		data: []u8
		if data, error = ipc.fs_read(g_source, size); error != .None || len(data) == 0 {
			break
		}
		hash.sha256_add(&sum, data)
		if !ipc.save_put(&utility.g_save, data) {
			ipc.save_forget(&utility.g_save)
			target_check(utility.g_save.error, path)
		}
		size += u64(len(data))
		read_note(len(data))
	}
	if error == .None {
		error = ipc.fs_call(g_source, .Reopen, path)
	}
	if error == .None && size != all {
		error = .Not_Open
	}
	if error != .None {
		ipc.save_forget(&utility.g_save)
		return
	}
	target_check(ipc.save_keep(&utility.g_save, modified), path)
	return hash.sha256_end(&sum), size, modified, .None
}

// A file that cannot be read. If nothing can, the disk is gone, and there is no use in going on.
@(private="file")
source_problem :: proc "contextless" (e: ^Entry, error: ipc.Fs_Error) {
	older := ". The older copy stays" if e.has_copy else ""
	if error == .Not_Found {
		problem(e.path, "it was deleted meanwhile", older)
		return
	}
	if error == .Not_Open {
		miss(.Changing, e.path, "it changed meanwhile", older)
		return
	}
	miss(.Unread, e.path, ipc.fs_error_text(error), older)
	if again := ipc.fs_call(g_source, .Open); again != .None {
		utility.fail("it stopped, as what it saves cannot be read any more: ", ipc.fs_error_text(again), ". What was saved before is still there, and the next run goes on")
	}
}

// -- The list --

@(private="file")
g_sum: hash.Sha256
@(private="file")
g_list_bytes: u64

@(private="file")
list_put :: proc "contextless" (text: string) {
	hash.sha256_add(&g_sum, transmute([]u8)text)
	g_list_bytes += u64(len(text))
	if !ipc.save_put(&utility.g_save, transmute([]u8)text) {
		ipc.save_forget(&utility.g_save)
		target_check(utility.g_save.error, "its list")
	}
}

// Writes down what the backup has now. With that the run is complete.
@(private="file")
list_write :: proc "contextless" (folder: string) -> (files, bytes: u64) {
	for e := g_table.first; e != nil; e = e.next {
		if !e.has_copy || e.is_folder {
			continue
		}
		if !e.has_digest { // left by a run that was cut off, and nothing could be compared
			path := now_path(0, e.path)
			error: ipc.Fs_Error
			if e.digest, _, error = digest_file(g_files, path); error != .None {
				miss(.Unread, e.path, "its copy cannot be read: ", ipc.fs_error_text(error))
				e.has_copy = false
				continue
			}
			e.has_digest, e.read = true, 0
		}
		files += 1
		bytes += e.size
	}
	text: [LINE_BYTES]u8
	path := list_path(g_run)
	target_check(ipc.save_begin(&utility.g_save, g_files, path), path)
	hash.sha256_begin(&g_sum)
	list_put(HEADER)
	list_put(fmt.bprintf(text[:], "run %i\ndate %i\nfiles %i\nbytes %i\nmissed %i%s\nfolder ", g_run, max(g_begun, 0), files, bytes, g_missed_count, AND_MORE if g_is_cut else ""))
	list_put(folder)
	list_put("\n")
	for e := g_table.first; e != nil; e = e.next {
		if e.has_copy {
			list_put(line_text(&text, {is_folder = e.is_folder, digest = e.digest, size = e.size, modified = e.modified, read = e.read, path = e.path}))
		}
	}
	for e := g_missed.first; e != nil; e = e.next {
		list_put(line_text(&text, {missed = e.missed, path = e.path}))
	}
	digits: [64]u8
	list_put(fmt.bprintf(text[:], "end %s\n", digest_text(&digits, hash.sha256_end(&g_sum))))
	target_check(ipc.save_keep(&utility.g_save), path)
	if _, written, ok := list_load(g_run); ok {
		list_free(written)
	} else {
		utility.fail("the disk with the backup does not keep what is written to it: the list of this run came back different. Do not trust that disk")
	}
	return
}
