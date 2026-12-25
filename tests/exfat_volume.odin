package tests

import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"
import "../userspace/lib/ipc"
import "../userspace/programs/exfat"

// An exFAT volume in memory, which the service reads and writes as it does a disk.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification

EX_SECTOR   :: 512
EX_CLUSTER  :: 2 * EX_SECTOR
EX_FAT      :: 24 // sectors
EX_HEAP     :: 40
EX_CLUSTERS :: 1100
EX_SECTORS  :: EX_HEAP + EX_CLUSTERS * 2
#assert((EX_CLUSTERS + 2) * 4 <= (EX_HEAP - EX_FAT) * EX_SECTOR && EX_SECTORS * EX_SECTOR >= 1 << 20)
EX_BITMAP   :: 2 // clusters
EX_UPCASE   :: 3
EX_ROOT     :: 4

Ex_Disk :: struct {
	bytes: []u8,
	start: ipc.Start, // has the clock
}

g_ex: ^Ex_Disk

ex_move :: proc "contextless" (op: ipc.Block_Op, first: u64, count: u32, at: int) -> bool {
	if first + u64(count) > EX_SECTORS {
		return false
	}
	disk, memory := g_ex.bytes[first * EX_SECTOR:][:count * EX_SECTOR], exfat.s.data.bytes[at:][:count * EX_SECTOR]
	if op == .Read {
		copy(memory, disk)
	} else {
		copy(disk, memory)
	}
	return true
}

// An empty volume, with a service that knows nothing yet.
ex_make :: proc(t: ^testing.T) {
	g_ex, exfat.s = new(Ex_Disk), new(ipc.Block_Channel)
	g_ex.bytes = make([]u8, EX_SECTORS * EX_SECTOR)
	g_ex.start.clock = {khz = 1_000_000, unix_start = 1_800_000_000}
	disk := g_ex.bytes
	b := exfat.Boot_Sector {
		volume_length = EX_SECTORS, fat_offset = EX_FAT, fat_length = EX_HEAP - EX_FAT, heap_offset = EX_HEAP, clusters = EX_CLUSTERS,
		root_cluster = EX_ROOT, revision = 0x100, sector_shift = 9, cluster_shift = 1, fats = 1, signature = exfat.BOOT_SIGNATURE, percent_in_use = 0xFF,
	}
	copy(b.name[:], exfat.FILE_SYSTEM_NAME)
	copy(disk, slice.bytes_from_ptr(&b, size_of(b)))
	sum := u32(0)
	for byte, i in disk[:11 * EX_SECTOR] {
		if i != 106 && i != 107 && i != 112 {
			sum = exfat.sum_32(sum, byte)
		}
	}
	slice.fill(slice.reinterpret([]u32, disk[11 * EX_SECTOR:][:EX_SECTOR]), sum)
	copy(disk[12 * EX_SECTOR:], disk[:12 * EX_SECTOR])

	table := ex_table(disk)
	table[0], table[1] = 0xFFFF_FFF8, exfat.ENTRY_END
	table[EX_BITMAP], table[EX_UPCASE], table[EX_ROOT] = exfat.ENTRY_END, exfat.ENTRY_END, exfat.ENTRY_END
	ex_cluster(disk, EX_BITMAP)[0] = 0b111

	upcase: [30]u16 // all but a to z are their own
	upcase[0], upcase[1] = exfat.UPCASE_RUN, 'a'
	for i in 0 ..< u16(26) {
		upcase[2 + i] = 'A' + i
	}
	upcase[28], upcase[29] = exfat.UPCASE_RUN, 0xFFFF - 'z'
	bytes := slice.to_bytes(upcase[:])
	copy(ex_cluster(disk, EX_UPCASE), bytes)
	sum = 0
	for byte in bytes {
		sum = exfat.sum_32(sum, byte)
	}
	root := slice.reinterpret([]exfat.Upcase_Entry, ex_cluster(disk, EX_ROOT))
	root[0] = {type = exfat.TYPE_BITMAP, first = EX_BITMAP, bytes = (EX_CLUSTERS + 7) / 8}
	root[1] = {type = exfat.TYPE_UPCASE, first = EX_UPCASE, bytes = u64(len(bytes)), checksum = sum}
	ex_restart(t)
}

