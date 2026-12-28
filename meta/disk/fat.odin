package disk

import "core:fmt"
import "core:hash"
import "core:strings"
import "../../userspace/lib/fs/fat"
import "../host"

RESERVED     :: 32
END_OF_CHAIN :: 0x0FFF_FFFF

Volume :: struct {
	fat, data:    []u8, // first FAT copy; cluster 2 onwards
	next_cluster: u32,
}

// Microsoft FAT 1.03, "Boot Sector and BPB" and "FAT32 FSInfo Sector Structure"
write_image :: proc(path: string, root: []Node) {
	img := make([]u8, IMAGE_SIZE)
	system: Partition = {type = GUID_ESP, label = LABEL, guid = guid_fixed(1)}
	write_gpt(img, {&system}, guid_fixed(2))
	fat_volume_make(system, root)
	host.image_write(path, img)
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

// Reserves a cluster chain and returns its first cluster and contents.
alloc_chain :: proc(vol: ^Volume, size: int) -> (first: u32, buf: []u8) {
	count := u32((size + SECTOR - 1) / SECTOR)
	first = vol.next_cluster
	if int(first - 2 + count) * SECTOR > len(vol.data) {
		host.fail("disk image is full")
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
