package tools

import "lib:fmt"
import "lib:inflate"
import "lib:ipc"
import "lib:tool"
import archive "lib:zip"

// ZIP archives. PKWARE's APPNOTE.TXT, 4.3 for the parts and 4.4 for what is in them. lib:zip reads them. Every name
// is checked before the first file is written, and so is every byte. Services 7.10

LIST_BYTES  :: 4 << 20 // our choice: of the central directory
NAMES_SLOTS :: 1 << 18 // a power of two, and more than twice the names there can be
WHOLE_BYTES :: WORK_BYTES - REST_AT // our choice: files of up to this many are packed in memory first
DATE        :: 1 << 5 | 1 // 4.4.6: 1980-01-01, as nobody tells us the right one

g_list: []u8 // the central directory
g_list_count: int
g_names: []u64 // hashes of names, in slots. The lowest bit is set for a folder, and 0 is empty

lists_begin :: proc "contextless" () {
	g_list = ipc.memory_new(LIST_BYTES)[:LIST_BYTES]
	g_names = ([^]u64)(ipc.memory_new(NAMES_SLOTS * size_of(u64)))[:NAMES_SLOTS]
}

// -- Names --

// Letters of ASCII are the same in either case, as they are on a volume.
name_hash :: proc "contextless" (name: string) -> u64 {
	hash := u64(0xCBF29CE484222325) // FNV-1a
	for c in transmute([]u8)name {
		hash = (hash ~ u64(fmt.lower(c))) * 0x100000001B3
	}
	return max(hash &~ 1, 2)
}

name_find :: proc "contextless" (name: string) -> (found, is_folder: bool) {
	slot := name_slot(name_hash(name))
	return slot^ != 0, slot^ & 1 != 0
}

// False if the name was there before.
name_add :: proc "contextless" (name: string, is_folder := false) -> bool {
	hash := name_hash(name)
	slot := name_slot(hash)
	if slot^ != 0 {
		return false
	}
	slot^ = hash | (1 if is_folder else 0)
	return true
}

// Where it is, or could go
name_slot :: proc "contextless" (hash: u64) -> ^u64 {
	at := hash >> 1
	for g_names[at % NAMES_SLOTS] != 0 && g_names[at % NAMES_SLOTS] &~ 1 != hash {
		at += 1
	}
	return &g_names[at % NAMES_SLOTS]
}

// -- Packing --

g_offset: u64 // where the next file begins in the archive

zip_put :: proc "contextless" (bytes: []u8) -> bool {
	put(bytes)
	g_offset += u64(len(bytes))
	return true
}

zip :: proc "contextless" () {
	lists_begin()
	packed := ipc.memory_new(WHOLE_BYTES)[:WHOLE_BYTES]
	entries := 0
	for file_next() {
		title: [ipc.TITLE_BYTES_MOST]u8
		name := name_make(file_title(), title[:])
		if name == "" || !name_add(name) {
			fail("two files would have the name ", name, " in the archive")
		}
		entries += 1
		if entries > archive.ENTRIES_MOST || g_list_count + archive.CENTRAL_BYTES + len(name) > len(g_list) {
			fail("too many files for one archive")
		}
		start := g_offset
		e := Entry{name = name, method = archive.STORED}

		// If all of it is in memory, its size is known before its data.
		whole := g.work[REST_AT:]
		count := 0
		for count < len(whole) {
			n := take(whole[count:])
			if n == 0 {
				break
			}
			count += n
		}
		if count < len(whole) {
			data := whole[:count]
			e.crc, e.size, e.packed_size = inflate.crc_32(data), u64(count), u64(count)
			if n := pack_into(packed[:count], data); n < count {
				e.method, e.packed_size, data = archive.DEFLATED, u64(n), packed[:n]
			}
			local_put(&e)
			zip_put(data)
		} else {
			e.method, e.flags = archive.DEFLATED, archive.DESCRIBED
			local_put(&e)
			data_at := g_offset
			inflate.encode_begin(&g_encoder, proc "contextless" (_: rawptr, bytes: []u8) -> bool {
				return zip_put(bytes)
			})
			for data := whole; len(data) > 0; data, _ = chunk_next() {
				e.crc = inflate.crc_32(data, e.crc)
				e.size += u64(len(data))
				inflate.encode_put(&g_encoder, data)
			}
			inflate.encode_end(&g_encoder)
			e.packed_size = g_offset - data_at
			if max(e.size, e.packed_size) >= u64(max(u32)) {
				fail(name, ": a file in an archive has less than 4 GiB")
			}
			header: [16]u8
			number_store(header[0:], archive.DESCRIPTOR, 4)
			sizes_store(header[4:], &e)
			zip_put(header[:])
		}
		if g_offset >= u64(max(u32)) {
			fail("an archive has less than 4 GiB")
		}

		row := g_list[g_list_count:]
		number_store(row[0:], archive.CENTRAL_HEADER, 4)
		number_store(row[4:], VERSION, 2)
		common_store(row[6:], &e)
		number_store(row[42:], u32(start), 4)
		g_list_count += archive.CENTRAL_BYTES + copy(row[archive.CENTRAL_BYTES:], name)
	}
	end: [archive.END_BYTES]u8
	number_store(end[0:], archive.END_OF_CENTRAL, 4)
	number_store(end[8:], u32(entries), 2)
	number_store(end[10:], u32(entries), 2)
	number_store(end[12:], u32(g_list_count), 4)
	number_store(end[16:], u32(g_offset), 4)
	put(g_list[:g_list_count])
	put(end[:])
}

