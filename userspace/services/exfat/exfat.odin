/*
The service of an exFAT volume, after Microsoft's specification: it reads for many clients, and
writes one whole file at a time. Services 3
*/
package exfat

import "lib:fs/fat"
import "lib:ipc"

// Where sectors are kept in the memory it shares with the disk, behind what a file is read into
TABLE_AT  :: ipc.FILE_BYTES
SECTOR_AT :: ipc.FILE_BYTES + ipc.SECTOR_BYTES_MOST
#assert(BOOT_REGION_SECTORS * ipc.SECTOR_BYTES_MOST <= ipc.FILE_BYTES)

Volume :: struct {
	using heap:  fat.Heap,
	table_start: u64, // the sector of the allocation table in use
	root:        u32,
	table_sector: u64, // the one at TABLE_AT; 0, the boot sector, means none
	table_dirty:  bool, // it is newer than the disk
	writable:    bool,
}

// A file or directory, and the place of a reader in it.
File :: struct {
	using chain:  fat.Chain, // contiguous: NoFatChain
	size:         u64, // bytes
	valid:        u64, // of those, how many have been written
	is_directory: bool,
	is_root:      bool,
	modified:     i64, // as in ipc.Fs_Channel
	modified_10ms: u8, // and how far into the two seconds that it counts in
}

g_disk: ^ipc.Block_Channel // the disk, and the memory that everything is read into
g_move := ipc.block_move // how it is read and written: tests have a disk of their own
g_volume: Volume
g_dir: Dir // what was opened last: its file, and the place in it if that is a directory
g_entry: Entry
g_dirs: [ipc.CLIENTS_MOST]Dir // what each client has open
g_sector_client: int // the client whose directory has its sector at SECTOR_AT, or -1
g_parent_slot: Dir_Slot // where the entry set of what is open is; nothing for the root
g_upcase: [0x10000]u16

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	ipc.start_open(start)
	error := ipc.Fs_Error.No_Volume
	if ipc.block_open() {
		g_disk = ipc.g_block
		error = volume_open()
		if error == .None && !upcase_open() {
			error = .Broken
		}
	}
	start.request.error = error
	ipc.request(.Ready)
	if error != .None {
		ipc.exit()
	}
	ipc.fs_serve(request_handle, proc "contextless" (client: int) {
		if draft := draft_of(client); draft != nil {
			g_sector_client = -1 // this needs SECTOR_AT, where somebody else may be in the middle of a directory
			draft_finish(draft, keep = false)
		}
		g_dirs[client] = {}
		check_cancel(client)
	})
}

