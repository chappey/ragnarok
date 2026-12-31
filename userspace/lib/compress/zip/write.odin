#+vet !unused-procedures
package zip

import "lib:checksum"
import "lib:compress/inflate"
import "lib:time"

/*
Writes ZIP archives as a stream, without seeking back in the output. PKWARE's APPNOTE.TXT, version 6.3.11,
https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT. Zip64, encryption and comments are not supported.

	zip.write_begin(&w, put, nil, list)
	zip.write_whole(&w, "a.txt", unix, bytes, room)      a file that is in memory; or
	zip.write_file(&w, "b.bin", unix); zip.write_data(&w, bytes) ...; zip.write_file_end(&w)
	zip.write_folder(&w, "c", unix)
	zip.write_end(&w)

After an error, all further calls do nothing and return the same error. So it is enough to check that of write_end.
*/
// [spec:zip-appnote]

VERSION      :: 20 // 2.0, the lowest version that has DEFLATE and folders. 4.4.3.2
IS_DIRECTORY :: 0x10 // the MS-DOS attribute, in the external attributes. 4.4.15
BYTES_MOST   :: 0xFFFFFFFF // sizes and offsets must be below this, which stands for Zip64. 4.4.8, 4.4.9, 4.4.24

Write_Error :: enum {
	None,
	Stopped, // `put` returned false
	Too_Many,
	Too_Long,
}

write_error_text :: proc "contextless" (error: Write_Error) -> string {
	switch error {
	case .None:     return ""
	case .Stopped:  return "it cannot be written"
	case .Too_Many: return "too many files for one archive"
	case .Too_Long: return "a file in an archive, and all of it, has less than 4 GiB"
	}
	return ""
}

Writer :: struct {
	put:      Put,
	user_ptr: rawptr,
	list:     []u8, // memory of the caller for the central directory, which is written last
	used:     int, // bytes of it in use
	entries:  int,
	at:       u64, // bytes written so far
	data_at:  u64, // the offset of the current file's data
	error:    Write_Error,
	encoder:  inflate.Encoder,
}

write_begin :: proc "contextless" (w: ^Writer, put: Put, user_ptr: rawptr, list: []u8) {
	w.put, w.user_ptr, w.list = put, user_ptr, list
	w.used, w.entries, w.at, w.error = 0, 0, 0, .None
}

// Adds a file that is in memory. `room` is for its compressed data: if that does not fit or is not smaller, the file is
// stored uncompressed. `modified` is Unix time, or 0 if unknown.
write_whole :: proc "contextless" (w: ^Writer, name: string, modified: i64, data, room: []u8) -> Write_Error {
	Into :: struct {
		room: []u8,
		used: int,
	}
	size := u64(len(data))
	e := Entry{name = name, method = STORED, crc = checksum.crc32(data), size = size, packed_size = size}
	to := Into{room = room[:min(len(room), len(data))]}
	inflate.encode_begin(&w.encoder, proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		to := (^Into)(user_ptr)
		n := copy(to.room[to.used:], bytes)
		to.used += n
		return n == len(bytes)
	}, rawptr(&to))
	inflate.encode_put(&w.encoder, data)
	bytes := data
	if inflate.encode_end(&w.encoder) && to.used < len(data) {
		bytes = room[:to.used]
		e.method, e.packed_size = DEFLATED, u64(to.used)
	}
	local_write(w, &e, modified) or_return
	bytes_write(w, bytes)
	return w.error
}

// Begins a file whose data comes in pieces. Its CRC and sizes are only known at the end, so they go into a data descriptor
// after the data. 4.3.9
write_file :: proc "contextless" (w: ^Writer, name: string, modified: i64) -> Write_Error {
	e := Entry{name = name, method = DEFLATED, flags = DESCRIBED}
	local_write(w, &e, modified) or_return
	w.data_at = w.at
	inflate.encode_begin(&w.encoder, proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		w := (^Writer)(user_ptr)
		bytes_write(w, bytes)
		return w.error == .None
	}, w)
	return .None
}

write_data :: proc "contextless" (w: ^Writer, data: []u8) -> Write_Error {
	if w.error == .None {
		row := w.list[w.used:]
		number_store(row[16:], checksum.crc32(data, number_load(row[16:], 4)), 4)
		size := u64(number_load(row[24:], 4)) + u64(len(data))
		if size >= BYTES_MOST {
			w.error = .Too_Long
			return w.error
		}
		number_store(row[24:], u32(size), 4)
		inflate.encode_put(&w.encoder, data)
	}
	return w.error
}

