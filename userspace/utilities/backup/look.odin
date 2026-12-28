package backup

import "lib:filepath"
import "lib:fmt"
import "lib:fs/walk"
import "lib:ipc"
import "lib:strconv"
import "lib:system/utility"

// What a backup has: which runs there are, whether all copies are what the lists say, and an end to old runs.
// Services 86.6, 86.7

list :: proc "contextless" (from: utility.Word) {
	runs_read(from.files, from.text)
	inside, _ := utility.option("in")
	_, only_missed := utility.option("missed")
	if at, chosen := utility.option("at"); chosen || only_missed || inside.text != "" {
		contents_list(run_choose(at.text, chosen), inside.text, only_missed)
		return
	}
	if len(g_runs) == 0 && !g_tabs {
		utility.put("No run yet\n")
	}
	for run in g_runs {
		if g_tabs {
			run_put(run)
			continue
		}
		utility.put_number(run.number, 5)
		utility.put("  ")
		if !run.has_list {
			utility.put("cut off\n")
			continue
		}
		l, text, ok := list_load(run.number)
		if !ok {
			utility.put("its list is damaged\n")
			problem(list_path(run.number), "damaged")
			continue
		}
		line, date, size: [96]u8
		utility.put(fmt.bprintf(line[:], "%s  %i file%s, %s, of ", date_text(date[:], l.date), l.files, "" if l.files == 1 else "s", size_text(size[:], l.bytes)))
		path_put(l.folder)
		lack: [128]u8
		if lacks := lack_text(lack[:], l); lacks != "" {
			utility.put(", ")
			utility.put(lacks)
		}
		utility.put("\n")
		list_free(text)
	}
}

@(private="file")
run_put :: proc "contextless" (run: Run) {
	line: [128]u8
	if !run.has_list {
		utility.put(fmt.bprintf(line[:], "cut\t%i\n", run.number))
		return
	}
	l, text, ok := list_load(run.number)
	if !ok {
		utility.put(fmt.bprintf(line[:], "damaged\t%i\n", run.number))
		return
	}
	utility.put(fmt.bprintf(line[:], "run\t%i\t%i\t%i\t%i\t", l.run, l.date, l.files, l.bytes))
	utility.put("?\t" if l.is_old else fmt.bprintf(line[:], "%i%s\t", l.missed, "+" if l.is_cut else ""))
	path_put(l.folder)
	utility.put("\n")
	list_free(text)
}

// What a run has right in one folder of it, "" for the top, or all below it that could not be saved, with whole paths.
@(private="file")
contents_list :: proc "contextless" (l: List, folder: string, only_missed: bool) {
	folder := folder
	for folder != "" && folder[0] == '/' {
		folder = folder[1:]
	}
	for folder != "" && folder[len(folder) - 1] == '/' {
		folder = folder[:len(folder) - 1]
	}
	there := folder == ""
	named := u64(0)
	rest := l.entries
	for line in line_next(&rest) {
		there ||= line.path == folder && line.is_folder
		name := line.path
		if only_missed {
			if line.missed == .No || folder != "" && !is_within(line.path, folder) {
				continue
			}
			named += 1
		} else {
			if filepath.dir(line.path) != folder {
				continue
			}
			name = name[len(folder) + 1 if folder != "" else 0:]
		}
		date, text: [96]u8
		switch {
		case line.missed != .No && g_tabs: fields_put("missing", missed_words[line.missed], name)
		case line.missed != .No:
			path_put(name)
			utility.put(": could not be saved, as ")
			utility.put(missed_text(line.missed))
			utility.put("\n")
		case line.is_folder && g_tabs: fields_put("folder", name)
		case line.is_folder:
			utility.put(name)
			utility.put("/\n")
		case g_tabs:
			utility.put(fmt.bprintf(text[:], "file\t%i\t%i\t", line.size, line.modified))
			utility.put(name)
			utility.put("\n")
		case:
			utility.put(name)
			utility.put(fmt.bprintf(text[:], "  %s", size_text(date[:], line.size)))
			if line.modified != 0 {
				utility.put("  ")
				utility.put(date_text(date[:], line.modified))
			}
			utility.put("\n")
		}
	}
	if !there {
		utility.fail("that run has no folder ", folder)
	}
	if only_missed {
		text: [128]u8
		if folder == "" && l.missed > named {
			note_begin()
			utility.put(fmt.bprintf(text[:], "%i more, which were folders that could not be read, or have names that do not fit in a list\n", l.missed - named))
		}
		if l.is_cut {
			note_begin()
			utility.put("Too many files to check: some were skipped\n")
		}
		if l.is_old {
			note_begin()
			utility.put("That run was made before it was noted what could not be saved\n")
		}
	}
}