// A ipc.Fs_Handler.
request_handle :: proc "contextless" (client: int, c: ^ipc.Fs_Channel, op: ipc.Fs_Op, path, name: string) -> ipc.Fs_Error {
	d := &g_dirs[client]
	if op != .Next {
		g_sector_client = -1
	}
	#partial switch op {
	case .Create, .Remove, .Rename, .Make_Directory, .Move, .Write_At, .Truncate:
		if repair_holds() {
			return .Busy
		}
	}
	draft := draft_of(client)
	switch op {
	case .None:
	case .Open, .Reopen:
		d^ = {}
		open(path) or_return
		f := &g_dir.file
		// Whatever takes the name of a file has other clusters, as those of the old one are only free after that.
		contents := u64(f.modified_10ms) << 32 | u64(f.first)
		ipc.fs_opened(c, op, {file_size(f), f.modified, contents}, f.is_directory) or_return
		d^ = g_dir
		d.is_open, d.place = true, place_of(g_parent_slot)
	case .Next:
		if !d.is_open {
			return .Not_Open
		}
		if g_sector_client != client {
			d.index = -1 // so that its sector is read again
			g_sector_client = client
		}
		if !dir_seek(d, c.offset) || !dir_next(d, &g_entry) {
			return .Broken if dir_is_broken(d) else .Not_Found
		}
		c.size, c.is_directory = file_size(&g_entry.file), b32(g_entry.file.is_directory)
		c.modified = g_entry.file.modified
		c.name_count = u32(name_utf8(&g_entry, c.name[:]))
		c.offset = u64(d.index)
	case .Read:
		if !d.is_open {
			return .Not_Open
		}
		count, ok := read(&d.file, c.offset, int(min(c.count, ipc.FILE_BYTES)))
		c.count = u32(copy(c.data.bytes[:], g_disk.data.bytes[:count]))
		return .None if ok else .Broken
	case .Write:
		count := int(min(c.count, ipc.FILE_BYTES))
		copy(g_disk.data.bytes[:], c.data.bytes[:count])
		return draft_append(draft, count) if draft != nil else .Not_Open
	case .Patch:
		return draft_patch(draft, c.offset, c.data.bytes[:min(c.count, ipc.FILE_BYTES)]) if draft != nil else .Not_Open
	case .Keep, .Forget:
		return draft_finish(draft, op == .Keep, c.modified) if draft != nil else .Not_Open
	case .Create:         return draft_create(client, path)
	case .Remove:         return remove(path)
	case .Rename:         return rename(path, name)
	case .Make_Directory: return make_directory(path, c.modified)
	case .Move:           return move(path, name)
	case .Write_At:       return write_at(path, c.offset, c.data.bytes[:min(c.count, ipc.FILE_BYTES)])
	case .Truncate:       return truncate(path, c.offset)
	case .Room:           return room(c)
	case .Check:          return check(client, c, repairs = false)
	case .Repair:         return check(client, c, repairs = true)
	}
	return .None
}

// Whoever has a file open that is gone now cannot read on: its clusters may be another's, and its place too.
readers_close :: proc "contextless" (old: File, slot: Dir_Slot) {
	for &d in g_dirs {
		if d.is_open && (d.place == place_of(slot) || old.first != 0 && d.file.first == old.first) {
			d = {}
		}
	}
}

// Whoever has a file or directory open goes along with it to another place.
readers_move :: proc "contextless" (from, to: Dir_Slot) {
	for &d in g_dirs {
		if d.is_open && d.place == place_of(from) {
			d.place = place_of(to)
		}
	}
}

file_size :: proc "contextless" (f: ^File) -> u64 {
	return 0 if f.is_directory else f.size
}

// Asks for whole sectors and waits until they are at `into` in the memory it shares with the disk.
sectors_read :: proc "contextless" (first: u64, count: u32, into: int) -> bool {
	per := g_volume.sector_size / g_disk.block_size
	return disk_move(.Read, first * u64(per), count * per, into)
}

// Finds the layout of the volume: from the main boot region, or if that is damaged or cannot be read from the backup.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#3-main-and-backup-boot-regions
volume_open :: proc "contextless" () -> ipc.Fs_Error {
	if g_disk.block_size < 512 || g_disk.block_size > ipc.SECTOR_BYTES_MOST || g_disk.block_size & (g_disk.block_size - 1) != 0 || g_disk.blocks == 0 {
		return .No_Volume
	}
	there := g_move(.Read, 0, 1, 0)
	main := (^Boot_Sector)(&g_disk.data.bytes[0]) // and then the backup
	named := there && string(main.name[:]) == FILE_SYSTEM_NAME
	// Only the main sector's flags are current, even if the rest of its region is damaged.
	second := named && main.flags & FLAGS_ACTIVE_FAT != 0
	one := main.fats == 1 // with two, only the transactions of another specification may write
	if named && region_check(0, main.sector_shift, second) {
		g_volume.writable = one
		return .None
	}
	for shift in u8(9) ..= 12 { // the backup's place depends on the sector size, which is in doubt
		if region_check(BACKUP_REGION_AT, shift, second) {
			// Which of two tables is in use, only the main sector knows. The other one may lead to the wrong clusters.
			return .None if there || main.fats == 1 else .Broken
		}
	}
	return .Broken if named || !there else .No_Volume
}

