package tests

import "core:mem"
import "core:slice"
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
