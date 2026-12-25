/*
The service of an exFAT volume, after Microsoft's specification: it reads for many clients, and
writes one whole file at a time. Services 3
*/
package exfat

import "lib:ipc"
import "lib:math"

// Where sectors are kept in the memory it shares with the disk, behind what a file is read into
TABLE_AT  :: ipc.FILE_BYTES
SECTOR_AT :: ipc.FILE_BYTES + ipc.SECTOR_BYTES_MOST
#assert(BOOT_REGION_SECTORS * ipc.SECTOR_BYTES_MOST <= ipc.FILE_BYTES)

// Sector numbers count from the start of the volume, in the volume's sectors.
Volume :: struct {
	sector_size:   u32,
	cluster_bytes: u32,
	table_start:   u64, // of the allocation table in use
	heap_start:    u64, // of cluster 2
	clusters:      u32, // numbered 2 to clusters + 1
	root:          u32,
	kept:          u64, // the sector at TABLE_AT; 0, the boot sector, means none
	kept_dirty:    bool, // it is newer than the disk
	writable:      bool,
}

// A file or directory, and the place of a reader in it.
File :: struct {
	first:        u32, // cluster
	size:         u64, // bytes
	valid:        u64, // of those, how many have been written
	contiguous:   bool, // NoFatChain
	is_directory: bool,
	is_root:      bool,
	modified:     i64, // as in ipc.Fs_Channel
	modified_10ms: u8, // and how far into the two seconds that it counts in
	// The cluster last found, so that reading on does not walk the chain from the start.
	at_index:     u32,
	at_cluster:   u32, // 0: none
	mark:         u32, // a cluster passed earlier: meeting it again is a loop
}

s: ^ipc.Block_Channel // the disk, and the memory that everything is read into
g_move := ipc.block_move // how it is read and written: tests have a disk of their own
g_volume: Volume
g_dir: Dir // what was opened last: its file, and the place in it if that is a directory
g_entry: Entry
g_dirs: [ipc.CLIENTS_MOST]Dir // what each client has open
g_looking: int // the client whose directory has its sector at SECTOR_AT, or -1
g_above: Dir_Slot // where the entry set of what is open is; nothing for the root
g_upcase: [0x10000]u16

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	ipc.start_open(start)
	error := ipc.Fs_Error.No_Volume
	if ipc.block_open() {
		s = ipc.g_block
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
			g_looking = -1 // this needs SECTOR_AT, where somebody else may be in the middle of a directory
			finish(draft, keep = false)
		}
		g_dirs[client] = {}
		check_leave(client)
	})
}

