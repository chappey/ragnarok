#+vet !unused-procedures
/*
Reads ZIP archives, and write.odin writes them. The numbers in comments are sections of PKWARE's APPNOTE.TXT: 4.3 for the
structure, 4.4 for the fields. Encryption, Zip64 and archives in several parts are not supported.

Archives are untrusted: all offsets, sizes and names are checked, and any contradiction is an error. The caller provides all
memory. Services 7.10

	about, error := zip.open(&g_archive, size, read, nil, room)
	for at := 0; at < len(g_archive.list); {
		e: zip.Entry
		e, error = zip.entry_next(&g_archive, &at)
	}
*/
// [spec:zip-appnote] [doc:services/07#7]
package zip

import "lib:checksum"
import "lib:compress/inflate"
import "lib:ipc"
import "lib:time"

LOCAL_HEADER   :: 0x04034B50 // 4.3.7
DESCRIPTOR     :: 0x08074B50 // 4.3.9
CENTRAL_HEADER :: 0x02014B50 // 4.3.12
END_OF_CENTRAL :: 0x06054B50 // 4.3.16
DESCRIPTOR_BYTES :: 16
LOCAL_BYTES    :: 30
CENTRAL_BYTES  :: 46
END_BYTES      :: 22

// Flags. 4.4.4
ENCRYPTED    :: 1 << 0
DESCRIBED    :: 1 << 3 // the CRC and sizes are in a data descriptor after the data
MASKED       :: 1 << 13 // the headers are encrypted
NAME_IS_UTF8 :: 1 << 11

// Compression methods. 4.4.5
DEFLATED :: 8
STORED   :: 0

ENTRIES_MOST  :: 65534 // 65535 means that the number is in a Zip64 record. 4.4.21
COMMENT_BYTES :: 65535 // the longest comment. 4.4.12
ROOM_LEAST    :: END_BYTES + COMMENT_BYTES
RECOVERED_NAME_MOST :: 1024 // our choice, as the next: a longer name is none when a directory is made anew
LOOKS_MOST    :: 2 * ENTRIES_MOST // at what could be a header or a descriptor then
UNITS_MOST    :: 255 // UTF-16 code units in one part of a path, the limit of FAT and exFAT
CHUNK_BYTES   :: 16 * 1024 // our choice

Error :: enum {
	None,
	Read_Failed,
	Cut_Off,
	Zip64,
	Split,
	List_Too_Long,
	List_Damaged,
	Name_Leads_Out,
	Name_Sign,
	Name_Too_Long,
	Encrypted,
	Unknown_Method,
	Lists_Differ,
	Data_Damaged, // the `error` of the Decoder has the details
	Wrong_Length,
	Wrong_Sum,
	Stopped, // `put` returned false
}

error_text :: proc "contextless" (error: Error) -> string {
	switch error {
	case .None:           return ""
	case .Read_Failed:    return "it cannot be read"
	case .Cut_Off:        return "truncated, or not a ZIP file"
	case .Zip64:          return "it is a Zip64 archive, which is not known here"
	case .Split:          return "it is one part of several"
	case .List_Too_Long:  return "its list of files is too long"
	case .List_Damaged:   return "its list of files is damaged"
	case .Name_Leads_Out: return "a name in it leads out of the folder"
	case .Name_Sign:      return "a name in it has a sign that cannot be in one"
	case .Name_Too_Long:  return "a name in it is too long"
	case .Encrypted:      return "it is encrypted"
	case .Unknown_Method: return "packed in a way that is not known here"
	case .Lists_Differ:   return "its two lists of files differ"
	case .Data_Damaged:   return "its data is damaged"
	case .Wrong_Length:   return "a wrong length"
	case .Wrong_Sum:      return "a wrong CRC-32"
	case .Stopped:        return "stopped"
	}
	return ""
}

// Fills `into` from `offset` in the archive file. False if that fails.
Read :: proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> bool

// Receives the next bytes of output, valid only during the call. Returning false stops.
Put :: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool

