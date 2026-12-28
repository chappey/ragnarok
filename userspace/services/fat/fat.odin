/*
The service of a volume with FAT32, FAT16 or FAT12, after Microsoft FAT 1.03: it reads for many clients and never writes.
It has no way to a disk but to ask for blocks of its one partition. Drivers 10
*/
package fat_service

import "lib:fs/fat"
import "lib:ipc"

// Where sectors are kept in the memory it shares with the disk, behind what a file is read into
TABLE_AT  :: ipc.FILE_BYTES
SECTOR_AT :: ipc.FILE_BYTES + ipc.SECTOR_BYTES_MOST

// A file or directory, and the place of a reader in it.
File :: struct {
	using chain:  fat.Chain,
	size:         u32, // bytes; 0 for a directory
	is_directory: bool,
	is_root:      bool,
	modified:     i64, // as in ipc.Fs_Channel; its zone is not on the disk, so it is taken as UTC
}

g_table_sector: u32 // the sector at TABLE_AT; 0, the boot sector, means none
g_move := ipc.block_move // how it is read: tests have a disk of their own
g_disk: ^ipc.Block_Channel // the disk, and the memory that everything is read into
g_volume: fat.Volume
g_dir: Dir // what was opened last: its file, and the place in it if that is a directory
g_entry: Entry
g_dirs: [ipc.CLIENTS_MOST]Dir // what each client has open
g_sector_client: int // the client whose directory has its sector at SECTOR_AT, or -1

when !#config(HOST, false) { // the tests have the other service too, and one name for both cannot be
	@(export, link_name="program_main")
	program_main :: proc "c" (start: ^ipc.Start) -> ! {
		ipc.start_open(start)
		error := ipc.Fs_Error.No_Volume
		if ipc.block_open() {
			g_disk = ipc.g_block
			error = volume_open()
		}
		start.request.error = error
		ipc.request(.Ready)
		if error != .None {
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
		g_sector_client = -1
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
		if g_sector_client != client {
			d.index = -1 // so that its sector is read again
			g_sector_client = client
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
		g_sector_client = -1
		count, ok := read(&d.file, c.offset, int(min(c.count, ipc.FILE_BYTES)))
		c.count = u32(copy(c.data.bytes[:], g_disk.data.bytes[:count]))
		return .None if ok else .Broken
	case:
		return .Refused
	}
	return .None
}

// Asks for whole sectors and waits until they are at `into` in the memory it shares with the disk.
sectors_read :: proc "contextless" (first: u64, count: u32, into: int) -> bool {
	per := g_volume.sector_size / g_disk.block_size
	return g_move(.Read, first * u64(per), count * per, into)
}

volume_open :: proc "contextless" () -> ipc.Fs_Error {
	if g_disk.blocks == 0 {
		return .No_Volume
	}
	if !g_move(.Read, 0, 1, SECTOR_AT) {
		return .Broken // the disk failed, so what is on it is unknown
	}
	return .None if fat.volume_check(&g_volume, (^fat.Boot_Sector)(&g_disk.data.bytes[SECTOR_AT]), g_disk.block_size, g_disk.blocks) else .No_Volume
}

// A fat.Table_Next. Microsoft FAT 1.03, "FAT Type Determination"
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
		return 0, true
	}
	return next, next >= 2 && next <= v.clusters + 1
}

// Brings the sector with that byte of the table to TABLE_AT.
table_bytes :: proc "contextless" (offset: u32) -> (at: ^u8, ok: bool) {
	sector := g_volume.table_start + offset / g_volume.sector_size
	if g_table_sector != sector {
		g_table_sector = 0
		sectors_read(u64(sector), 1, TABLE_AT) or_return
		g_table_sector = sector
	}
	return &g_disk.data.bytes[TABLE_AT + int(offset % g_volume.sector_size)], true
}

root_file :: proc "contextless" () -> File {
	return {first = g_volume.root, is_directory = true, is_root = true}
}

// Brings `length` bytes of the chain to `into`, as fat.chain_read. Of a root that has none it is one sector.
chain_read :: proc "contextless" (f: ^File, offset: u64, into, length: int) -> (count: int, ok: bool) {
	v := &g_volume
	if f.is_root && v.kind != .Fat32 {
		sector := u64(v.root_start) + offset / u64(v.sector_size)
		return (length if sector < v.heap_start else 0), sector >= v.heap_start || sectors_read(sector, 1, into)
	}
	return fat.chain_read({v, table_next, sectors_read, g_disk.data.bytes[:], SECTOR_AT}, f, offset, into, length)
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
