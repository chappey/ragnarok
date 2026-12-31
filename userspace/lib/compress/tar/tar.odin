#+vet !unused-procedures
/*
Reads and writes tar archives: the ustar and pax formats of POSIX.1-2017, and GNU tar's long names. It works on a stream, and
the caller decompresses that first. Archives are untrusted, so all names are checked before they are returned.
https://pubs.opengroup.org/onlinepubs/9699919799/utilities/pax.html#tag_20_92_13_06. Services 7.15

	tar.read_begin(&g_reader, next)
	for entry in tar.entry_next(&g_reader) {
		for part in tar.data_next(&g_reader) {} // optional: entry_next skips the rest
	}
	if g_reader.error != .None {} // then some entries are missing
*/
// [doc:services/07#7]
package tar

import "lib:compress/zip"
import "lib:ipc"

BLOCK         :: 512
RECORDS_BYTES :: 64 << 10 // our choice: the longest extended header, which precedes an entry and has more fields for it

Error :: enum u8 {
	None,
	Not_Tar,
	Cut_Off,
	Damaged, // a header has a wrong checksum or invalid fields
	Name_Leads_Out,
	Name_Sign,
	Name_Too_Long,
	Sparse, // a file with holes, which is not supported
	Records_Too_Long,
	Unknown_Records, // a global extended header sets the name, size or time of all files
}

error_text :: proc "contextless" (error: Error) -> string {
	switch error {
	case .None:             return ""
	case .Not_Tar:          return "not a tar archive"
	case .Cut_Off:          return "it breaks off"
	case .Damaged:          return "it is damaged"
	case .Name_Leads_Out:   return zip.error_text(.Name_Leads_Out)
	case .Name_Sign:        return zip.error_text(.Name_Sign)
	case .Name_Too_Long:    return zip.error_text(.Name_Too_Long)
	case .Sparse:           return "a file in it has holes, which is not known here"
	case .Records_Too_Long: return "it says too much about a file"
	case .Unknown_Records:  return "it says something about all files that is not known here"
	}
	return ""
}

// Returns the next piece of the decompressed archive, which has to stay valid until the next call. An empty one means the end.
Read :: proc "contextless" (user_ptr: rawptr) -> []u8

Kind :: enum u8 {
	File,
	Folder,
	Link, // a hard or symbolic link
	Other, // a device, or an unknown type
}

Entry :: struct {
	name:     string, // without a slash at the end. Valid until the next call of entry_next
	size:     u64, // 0 for anything but a file
	modified: i64, // Unix time, or 0 if unknown
	kind:     Kind,
}

Reader :: struct {
	error:    Error, // the first error found
	about:    string, // the name of the last entry, for the message
	read:     Read,
	user_ptr: rawptr,
	piece:    []u8, // the rest of the current piece
	left:     u64, // bytes left of the entry's data
	pad:      u64, // bytes of padding after it, up to a multiple of BLOCK
	entries:  int, // headers read so far
	ended:    bool,
	name:     [ipc.PATH_BYTES_MOST + 2]u8, // two more than allowed: for a slash at the end, and to notice longer names
	records:  [RECORDS_BYTES]u8,
}

// The header of POSIX.1-2017, pax, "ustar Interchange Format". Numbers are octal digits.
Header :: struct #packed {
	name:     [100]u8,
	mode:     [8]u8,
	uid:      [8]u8,
	gid:      [8]u8,
	size:     [12]u8,
	mtime:    [12]u8,
	sum:      [8]u8,
	type:     u8,
	link:     [100]u8,
	magic:    [6]u8,
	version:  [2]u8,
	user:     [32]u8,
	group:    [32]u8,
	major:    [8]u8,
	minor:    [8]u8,
	prefix:   [155]u8,
	_:        [12]u8,
}
#assert(size_of(Header) == BLOCK && offset_of(Header, magic) == 257 && offset_of(Header, prefix) == 345)

read_begin :: proc "contextless" (r: ^Reader, read: Read, user_ptr: rawptr = nil) {
	r.error, r.about, r.read, r.user_ptr, r.piece = .None, "", read, user_ptr, nil
	r.left, r.pad, r.entries, r.ended = 0, 0, 0, false
}

