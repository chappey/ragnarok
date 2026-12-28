package maps

import "lib:fmt"
import "lib:ipc"
import "lib:strings"

/*
What the tile server gave, kept in the folder beside the pins, so that a place seen before is there at once and without a
network. A list says which files those are: only they are ever renewed or deleted, and never what the user put there.
Services 51.15
*/

STORE_FILE         :: "tiles.idx"
STORE_FOLDER       :: "maps" // tiles are kept in a folder of this name only: a terminal hands over whichever it is in
RECORDS_MOST       :: 4096 // our choice, as is the next one: some 60 MiB of usual tiles
KEPT_BYTES_MOST    :: 128 << 20
EVICT_FOR_ROOM     :: 32 // our choice: tiles that go at once when the disk is full
@(private = "file")
MAGIC              :: u64(0x3130_5350_414D_4B52) // "RKMAPS01"
STORE_HEADER_BYTES :: 16

// As it is in the file, one behind the other.
Record :: struct {
	tile:        Tile,
	bytes:       u32, // of the file; 0: there is none, and the record is free
	fetched:     i64, // seconds since 1970, when the server last said that it is right
	fresh_until: i64,
	tag:         Tag,
}
#assert(size_of(Record) == 80)

// What the server calls this version of a tile. https://www.rfc-editor.org/rfc/rfc9110.html#section-8.8.3
Tag :: struct {
	count: u8, // 0: it said none, or one that is too long
	bytes: [47]u8,
}

g_records: [RECORDS_MOST]Record
g_record_count: int // that the file has, with free ones between
g_kept_bytes: int
g_keeps: bool // tiles are written to the folder
g_store_full: bool // the disk is, so no more are
@(private = "file")
g_save: ipc.Save

tag_text :: proc "contextless" (t: ^Tag) -> string {
	return string(t.bytes[:min(int(t.count), len(t.bytes))])
}

tile_path :: proc "contextless" (into: []u8, tile: Tile) -> string {
	return fmt.bprintf(into, "%i/%i/%i.png", tile.z, tile.x, tile.y)
}

// Reads the list, or begins one. The folder is `f`, whose name is the last part of `root`.
store_open :: proc "contextless" (f: ^ipc.Files, root: string) {
	g_record_count, g_kept_bytes, g_keeps = 0, 0, false
	at := len(root)
	for at > 0 && root[at - 1] != '/' {
		at -= 1
	}
	if f == nil || !f.writable || !strings.equal_fold(root[at:], STORE_FOLDER) {
		return
	}
	error := ipc.fs_call(f, .Open, STORE_FILE)
	if error == .Not_Found {
		header := [2]u64{MAGIC, 0}
		if ipc.save_begin(&g_save, f, STORE_FILE) == .None {
			ipc.save_put(&g_save, ([^]u8)(&header)[:STORE_HEADER_BYTES])
			g_keeps = ipc.save_keep(&g_save) == .None
		}
		return
	}
	if error != .None || f.channel.is_directory {
		return
	}
	data, read_error := ipc.fs_read(f, 0, STORE_HEADER_BYTES)
	if read_error != .None || len(data) != STORE_HEADER_BYTES || (^u64)(raw_data(data))^ != MAGIC {
		return // it is not ours, so nothing is written
	}
	into := ([^]u8)(&g_records)[:size_of(g_records)]
	count := 0
	for count < len(into) {
		data, read_error = ipc.fs_read(f, u64(STORE_HEADER_BYTES + count))
		if read_error != .None {
			return
		}
		if len(data) == 0 {
			break
		}
		count += copy(into[count:], data)
	}
	g_record_count = count / size_of(Record)
	for &r in g_records[:g_record_count] {
		t := r.tile
		if t.z < 0 || t.z > STREAM_LEVEL_MOST || t.x < 0 || t.y < 0 || t.x >= 1 << uint(t.z) || t.y >= 1 << uint(t.z) || r.bytes > TILE_FILE_BYTES {
			r = {}
		}
		g_kept_bytes += int(r.bytes)
	}
	g_keeps = true
}

