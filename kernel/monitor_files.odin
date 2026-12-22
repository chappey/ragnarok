package kernel

import "base:intrinsics"
import "kernel:arch"
import "kernel:klib"
import "kernel:block"
import "kernel:memory"
import "kernel:display"
import "kernel:thread"
import files "../nuggets/fat/shared"

// Files, by way of the nuggets that read volumes. Nothing that is in the shared memory is trusted.
// Whoever wants a file holds g_files_mutex until done with it. Nuggets 2

CAT_BYTES_MOST :: 64 * 1024 // our choice: more than anybody reads on the screen
FILES_US :: u64(60_000_000) // our choice: for one question, however many disk reads that takes

// A file system's nugget, and what it shares with us.
Volume_Reader :: struct {
	name:            string,
	nugget:          ^Nugget,
	shared:          ^files.Shared,
	asked, answered: thread.Event,
	partition:       block.Partition, // the only one it can use now
	number:          u64, // of that
}

g_readers: [2]Volume_Reader // asked in this order
g_writer: Volume_Reader // another exFAT one, so that a file can be read while the next is written
g_reader: ^Volume_Reader // the one that has the open file
g_saving: bool // a file is being written, so nothing else may change
g_saved: int // bytes of it that wait for the next piece
g_saved_bytes: u64 // and all it has
g_save_error: files.Error // the first one of this file
g_files_mutex: thread.Mutex // held while somebody uses all this

files_start :: proc "contextless" () {
	@(static, rodata) fat := #load("../build/fat.exe")
	@(static, rodata) exfat := #load("../build/exfat.exe")
	reader_start(&g_readers[0], "fat", fat)
	reader_start(&g_readers[1], "exfat", exfat)
	reader_start(&g_writer, "exfat", exfat)
}

reader_start :: proc "contextless" (r: ^Volume_Reader, name: string, image: []u8) {
	size := (size_of(files.Shared) + memory.PAGE_SIZE - 1) / memory.PAGE_SIZE * memory.PAGE_SIZE
	bytes := ([^]u8)(uintptr(memory.boot_push_pages(size / memory.PAGE_SIZE)))[:size]
	r.name, r.shared = name, (^files.Shared)(raw_data(bytes))
	block.buffer_allow(u64(uintptr(&r.shared.data)), size_of(files.Data))
	handles := [3]^thread.Event{files.ASKED = &r.asked, files.ANSWERED = &r.answered}
	r.nugget = nugget_start(name, image, handles[:], {bytes, {.Read, .Write}})
}

// Asks one question and reads the blocks it takes. False, and says why, without an answer.
files_ask :: proc "contextless" (r: ^Volume_Reader, step: files.Step) -> bool {
	s := r.shared
	s.step = step
	end := arch.tsc_us() + FILES_US
	asking: for !nugget_has_ended(r.nugget) {
		thread.raise(&r.asked)
		if !thread.wait(&r.answered, end) || nugget_has_ended(r.nugget) {
			break
		}
		#partial switch intrinsics.atomic_load(&s.step) {
		case .Done: return true
		case .Disk: s.disk_ok = b32(files_disk(r, bool(s.disk_write), s.disk_first, s.disk_blocks, s.disk_into))
		case:       break asking
		}
	}
	// A new one, as the next answer of this one could be to an old question.
	nugget_stop(r.nugget)
	r.asked, r.answered = {}, {}
	nugget_restart(r.nugget)
	return complain("The ", r.name, " nugget failed and was started again\n")
}

files_disk :: proc "contextless" (r: ^Volume_Reader, write: bool, first: u64, blocks, into: u32) -> bool {
	p, s := r.partition, r.shared
	size := p.last_block - p.first_block + 1
	if first >= size || u64(blocks) > size - first || into % 512 != 0 ||
	   u64(into) + u64(blocks) * u64(p.block_size) > files.DATA_BYTES {
		return false
	}
	if write {
		return r == &g_writer && block.write(r.number, p, first, blocks, &s.data.bytes[into])
	}
	return block.read(p.disk, p.first_block + first, blocks, &s.data.bytes[into])
}

