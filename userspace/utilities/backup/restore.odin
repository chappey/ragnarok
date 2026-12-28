package backup

import "lib:crypto/hash"
import "lib:filepath"
import "lib:fmt"
import "lib:fs/walk"
import "lib:ipc"
import "lib:math"
import "lib:strconv"
import "lib:system/utility"

/*
Files as they were at a run, into any folder. Each gets its name only if it has what the list says, so a restore that
the power cut off is done again in the same way, and goes on. It deletes nothing, and what is there and different stays
unless --over says otherwise. Services 86.5
*/

g_target: ^ipc.Files
g_versions: Table // of each path the copies that can be what a run had, see Entry.later

restore :: proc "contextless" (from, to: utility.Word, paths: []utility.Word) {
	at, chosen := utility.option("at")
	_, over := utility.option("over")
	root: [ipc.PATH_BYTES_MOST + 16]u8
	if is_within(to.text, root_text(root[:], from.text)) {
		utility.fail("that is in the backup itself")
	}
	g_target = to.files
	if error := ipc.fs_call(g_target, .Open); error != .None || !g_target.channel.is_directory {
		utility.fail(to.text, ": ", ipc.fs_error_text(error if error != .None else .Not_Found))
	}
	if !g_target.writable {
		utility.fail("nothing can be written to ", to.text)
	}
	runs_read(from.files, from.text)
	l := run_choose(at.text, chosen)
	text, date: [96]u8
	note_begin()
	utility.put(fmt.bprintf(text[:], "Run %i of %s, made of ", l.run, date_text(date[:], l.date)))
	path_put(l.folder)
	utility.put("\n")
	versions_read(l.run)
	restore_room_check(l, paths)

	counts: [Restored]int
	found: [utility.OPERANDS_MOST]bool
	g_doing = "Got back"
	named := u64(0)
	rest := l.entries
	for line in line_next(&rest) {
		if !is_wanted(line.path, paths, found[:]) {
			continue
		}
		if line.missed != .No {
			named += 1
			problem(line.path, "that run could not save it, as ", missed_text(line.missed), ". If it is there now, that is an older copy")
		} else if line.is_folder {
			folder_restore(line)
		} else {
			counts[file_restore(line, over)] += 1
		}
	}
	lack: [128]u8
	switch lacks := lack_text(lack[:], l); {
	case l.is_cut || l.missed > named && len(paths) == 0:
		problem("That run", "it is ", lacks)
	case l.is_old:
		note_begin()
		utility.put("That run was made before it was noted what could not be saved, so it may lack something\n")
	}
	for path, i in paths {
		if !found[i] {
			problem(path.text, "that run has nothing of that name")
		}
	}
	note_begin()
	utility.put(fmt.bprintf(text[:], "Got back %i, %i were as they should be already\n", counts[.Done], counts[.Same]))
}

// The list of a run that is asked for, or of the last one.
run_choose :: proc "contextless" (text: string, chosen: bool) -> List {
	run := run_last()
	if chosen {
		number, _ := strconv.parse_u64(text)
		run = run_find(number)
		if run == nil || !run.has_list {
			utility.fail("no completed backup ", text, ". `backup list` shows them")
		}
	}
	if run == nil {
		utility.fail("no run has come to its end yet. What there is of the first one is in the folder ", NOW)
	}
	l, _, ok := list_load(run.number)
	if !ok {
		utility.fail(list_path(run.number), " is damaged. An older run may still be whole, see `backup list` and --at. The files themselves are in ", NOW)
	}
	return l
}

// Finds all copies that a run after `run` put aside, and those in now/.
versions_read :: proc "contextless" (after: u64) {
	for run in g_runs {
		if run.number > after && run.has_older {
			versions_add(older_path(0, run.number), run.number)
		}
	}
	versions_add(NOW, 0)
}

@(private="file")
versions_add :: proc "contextless" (root: string, run: u64) {
	skip := len(root) + 1
	walk.begin(&g_walk, g_files, root, g_walk_memory, hidden = true)
	for entry in walk.next(&g_walk) {
		e := (^Entry)(nil)
		path := entry.path[skip:]
		before := find(&g_versions, path)
		if before == nil {
			e = add(&g_versions, path)
		} else {
			for before.later != nil {
				before = before.later
			}
			e = (^Entry)(raw_data(memory_take(size_of(Entry), align_of(Entry))))
			e.path = before.path
			before.later = e
		}
		e.has_copy, e.run, e.is_folder, e.size, e.modified = true, run, entry.is_folder, entry.size, entry.modified
	}
	if g_walk.failed > 0 || g_walk.is_cut {
		text: [64]u8
		problem("The backup", fmt.bprintf(text[:], "%i of its folders could not be read", g_walk.failed), ", and there is more than it can go through" if g_walk.is_cut else "")
	}
}