Archive :: struct {
	read:     Read,
	user_ptr: rawptr,
	size:     u64,
	list:     []u8, // the central directory, in the `room` that the caller passed to open
	list_at:  u64, // its offset in the file
	entries:  int,
	at, end:  u64, // the part of the entry's data that is not yet read, as offsets in the file
	broken:   bool, // `read` failed for that data
	chunk:    [CHUNK_BYTES]u8,
}

Entry :: struct {
	name:              string, // without the slash at the end of a folder. Points into Archive.list
	flags, method:     u32,
	crc:               u32,
	packed_size, size: u64,
	header_at:         u64, // the offset of the local header
	modified:          i64, // Unix time, or 0 if unknown. The format has no time zone, so it is taken for UTC
	is_folder:         bool,
}

// Reads a little-endian number of up to 4 bytes.
number_load :: proc "contextless" (at: []u8, bytes: uint) -> (value: u32) {
	for i in 0 ..< bytes {
		value |= u32(at[i]) << (8 * i)
	}
	return
}

/*
Checks that the name of an entry is safe to extract, for tar archives too. The path must stay below the target folder: no
part may be empty, "." or "..", which also rules out a slash at the start. It rejects all characters that FAT and exFAT do
not allow, among them the backslash and colon, which other systems could take for a separator or drive. 4.4.17.1,
Security 3.12
*/
// [doc:security#3]
name_check :: proc "contextless" (name: string) -> Error {
	if name == "" || !ipc.path_is_below(name) {
		return .Name_Leads_Out
	}
	units := 0
	for r in name {
		switch r {
		case '/':
			units = 0
			continue
		case 0 ..< ' ', 0x7F, '\\', ':', '*', '?', '"', '<', '>', '|', 0xFFFD: // the last stands for invalid UTF-8
			return .Name_Sign
		}
		units += 1 if r < 0x10000 else 2
		if units > UNITS_MOST {
			return .Name_Too_Long
		}
	}
	return .None
}

@(private)
archive_read :: proc "contextless" (a: ^Archive, at: u64, into: []u8) -> Error {
	if at > a.size || u64(len(into)) > a.size - at {
		return .Cut_Off
	}
	return .None if len(into) == 0 || a.read(a.user_ptr, at, into) else .Read_Failed
}

/*
Loads the central directory into `room`, and checks every entry in it. `room` needs at least ROOM_LEAST bytes, and limits the
size of the directory. If the error is about one entry, `about` is its name.
*/
open :: proc "contextless" (a: ^Archive, size: u64, read: Read, user_ptr: rawptr, room: []u8) -> (about: string, error: Error) {
	a.read, a.user_ptr, a.size, a.list, a.entries = read, user_ptr, size, nil, 0
	// Search backwards for the end record, 4.3.16. Only a comment can follow it, which must reach exactly to the end of the
	// file. A comment could contain a fake record, so the directory must also end right before the record.
	tail := room[:min(size, ROOM_LEAST)]
	archive_read(a, size - u64(len(tail)), tail) or_return
	at := len(tail) - END_BYTES
	for ; at >= 0; at -= 1 {
		if number_load(tail[at:], 4) != END_OF_CENTRAL || int(number_load(tail[at + 20:], 2)) != len(tail) - END_BYTES - at {
			continue
		}
		bytes, list_at := number_load(tail[at + 12:], 4), number_load(tail[at + 16:], 4)
		if list_at == max(u32) || u64(list_at) + u64(bytes) == size - u64(len(tail) - at) {
			break
		}
	}
	if at < 0 {
		return "", .Cut_Off
	}
	end := tail[at:]
	entries := number_load(end[10:], 2)
	bytes, list_at := number_load(end[12:], 4), number_load(end[16:], 4)
	if entries > ENTRIES_MOST || bytes == max(u32) || list_at == max(u32) {
		return "", .Zip64
	}
	if number_load(end[4:], 4) != 0 || number_load(end[8:], 2) != entries {
		return "", .Split
	}
	if int(bytes) > len(room) {
		return "", .List_Too_Long
	}
	a.list_at = u64(list_at)
	archive_read(a, a.list_at, room[:bytes]) or_return
	a.list = room[:bytes]
	for next := 0; next < len(a.list); a.entries += 1 {
		e: Entry
		if e, error = entry_next(a, &next); error != .None {
			a.list = nil
			return e.name, error
		}
	}
	if a.entries != int(entries) {
		a.list = nil
		return "", .List_Damaged
	}
	return "", .None
}