// Opens a file or folder, leaving g_reader at the nugget that knows the volume.
path_open :: proc "contextless" (p: ^Path, missing_is_good := false) -> bool {
	for &r in g_readers {
		g_reader = &r
		path_ask(&r, p, .Open) or_return
		if r.shared.error != .No_Volume {
			break
		}
	}
	error := g_reader.shared.error
	return (missing_is_good && error == .Not_Found) || files_good(error, path_text(p))
}

path_ask :: proc "contextless" (r: ^Volume_Reader, p: ^Path, step: files.Step) -> bool {
	there: bool
	if r.partition, there = block.partition_at(p.number); !there {
		return complain("No such partition\n")
	}
	r.number = p.number
	s := r.shared
	s.block_size = r.partition.block_size
	s.blocks = r.partition.last_block - r.partition.first_block + 1
	s.path_count = u32(copy(s.path[:], path_text(p)))
	return files_ask(r, step)
}

// True without an error; otherwise says what it is.
files_good :: proc "contextless" (error: files.Error, name := "") -> bool {
	@(static, rodata) texts := [files.Error]string {
		.None      = "",
		.No_Volume = "No FAT32 or exFAT volume there",
		.Not_Found = "Not found",
		.Broken    = "The volume is damaged or the disk failed",
		.Refused   = "Nothing can be changed there, or have that name",
		.Exists    = "Something has that name already",
		.Not_Empty = "The folder is not empty",
		.Full      = "The volume is full",
	}
	if error == .None {
		return true
	}
	// It comes from the nugget, so it can be any number.
	text := texts[error] if error <= max(files.Error) else texts[.Broken]
	return complain(text, ": " if name != "" else "", name, "\n")
}

// Changes something by one question.
change :: proc "contextless" (p: ^Path, step: files.Step, name := "") -> files.Error {
	partition, there := block.partition_at(p.number)
	if !there || !block.is_writable(partition) || g_saving || len(name) > files.NAME_BYTES_MOST {
		return .Refused
	}
	g_writer.shared.date = display.clock_date()
	g_writer.shared.name_count = u32(copy(g_writer.shared.name[:], name))
	return g_writer.shared.error if path_ask(&g_writer, p, step) else .Broken
}

// Begins to save a file on a partition of ours. What was there stays until save_end.
save_begin :: proc "contextless" (p: ^Path) -> files.Error {
	error := change(p, .Create)
	if error == .None {
		g_saving, g_saved, g_saved_bytes, g_save_error = true, 0, 0, .None
	}
	return error
}

// False if the file cannot be saved any more. save_end says why.
save_add :: proc "contextless" (data: []u8) -> bool {
	for done := 0; done < len(data) && g_save_error == .None; {
		n := copy(g_writer.shared.data.bytes[g_saved:files.FILE_BYTES], data[done:])
		done += n
		g_saved += n
		g_saved_bytes += u64(n)
		if g_saved == files.FILE_BYTES {
			save_piece()
		}
	}
	return g_save_error == .None
}

save_piece :: proc "contextless" () {
	g_writer.shared.count = u32(g_saved)
	g_saved = 0
	g_save_error = save_ask(.Write)
}

// Puts the file in its place, or forgets it if it is not to be kept or could not be written.
save_end :: proc "contextless" (keep: bool) -> files.Error {
	if keep && g_save_error == .None {
		save_piece()
	}
	kept := keep && g_save_error == .None
	error := save_ask(.Keep if kept else .Forget)
	g_saving = false
	return g_save_error if g_save_error != .None else error
}

save_ask :: proc "contextless" (step: files.Step) -> files.Error {
	return g_writer.shared.error if files_ask(&g_writer, step) else .Broken
}

// The next piece of the open file, from `offset` on; empty at its end.
file_piece :: proc "contextless" (offset, size: u64) -> (data: []u8, ok: bool) {
	if offset >= size {
		return nil, true
	}
	s := g_reader.shared
	s.offset, s.count = offset, files.FILE_BYTES
	files_ask(g_reader, .Read) or_return
	count := min(s.count, files.FILE_BYTES)
	if s.error != .None || count == 0 {
		return nil, files_good(.Broken)
	}
	return s.data.bytes[:count], true
}

g_walk: Walk
g_to: Path