// Returns the next entry, and skips any data left of the one before. Not ok at the end or after an error: check `r.error`
// then. At the end it also reads the rest of the stream, so that a decompressor gets to verify its checksum.
entry_next :: proc "contextless" (r: ^Reader) -> (e: Entry, ok: bool) {
	// From the extended headers before the entry, these override its own fields
	path: string
	size, modified: Maybe(u64)
	for r.error == .None && !r.ended {
		for r.left > 0 && r.error == .None {
			data_next(r)
		}
		skip(r, r.pad)
		r.pad = 0
		h: Header
		if !take(r, (^[BLOCK]u8)(&h)[:]) {
			return
		}
		if is_zero(&h) { // the standard requires two zero blocks at the end, but some programs write only one
			r.ended = true
			for len(r.piece) > 0 || more(r) {
				r.piece = nil
			}
			return
		}
		about := number_read(h.size[:])
		if !sum_fits(&h) || about == nil {
			note(r, .Not_Tar if r.entries == 0 else .Damaged)
			return
		}
		r.entries += 1
		is_posix := string(h.magic[:]) == "ustar\x00"
		r.left = about.?
		r.pad = (BLOCK - r.left % BLOCK) % BLOCK
		switch h.type {
		case 'x', 'g': // "pax Extended Header"
			records := all_read(r) or_return
			for len(records) > 0 {
				key, value, whole := record_next(&records)
				if !whole {
					note(r, .Damaged)
					return
				}
				is_ours := true
				switch key {
				case "path":
					path = name_keep(r, value)
				case "size":
					n, good := digits_read(value)
					if !good {
						note(r, .Damaged)
						return
					}
					size = n
				case "mtime":
					n, _ := digits_read(value[:find(value, '.')]) // drops the fraction. Negative times fail, and become 0
					modified = n
				case:
					is_ours = false
					if h.type == 'x' && (has_prefix(key, "GNU.sparse.") || key == "SUN.holesdata") {
						r.about = path
						note(r, .Sparse)
						return
					}
				}
				if is_ours && h.type == 'g' { // a global header applies to all files that follow
					note(r, .Unknown_Records)
					return
				}
			}
			continue
		case 'L': // GNU: the name of the next entry
			text := all_read(r) or_return
			path = name_keep(r, string(text[:find(string(text), 0)]))
			continue
		case 'K': // GNU: the target of the next entry, a link
			all_read(r) or_return
			continue
		case 'S':
			r.about = name_keep(r, string(h.name[:find(string(h.name[:]), 0)]))
			note(r, .Sparse)
			return
		}

		if path == "" {
			name, prefix := string(h.name[:find(string(h.name[:]), 0)]), string(h.prefix[:find(string(h.prefix[:]), 0)])
			if is_posix && prefix != "" {
				count := copy(r.name[:], prefix)
				r.name[count] = '/'
				count += 1
				count += copy(r.name[count:], name)
				path = string(r.name[:count])
			} else {
				path = name_keep(r, name)
			}
		}
		e.kind = .Other
		switch h.type {
		case '0', 0, '7': e.kind = .File
		case '1', '2':    e.kind = .Link
		case '5':         e.kind = .Folder
		}
		// Formats older than ustar mark a folder only by the slash at the end.
		slashed := len(path) > 0 && path[len(path) - 1] == '/'
		if e.kind == .File && slashed {
			e.kind = .Folder
		}
		for len(path) > 1 && path[len(path) - 1] == '/' {
			path = path[:len(path) - 1]
		}
		for has_prefix(path, "./") { // as from `tar c .`
			path = path[2:]
			for has_prefix(path, "/") {
				path = path[1:]
			}
		}
		if n, told := size.?; told && e.kind == .File {
			r.left = n
			r.pad = (BLOCK - r.left % BLOCK) % BLOCK
		}
		if e.kind == .Link && h.type == '2' || e.kind == .Folder { // these cannot have data
			if r.left != 0 {
				note(r, .Damaged)
				return
			}
		}
		if (path == "." || path == "") && e.kind == .Folder { // the root folder itself, as from `tar c .`: skip it
			path, size, modified = "", nil, nil
			continue
		}
		r.about = path
		#partial switch zip.name_check(path) {
		case .None:
		case .Name_Sign:     note(r, .Name_Sign)
		case .Name_Too_Long: note(r, .Name_Too_Long)
		case:                note(r, .Name_Leads_Out)
		}
		if len(path) > ipc.PATH_BYTES_MOST {
			note(r, .Name_Too_Long)
		}
		if r.error != .None {
			return
		}
		e.name = path
		e.size = r.left if e.kind == .File else 0
		seconds := modified.? or_else (number_read(h.mtime[:]).? or_else 0)
		e.modified = i64(seconds) if seconds < 1 << 40 else 0
		return e, true
	}
	return
}

// Returns the next part of the entry's data, valid until the next call. Not ok at its end or after an error.
data_next :: proc "contextless" (r: ^Reader) -> (part: []u8, ok: bool) {
	if r.error != .None || r.left == 0 {
		return
	}
	if len(r.piece) == 0 && !more(r) {
		note(r, .Cut_Off)
		return
	}
	part = r.piece[:min(u64(len(r.piece)), r.left)]
	r.piece = r.piece[len(part):]
	r.left -= u64(len(part))
	return part, true
}