ex_delete :: proc() {
	delete(g_ex.bytes)
	free(g_ex)
	free(exfat.s)
	g_ex, exfat.s, exfat.g_move, ipc.g_start = nil, nil, ipc.block_move, nil
}

// What a service that starts anew finds.
ex_restart :: proc(t: ^testing.T) {
	mem.zero_item(exfat.s)
	exfat.s.block_size, exfat.s.blocks = EX_SECTOR, EX_SECTORS
	exfat.g_move, ipc.g_start = ex_move, &g_ex.start
	exfat.g_volume, exfat.g_taken, exfat.g_new, exfat.g_looking = {}, {}, {}, -1
	mem.zero_item(&exfat.g_drafts)
	mem.zero_item(&exfat.g_dirs)
	testing.expect_value(t, exfat.volume_open(), ipc.Fs_Error.None)
	testing.expect(t, exfat.upcase_open())
}

ex_table :: proc(disk: []u8) -> []u32 {
	return slice.reinterpret([]u32, disk[EX_FAT * EX_SECTOR:][:(EX_CLUSTERS + 2) * 4])
}

ex_cluster :: proc(disk: []u8, cluster: u32) -> []u8 {
	return disk[EX_HEAP * EX_SECTOR + int(cluster - 2) * EX_CLUSTER:][:EX_CLUSTER]
}

// One request of a client, as ipc hands it on.
ex_call :: proc(client: int, c: ^ipc.Fs_Channel, op: ipc.Fs_Op, path := "", name := "") -> ipc.Fs_Error {
	return exfat.request_handle(client, c, op, path, name)
}

// Writes a whole file of that many letters.
ex_write :: proc(t: ^testing.T, client: int, path: string, letter: u8, size: int) {
	c := new(ipc.Fs_Channel, context.temp_allocator)
	testing.expect_value(t, ex_call(client, c, .Create, path), ipc.Fs_Error.None)
	for done := 0; done < size; {
		c.count = u32(min(size - done, ipc.FILE_BYTES))
		slice.fill(c.data.bytes[:c.count], letter)
		done += int(c.count)
		testing.expect_value(t, ex_call(client, c, .Write), ipc.Fs_Error.None)
	}
	testing.expect_value(t, ex_call(client, c, .Keep), ipc.Fs_Error.None)
}

// What is not open any more is an error, and never looks like the end of a file or folder.
@(test)
exfat_says_what_is_not_open :: proc(t: ^testing.T) {
	ex_make(t)
	defer ex_delete()
	SIZE :: 100_000
	ex_write(t, 0, "a", 'a', SIZE)
	ex_write(t, 0, "empty", 0, 0)
	testing.expect_value(t, ex_call(0, new(ipc.Fs_Channel, context.temp_allocator), .Make_Directory, "folder"), ipc.Fs_Error.None)

	c := new(ipc.Fs_Channel, context.temp_allocator)
	read :: proc(c: ^ipc.Fs_Channel, offset: u64) -> (u32, ipc.Fs_Error) {
		c.offset, c.count = offset, ipc.FILE_BYTES
		error := ex_call(1, c, .Read)
		return c.count if error == .None else 0, error
	}
	expect :: proc(t: ^testing.T, count: u32, error: ipc.Fs_Error, count_wanted: u32, wanted: ipc.Fs_Error, loc := #caller_location) {
		testing.expect_value(t, error, wanted, loc)
		testing.expect_value(t, count, count_wanted, loc)
	}
	for op in ([]ipc.Fs_Op{.Read, .Next, .Write, .Patch, .Keep, .Forget}) {
		testing.expect_value(t, ex_call(1, c, op), ipc.Fs_Error.Not_Open)
	}
	testing.expect_value(t, ex_call(1, c, .Open, "a"), ipc.Fs_Error.None)
	n, error := read(c, 0)
	expect(t, n, error, ipc.FILE_BYTES, .None)
	n, error = read(c, SIZE)
	expect(t, n, error, 0, .None) // its end

	// A new service opens it again, as it is the same.
	ex_restart(t)
	n, error = read(c, ipc.FILE_BYTES)
	expect(t, n, error, 0, .Not_Open)
	testing.expect_value(t, ex_call(1, c, .Reopen, "a"), ipc.Fs_Error.None)
	n, error = read(c, ipc.FILE_BYTES)
	expect(t, n, error, SIZE - ipc.FILE_BYTES, .None)

	// One in its place at the same time and with the same size is another, also after a second one.
	for letter in ([]u8{'b', 'c'}) {
		ex_write(t, 0, "a", letter, SIZE)
		n, error = read(c, ipc.FILE_BYTES)
		expect(t, n, error, 0, .Not_Open)
		testing.expect_value(t, ex_call(1, c, .Reopen, "a"), ipc.Fs_Error.Not_Open)
	}
	ex_restart(t)
	testing.expect_value(t, ex_call(1, c, .Reopen, "a"), ipc.Fs_Error.Not_Open)
	n, error = read(c, 0)
	expect(t, n, error, 0, .Not_Open)
	testing.expect_value(t, ex_call(1, c, .Open, "a"), ipc.Fs_Error.None)
	testing.expect_value(t, ex_call(0, c, .Remove, "a"), ipc.Fs_Error.None)
	n, error = read(c, 0)
	expect(t, n, error, 0, .Not_Open)

	// An empty file and an empty folder are open too.
	testing.expect_value(t, ex_call(1, c, .Open, "empty"), ipc.Fs_Error.None)
	n, error = read(c, 0)
	expect(t, n, error, 0, .None)
	testing.expect_value(t, ex_call(1, c, .Open, "folder"), ipc.Fs_Error.None)
	testing.expect_value(t, ex_call(1, c, .Next), ipc.Fs_Error.Not_Found)
	free_all(context.temp_allocator)
}

