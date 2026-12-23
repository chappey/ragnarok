package meta

import "core:fmt"
import "core:os"
import "core:unicode"

// The disk that Ragnarok may write to: one partition of its own type, with an empty exFAT volume.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification

FILES_IMAGE   :: "files.img" // not in build/, as nothing may delete what was saved
FILES_SIZE    :: 256 * 1024 * 1024
CLUSTER_SHIFT :: 3 // 4 KiB
CLUSTER       :: SECTOR << CLUSTER_SHIFT
FAT_OFFSET    :: 24 // sectors
// block.OUR_TYPE, as it is on the disk
GUID_OURS :: [16]u8{0x6E, 0xF7, 0x1E, 0x21, 0x28, 0x31, 0xEE, 0x47, 0x8C, 0x92, 0x6C, 0xD7, 0x2A, 0x22, 0x21, 0x31}

// Makes an empty disk, unless there is one.
files_image_make :: proc(path: string) {
	if os.exists(path) {
		return
	}
	img := make([]u8, FILES_SIZE)
	part := write_gpt(img, GUID_OURS, "FILES", 3)
	sectors := len(part) / SECTOR
	fat_sectors := sectors >> CLUSTER_SHIFT / 128 + 1
	heap := (FAT_OFFSET + fat_sectors + 7) &~ 7
	clusters := (sectors - heap) >> CLUSTER_SHIFT

	upcase := upcase_table()
	bitmap_bytes := (clusters + 7) / 8
	bitmap_clusters := (bitmap_bytes + CLUSTER - 1) / CLUSTER
	upcase_clusters := (len(upcase) + CLUSTER - 1) / CLUSTER
	used := bitmap_clusters + upcase_clusters + 1 // the bitmap, the up-case table, and the root directory
	root := part[heap * SECTOR + (used - 1) * CLUSTER:]

	fat := part[FAT_OFFSET * SECTOR:]
	put(fat, 0, u32(0xFFFF_FFF8))
	put(fat, 4, u32(0xFFFF_FFFF))
	for i in 0 ..< used {
		ends := i == bitmap_clusters - 1 || i >= used - 2
		put(fat, (2 + i) * 4, u32(0xFFFF_FFFF) if ends else u32(3 + i))
		part[heap * SECTOR + i / 8] |= 1 << uint(i % 8)
	}
	copy(part[heap * SECTOR + bitmap_clusters * CLUSTER:], upcase)

	root[0] = 0x81
	put(root, 20, u32(2))
	put(root, 24, u64(bitmap_bytes))
	root[32] = 0x82
	put(root, 32 + 4, sum_32(upcase))
	put(root, 32 + 20, u32(2 + bitmap_clusters))
	put(root, 32 + 24, u64(len(upcase)))

	b := part[:12 * SECTOR]
	copy(b, "\xEB\x76\x90EXFAT   ")
	put(b, 64, u64(PART_START))
	put(b, 72, u64(sectors))
	put(b, 80, u32(FAT_OFFSET))
	put(b, 84, u32(fat_sectors))
	put(b, 88, u32(heap))
	put(b, 92, u32(clusters))
	put(b, 96, u32(1 + used))
	put(b, 100, u32(0x5241_474E)) // serial number
	put(b, 104, u16(0x0100))
	b[108], b[109], b[110], b[111], b[112] = 9, CLUSTER_SHIFT, 1, 0x80, 0xFF
	for &byte in b[120:510] {
		byte = 0xF4
	}
	for i in 0 ..< 9 {
		put(b, i * SECTOR + 510, u16(0xAA55))
	}
	sum := sum_32(b[:11 * SECTOR], boot = true)
	for i in 0 ..< SECTOR / 4 {
		put(b, 11 * SECTOR + i * 4, sum)
	}
	copy(part[12 * SECTOR:], b)
	// Whole or not at all, as others may be waiting to start from it.
	new := fmt.tprintf("%s.%d", path, os.get_pid())
	write_file(new, img)
	if err := os.rename(new, path); err != nil {
		os.remove(new)
		if !os.exists(path) {
			fail("cannot make %s: %v", path, err)
		}
	}
}

sum_32 :: proc(data: []u8, boot := false) -> (sum: u32) {
	for byte, i in data {
		if !boot || (i != 106 && i != 107 && i != 112) {
			sum = (sum >> 1 | sum << 31) + u32(byte)
		}
	}
	return
}

// Every character of 16 bits, where 0xFFFF and a count stand for that many that are their own upper case.
upcase_table :: proc() -> []u8 {
	out: [dynamic]u8
	upper :: proc(c: int) -> int {
		up := int(unicode.to_upper(rune(c)))
		return up if up <= 0xFFFF && (c < 0xD800 || c > 0xDFFF) && (c >= 128 || up < 128) else c
	}
	for c := 0; c <= 0xFFFF; {
		run := 0
		for c + run <= 0xFFFF && upper(c + run) == c + run {
			run += 1
		}
		if run > 2 {
			append(&out, 0xFF, 0xFF, u8(run), u8(run >> 8))
			c += run
		} else {
			append(&out, u8(upper(c)), u8(upper(c) >> 8))
			c += 1
		}
	}
	return out[:]
}
