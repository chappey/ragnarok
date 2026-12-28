package meta

import "core:crypto"
import "core:fmt"
import "core:hash"
import "core:strings"
import "../userspace/lib/fs/fat"

// Writes GPT disk images and FAT32 volumes, entirely in memory.

IMAGE_SIZE :: 128 * 1024 * 1024 // our choice: room for two systems, see lib:fs/fat replace. FAT32 needs at least 65,525 clusters
USB_SIZE   :: 1024 * 1024 + IMAGE_SIZE + FILES_SIZE + 1024 * 1024 // both volumes, with room for the tables
LABEL      :: "RAGNAROK"
SECTOR     :: 512
PART_START :: 2048 // 1 MiB alignment
GPT_ENTRIES_SECTORS :: 32
RESERVED   :: 32
END_OF_CHAIN :: 0x0FFF_FFFF

// GUIDs in on-disk (mixed-endian) byte order
GUID_ESP  :: [16]u8{0x28, 0x73, 0x2A, 0xC1, 0x1F, 0xF8, 0xD2, 0x11, 0xBA, 0x4B, 0x00, 0xA0, 0xC9, 0x3E, 0xC9, 0x3B}

Node :: struct {
	name:     string, // ASCII. On FAT, one that is not 8.3 in upper case gets a long name
	data:     []u8,
	children: []Node, // non-nil for directories
}

Volume :: struct {
	fat, data:    []u8, // first FAT copy; cluster 2 onwards
	next_cluster: u32,
}

put :: proc(b: []u8, off: int, v: $T) {
	v := v
	copy(b[off:], (cast([^]u8)&v)[:size_of(T)])
}

// Microsoft FAT 1.03, "Boot Sector and BPB" and "FAT32 FSInfo Sector Structure"
write_image :: proc(path: string, root: []Node) {
	img := make([]u8, IMAGE_SIZE)
	system: Partition = {type = GUID_ESP, label = LABEL, guid = guid_fixed(1)}
	write_gpt(img, {&system}, guid_fixed(2))
	fat_volume_make(system, root)
	image_write(path, img)
}

