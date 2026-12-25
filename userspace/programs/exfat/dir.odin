package exfat

import "lib:fmt"
import "lib:ipc"
import "lib:math"
import "lib:time"

// The place of a reader in a directory. The sector it is in stays at SECTOR_AT.
Dir :: struct {
	file:   File,
	index:  int, // of the next 32-byte entry
	done:   bool,
	failed: bool, // something was damaged: entries may be missing, or the directory ended early
	is_open: bool, // by a client. All else is zero for an empty file too
}

// An entry set, by the directory that has it.
Dir_Slot :: struct {
	parent:  File,
	index:   int,
	entries: int, // 0: none
}

// What dir_next found.
Entry :: struct {
	file:   File,
	hash:   u16, // of the name in upper case
	units:  [NAME_UNITS_MOST]u16, // the name, UTF-16
	length: int,
	index:      int, // in the directory, of the first entry of its set
	entries:    int, // in the set
	attributes: u16,
}

// How far an entry set has been taken in.
Set :: struct {
	left:       int, // secondary entries still to come; 0: there is no set
	taken:      int,
	named:      int, // units of the name that have arrived
	sum, want:  u16,
	attributes: u16,
	modified:   i64,
	modified_10ms: u8,
}

// Goes to a place that an earlier look at this directory has given, unless it is there.
dir_seek :: proc "contextless" (d: ^Dir, index: u64) -> bool {
	wanted := int(min(index, DIR_BYTES_MOST / ENTRY_BYTES)) // never the -1 of a place that is not known
	if d.index == wanted {
		return true
	}
	d.index, d.done, d.failed = wanted, false, false
	offset := u64(d.index) * ENTRY_BYTES
	if within := offset % u64(g_volume.sector_size); within != 0 {
		count, ok := chain_read(&d.file, offset - within, SECTOR_AT, int(g_volume.sector_size))
		d.failed = !ok || count == 0
	}
	return !d.failed
}

// The next file or directory. False at the end, and d.failed then says if anything was damaged.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#6-directory-structure
dir_next :: proc "contextless" (d: ^Dir, e: ^Entry) -> bool {
	set: Set
	for !d.done && d.file.is_directory {
		offset := u64(d.index) * ENTRY_BYTES
		at := int(offset % u64(g_volume.sector_size))
		if offset >= d.file.size {
			d.failed |= d.file.is_root // its chain is longer than any directory
			break
		}
		if at == 0 {
			count, ok := chain_read(&d.file, offset, SECTOR_AT, int(g_volume.sector_size))
			// Only the root's chain says where it ends; the others have a length.
			d.failed |= !ok || (count == 0 && !d.file.is_root)
			if !ok || count == 0 {
				break
			}
		}
		d.index += 1
		raw := s.data.bytes[SECTOR_AT + at:][:ENTRY_BYTES]
		type := raw[0]
		if type == TYPE_END {
			break
		}
		if set.left > 0 {
			if type & (TYPE_IN_USE | TYPE_SECONDARY) == TYPE_IN_USE | TYPE_SECONDARY {
				if set_add(&set, e, raw) {
					return true
				}
				d.failed |= set.left < 0
				continue
			}
			d.failed = true // the set is shorter than it says
			set = {}
		}
		switch {
		case type == TYPE_FILE:
			f := (^File_Entry)(raw_data(raw))
			if f.secondary < 2 {
				d.failed = true
				continue
			}
			e.index, e.entries, e.attributes = d.index - 1, 1 + int(f.secondary), f.attributes
			set = {left = int(f.secondary), sum = set_sum(raw), want = f.checksum, attributes = f.attributes, modified = modified_at(f), modified_10ms = f.modified_10ms}
		case type == TYPE_IN_USE:
			d.failed = true
		case type & TYPE_IN_USE != 0 && type & (TYPE_SECONDARY | TYPE_BENIGN) == 0:
			// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#82-implications-of-unrecognized-directory-entries
			if !d.file.is_root || type > TYPE_LABEL {
				d.failed = true
				d.done = true
			}
		}
	}
	d.failed |= set.left > 0
	d.done = true
	return false
}

// A zone that is not known counts as ours, which is UTC.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#7410-utcoffset-fields
@(private="file")
modified_at :: proc "contextless" (f: ^File_Entry) -> i64 {
	local := time.from_packed(f.modified)
	quarters := i64(i8(f.modified_zone << 1) >> 1) if f.modified_zone & UTC != 0 else 0 // 7 bits with a sign
	return max(local - quarters * 15 * 60, 0) if local != 0 else 0
}

