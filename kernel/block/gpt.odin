/*
The GUID Partition Table of a disk, read when the disk is registered. Drivers 5
One without it is looked at by block/mbr.
*/
package block

import "kernel:arch"
import "kernel:block/mbr"
import "kernel:dsa"
import "kernel:log"
import "kernel:thread"
import "kernel:uefi"

@(private)
GPT_SIGNATURE :: u64(0x5452415020494645) // "EFI PART"
@(private)
GPT_HEADER_BYTES :: 92
@(private)
GPT_ENTRY_BYTES :: 128 // the smallest entry
@(private)
GPT_ENTRIES_MOST :: 1024 // our choice; partitioning tools make 128
@(private)
GPT_NAME_UNITS :: 36

// Drivers 5.6. The numbers are those of ipc.Partition_Doubt.
Partition_Doubt :: enum u32 {
	None,
	Backup,
	Overlap,
	Mbr,
	No_Gpt,
}

Partition :: struct {
	disk:        Disk, // the zero one while the row is free
	block_size:  u32, // of the disk
	type_guid:   uefi.GUID,
	guid:        uefi.GUID, // its own
	first_block: u64,
	last_block:  u64, // inclusive
	doubt:       Partition_Doubt,
	failed:      u32, // reads and writes of its volume since the disk came
	name:        [GPT_NAME_UNITS]u8, // ASCII, ends early at a 0
}

PARTITIONS_MOST :: GPT_ENTRIES_MOST // our choice: any one disk fits

@(private)
g_partitions: [PARTITIONS_MOST]Partition

// Where a table is read to, one at a time. A driver whose disks may be read at the same time has one for each, so that
// none waits for another. Drivers 5.8
Scan :: struct {
	mutex:  thread.Mutex,
	disk:   Disk,
	found:  [GPT_ENTRIES_MOST]Partition,
	block:  [4096]u8,
	layout: mbr.Layout,
	failed: bool, // some block could not be read
}

@(private)
scan_read :: proc "contextless" (l: ^Scan, lba: u64) -> bool {
	ok := read(l.disk, lba, 1, &l.block)
	l.failed ||= !ok
	return ok
}

// Partitions keep their number as long as their disk is there.
partition_at :: proc "contextless" (number: u64) -> (p: Partition, ok: bool) {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	if number >= PARTITIONS_MOST || g_partitions[number].disk == {} {
		return
	}
	return g_partitions[number], true
}

// Counts a read or write of a volume that failed, so that whoever looks for the volume learns why it is not there, or not
// whole. Drivers 5.9
partition_failed :: proc "contextless" (number: u64, p: Partition) {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	if row := &g_partitions[number]; row.disk == p.disk {
		row.failed += 1 if row.failed < max(u32) else 0
	}
}

// Drivers 5.2: the copy at the end of the disk stands in for a bad first one, unless the first block says that the disk
// got something else since then. 5.7
@(private)
partitions_add :: proc "contextless" (l: ^Scan, disk: Disk) {
	thread.mutex_lock(&l.mutex)
	defer thread.mutex_unlock(&l.mutex)
	l.disk, l.failed = disk, false
	_, dev, there := disk_at(u64(disk.row))
	if !there || dev.block_size < 512 || dev.block_size > len(l.block) || dev.total_blocks < 3 {
		return
	}
	found, skipped, ok := table_read(l, dev, 1)
	has_mbr := false
	if !ok {
		found, skipped = mbr_scan(l, dev)
		has_mbr = found > 0
		ok = has_mbr
	}
	if !ok {
		found, skipped, ok = table_read(l, dev, dev.total_blocks - 1)
		for &p in l.found[:found] {
			p.doubt = p.doubt if p.doubt != .None else .Backup
		}
		log.line("WARN" if ok else "INFO", "GPT: primary table is invalid, using the backup read-only" if ok else "GPT: no usable table")
	}
	if ok && found > 0 && !has_mbr && mbr_replaced_gpt(l) {
		for &p in l.found[:found] {
			p.doubt = p.doubt if p.doubt == .Overlap else .Mbr
		}
		log.line("WARN", "GPT: the MBR has other partitions, treating the disk as read-only")
	}
	if skipped > 0 {
		log.line("WARN", "Disk: skipped partitions outside the usable range: ", u64(skipped))
	}
	interrupts := arch.lock(&g_lock)
	if !ok {
		g_rows[disk.row].is_unread = l.failed // or it may just have none
		arch.unlock(&g_lock, interrupts)
		return
	}
	added := 0
	for &row in g_partitions {
		if added < found && row.disk == {} {
			row = l.found[added]
			added += 1
		}
	}
	arch.unlock(&g_lock, interrupts)
	if added < found {
		log.line("WARN", "GPT: too many partitions, some are missing")
	}
}

