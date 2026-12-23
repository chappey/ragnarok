package inspect

import "lib:fmt"

// The bytes of the file, how they were on the disk, and the edits in between. Pure: no window, no files.

BYTES_MOST   :: 4 << 20 // our choice
EDITS_MOST   :: 1 << 16 // our choice: what can be taken back
PATTERN_MOST :: 255 // as much as can be typed

// A byte that was written over. Two digits typed into it are one edit.
Edit :: struct {
	at:       u32,
	old, new: u8,
}

g_bytes: []u8
g_saved: []u8 // as in the file
g_changed: int // bytes that are different from it

// A ring: the edits that are done, then those that were taken back.
g_edits: [EDITS_MOST]Edit
g_edits_first: int
g_edits_done, g_edits_count: int
g_edit_open: bool // the last one can take one more digit

// Also for the one before the first, which is never used.
@(private="file")
edit_slot :: proc "contextless" (index: int) -> ^Edit {
	return &g_edits[(g_edits_first + index + EDITS_MOST) % EDITS_MOST]
}

@(private="file")
byte_put :: proc "contextless" (at: int, value: u8) {
	g_changed -= 1 if g_bytes[at] != g_saved[at] else 0
	g_bytes[at] = value
	g_changed += 1 if value != g_saved[at] else 0
}

// `again`: this is the second digit, and one edit with the first.
byte_write :: proc "contextless" (at: int, value: u8, again := false) {
	old, open := g_bytes[at], g_edit_open
	g_edit_open = false
	if old == value {
		return
	}
	byte_put(at, value)
	if last := edit_slot(g_edits_done - 1); again && open && int(last.at) == at {
		last.new = value
		if last.old == value { // it is as it was
			g_edits_done -= 1
			g_edits_count = g_edits_done
		}
		return
	}
	if g_edits_done == EDITS_MOST { // the oldest gives way
		g_edits_first = (g_edits_first + 1) % EDITS_MOST
		g_edits_done -= 1
	}
	edit_slot(g_edits_done)^ = {u32(at), old, value}
	g_edits_done += 1
	g_edits_count = g_edits_done
	g_edit_open = !again
}

// Both return the byte that is different now.
undo :: proc "contextless" () -> (at: int, ok: bool) {
	if g_edits_done == 0 {
		return
	}
	g_edit_open = false
	g_edits_done -= 1
	e := edit_slot(g_edits_done)
	byte_put(int(e.at), e.old)
	return int(e.at), true
}

redo :: proc "contextless" () -> (at: int, ok: bool) {
	if g_edits_done == g_edits_count {
		return
	}
	g_edit_open = false
	e := edit_slot(g_edits_done)
	g_edits_done += 1
	byte_put(int(e.at), e.new)
	return int(e.at), true
}

// The file is now as the bytes are.
bytes_saved :: proc "contextless" () {
	copy(g_saved, g_bytes)
	g_changed = 0
}

// -- What is typed --

// Such as 496 or 0x1F0. One that is too large is the largest.
offset_parse :: proc "contextless" (text: string) -> (offset: u64, ok: bool) {
	if len(text) < 2 || text[0] != '0' || fmt.lower(text[1]) != 'x' {
		return fmt.parse_u64(text)
	}
	for i in 2 ..< len(text) {
		digit := fmt.hex_digit(text[i])
		if digit > 15 {
			return 0, false
		}
		offset = offset << 4 | u64(digit) if offset >> 60 == 0 else max(u64)
	}
	return offset, len(text) > 2
}

Pattern :: struct {
	bytes: [PATTERN_MOST]u8,
	count: int,
	// For each part from the start: how long the longest one is that both begins and ends it. Knuth, Morris, Pratt
	borders: [PATTERN_MOST]u8,
}

Pattern_Error :: enum u8 {
	None,
	Empty,
	Too_Long,
	Not_Hex,
	Half_Byte,
}

// Text as it is, or bytes behind `x:`, with spaces between them or without.
pattern_parse :: proc "contextless" (text: string) -> (p: Pattern, error: Pattern_Error) {
	if len(text) >= 2 && text[:2] == "x:" {
		half := false
		for i in 2 ..< len(text) {
			if text[i] == ' ' && !half {
				continue
			}
			digit := fmt.hex_digit(text[i])
			if digit > 15 {
				return p, .Half_Byte if text[i] == ' ' else .Not_Hex
			}
			if !half && p.count == PATTERN_MOST {
				return p, .Too_Long
			}
			p.bytes[p.count] = p.bytes[p.count] << 4 | digit
			p.count += 1 if half else 0
			half = !half
		}
		if half {
			return p, .Half_Byte
		}
	} else {
		if len(text) > PATTERN_MOST {
			return p, .Too_Long
		}
		p.count = copy(p.bytes[:], text)
	}
	if p.count == 0 {
		return p, .Empty
	}
	border := 0
	for i in 1 ..< p.count {
		border = pattern_step(&p, border, p.bytes[i])
		p.borders[i] = u8(border)
	}
	return
}

// How much of the pattern is matched after one more byte. Not for a whole one.
@(private="file")
pattern_step :: proc "contextless" (p: ^Pattern, matched: int, byte: u8) -> int {
	matched := matched
	for matched > 0 && p.bytes[matched] != byte {
		matched = int(p.borders[matched - 1])
	}
	return matched + 1 if p.bytes[matched] == byte else 0
}

// The first or last place where the pattern begins, at `from` or later but before `end`; -1 if there is none.
// Goes over each byte once, whatever the two have in common.
pattern_find :: proc "contextless" (p: ^Pattern, bytes: []u8, from, end: int, last := false) -> int {
	found, matched := -1, 0
	if p.count == 0 {
		return -1
	}
	for at in max(from, 0) ..< min(end + p.count - 1, len(bytes)) {
		matched = pattern_step(p, matched, bytes[at])
		if matched == p.count {
			found = at + 1 - p.count
			if !last {
				break
			}
			matched = int(p.borders[matched - 1])
		}
	}
	return found
}

// The next or previous one from the cursor, around the end of the file.
pattern_next :: proc "contextless" (p: ^Pattern, bytes: []u8, at: int, forward: bool) -> (found: int, wrapped: bool) {
	if forward {
		found = pattern_find(p, bytes, at + 1, len(bytes))
	} else {
		found = pattern_find(p, bytes, 0, at, last = true)
	}
	if found >= 0 {
		return
	}
	return pattern_find(p, bytes, 0, len(bytes), last = !forward), true
}
