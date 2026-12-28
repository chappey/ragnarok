#+vet !unused-procedures
package lib_fat

/*
The names in a folder: each entry has a short one, and may have a long one in the entries in front of it. A system that
does not know long names can leave some behind that belong to nothing, so whoever reads a folder goes by these.
Microsoft FAT 1.03, "FAT Long Directory Entries"
*/

NAME_UNITS_MOST :: 255 // "Name Limits and Character Sets"

// A long name as far as it has been put together
Long_Name :: struct {
	units:    [NAME_UNITS_MOST]u16, // UTF-16
	length:   int, // 0: there is none
	next:     int, // the order that must come next, counting down; 0 after the last on the disk
	checksum: u8,
}

long_forget :: proc "contextless" (n: ^Long_Name) {
	n.length, n.next = 0, 0
}

// Takes the next entry, or drops them all if it does not continue those before it.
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

// How long the name of an entry with this short one is, or 0: they must all be there and be meant for it. The next entry
// begins without any.
long_end :: proc "contextless" (n: ^Long_Name, short: [11]u8) -> (length: int) {
	if n.next == 0 && n.checksum == short_sum(short) {
		length = n.length
	}
	long_forget(n)
	return
}

// Of a short name, as each part of a long one has it
short_sum :: proc "contextless" (name: [11]u8) -> (sum: u8) {
	for c in name {
		sum = (sum >> 1 | sum << 7) + c
	}
	return
}

// A short name with its dot. Microsoft FAT 1.03, "FAT 32 Byte Directory Entry Structure": 8 and 3, padded with spaces.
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

// What an entry is called, the long name if it has one, for whoever only knows names in ASCII: all else becomes '?', which
// no name has. Like long_end, it ends the long one.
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