// Its number in the list, or -1.
store_find :: proc "contextless" (tile: Tile) -> int {
	for &r, i in g_records[:g_record_count] {
		if r.bytes > 0 && r.tile == tile {
			return i
		}
	}
	return -1
}

// The record is written before the file is: one without a file harms nobody, but a file without one would stay for ever.
store_put :: proc "contextless" (f: ^ipc.Files, tile: Tile, data: []u8, fresh_until: i64, tag: Tag) {
	if !g_keeps || g_store_full || len(data) == 0 {
		return
	}
	i := store_find(tile)
	if i >= 0 {
		g_kept_bytes -= int(g_records[i].bytes)
		g_records[i].bytes = 0
	}
	for g_kept_bytes + len(data) > KEPT_BYTES_MOST {
		store_evict(f) or_break
	}
	if i < 0 {
		i = record_free(f)
	}
	g_records[i] = {tile, u32(len(data)), ipc.now_unix(), fresh_until, tag}
	g_record_count = max(g_record_count, i + 1)
	g_kept_bytes += len(data)
	if !record_write(f, i) {
		g_keeps = false
		return
	}
	error := tile_save(f, tile, data)
	if error == .Full {
		for _ in 0 ..< EVICT_FOR_ROOM {
			store_evict(f, but = i) or_break
		}
		error = tile_save(f, tile, data)
	}
	if error != .None {
		g_store_full = error == .Full
		record_drop(f, i)
	}
}

// The server says that the one we have is still right.
store_renew :: proc "contextless" (f: ^ipc.Files, tile: Tile, fresh_until: i64) {
	if i := store_find(tile); i >= 0 && g_keeps {
		g_records[i].fetched, g_records[i].fresh_until = ipc.now_unix(), fresh_until
		record_write(f, i)
	}
}

@(private = "file")
tile_save :: proc "contextless" (f: ^ipc.Files, tile: Tile, data: []u8) -> ipc.Fs_Error {
	path: [48]u8
	for text in ([2]string{fmt.bprintf(path[:16], "%i", tile.z), fmt.bprintf(path[16:], "%i/%i", tile.z, tile.x)}) {
		if error := ipc.fs_call(f, .Make_Directory, text); error != .None && error != .Exists {
			return error
		}
	}
	ipc.save_begin(&g_save, f, tile_path(path[:], tile)) or_return
	ipc.save_put(&g_save, data)
	return ipc.save_keep(&g_save)
}

// Deletes the one that was fetched or found right the longest time ago. False if there is none.
@(private = "file")
store_evict :: proc "contextless" (f: ^ipc.Files, but := -1) -> bool {
	oldest := -1
	for &r, i in g_records[:g_record_count] {
		if r.bytes > 0 && i != but && (oldest < 0 || r.fetched < g_records[oldest].fetched) {
			oldest = i
		}
	}
	if oldest < 0 {
		return false
	}
	path: [48]u8
	ipc.fs_call(f, .Remove, tile_path(path[:], g_records[oldest].tile))
	record_drop(f, oldest)
	return true
}

@(private = "file")
record_free :: proc "contextless" (f: ^ipc.Files) -> int {
	for {
		for &r, i in g_records[:g_record_count] {
			if r.bytes == 0 {
				return i
			}
		}
		if g_record_count < RECORDS_MOST {
			return g_record_count
		}
		store_evict(f)
	}
}

@(private = "file")
record_drop :: proc "contextless" (f: ^ipc.Files, i: int) {
	g_kept_bytes -= int(g_records[i].bytes)
	g_records[i] = {}
	record_write(f, i)
}

@(private = "file")
record_write :: proc "contextless" (f: ^ipc.Files, i: int) -> bool {
	return ipc.fs_write_at(f, STORE_FILE, u64(STORE_HEADER_BYTES + i * size_of(Record)), ([^]u8)(&g_records[i])[:size_of(Record)]) == .None
}
