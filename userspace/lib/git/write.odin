#+vet !unused-procedures
package git

import "lib:checksum"
import "lib:compress/inflate"
import "lib:crypto/hash"
import "lib:dsa"

/*
Writing, so that a power cut at any point leaves a repository that every git takes. Each file comes as a whole or not at
all, so only the order counts: objects first, as nobody minds one that nothing names, then what names them. No lock file
of ours can stay behind, as whoever changes the index holds its name while it looks whether it is still what was read.
gitrepository-layout(5)
*/

@(private)
Packing :: struct {
	encoder: inflate.Encoder,
	store:   ^Store,
	sum:     u32, // Adler-32. RFC 1950, 2.2
	error:   Error,
}

// A small file as a whole.
file_write :: proc "contextless" (s: ^Store, path, text: string) -> Error {
	s.writer.begin(path) or_return
	return file_end(s, s.writer.put(transmute([]u8)text))
}

@(private)
file_end :: proc "contextless" (s: ^Store, error: Error) -> Error {
	if error != .None {
		s.writer.forget()
		return error
	}
	return s.writer.keep()
}

// -- A new repository --

CONFIG_NEW :: "[core]\n\trepositoryformatversion = 0\n\tfilemode = false\n\tbare = false\n\tsymlinks = false\n\tignorecase = true\n" // as our volumes are

// Makes a repository with the branch main and nothing in it. HEAD comes last, as without it this is none. So whatever was
// cut short is finished by doing it again, and nothing that is there is written over.
init :: proc "contextless" (s: ^Store) -> (made: bool, error: Error) {
	found, wrong := s.host.find(DIR)
	if wrong != .None && wrong != .Missing {
		return false, wrong
	}
	if wrong == .None && !found.is_folder {
		return false, .Elsewhere
	}
	if _, wrong = s.host.find(DIR + "/HEAD"); wrong != .Missing {
		return false, wrong
	}
	for folder in ([?]string{"", "/objects", "/objects/info", "/objects/pack", "/refs", "/refs/heads", "/refs/tags"}) {
		path: [32]u8
		n := copy(path[:], DIR)
		n += copy(path[n:], folder)
		s.writer.folder(string(path[:n])) or_return
	}
	if _, wrong = s.host.find(DIR + "/config"); wrong == .Missing {
		file_write(s, DIR + "/config", CONFIG_NEW) or_return
	} else if wrong != .None {
		return false, wrong
	}
	return true, file_write(s, DIR + "/HEAD", "ref: refs/heads/main\n")
}

// -- Objects --

// Writes an object, unless it is there. `data` must not be what object_read has returned.
object_write :: proc "contextless" (s: ^Store, kind: Kind, data: []u8) -> (id: Id, error: Error) {
	id = object_hash(kind, data)
	if object_begin(s, id, kind, u64(len(data))) or_return {
		return
	}
	object_put(s, data)
	return id, object_end(s)
}

// Begins the file of an object, for object_put and object_end, unless there is one already that is right.
@(private)
object_begin :: proc "contextless" (s: ^Store, id: Id, kind: Kind, size: u64) -> (is_there: bool, error: Error) {
	if size > OBJECT_BYTES_MOST {
		return false, .Too_Large
	}
	name := id
	for i in 0 ..< s.pack_count {
		if _, found := pack_find(s, i, &name) or_return; found {
			return true, .None
		}
	}
	path: [80]u8
	count := loose_path(id, &path)
	if _, wrong := s.host.find(string(path[:count])); wrong == .None {
		if _, _, wrong = object_read(s, id); wrong == .None {
			return true, .None
		}
	} else if wrong != .Missing {
		return false, wrong
	}
	if s.packing == nil {
		s.packing = (^Packing)(raw_data(take(s, size_of(Packing)) or_return))
	}
	s.writer.folder(string(path[:len(DIR) + len("/objects/") + 2])) or_return
	s.writer.begin(string(path[:count])) or_return
	p := s.packing
	p.store, p.sum = s, 1
	p.error = s.writer.put({0x78, 0x01}) // RFC 1950, 2.2: DEFLATE with a window of 32 KiB
	inflate.encode_begin(&p.encoder, packed_put, p)
	header: [32]u8
	object_put(s, header_write(&header, kind, size))
	return

	packed_put :: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		p := (^Packing)(user_ptr)
		if p.error == .None {
			p.error = p.store.writer.put(bytes)
		}
		return p.error == .None
	}
}

