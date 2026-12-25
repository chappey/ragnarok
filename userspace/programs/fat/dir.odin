package fat_service

import "lib:fat"
import "lib:fmt"
import "lib:ipc"
import "lib:time"

// The place of a reader in a directory. The sector it is in stays at SECTOR_AT.
Dir :: struct {
	file:   File,
	index:  int, // of the next 32-byte entry
	done:   bool,
	failed: bool, // the directory ended early: the disk failed or its chain is broken
	is_open: bool, // by a client. All else is zero for an empty file too
}

NAME_UNITS_MOST :: 255 // Microsoft FAT 1.03, "Name Limits and Character Sets"
#assert(NAME_UNITS_MOST <= ipc.NAME_UNITS_MOST)

// What dir_next found. Drivers 10.3
Entry :: struct {
	file:        File,
	name_bytes:  [ipc.NAME_BYTES_MOST]u8, // what to call it, which open finds: the long name, or else the short one
	name_count:  int,
	long:        [NAME_UNITS_MOST]u16, // UTF-16
	long_count:  int, // 0: it has none that can be a name
	short:       [12]u16, // 8.3
	short_count: int, // 0: the same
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
	wanted := int(min(index, fat.DIR_ENTRIES_MOST)) // never the -1 of a place that is not known
	if d.index == wanted {
		return true
	}
	d.index, d.done, d.failed = wanted, false, false
	offset := u64(d.index) * size_of(fat.Dir_Entry)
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
		offset := u64(d.index) * size_of(fat.Dir_Entry)
		at := int(offset % u64(g_volume.sector_size))
		if d.file.is_root && d.index == int(g_volume.root_entries) && d.index > 0 { // all that such a root can have
			break
		}
		if d.index == fat.DIR_ENTRIES_MOST { // no directory is longer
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
		short := (^fat.Dir_Entry)(&s.data.bytes[SECTOR_AT + at])
		switch {
		case short.name[0] == fat.NAME_END:
			d.done = true
		case short.name[0] == fat.NAME_DELETED:
			set = {}
		case short.attributes & fat.ATTR_LONG_NAME_MASK == fat.ATTR_LONG_NAME:
			long_add(&set, (^fat.Long_Entry)(short), e)
		case short.attributes & fat.ATTR_VOLUME_ID != 0 || short.name[0] == '.': // the label, "." and ".."
			set = {}
		case:
			entry_fill(e, short, set)
			return true
		}
	}
	d.done = true
	return false
}

// Takes one long entry into e.long, or drops the set if it does not continue it.
// Microsoft FAT 1.03, "FAT Long Directory Entries"
long_add :: proc "contextless" (set: ^Long_Set, l: ^fat.Long_Entry, e: ^Entry) {
	order := int(l.order &~ fat.ORDER_LAST)
	last := l.order & fat.ORDER_LAST != 0
	if last {
		set^ = {next = order, checksum = l.checksum}
	}
	if order == 0 || order != set.next || l.checksum != set.checksum || l.type != 0 || l.cluster != 0 {
		set^ = {}
		return
	}
	units: [fat.LONG_UNITS]u16
	name1, name2, name3 := l.name1, l.name2, l.name3
	copy(units[0:5], name1[:])
	copy(units[5:11], name2[:])
	copy(units[11:13], name3[:])

	start := (order - 1) * fat.LONG_UNITS
	used := 0
	for unit in units {
		if unit == 0 && last { // the name ends here, and 0xFFFF fills the rest
			break
		}
		if unit == 0 || unit == 0xFFFF || start + used >= NAME_UNITS_MOST {
			set^ = {}
			return
		}
		e.long[start + used] = unit
		used += 1
	}
	if last {
		set.length = start + used
	}
	set.next -= 1
}