fat_volume_make :: proc(p: Partition, root: []Node) {
	part := p.bytes
	sectors := len(part) / SECTOR
	fat_sectors := (sectors - RESERVED) / 128 + 1 // one-sector clusters, 4 bytes each
	data_start := RESERVED + 2 * fat_sectors
	clusters := sectors - data_start

	vol := Volume{
		fat          = part[RESERVED * SECTOR:][:fat_sectors * SECTOR],
		data         = part[data_start * SECTOR:],
		next_cluster = 2,
	}
	put(vol.fat, 0, u32(0x0FFF_FFF8))
	put(vol.fat, 4, u32(END_OF_CHAIN))
	write_dir(&vol, root, 0, LABEL)
	copy(part[(RESERVED + fat_sectors) * SECTOR:], vol.fat)

	volume_label := fmt.tprintf("%-11s", LABEL)
	bs := part[:SECTOR]
	copy(bs, "\xEB\x58\x90RAGNAROK")
	put(bs, 11, u16(SECTOR))
	bs[13] = 1 // sectors per cluster
	put(bs, 14, u16(RESERVED))
	bs[16] = 2 // FAT copies
	bs[21] = 0xF8
	put(bs, 24, u16(63))
	put(bs, 26, u16(255))
	put(bs, 28, u32(p.start))
	put(bs, 32, u32(sectors))
	put(bs, 36, u32(fat_sectors))
	put(bs, 44, u32(2)) // root cluster
	put(bs, 48, u16(1)) // FSInfo sector
	put(bs, 50, u16(6)) // backup boot sector
	bs[64] = 0x80
	bs[66] = 0x29
	put(bs, 67, hash.crc32(transmute([]u8)string(LABEL)))
	copy(bs[71:], volume_label)
	copy(bs[82:], "FAT32   ")
	put(bs, 510, u16(0xAA55))

	info := part[SECTOR:][:SECTOR]
	put(info, 0, u32(0x4161_5252))
	put(info, 484, u32(0x6141_7272))
	put(info, 488, u32(clusters) - (vol.next_cluster - 2))
	put(info, 492, vol.next_cluster)
	put(info, 508, u32(0xAA55_0000))
	copy(part[6 * SECTOR:], part[:2 * SECTOR])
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
			fail("the partitions are larger than the disk")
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

// Reserves a cluster chain and returns its first cluster and contents.
alloc_chain :: proc(vol: ^Volume, size: int) -> (first: u32, buf: []u8) {
	count := u32((size + SECTOR - 1) / SECTOR)
	first = vol.next_cluster
	if int(first - 2 + count) * SECTOR > len(vol.data) {
		fail("disk image is full")
	}
	for i in 0 ..< count {
		put(vol.fat, int(first + i) * 4, first + i + 1 if i + 1 < count else u32(END_OF_CHAIN))
	}
	vol.next_cluster += count
	return first, vol.data[int(first - 2) * SECTOR:][:size]
}

// parent is 0 when the parent is the root, as FAT requires for ".." entries.
write_dir :: proc(vol: ^Volume, nodes: []Node, parent: u32, label := "") -> u32 {
	slots := 2 + len(nodes) // after the label, or "." and ".."
	for n in nodes {
		slots += long_entries(n.name)
	}
	self, buf := alloc_chain(vol, slots * 32)

	pos := 0
	if label != "" {
		put_entry(buf, &pos, fmt.tprintf("%-11s", label), 0x08, 0, 0)
	} else {
		put_entry(buf, &pos, ".          ", 0x10, self, 0)
		put_entry(buf, &pos, "..         ", 0x10, parent, 0)
	}

	for n, i in nodes {
		first: u32
		attr := u8(0x20)
		if n.children != nil {
			attr = 0x10
			first = write_dir(vol, n.children, 0 if label != "" else self)
		} else if len(n.data) > 0 {
			contents: []u8
			first, contents = alloc_chain(vol, len(n.data))
			copy(contents, n.data)
		}
		stem, _, ext := strings.partition(n.name, ".")
		short := fmt.tprintf("%-8s%-3s", stem, ext)
		if long_entries(n.name) > 0 {
			short = strings.to_upper(fmt.tprintf("%-8s%-3s", fmt.tprintf("%s~%d", stem[:min(len(stem), 5)], i), ext[:min(len(ext), 3)]))
			put_long_name(buf, &pos, n.name, short)
		}
		put_entry(buf, &pos, short, attr, first, u32(len(n.data)))
	}
	return self
}

LONG_UNITS :: 13 // characters in one entry of a long name

// How many entries a name needs in front of its own.
long_entries :: proc(name: string) -> int {
	stem, _, ext := strings.partition(name, ".")
	is_short := len(stem) <= 8 && len(ext) <= 3 && name == strings.to_upper(name)
	return 0 if is_short else (len(name) + LONG_UNITS - 1) / LONG_UNITS
}

// Microsoft FAT 1.03, "FAT Long Directory Entries": the end of the name comes first.
put_long_name :: proc(buf: []u8, pos: ^int, name, short: string) {
	raw: [11]u8
	copy(raw[:], short)
	checksum := fat.short_sum(raw)
	count := long_entries(name)
	for number := count; number > 0; number -= 1 {
		e := buf[pos^:][:32]
		e[0] = u8(number) | (0x40 if number == count else 0)
		e[11] = 0x0F
		e[13] = checksum
		for unit in 0 ..< LONG_UNITS {
			at := (number - 1) * LONG_UNITS + unit
			character := u16(name[at]) if at < len(name) else 0 if at == len(name) else 0xFFFF
			offset := 1 if unit < 5 else 4 if unit < 11 else 6 // the units are in three places
			put(e, offset + unit * 2, character)
		}
		pos^ += 32
	}
}

// Microsoft FAT 1.03, "FAT Directory Structure"
put_entry :: proc(buf: []u8, pos: ^int, name: string, attr: u8, cluster, size: u32) {
	e := buf[pos^:][:32]
	copy(e[:11], name)
	e[11] = attr
	put(e, 16, u16(0x21)) // created 1980-01-01
	put(e, 20, u16(cluster >> 16))
	put(e, 24, u16(0x21)) // modified
	put(e, 26, u16(cluster))
	put(e, 28, size)
	pos^ += 32
}
