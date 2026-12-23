package tools

import "lib:fmt"
import "lib:inflate"
import "lib:ipc"

/*
ZIP archives. PKWARE's APPNOTE.TXT, 4.3 for the parts and 4.4 for what is in them. No encryption, no Zip64,
one file. An archive comes from anywhere, so nothing in it is believed: every name is checked before the
first file is written, and so is every byte. Services 7.10
*/

LOCAL_HEADER   :: 0x04034B50 // 4.3.7
DESCRIPTOR     :: 0x08074B50 // 4.3.9
CENTRAL_HEADER :: 0x02014B50 // 4.3.12
END_OF_CENTRAL :: 0x06054B50 // 4.3.16
LOCAL_BYTES    :: 30
CENTRAL_BYTES  :: 46
END_BYTES      :: 22

// 4.4.4
ENCRYPTED    :: 1 << 0
DESCRIBED    :: 1 << 3 // CRC and sizes come behind the data
MASKED       :: 1 << 13
NAME_IS_UTF8 :: 1 << 11

DEFLATED :: 8 // the method. 4.4.5
STORED   :: 0

ENTRIES_MOST :: 65534 // 4.4.21: 65535 means that Zip64 has the number
LIST_BYTES   :: 4 << 20 // our choice: of the central directory
NAMES_SLOTS  :: 1 << 18 // a power of two, and more than twice the names there can be
WHOLE_BYTES  :: WORK_BYTES - REST_AT // our choice: files of up to this many are packed in memory first
DATE         :: 1 << 5 | 1 // 4.4.6: 1980-01-01, as nobody tells us the right one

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

/*
What is wrong with the name of a file in an archive, or "". It has to lead down from the folder that we unpack
to: no part is empty, "." or "..", so it does not begin with a slash either. A backslash or a colon would mean
more on other systems, and the rest is what no volume of ours can have. 4.4.17.1, Security 3.12
*/
name_trouble :: proc "contextless" (name: string) -> string {
	if name == "" || !ipc.path_is_below(name) {
		return "a name in it leads out of the folder"
	}
	units := 0 // of UTF-16, of which a name has at most 255
	for r in name {
		switch r {
		case '/':
			units = 0
			continue
		case 0 ..< ' ', 0x7F, '\\', ':', '*', '?', '"', '<', '>', '|', 0xFFFD: // the last for what is no UTF-8
			return "a name in it has a sign that cannot be in one"
		}
		units += 1 if r < 0x10000 else 2
		if units > 255 {
			return "a name in it is too long"
		}
	}
	return ""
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
		if entries > ENTRIES_MOST || g_list_count + CENTRAL_BYTES + len(name) > len(g_list) {
			fail("too many files for one archive")
		}
		start := g_offset
		e := Entry{name = name, method = STORED}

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
				e.method, e.packed_size, data = DEFLATED, u64(n), packed[:n]
			}
			local_put(&e)
			zip_put(data)
		} else {
			e.method, e.flags = DEFLATED, DESCRIBED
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
			number_store(header[0:], DESCRIPTOR, 4)
			sizes_store(header[4:], &e)
			zip_put(header[:])
		}
		if g_offset >= u64(max(u32)) {
			fail("an archive has less than 4 GiB")
		}

		row := g_list[g_list_count:]
		number_store(row[0:], CENTRAL_HEADER, 4)
		number_store(row[4:], VERSION, 2)
		common_store(row[6:], &e)
		number_store(row[42:], u32(start), 4)
		g_list_count += CENTRAL_BYTES + copy(row[CENTRAL_BYTES:], name)
	}
	end: [END_BYTES]u8
	number_store(end[0:], END_OF_CENTRAL, 4)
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
	header: [LOCAL_BYTES]u8
	number_store(header[0:], LOCAL_HEADER, 4)
	common_store(header[4:], e)
	zip_put(header[:])
	zip_put(transmute([]u8)e.name)
}

