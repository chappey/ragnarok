/*
The service of a FAT32 volume, after Microsoft FAT 1.03: it reads for many clients and never writes.
It has no way to a disk but to ask for blocks of its one partition. Drivers 10
*/
package fat

import "lib:proto"

CLUSTER_BYTES_MOST :: 64 * 1024 // that any system allows. Microsoft FAT 1.03, "Boot Sector and BPB Structure"

// Where sectors are kept in the memory it shares with the disk, behind what a file is read into
TABLE_AT  :: proto.FILE_BYTES
SECTOR_AT :: proto.FILE_BYTES + proto.SECTOR_BYTES_MOST

// Sector numbers count from the start of the volume, in the volume's sectors.
Volume :: struct {
	sector_size:     u32,
	cluster_sectors: u32,
	table_start:     u32, // of the allocation table in use
	data_start:      u32, // of cluster 2
	clusters:        u32, // numbered 2 to clusters + 1
	root:            u32,
	kept:            u32, // the sector at TABLE_AT; 0, the boot sector, means none
}

// A file or directory, and the place of a reader in it.
File :: struct {
	first:        u32, // cluster
	size:         u32, // bytes; 0 for a directory
	is_directory: bool,
	modified:     i64, // as in proto.Fs_Channel; its zone is not on the disk, so it is taken as UTC
	// The cluster last found, so that reading on does not walk the chain from the start.
	at_index:     u32,
	at_cluster:   u32, // 0: none
}

s: ^proto.Block_Channel // the disk, and the memory that everything is read into
g_volume: Volume
g_dir: Dir // what was opened last: its file, and the place in it if that is a directory
g_entry: Entry
g_dirs: [proto.CLIENTS_MOST]Dir // what each client has open
g_looking: int // the client whose directory has its sector at SECTOR_AT, or -1

@(export, link_name="program_main")
program_main :: proc "c" (start: ^proto.Start) -> ! {
	proto.start_open(start)
	good := proto.block_open()
	s = proto.g_block
	good = good && volume_open()
	start.request.error = .None if good else .No_Volume
	proto.request(.Ready)
	if !good {
		proto.exit()
	}
	proto.fs_serve(request_handle, proc "contextless" (client: int) {
		g_dirs[client] = {}
	})
}

// A proto.Fs_Handler.
request_handle :: proc "contextless" (client: int, c: ^proto.Fs_Channel, op: proto.Fs_Op, path, name: string) -> proto.Fs_Error {
	d := &g_dirs[client]
	#partial switch op {
	case .Open:
		g_looking = -1
		d^ = {}
		if error := open(path); error != .None {
			return error
		}
		d^ = g_dir
		c.size, c.is_directory, c.offset = u64(d.file.size), b32(d.file.is_directory), 0
		c.modified = d.file.modified
	case .Next:
		if g_looking != client {
			d.index = -1 // so that its sector is read again
			g_looking = client
		}
		if !dir_seek(d, c.offset) || !dir_next(d, &g_entry) {
			return .Broken if d.failed else .Not_Found
		}
		c.size, c.is_directory = u64(g_entry.file.size), b32(g_entry.file.is_directory)
		c.modified = g_entry.file.modified
		c.name_count = u32(copy(c.name[:], entry_name(&g_entry)))
		c.offset = u64(d.index)
	case .Read:
		g_looking = -1
		count, ok := read(&d.file, c.offset, int(min(c.count, proto.FILE_BYTES)))
		c.count = u32(copy(c.data.bytes[:], s.data.bytes[:count]))
		return .None if ok else .Broken
	case:
		return .Refused
	}
	return .None
}

// Asks for whole sectors and waits until they are at `into` in the memory it shares with the disk.
sectors_read :: proc "contextless" (first, count: u32, into: int) -> bool {
	per := g_volume.sector_size / s.block_size
	return proto.block_move(.Read, u64(first) * u64(per), count * per, into)
}

volume_open :: proc "contextless" () -> bool {
	return s.blocks > 0 && proto.block_move(.Read, 0, 1, SECTOR_AT) && volume_check(&g_volume, (^Boot_Sector)(&s.data.bytes[SECTOR_AT]), s.block_size, s.blocks)
}