@(private)
object_put :: proc "contextless" (s: ^Store, data: []u8) {
	s.packing.sum = checksum.adler32(data, s.packing.sum)
	inflate.encode_put(&s.packing.encoder, data)
}

@(private)
object_end :: proc "contextless" (s: ^Store) -> Error {
	p := s.packing
	inflate.encode_end(&p.encoder)
	if p.error == .None {
		p.error = s.writer.put({u8(p.sum >> 24), u8(p.sum >> 16), u8(p.sum >> 8), u8(p.sum)})
	}
	return file_end(s, p.error)
}

// Writes a working file as an object, if it still is what it was when it was hashed.
@(private)
blob_write :: proc "contextless" (s: ^Store, path: string, id: Id, size: u64, cut: bool, buffer: []u8) -> Error {
	if object_begin(s, id, .Blob, size) or_return {
		return .None
	}
	header: [32]u8
	h: hash.Sha1
	hash.sha1_begin(&h)
	hash.sha1_add(&h, header_write(&header, .Blob, size))
	f := Work_File{path = path, cut = cut}
	for !f.is_over {
		bytes, error := work_next(s, &f, buffer)
		if error != .None {
			s.writer.forget()
			return error
		}
		hash.sha1_add(&h, bytes)
		object_put(s, bytes)
	}
	if hash.sha1_end(&h) != id {
		s.writer.forget()
		return .Moved
	}
	return object_end(s)
}

// -- The index --

INDEX_LOCK :: DIR + "/index.lock" // of another git

/*
Writes the index anew: what it had, without those that are `dropped`, and with what is `added`, which this sorts. An
entry that is added takes the place of all with its path, and of what cannot be beside it, as a file and a folder with one
name cannot. `began` is when whoever calls this began to look at the working files.
gitformat-index(5), and "Use of index and Racy Git problem" in the technical notes of git: a file that was written in the second in which the index was could
change once more and look the same, so it gets the size 0, and whoever reads it looks into the file.
*/
index_write :: proc "contextless" (s: ^Store, x: ^Index, dropped: []bool, added: []Index_Entry, began: i64) -> Error {
	dsa.sort(added, proc "contextless" (a, b: ^Index_Entry) -> bool {
		return compare_bytes(a.path, b.path) < 0
	})
	for a, i in added {
		if i > 0 && added[i - 1].path == a.path {
			return .Damaged
		}
		for end in 1 ..= len(a.path) {
			if end == len(a.path) || a.path[end] == '/' { // the same path, and files where it needs folders
				for at := index_from(x, a.path[:end]); at < len(x.entries) && x.entries[at].path == a.path[:end]; at += 1 {
					dropped[at] = true
				}
			}
		}
		for at := index_below(x, a.path); at < len(x.entries) && is_in(x.entries[at].path, a.path); at += 1 {
			dropped[at] = true
		}
	}
	count, version := len(added), u32(2)
	for e, i in x.entries {
		if !dropped[i] {
			count += 1
			version = 3 if raw_more(e.raw) != 0 else version
		}
	}

	if _, wrong := s.host.find(INDEX_LOCK); wrong != .Missing {
		return .Locked if wrong == .None else wrong
	}
	path :: DIR + "/index"
	s.writer.begin(path) or_return
	w := Index_Writer{store = s, oldest = min(began, x.modified) if x.bytes != nil else began}
	w.buffer, w.error = take(s, CHUNK_BYTES)
	if w.error == .None {
		w.error = index_same(s, x, w.buffer) // nobody can write it now
	}
	hash.sha1_begin(&w.sum)
	index_put(&w, {'D', 'I', 'R', 'C', 0, 0, 0, u8(version), u8(count >> 24), u8(count >> 16), u8(count >> 8), u8(count)})
	i, j := 0, 0
	for i < len(x.entries) || j < len(added) {
		switch {
		case i < len(x.entries) && dropped[i]:
			i += 1
		case j == len(added) || (i < len(x.entries) && compare_bytes(x.entries[i].path, added[j].path) < 0):
			entry_put(&w, &x.entries[i])
			i += 1
		case:
			entry_put(&w, &added[j])
			j += 1
		}
	}
	index_send(&w)
	if w.error == .None {
		sum := hash.sha1_end(&w.sum)
		w.error = s.writer.put(sum[:])
	}
	file_give(s, w.buffer)
	return file_end(s, w.error)

	is_in :: proc "contextless" (path, folder: string) -> bool {
		return len(path) > len(folder) && path[len(folder)] == '/' && path[:len(folder)] == folder
	}
}