// What a local header and one in the central directory have in the same order. 4.3.7, 4.3.12
common_store :: proc "contextless" (at: []u8, e: ^Entry) {
	number_store(at[0:], VERSION, 2)
	number_store(at[2:], e.flags | NAME_IS_UTF8, 2)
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

number_load :: proc "contextless" (at: []u8, bytes: uint) -> (value: u32) {
	for i in 0 ..< bytes {
		value |= u32(at[i]) << (8 * i)
	}
	return
}

// -- Unpacking --

Entry :: struct {
	name:              string,
	flags, method:     u32,
	crc:               u32,
	packed_size, size: u64,
	header_at:         u64, // the local one
	data_at:           u64,
	is_folder:         bool,
}

g_archive: struct {
	files:      ^ipc.Files,
	name:       string,
	size:       u64,
	chunk:      [ipc.FILE_BYTES]u8, // what was read last
	chunk_at:   u64,
	chunk_size: int,
	list_at:    u64,
	at, end:    u64, // of the data that is being unpacked
}

archive_fail :: proc "contextless" (parts: ..string) -> ! {
	if g_save.files != nil {
		save_forget()
	}
	all: [6]string
	all[0], all[1] = g_archive.name, ": "
	copy(all[2:], parts)
	fail(..all[:])
}

unzip :: proc "contextless" () {
	a := &g_archive
	a.files, a.name = &g_given[0], g_words[0]
	lists_begin()
	archive_open()

	// First everything is looked at, and nothing written.
	total := u64(0)
	for at := 0; at < g_list_count; {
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
	folder := &g_given[1]
	if folder.channel == nil {
		archive_fail("it needs a folder to unpack to")
	}
	for at := 0; at < g_list_count; {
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
			entry_unpack(&e, save = false)
		}
	}

	for at := 0; at < g_list_count; {
		e := entry_next(&at)
		folders_make(folder, e.name if e.is_folder else name_above(e.name))
		if !e.is_folder {
			if ipc.fs_call(folder, .Open, e.name) != .Not_Found { // the volume knows more letters that are the same
				archive_fail("there is one already: ", e.name)
			}
			save_begin(folder, e.name, e.name)
			entry_unpack(&e, save = true)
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

// Reads from anywhere in the archive.
archive_read :: proc "contextless" (at: u64, into: []u8) {
	a := &g_archive
	if at > a.size || u64(len(into)) > a.size - at {
		archive_fail("it breaks off, or is no ZIP file")
	}
	for done := 0; done < len(into); {
		from := at + u64(done)
		if from < a.chunk_at || from >= a.chunk_at + u64(a.chunk_size) {
			data, error := ipc.fs_read(a.files, from)
			if error != .None || len(data) == 0 {
				archive_fail(ipc.fs_error_text(error if error != .None else .Broken))
			}
			a.chunk_at, a.chunk_size = from, copy(a.chunk[:], data)
		}
		done += copy(into[done:], a.chunk[from - a.chunk_at:a.chunk_size])
	}
}

// Finds the end of the central directory, 4.3.16, and brings that into memory.
archive_open :: proc "contextless" () {
	a := &g_archive
	if error := ipc.fs_call(a.files, .Open); error != .None {
		archive_fail(ipc.fs_error_text(error))
	}
	if a.files.channel.is_directory {
		archive_fail("a folder")
	}
	a.size = a.files.channel.size
	// A comment of up to 64 KiB can be behind it, and only that. In front is the directory, so that nothing in a
	// comment that looks like the end is taken for it.
	tail := g.work[REST_AT:][:min(a.size, END_BYTES + 65535)]
	archive_read(a.size - u64(len(tail)), tail)
	at := len(tail) - END_BYTES
	for ; at >= 0; at -= 1 {
		if number_load(tail[at:], 4) != END_OF_CENTRAL || int(number_load(tail[at + 20:], 2)) != len(tail) - END_BYTES - at {
			continue
		}
		bytes, list_at := number_load(tail[at + 12:], 4), number_load(tail[at + 16:], 4)
		if list_at == max(u32) || u64(list_at) + u64(bytes) == a.size - u64(len(tail) - at) {
			break
		}
	}
	if at < 0 {
		archive_fail("it breaks off, or is no ZIP file")
	}
	end := tail[at:]
	entries := number_load(end[10:], 2)
	bytes, list_at := number_load(end[12:], 4), number_load(end[16:], 4)
	if entries > ENTRIES_MOST || bytes == max(u32) || list_at == max(u32) {
		archive_fail("it is a Zip64 archive, which is not known here")
	}
	if number_load(end[4:], 4) != 0 || number_load(end[8:], 2) != entries {
		archive_fail("it is one part of several")
	}
	if int(bytes) > len(g_list) {
		archive_fail("its list of files is too long")
	}
	a.list_at = u64(list_at)
	g_list_count = int(bytes)
	archive_read(a.list_at, g_list[:g_list_count])
	count := u32(0)
	for next := 0; next < g_list_count; count += 1 {
		entry_next(&next)
	}
	if count != entries {
		archive_fail("its list of files is damaged")
	}
}

// Takes the next one from the central directory. 4.3.12
entry_next :: proc "contextless" (at: ^int) -> (e: Entry) {
	row := g_list[at^:g_list_count]
	if len(row) < CENTRAL_BYTES || number_load(row, 4) != CENTRAL_HEADER {
		archive_fail("its list of files is damaged")
	}
	name_size := int(number_load(row[28:], 2))
	size := CENTRAL_BYTES + name_size + int(number_load(row[30:], 2)) + int(number_load(row[32:], 2))
	if size > len(row) {
		archive_fail("its list of files is damaged")
	}
	at^ += size
	e = {
		name        = string(row[CENTRAL_BYTES:][:name_size]),
		flags       = number_load(row[8:], 2),
		method      = number_load(row[10:], 2),
		crc         = number_load(row[16:], 4),
		packed_size = u64(number_load(row[20:], 4)),
		size        = u64(number_load(row[24:], 4)),
		header_at   = u64(number_load(row[42:], 4)),
	}
	if e.is_folder = name_size > 0 && e.name[name_size - 1] == '/'; e.is_folder {
		e.name = e.name[:name_size - 1]
	}
	if trouble := name_trouble(e.name); trouble != "" {
		archive_fail(trouble, ": ", e.name)
	}
	if e.flags & (ENCRYPTED | MASKED) != 0 {
		archive_fail("it is encrypted: ", e.name)
	}
	if e.method != STORED && e.method != DEFLATED {
		archive_fail("packed in a way that is not known here: ", e.name)
	}
	if max(e.size, e.packed_size, e.header_at) == u64(max(u32)) {
		archive_fail("it is a Zip64 archive, which is not known here")
	}
	if (e.is_folder && e.size != 0) || (e.method == STORED && e.size != e.packed_size) {
		archive_fail("its list of files is damaged")
	}
	return
}

// Unpacks one file, and checks that both headers and the data agree. Without `save` it only checks. 4.3.7
entry_unpack :: proc "contextless" (e: ^Entry, save: bool) {
	a := &g_archive
	header: [LOCAL_BYTES]u8
	name: [ipc.PATH_BYTES_MOST]u8
	archive_read(e.header_at, header[:])
	name_size := int(number_load(header[26:], 2))
	if len(e.name) != name_size || name_size > len(name) {
		archive_fail("its two lists of files differ: ", e.name)
	}
	archive_read(e.header_at + LOCAL_BYTES, name[:name_size])
	flags := number_load(header[6:], 2)
	if number_load(header[0:], 4) != LOCAL_HEADER || string(name[:name_size]) != e.name || number_load(header[8:], 2) != e.method ||
	   flags & (ENCRYPTED | MASKED) != 0 ||
	   (flags & DESCRIBED == 0 && (number_load(header[14:], 4) != e.crc || u64(number_load(header[18:], 4)) != e.packed_size || u64(number_load(header[22:], 4)) != e.size)) {
		archive_fail("its two lists of files differ: ", e.name)
	}
	a.at = e.header_at + LOCAL_BYTES + u64(name_size) + u64(number_load(header[28:], 2))
	a.end = a.at + e.packed_size
	if a.end > a.list_at {
		archive_fail("it breaks off, or is no ZIP file")
	}

	crc, trouble := u32(0), ""
	if e.method == STORED {
		for data := data_more(); len(data) > 0; data = data_more() {
			crc = inflate.crc_32(data, crc)
			if save {
				save_put(data)
			}
		}
	} else {
		inflate.decode_begin(&g_decoder, .Raw, nil, int(e.size), data_more)
		for chunk in inflate.decode_next(&g_decoder) {
			if save {
				save_put(chunk)
			}
		}
		crc, trouble = g_decoder.checksum, inflate.error_text(g_decoder.error)
		if trouble == "" && (u64(g_decoder.written) != e.size || u64(g_decoder.taken) != e.packed_size) {
			trouble = "a wrong length"
		}
	}
	if trouble == "" && crc != e.crc {
		trouble = "a wrong CRC-32"
	}
	if trouble != "" {
		archive_fail(e.name, ": ", trouble)
	}
}

// The next chunk of the data of a file
data_more :: proc "contextless" (_: rawptr = nil) -> []u8 {
	@(static) chunk: [ipc.PIPE_BYTES / 4]u8
	a := &g_archive
	data := chunk[:min(a.end - a.at, len(chunk))]
	archive_read(a.at, data)
	a.at += u64(len(data))
	return data
}
