package disk

import "core:crypto"
import "core:hash"
import "../host"

// Images of whole disks, made in memory: tables of partitions, and in fat.odin and exfat.odin what is in them.

IMAGE_SIZE :: 128 * 1024 * 1024 // our choice: room for two systems, see lib:fs/fat replace. FAT32 needs at least 65,525 clusters
FILES_SIZE :: 256 * 1024 * 1024 // our choice
USB_SIZE   :: 1024 * 1024 + IMAGE_SIZE + FILES_SIZE + 1024 * 1024 // both volumes, with room for the tables
LABEL      :: "RAGNAROK"
SECTOR     :: 512
PART_START :: 2048 // 1 MiB alignment
GPT_ENTRIES_SECTORS :: 32

// GUIDs in on-disk (mixed-endian) byte order
GUID_ESP  :: [16]u8{0x28, 0x73, 0x2A, 0xC1, 0x1F, 0xF8, 0xD2, 0x11, 0xBA, 0x4B, 0x00, 0xA0, 0xC9, 0x3E, 0xC9, 0x3B}
GUID_OURS :: [16]u8{0x6E, 0xF7, 0x1E, 0x21, 0x28, 0x31, 0xEE, 0x47, 0x8C, 0x92, 0x6C, 0xD7, 0x2A, 0x22, 0x21, 0x31} // block.OUR_TYPE

Node :: struct {
	name:     string, // ASCII. On FAT, one that is not 8.3 in upper case gets a long name
	data:     []u8,
	children: []Node, // non-nil for directories
}

put :: proc(b: []u8, off: int, v: $T) {
	v := v
	copy(b[off:], (cast([^]u8)&v)[:size_of(T)])
}

Partition :: struct {
	type:   [16]u8,
	label:  string,
	guid:   [16]u8, // of its own
	size:   int, // in bytes; 0 for all that is left
	// By write_gpt
	start:  int, // sectors
	bytes:  []u8,
}

// The same each time, for an image that no other disk is ever beside but those with other numbers.
guid_fixed :: proc(number: u8) -> [16]u8 {
	return {0 = number, 7 = 0x40, 8 = 0x80, 15 = 1}
}

// https://www.rfc-editor.org/rfc/rfc9562.html#section-5.4, in on-disk byte order
guid_random :: proc() -> (guid: [16]u8) {
	crypto.rand_bytes(guid[:])
	guid[7] = guid[7] & 0x0F | 0x40
	guid[8] = guid[8] & 0x3F | 0x80
	return
}

// Puts partitions one after the other between the two tables, and says where. `disk` is its GUID.
write_gpt :: proc(img: []u8, partitions: []^Partition, disk: [16]u8) {
	total := len(img) / SECTOR
	part_end := total - GPT_ENTRIES_SECTORS - 2 // last usable LBA, inclusive

	// https://uefi.org/specs/UEFI/2.11/05_GUID_Partition_Table_Format.html#protective-mbr
	img[446 + 2] = 0x02
	img[446 + 4] = 0xEE
	put(img, 446 + 5, u32(0x00FF_FFFF))
	put(img, 446 + 8, u32(1))
	put(img, 446 + 12, u32(total - 1))
	put(img, 510, u16(0xAA55))

	// https://uefi.org/specs/UEFI/2.11/05_GUID_Partition_Table_Format.html#gpt-partition-entry-array
	entries := img[2 * SECTOR:][:GPT_ENTRIES_SECTORS * SECTOR]
	at := PART_START
	for p, row in partitions {
		last := at + p.size / SECTOR - 1 if p.size != 0 else part_end
		if last > part_end {
			host.fail("the partitions are larger than the disk")
		}
		entry := entries[row * 128:][:128]
		put(entry, 0, p.type)
		put(entry, 16, p.guid)
		put(entry, 32, u64(at))
		put(entry, 40, u64(last))
		for c, i in p.label {
			entry[56 + i * 2] = u8(c)
		}
		p.start, p.bytes = at, img[at * SECTOR:(last + 1) * SECTOR]
		at = last + 1
	}
	copy(img[(total - 1 - GPT_ENTRIES_SECTORS) * SECTOR:], entries)

	// https://uefi.org/specs/UEFI/2.11/05_GUID_Partition_Table_Format.html#gpt-header
	header :: proc(img: []u8, lba, other, entries_lba, part_end: int, guid: [16]u8, entries: []u8) {
		h := img[lba * SECTOR:][:92]
		copy(h, "EFI PART")
		put(h, 8, u32(0x0001_0000))
		put(h, 12, u32(92))
		put(h, 24, u64(lba))
		put(h, 32, u64(other))
		put(h, 40, u64(2 + GPT_ENTRIES_SECTORS))
		put(h, 48, u64(part_end))
		put(h, 56, guid)
		put(h, 72, u64(entries_lba))
		put(h, 80, u32(128))
		put(h, 84, u32(128))
		put(h, 88, hash.crc32(entries))
		put(h, 16, hash.crc32(h))
	}
	header(img, 1, total - 1, 2, part_end, disk, entries)
	header(img, total - 1, 1, total - 1 - GPT_ENTRIES_SECTORS, part_end, disk, entries)
}

// The same with an MBR, as other systems do it on sticks and cards: three partitions, and from the fourth on drives in an
// extended one, each with a table in front of it.
// https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-server-2003/cc739412(v=ws.10)
write_mbr :: proc(img: []u8, partitions: []^Partition) {
	PRIMARY :: 3
	entry :: proc(img: []u8, table, row, type, start, count: int) {
		put(img, table * SECTOR + 446 + row * 16 + 4, u8(type))
		put(img, table * SECTOR + 446 + row * 16 + 8, [2]u32{u32(start), u32(count)})
		put(img, table * SECTOR + 510, u16(0xAA55))
	}
	at, extended, table := PART_START, 0, 0
	for p, row in partitions {
		sectors := p.size / SECTOR
		switch {
		case row < PRIMARY:
			entry(img, 0, row, 0x07, at, sectors)
		case row == PRIMARY:
			extended, table = at, at
			entry(img, 0, PRIMARY, 0x0F, extended, len(img) / SECTOR - extended)
		case:
			entry(img, table, 1, 0x05, at - extended, sectors)
			table = at
		}
		if row >= PRIMARY { // the table comes out of the room of its drive
			at += 8
			sectors -= 8
			entry(img, table, 0, 0x07, at - table, sectors)
		}
		p.start, p.bytes = at, img[at * SECTOR:][:sectors * SECTOR]
		at += sectors
	}
}