// -- Another look at the volume, that has nothing of the service --

Ex_Found :: struct {
	path:         string,
	first:        u32,
	size:         u64,
	is_directory: bool,
	data:         []u8, // of a file
}

// What there is, and how the bitmap compares with what the names lead to. In temporary memory.
Ex_Report :: struct {
	found:   [dynamic]Ex_Found,
	uses:    [EX_CLUSTERS + 2]int, // names that lead to each cluster
	leaked:  int, // clusters that are taken, and nothing leads there
	missing: int, // those that something leads to, but which are free
	shared:  int, // those that more than one thing leads to
	broken:  int, // sets and chains that make no sense
	dirty:   bool,
}

ex_look :: proc(disk: []u8) -> ^Ex_Report {
	r := new(Ex_Report, context.temp_allocator)
	r.found = make([dynamic]Ex_Found, context.temp_allocator)
	r.dirty = (^exfat.Boot_Sector)(raw_data(disk)).flags & exfat.FLAGS_DIRTY != 0
	r.uses[EX_BITMAP], r.uses[EX_UPCASE] = 1, 1
	ex_look_folder(r, disk, "", EX_ROOT, 0, false)
	bitmap := ex_cluster(disk, EX_BITMAP)
	for count, cluster in r.uses[2:] {
		taken := bitmap[cluster / 8] >> uint(cluster % 8) & 1 != 0
		r.leaked += int(taken && count == 0)
		r.missing += int(!taken && count > 0)
		r.shared += int(count > 1)
	}
	return r
}

@(private="file")
ex_look_folder :: proc(r: ^Ex_Report, disk: []u8, above: string, first: u32, size: u64, contiguous: bool) {
	if strings.count(above, "/") > 8 {
		r.broken += 1
		return
	}
	entries := ex_look_chain(r, disk, first, size, contiguous, above == "")
	for at := 0; at + 32 <= len(entries) && entries[at] != 0; at += 32 {
		if entries[at] != exfat.TYPE_FILE {
			continue
		}
		file := (^exfat.File_Entry)(&entries[at])
		length := (1 + int(file.secondary)) * 32
		if at + length > len(entries) {
			r.broken += 1
			continue
		}
		set := entries[at:][:length]
		stream := (^exfat.Stream_Entry)(&set[32])
		if exfat.set_sum(set) != file.checksum || stream.type != exfat.TYPE_STREAM {
			r.broken += 1
			continue
		}
		name := make([]u8, int(stream.name_length), context.temp_allocator)
		for &c, i in name { // only ASCII
			c = set[64 + i / 15 * 32 + 2 + i % 15 * 2]
		}
		f := Ex_Found {
			path         = strings.concatenate({above, string(name)}, context.temp_allocator),
			first        = stream.first,
			size         = stream.bytes,
			is_directory = file.attributes & exfat.ATTR_DIRECTORY != 0,
		}
		is_whole := stream.flags & exfat.FLAG_NO_FAT_CHAIN != 0
		if f.is_directory {
			ex_look_folder(r, disk, strings.concatenate({f.path, "/"}, context.temp_allocator), f.first, f.size, is_whole)
		} else {
			f.data = ex_look_chain(r, disk, f.first, f.size, is_whole, false)
			slice.zero(f.data[min(stream.valid_bytes, u64(len(f.data))):])
		}
		append(&r.found, f)
		at += length - 32
	}
}