/*
For an archive that `open` has refused, because its central directory is cut off or damaged: looks for the local headers in
the whole file, 4.3.7, and makes a directory from them in `room`. What is listed went through the same checks, and
entry_unpack still compares its length and CRC, but nobody can say what else was in the archive, so whoever shows any of it
has to say that. `entries` is 0 if nothing was found. The file is read once from its start to its end, and only LOOKS_MOST
times a little more, whatever is in it.
*/
recover :: proc "contextless" (a: ^Archive, size: u64, read: Read, user_ptr: rawptr, room: []u8) -> Error {
	a.read, a.user_ptr, a.size, a.list, a.list_at, a.entries = read, user_ptr, size, nil, size, 0
	used := 0 // bytes of the directory
	row: []u8 // behind these, of a file whose sizes only its descriptor has. nil if none is waited for
	data_at: u64
	looks := 0
	for at := u64(0); at + DESCRIPTOR_BYTES <= size; {
		part := a.chunk[:min(size - at, CHUNK_BYTES)]
		archive_read(a, at, part) or_return
		next := at + u64(len(part) - 3) // a signature can lie across the end of the part
		for i in 0 ..< len(part) - 3 {
			if part[i] != 'P' || part[i + 1] != 'K' {
				continue
			}
			found_at := at + u64(i)
			sign := number_load(part[i:], 4)
			if looks += int(sign == LOCAL_HEADER || sign == DESCRIPTOR); looks > LOOKS_MOST {
				a.list, a.entries = nil, 0
				return .List_Too_Long
			}
			switch sign {
			case DESCRIPTOR:
				header: [DESCRIPTOR_BYTES]u8
				if row == nil || archive_read(a, found_at, header[:]) != .None || u64(number_load(header[8:], 4)) != found_at - data_at {
					continue
				}
				copy(row[16:28], header[4:])
			case LOCAL_HEADER:
				header: [LOCAL_BYTES]u8
				if found_at >= BYTES_MOST || archive_read(a, found_at, header[:]) != .None {
					continue
				}
				name_size := int(number_load(header[26:], 2))
				if name_size > RECOVERED_NAME_MOST {
					row = nil
					continue
				}
				if a.entries == ENTRIES_MOST || CENTRAL_BYTES + name_size > len(room) - used {
					a.list, a.entries = nil, 0
					return .List_Too_Long
				}
				row = room[used:][:CENTRAL_BYTES + name_size]
				for &b in row[:CENTRAL_BYTES] {
					b = 0
				}
				number_store(row[0:], CENTRAL_HEADER, 4)
				copy(row[6:30], header[4:])
				number_store(row[42:], u32(found_at), 4)
				data_at = found_at + LOCAL_BYTES + u64(name_size) + u64(number_load(header[28:], 2))
				if archive_read(a, found_at + LOCAL_BYTES, row[CENTRAL_BYTES:]) != .None || !row_check(a, room[:used + len(row)], used) {
					row = nil
					continue
				}
				if number_load(header[6:], 2) & DESCRIBED != 0 {
					continue
				}
			case:
				continue
			}
			// The row is whole now.
			end := data_at + u64(number_load(row[20:], 4))
			if end <= size && row_check(a, room[:used + len(row)], used) {
				used += len(row)
				a.entries += 1
				// Its data can hold an archive too, whose files are not of this one. But a wrong size must not hide what follows.
				after: [2]u8
				if end == size || archive_read(a, end, after[:]) == .None && string(after[:]) == "PK" {
					next = max(end, found_at + 1)
					row = nil
					break
				}
			}
			row = nil
		}
		at = next
	}
	a.list = room[:used]
	return .None
}

// Whether the row at that offset of a directory is one that entry_next takes
@(private)
row_check :: proc "contextless" (a: ^Archive, list: []u8, at: int) -> bool {
	a.list = list
	at := at
	_, error := entry_next(a, &at)
	return error == .None
}