entry_fill :: proc "contextless" (e: ^Entry, short: ^fat.Dir_Entry, set: Long_Set) {
	directory := short.attributes & fat.ATTR_DIRECTORY != 0
	e.file = {
		first        = u32(short.cluster_low),
		size         = 0 if directory else short.size,
		is_directory = directory,
		modified     = time.from_packed(u32(short.written_date) << 16 | u32(short.written_time)),
	}

	if g_volume.kind == .Fat32 { // the others have no such numbers, and what is there may be of another system
		e.file.first |= u32(short.cluster_high) << 16
	}

	// Microsoft FAT 1.03, "FAT 32 Byte Directory Entry Structure": 8 and 3, padded with spaces.
	name := short.name
	if name[0] == fat.NAME_E5 {
		name[0] = 0xE5
	}
	e.short_count = 0
	good := true
	for part, i in ([2][]u8{name[:8], name[8:]}) {
		length := len(part)
		for length > 0 && part[length - 1] == ' ' {
			length -= 1
		}
		if i == 1 && length > 0 {
			e.short[e.short_count] = '.'
			e.short_count += 1
		}
		for c in part[:length] {
			good &&= c >= 0x20 && c != 0x7F && c != '/'
			e.short[e.short_count] = u16(c) if c < 0x80 else g_page_437[c - 0x80]
			e.short_count += 1
		}
	}

	// Microsoft FAT 1.03, "FAT Long Directory Entries": the set must be whole and name this entry.
	sum := u8(0)
	for c in short.name {
		sum = (sum >> 1 | sum << 7) + c
	}
	e.long_count = set.length if set.next == 0 && set.checksum == sum else 0
	if !name_is_good(e.long[:e.long_count]) {
		e.long_count = 0
	}
	if !good || !name_is_good(e.short[:e.short_count]) {
		e.short_count = 0
	}
	if e.long_count > 0 {
		e.name_count = name_utf8(e.long[:e.long_count], e.name_bytes[:])
		return
	}
	shown := e.short
	for i, at := 0, u8(CASE_LOWER_STEM); i < e.short_count; i += 1 {
		if shown[i] == '.' {
			at = CASE_LOWER_EXTENSION
		} else if short.unused[0] & at != 0 && shown[i] >= 'A' && shown[i] <= 'Z' {
			shown[i] += 'a' - 'A'
		}
	}
	e.name_count = name_utf8(shown[:e.short_count], e.name_bytes[:])
	if e.short_count == 0 { // a damaged one, that no path leads to
		e.name_count = copy(e.name_bytes[:], "?")
	}
}

// A name that is in lower case and has no other difference to a short one has no long one: Windows says it with these
// bits of the byte that is reserved for it. include/uapi/linux/msdos_fs.h of Linux has them
CASE_LOWER_STEM :: 0x08
CASE_LOWER_EXTENSION :: 0x10

// Whether a path can have it. A short one takes the place of a long one that is not.
name_is_good :: proc "contextless" (units: []u16) -> bool {
	if len(units) == 0 || units[0] == '.' && (len(units) == 1 || len(units) == 2 && units[1] == '.') {
		return false
	}
	for i := 0; i < len(units); {
		c, count := fmt.utf16_read(units[i:])
		if c < 0x20 || c >= 0x7F && c < 0xA0 || c == '/' || c >= 0xD800 && c <= 0xDFFF {
			return false
		}
		i += count
	}
	return true
}

name_utf8 :: proc "contextless" (units: []u16, into: []u8) -> (count: int) {
	for i := 0; i < len(units); {
		c, taken := fmt.utf16_read(units[i:])
		bytes, size := fmt.utf8_put(c)
		count += copy(into[count:], bytes[:size])
		i += taken
	}
	return
}

// Whether a name that somebody asks for is this one.
name_matches :: proc "contextless" (e: ^Entry, name: []u16) -> bool {
	same :: proc "contextless" (a, b: []u16, only_ascii: bool) -> bool {
		if len(a) != len(b) || len(a) == 0 {
			return false
		}
		for unit, i in a {
			if unit != b[i] && (only_ascii && unit >= 0x80 || upper_of(unit) != upper_of(b[i])) {
				return false
			}
		}
		return true
	}
	// Which letters the bytes of a short name stand for is a guess, so what is upper case for them would be one too.
	return same(name, e.long[:e.long_count], false) || same(name, e.short[:e.short_count], true)
}