// Reads the boot region at sector `first`, with sectors of 1 << shift bytes, and fills in g_volume
// if its checksum is right and every number of its boot sector makes sense.
region_check :: proc "contextless" (first: u64, shift: u8, second: bool) -> bool {
	if shift < 9 || shift > 12 {
		return false
	}
	sector := u32(1) << shift
	if sector < g_disk.block_size {
		return false
	}
	per := u64(sector / g_disk.block_size)
	if (first + BOOT_REGION_SECTORS) * per > g_disk.blocks ||
	   !g_move(.Read, first * per, u32(BOOT_REGION_SECTORS * per), 0) {
		return false
	}
	// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#34-main-and-backup-boot-checksum-sub-regions
	sum := u32(0)
	for i in 0 ..< int(sector) * (BOOT_REGION_SECTORS - 1) {
		if i != 106 && i != 107 && i != 112 { // VolumeFlags and PercentInUse
			sum = sum_32(sum, g_disk.data.bytes[i])
		}
	}
	sums := ([^]u32)(&g_disk.data.bytes[int(sector) * (BOOT_REGION_SECTORS - 1)])
	for i in 0 ..< int(sector / 4) {
		if sums[i] != sum {
			return false
		}
	}
	b := (^Boot_Sector)(&g_disk.data.bytes[0])
	return b.sector_shift == shift && volume_check(&g_volume, b, g_disk.blocks / per, second)
}

// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#31-main-and-backup-boot-sector-sub-regions
volume_check :: proc "contextless" (v: ^Volume, b: ^Boot_Sector, sectors: u64, second: bool) -> bool {
	zero := b.must_be_zero
	for byte in zero {
		if byte != 0 {
			return false
		}
	}
	if string(b.name[:]) != FILE_SYSTEM_NAME || b.signature != BOOT_SIGNATURE || b.revision >> 8 != 1 ||
	   b.cluster_shift > 25 - b.sector_shift || b.fats < 1 || b.fats > 2 {
		return false
	}
	sector := u64(1) << b.sector_shift
	heap_end := u64(b.heap_offset) + u64(b.clusters) << b.cluster_shift
	if b.volume_length < (1 << 20) / sector || b.volume_length > sectors || b.fat_offset < 24 ||
	   u64(b.fat_length) * sector < (u64(b.clusters) + 2) * 4 ||
	   u64(b.fat_offset) + u64(b.fat_length) * u64(b.fats) > u64(b.heap_offset) ||
	   b.clusters < 1 || b.clusters > CLUSTERS_MOST || heap_end > b.volume_length ||
	   b.root_cluster < 2 || b.root_cluster > b.clusters + 1 {
		return false
	}
	v.sector_size = u32(sector)
	v.cluster_bytes = u32(sector) << b.cluster_shift
	v.table_start = u64(b.fat_offset) + (u64(b.fat_length) if second && b.fats == 2 else 0)
	v.heap_start = u64(b.heap_offset)
	v.clusters, v.root = b.clusters, b.root_cluster
	return true
}

// A fat.Table_Next.
table_next :: proc "contextless" (cluster: u32) -> (next: u32, ok: bool) {
	next = (table_entry(cluster) or_return)^
	if next == ENTRY_END {
		return 0, true
	}
	return next, next >= 2 && u64(next) <= u64(g_volume.clusters) + 1
}

// Brings the sector of an entry to TABLE_AT.
table_entry :: proc "contextless" (cluster: u32) -> (entry: ^u32, ok: bool) {
	v := &g_volume
	per := v.sector_size / 4
	sector := v.table_start + u64(cluster / per)
	if v.table_sector != sector {
		table_write() or_return
		v.table_sector = 0
		sectors_read(sector, 1, TABLE_AT) or_return
		v.table_sector = sector
	}
	return &([^]u32)(&g_disk.data.bytes[TABLE_AT])[cluster % per], true
}

// The cluster that is number `index` of the file; 0 if its chain ends before that.
chain_cluster :: proc "contextless" (f: ^File, index: u64) -> (cluster: u32, ok: bool) {
	return fat.chain_cluster(&g_volume, table_next, f, index)
}