@(private)
note :: proc "contextless" (r: ^Reader, error: Error) {
	if r.error == .None {
		r.error = error
	}
}

@(private)
more :: proc "contextless" (r: ^Reader) -> bool {
	r.piece = r.read(r.user_ptr)
	return len(r.piece) > 0
}

@(private)
take :: proc "contextless" (r: ^Reader, into: []u8) -> bool {
	for got := 0; got < len(into); {
		if len(r.piece) == 0 && !more(r) {
			note(r, .Not_Tar if r.entries == 0 else .Cut_Off)
			return false
		}
		n := copy(into[got:], r.piece)
		r.piece = r.piece[n:]
		got += n
	}
	return true
}

@(private)
skip :: proc "contextless" (r: ^Reader, count: u64) {
	left := count
	for left > 0 && r.error == .None {
		if len(r.piece) == 0 && !more(r) {
			note(r, .Cut_Off)
			return
		}
		n := min(left, u64(len(r.piece)))
		r.piece = r.piece[n:]
		left -= n
	}
}

// Reads all data of an extended header into `records`.
@(private)
all_read :: proc "contextless" (r: ^Reader) -> (data: []u8, ok: bool) {
	if r.left > RECORDS_BYTES {
		note(r, .Records_Too_Long)
		return
	}
	data = r.records[:r.left]
	r.left = 0
	return data, take(r, data)
}

// Copies a name to `r.name`, where it outlives the current piece. One that is too long is cut, but remains longer than allowed.
@(private)
name_keep :: proc "contextless" (r: ^Reader, name: string) -> string {
	return string(r.name[:copy(r.name[:], name)])
}

// Splits off the first record of a pax header: "%d %s=%s\n" with the length of the whole record, a key and a value
@(private)
record_next :: proc "contextless" (records: ^[]u8) -> (key, value: string, ok: bool) {
	text := string(records^)
	space := find(text[:min(len(text), 8)], ' ')
	count := digits_read(text[:space]) or_return
	if count > u64(len(text)) || int(count) < space + 3 || text[count - 1] != '\n' {
		return
	}
	records^ = records[count:]
	text = text[space + 1:count - 1]
	at := find(text, '=')
	if at == len(text) {
		return
	}
	return text[:at], text[at + 1:], true
}

@(private)
sum_fits :: proc "contextless" (h: ^Header) -> bool {
	told, ok := number_read(h.sum[:]).?
	sum, signed := header_sum(h)
	return ok && (told == u64(sum) || told == u64(signed)) // some old programs summed signed bytes
}

// The sum of all bytes of the header, with the checksum field itself counted as spaces
@(private)
header_sum :: proc "contextless" (h: ^Header) -> (sum: u32, signed: i32) {
	for byte, i in (^[BLOCK]u8)(h) {
		b := byte
		if i >= int(offset_of(Header, sum)) && i < int(offset_of(Header, type)) {
			b = ' '
		}
		sum += u32(b)
		signed += i32(i8(b))
	}
	return
}

// Reads a number of a header: octal digits, or GNU tar's big-endian binary format, which has the highest bit set. nil if it
// is invalid or negative.
@(private)
number_read :: proc "contextless" (field: []u8) -> Maybe(u64) {
	value := u64(0)
	if field[0] & 0x80 != 0 {
		if field[0] != 0x80 {
			return nil
		}
		for b in field[1:] {
			if value >> 55 != 0 {
				return nil
			}
			value = value << 8 | u64(b)
		}
		return value
	}
	at := 0
	for at < len(field) && field[at] == ' ' {
		at += 1
	}
	for ; at < len(field) && field[at] != ' ' && field[at] != 0; at += 1 {
		if field[at] < '0' || field[at] > '7' {
			return nil
		}
		value = value << 3 | u64(field[at] - '0')
	}
	return value
}

@(private)
digits_read :: proc "contextless" (text: string) -> (value: u64, ok: bool) {
	for c in transmute([]u8)text {
		if c < '0' || c > '9' || value > max(u64) / 100 {
			return 0, false
		}
		value = value * 10 + u64(c - '0')
	}
	return value, text != ""
}

@(private)
is_zero :: proc "contextless" (h: ^Header) -> bool {
	for byte in (^[BLOCK]u8)(h) {
		if byte != 0 {
			return false
		}
	}
	return true
}

// The index of the first such byte, or the length of the text, so that text[:find(...)] always works
@(private)
find :: proc "contextless" (text: string, byte: u8) -> int {
	for i in 0 ..< len(text) {
		if text[i] == byte {
			return i
		}
	}
	return len(text)
}

@(private)
has_prefix :: proc "contextless" (text, prefix: string) -> bool {
	return len(text) >= len(prefix) && text[:len(prefix)] == prefix
}