// The first entry that is not before a path.
@(private)
index_from :: proc "contextless" (x: ^Index, path: string) -> int {
	low, high := 0, len(x.entries)
	for low < high {
		middle := (low + high) / 2
		if compare_bytes(x.entries[middle].path, path) < 0 {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return low
}

// Whether the file still has what was read.
@(private)
index_same :: proc "contextless" (s: ^Store, x: ^Index, buffer: []u8) -> Error {
	found, wrong := s.host.find(DIR + "/index")
	if wrong == .Missing {
		return .None if x.bytes == nil else .Moved
	}
	if wrong != .None {
		return wrong
	}
	if found.size != u64(len(x.bytes)) {
		return .Moved
	}
	for at := 0; at < len(x.bytes); {
		count := s.host.load(DIR + "/index", u64(at), buffer) or_return
		if count == 0 || count > len(x.bytes) - at || string(buffer[:count]) != string(x.bytes[at:][:count]) {
			return .Moved
		}
		at += count
	}
	return .None
}

@(private)
Index_Writer :: struct {
	store:  ^Store,
	buffer: []u8,
	count:  int,
	sum:    hash.Sha1,
	error:  Error,
	oldest: i64, // what changed then or later cannot be told by its time
}

// The second half of the flags, for those that have one
@(private)
raw_more :: proc "contextless" (raw: [^]u8) -> u16 {
	return u16(raw[62]) << 8 | u16(raw[63]) if raw != nil && raw[60] & 0x40 != 0 else 0
}

@(private)
entry_put :: proc "contextless" (w: ^Index_Writer, e: ^Index_Entry) {
	head: [ENTRY_BYTES + 2]u8
	put_u32 :: proc "contextless" (b: []u8, v: u32) {
		b[0], b[1], b[2], b[3] = u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v)
	}
	size := e.size
	if i64(e.modified) >= w.oldest {
		size = 0
	}
	if e.raw != nil {
		copy(head[:40], e.raw[:40])
	} else {
		put_u32(head[8:], e.modified)
		put_u32(head[24:], e.mode)
	}
	put_u32(head[36:], size)
	copy(head[40:], e.id[:])
	more := raw_more(e.raw)
	flags := u16(min(len(e.path), 0xFFF)) | u16(e.stage) << 12
	if e.raw != nil {
		flags |= u16(e.raw[60] & 0x80) << 8
	}
	count := ENTRY_BYTES
	if more != 0 {
		flags |= 0x4000
		head[62], head[63] = u8(more >> 8), u8(more)
		count += 2
	}
	head[60], head[61] = u8(flags >> 8), u8(flags)
	index_put(w, head[:count])
	index_put(w, transmute([]u8)e.path)
	zeros: [8]u8
	index_put(w, zeros[:8 - (count + len(e.path)) % 8])
}

@(private)
index_put :: proc "contextless" (w: ^Index_Writer, bytes: []u8) {
	for rest := bytes; len(rest) > 0 && w.error == .None; {
		n := copy(w.buffer[w.count:], rest)
		w.count += n
		rest = rest[n:]
		if w.count == len(w.buffer) {
			index_send(w)
		}
	}
}

@(private)
index_send :: proc "contextless" (w: ^Index_Writer) {
	hash.sha1_add(&w.sum, w.buffer[:w.count])
	if w.error == .None {
		w.error = w.store.writer.put(w.buffer[:w.count])
	}
	w.count = 0
}
