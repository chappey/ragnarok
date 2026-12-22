package kernel

import "base:intrinsics"
import "arch"
import "block"
import "memory"
import "nugget"
import "screen"
import "thread"
import files "../nuggets/fat/shared"

// Files, by way of the nuggets that read volumes. Nothing that is in the shared memory is trusted.
// Whoever wants a file holds g_files_mutex until done with it. Nuggets 2

CAT_BYTES_MOST :: 64 * 1024
#assert(CAT_BYTES_MOST <= files.FILE_BYTES)
FILES_US :: u64(60_000_000) // our choice: for one question, however many disk reads that takes

// A file system's nugget, and what it shares with us.
Volume_Reader :: struct {
	name:            string,
	nugget:          ^nugget.Nugget,
	shared:          ^files.Shared,
	asked, answered: thread.Signal,
}

g_readers: [2]Volume_Reader // asked in this order
g_reader: ^Volume_Reader // the one that has the open file
g_partition: block.Partition // the only one they can use now
g_number: u64 // and its number
g_saved: int // bytes of the file being saved that wait for the next piece
g_save_error: files.Error // the first one of this file
g_files_mutex: thread.Mutex // held while somebody uses all this

files_start :: proc "contextless" () {
	@(static, rodata) fat := #load("../build/fat.exe")
	@(static, rodata) exfat := #load("../build/exfat.exe")
	reader_start(&g_readers[0], "fat", fat)
	reader_start(&g_readers[1], "exfat", exfat)
}

reader_start :: proc "contextless" (r: ^Volume_Reader, name: string, image: []u8) {
	size := (size_of(files.Shared) + memory.PAGE_SIZE - 1) / memory.PAGE_SIZE * memory.PAGE_SIZE
	bytes := ([^]u8)(uintptr(memory.boot_push_pages(size / memory.PAGE_SIZE)))[:size]
	r.name, r.shared = name, (^files.Shared)(raw_data(bytes))
	block.buffer_allow(u64(uintptr(&r.shared.data)), size_of(files.Data))
	handles := [2]^thread.Signal{files.ASKED = &r.asked, files.ANSWERED = &r.answered}
	r.nugget = nugget.start(name, image, handles[:], {bytes, .Write})
}

// Asks one question and reads the blocks it takes. False, and says why, without an answer.
files_ask :: proc "contextless" (r: ^Volume_Reader, step: files.Step) -> bool {
	s := r.shared
	s.step = step
	end := arch.tsc_us() + FILES_US
	asking: for !nugget.has_ended(r.nugget) {
		thread.raise(&r.asked)
		if !thread.wait(&r.answered, end) || nugget.has_ended(r.nugget) {
			break
		}
		#partial switch intrinsics.atomic_load(&s.step) {
		case .Done: return true
		case .Disk: s.disk_ok = b32(files_disk(s, bool(s.disk_write), s.disk_first, s.disk_blocks, s.disk_into))
		case:       break asking
		}
	}
	// A new one, as the next answer of this one could be to an old question.
	nugget.stop(r.nugget)
	r.asked, r.answered = {}, {}
	nugget.restart(r.nugget)
	screen.out_puts("The ")
	screen.out_puts(r.name)
	screen.out_puts(" nugget failed and was started again\n")
	return false
}

files_disk :: proc "contextless" (s: ^files.Shared, write: bool, first: u64, blocks, into: u32) -> bool {
	p := g_partition
	size := p.last_block - p.first_block + 1
	if first >= size || u64(blocks) > size - first || into % 512 != 0 ||
	   u64(into) + u64(blocks) * u64(p.block_size) > files.DATA_BYTES {
		return false
	}
	if write {
		return block.write(g_number, p, first, blocks, &s.data.bytes[into])
	}
	return block.read(p.disk, p.first_block + first, blocks, &s.data.bytes[into])
}

// Opens what `<partition> [path]` names, leaving g_reader at the nugget that knows the volume. A
// space would split the path, so '*', which no such file name may hold, is typed for it.
path_open :: proc "contextless" (args: []string, missing_is_good := false) -> bool {
	partition_choose(args[0]) or_return
	for &r in g_readers {
		path_set(&r, args[1] if len(args) > 1 else "")
		if !files_ask(&r, .Open) {
			return false
		}
		if r.shared.error != .No_Volume {
			break
		}
	}
	error := g_reader.shared.error
	return (missing_is_good && error == .Not_Found) || files_good(error)
}

partition_choose :: proc "contextless" (text: string) -> bool {
	number, number_ok := parse_u64(text, 10)
	partition, there := block.partition_at(number)
	if !number_ok || !there {
		screen.out_puts("No such partition\n")
		return false
	}
	g_partition, g_number = partition, number
	return true
}