// Takes in a secondary entry. True once e holds the whole of a set that is sound. A damaged set
// leaves set.left negative; one with entries we must but do not know is dropped.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#74-file-directory-entry
set_add :: proc "contextless" (set: ^Set, e: ^Entry, raw: []u8) -> bool {
	for byte in raw {
		set.sum = sum_16(set.sum, byte)
	}
	set.taken += 1
	set.left -= 1
	type := raw[0]
	switch {
	case set.taken == 1:
		x := (^Stream_Entry)(raw_data(raw))
		directory := set.attributes & ATTR_DIRECTORY != 0
		e.length, e.hash = int(x.name_length), x.name_hash
		e.file = {
			first        = x.first,
			size         = x.bytes,
			valid        = x.valid_bytes,
			contiguous   = x.flags & FLAG_NO_FAT_CHAIN != 0,
			is_directory = directory,
			modified     = set.modified,
			modified_10ms = set.modified_10ms,
		}
		if type != TYPE_STREAM || e.length == 0 || math.ceil_div(e.length, NAME_ENTRY_UNITS) > set.left ||
		   (directory && x.bytes > DIR_BYTES_MOST) {
			set.left = -1
			return false
		}
	case set.named < e.length:
		if type != TYPE_NAME {
			set.left = -1
			return false
		}
		units := (^Name_Entry)(raw_data(raw)).units
		set.named += copy(e.units[set.named:e.length], units[:])
	case type & TYPE_BENIGN == 0: // critical, so the set cannot be understood
		set^ = {}
		return false
	}
	if set.left > 0 {
		return false
	}
	if set.named != e.length || set.sum != set.want {
		set.left = -1
		return false
	}
	return true
}

// The name as UTF-8, cut at a whole character if `into` is too small. What cannot be in a name, and
// half of a surrogate pair, comes out as '?'.
name_utf8 :: proc "contextless" (e: ^Entry, into: []u8) -> (count: int) {
	for i := 0; i < e.length; i += 1 {
		c := u32(e.units[i])
		if c >= 0xD800 && c < 0xDC00 && i + 1 < e.length && e.units[i + 1] >= 0xDC00 && e.units[i + 1] <= 0xDFFF {
			i += 1
			c = 0x10000 + (c - 0xD800) << 10 + (u32(e.units[i]) - 0xDC00)
		} else if c < 0x20 || c == '/' || (c >= 0xD800 && c <= 0xDFFF) {
			c = '?'
		}
		character, length := fmt.utf8_put(rune(c))
		if count + length > len(into) {
			break
		}
		count += copy(into[count:], character[:length])
	}
	return
}

// A name as UTF-16. False if it is too long for any entry.
name_utf16 :: proc "contextless" (name: string, units: ^[NAME_UNITS_MOST]u16) -> (length: int, ok: bool) {
	for r in name {
		c := u32(r)
		pair := [2]u16{u16(c), 0}
		count := 1
		if c >= 0x10000 {
			c -= 0x10000
			pair = {u16(0xD800 + c >> 10), u16(0xDC00 + c & 0x3FF)}
			count = 2
		}
		if length + count > NAME_UNITS_MOST {
			return
		}
		length += copy(units[length:], pair[:count])
	}
	return length, true
}

// Turns a name into upper case, as it is looked for, and returns the hash of that.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#764-namehash-field
name_upper :: proc "contextless" (units: []u16) -> (hash: u16) {
	for &u in units {
		u = g_upcase[u]
		hash = sum_16(sum_16(hash, u8(u)), u8(u >> 8))
	}
	return
}

// The name in `units` is in upper case.
name_matches :: proc "contextless" (e: ^Entry, units: []u16, hash: u16) -> bool {
	if e.length != len(units) || e.hash != hash {
		return false
	}
	for u, i in units {
		if g_upcase[e.units[i]] != u {
			return false
		}
	}
	return true
}

// Looks on in a directory for a name in upper case. If it is there, g_entry has it.
dir_find :: proc "contextless" (d: ^Dir, units: []u16, hash: u16) -> bool {
	for dir_next(d, &g_entry) {
		if name_matches(&g_entry, units, hash) {
			return true
		}
	}
	return false
}

// Opens the file or directory at `path`, names separated by '/'; an empty path is the root.
open :: proc "contextless" (path: string) -> ipc.Fs_Error {
	g_dir, g_above = {}, {}
	g_dir.file = root_file()
	path := path
	for name in ipc.path_next(&path) {
		units: [NAME_UNITS_MOST]u16
		length, ok := name_utf16(name, &units)
		hash := name_upper(units[:length])
		if !ok || !dir_find(&g_dir, units[:length], hash) {
			return .Broken if g_dir.failed else .Not_Found
		}
		g_above = {g_dir.file, g_entry.index, g_entry.entries}
		g_dir = {file = g_entry.file}
	}
	return .None
}
