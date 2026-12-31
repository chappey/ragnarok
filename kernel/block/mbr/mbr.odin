/*
Finds the volumes of disks without a GPT, such as most USB sticks: from a Master Boot Record, or one volume that fills
the disk. Nothing here has a checksum, so every number is checked against the size of the disk. Drivers 5.7

The Master Boot Record is as in Microsoft's "How Basic Disks and Volumes Work":
https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-server-2003/cc739412(v=ws.10)
*/
// [doc:drivers#5] (5.7)
package mbr

import "base:intrinsics"

RANGES_MOST :: 4 + LINKS_MOST
LINKS_MOST  :: 128 // logical drives in an extended partition, at most, according to the text above

// Reads one block, of which `sector` gets the first 512 bytes.
Read :: proc "contextless" (user_ptr: rawptr, lba: u64, sector: ^[512]u8) -> bool

Kind :: enum {
	None, // not recognized
	Gpt, // a protective MBR, even if the GPT itself is invalid
	Table,
	Volume, // one volume without a table
}

// Blocks of the disk, both inclusive
Range :: struct {
	first, last: u64,
}

Layout :: struct {
	kind:    Kind,
	ranges:  [RANGES_MOST]Range,
	count:   int,
	skipped: int, // ranges outside the disk or their extended partition
	links:   [LINKS_MOST]u64, // tables already read
	link_count: int,
}

@(private)
Entry :: struct #packed {
	flag:   u8, // 0x80 if bootable, else 0
	unused: [3]u8,
	type:   u8, // the "System ID"
	last:   [3]u8,
	start:  u32le, // the "Relative Sectors"
	blocks: u32le,
}
#assert(size_of(Entry) == 16)

@(private)
ENTRIES_AT :: 446
TYPE_GPT :: u8(0xEE)

@(private)
is_extended :: proc "contextless" (type: u8) -> bool {
	return type == 0x05 || type == 0x0F || type == 0x85 // 0x85 is from Linux
}

@(private)
table_read :: proc "contextless" (sector: ^[512]u8) -> (entries: [4]Entry, ok: bool) {
	if sector[510] != 0x55 || sector[511] != 0xAA {
		return
	}
	return intrinsics.unaligned_load((^[4]Entry)(&sector[ENTRIES_AT])), true
}

// Whether this is the boot sector of a FAT or exFAT volume, by fields that boot code would not match by chance. Check
// this before reading a table, as both have the same signature. The file system services validate the rest.
// Microsoft FAT 1.03, "Boot Sector and BPB Structure"
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#31-main-and-backup-boot-sector-sub-regions
is_volume :: proc "contextless" (sector: ^[512]u8) -> bool {
	if sector[510] != 0x55 || sector[511] != 0xAA {
		return false
	}
	u16_at :: proc "contextless" (s: ^[512]u8, at: int) -> u32 {
		return u32(s[at]) | u32(s[at + 1]) << 8
	}
	if string(sector[3:11]) == "EXFAT   " {
		for b in sector[11:64] { // MustBeZero
			if b != 0 {
				return false
			}
		}
		return true
	}
	bytes, clusters := u16_at(sector, 11), sector[13]
	if sector[0] != 0xEB && sector[0] != 0xE9 || bytes < 512 || bytes > 4096 || bytes & (bytes - 1) != 0 ||
	   clusters == 0 || clusters & (clusters - 1) != 0 || u16_at(sector, 14) == 0 || sector[16] == 0 || // reserved sectors, tables
	   sector[21] != 0xF0 && sector[21] < 0xF8 {
		return false
	}
	root, small, large := u16_at(sector, 17), u16_at(sector, 19), u16_at(sector, 32) | u16_at(sector, 34) // total sectors, 16 and 32 bits
	if u16_at(sector, 22) != 0 { // sectors per FAT, on FAT12 and FAT16
		return root != 0 && small | large != 0
	}
	return root == 0 && small == 0 && large != 0 && u16_at(sector, 36) | u16_at(sector, 38) != 0
}

// Finds the volumes of a disk with `blocks` blocks. The ranges are always within the disk, but can overlap. Reads at most
// 1 + LINKS_MOST blocks.
layout_read :: proc "contextless" (l: ^Layout, blocks: u64, read: Read, user_ptr: rawptr) {
	l.kind, l.count, l.skipped, l.link_count = .None, 0, 0, 0
	sector: [512]u8
	if blocks == 0 || !read(user_ptr, 0, &sector) {
		return
	}
	if is_volume(&sector) {
		l.kind, l.count, l.ranges[0] = .Volume, 1, {0, blocks - 1}
		return
	}
	entries, ok := table_read(&sector)
	if !ok {
		return
	}
	any := false
	for e in entries {
		if e.type == TYPE_GPT {
			l.kind = .Gpt
			return
		}
		if e.flag & 0x7F != 0 { // not a partition table, but perhaps an unknown file system
			return
		}
		any ||= e.type != 0
	}
	if !any {
		return
	}
	l.kind = .Table
	for e in entries {
		if e.type == 0 || e.blocks == 0 {
			continue
		}
		range := Range{u64(e.start), u64(e.start) + u64(e.blocks) - 1}
		if range.first == 0 || range.last >= blocks {
			l.skipped += 1
		} else if is_extended(e.type) {
			chain_follow(l, range, read, user_ptr)
		} else {
			range_add(l, range)
		}
	}
}

@(private)
range_add :: proc "contextless" (l: ^Layout, range: Range) {
	if l.count < len(l.ranges) {
		l.ranges[l.count] = range
		l.count += 1
	} else {
		l.skipped += 1
	}
}

// Adds the logical drives of an extended partition. Each has its own table: the first entry is the drive, relative to
// that table, and the second links to the next table, relative to the extended partition. The specification leaves this
// open; it follows Linux (block/partitions/msdos.c, parse_extended). No table is read twice, so a cycle ends.
@(private)
chain_follow :: proc "contextless" (l: ^Layout, extended: Range, read: Read, user_ptr: rawptr) {
	for at := extended.first; l.link_count < len(l.links); {
		for link in l.links[:l.link_count] {
			if link == at {
				return
			}
		}
		l.links[l.link_count] = at
		l.link_count += 1
		sector: [512]u8
		if !read(user_ptr, at, &sector) {
			return
		}
		entries, ok := table_read(&sector)
		if !ok {
			return
		}
		next := u64(0)
		for e in entries[:2] {
			if e.type == 0 || e.blocks == 0 {
				continue
			}
			if is_extended(e.type) {
				next = extended.first + u64(e.start) if next == 0 else next
				continue
			}
			range := Range{at + u64(e.start), at + u64(e.start) + u64(e.blocks) - 1}
			if range.first == at || range.last > extended.last {
				l.skipped += 1
			} else {
				range_add(l, range)
			}
		}
		if next == 0 {
			return
		}
		if next > extended.last {
			l.skipped += 1
			return
		}
		at = next
	}
}