// Brings `length` bytes of the file's clusters to `into` in the memory it shares with the disk, less only where the
// chain ends.
chain_read :: proc "contextless" (f: ^File, offset: u64, into, length: int) -> (count: int, ok: bool) {
	return fat.chain_read({&g_volume, table_next, sectors_read, g_disk.data.bytes[:], SECTOR_AT}, f, offset, into, length)
}

// Reads the file from `offset` on to the start of that memory: up to its end, so 0 there and
// beyond. False if the disk fails or the chain is broken or shorter than the file.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#765-validdatalength-field
read :: proc "contextless" (file: ^File, offset: u64, length: int) -> (count: int, ok: bool) {
	if file.is_directory || offset >= file.size {
		return 0, !file.is_directory
	}
	want := int(min(u64(length), file.size - offset))
	written := int(min(u64(want), file.valid - offset)) if offset < file.valid else 0
	count = chain_read(file, offset, 0, written) or_return
	if count != written {
		return count, false
	}
	bytes_clear(g_disk.data.bytes[written:want])
	return want, true
}

// Loads the up-case table that the root directory names into g_upcase.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#725-up-case-table
upcase_open :: proc "contextless" () -> bool {
	entry := root_entry_find(TYPE_UPCASE)
	if entry == nil {
		return false
	}
	bytes, want := entry.bytes, entry.checksum
	if bytes == 0 || bytes % 2 != 0 || bytes > UPCASE_BYTES_MOST {
		return false
	}
	for &u, i in g_upcase {
		u = u16(i)
	}
	table := File{first = entry.first, size = bytes}
	sum := u32(0)
	at := 0 // the character that the next mapping is for
	run := false
	for offset := u64(0); offset < bytes; offset += ipc.FILE_BYTES {
		part := int(min(bytes - offset, ipc.FILE_BYTES))
		count := chain_read(&table, offset, 0, part) or_return
		if count != part {
			return false
		}
		for byte in g_disk.data.bytes[:part] {
			sum = sum_32(sum, byte)
		}
		for u, i in ([^]u16)(&g_disk.data.bytes[0])[:part / 2] {
			last := offset + u64(i) * 2 + 2 == bytes // as the last mapping, 0xFFFF is itself
			switch {
			case run:
				at += int(u)
				run = false
			case u == UPCASE_RUN && !last:
				run = true
			case at < len(g_upcase):
				g_upcase[at] = u
				at += 1
			case:
				return false
			}
			if at > len(g_upcase) {
				return false
			}
		}
	}
	// The mappings of the first 128 are fixed, by the same section.
	for i in 0 ..< u16(128) {
		if g_upcase[i] != (i - 32 if i >= 'a' && i <= 'z' else i) {
			return false
		}
	}
	return sum == want
}

root_file :: proc "contextless" () -> File {
	return {first = g_volume.root, size = DIR_BYTES_MOST, is_directory = true, is_root = true}
}

// How much of the root directory is searched for them, our choice: 32768 entries. Whoever makes a volume puts them there
// first. A damaged one could otherwise have us read 256 MiB, a sector at a time, while init waits for this service.
ROOT_LOOK_MOST :: u64(1) << 20

// The entry of the root directory for the bitmap or the up-case table, which have the same fields at the
// same place. It lies at SECTOR_AT. Nil if there is none.
root_entry_find :: proc "contextless" (type: u8) -> ^Upcase_Entry {
	root := root_file()
	for offset := u64(0); offset < ROOT_LOOK_MOST; offset += ENTRY_BYTES {
		at := int(offset % u64(g_volume.sector_size))
		if at == 0 {
			count, ok := chain_read(&root, offset, SECTOR_AT, int(g_volume.sector_size))
			if !ok || count == 0 {
				return nil
			}
		}
		entry := (^Upcase_Entry)(&g_disk.data.bytes[SECTOR_AT + at])
		if entry.type == type {
			return entry
		}
		if entry.type == TYPE_END {
			return nil
		}
	}
	return nil
}

bytes_clear :: proc "contextless" (bytes: []u8) {
	for &byte in bytes {
		byte = 0
	}
}
