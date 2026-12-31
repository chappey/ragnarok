package terminal

import "lib:fmt"
import "lib:ipc"
import "lib:strconv"
import "lib:system/registry"

// Files, by way of the services of their volumes. Their responses are not trusted either.
// [doc:services/03-file-systems#3]

CAT_BYTES_MOST :: 64 * 1024 // our choice: more than anybody reads on the screen

g_saving: bool // a file is being written
g_saver: ^ipc.Files // to there
g_saved: int // bytes of it that wait for the next chunk
g_saved_bytes: u64 // and all it has
g_save_error: ipc.Fs_Error // the first one of this file
g_save_chunk: [ipc.FILE_BYTES]u8

g_walk: Walk
g_to: Path

// True without an error; otherwise writes what it is.
check_status :: proc "contextless" (error: ipc.Fs_Error, name := "") -> bool {
	if (error == .Busy || error == .No_Volume) && g_cancelled { // it was given up
		g_failed = true
		return false
	}
	return error == .None || error_write(ipc.fs_error_text(error), ": " if name != "" else "", name, "\n")
}

// Opens a file or folder, and returns where to read it.
path_open :: proc "contextless" (p: ^Path, allow_missing := false) -> (c: ^ipc.Fs_Channel, ok: bool) {
	f, path := files_of(p)
	if f == nil {
		return
	}
	error := ipc.fs_call(f, .Open, path)
	if error != .None && !(allow_missing && error == .Not_Found) {
		return nil, check_status(error, path_text(p))
	}
	return f.channel, true
}

// Changes something by one request.
change :: proc "contextless" (p: ^Path, op: ipc.Fs_Op, name := "") -> ipc.Fs_Error {
	f, path := files_of(p)
	return ipc.fs_call(f, op, path, name) if f != nil else .No_Volume
}

// Begins to save a file. What was there stays until save_end.
save_begin :: proc "contextless" (p: ^Path) -> ipc.Fs_Error {
	path: string
	g_saver, path = files_of(p)
	error := ipc.fs_call(g_saver, .Create, path) if g_saver != nil else .No_Volume
	if error == .None {
		g_saving, g_saved, g_saved_bytes, g_save_error = true, 0, 0, .None
	}
	return error
}

// False if the file cannot be saved any more. save_end says why.
save_add :: proc "contextless" (data: []u8) -> bool {
	for done := 0; done < len(data) && g_save_error == .None; {
		n := copy(g_save_chunk[g_saved:], data[done:])
		done += n
		g_saved += n
		g_saved_bytes += u64(n)
		if g_saved == len(g_save_chunk) {
			save_flush()
		}
	}
	return g_save_error == .None
}

save_flush :: proc "contextless" () {
	if c := g_saver.channel; c != nil {
		c.count = u32(copy(c.data.bytes[:], g_save_chunk[:g_saved]))
	}
	g_saved = 0
	g_save_error = ipc.fs_call(g_saver, .Write)
}

// Puts the file in its place, or forgets it if it is not to be kept or could not be written. A copy has the date of what
// it is of.
save_end :: proc "contextless" (keep: bool, modified: i64 = 0) -> ipc.Fs_Error {
	if keep && g_save_error == .None {
		save_flush()
	}
	error := ipc.fs_call(g_saver, .Keep if keep && g_save_error == .None else .Forget, modified = modified)
	g_saving = false
	return g_save_error if g_save_error != .None else error
}

save_put :: proc "contextless" (data: []u8) {
	g_failed |= !save_add(data)
}

// The end of a line that saves what it printed. All that it does ends early once nobody wants its result, so then it is
// not whole either.
save_finish :: proc "contextless" (name: string, quiet := false) {
	keep := (!g_failed || (g_errors_out && g_save_error == .None)) && !g_cancelled && !g_result_full
	if check_status(save_end(keep), name) && keep {
		if quiet {
			return
		}
		text: [40]u8
		show_puts(fmt.bprintf(text[:], "Saved %i bytes\n", g_saved_bytes))
	} else {
		show_puts("Nothing was saved\n")
	}
}

// The next chunk of the file that a walk has open, from `offset` on; empty at its end. It stays until
// the next call. It is our copy, as a file that is saved meanwhile can use the same channel, and the
// volume can go away.
file_chunk :: proc "contextless" (w: ^Walk, offset: u64) -> (data: []u8, ok: bool) {
	@(static) chunk: [ipc.FILE_BYTES]u8
	if offset >= w.size {
		return nil, true
	}
	f, _ := files_of(&w.path)
	if f == nil {
		return
	}
	read, error := ipc.fs_read(f, offset)
	if error == .None && len(read) == 0 {
		error = .Broken
	}
	return chunk[:copy(chunk[:], read)], check_status(error)
}

command_ls :: proc "contextless" (args: []string) {
	words: [WORDS_MOST]string // the first is the current folder if there is no other
	count := 0
	within := false
	reader := registry.Reader{entry = &registry.utilities[.Ls]}
	for arg in args {
		if kind, _ := registry.word_read(&reader, arg); kind == .Operand {
			words[count] = arg
			count += 1
		} else {
			within |= registry.has_feeder(reader.entry, arg)
		}
	}
	g_walk = {words = words[:max(count, 1)], within = within, folders = true, inside = true}
	for walk_next(&g_walk) {
		buffer: [20]u8
		size := "dir" if g_walk.is_directory else strconv.format_u64(&buffer, g_walk.size)
		for _ in len(size) ..< 12 {
			out_putc(' ')
		}
		out_color(.Quiet)
		out_puts(size, "  ")
		out_color(.Folder if g_walk.is_directory else .Plain)
		out_text(g_walk.shown[:g_walk.shown_count])
		out_color(.Plain)
		out_putc('\n')
	}
}

