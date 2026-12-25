package meta

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:unicode"

/*
Brings samples that are new to a files disk that is already in use. What is on the disk stays as it is: only free
clusters and free entries are written to. The names of all that was ever handed out are in a list beside the disk,
so that a sample that the user has deleted does not come back.
https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification
*/

GIVEN :: ".samples" // behind the path of the disk

@(private = "file")
Disk :: struct {
	path:          string,
	file:          ^os.File,
	bytes:         int, // of a cluster
	fat, heap:     int, // where they are in the file
	clusters:      int,
	bitmap:        []u8,
	bitmap_places: []int,
	given:         [dynamic]string, // names
	put:           int,
	failed:        bool,
}

// A folder, and where in the file each of its clusters is
@(private = "file")
Folder :: struct {
	data:   []u8,
	places: []int,
}

// For a disk that nobody uses at the moment.
samples_bring :: proc(path: string) {
	d := Disk{path = path}
	err: os.Error
	if d.file, err = os.open(path, {.Read, .Write}); err != nil {
		return // one that is only to be read
	}
	defer os.close(d.file)
	b: [SECTOR]u8
	part := PART_START * SECTOR
	if !disk_read(&d, b[:], part) || string(b[3:11]) != "EXFAT   " || b[108] < 9 || b[108] > 12 || b[109] > 25 - b[108] {
		return // not made by us
	}
	d.bytes = 1 << (b[108] + b[109])
	d.fat = part + int(number_at(b[:], 80)) << b[108]
	d.heap = part + int(number_at(b[:], 88)) << b[108]
	d.clusters = int(number_at(b[:], 92))
	root := folder_read(&d, int(number_at(b[:], 96)), -1, false)
	for at := 0; at < len(root.data) && root.data[at] != 0; at += 32 {
		if e := root.data[at:]; e[0] == 0x81 && e[1] & 1 == 0 {
			size := int(number_at(e, 24, 8))
			bitmap := folder_read(&d, int(number_at(e, 20)), size, false)
			d.bitmap, d.bitmap_places = bitmap.data, bitmap.places
		}
	}
	if d.failed || len(d.bitmap) < (d.clusters + 7) / 8 {
		fmt.eprintfln("warning: %s is corrupt; skipping assets", path)
		return
	}
	list := strings.concatenate({path, GIVEN})
	if os.exists(list) {
		text := string(read_file(list))
		for line in strings.split_lines_iterator(&text) {
			append(&d.given, line)
		}
	}
	before := len(d.given)
	tree_bring(&d, root, samples_tree(), "")
	if d.failed {
		fail("cannot write to %s", path)
	}
	if len(d.given) > before {
		given_write(path, d.given[:])
	}
	if d.put > 0 {
		fmt.printfln("  assets  %s (+%d)", path, d.put)
	}
}

given_write :: proc(path: string, names: []string) {
	write_file(strings.concatenate({path, GIVEN}), transmute([]u8)strings.concatenate({strings.join(names, "\n"), "\n"}))
}

// All names in a tree, as they are in the list.
tree_names :: proc(nodes: []Node, above: string, names: ^[dynamic]string) {
	for n in nodes {
		name := strings.concatenate({above, n.name})
		append(names, name)
		tree_names(n.children, strings.concatenate({name, "/"}), names)
	}
}

@(private = "file")
tree_bring :: proc(d: ^Disk, into: Folder, nodes: []Node, above: string) {
	for n in nodes {
		name := strings.concatenate({above, n.name})
		below := strings.concatenate({name, "/"})
		was_given := slice.contains(d.given[:], name)
		good := true
		is_there, is_folder, first, size, whole := entry_find(into, n.name)
		switch {
		case is_there:
			if is_folder && n.children != nil {
				tree_bring(d, folder_read(d, first, size, whole), n.children, below)
			}
		case was_given: // and so deleted, with all that was in it
		case n.children != nil:
			if at := clusters_take(d, 1); at >= 0 {
				made := Folder{make([]u8, d.bytes), slice.clone([]int{d.heap + at * d.bytes})}
				disk_write(d, made.data, made.places[0])
				tree_bring(d, made, n.children, below)
				good = entry_bring(d, into, n, at, d.bytes)
			} else {
				good = false
			}
		case:
			at := clusters_take(d, (len(n.data) + d.bytes - 1) / d.bytes)
			good = at >= 0
			if good {
				disk_write(d, n.data, d.heap + at * d.bytes)
				good = entry_bring(d, into, n, at, len(n.data))
			}
			if good {
				d.put += 1
			}
		}
		if good && !was_given { // else it is tried again the next time
			append(&d.given, name)
		}
	}
}

