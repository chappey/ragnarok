/*
Keeps copies of a folder on another disk as plain files, and gets them back. Services 86

  backup.odin   the words, the runs that there are, what is put right after a run was cut off, and copies of files
  save.odin     save: one run
  restore.odin  restore: files as they were at a run
  look.odin     list, check and forget
  list.odin     the list of all that a run has
  table.odin    what is known of each path
*/
package backup

import "lib:crypto/hash"
import "lib:dsa"
import "lib:filepath"
import "lib:fmt"
import "lib:fs/walk"
import "lib:ipc"
import "lib:strconv"
import "lib:strings"
import "lib:system/utility"
import "lib:time"

/*
What a backup has on its disk, in a folder of this name:

  now/           the files as they were at the last run
  older/<run>/   what that run replaced or found deleted, each at its path
  lists/<run>.txt  what there was at the end of the run, see list.odin. It is written last, so a run without one was cut off
  lock           never there as a file: whoever changes the backup is about to create it, and nobody else can

So what a path had at the end of run P is in the first older/<r>/ that has it with r > P, whether r was cut off or not,
and if there is none, in now/.
*/
ROOT  :: "backup"
NOW   :: ROOT + "/now"
OLDER :: ROOT + "/older"
LISTS :: ROOT + "/lists"
LOCK  :: ROOT + "/lock"
LIST_END :: ".txt"
STAGED :: ".backup-part" // a file that is being copied, in the folder where it goes

PATH_MOST   :: ipc.PATH_BYTES_MOST - len(OLDER + "/18446744073709551615/") - len(STAGED) // of what is saved
WALK_BYTES  :: 8 << 20 // our choice: for the names of one folder, and the folders that wait
RUNS_MOST   :: 1 << 16 // our choice
LIST_BYTES_MOST :: 1 << 30 // our choice
PROBLEMS_SHOWN :: 20 // our choice: one line for each, and then only how many there are

Run :: struct {
	number:    u64,
	has_older: bool,
	has_list:  bool, // false: it was cut off
}

g_files: ^ipc.Files // the folder that `backup` is in
g_lock: ^ipc.Files // the same, for the lock
g_runs: []Run // in their order
g_run_memory: []Run
g_problems: int
g_walk: walk.Walk
g_walk_memory: []u8
g_tabs: bool // the output is for a program
g_shows: bool // somebody sees how far it is
g_shown_us: u64

// The tests on a host link several programs into one, and only one can have that name.
@(export, link_name="program_main" when ODIN_OS == .Freestanding else "backup_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	_, verb, words := utility.open(start)
	if _, g_tabs = utility.option("tabs"); g_tabs {
		g_shows = true
	} else {
		columns, _ := utility.screen_size()
		g_shows = columns > 0
	}
	g_shown_us = ipc.now_us()
	g_walk_memory = ipc.memory_new(WALK_BYTES)[:WALK_BYTES]
	g_run_memory = ([^]Run)(ipc.memory_new(RUNS_MOST * size_of(Run)))[:RUNS_MOST]
	switch verb {
	case "save":    save(words[0], words[1])
	case "restore": restore(words[0], words[1], words[2:])
	case "list":    list(words[0])
	case "check":   check(words[0])
	case "forget":  forget(words[0], words[1].text)
	}
	if g_problems > PROBLEMS_SHOWN {
		text: [48]u8
		note_begin()
		utility.put(fmt.bprintf(text[:], "and %i more\n", g_problems - PROBLEMS_SHOWN))
	}
	if g_problems > 0 && g_tabs {
		utility.finish(2)
	}
	if g_problems > 0 {
		text: [96]u8
		utility.fail(fmt.bprintf(text[:], "%i thing%s went wrong, as told above" if g_problems <= PROBLEMS_SHOWN else "%i thing%s went wrong, the first of which are above", g_problems, "" if g_problems == 1 else "s"))
	}
	utility.finish()
}

