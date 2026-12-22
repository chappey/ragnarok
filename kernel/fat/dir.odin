package fat

PATH_BYTES_MOST :: 1024 // our choice

// The place of a reader in a directory. It holds the sector it is in, so it is large.
Dir :: struct {
	file:   File,
	index:  int, // of the next 32-byte entry
	done:   bool,
	failed: bool, // the directory ended early: the disk failed or its chain is broken
	sector: [SECTOR_BYTES_MOST]u8,
}

// What dir_next found. Characters that are not ASCII are '?'. Drivers 10.3
Entry :: struct {
	file:        File,
	name_bytes:  [NAME_BYTES_MOST]u8, // the long name, or else the short one
	name_count:  int,
	short_bytes: [12]u8, // 8.3
	short_count: int,
}

Open_Error :: enum u8 {
	None,
	No_Volume, // the partition holds no FAT32 volume
	Not_Found,
	Broken, // the disk failed or a directory on the way is damaged
}

// How far a set of long name entries has been put together.
@(private)
Long_Set :: struct {
	next:     int, // the order that must come next, counting down; 0 after the set's last on the disk
	length:   int, // of the name; 0: there is no set
	checksum: u8,
}

entry_name :: proc "contextless" (e: ^Entry) -> string {
	return string(e.name_bytes[:e.name_count])
}

// False if `file` is not a directory.
dir_open :: proc "contextless" (d: ^Dir, file: File) -> bool {
	d^ = {}
	d.file = file
	return file.is_directory
}

// The next file or directory, without "." and "..". False at the end, or with d.failed set.
// Microsoft FAT 1.02, "FAT Directory Structure"
dir_next :: proc "contextless" (d: ^Dir, e: ^Entry) -> bool {
	set: Long_Set
	for !d.done && d.file.is_directory {
		offset := u64(d.index) * size_of(Dir_Entry)
		at := int(offset % u64(d.file.volume.sector_size))
		if d.index == DIR_ENTRIES_MOST { // no directory is longer
			count, ok := chain_read(&d.file, offset, d.sector[:1])
			d.failed = !ok || count != 0
			break
		}
		if at == 0 {
			count, ok := chain_read(&d.file, offset, d.sector[:d.file.volume.sector_size])
			d.failed = !ok
			if !ok || count == 0 {
				break
			}
		}
		d.index += 1
		short := (^Dir_Entry)(&d.sector[at])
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
			entry_fill(e, short, set, d.file.volume)
			return true
		}
	}
	d.done = true
	return false
}

// Takes one long entry into e.name_bytes, or drops the set if it does not continue it.
// Microsoft FAT 1.03, "FAT Long Directory Entries"
@(private)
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
		if unit == 0 || unit == 0xFFFF || start + used >= NAME_BYTES_MOST {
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

@(private)
entry_fill :: proc "contextless" (e: ^Entry, short: ^Dir_Entry, set: Long_Set, v: ^Volume) {
	directory := short.attributes & ATTR_DIRECTORY != 0
	e.file = {
		volume       = v,
		first        = u32(short.cluster_high) << 16 | u32(short.cluster_low),
		size         = 0 if directory else short.size,
		is_directory = directory,
	}

	// Microsoft FAT 1.02, "FAT 32 Byte Directory Entry Structure": 8 and 3, padded with spaces.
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
@(private)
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

// The file or directory at `path`, names separated by '/'; an empty path is the root.
// A name matches the long or the short one of an entry.
open :: proc "contextless" (partition: int, path: string) -> (file: File, error: Open_Error) {
	v := volume_find(partition)
	if v == nil {
		return {}, .No_Volume
	}
	if len(path) > PATH_BYTES_MOST {
		return {}, .Not_Found
	}
	file = {volume = v, first = v.root, is_directory = true}
	d: Dir
	e: Entry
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
		if !dir_open(&d, file) {
			return {}, .Not_Found
		}
		found := false
		for !found && dir_next(&d, &e) {
			found = name_matches(name, entry_name(&e)) || name_matches(name, string(e.short_bytes[:e.short_count]))
		}
		if !found {
			return {}, .Broken if d.failed else .Not_Found
		}
		file = e.file
	}
	return file, .None
}
