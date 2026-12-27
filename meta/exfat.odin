package meta

import "core:fmt"
import "core:os"
import "core:time"
import "core:unicode"

// The disk that Ragnarok may write to: one partition of its own type, with an exFAT volume that has the samples.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification

FILES_IMAGE   :: "build/files.img" // kept by `meta -- clean`, like lms.key
FILES_SIZE    :: 256 * 1024 * 1024
CLUSTER_SHIFT :: 3 // 4 KiB
CLUSTER       :: SECTOR << CLUSTER_SHIFT
FAT_OFFSET    :: 24 // sectors
// block.OUR_TYPE, as it is on the disk
GUID_OURS :: [16]u8{0x6E, 0xF7, 0x1E, 0x21, 0x28, 0x31, 0xEE, 0x47, 0x8C, 0x92, 0x6C, 0xD7, 0x2A, 0x22, 0x21, 0x31}

EMPTY_IMAGE   :: CACHE_DIR + "/empty.img" // for ephemeral machines: only what every new disk has

// What every new disk has, for something to open in each app. From there on it is the user's.
samples_tree :: proc() -> []Node {
	nodes := make([]Node, 5)
	nodes[0] = {name = "bookmarks.ini", data = read_file("meta/samples/bookmarks.ini")}
	nodes[1] = {name = "samples", children = sample_files({
		"rfc1149_avian_ip.pdf", "voluspa_edda.pdf", "tcpip_field_ref.pdf", "welcome.md", "handbook.epub", "welcome.html", "valknut.jpg", "valknut.gif", "samples.zip",
		"before.txt", "after.txt", "changes.patch", "mandel.odin", "mandel.wasm", "pictures.rk", "worlds.json", "example.ini",
		"raven_alpha.png", "valknut_alpha.webp", "arbo_wild_hunt.webp", "ragnarok.ico", "horn.wav", "havamal.txt.gz", "runes.csv", "yule_plan.docx",
	})}
	nodes[2] = {name = "notes", children = sample_files({"quick_tour.md"})}
	nodes[3] = {name = "calendar", children = sample_files({"events.txt"})}
	nodes[4] = {name = "sheets", children = sample_files({"yule_feast.sheet", "yule_market.xlsx"})}
	return nodes
}

@(private = "file")
sample_files :: proc(names: []string) -> []Node {
	nodes := make([]Node, len(names))
	for name, i in names {
		nodes[i] = {name = name, data = read_file(fmt.tprintf("meta/samples/%s", name))}
	}
	return nodes
}

// The disk of ephemeral machines is made again once a sample has changed. If one of them has it open, the next will.
empty_image_make :: proc() {
	made, missing := os.modification_time_by_path(EMPTY_IMAGE)
	if missing == nil {
		files, err := os.read_all_directory_by_path("meta/samples", context.allocator)
		if err != nil {
			fail("cannot read meta/samples: %v", err)
		}
		for file in files {
			if time.diff(made, file.modification_time) > 0 {
				os.remove(EMPTY_IMAGE)
				break
			}
		}
	}
	files_image_make(EMPTY_IMAGE)
}

// Makes a disk with the samples, or brings what is new of them to the one that is there.
files_image_open :: proc(path: string) {
	if os.exists(path) {
		samples_bring(path)
		return
	}
	names: [dynamic]string
	tree_names(samples_tree(), "", &names)
	given_write(path, names[:]) // first: without the disk it means nothing
	files_image_make(path)
}

// Makes the disk of the user again, without anything that was on it.
files_image_reset :: proc() {
	if host_is_written(FILES_IMAGE) {
		fail("a machine is using %s", FILES_IMAGE)
	}
	if os.exists(FILES_IMAGE) {
		if err := os.remove(FILES_IMAGE); err != nil {
			fail("cannot delete %s: %v", FILES_IMAGE, err)
		}
	}
	files_image_open(FILES_IMAGE)
	fmt.printfln("Made a new %s with only the samples on it", FILES_IMAGE)
}

// Makes a disk with the samples, unless there is one.
files_image_make :: proc(path: string) {
	if os.exists(path) {
		return
	}
	img := make([]u8, FILES_SIZE)
	files: Partition = {type = GUID_OURS, label = "FILES", guid = guid_fixed(3)}
	write_gpt(img, {&files}, guid_fixed(4))
	exfat_volume_make(files, samples_tree())
	// Whole or not at all, as others may be waiting to start from it.
	new := fmt.tprintf("%s.%d", path, os.get_pid())
	if path == EMPTY_IMAGE {
		image_write(new, img)
	} else { // all of its room is taken now, and not when the computer of the user has none left
		write_file(new, img)
	}
	if err := os.rename(new, path); err != nil {
		os.remove(new)
		if !os.exists(path) {
			fail("cannot make %s: %v", path, err)
		}
	}
}