VERSION :: 20 // needed for DEFLATE and folders. 4.4.3.2

// The path as it was typed, without its volume and anything that would lead up.
name_make :: proc "contextless" (path: string, into: []u8) -> string {
	rest := path
	for c, i in transmute([]u8)path {
		if c == ':' {
			rest = path[i + 1:]
		}
	}
	count := 0
	for part in ipc.path_next(&rest) {
		switch part {
		case "", ".":
		case "..":
			for count > 0 {
				count -= 1
				if into[count] == '/' {
					break
				}
			}
		case:
			if count > 0 {
				into[count] = '/'
				count += 1
			}
			count += copy(into[count:], part)
		}
	}
	return string(into[:count])
}

// Packs what is in memory. If it does not get smaller the result is as long as `into`, and worth nothing.
pack_into :: proc "contextless" (into, data: []u8) -> int {
	Into :: struct {
		room: []u8,
		used: int,
	}
	to := Into{room = into}
	inflate.encode_begin(&g_encoder, proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		to := (^Into)(user_ptr)
		n := copy(to.room[to.used:], bytes)
		to.used += n
		return n == len(bytes)
	}, rawptr(&to))
	inflate.encode_put(&g_encoder, data)
	return to.used if inflate.encode_end(&g_encoder) else len(into)
}

local_put :: proc "contextless" (e: ^Entry) {
	header: [archive.LOCAL_BYTES]u8
	number_store(header[0:], archive.LOCAL_HEADER, 4)
	common_store(header[4:], e)
	zip_put(header[:])
	zip_put(transmute([]u8)e.name)
}

// What a local header and one in the central directory have in the same order. 4.3.7, 4.3.12
common_store :: proc "contextless" (at: []u8, e: ^Entry) {
	number_store(at[0:], VERSION, 2)
	number_store(at[2:], e.flags | archive.NAME_IS_UTF8, 2)
	number_store(at[4:], e.method, 2)
	number_store(at[8:], DATE, 2)
	sizes_store(at[10:], e)
	number_store(at[22:], u32(len(e.name)), 2)
}

sizes_store :: proc "contextless" (at: []u8, e: ^Entry) {
	number_store(at[0:], e.crc, 4)
	number_store(at[4:], u32(e.packed_size), 4)
	number_store(at[8:], u32(e.size), 4)
}

number_store :: proc "contextless" (at: []u8, value: u32, bytes: uint) {
	for i in 0 ..< bytes {
		at[i] = u8(value >> (8 * i))
	}
}

// -- Unpacking --

Entry :: archive.Entry

g_archive: archive.Archive
g_piece: struct {
	chunk: [ipc.FILE_BYTES]u8, // what was read last
	at:    u64,
	count: int,
	error: ipc.Fs_Error,
}

archive_fail :: proc "contextless" (parts: ..string) -> ! {
	if tool.g_save.files != nil {
		save_forget()
	}
	all: [6]string
	all[0], all[1] = g_words[0], ": "
	copy(all[2:], parts)
	fail(..all[:])
}

// For what the library has found wrong, with one entry if `name` is not empty
archive_check :: proc "contextless" (error: archive.Error, name := "") {
	if error == .None {
		return
	}
	text := archive.error_text(error)
	#partial switch error {
	case .Read_Failed:  archive_fail(ipc.fs_error_text(g_piece.error))
	case .Data_Damaged: text = inflate.error_text(g_decoder.error)
	}
	if name == "" {
		archive_fail(text)
	}
	archive_fail(text, ": ", name)
}