// Reads the entry at offset `at` in Archive.list, and moves `at` to the next one. Start with 0, until `at` is the length of
// the list. 4.3.12
entry_next :: proc "contextless" (a: ^Archive, at: ^int) -> (e: Entry, error: Error) {
	row := a.list[clamp(at^, 0, len(a.list)):]
	if len(row) < CENTRAL_BYTES || number_load(row, 4) != CENTRAL_HEADER {
		return {}, .List_Damaged
	}
	name_size := int(number_load(row[28:], 2))
	size := CENTRAL_BYTES + name_size + int(number_load(row[30:], 2)) + int(number_load(row[32:], 2))
	if size > len(row) {
		return {}, .List_Damaged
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
	if packed := number_load(row[12:], 4); packed != NO_DATE {
		e.modified = time.from_packed(packed)
	}
	if e.is_folder = name_size > 0 && e.name[name_size - 1] == '/'; e.is_folder {
		e.name = e.name[:name_size - 1]
	}
	error = name_check(e.name)
	switch {
	case error != .None:
	case e.flags & (ENCRYPTED | MASKED) != 0:                 error = .Encrypted
	case e.method != STORED && e.method != DEFLATED:          error = .Unknown_Method
	case max(e.size, e.packed_size, e.header_at) == u64(max(u32)): error = .Zip64
	case (e.is_folder && e.size != 0) || (e.method == STORED && e.size != e.packed_size): error = .List_Damaged
	}
	return
}

// Unpacks one file to `put`, and checks that its two headers and the data agree. The output can only be trusted once this
// returns None. Without `put` it only checks. 4.3.7
entry_unpack :: proc "contextless" (a: ^Archive, e: ^Entry, d: ^inflate.Decoder, put: Put = nil, user_ptr: rawptr = nil) -> Error {
	header: [LOCAL_BYTES]u8
	archive_read(a, e.header_at, header[:]) or_return
	name_size := int(number_load(header[26:], 2))
	// entry_next has removed the slash from the name of a folder.
	if name_size != len(e.name) + (1 if e.is_folder else 0) || name_size > len(a.chunk) {
		return .Lists_Differ
	}
	name := a.chunk[:name_size]
	archive_read(a, e.header_at + LOCAL_BYTES, name) or_return
	flags := number_load(header[6:], 2)
	if number_load(header[0:], 4) != LOCAL_HEADER || string(name[:len(e.name)]) != e.name || number_load(header[8:], 2) != e.method ||
	   flags & (ENCRYPTED | MASKED) != 0 ||
	   (flags & DESCRIBED == 0 && (number_load(header[14:], 4) != e.crc || u64(number_load(header[18:], 4)) != e.packed_size || u64(number_load(header[22:], 4)) != e.size)) {
		return .Lists_Differ
	}
	a.at = e.header_at + LOCAL_BYTES + u64(name_size) + u64(number_load(header[28:], 2))
	a.end = a.at + e.packed_size
	a.broken = false
	if a.end > a.list_at {
		return .Cut_Off
	}

	crc := u32(0)
	if e.method == STORED {
		for data := data_more(a); len(data) > 0; data = data_more(a) {
			crc = checksum.crc32(data, crc)
			if put != nil && !put(user_ptr, data) {
				return .Stopped
			}
		}
		if a.broken {
			return .Read_Failed
		}
	} else {
		inflate.decode_begin(d, .Raw, nil, int(e.size), data_more, a)
		for chunk in inflate.decode_next(d) {
			if put != nil && !put(user_ptr, chunk) {
				return .Stopped
			}
		}
		if a.broken {
			return .Read_Failed
		}
		if d.error != .None {
			return .Data_Damaged
		}
		if u64(d.written) != e.size || u64(d.taken) != e.packed_size {
			return .Wrong_Length
		}
		crc = d.checksum
	}
	return .None if crc == e.crc else .Wrong_Sum
}

// Reads the next chunk of an entry's data. An inflate.Read, with the Archive as its user_ptr
@(private)
data_more :: proc "contextless" (user_ptr: rawptr) -> []u8 {
	a := (^Archive)(user_ptr)
	data := a.chunk[:min(a.end - a.at, CHUNK_BYTES)]
	if len(data) == 0 || archive_read(a, a.at, data) != .None {
		a.broken |= len(data) > 0
		return nil
	}
	a.at += u64(len(data))
	return data
}
