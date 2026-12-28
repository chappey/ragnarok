package find

import "lib:dsa"
import "lib:fs/walk"
import "lib:ipc"
import "lib:strings"
import "lib:system/utility"

/*
All that fits is kept until the end of the walk, in memory of a fixed size: entries from its front, and their paths
from its back. Once these meet, what comes later is left out, and said to be missing.
*/

ORDER_BYTES :: 32 << 20 // our choice: some 300,000 paths

Kept :: struct {
	path:      string,
	size:      u64,
	modified:  i64,
	is_folder: bool,
}

g_order: struct {
	before:  proc "contextless" (a, b: ^Kept) -> bool,
	memory:  []u8,
	entries: [^]Kept, // at its front
	count:   int,
	end:     int, // where the paths begin
	is_full: bool,
}

order_begin :: proc "contextless" (by: string) {
	o := &g_order
	switch by {
	case "name": o.before = by_name
	case "size": o.before = by_size
	case "time": o.before = by_time
	case:        utility.fail("-sort by size, name or time, and not by ", by)
	}
	o.memory = ipc.memory_new(ORDER_BYTES)[:ORDER_BYTES]
	o.entries, o.end = ([^]Kept)(raw_data(o.memory)), ORDER_BYTES
}

order_add :: proc "contextless" (e: walk.Entry) {
	o := &g_order
	if o.is_full || (o.count + 1) * size_of(Kept) + len(e.path) > o.end {
		o.is_full = true
		return
	}
	o.end -= len(e.path)
	path := o.memory[o.end:][:copy(o.memory[o.end:], e.path)]
	o.entries[o.count] = {string(path), e.size, e.modified, e.is_folder}
	o.count += 1
}

order_show :: proc "contextless" () {
	kept := g_order.entries[:g_order.count]
	dsa.sort(kept, g_order.before)
	for &k in kept {
		path_put(k.path, k.is_folder)
	}
}

// As `files` has them: 2 before 10, and letters in either case. No two are alike, so the order is always the same.
@(private="file")
by_name :: proc "contextless" (a, b: ^Kept) -> bool {
	if strings.before_natural(a.path, b.path) != strings.before_natural(b.path, a.path) {
		return strings.before_natural(a.path, b.path)
	}
	return a.path < b.path
}

@(private="file")
by_size :: proc "contextless" (a, b: ^Kept) -> bool {
	return a.size > b.size if a.size != b.size else by_name(a, b)
}

@(private="file")
by_time :: proc "contextless" (a, b: ^Kept) -> bool {
	return a.modified > b.modified if a.modified != b.modified else by_name(a, b)
}