command_cat :: proc "contextless" (args: []string) {
	input: [1]string
	if len(args) == 0 { // then something is given
		if g_given.has_text {
			out_text(transmute([]u8)g_given.text)
			return
		}
		input[0] = g_given.input
	}
	g_walk = {words = args if len(args) > 0 else input[:]}
	to_screen := g_out == nil // where nobody reads all of a large file
	for walk_next(&g_walk) {
		if !walk_open(&g_walk) {
			return
		}
		last := u8('\n')
		for offset := u64(0); !line_over(); {
			data := file_chunk(&g_walk, offset) or_break
			if len(data) == 0 {
				break
			}
			offset += u64(len(data))
			last = data[len(data) - 1]
			out_text(data)
			if to_screen && offset >= CAT_BYTES_MOST && offset < g_walk.size {
				out_puts("\n(stopped at 64 KiB)")
				last = 0
				break
			}
		}
		if to_screen && last != '\n' {
			out_putc('\n')
		}
	}
}

/*
Copies or moves. The new file takes its name only once it is complete. A move to another folder is a
copy and then a removal: exFAT has no single step for it, and like this a power cut can leave two
files but never none.
*/
command_cp :: proc "contextless" (args: []string) {
	files_copy(args, move = false)
}

command_mv :: proc "contextless" (args: []string) {
	files_copy(args, move = true)
}

files_copy :: proc "contextless" (args: []string, move: bool) {
	@(static) into: Path
	last := args[len(args) - 1]
	if !path_find(&into, last) {
		return
	}
	there, ok := path_open(&into, allow_missing = true)
	if !ok {
		return
	}
	to_folder := there.error == .None && bool(there.is_directory)
	if !to_folder && (len(args) > 2 || has_pattern(args[0])) {
		error_write("Not a folder: ", last, "\n")
		return
	}
	w := &g_walk
	w^ = {words = args[:len(args) - 1], folders = true}
	for walk_next(w) {
		w.is_open = false
		from := path_text(&w.path)
		g_to = into
		if to_folder && !path_add(&g_to, from[path_last(from):]) {
			error_write("That path is too long\n")
			return
		}
		to := path_text(&g_to)
		if move && w.volume == g_to.volume && path_above(&w.path) == path_above(&g_to) {
			if !check_status(change(&w.path, .Rename, to[path_last(to):]), to) {
				return
			}
			continue
		}
		if move {
			if w.is_directory {
				error_write("A folder can only get another name, not another place: ", walk_name(w), "\n")
				return
			}
			if f, _ := files_of(&w.path); f == nil || (!f.writable && !check_status(.Refused, walk_name(w))) {
				return
			}
			if c, good := path_open(&g_to, allow_missing = true); !good || (c.error == .None && !check_status(.Exists, to)) {
				return
			}
		}
		if !file_copy(w, &g_to) || move && !source_remove(w) {
			return
		}
	}
}

// Removes what was copied, but only if it is that still: any program can save there at any time, and nobody has a copy of
// that. [doc:services/03-file-systems#3] (3.9)
source_remove :: proc "contextless" (from: ^Walk) -> bool {
	#partial switch error := change(&from.path, .Reopen); error {
	case .None:     return check_status(change(&from.path, .Remove), walk_name(from))
	case .Not_Open: return error_write("It changed while it was moved, so the old one stays too: ", walk_name(from), "\n")
	case:           return check_status(error, walk_name(from))
	}
}

file_copy :: proc "contextless" (from: ^Walk, to: ^Path) -> bool {
	walk_open(from) or_return
	f, _ := files_of(to)
	if f == nil {
		return false
	}
	if room, error := ipc.fs_room(f); error == .None && from.size > room.free { // said now, and not after most of it
		text: [128]u8
		return error_write(fmt.bprintf(text[:], "There is no room left: %i bytes are free, and it needs %i: ", room.free, from.size), path_text(to), "\n")
	}
	check_status(save_begin(to), path_text(to)) or_return
	good := false
	for offset := u64(0); !line_over(); {
		data := file_chunk(from, offset) or_break
		if len(data) == 0 {
			good = true
			break
		}
		offset += u64(len(data))
		save_add(data) or_break
	}
	return check_status(save_end(good, from.modified), path_text(to)) && good
}

command_rm :: proc "contextless" (args: []string) {
	g_walk = {words = args, folders = true}
	for walk_next(&g_walk) {
		g_walk.is_open = false
		if !check_status(change(&g_walk.path, .Remove), walk_name(&g_walk)) {
			return
		}
	}
}

command_mkdir :: proc "contextless" (args: []string) {
	for arg in args {
		if !path_find(&g_to, arg) || !check_status(change(&g_to, .Make_Directory), arg) {
			return
		}
	}
}

// Prints the current folder, or goes to another.
command_cd :: proc "contextless" (args: []string) {
	@(static) to: Path
	if len(args) == 0 {
		out_u64(u64(g_folder.volume))
		out_puts(":/")
		out_text(g_folder.bytes[:g_folder.count])
		out_putc('\n')
		return
	}
	if !path_find(&to, args[0]) {
		return
	}
	if c, ok := path_open(&to); ok {
		if c.is_directory {
			g_folder = to
		} else {
			error_write("Not a folder\n")
		}
	}
}
