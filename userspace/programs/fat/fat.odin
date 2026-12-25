/*
The service of a volume with FAT32, FAT16 or FAT12, after Microsoft FAT 1.03: it reads for many clients and never writes.
It has no way to a disk but to ask for blocks of its one partition. Drivers 10
*/
package fat_service

import "lib:fat"
import "lib:ipc"
import "lib:math"

// Where sectors are kept in the memory it shares with the disk, behind what a file is read into
TABLE_AT  :: ipc.FILE_BYTES
SECTOR_AT :: ipc.FILE_BYTES + ipc.SECTOR_BYTES_MOST

// A file or directory, and the place of a reader in it.
File :: struct {
	first:        u32, // cluster
	size:         u32, // bytes; 0 for a directory
	is_directory: bool,
	is_root:      bool,
	modified:     i64, // as in ipc.Fs_Channel; its zone is not on the disk, so it is taken as UTC
	// The cluster last found, so that reading on does not walk the chain from the start.
	at_index:     u32,
	at_cluster:   u32, // 0: none
}

g_table_kept: u32 // the sector at TABLE_AT; 0, the boot sector, means none
g_move := ipc.block_move // how it is read: tests have a disk of their own
s: ^ipc.Block_Channel // the disk, and the memory that everything is read into
g_volume: fat.Volume
g_dir: Dir // what was opened last: its file, and the place in it if that is a directory
g_entry: Entry
g_dirs: [ipc.CLIENTS_MOST]Dir // what each client has open
g_looking: int // the client whose directory has its sector at SECTOR_AT, or -1

when !#config(HOST, false) { // the tests have the other service too, and one name for both cannot be
	@(export, link_name="program_main")
	program_main :: proc "c" (start: ^ipc.Start) -> ! {
		ipc.start_open(start)
		good := ipc.block_open()
		s = ipc.g_block
		good = good && volume_open()
		start.request.error = .None if good else .No_Volume
		ipc.request(.Ready)
		if !good {
			ipc.exit()
		}
		ipc.fs_serve(request_handle, proc "contextless" (client: int) {
			g_dirs[client] = {}
		})
	}
}

// A ipc.Fs_Handler.
request_handle :: proc "contextless" (client: int, c: ^ipc.Fs_Channel, op: ipc.Fs_Op, path, name: string) -> ipc.Fs_Error {
	d := &g_dirs[client]
	#partial switch op {
	case .Open, .Reopen:
		g_looking = -1
		d^ = {}
		open(path) or_return
		f := &g_dir.file
		ipc.fs_opened(c, op, {u64(f.size), f.modified, u64(f.first)}, f.is_directory) or_return
		d^ = g_dir
		d.is_open = true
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
		c.size, c.is_directory = u64(g_entry.file.size), b32(g_entry.file.is_directory)
		c.modified = g_entry.file.modified
		c.name_count = u32(copy(c.name[:], entry_name(&g_entry)))
		c.offset = u64(d.index)
	case .Read:
		if !d.is_open {
			return .Not_Open
		}
		g_looking = -1
		count, ok := read(&d.file, c.offset, int(min(c.count, ipc.FILE_BYTES)))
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
	return g_move(.Read, u64(first) * u64(per), count * per, into)
}

volume_open :: proc "contextless" () -> bool {
	return s.blocks > 0 && g_move(.Read, 0, 1, SECTOR_AT) && fat.volume_check(&g_volume, (^fat.Boot_Sector)(&s.data.bytes[SECTOR_AT]), s.block_size, s.blocks)
}

// The table's entry for `cluster`: the next cluster of its chain, or fat.ENTRY_END and above.
// False for anything else: free, bad or outside the volume. Microsoft FAT 1.03, "FAT Type Determination"
table_next :: proc "contextless" (cluster: u32) -> (next: u32, ok: bool) {
	v := &g_volume
	mask := fat.ENTRY_MASK
	switch v.kind {
	case .Fat32:
		next = u32((^u32le)(table_bytes(cluster * 4) or_return)^) & mask
	case .Fat16:
		next, mask = u32((^u16le)(table_bytes(cluster * 2) or_return)^), 0xFFFF
	case .Fat12: // one and a half bytes, which can begin in one sector and end in the next
		at := cluster + cluster / 2
		low := u32((table_bytes(at) or_return)^)
		both := low | u32((table_bytes(at + 1) or_return)^) << 8
		next, mask = both >> 4 if cluster & 1 != 0 else both & 0xFFF, 0xFFF
	}
	if next >= fat.ENTRY_END & mask {
		return fat.ENTRY_END, true
	}
	return next, next >= 2 && next <= v.clusters + 1
}

// Brings the sector with that byte of the table to TABLE_AT.
table_bytes :: proc "contextless" (offset: u32) -> (at: ^u8, ok: bool) {
	sector := g_volume.table_start + offset / g_volume.sector_size
	if g_table_kept != sector {
		g_table_kept = 0
		sectors_read(sector, 1, TABLE_AT) or_return
		g_table_kept = sector
	}
	return &s.data.bytes[TABLE_AT + int(offset % g_volume.sector_size)], true
}

root_file :: proc "contextless" () -> File {
	return {first = g_volume.root, is_directory = true, is_root = true}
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
		if next >= fat.ENTRY_END {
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

// Brings `length` bytes of the chain, or of a root that has none, to `into` in the memory it shares with the disk, less only where the chain ends.
// What is not a whole sector passes through SECTOR_AT, where a single sector may also stay.
chain_read :: proc "contextless" (f: ^File, offset: u64, into, length: int) -> (count: int, ok: bool) {
	v := &g_volume
	sector_size := int(v.sector_size)
	cluster_size := u64(v.cluster_sectors) * u64(v.sector_size)
	for count < length {
		at := offset + u64(count)
		first, within, run := v.root_start, int(at), int(v.data_start - v.root_start) * sector_size
		start, cluster := u32(at / cluster_size), u32(0)
		if f.is_root && v.kind != .Fat32 {
			if at >= u64(run) {
				break
			}
		} else {
			cluster = chain_cluster(f, start) or_return
			if cluster == 0 {
				break
			}
			first, within, run = v.data_start + (cluster - 2) * v.cluster_sectors, int(at % cluster_size), int(cluster_size)
			// With as many clusters behind it as follow each other on the disk, as each command takes about as long.
			index := start
			for next := cluster; run - within < length - count; run += int(cluster_size) {
				index, next = index + 1, next + 1
				if found, good := chain_cluster(f, index); !good || found != next { // the next round says what is wrong
					break
				}
			}
		}
		sector := first + u32(within / sector_size)
		skip := within % sector_size
		// A disk can only write at multiples of 512, so behind a part of a sector the rest lands a little further on, where
		// there still is room, and moves up.
		to := math.ceil_div(into + count, 512) * 512
		part := 0
		whole := min(into + length - to, run - within) / sector_size
		if skip == 0 && whole > 0 {
			sectors_read(sector, u32(whole), to) or_return
			if to != into + count {
				copy(s.data.bytes[into + count:], s.data.bytes[to:][:whole * sector_size])
			}
			part = whole * sector_size
		} else {
			sectors_read(sector, 1, SECTOR_AT) or_return
			part = min(length - count, sector_size - skip)
			copy(s.data.bytes[into + count:][:part], s.data.bytes[SECTOR_AT + skip:][:part])
		}
		count += part
		// A chain is only walked forwards, so the place in it must not be beyond what is still to be read of this run.
		if ahead := u32(u64(within + part) / cluster_size); cluster != 0 && within + part < run {
			f.at_index, f.at_cluster = start + ahead, cluster + ahead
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
