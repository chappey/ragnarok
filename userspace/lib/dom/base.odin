#+vet !unused-procedures
package dom

import "base:intrinsics"

/*
What the databases of a site are kept in: one list of keys with their values, in the order of the bytes of the keys. All that
IndexedDB has is written into it (see indexed.odin), so every question is one for the keys from here to there.

It is one block of memory. The entries are at its front in the order in which they came, and at its end is where each one
begins, in the order of the keys, the first one last. What is replaced or removed leaves a gap until there is no room.
In a file are only the entries, in the order of the keys; `base_open` takes no byte of it for granted.
*/

Base :: struct {
	bytes:   []u8, // so many that they can be divided by 4
	used:    int, // of the entries, with the gaps
	gaps:    int, // bytes of those
	count:   int, // entries
	changes: u32, // rises with each change
	live:    int, // transactions that are not through. Nobody else must change what it has meanwhile
	owner:   rawptr, // the Dom whose transactions run. That of a worker and that of its page take turns
	open:    int, // those of them that have changed something, so this is not what to write to a file
}

BASE_HEAD :: 8 // bytes: how long the key is, and how long the value
@(private = "file")
GONE :: 1 << 31 // in the first of them

@(private = "file")
number_at :: #force_inline proc "contextless" (b: ^Base, at: int) -> ^u32 {
	return (^u32)(raw_data(b.bytes[at:][:4]))
}

@(private = "file")
place :: #force_inline proc "contextless" (b: ^Base, index: int) -> ^u32 {
	return number_at(b, len(b.bytes) - 4 * (index + 1))
}

@(private = "file")
size_at :: proc "contextless" (b: ^Base, at: int) -> int {
	return BASE_HEAD + int(intrinsics.unaligned_load(number_at(b, at)) &~ GONE) + int(intrinsics.unaligned_load(number_at(b, at + 4)))
}

// They are only there until something changes.
base_entry :: proc "contextless" (b: ^Base, index: int) -> (key, value: []u8) {
	at := int(place(b, index)^)
	key_count, value_count := int(intrinsics.unaligned_load(number_at(b, at))), int(intrinsics.unaligned_load(number_at(b, at + 4)))
	return b.bytes[at + BASE_HEAD:][:key_count], b.bytes[at + BASE_HEAD + key_count:][:value_count]
}

// The entry as it is in a file
base_raw :: proc "contextless" (b: ^Base, index: int) -> []u8 {
	at := int(place(b, index)^)
	return b.bytes[at:][:size_at(b, at)]
}

// Where the key is, or where it would be
base_find :: proc "contextless" (b: ^Base, key: []u8) -> (index: int, found: bool) {
	low, high := 0, b.count
	if high > 0 {
		if last, _ := base_entry(b, high - 1); string(last) < string(key) {
			return high, false // Much is put in in order.
		}
	}
	for low < high {
		middle := (low + high) / 2
		if at, _ := base_entry(b, middle); string(at) < string(key) {
			low = middle + 1
		} else {
			high = middle
		}
	}
	if low < b.count {
		at, _ := base_entry(b, low)
		found = string(at) == string(key)
	}
	return low, found
}

base_remove :: proc "contextless" (b: ^Base, from, to: int) {
	if to <= from {
		return
	}
	for i in from ..< to {
		at := int(place(b, i)^)
		b.gaps += size_at(b, at)
		head := number_at(b, at)
		intrinsics.unaligned_store(head, intrinsics.unaligned_load(head) | GONE)
	}
	first := len(b.bytes) - 4 * b.count
	copy(b.bytes[first + 4 * (to - from):], b.bytes[first:len(b.bytes) - 4 * to])
	b.count -= to - from
	b.changes += 1
}

// Moves the entries together.
@(private = "file")
base_close_gaps :: proc "contextless" (b: ^Base) {
	to := 0
	for at := 0; at < b.used; {
		size := size_at(b, at)
		if head := intrinsics.unaligned_load(number_at(b, at)); head & GONE == 0 {
			if to != at {
				index, _ := base_find(b, b.bytes[at + BASE_HEAD:][:head])
				copy(b.bytes[to:], b.bytes[at:][:size])
				place(b, index)^ = u32(to)
			}
			to += size
		}
		at += size
	}
	b.used, b.gaps = to, 0
}

// False if there is no room, and then all is as it was. Neither may be in the list itself.
base_put :: proc "contextless" (b: ^Base, key, value: []u8) -> bool {
	index, found := base_find(b, key)
	size, old := BASE_HEAD + len(key) + len(value), 0
	if found {
		_, there := base_entry(b, index)
		if len(there) == len(value) {
			copy(there, value)
			b.changes += 1
			return true
		}
		old = BASE_HEAD + len(key) + len(there)
	}
	places := 4 * (b.count + (0 if found else 1))
	(b.used - b.gaps - old + size + places <= len(b.bytes)) or_return
	if found {
		base_remove(b, index, index + 1)
	}
	if b.used + size + places > len(b.bytes) {
		base_close_gaps(b)
	}
	at := b.used
	intrinsics.unaligned_store(number_at(b, at), u32(len(key)))
	intrinsics.unaligned_store(number_at(b, at + 4), u32(len(value)))
	copy(b.bytes[at + BASE_HEAD:], key)
	copy(b.bytes[at + BASE_HEAD + len(key):], value)
	b.used += size
	first := len(b.bytes) - 4 * b.count
	copy(b.bytes[first - 4:], b.bytes[first:len(b.bytes) - 4 * index])
	place(b, index)^ = u32(at)
	b.count += 1
	b.changes += 1
	return true
}

// Takes other memory, that is larger, for the same entries. What it had can be given back then.
base_move :: proc "contextless" (b: ^Base, into: []u8) {
	places := 4 * b.count
	copy(into[len(into) - places:], b.bytes[len(b.bytes) - places:])
	copy(into, b.bytes[:b.used])
	b.bytes = into
}

// Takes the entries at the front of its memory, as they came from a file. False if they are damaged, and then it has none.
base_open :: proc "contextless" (b: ^Base, used: int) -> bool {
	b.used, b.gaps, b.count = 0, 0, 0
	before := ""
	at, count := 0, 0
	for at < used {
		(used - at >= BASE_HEAD) or_return
		key_count, value_count := int(intrinsics.unaligned_load(number_at(b, at))), int(intrinsics.unaligned_load(number_at(b, at + 4)))
		(key_count < GONE && key_count + value_count <= used - at - BASE_HEAD) or_return
		key := string(b.bytes[at + BASE_HEAD:][:key_count])
		(count == 0 || before < key) or_return
		(used + 4 * (count + 1) <= len(b.bytes)) or_return
		place(b, count)^ = u32(at)
		before = key
		count += 1
		at += BASE_HEAD + key_count + value_count
	}
	b.used, b.count = used, count
	return true
}