// With `free`, a file takes all but so many bytes of it.
exfat_volume_make :: proc(p: Partition, nodes: []Node, free := -1) {
	nodes := nodes
	part := p.bytes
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

	if free >= 0 {
		left := (clusters - used - clusters_wanted(nodes)) * CLUSTER - free
		if left < 0 {
			fail("a volume of %s cannot have %s free", size_text(i64(len(part))), size_text(i64(free)))
		}
		nodes = concat_nodes(nodes, {{name = "filler.bin", data = make([]u8, left)}})
	}
	v := Files_Volume{bitmap = part[heap * SECTOR:][:bitmap_bytes], heap = part[heap * SECTOR:], next = used, clusters = clusters}
	entries_put(&v, root[2 * 32:CLUSTER], nodes)

	b := part[:12 * SECTOR]
	copy(b, "\xEB\x76\x90EXFAT   ")
	put(b, 64, u64(p.start))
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
}

clusters_wanted :: proc(nodes: []Node) -> (count: int) {
	for n in nodes {
		count += 1 + clusters_wanted(n.children) if n.children != nil else (len(n.data) + CLUSTER - 1) / CLUSTER
	}
	return
}

concat_nodes :: proc(parts: ..[]Node) -> []Node {
	all: [dynamic]Node
	for p in parts {
		append(&all, ..p)
	}
	return all[:]
}

Files_Volume :: struct {
	bitmap, heap:   []u8,
	next, clusters: int, // the first that is free, and how many there are
}

// Puts files and folders into a folder. Each is one run of clusters, so the FAT says nothing of them.
@(private = "file")
entries_put :: proc(v: ^Files_Volume, into: []u8, nodes: []Node) {
	at := 0
	for n in nodes {
		data := n.data
		if n.children != nil {
			data = make([]u8, CLUSTER)
			entries_put(v, data, n.children)
		}
		first := 0
		if len(data) > 0 {
			first = v.next
			v.next += (len(data) + CLUSTER - 1) / CLUSTER
			if v.next > v.clusters {
				fail("no room for %s", n.name)
			}
			copy(v.heap[first * CLUSTER:], data)
			for i in first ..< v.next {
				v.bitmap[i / 8] |= 1 << uint(i % 8)
			}
		}
		set := entry_set(n, first, len(data))
		if at + len(set) > len(into) {
			fail("too many samples in a folder: %s", n.name)
		}
		at += copy(into[at:], set)
	}
}

// The entries of one file or folder of `size` bytes, which is one run of clusters from `first`, counted from 0.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#74-file-directory-entry
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#76-stream-extension-directory-entry
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#77-file-name-directory-entry
entry_set :: proc(n: Node, first, size: int) -> []u8 {
	STAMP :: u32((2026 - 1980) << 25 | 12 << 21 | 24 << 16 | 12 << 11) // our choice: so that the same samples give the same disk
	names := (len(n.name) + 14) / 15
	set := make([]u8, (2 + names) * 32)
	set[0], set[1] = 0x85, u8(1 + names)
	put(set, 4, u16(0x10 if n.children != nil else 0x20))
	for field in ([3]int{8, 12, 16}) {
		put(set, field, STAMP)
		set[22 + (field - 8) / 4] = 0x80 // UTC
	}
	stream := set[32:]
	stream[0], stream[1], stream[3] = 0xC0, 3 if size > 0 else 1, u8(len(n.name))
	put(stream, 8, u64(size))
	put(stream, 20, u32(first + 2 if size > 0 else 0))
	put(stream, 24, u64(size))
	hash := u16(0) // #764-namehash-field
	for c, i in transmute([]u8)n.name { // only ASCII
		upper := u8(unicode.to_upper(rune(c)))
		for half in ([2]u8{upper, 0}) {
			hash = (hash >> 1 | hash << 15) + u16(half)
		}
		entry := set[64 + i / 15 * 32:]
		entry[0] = 0xC1
		entry[2 + i % 15 * 2] = c
	}
	put(stream, 4, hash)
	sum := u16(0) // #633-setchecksum-field
	for c, i in set {
		if i != 2 && i != 3 {
			sum = (sum >> 1 | sum << 15) + u16(c)
		}
	}
	put(set, 2, sum)
	return set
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