path_set :: proc "contextless" (r: ^Volume_Reader, path: string) {
	g_reader = r
	s := r.shared
	s.block_size = g_partition.block_size
	s.blocks = g_partition.last_block - g_partition.first_block + 1
	length := copy(s.path[:], path)
	s.path_count = u32(length)
	for &c in s.path[:length] {
		if c == '*' {
			c = ' '
		}
	}
}

// True without an error; otherwise says what it is.
files_good :: proc "contextless" (error: files.Error) -> bool {
	switch error {
	case .None:      return true
	case .Refused:   screen.out_puts("No file can be written there, or not with that name\n")
	case .Exists:    screen.out_puts("Something has that name already\n")
	case .Not_Empty: screen.out_puts("The directory is not empty\n")
	case .Full:      screen.out_puts("The volume is full\n")
	case .No_Volume: screen.out_puts("No FAT32 or exFAT volume there\n")
	case .Not_Found: screen.out_puts("Not found\n")
	case .Broken:    screen.out_puts("The volume is damaged or the disk failed\n")
	}
	return false
}

// Begins to save a file on a partition of ours. What was there stays until save_end.
save_begin :: proc "contextless" (partition: block.Partition, number: u64, path: string) -> files.Error {
	if !block.is_writable(partition) {
		return .Refused
	}
	g_partition, g_number = partition, number
	path_set(&g_readers[1], path) // only exFAT is ever written
	g_reader.shared.date = screen.clock_date()
	g_saved, g_save_error = 0, .None
	return save_ask(.Create)
}

// False if the file cannot be saved any more. save_end says why.
save_add :: proc "contextless" (data: []u8) -> bool {
	s := g_reader.shared
	for done := 0; done < len(data) && g_save_error == .None; {
		n := copy(s.data.bytes[g_saved:files.FILE_BYTES], data[done:])
		done += n
		g_saved += n
		if g_saved == files.FILE_BYTES {
			save_piece()
		}
	}
	return g_save_error == .None
}

save_piece :: proc "contextless" () {
	g_reader.shared.count = u32(g_saved)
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
	return g_save_error if g_save_error != .None else error
}

save_ask :: proc "contextless" (step: files.Step) -> files.Error {
	return g_reader.shared.error if files_ask(g_reader, step) else .Broken
}

monitor_ls :: proc "contextless" (args: []string) {
	if len(args) < 1 || len(args) > 2 {
		screen.out_puts("Usage: ls <partition> [path], with * for a space\n")
		return
	}
	thread.mutex_lock(&g_files_mutex)
	defer thread.mutex_unlock(&g_files_mutex)
	if !path_open(args) {
		return
	}
	s := g_reader.shared
	if !s.is_directory {
		screen.out_puts("Not a directory\n")
		return
	}
	for files_ask(g_reader, .Next) {
		if s.error != .None {
			if s.error != .Not_Found {
				screen.out_puts("The directory is damaged or the disk failed\n")
			}
			return
		}
		screen.out_puts("  ")
		if s.is_directory {
			screen.out_puts("dir")
		} else {
			screen.out_put_u64(s.size)
		}
		screen.out_puts("  ")
		for c in s.name[:min(s.name_count, len(s.name))] {
			if c & 0xC0 != 0x80 { // one '?' for a character of several bytes
				screen.out_putc(c if c >= 0x20 && c <= 0x7E else '?')
			}
		}
		screen.out_putc('\n')
	}
}

monitor_cat :: proc "contextless" (args: []string) {
	if len(args) != 2 {
		screen.out_puts("Usage: cat <partition> <path>, with * for a space\n")
		return
	}
	thread.mutex_lock(&g_files_mutex)
	defer thread.mutex_unlock(&g_files_mutex)
	if !path_open(args) {
		return
	}
	s := g_reader.shared
	if s.is_directory {
		screen.out_puts("That is a directory\n")
		return
	}
	size := s.size
	s.offset, s.count = 0, CAT_BYTES_MOST
	if !files_ask(g_reader, .Read) {
		return
	}
	last := u8('\n')
	for c in s.data.bytes[:min(s.count, CAT_BYTES_MOST)] {
		if c == '\r' { // of a CR LF
			continue
		}
		last = c if c == '\n' || c == '\t' || (c >= 0x20 && c <= 0x7E) else '.'
		screen.out_putc(last)
	}
	if s.error != .None {
		screen.out_puts("\nRead failed: the file is damaged or the disk failed\n")
	} else if last != '\n' {
		screen.out_putc('\n')
	}
	if s.error == .None && size > CAT_BYTES_MOST {
		screen.out_puts("(stopped at 64 KiB)\n")
	}
}