/*
-- What is told --

With --tabs the first word of each line says what it is, and the others follow with a tab in front, as no path has one:

  note <text>                                  as people read it
  problem <text>                               one file or folder that went wrong
  different <path>                             restore: another file is there, and stays without --over
  progress <done> <all> <what>                 bytes. all is 0 if that is not known
  run <number> <date> <files> <bytes> <missed> <folder>    list: `date` in seconds since 1970. `missed` is a number,
                                               with a + if there was more than it could go through, or ? if nobody knows
  cut <number>                                 a run without a list
  damaged <number>                             one whose list is
  folder <name>, file <size> <date> <name>     list --at: what the run has in that folder, in no order
  missing <why> <name>                         what it could not save. An older copy has a line of its own as well

Code 2 means that something went wrong with a file, and any other failure comes with a word on it.
*/
fields_put :: proc "contextless" (fields: ..string) {
	for field, i in fields {
		if i > 0 {
			utility.put("\t")
		}
		utility.put(field)
	}
	utility.put("\n")
}

note_begin :: proc "contextless" () {
	if g_tabs {
		utility.put("note\t")
	}
}

// -- What goes wrong --

// One file or folder, after which the rest goes on.
problem :: proc "contextless" (path: string, parts: ..string) {
	g_problems += 1
	if g_problems <= PROBLEMS_SHOWN {
		if g_tabs {
			utility.put("problem\t")
		}
		path_put(path)
		utility.put(": ")
		for part in parts {
			utility.put(part)
		}
		utility.put("\n")
		utility.flush()
	}
}

// A name from a disk can have anything in it, which could make another line of it.
path_put :: proc "contextless" (path: string) {
	from := 0
	for c, i in transmute([]u8)path {
		if c < ' ' || c == 0x7F {
			utility.put(path[from:i])
			utility.put("?")
			from = i + 1
		}
	}
	utility.put(path[from:])
}

// Ends the program if the disk with the backup failed, or has no room.
target_check :: proc "contextless" (error: ipc.Fs_Error, path := "") {
	if error == .None {
		return
	}
	utility.fail("it stopped, and is not complete. What was saved before is still there, and the next run goes on. ", path, ": " if path != "" else "", ipc.fs_error_text(error))
}

// A copy that cannot be read is one that is damaged, unless its disk is gone: then there is no use in going on.
backup_check :: proc "contextless" (error: ipc.Fs_Error) {
	if error == .None || error == .Not_Found {
		return
	}
	if again := ipc.fs_call(g_files, .Open, ROOT); again != .None {
		utility.fail("it stopped, as the backup cannot be read any more: ", ipc.fs_error_text(again))
	}
}

// Now and then how far it is, if anybody can see it.
progress :: proc "contextless" (what: string, done, all: u64) {
	now := ipc.now_us()
	if !g_shows || now - g_shown_us < (100_000 if g_tabs else 5_000_000) {
		return
	}
	g_shown_us = now
	text, one, two: [64]u8
	if g_tabs {
		utility.put(fmt.bprintf(text[:], "progress\t%i\t%i\t%s\n", done, all, what))
	} else if all > 0 {
		utility.put(fmt.bprintf(text[:], "%s %s of %s\n", what, size_text(one[:], done), size_text(two[:], all)))
	} else {
		utility.put(fmt.bprintf(text[:], "%s %s\n", what, size_text(one[:], done)))
	}
	utility.flush()
}

// -- Text --

// Two paths at a time, by `slot`. One that is too long stays so, and every request refuses it.
path_make :: proc "contextless" (slot: int, parts: ..string) -> string {
	@(static) buffers: [2][ipc.PATH_BYTES_MOST + 1]u8
	count := 0
	for part in parts {
		count += copy(buffers[slot][count:], part)
	}
	return string(buffers[slot][:count])
}

older_path :: proc "contextless" (slot: int, run: u64, path := "") -> string {
	digits: [20]u8
	return path_make(slot, OLDER, "/", strconv.format_u64(&digits, run), "/" if path != "" else "", path)
}

now_path :: proc "contextless" (slot: int, path: string) -> string {
	return path_make(slot, NOW, "/", path)
}

copy_path :: proc "contextless" (slot: int, e: ^Entry) -> string {
	return now_path(slot, e.path) if e.run == 0 else older_path(slot, e.run, e.path)
}

list_path :: proc "contextless" (run: u64) -> string {
	digits: [20]u8
	return path_make(0, LISTS, "/", strconv.format_u64(&digits, run), LIST_END)
}

