package fat

import "lib:proto"

// The place of a reader in a directory. The sector it is in stays at SECTOR_AT.
Dir :: struct {
	file:   File,
	index:  int, // of the next 32-byte entry
	done:   bool,
	failed: bool, // the directory ended early: the disk failed or its chain is broken
}

// What dir_next found. Characters that are not ASCII are '?'. Drivers 10.3
Entry :: struct {
	file:        File,
	name_bytes:  [proto.NAME_BYTES_MOST]u8, // the long name, or else the short one
	name_count:  int,
	short_bytes: [12]u8, // 8.3
	short_count: int,
}

// How far a set of long name entries has been put together.
Long_Set :: struct {
	next:     int, // the order that must come next, counting down; 0 after the set's last on the disk
	length:   int, // of the name; 0: there is no set
	checksum: u8,
}

entry_name :: proc "contextless" (e: ^Entry) -> string {
	return string(e.name_bytes[:e.name_count])
}

// Goes to a place that an earlier look at this directory has given, unless it is there.
dir_seek :: proc "contextless" (d: ^Dir, index: u64) -> bool {
	wanted := int(min(index, DIR_ENTRIES_MOST)) // never the -1 of a place that is not known
	if d.index == wanted {
		return true
	}
	d^ = {file = d.file, index = wanted}
	offset := u64(d.index) * size_of(Dir_Entry)
	if within := offset % u64(g_volume.sector_size); within != 0 {
		count, ok := chain_read(&d.file, offset - within, SECTOR_AT, int(g_volume.sector_size))
		d.failed = !ok || count == 0
	}
	return !d.failed
}

// The next file or directory, without "." and "..". False at the end, or with d.failed set.
// Microsoft FAT 1.03, "FAT Directory Structure"
dir_next :: proc "contextless" (d: ^Dir, e: ^Entry) -> bool {
	set: Long_Set
	for !d.done && d.file.is_directory {
		offset := u64(d.index) * size_of(Dir_Entry)
		at := int(offset % u64(g_volume.sector_size))
		if d.index == DIR_ENTRIES_MOST { // no directory is longer
			count, ok := chain_read(&d.file, offset, SECTOR_AT, 1)
			d.failed = !ok || count != 0
			break
		}
		if at == 0 {
			count, ok := chain_read(&d.file, offset, SECTOR_AT, int(g_volume.sector_size))
			d.failed = !ok
			if !ok || count == 0 {
				break
			}
		}
		d.index += 1
		short := (^Dir_Entry)(&s.data.bytes[SECTOR_AT + at])
		switch {
		case short.name[0] == NAME_END:
			d.done = true
		case short.name[0] == NAME_DELETED:
			set = {}
		case short.attributes & ATTR_LONG_NAME_MASK == ATTR_LONG_NAME:
			long_add(&set, (^Long_Entry)(short), e)
		case short.attributes & ATTR_VOLUME_ID != 0 || short.name[0] == '.': // the label, "." and ".."
			set = {}
		case:
			entry_fill(e, short, set)
			return true
		}
	}
	d.done = true
	return false
}

// Takes one long entry into e.name_bytes, or drops the set if it does not continue it.
// Microsoft FAT 1.03, "FAT Long Directory Entries"
long_add :: proc "contextless" (set: ^Long_Set, l: ^Long_Entry, e: ^Entry) {
	order := int(l.order &~ ORDER_LAST)
	last := l.order & ORDER_LAST != 0
	if last {
		set^ = {next = order, checksum = l.checksum}
	}
	if order == 0 || order != set.next || l.checksum != set.checksum || l.type != 0 || l.cluster != 0 {
		set^ = {}
		return
	}
	units: [LONG_UNITS]u16
	name1, name2, name3 := l.name1, l.name2, l.name3
	copy(units[0:5], name1[:])
	copy(units[5:11], name2[:])
	copy(units[11:13], name3[:])

	start := (order - 1) * LONG_UNITS
	used := 0
	for unit in units {
		if unit == 0 && last { // the name ends here, and 0xFFFF fills the rest
			break
		}
		if unit == 0 || unit == 0xFFFF || start + used >= proto.NAME_BYTES_MOST {
			set^ = {}
			return
		}
		e.name_bytes[start + used] = u8(unit) if unit >= 0x20 && unit <= 0x7E && unit != '/' else '?'
		used += 1
	}
	if last {
		set.length = start + used
	}
	set.next -= 1
}

entry_fill :: proc "contextless" (e: ^Entry, short: ^Dir_Entry, set: Long_Set) {
	directory := short.attributes & ATTR_DIRECTORY != 0
	e.file = {
		first        = u32(short.cluster_high) << 16 | u32(short.cluster_low),
		size         = 0 if directory else short.size,
		is_directory = directory,
	}

	// Microsoft FAT 1.03, "FAT 32 Byte Directory Entry Structure": 8 and 3, padded with spaces.
	name := short.name
	e.short_count = 0
	for part in ([2][]u8{name[:8], name[8:]}) {
		length := len(part)
		for length > 0 && part[length - 1] == ' ' {
			length -= 1
		}
		if e.short_count > 0 && length > 0 {
			e.short_bytes[e.short_count] = '.'
			e.short_count += 1
		}
		for c in part[:length] {
			e.short_bytes[e.short_count] = c if c >= 0x20 && c <= 0x7E && c != '/' else '?'
			e.short_count += 1
		}
	}

	// Microsoft FAT 1.03, "FAT Long Directory Entries": the set must be whole and name this entry.
	sum := u8(0)
	for c in name {
		sum = (sum >> 1 | sum << 7) + c
	}
	if set.length > 0 && set.next == 0 && set.checksum == sum {
		e.name_count = set.length
	} else {
		e.name_count = copy(e.name_bytes[:], e.short_bytes[:e.short_count])
	}
}

// Drivers 10.3
name_matches :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		x, y := a[i], b[i]
		if x >= 'a' && x <= 'z' {
			x -= 'a' - 'A'
		}
		if y >= 'a' && y <= 'z' {
			y -= 'a' - 'A'
		}
		if x != y {
			return false
		}
	}
	return true
}

// Opens the file or directory at `path`, names separated by '/'; an empty path is the root.
// A name matches the long or the short one of an entry.
open :: proc "contextless" (path: string) -> proto.Fs_Error {
	g_dir = {}
	g_dir.file = {first = g_volume.root, is_directory = true}
	start := 0
	for end in 0 ..= len(path) {
		if end < len(path) && path[end] != '/' {
			continue
		}
		name := path[start:end]
		start = end + 1
		if name == "" {
			continue
		}
		found := false
		for !found && dir_next(&g_dir, &g_entry) {
			e := &g_entry
			found = name_matches(name, entry_name(e)) || name_matches(name, string(e.short_bytes[:e.short_count]))
		}
		if !found {
			return .Broken if g_dir.failed else .Not_Found
		}
		g_dir = {file = g_entry.file}
	}
	return .None
}