@(private="file")
is_wanted :: proc "contextless" (path: string, wanted: []utility.Word, found: []bool) -> (wants: bool) {
	for word, i in wanted {
		text := word.text
		for text != "" && text[0] == '/' {
			text = text[1:]
		}
		if text == "" || is_within(path, text) {
			found[i], wants = true, true
		}
	}
	return wants || len(wanted) == 0
}

@(private="file")
restore_room_check :: proc "contextless" (l: List, paths: []utility.Word) {
	room, error := ipc.fs_room(g_target)
	if error != .None {
		return
	}
	needed := u64(0)
	found: [utility.OPERANDS_MOST]bool
	rest := l.entries
	for line in line_next(&rest) {
		if line.missed == .No && !line.is_folder && is_wanted(line.path, paths, found[:]) {
			g_to_read += line.size
			if ipc.fs_call(g_target, .Open, line.path) == .Not_Found {
				needed += math.ceil_div(line.size, room.unit) * room.unit
			}
		}
	}
	if needed > room.free {
		one, two: [64]u8
		utility.fail("there is no room: it needs ", size_text(one[:], needed), ", and ", size_text(two[:], room.free), " are free. Nothing was written")
	}
}

@(private="file")
folder_restore :: proc "contextless" (line: Line) {
	if ipc.fs_call(g_target, .Open, line.path) == .None && !g_target.channel.is_directory {
		problem(line.path, "a file is there instead of the folder, and stays")
		return
	}
	if error := folders_make(g_target, line.path, line.modified); error != .None {
		restore_check(line.path, error)
	}
}

Restored :: enum u8 {
	Not,
	Same, // it was there
	Done,
}

@(private="file")
file_restore :: proc "contextless" (line: Line, over: bool) -> Restored {
	switch error := ipc.fs_call(g_target, .Open, line.path); {
	case error == .None && bool(g_target.channel.is_directory):
		problem(line.path, "a folder is there instead of the file, and stays")
		return .Not
	case error == .None:
		if g_target.channel.size == line.size {
			if digest, _, read_error := digest_file(g_target, line.path); read_error == .None && digest == line.digest {
				return .Same
			}
		}
		if !over {
			if g_tabs {
				fields_put("different", line.path)
			} else {
				problem(line.path, "there is another one now, which stays. --over puts the saved one in its place")
			}
			return .Not
		}
	case error != .Not_Found:
		return restore_check(line.path, error)
	}
	// The first copy is the right one. Only if it is damaged a later one can still be the same.
	is_there := false
	for e := find(&g_versions, line.path); e != nil; e = e.later {
		if e.is_folder || e.size != line.size {
			continue
		}
		is_there = true
		found, error := copy_restore(e, line)
		if error != .None {
			return restore_check(line.path, error)
		}
		if found {
			return .Done
		}
	}
	problem(line.path, "the copy is damaged, so it was not put there" if is_there else "the copy is missing")
	return .Not
}

// Not found: the copy is not what the list says. An error is one of the target.
@(private="file")
copy_restore :: proc "contextless" (e: ^Entry, line: Line) -> (found: bool, error: ipc.Fs_Error) {
	if read_error := ipc.fs_call(g_files, .Open, copy_path(0, e)); read_error != .None {
		backup_check(read_error)
		return
	}
	save := &utility.g_save
	error = ipc.save_begin(save, g_target, line.path)
	if above := filepath.dir(line.path); error == .Not_Found && above != "" { // if only some paths are wanted
		folders_make(g_target, above) or_return
		error = ipc.save_begin(save, g_target, line.path)
	}
	if error != .None {
		return
	}
	sum: hash.Sha256
	hash.sha256_begin(&sum)
	offset := u64(0)
	for {
		data, read_error := ipc.fs_read(g_files, offset)
		if read_error != .None {
			ipc.save_forget(save)
			backup_check(read_error)
			return
		}
		if len(data) == 0 {
			break
		}
		hash.sha256_add(&sum, data)
		if !ipc.save_put(save, data) {
			ipc.save_forget(save)
			return false, save.error
		}
		offset += u64(len(data))
		read_note(len(data))
	}
	if hash.sha256_end(&sum) != line.digest {
		ipc.save_forget(save)
		return
	}
	error = ipc.save_keep(save, line.modified)
	return error == .None, error
}

// What only concerns one file is told, and the rest goes on. Anything else is the end.
@(private="file")
restore_check :: proc "contextless" (path: string, error: ipc.Fs_Error) -> Restored {
	#partial switch error {
	case .Refused, .Busy, .Exists, .Not_Found:
		problem(path, ipc.fs_error_text(error))
	case:
		utility.fail("it stopped at ", path, ": ", ipc.fs_error_text(error), ". What it got back is whole. The same line goes on with the rest")
	}
	return .Not
}