size_text :: proc "contextless" (buffer: []u8, bytes: u64) -> string {
	if bytes < 1024 {
		return fmt.bprintf(buffer, "%i byte%s", bytes, "" if bytes == 1 else "s")
	}
	@(static, rodata) units := [4]string{"KiB", "MiB", "GiB", "TiB"}
	unit := 0
	for unit < len(units) - 1 && bytes >> uint(10 * unit + 20) > 0 {
		unit += 1
	}
	shift := uint(10 * unit + 10)
	return fmt.bprintf(buffer, "%i.%i %s", bytes >> shift, (bytes >> (shift - 10) & 1023) * 10 / 1024, units[unit])
}

// Such as 2026-12-25 09:05, in UTC.
date_text :: proc "contextless" (buffer: []u8, unix: i64) -> string {
	d := time.date(unix)
	return fmt.bprintf(buffer, "%i-%s%i-%s%i %s%i:%s%i UTC", d[0], "0" if d[1] < 10 else "", d[1], "0" if d[2] < 10 else "", d[2],
		"0" if d[3] < 10 else "", d[3], "0" if d[4] < 10 else "", d[4])
}

// Whether a folder, as typed and completed by whoever started us, is another or in it.
is_within :: proc "contextless" (path, folder: string) -> bool {
	inner, outer := path, folder
	for len(outer) > 0 && outer[len(outer) - 1] == '/' {
		outer = outer[:len(outer) - 1]
	}
	return strings.starts_fold(inner, outer) && (len(inner) == len(outer) || inner[len(outer)] == '/')
}

// The folder of the backup in a word: "2:/" is "2:/backup".
root_text :: proc "contextless" (buffer: []u8, word: string) -> string {
	return fmt.bprintf(buffer, "%s%s%s", word, "" if word != "" && word[len(word) - 1] == '/' else "/", ROOT)
}

// -- The runs --

// Reads which runs there are, if there is a backup.
runs_read :: proc "contextless" (files: ^ipc.Files, name: string) {
	g_files = files
	if error := ipc.fs_call(files, .Open, ROOT); error != .None || !files.channel.is_directory {
		utility.fail("there is no backup in ", name, "" if error == .Not_Found || error == .None else ": ", ipc.fs_error_text(error) if error != .Not_Found else "")
	}
	g_runs = g_run_memory[:0]
	for folder in ([2]string{OLDER, LISTS}) {
		error := ipc.fs_call(files, .Open, folder)
		for error == .None {
			if error = ipc.fs_call(files, .Next); error != .None {
				break
			}
			c := files.channel
			text := string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
			if folder == LISTS && len(text) > len(LIST_END) && text[len(text) - len(LIST_END):] == LIST_END {
				text = text[:len(text) - len(LIST_END)]
			}
			number, ok := strconv.parse_u64(text)
			digits: [20]u8
			if !ok || number == 0 || strconv.format_u64(&digits, number) != text || bool(c.is_directory) != (folder == OLDER) {
				continue // nothing of ours
			}
			run := run_find(number)
			if run == nil {
				if len(g_runs) == RUNS_MOST {
					utility.fail("there are too many runs. `backup forget` makes room")
				}
				g_runs = g_run_memory[:len(g_runs) + 1]
				run = &g_runs[len(g_runs) - 1]
				run^ = {number = number}
			}
			run.has_older |= folder == OLDER
			run.has_list |= folder == LISTS
		}
		if error != .Not_Found { // that is its end, or there is none yet
			utility.fail("the backup cannot be read: ", folder, ": ", ipc.fs_error_text(error))
		}
	}
	dsa.sort(g_runs, proc "contextless" (a, b: ^Run) -> bool {
		return a.number < b.number
	})
}

run_find :: proc "contextless" (number: u64) -> ^Run {
	for &run in g_runs {
		if run.number == number {
			return &run
		}
	}
	return nil
}

// The last one that came to its end, or nil.
run_last :: proc "contextless" () -> ^Run {
	#reverse for &run in g_runs {
		if run.has_list {
			return &run
		}
	}
	return nil
}

// Reads the list of a run into memory. It stays until list_free.
list_load :: proc "contextless" (run: u64) -> (l: List, text: string, ok: bool) {
	path := list_path(run)
	if error := ipc.fs_call(g_files, .Open, path); error != .None || g_files.channel.size > LIST_BYTES_MOST {
		return
	}
	size := int(g_files.channel.size)
	memory := ipc.memory_new(max(size, 1))[:size]
	count, _ := ipc.fs_load(g_files, memory)
	text = string(memory)
	if count == size {
		l, ok = list_read(text)
	}
	if !ok || l.run != run {
		list_free(text)
		return {}, "", false
	}
	return
}

