/*
Disks without a GUID Partition Table, as most sticks and cards are: with a Master Boot Record, or with one volume on all
of it. Nothing here has a checksum, so each number is held against the size of the disk. It only reads, through whoever
calls it. Drivers 5.7

The Master Boot Record is as in Microsoft's "How Basic Disks and Volumes Work":
https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-server-2003/cc739412(v=ws.10)
*/
package mbr

import "base:intrinsics"

RANGES_MOST :: 4 + LINKS_MOST
LINKS_MOST  :: 128 // tables of an extended partition; no more drives than that are in one, as the text above says

// Reads one block, of which `sector` gets the first 512 bytes.
Read :: proc "contextless" (user_ptr: rawptr, lba: u64, sector: ^[512]u8) -> bool

Kind :: enum {
	None, // nothing that this knows
	Gpt, // it has only what stands for a GPT, whatever became of that
	Table,
	Volume, // all of the disk is one
}

// Blocks of the disk, both inclusive
Range :: struct {
	first, last: u64,
}

Layout :: struct {
	kind:    Kind,
	ranges:  [RANGES_MOST]Range,
	count:   int,
	skipped: int, // that are not on the disk, or not in the extended partition that has them
	links:   [LINKS_MOST]u64, // blocks with a table that were followed
	link_count: int,
}

@(private)
Entry :: struct #packed {
	flag:   u8, // 0x80 for one to start from, or else 0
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
	return type == 0x05 || type == 0x0F || type == 0x85 // the last one is of Linux
}

@(private)
table_read :: proc "contextless" (sector: ^[512]u8) -> (entries: [4]Entry, ok: bool) {
	if sector[510] != 0x55 || sector[511] != 0xAA {
		return
	}
	return intrinsics.unaligned_load((^[4]Entry)(&sector[ENTRIES_AT])), true
}

// Whether that is the first sector of a FAT or exFAT volume, from what no code to start a machine has at these places.
// Their services check all of it. A FAT volume ends in the same two bytes as a table, so this has to be asked first.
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
	root, small, large := u16_at(sector, 17), u16_at(sector, 19), u16_at(sector, 32) | u16_at(sector, 34) // sectors of all
	if u16_at(sector, 22) != 0 { // the sectors of a table, of FAT12 and FAT16
		return root != 0 && small | large != 0
	}
	return root == 0 && small == 0 && large != 0 && u16_at(sector, 36) | u16_at(sector, 38) != 0
}

// Looks at a disk of so many blocks. Whatever is on it, `ranges` are on the disk, and this reads at most 1 + LINKS_MOST
// blocks. The ranges can overlap.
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
		if e.flag & 0x7F != 0 { // then these are not entries, but part of something else, such as a volume of a kind that we do not know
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

// The drives in an extended partition: each has a table in front of it, whose first entry is the drive and whose second
// one leads to the next table. The drive counts from its own table, and the next table from the start of the extended
// partition. That is how Linux reads them (block/partitions/msdos.c, parse_extended), as the text of Microsoft leaves it
// open. No table is read twice, so a circle ends.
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