// Upper case of the letters of Latin-1, Latin Extended-A, Greek and Cyrillic, which are in runs. Others only match
// themselves. https://www.unicode.org/Public/UCD/latest/ucd/UnicodeData.txt
upper_of :: proc "contextless" (c: u16) -> u16 {
	switch c {
	case 'a' ..= 'z', 0xE0 ..= 0xF6, 0xF8 ..= 0xFE, 0x3B1 ..= 0x3C1, 0x3C3 ..= 0x3CB, 0x430 ..= 0x44F:
		return c - 0x20
	case 0xFF:             return 0x178
	case 0x100 ..= 0x12F, 0x132 ..= 0x137, 0x14A ..= 0x177, 0x460 ..= 0x481, 0x48A ..= 0x4BF, 0x4D0 ..= 0x52F:
		return c &~ 1
	case 0x139 ..= 0x148, 0x179 ..= 0x17E, 0x4C1 ..= 0x4CE: // here the odd one is upper case
		return c - 1 + c & 1
	case 0x3AC:            return 0x386
	case 0x3AD ..= 0x3AF:  return c - 37
	case 0x3CC:            return 0x38C
	case 0x3CD, 0x3CE:     return c - 63
	case 0x450 ..= 0x45F:  return c - 0x50
	}
	return c
}

// What the bytes from 0x80 on mean in a short name if it was written with code page 437, the first one of the PC. The
// volume does not say which it was. In any case two of them stay two, and what is listed can be opened.
// https://www.unicode.org/Public/MAPPINGS/VENDORS/MICSFT/PC/CP437.TXT
@(rodata)
g_page_437 := [128]u16 {
	0xC7, 0xFC, 0xE9, 0xE2, 0xE4, 0xE0, 0xE5, 0xE7, 0xEA, 0xEB, 0xE8, 0xEF, 0xEE, 0xEC, 0xC4, 0xC5,
	0xC9, 0xE6, 0xC6, 0xF4, 0xF6, 0xF2, 0xFB, 0xF9, 0xFF, 0xD6, 0xDC, 0xA2, 0xA3, 0xA5, 0x20A7, 0x192,
	0xE1, 0xED, 0xF3, 0xFA, 0xF1, 0xD1, 0xAA, 0xBA, 0xBF, 0x2310, 0xAC, 0xBD, 0xBC, 0xA1, 0xAB, 0xBB,
	0x2591, 0x2592, 0x2593, 0x2502, 0x2524, 0x2561, 0x2562, 0x2556, 0x2555, 0x2563, 0x2551, 0x2557, 0x255D, 0x255C, 0x255B, 0x2510,
	0x2514, 0x2534, 0x252C, 0x251C, 0x2500, 0x253C, 0x255E, 0x255F, 0x255A, 0x2554, 0x2569, 0x2566, 0x2560, 0x2550, 0x256C, 0x2567,
	0x2568, 0x2564, 0x2565, 0x2559, 0x2558, 0x2552, 0x2553, 0x256B, 0x256A, 0x2518, 0x250C, 0x2588, 0x2584, 0x258C, 0x2590, 0x2580,
	0x3B1, 0xDF, 0x393, 0x3C0, 0x3A3, 0x3C3, 0xB5, 0x3C4, 0x3A6, 0x398, 0x3A9, 0x3B4, 0x221E, 0x3C6, 0x3B5, 0x2229,
	0x2261, 0xB1, 0x2265, 0x2264, 0x2320, 0x2321, 0xF7, 0x2248, 0xB0, 0x2219, 0xB7, 0x221A, 0x207F, 0xB2, 0x25A0, 0xA0,
}

// Opens the file or directory at `path`, names separated by '/'; an empty path is the root.
// A name matches the long or the short one of an entry. Drivers 10.3
open :: proc "contextless" (path: string) -> ipc.Fs_Error {
	g_dir = {}
	g_dir.file = root_file()
	path := path
	for name in ipc.path_next(&path) {
		units: [NAME_UNITS_MOST]u16
		length, fits := fmt.utf16_put(name, units[:])
		if !fits {
			return .Not_Found
		}
		found := false
		for !found && dir_next(&g_dir, &g_entry) {
			found = name_matches(&g_entry, units[:length])
		}
		if !found {
			return .Broken if g_dir.failed else .Not_Found
		}
		g_dir = {file = g_entry.file}
	}
	return .None
}