entry_next :: proc "contextless" (at: ^int) -> Entry {
	e, error := archive.entry_next(&g_archive, at)
	archive_check(error, e.name)
	return e
}

unzip :: proc "contextless" () {
	lists_begin()
	archive_open()

	// First everything is looked at, and nothing written.
	total := u64(0)
	for at := 0; at < len(g_archive.list); {
		e := entry_next(&at)
		if !name_add(e.name, e.is_folder) {
			archive_fail("a name is there twice: ", e.name)
		}
		if total += e.size; total > inflate.UNPACKED_BYTES_MOST {
			archive_fail("it unpacks to more than 1 GiB")
		}
		if g_flags['l'] {
			put_number(e.size, 12)
			put("  ")
			put(e.name)
			put("/\n" if e.is_folder else "\n")
		}
	}
	if g_flags['l'] {
		return
	}
	folder := &tool.g_files[1]
	if folder.channel == nil {
		archive_fail("it needs a folder to unpack to")
	}
	for at := 0; at < len(g_archive.list); {
		e := entry_next(&at)
		folders_check(folder, &e)
		error := ipc.fs_call(folder, .Open, e.name)
		if error == .None && !(e.is_folder && bool(folder.channel.is_directory)) {
			archive_fail("there is one already: ", e.name)
		}
		if error != .None && error != .Not_Found {
			archive_fail(e.name, ": ", ipc.fs_error_text(error))
		}
		if !e.is_folder {
			archive_check(archive.entry_unpack(&g_archive, &e, &g_decoder), e.name)
		}
	}

	for at := 0; at < len(g_archive.list); {
		e := entry_next(&at)
		folders_make(folder, e.name if e.is_folder else name_above(e.name))
		if !e.is_folder {
			if ipc.fs_call(folder, .Open, e.name) != .Not_Found { // the volume knows more letters that are the same
				archive_fail("there is one already: ", e.name)
			}
			save_begin(folder, e.name, e.name)
			archive_check(archive.entry_unpack(&g_archive, &e, &g_decoder, proc "contextless" (_: rawptr, bytes: []u8) -> bool {
				save_put(bytes)
				return true
			}), e.name)
			save_keep()
		}
		put(e.name)
		put("/\n" if e.is_folder else "\n")
	}
}

name_above :: proc "contextless" (name: string) -> string {
	for i := len(name) - 1; i > 0; i -= 1 {
		if name[i] == '/' {
			return name[:i]
		}
	}
	return ""
}

// A file cannot be the folder of another as well.
folders_check :: proc "contextless" (folder: ^ipc.Files, e: ^Entry) {
	for above := name_above(e.name); above != ""; above = name_above(above) {
		if found, is_folder := name_find(above); found && !is_folder {
			archive_fail("a file in it is also a folder: ", above)
		}
		if ipc.fs_call(folder, .Open, above) == .None && !folder.channel.is_directory {
			archive_fail("there is a file instead of a folder: ", above)
		}
	}
}

folders_make :: proc "contextless" (f: ^ipc.Files, path: string) {
	for end in 1 ..= len(path) {
		if end == len(path) || path[end] == '/' {
			if error := ipc.fs_call(f, .Make_Directory, path[:end]); error != .None && error != .Exists {
				archive_fail(path[:end], ": ", ipc.fs_error_text(error))
			}
		}
	}
}

archive_open :: proc "contextless" () {
	f := &tool.g_files[0]
	if error := ipc.fs_call(f, .Open); error != .None {
		archive_fail(ipc.fs_error_text(error))
	}
	if f.channel.is_directory {
		archive_fail("a folder")
	}
	about, error := archive.open(&g_archive, f.channel.size, archive_read, nil, g_list)
	archive_check(error, about)
}

// Reads from anywhere in the archive.
archive_read :: proc "contextless" (_: rawptr, at: u64, into: []u8) -> bool {
	r := &g_piece
	for done := 0; done < len(into); {
		from := at + u64(done)
		if from < r.at || from >= r.at + u64(r.count) {
			data, error := ipc.fs_read(&tool.g_files[0], from)
			if error != .None || len(data) == 0 {
				r.error = error if error != .None else .Broken
				return false
			}
			r.at, r.count = from, copy(r.chunk[:], data)
		}
		done += copy(into[done:], r.chunk[from - r.at:r.count])
	}
	return true
}
