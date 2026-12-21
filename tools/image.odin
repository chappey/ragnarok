package tools

import "core:fmt"
import "core:hash"
import "core:os"
import "core:strings"

// Writes a GPT disk image holding one FAT32 partition, entirely in memory.

SECTOR     :: 512
PART_START :: 2048 // 1 MiB alignment
GPT_ENTRIES_SECTORS :: 32
RESERVED   :: 32
END_OF_CHAIN :: 0x0FFF_FFFF

// GUIDs in on-disk (mixed-endian) byte order
GUID_ESP  :: [16]u8{0x28, 0x73, 0x2A, 0xC1, 0x1F, 0xF8, 0xD2, 0x11, 0xBA, 0x4B, 0x00, 0xA0, 0xC9, 0x3E, 0xC9, 0x3B}
GUID_DATA :: [16]u8{0xA2, 0xA0, 0xD0, 0xEB, 0xE5, 0xB9, 0x33, 0x44, 0x87, 0xC0, 0x68, 0xB6, 0xB7, 0x26, 0x99, 0xC7}

Node :: struct {
	name:     string,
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

write_image :: proc(path: string, size_mib: int, label: string, type_guid: [16]u8, root: []Node) {
	img := make([]u8, size_mib * 1024 * 1024)
	total := len(img) / SECTOR
	part_end := total - GPT_ENTRIES_SECTORS - 2 // last usable LBA, inclusive
	write_gpt(img, total, part_end, label, type_guid)

	part := img[PART_START * SECTOR:(part_end + 1) * SECTOR]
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
	write_dir(&vol, root, 0, label)
	copy(part[(RESERVED + fat_sectors) * SECTOR:], vol.fat)

	volume_label := fmt.tprintf("%-11s", label)
	bs := part[:SECTOR]
	copy(bs, "\xEB\x58\x90RAGNAROK")
	put(bs, 11, u16(SECTOR))
	bs[13] = 1 // sectors per cluster
	put(bs, 14, u16(RESERVED))
	bs[16] = 2 // FAT copies
	bs[21] = 0xF8
	put(bs, 24, u16(63))
	put(bs, 26, u16(255))
	put(bs, 28, u32(PART_START))
	put(bs, 32, u32(sectors))
	put(bs, 36, u32(fat_sectors))
	put(bs, 44, u32(2)) // root cluster
	put(bs, 48, u16(1)) // FSInfo sector
	put(bs, 50, u16(6)) // backup boot sector
	bs[64] = 0x80
	bs[66] = 0x29
	put(bs, 67, hash.crc32(transmute([]u8)label))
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

	if err := os.write_entire_file(path, img); err != nil {
		fail("cannot write %s: %v", path, err)
	}
}

write_gpt :: proc(img: []u8, total, part_end: int, label: string, type_guid: [16]u8) {
	// Protective MBR
	img[446 + 2] = 0x02
	img[446 + 4] = 0xEE
	put(img, 446 + 5, u32(0x00FF_FFFF))
	put(img, 446 + 8, u32(1))
	put(img, 446 + 12, u32(total - 1))
	put(img, 510, u16(0xAA55))

	// Stable per-image GUIDs keep builds reproducible
	guid := [16]u8{0 = 1, 7 = 0x40, 8 = 0x80}
	copy(guid[9:], label[max(0, len(label) - 7):])

	entries := img[2 * SECTOR:][:GPT_ENTRIES_SECTORS * SECTOR]
	put(entries, 0, type_guid)
	put(entries, 16, guid)
	put(entries, 32, u64(PART_START))
	put(entries, 40, u64(part_end))
	for i in 0 ..< len(label) {
		entries[56 + i * 2] = label[i]
	}
	guid[0] = 2
	copy(img[(total - 1 - GPT_ENTRIES_SECTORS) * SECTOR:], entries)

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
	header(img, 1, total - 1, 2, part_end, guid, entries)
	header(img, total - 1, 1, total - 1 - GPT_ENTRIES_SECTORS, part_end, guid, entries)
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
	slots := 2 // label, or "." and ".."
	for n in nodes {
		slots += 1 + (len(n.name) + 12) / 13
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
		short, needs_long := short_name(n.name, i)
		if needs_long {
			put_long_name(buf, &pos, n.name, short)
		}
		put_entry(buf, &pos, short, attr, first, u32(len(n.data)))
	}
	return self
}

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

// Names are expected to be upper case; only over-long ones need a long name.
short_name :: proc(name: string, index: int) -> (short: string, needs_long: bool) {
	stem, ext := name, ""
	if dot := strings.last_index_byte(name, '.'); dot >= 0 {
		stem, ext = name[:dot], name[dot + 1:]
	}
	if len(stem) > 8 || len(ext) > 3 {
		needs_long = true
		suffix := fmt.tprintf("~%d", index + 1)
		stem = strings.concatenate({stem[:min(len(stem), 8 - len(suffix))], suffix})
		ext = ext[:min(len(ext), 3)]
	}
	return fmt.tprintf("%-8s%-3s", stem, ext), needs_long
}

put_long_name :: proc(buf: []u8, pos: ^int, name, short: string) {
	sum: u8
	for i in 0 ..< len(short) {
		sum = (sum >> 1 | sum << 7) + short[i]
	}
	offsets := [13]int{1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30}
	count := (len(name) + 12) / 13
	for part := count; part > 0; part -= 1 {
		e := buf[pos^:][:32]
		e[0] = u8(part) | (0x40 if part == count else 0)
		e[11] = 0x0F
		e[13] = sum
		for off, i in offsets {
			c := (part - 1) * 13 + i
			put(e, off, u16(name[c]) if c < len(name) else u16(0) if c == len(name) else u16(0xFFFF))
		}
		pos^ += 32
	}
}
