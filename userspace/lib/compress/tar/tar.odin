#+vet !unused-procedures
/*
Reads and writes tar archives: ustar and pax of POSIX.1-2017, and the long names of GNU tar. It is one stream from the
front to the back, unpacked by whoever calls. An archive comes from anywhere, so no name is handed out unchecked.
https://pubs.opengroup.org/onlinepubs/9699919799/utilities/pax.html#tag_20_92_13_06. Services 7.15

	tar.read_begin(&g_reader, next)
	for entry in tar.entry_next(&g_reader) {
		for part in tar.data_next(&g_reader) {} // or not
	}
	if g_reader.error != .None {} // and then it breaks off, or worse
*/
package tar

import "lib:compress/zip"
import "lib:ipc"

BLOCK         :: 512
RECORDS_BYTES :: 64 << 10 // our choice: of what stands in front of an entry to say more about it

Error :: enum u8 {
	None,
	Not_Tar,
	Cut_Off,
	Damaged, // a header has a wrong sum or no sense
	Name_Leads_Out,
	Name_Sign,
	Name_Too_Long,
	Sparse, // files with holes, which say their size elsewhere
	Records_Too_Long,
	Unknown_Records,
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

// Gives the next piece of the archive, unpacked, which is valid until the next call. An empty one is the end.
Read :: proc "contextless" (user_ptr: rawptr) -> []u8

Kind :: enum u8 {
	File,
	Folder,
	Link, // to another name, in the archive or anywhere
	Other, // devices and what we do not know
}

Entry :: struct {
	name:     string, // without a slash at the end. It is valid until the next entry
	size:     u64, // of a file
	modified: i64, // seconds since 1970, or 0
	kind:     Kind,
}

Reader :: struct {
	error:    Error, // the first thing found wrong; it ends all loops
	about:    string, // the name of what it is about, if there is one
	read:     Read,
	user_ptr: rawptr,
	piece:    []u8, // what has not been looked at yet
	left:     u64, // of the data of the entry
	pad:      u64, // behind it
	entries:  int,
	ended:    bool,
	name:     [ipc.PATH_BYTES_MOST + 2]u8, // and room for a slash and to see that it is too long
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

// The next entry, whatever is left of the one before. False at the end, or if something is wrong: look at `r.error` then.
// All has been read then, so whoever unpacks the archive knows whether that was whole.
entry_next :: proc "contextless" (r: ^Reader) -> (e: Entry, ok: bool) {
	path: string // from what stands in front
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
		if is_zero(&h) { // two of them are the end, but some write only one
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
					n, _ := digits_read(value[:find(value, '.')]) // before 1970 there is nothing that we could keep
					modified = n
				case:
					is_ours = false
					if h.type == 'x' && (has_prefix(key, "GNU.sparse.") || key == "SUN.holesdata") {
						r.about = path
						note(r, .Sparse)
						return
					}
				}
				if is_ours && h.type == 'g' { // it would be for all files that follow
					note(r, .Unknown_Records)
					return
				}
			}
			continue
		case 'L': // GNU: the name of the next one
			text := all_read(r) or_return
			path = name_keep(r, string(text[:find(string(text), 0)]))
			continue
		case 'K': // the same for where a link leads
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
		// Before POSIX a folder was only known by its slash.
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
		if e.kind == .Link && h.type == '2' || e.kind == .Folder { // they have no data, whatever they say
			if r.left != 0 {
				note(r, .Damaged)
				return
			}
		}
		if (path == "." || path == "") && e.kind == .Folder { // where all of it goes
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

// The next part of what is in the entry, valid until the next call. False at its end.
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

// All of an entry that says something about the next one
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

// Keeps it while more is read. One that is too long stays so.
@(private)
name_keep :: proc "contextless" (r: ^Reader, name: string) -> string {
	return string(r.name[:copy(r.name[:], name)])
}

// "%d %s=%s\n" with the length of all of that in front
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
	return ok && (told == u64(sum) || told == u64(signed)) // old programs took the bytes for signed ones
}

// The bytes, with those of the sum itself as spaces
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

// Octal digits between spaces and zeros, or, from GNU tar, the number itself with the highest bit set. Not one that is
// less than 0.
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

// Where it is first, or the length.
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