// Fills in the layout of `v` if every number of the boot sector makes sense.
volume_check :: proc "contextless" (v: ^Volume, b: ^Boot_Sector, block_size: u32, blocks: u64) -> bool {
	// What tells FAT32 apart from other things with this signature, NTFS among them.
	if b.signature != BOOT_SIGNATURE || b.root_entries != 0 || b.fat_sectors_16 != 0 || b.fats == 0 {
		return false
	}
	sector := u32(b.bytes_per_sector)
	spc := u32(b.sectors_per_cluster)
	total := u64(b.total_sectors_32)
	fat_sectors := u64(b.fat_sectors_32)
	data_start := u64(b.reserved_sectors) + u64(b.fats) * fat_sectors
	ok := sector >= 512 && sector <= proto.SECTOR_BYTES_MOST && sector & (sector - 1) == 0 &&
	      sector >= block_size && sector % block_size == 0 &&
	      spc != 0 && spc & (spc - 1) == 0 && spc <= CLUSTER_BYTES_MOST / sector &&
	      b.reserved_sectors != 0 && b.total_sectors_16 == 0 &&
	      (b.media == 0xF0 || b.media >= 0xF8) && b.version == 0 &&
	      (b.flags & FLAGS_ONE_FAT == 0 || b.flags & 0x0F < u16(b.fats)) &&
	      (b.info_sector < b.reserved_sectors || b.info_sector == 0xFFFF) &&
	      (b.backup_sector < b.reserved_sectors || b.backup_sector == 0xFFFF) &&
	      data_start < total && total * u64(sector / block_size) <= blocks
	if ok {
		clusters := (total - data_start) / u64(spc)
		// The last cluster's number stays below the bad mark, and the table has an entry for it.
		ok = clusters >= CLUSTERS_LEAST && clusters + 1 < u64(ENTRY_BAD) &&
		     clusters + 2 <= fat_sectors * u64(sector / 4) &&
		     b.root_cluster >= 2 && u64(b.root_cluster) <= clusters + 1
		v.clusters = u32(clusters)
	}
	if !ok {
		return false
	}
	v.sector_size, v.cluster_sectors, v.root = sector, spc, b.root_cluster
	v.table_start = u32(b.reserved_sectors)
	if b.flags & FLAGS_ONE_FAT != 0 {
		v.table_start += u32(b.flags & 0x0F) * b.fat_sectors_32
	}
	v.data_start = u32(data_start)
	return true
}

// The table's entry for `cluster`: the next cluster of its chain, or ENTRY_END and above.
// False for anything else: free, bad or outside the volume.
table_next :: proc "contextless" (cluster: u32) -> (next: u32, ok: bool) {
	v := &g_volume
	per := v.sector_size / 4
	sector := v.table_start + cluster / per
	if v.kept != sector {
		v.kept = 0
		if !sectors_read(sector, 1, TABLE_AT) {
			return
		}
		v.kept = sector
	}
	next = ([^]u32)(&s.data.bytes[TABLE_AT])[cluster % per] & ENTRY_MASK
	return next, next >= ENTRY_END || (next >= 2 && next <= v.clusters + 1)
}

// The cluster that is number `index` of the chain; 0 if the chain ends before it.
// Drivers 10.2: a chain longer than the volume has clusters is a loop.
chain_cluster :: proc "contextless" (f: ^File, index: u32) -> (cluster: u32, ok: bool) {
	v := &g_volume
	if f.at_cluster == 0 || index < f.at_index {
		if f.first < 2 || f.first > v.clusters + 1 {
			return
		}
		f.at_index, f.at_cluster = 0, f.first
	}
	for f.at_index < index {
		next := table_next(f.at_cluster) or_return
		if next >= ENTRY_END {
			return 0, true
		}
		if f.at_index + 1 >= v.clusters {
			return
		}
		f.at_index += 1
		f.at_cluster = next
	}
	return f.at_cluster, true
}

// Brings `length` bytes of the chain to `into` in the memory it shares with the disk, less only where the chain ends.
// What is not a whole sector passes through SECTOR_AT, where a single sector may also stay.
chain_read :: proc "contextless" (f: ^File, offset: u64, into, length: int) -> (count: int, ok: bool) {
	v := &g_volume
	sector_size := int(v.sector_size)
	cluster_size := u64(v.cluster_sectors) * u64(v.sector_size)
	for count < length {
		at := offset + u64(count)
		cluster := chain_cluster(f, u32(at / cluster_size)) or_return
		if cluster == 0 {
			break
		}
		within := int(at % cluster_size)
		sector := v.data_start + (cluster - 2) * v.cluster_sectors + u32(within / sector_size)
		skip := within % sector_size
		// Whole sectors go where they belong, if a disk can write there.
		if skip == 0 && length - count >= sector_size && (into + count) % 512 == 0 {
			whole := min(length - count, int(cluster_size) - within) / sector_size
			sectors_read(sector, u32(whole), into + count) or_return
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
// beyond. False if the disk fails or the chain is broken or shorter than the file. Drivers 10.4
read :: proc "contextless" (file: ^File, offset: u64, length: int) -> (count: int, ok: bool) {
	if file.is_directory || offset >= u64(file.size) {
		return 0, !file.is_directory
	}
	want := int(min(u64(length), u64(file.size) - offset))
	count, ok = chain_read(file, offset, 0, want)
	return count, ok && count == want
}