// Puts what a disk without a GPT has into l.found. Nobody may ever write there: it has no type of ours, and the doubt says
// so once more.
@(private)
mbr_scan :: proc "contextless" (l: ^Scan, dev: Device) -> (found, skipped: int) {
	mbr.layout_read(&l.layout, dev.total_blocks, proc "contextless" (user_ptr: rawptr, lba: u64, sector: ^[512]u8) -> bool {
		l := (^Scan)(user_ptr)
		scan_read(l, lba) or_return
		copy(sector[:], l.block[:])
		return true
	}, l)
	for range in l.layout.ranges[:l.layout.count] {
		l.found[found] = {disk = l.disk, block_size = dev.block_size, first_block = range.first, last_block = range.last, doubt = .No_Gpt}
		found += 1
	}
	if overlaps_mark(l.found[:found]) {
		log.line("WARN", "MBR: overlapping partitions")
	}
	if found > 0 {
		log.line("INFO", "Disk: one volume without a table, read-only" if l.layout.kind == .Volume else "Disk: MBR, read-only")
	}
	return found, l.layout.skipped
}

@(private)
MBR_ENTRIES_AT :: 446 // of 16 bytes, with the type at the fifth. Four, and then the signature
@(private)
MBR_PROTECTIVE :: u8(0xEE) // the type for "a GPT is here", as meta/disk/gpt.odin writes it

// Whether the first block has partitions of the older kind, and none that stands for the GPT. Then something gave the
// disk a new table and left ours behind. That it counts more than the GPT is our choice. Drivers 5.6
@(private)
mbr_replaced_gpt :: proc "contextless" (l: ^Scan) -> bool {
	if !scan_read(l, 0) || l.block[510] != 0x55 || l.block[511] != 0xAA {
		return false
	}
	any := false
	for i in 0 ..< 4 {
		type := l.block[MBR_ENTRIES_AT + i * 16 + 4]
		if type == MBR_PROTECTIVE {
			return false
		}
		any ||= type != 0
	}
	return any
}

// Marks those that share blocks with another one: a write to the one would change the other. Drivers 5.6
@(private)
overlaps_mark :: proc "contextless" (partitions: []Partition) -> (any: bool) {
	for &p, i in partitions {
		for &other in partitions[i + 1:] {
			if p.first_block <= other.last_block && other.first_block <= p.last_block {
				p.doubt, other.doubt, any = .Overlap, .Overlap, true
			}
		}
	}
	return
}

// Under g_lock.
@(private)
partitions_remove :: proc "contextless" (disk: Disk) {
	for &row in g_partitions {
		if row.disk == disk {
			row = {}
		}
	}
}

// What we need of a header.
@(private)
Gpt_Header :: struct {
	first_usable, last_usable: u64,
	entries_lba:               u64,
	entry_count, entry_size:   u32,
	entries_crc:               u32,
}

// Checks the table whose header is at `lba` and puts its partitions into l.found.
@(private)
table_read :: proc "contextless" (l: ^Scan, dev: Device, lba: u64) -> (found, skipped: int, ok: bool) {
	h := header_read(l, dev, lba) or_return
	// https://uefi.org/specs/UEFI/2.11/05_GUID_Partition_Table_Format.html#gpt-partition-entry-array
	block_size := u64(dev.block_size)
	bytes := u64(h.entry_count) * u64(h.entry_size)
	crc := max(u32)
	for done := u64(0); done < bytes; done += block_size {
		if !scan_read(l, h.entries_lba + done / block_size) {
			return 0, 0, false
		}
		used := min(bytes - done, block_size)
		crc = crc32_add(crc, l.block[:used])
		for at := u64(0); at < used; at += u64(h.entry_size) {
			p := entry_read(l.block[at:][:h.entry_size])
			if p.type_guid == {} { // an unused entry
				continue
			}
			// Drivers 5.3
			if p.first_block < h.first_usable || p.last_block > h.last_usable || p.first_block > p.last_block {
				skipped += 1
			} else {
				p.disk, p.block_size = l.disk, dev.block_size
			}
			l.found[found] = p // no more than entries, which are at most GPT_ENTRIES_MOST
			found += 1
		}
	}
	if ~crc != h.entries_crc {
		return 0, 0, false
	}
	if overlaps_mark(l.found[:found]) { // also with those that are skipped
		log.line("WARN", "GPT: overlapping partitions, treating them as read-only")
	}
	all := found
	found = 0
	for p in l.found[:all] {
		if p.disk != {} {
			l.found[found] = p
			found += 1
		}
	}
	return found, skipped, true
}