// Writes the name last, so that whatever stops us, it never stands for something that is not there.
@(private = "file")
entry_bring :: proc(d: ^Disk, into: Folder, n: Node, first, size: int) -> bool {
	set := entry_set(n, first, size)
	free := 0
	for at := 0; at < len(into.data); at += 32 {
		if at % d.bytes == 0 { // all of it goes into one cluster
			free = 0
		}
		free = free + 32 if into.data[at] & 0x80 == 0 else 0 // the bit that says it is in use
		if free == len(set) {
			start := at + 32 - free
			copy(into.data[start:], set)
			disk_write(d, set, into.places[start / d.bytes] + start % d.bytes)
			return true
		}
	}
	fmt.eprintfln("There is no room for the name of the sample %s", n.name)
	return false
}

// A run of free clusters, counted from 0, or -1.
@(private = "file")
clusters_take :: proc(d: ^Disk, count: int) -> int {
	run := 0
	for i in 0 ..< d.clusters {
		run = run + 1 if d.bitmap[i / 8] >> uint(i % 8) & 1 == 0 else 0
		if run == count {
			first := i + 1 - count
			for c in first ..= i {
				d.bitmap[c / 8] |= 1 << uint(c % 8)
			}
			for block in first / 8 / d.bytes ..= i / 8 / d.bytes {
				disk_write(d, d.bitmap[block * d.bytes:min((block + 1) * d.bytes, len(d.bitmap))], d.bitmap_places[block])
			}
			return first
		}
	}
	fmt.eprintfln("error: %s has insufficient space for assets", d.path)
	return -1
}

@(private = "file")
entry_find :: proc(into: Folder, name: string) -> (is_there, is_folder: bool, first, size: int, whole: bool) {
	for at := 0; at + 96 <= len(into.data) && into.data[at] != 0; at += 32 {
		set := into.data[at:]
		stream := set[32:]
		if set[0] != 0x85 || stream[0] != 0xC0 || int(stream[3]) != len(name) || 64 + (len(name) + 14) / 15 * 32 > len(set) {
			continue
		}
		same := true
		for c, i in transmute([]u8)name { // only ASCII
			entry := set[64 + i / 15 * 32:]
			same &&= entry[3 + i % 15 * 2] == 0 && unicode.to_upper(rune(entry[2 + i % 15 * 2])) == unicode.to_upper(rune(c))
		}
		if same {
			return true, set[4] & 0x10 != 0, int(number_at(stream, 20)), int(number_at(stream, 24, 8)), stream[1] & 2 != 0
		}
	}
	return
}

// `size` is -1 for the root, which ends where its chain does. `whole`: it is one run, of which the FAT says nothing.
@(private = "file")
folder_read :: proc(d: ^Disk, first, size: int, whole: bool) -> Folder {
	data: [dynamic]u8
	places: [dynamic]int
	for c := first; c >= 2 && c < d.clusters + 2 && len(places) <= d.clusters && (size < 0 || len(data) < size); {
		place := d.heap + (c - 2) * d.bytes
		block := make([]u8, d.bytes)
		disk_read(d, block, place)
		append(&data, ..block)
		append(&places, place)
		next: [4]u8
		if whole {
			c += 1
		} else {
			disk_read(d, next[:], d.fat + c * 4)
			c = int(number_at(next[:], 0))
		}
		if d.failed {
			break
		}
	}
	return {data[:min(len(data), size)] if size >= 0 else data[:], places[:]}
}

@(private = "file")
number_at :: proc(b: []u8, at: int, bytes := 4) -> (n: u64) {
	for i in 0 ..< bytes {
		n |= u64(b[at + i]) << uint(i * 8)
	}
	return
}

@(private = "file")
disk_read :: proc(d: ^Disk, into: []u8, at: int) -> bool {
	_, err := os.read_at(d.file, into, i64(at))
	d.failed ||= err != nil
	return err == nil
}

@(private = "file")
disk_write :: proc(d: ^Disk, data: []u8, at: int) {
	if len(data) > 0 {
		_, err := os.write_at(d.file, data, i64(at))
		d.failed ||= err != nil
	}
}