write_file_end :: proc "contextless" (w: ^Writer) -> Write_Error {
	if w.error != .None {
		return w.error
	}
	inflate.encode_end(&w.encoder)
	if w.error != .None {
		return w.error
	}
	row := w.list[w.used:]
	number_store(row[20:], u32(w.at - w.data_at), 4)
	header: [16]u8
	number_store(header[0:], DESCRIPTOR, 4)
	copy(header[4:], row[16:28])
	bytes_write(w, header[:])
	return row_end(w)
}

write_folder :: proc "contextless" (w: ^Writer, name: string, modified: i64) -> Write_Error {
	e := Entry{name = name, method = STORED, is_folder = true}
	return local_write(w, &e, modified)
}

write_end :: proc "contextless" (w: ^Writer) -> Write_Error {
	end: [END_BYTES]u8
	number_store(end[0:], END_OF_CENTRAL, 4)
	number_store(end[8:], u32(w.entries), 2)
	number_store(end[10:], u32(w.entries), 2)
	number_store(end[12:], u32(w.used), 4)
	number_store(end[16:], u32(w.at), 4)
	bytes_write(w, w.list[:w.used])
	bytes_write(w, end[:])
	return w.error
}

@(private)
bytes_write :: proc "contextless" (w: ^Writer, bytes: []u8) {
	switch {
	case w.error != .None:
	case w.at + u64(len(bytes)) >= BYTES_MOST: w.error = .Too_Long
	case !w.put(w.user_ptr, bytes):            w.error = .Stopped
	case:                                      w.at += u64(len(bytes))
	}
}

// Writes the local header, and fills in the same fields of the entry's row in the central directory. If the sizes are already
// known, that completes the row. Otherwise write_file_end does.
@(private)
local_write :: proc "contextless" (w: ^Writer, e: ^Entry, modified: i64) -> Write_Error {
	if w.error != .None {
		return w.error
	}
	length := len(e.name) + (1 if e.is_folder else 0) // a slash at the end marks a folder. 4.3.8
	if w.entries == ENTRIES_MOST || length > 0xFFFF || w.used + CENTRAL_BYTES + length > len(w.list) {
		w.error = .Too_Many
		return w.error
	}
	row := w.list[w.used:]
	for &b in row[:CENTRAL_BYTES] {
		b = 0
	}
	number_store(row[0:], CENTRAL_HEADER, 4)
	number_store(row[4:], VERSION, 2) // 4.4.2: the attributes are those of MS-DOS
	number_store(row[6:], VERSION, 2)
	number_store(row[8:], e.flags | NAME_IS_UTF8, 2)
	number_store(row[10:], e.method, 2)
	number_store(row[12:], date_packed(modified), 4)
	number_store(row[16:], e.crc, 4)
	number_store(row[20:], u32(e.packed_size), 4)
	number_store(row[24:], u32(e.size), 4)
	number_store(row[28:], u32(length), 2)
	number_store(row[38:], IS_DIRECTORY if e.is_folder else 0, 4)
	number_store(row[42:], u32(w.at), 4)
	name := row[CENTRAL_BYTES:][:length]
	copy(name, e.name)
	if e.is_folder {
		name[length - 1] = '/'
	}
	header: [LOCAL_BYTES]u8
	number_store(header[0:], LOCAL_HEADER, 4)
	copy(header[4:], row[6:32])
	number_store(header[28:], 0, 2)
	bytes_write(w, header[:])
	bytes_write(w, name)
	return row_end(w) if e.flags & DESCRIBED == 0 else w.error
}

@(private)
row_end :: proc "contextless" (w: ^Writer) -> Write_Error {
	if w.error == .None {
		w.used += CENTRAL_BYTES + int(number_load(w.list[w.used + 28:], 2))
		w.entries += 1
	}
	return w.error
}

NO_DATE :: (1 << 5 | 1) << 16 // 1980-01-01 0:00, the earliest possible, which many programs write if the date is unknown

// Converts to MS-DOS format, in UTC: the time in the lower 16 bits, the date in the upper. 4.4.6 only names it. The fields are
// in https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-dosdatetimetofiletime
@(private)
date_packed :: proc "contextless" (unix: i64) -> u32 {
	d := time.date(unix)
	if unix <= 0 || d[0] < 1980 || d[0] > 2107 {
		return NO_DATE
	}
	return ((d[0] - 1980) << 9 | d[1] << 5 | d[2]) << 16 | d[3] << 11 | d[4] << 5 | d[5] / 2
}

@(private)
number_store :: proc "contextless" (at: []u8, value: u32, bytes: uint) {
	for i in 0 ..< bytes {
		at[i] = u8(value >> (8 * i))
	}
}