// https://uefi.org/specs/UEFI/2.11/05_GUID_Partition_Table_Format.html#gpt-header
@(private)
header_read :: proc "contextless" (l: ^Scan, dev: Device, lba: u64) -> (h: Gpt_Header, ok: bool) {
	block_size := u64(dev.block_size)
	if !scan_read(l, lba) {
		return
	}
	r := dsa.Reader{data = l.block[:block_size]}
	signature := dsa.reader_read(&r, u64)
	dsa.reader_skip(&r, 4) // revision
	header_size := dsa.reader_read(&r, u32)
	header_crc := dsa.reader_read(&r, u32)
	dsa.reader_skip(&r, 4)
	my_lba := dsa.reader_read(&r, u64)
	dsa.reader_skip(&r, 8) // the other header
	h.first_usable = dsa.reader_read(&r, u64)
	h.last_usable = dsa.reader_read(&r, u64)
	dsa.reader_skip(&r, 16) // disk GUID
	h.entries_lba = dsa.reader_read(&r, u64)
	h.entry_count = dsa.reader_read(&r, u32)
	h.entry_size = dsa.reader_read(&r, u32)
	h.entries_crc = dsa.reader_read(&r, u32)

	if signature != GPT_SIGNATURE || my_lba != lba ||
	   header_size < GPT_HEADER_BYTES || u64(header_size) > block_size {
		return
	}
	(^u32)(&l.block[16])^ = 0 // the checksum is taken with its own field as zero
	if ~crc32_add(max(u32), l.block[:header_size]) != header_crc {
		return
	}
	// A power of two no larger than a block, so no entry straddles two.
	if h.entry_size < GPT_ENTRY_BYTES || u64(h.entry_size) > block_size ||
	   h.entry_size & (h.entry_size - 1) != 0 || h.entry_count > GPT_ENTRIES_MOST {
		return
	}
	// The last block holds the backup header, so nothing usable reaches it.
	if h.first_usable < 2 || h.first_usable > h.last_usable || h.last_usable > dev.total_blocks - 2 {
		return
	}
	// The array lies between its header and the usable range: after the first, before the backup.
	blocks := (u64(h.entry_count) * u64(h.entry_size) + block_size - 1) / block_size
	low, high := u64(2), h.first_usable
	if lba != 1 {
		low, high = h.last_usable + 1, lba
	}
	if h.entries_lba < low || h.entries_lba > high || blocks > high - h.entries_lba {
		return
	}
	return h, true
}

@(private)
entry_read :: proc "contextless" (bytes: []u8) -> (p: Partition) {
	r := dsa.Reader{data = bytes}
	p.type_guid = transmute(uefi.GUID)dsa.reader_read(&r, u128)
	p.guid = transmute(uefi.GUID)dsa.reader_read(&r, u128)
	p.first_block = dsa.reader_read(&r, u64)
	p.last_block = dsa.reader_read(&r, u64)
	dsa.reader_skip(&r, 8) // attributes
	for &c in p.name { // UTF-16
		unit := dsa.reader_read(&r, u16)
		if unit == 0 {
			break
		}
		c = u8(unit) if unit >= 0x20 && unit <= 0x7E else '?'
	}
	return
}

// https://uefi.org/specs/UEFI/2.11/04_EFI_System_Table.html#efi-table-header
// UEFI's CRC32 is the CCITT one, polynomial 0x04C11DB7, taken here bit by bit from the low end.
@(private)
crc32_add :: proc "contextless" (crc: u32, bytes: []u8) -> u32 {
	crc := crc
	for b in bytes {
		crc ~= u32(b)
		for _ in 0 ..< 8 {
			crc = crc >> 1 ~ (0xEDB8_8320 & -(crc & 1))
		}
	}
	return crc
}
