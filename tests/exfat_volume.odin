package tests

import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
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
	bytes:           []u8,
	start:           ipc.Start, // has the clock
	moves:           int, // so far
	log: Ex_Log,
	bad_from, bad_to: int, // of those, the ones that the disk refuses
}

g_ex: ^Ex_Disk

ex_move :: proc "contextless" (op: ipc.Block_Op, first: u64, count: u32, at: int) -> bool {
	g_ex.moves += 1
	if first + u64(count) > EX_SECTORS || (g_ex.moves > g_ex.bad_from && g_ex.moves <= g_ex.bad_to) {
		return false
	}
	disk, memory := g_ex.bytes[first * EX_SECTOR:][:count * EX_SECTOR], exfat.s.data.bytes[at:][:count * EX_SECTOR]
	if op == .Read {
		copy(memory, disk)
		return true
	}
	copy(disk, memory)
	if log := &g_ex.log; log.on {
		log.flushes += 1 if count == 0 else 0
		for i in 0 ..< u64(count) {
			if log.count == len(log.writes) {
				return false
			}
			log.writes[log.count] = {first + i, log.flushes}
			copy(log.kept[log.count][:], disk[i * EX_SECTOR:][:EX_SECTOR])
			log.count += 1
		}
	}
	return true
}

// What was written, one for each sector.
Ex_Log :: struct {
	on:      bool,
	flushes: int,
	count:   int,
	writes:  [1024]Disk_Write,
	kept:    [1024][EX_SECTOR]u8,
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
	exfat.g_volume, exfat.g_taken, exfat.g_new, exfat.g_free, exfat.g_looking = {}, {}, {}, {}, -1
	if exfat.g_check.on {
		exfat.g_free.is_known = false
		exfat.lost_forget()
		exfat.g_check_memory(raw_data(exfat.g_check.seen), 0)
	}
	exfat.g_check.on, exfat.g_check_bytes = false, exfat.CHECK_BYTES
	exfat.g_check_memory = proc "contextless" (at: rawptr, bytes: int) -> rawptr {
		@(static) memory: [3][exfat.FOUND_FILES]u64
		@(static) taken: [3]bool
		for &one, i in memory {
			if at == &one {
				taken[i] = false
				return nil
			}
			if at == nil && !taken[i] && bytes <= size_of(one) {
				taken[i], one = true, {}
				return &one
			}
		}
		return nil
	}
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

// A main boot sector that cannot be read is like a damaged one: its backup is good enough to read the files.
@(test)
exfat_opens_by_its_backup :: proc(t: ^testing.T) {
	ex_make(t)
	defer ex_delete()
	ex_write(t, 0, "a", 'a', 3000)
	unreadable :: proc() -> ipc.Fs_Error {
		g_ex.moves, g_ex.bad_from, g_ex.bad_to = 0, 0, 1
		exfat.g_volume = {}
		return exfat.volume_open()
	}
	testing.expect_value(t, unreadable(), ipc.Fs_Error.None)
	c := new(ipc.Fs_Channel, context.temp_allocator)
	testing.expect_value(t, ex_call(0, c, .Open, "a"), ipc.Fs_Error.None)
	c.count = ipc.FILE_BYTES
	testing.expect_value(t, ex_call(0, c, .Read), ipc.Fs_Error.None)
	testing.expect(t, c.count == 3000 && c.data.bytes[0] == 'a' && c.data.bytes[2999] == 'a')
	before := slice.clone(g_ex.bytes, context.temp_allocator)
	testing.expect_value(t, ex_call(0, c, .Create, "b"), ipc.Fs_Error.Refused)
	testing.expect_value(t, ex_call(0, c, .Remove, "a"), ipc.Fs_Error.Refused)
	testing.expect(t, slice.equal(before, g_ex.bytes), "nothing is written")

	// With two tables only the main sector says which one counts.
	b := (^exfat.Boot_Sector)(raw_data(g_ex.bytes))
	b.fats, b.clusters, b.fat_length = 2, 1000, 8
	sum := u32(0)
	for byte, i in g_ex.bytes[:11 * EX_SECTOR] {
		if i != 106 && i != 107 && i != 112 {
			sum = exfat.sum_32(sum, byte)
		}
	}
	slice.fill(slice.reinterpret([]u32, g_ex.bytes[11 * EX_SECTOR:][:EX_SECTOR]), sum)
	copy(g_ex.bytes[12 * EX_SECTOR:], g_ex.bytes[:12 * EX_SECTOR])
	testing.expect_value(t, unreadable(), ipc.Fs_Error.Broken)
	testing.expect_value(t, exfat.volume_open(), ipc.Fs_Error.None) // when it can be read
	slice.fill(g_ex.bytes[:24 * EX_SECTOR], 0)
	testing.expect_value(t, unreadable(), ipc.Fs_Error.Broken) // nobody knows what it is
	testing.expect_value(t, exfat.volume_open(), ipc.Fs_Error.No_Volume)
	free_all(context.temp_allocator)
}

// From wherever a read begins: only its ends need sectors that are fetched alone.
@(test)
exfat_reads_from_anywhere :: proc(t: ^testing.T) {
	ex_make(t)
	defer ex_delete()
	SIZE :: 200_000
	dice: Dice
	want := make([]u8, SIZE, context.temp_allocator)
	for &b in want {
		b = u8(roll(&dice, 256))
	}
	c := new(ipc.Fs_Channel, context.temp_allocator)
	testing.expect_value(t, ex_call(0, c, .Create, "a"), ipc.Fs_Error.None)
	for done := 0; done < SIZE; {
		c.count = u32(copy(c.data.bytes[:], want[done:]))
		done += int(c.count)
		testing.expect_value(t, ex_call(0, c, .Write), ipc.Fs_Error.None)
	}
	testing.expect_value(t, ex_call(0, c, .Keep), ipc.Fs_Error.None)
	testing.expect_value(t, ex_call(0, c, .Open, "a"), ipc.Fs_Error.None)
	for round in 0 ..< 1000 {
		offset := roll(&dice, SIZE)
		length := ipc.FILE_BYTES if round % 2 == 0 else roll(&dice, ipc.FILE_BYTES)
		part := want[offset:min(offset + length, SIZE)]
		c.offset, c.count = u64(offset), 1
		testing.expect_value(t, ex_call(0, c, .Read), ipc.Fs_Error.None) // it knows the way to there
		c.offset, c.count = u64(offset), u32(length)
		g_ex.moves = 0
		testing.expect_value(t, ex_call(0, c, .Read), ipc.Fs_Error.None)
		testing.expectf(t, slice.equal(c.data.bytes[:c.count], part), "another part of %d from %d on", length, offset)
		// All clusters follow each other: the two ends, one between them that moves up and one behind that, and two for the table
		testing.expectf(t, g_ex.moves <= 6, "%d requests for %d bytes from %d on", g_ex.moves, len(part), offset)
	}
	free_all(context.temp_allocator)
}

// A name of 255 units can have three times as many bytes, and is one like all others.
@(test)
exfat_takes_the_longest_names :: proc(t: ^testing.T) {
	ex_make(t)
	defer ex_delete()
	c := new(ipc.Fs_Channel, context.temp_allocator)
	han := strings.repeat("漢", 255, context.temp_allocator)
	trees := strings.concatenate({strings.repeat("🎄", 127, context.temp_allocator), "a"}, context.temp_allocator) // two units each
	ex_write(t, 0, han, 'h', 100)
	testing.expect_value(t, ex_call(0, c, .Make_Directory, trees), ipc.Fs_Error.None)
	inside := strings.concatenate({trees, "/a"}, context.temp_allocator)
	ex_write(t, 0, inside, 't', 200)
	testing.expect_value(t, ex_call(0, c, .Rename, inside, han), ipc.Fs_Error.Refused) // its path would have 1275 bytes
	testing.expect_value(t, ex_call(0, c, .Rename, inside, han[:3 * 100]), ipc.Fs_Error.None)
	for too_long in ([]string{strings.concatenate({han, "a"}, context.temp_allocator), strings.concatenate({trees, "a"}, context.temp_allocator)}) {
		testing.expect_value(t, ex_call(0, c, .Create, too_long), ipc.Fs_Error.Refused)
		testing.expect_value(t, ex_call(0, c, .Rename, han, too_long), ipc.Fs_Error.Refused)
		testing.expect_value(t, ex_call(0, c, .Open, too_long), ipc.Fs_Error.Not_Found)
	}
	other := strings.concatenate({strings.repeat("字", 254, context.temp_allocator), "b"}, context.temp_allocator)
	testing.expect_value(t, ex_call(0, c, .Rename, han, other), ipc.Fs_Error.None)

	testing.expect_value(t, ex_call(0, c, .Open), ipc.Fs_Error.None)
	for wanted in ([]string{trees, other}) {
		testing.expect_value(t, ex_call(0, c, .Next), ipc.Fs_Error.None)
		name := strings.clone(string(c.name[:c.name_count]), context.temp_allocator)
		testing.expect_value(t, name, wanted)
		offset := c.offset
		testing.expect_value(t, ex_call(0, new(ipc.Fs_Channel, context.temp_allocator), .Open, name), ipc.Fs_Error.None)
		testing.expect_value(t, ex_call(0, c, .Open), ipc.Fs_Error.None)
		c.offset = offset
	}
	testing.expect_value(t, ex_call(0, c, .Next), ipc.Fs_Error.Not_Found)

	// Folders within each other whose path nobody here could say are still looked through.
	deep := trees
	for _ in 0 ..< 3 {
		deep = strings.concatenate({deep, "/", trees}, context.temp_allocator)
		testing.expect_value(t, ex_call(0, c, .Make_Directory, deep), ipc.Fs_Error.None)
	}
	r, _ := ck_run(t, g_ex.bytes)
	testing.expect_value(t, r.damaged, 0)
	testing.expect_value(t, r.lost, 0)
	free_all(context.temp_allocator)
}

@(test)
names_are_cut_by_units :: proc(t: ^testing.T) {
	into: [ipc.NAME_BYTES_MOST]u8
	testing.expect_value(t, ipc.name_numbered(&into, "a.txt", 1), "a.txt")
	testing.expect_value(t, ipc.name_numbered(&into, "a.b.txt", 12), "a.b-12.txt")
	testing.expect_value(t, ipc.name_numbered(&into, ".hidden", 2), ".hidden-2")
	testing.expect_value(t, ipc.name_cut("a🎄b", 2), "a") // never half of one
	testing.expect_value(t, ipc.name_cut("a🎄b", 3), "a🎄")
	texts := []string{"a", "漢", "🎄", "é"}
	for letter in texts {
		for ending in ([]string{"", ".txt", ".漢"}) {
			for count in 100 ..= 260 {
				if count * ipc.name_units(letter) + ipc.name_units(ending) > ipc.NAME_UNITS_MOST {
					break
				}
				name := strings.concatenate({strings.repeat(letter, count, context.temp_allocator), ending}, context.temp_allocator)
				for room in ([]int{0, 4}) {
					for number in ([]int{1, 2, 999}) {
						got := ipc.name_numbered(&into, name, number, room)
						units := ipc.name_units(got) + room
						testing.expectf(t, units <= ipc.NAME_UNITS_MOST && utf8.valid_string(got) && strings.has_suffix(got, ending), "%q", got)
						testing.expect(t, units >= min(ipc.NAME_UNITS_MOST - 1, ipc.name_units(name) + room)) // no more than has to be
					}
				}
			}
		}
	}
	long := strings.concatenate({".", strings.repeat("x", 254, context.temp_allocator)}, context.temp_allocator)
	testing.expect_value(t, ipc.name_units(ipc.name_numbered(&into, strings.concatenate({"a", long[:254]}, context.temp_allocator), 2)), 255)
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

// Has a file or folder at the top say that its clusters are in a row, as other systems do, and the table say nothing.
ex_contiguous :: proc(t: ^testing.T, name: string) {
	root := ex_cluster(g_ex.bytes, EX_ROOT)
	for at := 0; root[at] != 0; at += 32 {
		if root[at] != exfat.TYPE_FILE {
			continue
		}
		file := (^exfat.File_Entry)(&root[at])
		set := root[at:][:(1 + int(file.secondary)) * 32]
		stream := (^exfat.Stream_Entry)(&set[32])
		if int(stream.name_length) != len(name) || set[66] != name[0] {
			continue
		}
		table := ex_table(g_ex.bytes)
		for i in 0 ..< u32((stream.bytes + EX_CLUSTER - 1) / EX_CLUSTER) {
			testing.expect(t, table[stream.first + i] == stream.first + i + 1 || table[stream.first + i] == exfat.ENTRY_END)
			table[stream.first + i] = 0
		}
		stream.flags |= exfat.FLAG_NO_FAT_CHAIN
		file.checksum = exfat.set_sum(set)
		return
	}
	testing.fail_now(t, "there is no such file")
}

// -- All kinds of changes --

Ex_Change :: struct {
	name: string,
	run:  proc(c: ^ipc.Fs_Channel), // whatever goes wrong
}

EX_A, EX_C, EX_D :: 3000, 5000, 2 * EX_CLUSTER

@(rodata)
ex_changes := [?]Ex_Change {
	{"write a new file", proc(c: ^ipc.Fs_Channel) { ex_try_write(c, "new", 70_000, .Keep) }},
	{"replace a file", proc(c: ^ipc.Fs_Channel) { ex_try_write(c, "a", 4000, .Keep) }},
	{"replace one in a row", proc(c: ^ipc.Fs_Channel) { ex_try_write(c, "c", 100, .Keep) }},
	{"forget a file", proc(c: ^ipc.Fs_Channel) { ex_try_write(c, "new", 70_000, .Forget) }},
	{"remove a file", proc(c: ^ipc.Fs_Channel) { ex_call(0, c, .Remove, "a") }},
	{"remove one in a row", proc(c: ^ipc.Fs_Channel) { ex_call(0, c, .Remove, "c") }},
	{"remove a folder", proc(c: ^ipc.Fs_Channel) { ex_call(0, c, .Remove, "empty") }},
	{"rename", proc(c: ^ipc.Fs_Channel) { ex_call(0, c, .Rename, "a", "a name that takes three entries of its own") }},
	{"rename a folder", proc(c: ^ipc.Fs_Channel) { ex_call(0, c, .Rename, "folder", "other") }},
	{"move", proc(c: ^ipc.Fs_Channel) { ex_call(0, c, .Move, "a", "folder/a") }},
	{"move a folder", proc(c: ^ipc.Fs_Channel) { ex_call(0, c, .Move, "folder", "empty/folder") }},
	{"make a folder", proc(c: ^ipc.Fs_Channel) { ex_call(0, c, .Make_Directory, "folder/new") }},
	{"make a folder larger", proc(c: ^ipc.Fs_Channel) {
		for i in 0 ..< 12 {
			path := [?]u8{'e', 'm', 'p', 't', 'y', '/', 'a' + u8(i)}
			ex_try_write(c, string(path[:]), 10, .Keep)
		}
	}},
	{"make the root larger", proc(c: ^ipc.Fs_Channel) {
		for i in 0 ..< 12 {
			path := [?]u8{'n', 'a' + u8(i)}
			ex_call(0, c, .Make_Directory, string(path[:]))
		}
	}},
	{"write at the end", proc(c: ^ipc.Fs_Channel) { ex_try_put(c, "a", EX_A, 4000) }},
	{"write at the end of one in a row", proc(c: ^ipc.Fs_Channel) { ex_try_put(c, "c", EX_C, 4000) }},
	{"write in the middle", proc(c: ^ipc.Fs_Channel) { ex_try_put(c, "a", 700, 1500) }},
	{"make a file shorter", proc(c: ^ipc.Fs_Channel) { ex_try_cut(c, "a", 1000) }},
	{"make one in a row shorter", proc(c: ^ipc.Fs_Channel) { ex_try_cut(c, "c", 1500) }},
	{"make a file empty", proc(c: ^ipc.Fs_Channel) { ex_try_cut(c, "a", 0) }},
}

ex_try_write :: proc(c: ^ipc.Fs_Channel, path: string, size: int, end: ipc.Fs_Op) {
	if ex_call(0, c, .Create, path) != .None {
		return
	}
	for done := 0; done < size; {
		c.count = u32(min(size - done, ipc.FILE_BYTES))
		slice.fill(c.data.bytes[:c.count], 'n')
		done += int(c.count)
		if ex_call(0, c, .Write) != .None {
			ex_call(0, c, .Forget)
			return
		}
	}
	ex_call(0, c, end)
}

ex_try_put :: proc(c: ^ipc.Fs_Channel, path: string, offset, size: int) {
	c.offset, c.count = u64(offset), u32(size)
	slice.fill(c.data.bytes[:size], 'n')
	ex_call(0, c, .Write_At, path)
}

ex_try_cut :: proc(c: ^ipc.Fs_Channel, path: string, size: int) {
	c.offset = u64(size)
	ex_call(0, c, .Truncate, path)
}

// The volume that all of them begin with.
ex_furnish :: proc(t: ^testing.T, c: ^ipc.Fs_Channel) {
	ex_make(t)
	ex_write(t, 0, "a", 'a', EX_A)
	ex_write(t, 0, "c", 'c', EX_C)
	ex_contiguous(t, "c")
	testing.expect_value(t, ex_call(0, c, .Make_Directory, "folder"), ipc.Fs_Error.None)
	testing.expect_value(t, ex_call(0, c, .Make_Directory, "empty"), ipc.Fs_Error.None)
	ex_write(t, 0, "folder/d", 'd', EX_D)
	ex_restart(t)
	r := ex_look(g_ex.bytes)
	ex_expect_sound(t, r, "at the start")
	testing.expect(t, !r.dirty && ex_has(r, "a", 'a', EX_A) && ex_has(r, "c", 'c', EX_C) && ex_has(r, "folder/d", 'd', EX_D))
}

// A power cut can leave a file or folder in both places. The same move once more leaves it in the new one, frees nothing
// that it has, and changes nothing else. Whoever moves it onto itself or another one gets an error as ever.
@(test)
exfat_finishes_a_move_that_was_cut :: proc(t: ^testing.T) {
	c := new(ipc.Fs_Channel)
	defer free(c)
	ex_furnish(t, c)
	defer ex_delete()
	start := slice.clone(g_ex.bytes)
	defer delete(start)
	Look :: struct {
		t:        ^testing.T,
		from, to: string,
		both:     int,
	}
	for names in ([][2]string{{"a", "folder/a"}, {"folder", "empty/folder"}}) {
		copy(g_ex.bytes, start)
		ex_restart(t)
		testing.expect_value(t, ex_call(0, c, .Move, names[0], names[0]), ipc.Fs_Error.Exists)
		testing.expect_value(t, ex_call(0, c, .Move, "a", "c"), ipc.Fs_Error.Exists)
		g_ex.log.on, g_ex.log.count, g_ex.log.flushes = true, 0, 0
		testing.expect_value(t, ex_call(0, c, .Move, names[0], names[1]), ipc.Fs_Error.None)
		g_ex.log.on = false
		l := Look{t, names[0], names[1], 0}
		ex_cuts(start, &l, proc(data: rawptr, cut: Ex_Cut) {
			l := (^Look)(data)
			before := ex_look(cut.disk)
			_, old := ex_find(before, l.from)
			_, new_one := ex_find(before, l.to)
			if old && new_one {
				l.both += 1
				copy(g_ex.bytes, cut.disk)
				ex_restart(l.t)
				c := new(ipc.Fs_Channel, context.temp_allocator)
				testing.expect_value(l.t, ex_call(0, c, .Move, l.from, l.to), ipc.Fs_Error.None)
				r := ex_look(g_ex.bytes)
				_, old = ex_find(r, l.from)
				_, new_one = ex_find(r, l.to)
				testing.expect(l.t, !old && new_one)
				testing.expect_value(l.t, [3]int{r.shared, r.missing, r.broken}, [3]int{})
				testing.expect(l.t, ex_has(r, "c", 'c', EX_C) && ex_has(r, "folder/d" if l.from == "a" else "empty/folder/d", 'd', EX_D))
				testing.expect(l.t, ex_has(r, "folder/a" if l.from == "a" else "a", 'a', EX_A))
			}
			free_all(context.temp_allocator)
		})
		testing.expect(t, l.both > 0)
	}
}

// A disk that fails anywhere in a change leaves a volume that says so, and never one that says that it is sound and is not.
@(test)
exfat_stays_dirty_after_an_error :: proc(t: ^testing.T) {
	c := new(ipc.Fs_Channel)
	defer free(c)
	ex_furnish(t, c)
	defer ex_delete()
	start := slice.clone(g_ex.bytes)
	defer delete(start)
	for change in ex_changes {
		run :: proc(t: ^testing.T, change: Ex_Change, c: ^ipc.Fs_Channel, start: []u8, from, count: int) -> (moves: int) {
			copy(g_ex.bytes, start)
			ex_restart(t)
			g_ex.moves, g_ex.bad_from, g_ex.bad_to = 0, from, from + count
			change.run(c)
			moves = g_ex.moves
			g_ex.bad_to = 0
			ex_call(0, c, .Make_Directory, "after") // the disk works again
			return
		}
		moves := run(t, change, c, start, 0, 0)
		r := ex_look(g_ex.bytes)
		ex_expect_sound(t, r, change.name)
		testing.expectf(t, !r.dirty, "%s: dirty without an error", change.name)
		for count in ([]int{1, 1 << 30}) { // one that fails once, and one that is gone
			for from in 0 ..< moves {
				run(t, change, c, start, from, count)
				r = ex_look(g_ex.bytes)
				testing.expectf(t, r.missing == 0 && r.broken == 0, "%s, move %d fails: %d clusters missing, %d broken", change.name, from, r.missing, r.broken)
				testing.expectf(t, r.dirty || r.leaked + r.shared == 0, "%s, move %d fails: clean, with %d clusters leaked, %d shared", change.name, from, r.leaked, r.shared)
				free_all(context.temp_allocator)
			}
		}
	}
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

// A client that writes a chunk again after an error gets a whole file or none.
@(test)
exfat_keeps_no_file_with_a_hole :: proc(t: ^testing.T) {
	c := new(ipc.Fs_Channel)
	defer free(c)
	ex_furnish(t, c)
	defer ex_delete()
	start := slice.clone(g_ex.bytes)
	defer delete(start)
	SIZE :: 2 * ipc.FILE_BYTES + 100
	for from := 0; ; from += 1 {
		copy(g_ex.bytes, start)
		ex_restart(t)
		g_ex.moves, g_ex.bad_from, g_ex.bad_to = 0, from, from + 1
		if ex_call(0, c, .Create, "new") == .None {
			for done := 0; done < SIZE; done += ipc.FILE_BYTES {
				for _ in 0 ..< 2 {
					c.count = u32(min(SIZE - done, ipc.FILE_BYTES))
					slice.fill(c.data.bytes[:c.count], 'a' + u8(done / ipc.FILE_BYTES))
					if ex_call(0, c, .Write) == .None {
						break
					}
				}
			}
			if ex_call(0, c, .Keep) == .None {
				f, ok := ex_find(ex_look(g_ex.bytes), "new")
				is_whole := ok && len(f.data) == SIZE
				for b, i in f.data {
					is_whole &&= b == 'a' + u8(i / ipc.FILE_BYTES)
				}
				testing.expectf(t, is_whole, "move %d fails: kept, but not what was written", from)
			}
		}
		free_all(context.temp_allocator)
		if g_ex.moves <= from {
			break
		}
	}
}

ex_free :: proc(disk: []u8) -> (count: u64) {
	bitmap := ex_cluster(disk, EX_BITMAP)
	for i in 0 ..< EX_CLUSTERS {
		count += 1 if bitmap[i / 8] >> uint(i % 8) & 1 == 0 else 0
	}
	return
}

// The room that it tells is that of the disk after all that can happen, also when the disk fails in the middle.
@(test)
exfat_knows_its_room :: proc(t: ^testing.T) {
	c := new(ipc.Fs_Channel)
	defer free(c)
	ex_furnish(t, c)
	defer ex_delete()
	start := slice.clone(g_ex.bytes)
	defer delete(start)
	expect :: proc(t: ^testing.T, c: ^ipc.Fs_Channel, what: string, from: int, loc := #caller_location) {
		testing.expect_value(t, ex_call(0, c, .Room), ipc.Fs_Error.None, loc = loc)
		testing.expect_value(t, c.size, EX_CLUSTERS * EX_CLUSTER, loc = loc)
		testing.expect_value(t, c.count, EX_CLUSTER, loc = loc)
		testing.expectf(t, c.offset == ex_free(g_ex.bytes) * EX_CLUSTER, "%s, %d: says %d free, and it is %d", what, from, c.offset / EX_CLUSTER, ex_free(g_ex.bytes), loc = loc)
	}
	for change in ex_changes {
		for from := 0; ; from += 1 { // the last time nothing fails
			copy(g_ex.bytes, start)
			ex_restart(t)
			expect(t, c, change.name, -1)
			g_ex.moves, g_ex.bad_from, g_ex.bad_to = 0, from, from + 1
			change.run(c)
			failed := g_ex.moves > from
			g_ex.bad_to = 0
			expect(t, c, change.name, from)
			if !failed {
				break
			}
		}
	}
}

// Wherever the search for room begins, it finds the only cluster that is free. Then the volume is full, and says so.
@(test)
exfat_finds_the_last_cluster :: proc(t: ^testing.T) {
	c := new(ipc.Fs_Channel)
	defer free(c)
	ex_make(t)
	defer ex_delete()
	bitmap := ex_cluster(g_ex.bytes, EX_BITMAP)
	for free in ([]u32{EX_ROOT + 1, EX_ROOT + 2, 9, 10, 500, EX_CLUSTERS - 8, EX_CLUSTERS, EX_CLUSTERS + 1}) {
		for from in u32(2) ..< EX_CLUSTERS + 2 {
			slice.fill(bitmap[:(EX_CLUSTERS + 7) / 8], 0xFF)
			bitmap[(free - 2) / 8] &~= 1 << ((free - 2) % 8)
			ex_restart(t)
			testing.expect(t, exfat.change_begin())
			exfat.g_taken.next = from
			cluster, error := exfat.cluster_take()
			testing.expectf(t, error == .None && cluster == free, "from %d: %v, %d in place of %d", from, error, cluster, free)
			_, error = exfat.cluster_take()
			testing.expect_value(t, error, ipc.Fs_Error.Full)
			exfat.change_end(.None)
		}
	}
	testing.expect_value(t, ex_call(0, c, .Room), ipc.Fs_Error.None)
	testing.expect_value(t, c.offset, 0)
	testing.expect_value(t, ex_call(0, c, .Make_Directory, "a"), ipc.Fs_Error.Full)
}

// Whoever has a file open while it changes in place goes on with the new one: it ends where that does, and nothing of
// another file is ever read, also when the disk fails in the middle.
@(test)
exfat_reads_no_other_file :: proc(t: ^testing.T) {
	reader, writer := new(ipc.Fs_Channel), new(ipc.Fs_Channel)
	defer {
		free(reader)
		free(writer)
	}
	ex_furnish(t, writer)
	defer ex_delete()
	start := slice.clone(g_ex.bytes)
	defer delete(start)
	SIZE :: 5000
	for name in ([]string{"c", "chain"}) {
		if name == "chain" { // the same, by the table
			copy(g_ex.bytes, start)
			ex_restart(t)
			ex_write(t, 0, "chain", 'c', SIZE)
			copy(start, g_ex.bytes)
		}
		for change in 0 ..< 6 {
			for from := 0; ; from += 1 { // the last time nothing fails
				copy(g_ex.bytes, start)
				ex_restart(t)
				testing.expect_value(t, ex_call(1, reader, .Open, name), ipc.Fs_Error.None)
				reader.offset, reader.count = SIZE - 10, 10 // so that it knows a cluster at the end
				testing.expect_value(t, ex_call(1, reader, .Read), ipc.Fs_Error.None)
				g_ex.moves, g_ex.bad_from, g_ex.bad_to = 0, from, from + 1
				end := SIZE
				switch change {
				case 0: ex_try_cut(writer, name, 0); end = 0
				case 1: ex_try_cut(writer, name, 1500); end = 1500
				case 2: ex_try_put(writer, name, 700, 1500)
				case 3: ex_try_put(writer, name, 4000, 4000); end = 8000
				case 4: ex_call(0, writer, .Remove, name)
				case 5: ex_try_write(writer, name, 100, .Keep)
				}
				failed := g_ex.moves > from
				g_ex.bad_to = 0
				exfat.g_taken.next = 2 // so that what is free now is the first to be taken
				ex_try_write(writer, "third", 0, .Keep)
				for round in 0 ..< 3 { // all that is left, so that whatever was free has its bytes
					path := [2]u8{'z', 'a' + u8(round)}
					if ex_call(0, writer, .Create, string(path[:])) != .None {
						break
					}
					for {
						writer.count = ipc.FILE_BYTES
						slice.fill(writer.data.bytes[:], 'X')
						if ex_call(0, writer, .Write) != .None {
							break
						}
					}
					ex_call(0, writer, .Keep)
				}
				seen := 0
				for offset := 0; offset < 9000; offset += 100 {
					reader.offset, reader.count = u64(offset), 100
					error := ex_call(1, reader, .Read)
					if error != .None {
						testing.expectf(t, failed || (change >= 4 && error == .Not_Open), "%s, change %d: %v", name, change, error)
						continue
					}
					seen += int(reader.count)
					for b in reader.data.bytes[:reader.count] {
						if b != 'c' && b != 'n' {
							testing.expectf(t, false, "%s, change %d, move %d fails: reads another file at %d", name, change, from, offset)
							break
						}
					}
				}
				testing.expectf(t, failed || seen == end || change >= 4, "%s, change %d: reads %d of %d", name, change, seen, end)
				if !failed {
					break
				}
			}
		}
	}
}

// An empty file has no clusters to know it by, but whoever has it open sees what is added, wherever it goes meanwhile.
@(test)
exfat_adds_to_an_open_empty_file :: proc(t: ^testing.T) {
	ex_make(t)
	defer ex_delete()
	reader, other, writer := new(ipc.Fs_Channel, context.temp_allocator), new(ipc.Fs_Channel, context.temp_allocator), new(ipc.Fs_Channel, context.temp_allocator)
	sees :: proc(t: ^testing.T, client: int, c: ^ipc.Fs_Channel, letter: u8, count: int, wanted := ipc.Fs_Error.None, loc := #caller_location) {
		c.offset, c.count = 0, 1000
		testing.expect_value(t, ex_call(client, c, .Read), wanted, loc)
		if wanted == .None && testing.expect_value(t, int(c.count), count, loc) {
			for b in c.data.bytes[:count] {
				testing.expect_value(t, b, letter, loc)
			}
		}
	}
	put :: proc(t: ^testing.T, c: ^ipc.Fs_Channel, path: string, letter: u8, count: int, loc := #caller_location) {
		c.offset, c.count = 0, u32(count)
		slice.fill(c.data.bytes[:count], letter)
		testing.expect_value(t, ex_call(0, c, .Write_At, path), ipc.Fs_Error.None, loc)
	}
	call :: proc(t: ^testing.T, client: int, c: ^ipc.Fs_Channel, op: ipc.Fs_Op, path: string, name := "", loc := #caller_location) {
		testing.expect_value(t, ex_call(client, c, op, path, name), ipc.Fs_Error.None, loc)
	}
	call(t, 0, writer, .Make_Directory, "folder")
	call(t, 0, writer, .Make_Directory, "twin")
	for name in ([]string{"a", "b", "folder/a", "twin/a"}) {
		ex_write(t, 0, name, 0, 0)
	}
	call(t, 1, reader, .Open, "folder/a")
	call(t, 2, other, .Open, "twin/a") // at the same number in its folder
	put(t, writer, "folder/a", 'f', 700)
	sees(t, 1, reader, 'f', 700)
	sees(t, 2, other, 0, 0)

	// Cut to nothing, and begun again
	writer.offset = 0
	call(t, 0, writer, .Truncate, "folder/a")
	sees(t, 1, reader, 0, 0)
	call(t, 0, writer, .Rename, "folder/a", "much longer than before, so that it takes another place")
	call(t, 0, writer, .Move, "folder/much longer than before, so that it takes another place", "c")
	call(t, 0, writer, .Rename, "c", "C")
	ex_write(t, 0, "folder/a", 0, 0) // where it was
	put(t, writer, "folder/a", 'x', 20)
	sees(t, 1, reader, 0, 0)
	put(t, writer, "c", 'c', 900)
	sees(t, 1, reader, 'c', 900)
	sees(t, 2, other, 0, 0)

	// One that is gone or replaced is not open, whatever comes to its place.
	call(t, 1, reader, .Open, "a")
	call(t, 2, other, .Open, "b")
	call(t, 0, writer, .Remove, "a")
	ex_write(t, 0, "d", 'd', 10)
	put(t, writer, "d", 'e', 10)
	ex_write(t, 0, "b", 0, 0)
	put(t, writer, "b", 'b', 10)
	sees(t, 1, reader, 0, 0, .Not_Open)
	sees(t, 2, other, 0, 0, .Not_Open)
	call(t, 1, reader, .Open, "")
	call(t, 0, writer, .Remove, "d")
	call(t, 1, reader, .Next, "")
	free_all(context.temp_allocator)
}

// -- Power cuts --

Ex_Cut :: struct {
	disk: []u8, // as it is after that
	at, count: int, // so many sectors of all
	how:  string,
}

// Calls `look` with every state that a power cut can leave of the changes in the log, from `start` on. A disk writes what
// comes between two flushes in any order: of that these are all beginnings, each sector alone, and all but each one.
ex_cuts :: proc(start: []u8, data: rawptr, look: proc(data: rawptr, cut: Ex_Cut)) {
	log := &g_ex.log
	disk := slice.clone(start)
	defer delete(disk)
	put :: proc(disk: []u8, i: int) {
		copy(disk[g_ex.log.writes[i].sector * EX_SECTOR:], g_ex.log.kept[i][:])
	}
	for from := 0; from < log.count; {
		to := from
		for to < log.count && log.writes[to].group == log.writes[from].group {
			to += 1
		}
		before := slice.clone(disk) // all that was flushed
		defer delete(before)
		look(data, {disk, from, log.count, "in order"})
		for i in from ..< to {
			put(disk, i)
			look(data, {disk, i + 1, log.count, "in order"})
		}
		if to - from > 1 {
			some := slice.clone(before)
			defer delete(some)
			for i in from ..< to {
				copy(some, before)
				put(some, i)
				look(data, {some, i, log.count, "alone"})
				copy(some, before)
				for other in from ..< to {
					if other != i {
						put(some, other)
					}
				}
				look(data, {some, i, log.count, "all but this"})
			}
		}
		from = to
	}
}

// Does a change with the log on, and returns what is on the disk after it.
ex_logged :: proc(t: ^testing.T, change: Ex_Change, c: ^ipc.Fs_Channel, start: []u8) -> []u8 {
	copy(g_ex.bytes, start)
	ex_restart(t)
	g_ex.log.on, g_ex.log.count, g_ex.log.flushes = true, 0, 0
	change.run(c)
	g_ex.log.on = false
	testing.expect(t, g_ex.log.count < len(g_ex.log.writes))
	return slice.clone(g_ex.bytes)
}

// The power can go after any sector: whatever is there then can be read whole, nothing that something leads to is free,
// and a volume on which anything is not as it should be says so.
@(test)
exfat_survives_power_cuts :: proc(t: ^testing.T) {
	c := new(ipc.Fs_Channel)
	defer free(c)
	ex_furnish(t, c)
	defer ex_delete()
	start := slice.clone(g_ex.bytes)
	defer delete(start)
	Look :: struct {
		t:          ^testing.T,
		start, end: []u8,
		name:       string,
		cuts, lost, both: int,
	}
	for change in ex_changes {
		end := ex_logged(t, change, c, start)
		defer delete(end)
		l := Look{t, start, end, change.name, 0, 0, 0}
		ex_cuts(start, &l, proc(data: rawptr, cut: Ex_Cut) {
			l := (^Look)(data)
			r, before, after := ex_look(cut.disk), ex_look(l.start), ex_look(l.end)
			l.cuts += 1
			l.lost += int(r.leaked > 0)
			l.both += int(r.shared > 0)
			testing.expectf(l.t, r.missing == 0 && r.broken == 0, "%s, %d of %d %s: %d clusters missing, %d broken", l.name, cut.at, cut.count, cut.how, r.missing, r.broken)
			testing.expectf(l.t, r.dirty || r.leaked + r.shared == 0, "%s, %d of %d %s: clean, with %d clusters leaked, %d shared", l.name, cut.at, cut.count, cut.how, r.leaked, r.shared)
			for f in before.found {
				_, stays := ex_find(after, f.path)
				_, there := ex_find(r, f.path)
				testing.expectf(l.t, there || !stays, "%s, %d of %d %s: %s is gone", l.name, cut.at, cut.count, cut.how, f.path)
			}
			for f in r.found {
				old, was := ex_find(before, f.path)
				new, will := ex_find(after, f.path)
				is_old := was && f.is_directory == old.is_directory && (f.is_directory || f.size == old.size)
				is_new := will && f.is_directory == new.is_directory && (f.is_directory || f.size == new.size)
				testing.expectf(l.t, is_old || is_new, "%s, %d of %d %s: %s is neither the old nor the new", l.name, cut.at, cut.count, cut.how, f.path)
				for b, i in f.data { // old, new, or in between where a file changes in place
					if (i >= len(old.data) || b != old.data[i]) && (i >= len(new.data) || b != new.data[i]) {
						testing.expectf(l.t, false, "%s, %d of %d %s: %s has something else at %d", l.name, cut.at, cut.count, cut.how, f.path, i)
						break
					}
				}
			}
			free_all(context.temp_allocator)
		})
		testing.expect(t, l.cuts > 0)
	}
}