list_free :: proc "contextless" (text: string) {
	ipc.memory_free(raw_data(text), max(len(text), 1))
}

// -- Who changes the backup --

/*
Makes sure that nobody else does, and that what the power left behind is put right. The lock is a file that was begun
on a connection of its own and never gets its name: that is Busy for all others, and over when this program ends,
however it ends. Services 3.3
*/
change_begin :: proc "contextless" (word: utility.Word) {
	if !word.files.writable || word.second == nil {
		utility.fail("nothing can be written to ", word.text)
	}
	g_files, g_lock = word.files, word.second
	if error := ipc.fs_call(g_lock, .Create, LOCK); error != .None {
		utility.fail("another program is changing that backup" if error == .Busy else ipc.fs_error_text(error))
	}
	runs_read(g_files, word.text)
	for run in g_runs {
		if run.has_older && !run.has_list {
			moves_finish(run.number)
		}
	}
}

/*
If the power goes while something moves, it can be in both places (Services 3.4), and removing one would free the
clusters of both. So whatever a run that was cut off had put aside, and still is in now/ as well, is moved once more,
which only takes the old name away. The other names that can be left are those of STAGED files. These are in the same
folder as what they became, where a removal finds that out by itself.
*/
@(private="file")
moves_finish :: proc "contextless" (run: u64) {
	digits: [20]u8
	buffer: [64]u8
	root := fmt.bprintf(buffer[:], "%s/%s", OLDER, strconv.format_u64(&digits, run))
	skip := len(root) + 1
	walk.begin(&g_walk, g_files, root, g_walk_memory, hidden = true)
	for entry in walk.next(&g_walk) {
		path := entry.path[skip:]
		if !entry.is_folder && entry.size == 0 {
			continue // it has no clusters
		}
		target_check(ipc.fs_call(g_files, .Open, entry.path), entry.path)
		aside := g_files.channel.opened
		from := now_path(0, path)
		if error := ipc.fs_call(g_files, .Open, from); error == .Not_Found {
			continue
		} else {
			target_check(error, from)
		}
		if g_files.channel.opened == aside {
			target_check(ipc.fs_move(g_files, from, entry.path), from)
		}
	}
	if g_walk.failed > 0 || g_walk.is_cut {
		utility.fail(root, " cannot be read as a whole: ", ipc.fs_error_text(g_walk.error))
	}
}

// Moves something from now/ to where this run puts things aside, at the same path.
put_aside :: proc "contextless" (run: u64, path: string) {
	from, to := now_path(0, path), older_path(1, run, path)
	error := ipc.fs_move(g_files, from, to)
	if error == .Not_Found { // the folders on the way
		target_check(folders_make(g_files, filepath.dir(to)), to)
		error = ipc.fs_move(g_files, from, to)
	}
	target_check(error, from)
}

// Makes a folder and those that it is in, as far as they are not there.
folders_make :: proc "contextless" (files: ^ipc.Files, path: string, modified: i64 = 0) -> ipc.Fs_Error {
	for end in 1 ..= len(path) {
		if end == len(path) || path[end] == '/' {
			if error := ipc.fs_call(files, .Make_Directory, path[:end], modified = modified if end == len(path) else 0); error != .None && error != .Exists {
				return error
			}
		}
	}
	return .None
}

// -- Files --

// Reads a file and tells what is in it. All of it comes from the disk, as `exfat` keeps nothing of what is in files;
// what the disk itself still has in its own memory it may give from there.
digest_file :: proc "contextless" (files: ^ipc.Files, path: string, notes := true) -> (digest: [32]u8, size: u64, error: ipc.Fs_Error) {
	ipc.fs_call(files, .Open, path) or_return
	if files.channel.is_directory {
		return digest, 0, .Not_Found
	}
	all := files.channel.size
	sum: hash.Sha256
	hash.sha256_begin(&sum)
	for {
		data := ipc.fs_read(files, size) or_return
		if len(data) == 0 {
			break
		}
		hash.sha256_add(&sum, data)
		size += u64(len(data))
		read_note(len(data) if notes else 0)
	}
	return hash.sha256_end(&sum), size, .None if size == all else .Not_Open
}

g_read: u64 // bytes, for progress
g_to_read: u64
g_doing: string

read_note :: proc "contextless" (count: int) {
	g_read += u64(count)
	progress(g_doing, g_read, g_to_read)
}