// A ipc.Fs_Handler.
request_handle :: proc "contextless" (client: int, c: ^ipc.Fs_Channel, op: ipc.Fs_Op, path, name: string) -> ipc.Fs_Error {
	d := &g_dirs[client]
	if op != .Next {
		g_looking = -1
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
		d.is_open, d.place = true, place_of(g_above)
	case .Next:
		if !d.is_open {
			return .Not_Open
		}
		if g_looking != client {
			d.index = -1 // so that its sector is read again
			g_looking = client
		}
		if !dir_seek(d, c.offset) || !dir_next(d, &g_entry) {
			return .Broken if d.failed else .Not_Found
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
		c.count = u32(copy(c.data.bytes[:], s.data.bytes[:count]))
		return .None if ok else .Broken
	case .Write:
		count := int(min(c.count, ipc.FILE_BYTES))
		copy(s.data.bytes[:], c.data.bytes[:count])
		return append_chunk(draft, count) if draft != nil else .Not_Open
	case .Patch:
		return patch_chunk(draft, c.offset, c.data.bytes[:min(c.count, ipc.FILE_BYTES)]) if draft != nil else .Not_Open
	case .Keep, .Forget:
		return finish(draft, op == .Keep, c.modified) if draft != nil else .Not_Open
	case .Create:         return create(client, path)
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
readers_forget :: proc "contextless" (old: File, slot: Dir_Slot) {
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
	per := g_volume.sector_size / s.block_size
	return disk_move(.Read, first * u64(per), count * per, into)
}

// Finds the layout of the volume: from the main boot region, or if that is damaged from the backup.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#3-main-and-backup-boot-regions
volume_open :: proc "contextless" () -> ipc.Fs_Error {
	if s.block_size < 512 || s.block_size > ipc.SECTOR_BYTES_MOST || s.block_size & (s.block_size - 1) != 0 || s.blocks == 0 {
		return .No_Volume
	}
	if !g_move(.Read, 0, 1, 0) {
		return .Broken
	}
	main := (^Boot_Sector)(&s.data.bytes[0])
	named := string(main.name[:]) == FILE_SYSTEM_NAME
	// Only the main sector's flags are current, even if the rest of its region is damaged.
	second := named && main.flags & FLAGS_ACTIVE_FAT != 0
	one := main.fats == 1 // with two, only the transactions of another specification may write
	if named && region_check(0, main.sector_shift, second) {
		g_volume.writable = one
		return .None
	}
	for shift in u8(9) ..= 12 { // the backup's place depends on the sector size, which is in doubt
		if region_check(BACKUP_REGION_AT, shift, second) {
			return .None
		}
	}
	return .Broken if named else .No_Volume
}

// Reads the boot region at sector `first`, with sectors of 1 << shift bytes, and fills in g_volume
// if its checksum is right and every number of its boot sector makes sense.
region_check :: proc "contextless" (first: u64, shift: u8, second: bool) -> bool {
	if shift < 9 || shift > 12 {
		return false
	}
	sector := u32(1) << shift
	if sector < s.block_size {
		return false
	}
	per := u64(sector / s.block_size)
	if (first + BOOT_REGION_SECTORS) * per > s.blocks ||
	   !g_move(.Read, first * per, u32(BOOT_REGION_SECTORS * per), 0) {
		return false
	}
	// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#34-main-and-backup-boot-checksum-sub-regions
	sum := u32(0)
	for i in 0 ..< int(sector) * (BOOT_REGION_SECTORS - 1) {
		if i != 106 && i != 107 && i != 112 { // VolumeFlags and PercentInUse
			sum = sum_32(sum, s.data.bytes[i])
		}
	}
	sums := ([^]u32)(&s.data.bytes[int(sector) * (BOOT_REGION_SECTORS - 1)])
	for i in 0 ..< int(sector / 4) {
		if sums[i] != sum {
			return false
		}
	}
	b := (^Boot_Sector)(&s.data.bytes[0])
	return b.sector_shift == shift && volume_check(&g_volume, b, s.blocks / per, second)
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

// The table's entry for `cluster`: the next cluster of its chain, or ENTRY_END.
// False for anything else: free, bad or outside the volume.
table_next :: proc "contextless" (cluster: u32) -> (next: u32, ok: bool) {
	next = (table_entry(cluster) or_return)^
	return next, next == ENTRY_END || (next >= 2 && u64(next) <= u64(g_volume.clusters) + 1)
}

// Brings the sector of an entry to TABLE_AT.
table_entry :: proc "contextless" (cluster: u32) -> (entry: ^u32, ok: bool) {
	v := &g_volume
	per := v.sector_size / 4
	sector := v.table_start + u64(cluster / per)
	if v.kept != sector {
		table_write() or_return
		v.kept = 0
		sectors_read(sector, 1, TABLE_AT) or_return
		v.kept = sector
	}
	return &([^]u32)(&s.data.bytes[TABLE_AT])[cluster % per], true
}

// The first sector of a cluster.
cluster_sector :: proc "contextless" (cluster: u32) -> u64 {
	return g_volume.heap_start + u64(cluster - 2) * u64(g_volume.cluster_bytes / g_volume.sector_size)
}

// The cluster that is number `index` of the file; 0 if its chain ends before that.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#6342-nofatchain-field
chain_cluster :: proc "contextless" (f: ^File, index: u32) -> (cluster: u32, ok: bool) {
	v := &g_volume
	if f.first < 2 || u64(f.first) > u64(v.clusters) + 1 {
		return
	}
	if f.contiguous {
		at := u64(f.first) + u64(index)
		return u32(at), at <= u64(v.clusters) + 1
	}
	if f.at_cluster == 0 || index < f.at_index {
		f.at_index, f.at_cluster, f.mark = 0, f.first, f.first
	}
	for f.at_index < index {
		next := table_next(f.at_cluster) or_return
		if next == ENTRY_END {
			return 0, true
		}
		// A loop: the mark moves up at every power of two, so one of any length comes back to it.
		if next == f.mark || f.at_index + 1 >= v.clusters {
			return
		}
		f.at_index += 1
		f.at_cluster = next
		if f.at_index & (f.at_index - 1) == 0 {
			f.mark = next
		}
	}
	return f.at_cluster, true
}

// Brings `length` bytes of the file's clusters to `into` in the memory it shares with the disk, less only where the
// chain ends. What is not a whole sector passes through SECTOR_AT.
chain_read :: proc "contextless" (f: ^File, offset: u64, into, length: int) -> (count: int, ok: bool) {
	v := &g_volume
	sector_size := int(v.sector_size)
	for count < length {
		at := offset + u64(count)
		index := at / u64(v.cluster_bytes)
		if index >= u64(v.clusters) {
			return
		}
		cluster := chain_cluster(f, u32(index)) or_return
		if cluster == 0 {
			break
		}
		within := int(at % u64(v.cluster_bytes))
		sector := cluster_sector(cluster) + u64(within / sector_size)
		skip := within % sector_size
		// A disk can only write at multiples of 512, so behind a part of a sector the rest lands a little further on, where
		// there still is room, and moves up.
		to := math.ceil_div(into + count, 512) * 512
		whole := min(into + length - to, int(v.cluster_bytes) - within) / sector_size
		if skip == 0 && whole > 0 {
			sectors_read(sector, u32(whole), to) or_return
			if to != into + count {
				copy(s.data.bytes[into + count:], s.data.bytes[to:][:whole * sector_size])
			}
			count += whole * sector_size
		} else {
			sectors_read(sector, 1, SECTOR_AT) or_return
			part := min(length - count, sector_size - skip)
			copy(s.data.bytes[into + count:][:part], s.data.bytes[SECTOR_AT + skip:][:part])
			count += part
		}
	}
	return count, true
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
	bytes_clear(s.data.bytes[written:want])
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
		for byte in s.data.bytes[:part] {
			sum = sum_32(sum, byte)
		}
		for u, i in ([^]u16)(&s.data.bytes[0])[:part / 2] {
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
		entry := (^Upcase_Entry)(&s.data.bytes[SECTOR_AT + at])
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
