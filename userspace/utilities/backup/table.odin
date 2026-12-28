package backup

import "lib:dsa"
import "lib:ipc"

// What is known of each path: a hash table with chains, which also keeps the order in which paths were added. It takes
// more memory as it grows, and gives none back: the program ends soon.

Entry :: struct {
	path:      string, // below the folder that is saved, or below the one that has the copy
	chained:   ^Entry, // the next one in its bucket
	next:      ^Entry, // the one that was added after it
	is_folder: bool, // the copy
	has_copy:  bool, // in now/, or, for a version, wherever `run` says
	has_digest: bool,
	digest:    [32]u8, // of the copy
	size:      u64, // of the copy, and
	modified:  i64, // or, once the last list is read, what its source had then
	is_listed: bool, // for save: the last list has it
	read:      i64, // as in Line

	// For save: what the source has there, and what has to be done
	source:    enum u8 {None, File, Folder},
	source_size: u64,
	source_modified: i64,
	look:      bool, // only its contents can tell whether it changed
	leaves:    bool, // the copy has to leave now/
	left:      bool, // it has, alone or with the folder that it is in
	copies:    bool, // the source is to be copied
	missed:    Missed, // in g_missed: why it could not be saved
	is_bad:    bool, // the copy is damaged, and the source still has what it was

	// For restore and check: other copies of the same path, from the first run that put one aside to what is in now/
	run:       u64, // that put it aside, or 0 for now/
	later:     ^Entry,
}

Table :: struct {
	buckets: []^Entry,
	count:   int,
	first, last: ^Entry,
}

BUCKETS_FIRST :: 1 << 12
BLOCK_BYTES   :: 4 << 20 // our choice: memory is taken in blocks of that, which then get larger
BLOCK_BYTES_MOST :: 64 << 20

@(private="file")
g_arena: dsa.Arena

memory_take :: proc "contextless" (size, align: int) -> []u8 {
	if bytes := dsa.arena_push(&g_arena, size, align); bytes != nil {
		return bytes
	}
	bytes := max(clamp(2 * len(g_arena.memory), BLOCK_BYTES, BLOCK_BYTES_MOST), size + align)
	g_arena = {memory = ipc.memory_new(bytes)[:bytes]} // which ends the program if there is none
	return dsa.arena_push(&g_arena, size, align)
}

find :: proc "contextless" (t: ^Table, path: string) -> ^Entry {
	if len(t.buckets) == 0 {
		return nil
	}
	for e := t.buckets[path_hash(path) & u64(len(t.buckets) - 1)]; e != nil; e = e.chained {
		if e.path == path {
			return e
		}
	}
	return nil
}

// Adds a path, which keeps a copy of it.
add :: proc "contextless" (t: ^Table, path: string) -> ^Entry {
	if t.count >= len(t.buckets) {
		grow(t)
	}
	e := (^Entry)(raw_data(memory_take(size_of(Entry), align_of(Entry))))
	if path != "" {
		text := memory_take(len(path), 1)
		copy(text, path)
		e.path = string(text)
	}
	bucket := &t.buckets[path_hash(path) & u64(len(t.buckets) - 1)]
	e.chained = bucket^
	bucket^ = e
	if t.last == nil {
		t.first = e
	} else {
		t.last.next = e
	}
	t.last = e
	t.count += 1
	return e
}

@(private="file")
grow :: proc "contextless" (t: ^Table) {
	count := max(2 * len(t.buckets), BUCKETS_FIRST)
	bytes := memory_take(count * size_of(^Entry), align_of(^Entry))
	t.buckets = ([^]^Entry)(raw_data(bytes))[:count]
	for e := t.first; e != nil; e = e.next {
		bucket := &t.buckets[path_hash(e.path) & u64(count - 1)]
		e.chained = bucket^
		bucket^ = e
	}
}

@(private="file")
path_hash :: proc "contextless" (path: string) -> u64 {
	hash := u64(0xCBF29CE484222325) // FNV-1a
	for c in transmute([]u8)path {
		hash = (hash ~ u64(c)) * 0x100000001B3
	}
	return hash ~ hash >> 32
}

// The folder that a path is in, or "" for one at the top.
path_above :: proc "contextless" (path: string) -> string {
	for i := len(path) - 1; i > 0; i -= 1 {
		if path[i] == '/' {
			return path[:i]
		}
	}
	return ""
}