// All bytes of a file or folder, in memory of their own.
@(private="file")
ex_look_chain :: proc(r: ^Ex_Report, disk: []u8, first: u32, size: u64, contiguous, is_root: bool) -> []u8 {
	data := make([dynamic]u8, context.temp_allocator)
	table := ex_table(disk)
	at := first
	for is_root || u64(len(data)) < size {
		if at < 2 || at >= EX_CLUSTERS + 2 || len(data) > len(disk) {
			r.broken += 1
			break
		}
		r.uses[at] += 1
		append(&data, ..ex_cluster(disk, at))
		if is_root && table[at] == exfat.ENTRY_END {
			break
		}
		at = at + 1 if contiguous else table[at]
	}
	return data[:] if is_root else data[:min(u64(len(data)), size)]
}

ex_find :: proc(r: ^Ex_Report, path: string) -> (f: Ex_Found, ok: bool) {
	for one in r.found {
		if one.path == path {
			return one, true
		}
	}
	return
}

// Whether there is a file of that many letters, and of nothing else.
ex_has :: proc(r: ^Ex_Report, path: string, letter: u8, size: int) -> bool {
	f, ok := ex_find(r, path)
	if !ok || len(f.data) != size {
		return false
	}
	for b in f.data {
		if b != letter {
			return false
		}
	}
	return true
}

ex_expect_sound :: proc(t: ^testing.T, r: ^Ex_Report, what: string, loc := #caller_location) {
	is_sound := r.leaked == 0 && r.missing == 0 && r.shared == 0 && r.broken == 0
	testing.expectf(t, is_sound, "%s: %d clusters leaked, %d missing, %d shared, %d broken", what, r.leaked, r.missing, r.shared, r.broken, loc = loc)
}

// What is written below a folder keeps that folder where it is.
@(test)
exfat_keeps_the_folder_of_a_file_being_written :: proc(t: ^testing.T) {
	ex_make(t)
	defer ex_delete()
	a, b := new(ipc.Fs_Channel, context.temp_allocator), new(ipc.Fs_Channel, context.temp_allocator)
	for path in ([]string{"videos", "videos/deep", "other"}) {
		testing.expect_value(t, ex_call(0, a, .Make_Directory, path), ipc.Fs_Error.None)
	}
	testing.expect_value(t, ex_call(1, b, .Create, "videos/deep/a"), ipc.Fs_Error.None)
	b.count = 1000
	slice.fill(b.data.bytes[:b.count], 'v')
	testing.expect_value(t, ex_call(1, b, .Write), ipc.Fs_Error.None)
	for path in ([]string{"videos", "VIDEOS", "videos/deep", "videos/deep/a"}) {
		testing.expect_value(t, ex_call(0, a, .Rename, path, "new"), ipc.Fs_Error.Busy)
		testing.expect_value(t, ex_call(0, a, .Move, path, "other/new"), ipc.Fs_Error.Busy)
	}
	testing.expect_value(t, ex_call(0, a, .Remove, "videos/deep"), ipc.Fs_Error.Busy) // though it looks empty
	testing.expect_value(t, ex_call(0, a, .Rename, "other", "video"), ipc.Fs_Error.None) // a name that only begins like it
	testing.expect_value(t, ex_call(1, b, .Keep), ipc.Fs_Error.None)
	r := ex_look(g_ex.bytes)
	testing.expect(t, ex_has(r, "videos/deep/a", 'v', 1000))
	ex_expect_sound(t, r, "after it")
	testing.expect_value(t, ex_call(0, a, .Rename, "videos", "new"), ipc.Fs_Error.None)
	free_all(context.temp_allocator)
}