monitor_ls :: proc "contextless" (args: []string) {
	here := [1]string{""}
	args := args
	within := len(args) > 0 && args[0] == "-r"
	if within {
		args = args[1:]
	}
	g_walk = {words = args if len(args) > 0 else here[:], within = within, folders = true, inside = true}
	for walk_next(&g_walk) {
		buffer: [20]u8
		size := "dir" if g_walk.is_directory else klib.format_u64(&buffer, g_walk.size)
		for _ in len(size) ..< 12 {
			display.out_putc(' ')
		}
		display.out_puts(size)
		display.out_puts("  ")
		put_text(g_walk.shown[:g_walk.shown_count])
		display.out_putc('\n')
	}
}

monitor_cat :: proc "contextless" (args: []string) {
	g_walk = {words = args}
	to_screen := display.g_out == nil
	for walk_next(&g_walk) {
		if !walk_open(&g_walk) {
			return
		}
		last := u8('\n')
		for offset := u64(0); !tools_over(); {
			data := file_piece(offset, g_walk.size) or_break
			if len(data) == 0 {
				break
			}
			offset += u64(len(data))
			last = data[len(data) - 1]
			put_text(data)
			if to_screen && offset >= CAT_BYTES_MOST && offset < g_walk.size {
				display.out_puts("\n(stopped at 64 KiB)")
				last = 0
				break
			}
		}
		if to_screen && last != '\n' {
			display.out_putc('\n')
		}
	}
}

/*
Copies or moves. The new file takes its name only once it is complete. A move to another folder is a
copy and then a removal: exFAT has no single step for it, and like this a power cut can leave two
files but never none.
*/
monitor_cp :: proc "contextless" (args: []string) {
	files_copy(args, move = false)
}

monitor_mv :: proc "contextless" (args: []string) {
	files_copy(args, move = true)
}

files_copy :: proc "contextless" (args: []string, move: bool) {
	@(static) into: Path
	last := args[len(args) - 1]
	if !path_find(&into, last) || !path_open(&into, missing_is_good = true) {
		return
	}
	to_folder := g_reader.shared.error == .None && bool(g_reader.shared.is_directory)
	if !to_folder && (len(args) > 2 || has_pattern(args[0])) {
		complain("Not a folder: ", last, "\n")
		return
	}
	w := &g_walk
	w^ = {words = args[:len(args) - 1], folders = true}
	for walk_next(w) {
		w.is_open = false
		from := path_text(&w.path)
		g_to = into
		if to_folder && !path_add(&g_to, from[path_last(from):]) {
			complain("That path is too long\n")
			return
		}
		to := path_text(&g_to)
		if move && w.number == g_to.number && path_above(&w.path) == path_above(&g_to) {
			if !files_good(change(&w.path, .Rename, to[path_last(to):]), to) {
				return
			}
			continue
		}
		if move {
			if w.is_directory {
				complain("A folder can only get another name, not another place: ", walk_name(w), "\n")
				return
			}
			partition, there := block.partition_at(w.number)
			if !there || !block.is_writable(partition) {
				files_good(.Refused, walk_name(w))
				return
			}
			if !path_open(&g_to, missing_is_good = true) || (g_reader.shared.error == .None && !files_good(.Exists, to)) {
				return
			}
		}
		if !file_copy(w, &g_to) || (move && !files_good(change(&w.path, .Remove), walk_name(w))) {
			return
		}
	}
}

file_copy :: proc "contextless" (from: ^Walk, to: ^Path) -> bool {
	walk_open(from) or_return
	files_good(save_begin(to), path_text(to)) or_return
	good := false
	for offset := u64(0); !tools_over(); {
		data := file_piece(offset, from.size) or_break
		if len(data) == 0 {
			good = true
			break
		}
		offset += u64(len(data))
		save_add(data) or_break
	}
	return files_good(save_end(good), path_text(to)) && good
}

monitor_rm :: proc "contextless" (args: []string) {
	g_walk = {words = args, folders = true}
	for walk_next(&g_walk) {
		g_walk.is_open = false
		if !files_good(change(&g_walk.path, .Remove), walk_name(&g_walk)) {
			return
		}
	}
}

monitor_mkdir :: proc "contextless" (args: []string) {
	for arg in args {
		if !path_find(&g_to, arg) || !files_good(change(&g_to, .Make_Directory), arg) {
			return
		}
	}
}
