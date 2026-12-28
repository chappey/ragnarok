package inspect

import "lib:encoding/hex"
import "lib:strconv"
import "lib:strings"

/*
The bytes of the file, of which only a part is in memory, what was written over them, and the edits in between. Pure:
no window, and the file is only behind `g_read`.
*/

CHUNK_BYTES  :: 64 << 10 // as much as one request to the file has
CHUNK_SETS   :: 32
CHUNK_WAYS   :: 8 // places where a chunk can be
CACHE_BYTES  :: CHUNK_BYTES * CHUNK_SETS * CHUNK_WAYS // 16 MiB, our choice. A file up to that size is in there as a whole
TABLE_LEAST  :: 1024 // our choice: places that a table begins with
PATCHES_MOST :: 1 << 16 // our choice: bytes that differ from the file at a time
EDITS_MOST   :: 1 << 16 // our choice: what can be taken back
PATTERN_MOST :: 255 // as much as can be typed

// A part of the file as it is on the disk, without what was written over it here.
Chunk :: struct {
	number: int, // from 1; 0: nothing is there
	count:  int, // of bytes that could be read
	used:   u64, // when, by g_clock
}

// A byte that is not saved yet
Patch :: struct {
	at:       int,
	old, new: u8, // in the file, and here
}

// A byte that was written over. Two digits typed into it are one edit.
Edit :: struct {
	at:       int,
	old, new: u8,
}

g_read: proc "contextless" (at: int, into: []u8) -> int // from the file; how many there were
g_size: int
g_cache: []u8 // of cache_bytes
g_chunks: [CHUNK_SETS][CHUNK_WAYS]Chunk
g_clock: u64
g_patches: []Patch // by their places. See table_fit
g_patch_count: int

// A ring: the edits that are done, then those that were taken back. It only goes around once it has EDITS_MOST.
g_edits: []Edit // see table_fit
g_edits_first: int
g_edits_done, g_edits_count: int
g_edit_open: bool // the last one can take one more digit

// Makes room behind the first `count` entries: a full table moves to memory of twice the size. False if there is none,
// and then nothing has changed, since ending here would lose what is not saved.
@(private="file")
table_fit :: proc "contextless" (table: ^[]$T, count: int) -> bool {
	if count < len(table) {
		return true
	}
	old, most := table^, max(2 * len(table), TABLE_LEAST)
	new := ([^]T)(memory_try(most * size_of(T)))
	if new == nil {
		return false
	}
	table^ = new[:most]
	copy(table^, old)
	if old != nil {
		memory_drop(raw_data(old), len(old) * size_of(T))
	}
	return true
}

// -- The file --

// What the file has from `at` to the end of that chunk, or nothing if it cannot be read. Good until the next call.
file_bytes :: proc "contextless" (at: int) -> []u8 {
	if at < 0 || at >= g_size {
		return nil
	}
	number := at / CHUNK_BYTES + 1
	set := (number - 1) % CHUNK_SETS
	g_clock += 1
	way := 0
	for &chunk, i in g_chunks[set] {
		if chunk.number == number {
			way = i
			break
		}
		if chunk.used < g_chunks[set][way].used {
			way = i
		}
	}
	chunk := &g_chunks[set][way]
	memory := g_cache[(way * CHUNK_SETS + set) * CHUNK_BYTES:][:CHUNK_BYTES]
	if chunk.number != number {
		first := (number - 1) * CHUNK_BYTES
		wanted := min(CHUNK_BYTES, g_size - first)
		chunk^ = {number = number}
		chunk.count = clamp(g_read(first, memory[:wanted]), 0, wanted)
	}
	chunk.used = g_clock
	return memory[min(at % CHUNK_BYTES, chunk.count):chunk.count]
}

// Forgets what is in memory, since the file is another one now.
file_forget :: proc "contextless" () {
	g_chunks = {}
}

// The memory that the chunks of a file of this size need. Those of a set are filled from the first one on.
cache_bytes :: proc "contextless" (size: int) -> int {
	chunks := max((size + CHUNK_BYTES - 1) / CHUNK_BYTES, 1)
	if chunks > CHUNK_SETS {
		chunks = min((chunks + CHUNK_SETS - 1) / CHUNK_SETS, CHUNK_WAYS) * CHUNK_SETS
	}
	return chunks * CHUNK_BYTES
}

// Whether all of the file is in memory at once.
file_is_whole :: proc "contextless" () -> bool {
	return g_size <= CACHE_BYTES
}

// -- What was written over --

