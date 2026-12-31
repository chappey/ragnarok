#+vet !unused-procedures
package lib_fat

/*
File names in a directory. Each file has an entry with a short name, and the entries before that can have parts of a long name.
Systems that do not know long names can leave such parts without their file, so they must be checked before use.
Microsoft FAT 1.03, "FAT Long Directory Entries"

Call long_add for each long name entry, long_forget for each deleted entry, and long_end or name_ascii for the entry of a file.
*/
// [spec:fat32-1.03]

NAME_UNITS_MOST :: 255 // "Name Limits and Character Sets"

// A long name, assembled from its entries
Long_Name :: struct {
	units:    [NAME_UNITS_MOST]u16, // UTF-16
	length:   int, // 0: there is none
	next:     int, // the order that the next entry must have. They count down on the disk, so 0 means complete
	checksum: u8, // of the short name that it belongs to
}

long_forget :: proc "contextless" (n: ^Long_Name) {
	n.length, n.next = 0, 0
}

// Adds the next entry. If it does not continue the entries before it, the whole name is discarded.
long_add :: proc "contextless" (n: ^Long_Name, l: ^Long_Entry) {
	order := int(l.order &~ ORDER_LAST)
	last := l.order & ORDER_LAST != 0
	if last {
		n.length, n.next, n.checksum = 0, order, l.checksum
	}
	if order == 0 || order != n.next || l.checksum != n.checksum || l.type != 0 || l.cluster != 0 {
		long_forget(n)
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
		if unit == 0 || unit == 0xFFFF || start + used >= NAME_UNITS_MOST {
			long_forget(n)
			return
		}
		n.units[start + used] = unit
		used += 1
	}
	if last {
		n.length = start + used
	}
	n.next -= 1
}

// Returns the length of the long name of the file with this short name, or 0 if it has none, or an incomplete one, or one that
// belongs to another file. `units` keeps the name, but the next file starts without one.
long_end :: proc "contextless" (n: ^Long_Name, short: [11]u8) -> (length: int) {
	if n.next == 0 && n.checksum == short_sum(short) {
		length = n.length
	}
	long_forget(n)
	return
}

// The checksum of a short name, which each entry of its long name contains
short_sum :: proc "contextless" (name: [11]u8) -> (sum: u8) {
	for c in name {
		sum = (sum >> 1 | sum << 7) + c
	}
	return
}

// Converts a short name to the usual form with a dot. On the disk it has 8 and 3 characters, padded with spaces.
// [spec:fat32-1.03], "FAT 32 Byte Directory Entry Structure"
short_text :: proc "contextless" (name: [11]u8, into: ^[12]u8) -> (length: int) {
	name := name
	if name[0] == NAME_E5 {
		name[0] = 0xE5
	}
	for part, i in ([2][]u8{name[:8], name[8:]}) {
		size := len(part)
		for size > 0 && part[size - 1] == ' ' {
			size -= 1
		}
		if i == 1 && size > 0 {
			into[length] = '.'
			length += 1
		}
		length += copy(into[length:], part[:size])
	}
	return
}

// Returns the name of a file in ASCII, the long one if it has one. Other characters become '?', which no file name can contain.
// This includes the call of long_end.
name_ascii :: proc "contextless" (n: ^Long_Name, short: [11]u8, into: ^[NAME_UNITS_MOST]u8) -> string {
	length := long_end(n, short)
	for unit, i in n.units[:length] {
		into[i] = u8(unit) if unit < 0x80 else '?'
	}
	if length == 0 {
		text: [12]u8
		length = short_text(short, &text)
		for c, i in text[:length] {
			into[i] = c if c < 0x80 else '?'
		}
	}
	return string(into[:length])
}