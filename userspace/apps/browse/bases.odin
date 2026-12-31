package browse

import "lib:ipc"
import "lib:web/dom"

/*
What the page's site keeps with IndexedDB: a file for each site in 1:/sites/, named as that of localStorage with ".db"
behind it. It begins with the site too, and has the entries of dom.Base in their order behind that. All of it is in memory
while the page is shown, and is written again as a whole a while after a change, so that a file is always one that was
there at one time. [doc:services/65-browse#65] (65.32)
*/

BASE_FIRST_BYTES :: 256 << 10 // our choice
BASE_LEAST_BYTES :: 64 << 10 // our choice
BASE_MOST_BYTES  :: 32 << 20 // our choice, for a site
@(private = "file")
BASE_OWNER :: WORKERS_MOST + 1 // for heap_open

@(private = "file")
g_bases: struct {
	using base: dom.Base,
	heap:       Heap,
	site:       [SITE_BYTES]u8,
	site_count: int,
	saved:      u32, // `changes` when it was written
	due_us:     u64,
	seen:       u64, // for ipc.fs_changed
	file:       ipc.Fs_Identity, // what was read or written last
	refused:    bool, // the file is there but cannot be read, so it stays as it is
}

// For dom.Hooks, with room for that many more bytes if there is some. nil if there is no memory for it.
base_of_page :: proc "contextless" (_: rawptr, room: int) -> ^dom.Base {
	b := &g_bases
	if b.site_count == 0 {
		site := site_of_page(&b.site)
		if site == "" {
			return nil
		}
		b.bytes = heap_open(&b.heap, BASE_OWNER, BASE_FIRST_BYTES, BASE_LEAST_BYTES)
		if b.bytes == nil {
			return nil
		}
		b.site_count = len(site)
		b.used, b.gaps, b.count = 0, 0, 0
		b.saved = b.changes
		if g_sites_files != nil {
			b.seen = ipc.fs_watch(g_sites_files)
			base_load()
		}
	}
	if room > 0 {
		base_grow(b.used - b.gaps + 4 * b.count + room)
	}
	return &b.base
}

@(private = "file")
base_grow :: proc "contextless" (bytes: int) -> bool {
	b := &g_bases
	if bytes > len(b.bytes) && bytes <= BASE_MOST_BYTES && heap_more(&b.heap, bytes - len(b.bytes)) > 0 {
		dom.base_move(&b.base, ([^]u8)(b.heap.at)[:b.heap.bytes])
	}
	return bytes <= len(b.bytes)
}

// Reads the file, if it is another one than before.
@(private = "file")
base_load :: proc "contextless" () {
	b := &g_bases
	name: [40]u8
	error := ipc.fs_call(g_sites_files, .Open, site_path(&name, b.site[:b.site_count], ".db"))
	file := g_sites_files.channel.opened if error == .None else {}
	if error == .None && file == b.file {
		return // also if it was refused
	}
	b.file, b.refused, b.due_us = file, false, 0
	b.used, b.gaps, b.count = 0, 0, 0
	b.saved = b.changes
	head := b.site_count + 1
	line: [SITE_BYTES + 1]u8
	count := 0
	if error == .None {
		count, error = ipc.fs_load(g_sites_files, line[:head])
	}
	if error == .None && count == head && string(line[:b.site_count]) == string(b.site[:b.site_count]) && line[b.site_count] == '\n' {
		used := 0
		if size := int(min(file.size, BASE_MOST_BYTES)); base_grow(size + size / 2) || base_grow(size) { // each entry takes 4 more here
			for used < len(b.bytes) {
				data: []u8
				data, error = ipc.fs_read(g_sites_files, u64(head + used), min(len(b.bytes) - used, ipc.FILE_BYTES))
				if error != .None || len(data) == 0 {
					break
				}
				used += copy(b.bytes[used:], data)
			}
			if error == .None && !dom.base_open(&b.base, used) {
				note_set("What this site keeps in its database is damaged, so it begins anew")
			}
		} else {
			error = .Full
			b.refused = true
			note_set("Not enough memory for what this site keeps")
			return
		}
	}
	if error != .None && error != .Not_Found {
		b.refused = true
		b.used, b.gaps, b.count = 0, 0, 0
		note_set("What this site keeps cannot be read: ", ipc.fs_error_text(error))
	}
}

@(private = "file")
base_save :: proc "contextless" () -> ipc.Fs_Error {
	b := &g_bases
	b.due_us = 0
	if b.site_count == 0 || b.changes == b.saved || b.open > 0 || g_sites_files == nil || b.refused {
		return .None
	}
	buffer: [40]u8
	path := site_path(&buffer, b.site[:b.site_count], ".db")
	error: ipc.Fs_Error
	if b.count == 0 {
		error = ipc.fs_call(g_sites_files, .Remove, path)
		error = .None if error == .Not_Found else error
		b.file = {}
	} else {
		error = ipc.save_begin(&g_kept_file, g_sites_files, path)
		if error == .None {
			line := "\n"
			ipc.save_put(&g_kept_file, b.site[:b.site_count])
			ipc.save_put(&g_kept_file, transmute([]u8)line)
			for i in 0 ..< b.count {
				ipc.save_put(&g_kept_file, dom.base_raw(&b.base, i)) or_break
			}
			error = ipc.save_keep(&g_kept_file)
		}
		if error == .None && ipc.fs_call(g_sites_files, .Open, path) == .None {
			b.file = g_sites_files.channel.opened
		}
	}
	if error == .Busy {
		return error
	}
	b.saved = b.changes
	if error != .None {
		note_set("What this site keeps cannot be saved: ", ipc.fs_error_text(error))
	}
	return error
}

// As kept_step. What another window has written is only taken in between transactions.
base_step :: proc "contextless" (now: u64) {
	b := &g_bases
	if b.site_count == 0 || g_sites_files == nil || b.live > 0 {
		return
	}
	if b.changes == b.saved {
		if ipc.fs_changed(g_sites_files, &b.seen) {
			base_load()
		}
		return
	}
	if b.due_us == 0 {
		b.due_us = now + SETTLE_US + u64(b.used) // one second more for each MB, as all of it is written
	}
	if now >= b.due_us && base_save() == .Busy {
		b.due_us = now + BUSY_US
	}
}

base_due :: proc "contextless" () -> u64 {
	return g_bases.due_us if g_bases.live == 0 else 0
}

// When the page has gone, with all that was not through.
base_close :: proc "contextless" () {
	b := &g_bases
	for i := 0; i < BUSY_TRIES && base_save() == .Busy; i += 1 {
		ipc.wake_wait(ipc.now_us() + BUSY_US)
	}
	heap_close(&b.heap)
	b.base = {changes = b.changes}
	b.site_count, b.file = 0, {}
}