/*
Reads every copy once, and compares it with each list that needs it. After a restart of the machine this is also the
proof that a disk has kept what it said it had: until then it may answer from its own memory.
*/
check :: proc "contextless" (from: utility.Word) {
	runs_read(from.files, from.text)
	versions_read(0)
	for e := g_versions.first; e != nil; e = e.next {
		for v := e; v != nil; v = v.later {
			g_to_read += v.size
		}
	}
	g_doing = "Checked"
	good, all := 0, 0
	for run in g_runs {
		if !run.has_list {
			continue
		}
		all += 1
		l, text, ok := list_load(run.number)
		if !ok {
			problem(list_path(run.number), "damaged")
			continue
		}
		before := g_problems
		rest := l.entries
		for line in line_next(&rest) {
			if line.missed == .No {
				version_check(line, run.number)
			}
		}
		good += 1 if before == g_problems else 0
		list_free(text)
	}
	text, size: [96]u8
	utility.put(fmt.bprintf(text[:], "%i of %i run%s can be restored as a whole. Read %s\n", good, all, "" if all == 1 else "s", size_text(size[:], g_read)))
}

@(private="file")
version_check :: proc "contextless" (line: Line, run: u64) {
	text: [48]u8
	about := fmt.bprintf(text[:], " in run %i", run)
	for e := find(&g_versions, line.path); e != nil; e = e.later {
		if e.run != 0 && e.run <= run {
			continue
		}
		if e.is_folder != line.is_folder {
			break
		}
		if line.is_folder {
			return
		}
		if !e.look { // it is read once, for all lists
			e.look = true
			error: ipc.Fs_Error
			e.digest, e.size, error = digest_file(g_files, copy_path(0, e))
			e.has_digest = error == .None
			backup_check(error)
		}
		if !e.has_digest || e.digest != line.digest || e.size != line.size {
			problem(line.path, "damaged", about)
		}
		return
	}
	problem(line.path, "missing", about)
}

// Deletes what only the runs before `text` need. Lists go first, so that none ever promises what is gone.
forget :: proc "contextless" (from: utility.Word, text: string) {
	runs_read(from.files, from.text)
	change_begin(from)
	number, _ := strconv.parse_u64(text)
	if run := run_find(number); run == nil || !run.has_list {
		utility.fail("no completed backup ", text, ". `backup list` shows them")
	}
	lists := 0
	for run in g_runs {
		if run.number < number && run.has_list {
			target_check(ipc.fs_call(g_files, .Remove, list_path(run.number)))
			lists += 1
		}
	}
	freed := u64(0)
	for run in g_runs {
		if run.number <= number && run.has_older {
			freed += run_remove(run.number)
		}
	}
	line, size: [96]u8
	utility.put(fmt.bprintf(line[:], "Forgot %i run%s before run %i, which had %s for themselves\n", lists, "" if lists == 1 else "s", number, size_text(size[:], freed)))
}

@(private="file")
run_remove :: proc "contextless" (run: u64) -> (freed: u64) {
	root := older_path(0, run)
	folders: Table
	walk.begin(&g_walk, g_files, root, g_walk_memory, hidden = true)
	for entry in walk.next(&g_walk) {
		if entry.is_folder {
			add(&folders, entry.path)
		} else {
			target_check(ipc.fs_call(g_files, .Remove, entry.path), entry.path)
			freed += entry.size
		}
	}
	// Those that are deeper came later, so they go first.
	above := (^Entry)(nil)
	for e := folders.first; e != nil; e = e.next {
		e.later = above
		above = e
	}
	for e := above; e != nil; e = e.later {
		target_check(ipc.fs_call(g_files, .Remove, e.path), e.path)
	}
	target_check(ipc.fs_call(g_files, .Remove, older_path(0, run)))
	return
}
