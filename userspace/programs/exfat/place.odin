package exfat

import "lib:ipc"
import "lib:math"

/*
Changes to a file that has its name already, without a copy of it. What is written goes over what was there, so a power
cut can leave a part of it: only create and finish are all or nothing. The volume itself stays sound, as the entry set
changes last if the file grows, and first if it shrinks. Services 3.8
https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#81-recommended-write-ordering
*/

write_at :: proc "contextless" (path: string, offset: u64, bytes: []u8) -> ipc.Fs_Error {
	place_find(path) or_return
	f := g_new.old
	end := offset + u64(len(bytes))
	if offset > f.size || end < offset {
		return .Refused
	}
	if len(bytes) == 0 {
		return .None
	}
	if !change_begin() {
		return .Broken
	}
	if end > f.size {
		if error := file_grow(&f, end); error != .None {
			return error if error == .Broken || change_end() else .Broken
		}
	}
	// Another system may have left a part that was never written and reads as zeros.
	// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#765-validdatalength-field
	if offset > f.valid && !bytes_put(&f, f.valid, nil, offset - f.valid) || !bytes_put(&f, offset, bytes, u64(len(bytes))) {
		return .Broken
	}
	f.valid = max(f.valid, end)
	if !caches_flush() || !place_keep(&f) || !change_end() {
		return .Broken
	}
	return .None
}

truncate :: proc "contextless" (path: string, size: u64) -> ipc.Fs_Error {
	place_find(path) or_return
	old := g_new.old
	if size >= old.size {
		return .None
	}
	kept := math.ceil_div(size, u64(g_volume.cluster_bytes))
	shared, ok := old_shared()
	if !ok || !change_begin() {
		return .Broken
	}
	f := old
	f.size, f.valid = size, min(old.valid, size)
	last := u32(0)
	if kept == 0 {
		f.first, f.contiguous = 0, false
	} else if last, ok = chain_cluster(&old, u32(kept - 1)); !ok || last == 0 {
		return .Broken
	}
	if !place_keep(&f) {
		return .Broken
	}
	if !shared {
		if !clusters_free(old, kept) || last != 0 && !f.contiguous && !table_set(last, ENTRY_END) {
			return .Broken
		}
	}
	return .None if change_end() else .Broken
}

@(private="file")
place_find :: proc "contextless" (path: string) -> ipc.Fs_Error {
	if draft_there(path) {
		return .Busy
	}
	file_find(path) or_return
	return .None if g_new.exists else .Not_Found
}

// Gives a file the clusters for that many bytes. What it had until then stays as it is on the disk.
@(private="file")
file_grow :: proc "contextless" (f: ^File, size: u64) -> ipc.Fs_Error {
	bytes := u64(g_volume.cluster_bytes)
	have, want := math.ceil_div(f.size, bytes), math.ceil_div(size, bytes)
	f.size = size
	if want == have {
		return .None
	}
	last := u32(0)
	if have > 0 {
		ok: bool
		if last, ok = chain_cluster(f, u32(have - 1)); !ok || last == 0 {
			return .Broken
		}
	}
	new: File
	at := u32(0)
	for _ in have ..< want {
		cluster, error := cluster_take()
		if error != .None {
			return error if new.first == 0 || clusters_free(new) else .Broken
		}
		if !table_set(cluster, ENTRY_END) || at != 0 && !table_set(at, cluster) {
			return .Broken
		}
		new.first = cluster if at == 0 else new.first
		new.size += bytes
		at = cluster
	}
	if have == 0 {
		f.first, f.contiguous, f.at_cluster = new.first, false, 0
		return .None
	}
	if f.contiguous && !chain_make(f, u32(have)) || !caches_flush() || !table_set(last, new.first) {
		return .Broken
	}
	return .None
}

// Writes `count` bytes into the clusters of a file, or zeros if there are none.
@(private="file")
bytes_put :: proc "contextless" (f: ^File, offset: u64, bytes: []u8, count: u64) -> bool {
	size := u64(g_volume.sector_size)
	for done := u64(0); done < count; {
		at := offset + done
		sector := sector_find(f, at) or_return
		skip := at % size
		part := min(count - done, size - skip)
		if part < size { // the rest of the sector stays
			sectors_read(sector, 1, SECTOR_AT) or_return
			part_put(s.data.bytes[SECTOR_AT + int(skip):][:part], bytes, done)
			sectors_write(sector, 1, SECTOR_AT) or_return
		} else {
			part = min(count - done, u64(g_volume.cluster_bytes) - at % u64(g_volume.cluster_bytes), ipc.FILE_BYTES) / size * size
			part_put(s.data.bytes[:part], bytes, done)
			sectors_write(sector, u32(part / size), 0) or_return
		}
		done += part
	}
	return true
}

@(private="file")
part_put :: proc "contextless" (into, bytes: []u8, from: u64) {
	if bytes == nil {
		bytes_clear(into)
	} else {
		copy(into, bytes[from:])
	}
}

// Writes where the contents are and when they changed, and tells those who have the file open.
@(private="file")
place_keep :: proc "contextless" (f: ^File) -> bool {
	n := &g_new
	set := set_read(n.slot) or_return
	set_changed(set)
	set_contents(set, f.first, f.size)
	stream := (^Stream_Entry)(&set[ENTRY_BYTES])
	stream.valid_bytes = f.valid
	if f.contiguous {
		stream.flags |= FLAG_NO_FAT_CHAIN
	}
	set_write(n.slot, set) or_return
	f.at_cluster = 0
	if n.old.first != 0 {
		for &d in g_dirs {
			if d.file.first == n.old.first {
				d.file = f^
			}
		}
	}
	return true
}