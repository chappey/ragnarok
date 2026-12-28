#+vet !unused-procedures
/*
Reads ZIP archives. PKWARE's APPNOTE.TXT, 4.3 for the parts and 4.4 for what is in them. No encryption, no
Zip64, one file. An archive comes from anywhere, so nothing in it is believed: what does not fit together is an
error, and never read. Needs no memory but what the caller has. Services 7.10

	about, error := zip.open(&g_archive, size, read, nil, room)
	for at := 0; at < len(g_archive.list); {
		e: zip.Entry
		e, error = zip.entry_next(&g_archive, &at)
	}
*/
package zip

import "lib:checksum"
import "lib:compress/inflate"
import "lib:ipc"
import "lib:time"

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

ENTRIES_MOST  :: 65534 // 4.4.21: 65535 means that Zip64 has the number
COMMENT_BYTES :: 65535 // 4.4.12
ROOM_LEAST    :: END_BYTES + COMMENT_BYTES
UNITS_MOST    :: 255 // of UTF-16 in one part of a name, as on our volumes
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
	Data_Damaged, // the decoder may know more
	Wrong_Length,
	Wrong_Sum,
	Stopped, // by whoever takes the bytes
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

// Fills `into` with what is at `offset` in the file. False if it cannot.
Read :: proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> bool

// Takes the next bytes of a file. False to stop.
Put :: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool

Archive :: struct {
	read:     Read,
	user_ptr: rawptr,
	size:     u64,
	list:     []u8, // the central directory, in memory of the caller
	list_at:  u64,
	entries:  int,
	at, end:  u64, // of the data that is being unpacked
	broken:   bool, // while it was read
	chunk:    [CHUNK_BYTES]u8,
}

Entry :: struct {
	name:              string, // without a slash at the end, in memory of the caller
	flags, method:     u32,
	crc:               u32,
	packed_size, size: u64,
	header_at:         u64, // the local one
	modified:          i64, // seconds since 1970, or 0 if it does not say. Taken for UTC, as nothing tells the zone
	is_folder:         bool,
}

number_load :: proc "contextless" (at: []u8, bytes: uint) -> (value: u32) {
	for i in 0 ..< bytes {
		value |= u32(at[i]) << (8 * i)
	}
	return
}

/*
Whether the name of a file in an archive is good. It has to lead down from the folder that we unpack to: no part
is empty, "." or "..", so it does not begin with a slash either. A backslash or a colon would mean more on other
systems, and the rest is what no volume of ours can have. 4.4.17.1, Security 3.12
*/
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
		case 0 ..< ' ', 0x7F, '\\', ':', '*', '?', '"', '<', '>', '|', 0xFFFD: // the last for what is no UTF-8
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
Finds the end of the central directory, 4.3.16, brings that into `room`, and looks at every entry in it. `room` has
at least ROOM_LEAST bytes, and as many as the longest directory that is wanted. `about` is the name of the entry
that something is wrong with, if it is one.
*/
open :: proc "contextless" (a: ^Archive, size: u64, read: Read, user_ptr: rawptr, room: []u8) -> (about: string, error: Error) {
	a.read, a.user_ptr, a.size, a.list, a.entries = read, user_ptr, size, nil, 0
	// A comment can be behind it, and only that. In front is the directory, so that nothing in a comment that looks
	// like the end is taken for it.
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

// Takes the one at `at` in the central directory, and moves that to the next. 4.3.12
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

// Unpacks one file, and checks that both headers and the data agree. Only after `None` was all that came good.
// Without `put` it only checks. 4.3.7
entry_unpack :: proc "contextless" (a: ^Archive, e: ^Entry, d: ^inflate.Decoder, put: Put = nil, user_ptr: rawptr = nil) -> Error {
	header: [LOCAL_BYTES]u8
	archive_read(a, e.header_at, header[:]) or_return
	name_size := int(number_load(header[26:], 2))
	// The list has a slash behind a folder.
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

// The next chunk of the data of a file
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