// The first one at `at` or later
patch_find :: proc "contextless" (at: int) -> (index: int, found: bool) {
	low, high := 0, g_patch_count
	for low < high {
		middle := (low + high) / 2
		if g_patches[middle].at < at {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return low, low < g_patch_count && g_patches[low].at == at
}

// The bytes from `at` on, with what was written over them. Fewer than asked for at the end, or where the file cannot
// be read.
bytes_get :: proc "contextless" (at: int, into: []u8) -> (count: int) {
	if at < 0 {
		return
	}
	for count < len(into) {
		from := file_bytes(at + count)
		if len(from) == 0 {
			break
		}
		count += copy(into[count:], from)
	}
	index, _ := patch_find(at)
	for p in g_patches[index:g_patch_count] {
		if p.at - at >= count {
			break
		}
		into[p.at - at] = p.new
	}
	return
}

byte_at :: proc "contextless" (at: int) -> (value: u8, ok: bool) {
	one: [1]u8
	count := bytes_get(at, one[:])
	return one[0], count == 1
}

// False if no more bytes can differ, or there is no memory for that.
@(private="file")
byte_put :: proc "contextless" (at: int, value: u8) -> bool {
	index, found := patch_find(at)
	if found {
		p := &g_patches[index]
		p.new = value
		if p.old == value {
			copy(g_patches[index:], g_patches[index + 1:g_patch_count])
			g_patch_count -= 1
		}
		return true
	}
	from := file_bytes(at)
	if len(from) == 0 || g_patch_count == PATCHES_MOST || !table_fit(&g_patches, g_patch_count) {
		return false
	}
	if from[0] == value {
		return true
	}
	copy(g_patches[index + 1:], g_patches[index:g_patch_count])
	g_patches[index] = {at, from[0], value}
	g_patch_count += 1
	return true
}

// Those with these numbers are in the file now.
patches_saved :: proc "contextless" (first, count: int) {
	for p in g_patches[first:][:count] {
		if from := file_bytes(p.at); len(from) > 0 {
			from[0] = p.new
		}
	}
	copy(g_patches[first:], g_patches[first + count:g_patch_count])
	g_patch_count -= count
}

// -- Edits --

// Also for the one before the first, which is never used.
@(private="file")
edit_slot :: proc "contextless" (index: int) -> ^Edit {
	return &g_edits[(g_edits_first + index + len(g_edits)) % len(g_edits)]
}

// `again`: this is the second digit, and one edit with the first. False if nothing more can be changed before some of
// it is saved.
byte_write :: proc "contextless" (at: int, value: u8, again := false) -> bool {
	old := byte_at(at) or_return
	open := g_edit_open
	g_edit_open = false
	if old == value {
		return true
	}
	if g_edits_done < EDITS_MOST {
		table_fit(&g_edits, g_edits_done) or_return
	}
	byte_put(at, value) or_return
	if last := edit_slot(g_edits_done - 1); again && open && last.at == at {
		last.new = value
		if last.old == value { // it is as it was
			g_edits_done -= 1
			g_edits_count = g_edits_done
		}
		return true
	}
	if g_edits_done == EDITS_MOST { // the oldest gives way
		g_edits_first = (g_edits_first + 1) % EDITS_MOST
		g_edits_done -= 1
	}
	edit_slot(g_edits_done)^ = {at, old, value}
	g_edits_done += 1
	g_edits_count = g_edits_done
	g_edit_open = !again
	return true
}

// Both return the byte that is different now.
undo :: proc "contextless" () -> (at: int, ok: bool) {
	if g_edits_done == 0 {
		return
	}
	g_edit_open = false
	e := edit_slot(g_edits_done - 1)
	byte_put(e.at, e.old) or_return
	g_edits_done -= 1
	return e.at, true
}

redo :: proc "contextless" () -> (at: int, ok: bool) {
	if g_edits_done == g_edits_count {
		return
	}
	g_edit_open = false
	e := edit_slot(g_edits_done)
	byte_put(e.at, e.new) or_return
	g_edits_done += 1
	return e.at, true
}

// -- What is typed --

// Such as 496 or 0x1F0. One that is too large is the largest.
offset_parse :: proc "contextless" (text: string) -> (offset: u64, ok: bool) {
	if len(text) < 2 || text[0] != '0' || strings.lower(text[1]) != 'x' {
		return strconv.parse_u64(text)
	}
	for i in 2 ..< len(text) {
		digit := hex.digit_value(text[i])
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
			digit := hex.digit_value(text[i])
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

/*
Looks for a pattern through all of the file, a window at a time, from the cursor on and around the end. Places are where
it begins. Forward these are the ones behind the cursor, then the others from the start; backward the other way.
*/
Search :: struct {
	forward:   bool,
	is_on:     bool,
	wrapped:   bool,
	at:        int, // the cursor when it began
	low, high: int, // the places of this half that are left
}

Search_State :: enum u8 {
	Going_On,
	Found,
	Nowhere,
}

@(private="file")
g_window: [CHUNK_BYTES + PATTERN_MOST]u8

search_begin :: proc "contextless" (at: int, forward: bool) -> Search {
	s := Search{forward = forward, is_on = true, at = at, low = at + 1, high = g_size}
	if !forward {
		s.low, s.high = 0, at
	}
	return s
}

// One window of it.
search_step :: proc "contextless" (s: ^Search, p: ^Pattern) -> (state: Search_State, found: int) {
	if s.low >= s.high {
		if s.wrapped {
			s.is_on = false
			return .Nowhere, -1
		}
		s.wrapped = true
		s.low, s.high = 0, s.at + 1
		if !s.forward {
			s.low, s.high = s.at, g_size
		}
		return .Going_On, -1
	}
	from := s.low if s.forward else max(s.low, s.high - CHUNK_BYTES)
	places := min(s.high - from, CHUNK_BYTES)
	count := bytes_get(from, g_window[:places + p.count - 1])
	found = pattern_find(p, g_window[:count], 0, places, last = !s.forward)
	if found >= 0 {
		s.is_on = false
		return .Found, from + found
	}
	if s.forward {
		s.low = from + places
	} else {
		s.high = from
	}
	return .Going_On, -1
}

// How much of the file it has been through, in percent.
search_part :: proc "contextless" (s: ^Search) -> int {
	left := s.high - s.low
	if !s.wrapped {
		left += s.at if s.forward else g_size - s.at
	}
	return clamp(100 - left * 100 / max(g_size, 1), 0, 99)
}
