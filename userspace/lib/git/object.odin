#+vet !unused-procedures
package git

import "lib:compress/inflate"
import "lib:crypto/hash"
import "lib:strconv"
import "lib:strings"

// Objects: each is a commit, a tree, a blob or a tag, and its name is the hash of what it is and has.

Kind :: enum u8 { // as numbers in a pack
	None,
	Commit,
	Tree,
	Blob,
	Tag,
}

@(rodata)
kind_names := [Kind]string {
	.None   = "",
	.Commit = "commit",
	.Tree   = "tree",
	.Blob   = "blob",
	.Tag    = "tag",
}

@(private)
kind_find :: proc "contextless" (name: string) -> Kind {
	for other, k in kind_names {
		if k != .None && other == name {
			return k
		}
	}
	return .None
}

// An object as a whole. Its bytes stay until the next call that reads one.
object_read :: proc "contextless" (s: ^Store, id: Id) -> (kind: Kind, data: []u8, error: Error) {
	name := id
	first := s.pack_last
	in_pack := false
	for i in -1 ..< s.pack_count {
		number := first if i < 0 else i
		if number >= s.pack_count || i == first {
			continue
		}
		offset, found := pack_find(s, number, &name) or_return
		if found {
			s.pack_last, in_pack = number, true
			kind, data = pack_read(s, number, offset) or_return
			break
		}
	}
	if !in_pack {
		kind, data = loose_read(s, id) or_return
	}
	return kind, data, .None if object_hash(kind, data) == id else .Damaged
}

// The same for one that has to be of a kind.
object_expect :: proc "contextless" (s: ^Store, id: Id, wanted: Kind) -> (data: []u8, error: Error) {
	kind: Kind
	kind, data = object_read(s, id) or_return
	return data, .None if kind == wanted else .Wrong_Kind
}

// The first bytes of what an object is hashed from. gitformat-loose(5)
header_write :: proc "contextless" (buffer: ^[32]u8, kind: Kind, size: u64) -> []u8 {
	digits: [20]u8
	n := copy(buffer[:], kind_names[kind])
	buffer[n] = ' '
	n += 1
	n += copy(buffer[n:], strconv.format_u64(&digits, size))
	buffer[n] = 0
	return buffer[:n + 1]
}

object_hash :: proc "contextless" (kind: Kind, data: []u8) -> Id {
	buffer: [32]u8
	h: hash.Sha1
	hash.sha1_begin(&h)
	hash.sha1_add(&h, header_write(&buffer, kind, u64(len(data))))
	hash.sha1_add(&h, data)
	return hash.sha1_end(&h)
}

// -- Files of their own --

@(private)
loose_path :: proc "contextless" (id: Id, path: ^[80]u8) -> int {
	digits: [ID_DIGITS]u8
	id_write(id, &digits)
	n := copy(path[:], DIR + "/objects/")
	n += copy(path[n:], digits[:2])
	path[n] = '/'
	return n + 1 + copy(path[n + 1:], digits[2:])
}

@(private)
loose_read :: proc "contextless" (s: ^Store, id: Id) -> (kind: Kind, data: []u8, error: Error) {
	f := &s.inflater
	f.store, f.at, f.error = s, 0, .None
	f.path_count = loose_path(id, &f.path)
	inflate.decode_begin(&f.decoder, .Zlib, nil, OBJECT_BYTES_MOST + 32, loose_more, f)
	rest, _ := inflate.decode_next(&f.decoder)
	if f.error != .None {
		return .None, nil, f.error
	}
	header := to_first(string(rest[:min(len(rest), 32)]), 0)
	name := to_first(header, ' ')
	kind = kind_find(name)
	size, ok := strconv.parse_u64(header[min(len(name) + 1, len(header)):])
	if kind == .None || !ok || len(header) == min(len(rest), 32) {
		return .None, nil, .Damaged
	}
	data = room_fit(s, 0, size) or_return
	count := 0
	rest = rest[len(header) + 1:]
	for {
		if len(rest) > len(data) - count {
			return .None, nil, .Damaged
		}
		count += copy(data[count:], rest)
		rest = inflate.decode_next(&f.decoder) or_break
	}
	inflate_check(s, size + u64(len(name) + 1 + digits_count(size) + 1)) or_return
	return
}

@(private)
digits_count :: proc "contextless" (value: u64) -> int {
	digits: [20]u8
	return len(strconv.format_u64(&digits, value))
}

@(private)
loose_more :: proc "contextless" (user_ptr: rawptr) -> []u8 {
	f := (^Inflater)(user_ptr)
	count, error := f.store.host.load(string(f.path[:f.path_count]), f.at, f.input[:])
	if error != .None {
		f.error = error
		return nil
	}
	f.at += u64(count)
	return f.input[:count]
}

// -- Commits and tags --

Commit :: struct {
	tree:         Id,
	parents:      string, // PARENT_BYTES for each
	parent_count: int,
	author:       Person,
	committer:    Person,
	message:      string,
}

Person :: struct {
	name:       string, // with the address behind it, in < and >
	time:       i64, // seconds since 1970 in UTC
	offset_min: int, // of the clock there
}

@(private)
PARENT_BYTES :: len("parent ") + ID_DIGITS + 1

// Points into the bytes of the object.
commit_read :: proc "contextless" (data: []u8) -> (c: Commit, error: Error) {
	rest := string(data)
	line, _ := line_next(&rest)
	ok: bool
	if c.tree, ok = id_after(line, "tree "); !ok {
		return c, .Damaged
	}
	c.parents = rest
	for begins(rest, "parent ") {
		if len(rest) < PARENT_BYTES || rest[PARENT_BYTES - 1] != '\n' {
			return c, .Damaged
		}
		line, _ = line_next(&rest)
		if _, ok = id_after(line, "parent "); !ok {
			return c, .Damaged
		}
		c.parent_count += 1
	}
	for {
		line = line_next(&rest) or_break
		switch {
		case line == "":
			c.message = rest
			return
		case begins(line, "author "):    c.author = person_read(line[7:])
		case begins(line, "committer "): c.committer = person_read(line[10:])
		}
	}
	return
}

@(private)
id_after :: proc "contextless" (line, start: string) -> (id: Id, ok: bool) {
	if !begins(line, start) || len(line) != len(start) + ID_DIGITS {
		return
	}
	return id_read(line[len(start):])
}

commit_parent :: proc "contextless" (c: ^Commit, number: int) -> Id {
	id, _ := id_read(c.parents[number * PARENT_BYTES + len("parent "):])
	return id
}

// "Name <address> seconds +hhmm". Without an address it is all name.
person_read :: proc "contextless" (text: string) -> (p: Person) {
	p.name = text
	end := len(text)
	for end > 0 && text[end - 1] != '>' {
		end -= 1
	}
	if end == 0 {
		return
	}
	p.name = text[:end]
	rest := strings.trim_controls(text[end:])
	digits := to_first(rest, ' ')
	zone := strings.trim_controls(rest[len(digits):])
	is_before := begins(digits, "-")
	seconds, ok := strconv.parse_u64(digits[1 if is_before else 0:])
	if !ok || seconds > 1 << 37 { // some 4000 years
		return
	}
	p.time = -i64(seconds) if is_before else i64(seconds)
	if len(zone) == 5 && (zone[0] == '+' || zone[0] == '-') {
		if value, fine := strconv.parse_u64(zone[1:]); fine && value % 100 < 60 && value < 2400 {
			p.offset_min = int(value / 100 * 60 + value % 100)
			p.offset_min *= -1 if zone[0] == '-' else 1
		}
	}
	return
}

Tag :: struct {
	object:  Id,
	kind:    Kind, // of that
	name:    string,
	tagger:  Person,
	message: string,
}

tag_read :: proc "contextless" (data: []u8) -> (t: Tag, error: Error) {
	rest := string(data)
	line, _ := line_next(&rest)
	ok: bool
	if t.object, ok = id_after(line, "object "); !ok {
		return t, .Damaged
	}
	for {
		line = line_next(&rest) or_break
		if line == "" {
			t.message = rest
			break
		}
		switch {
		case begins(line, "type "):   t.kind = kind_find(line[5:])
		case begins(line, "tag "):    t.name = line[4:]
		case begins(line, "tagger "): t.tagger = person_read(line[7:])
		}
	}
	return t, .None if t.kind != .None else .Damaged
}

// What a tag stands for, also through tags of tags, and with `wanted` .Tree the tree of a commit. With .None it is
// whatever comes behind the tags.
peel :: proc "contextless" (s: ^Store, from: Id, wanted: Kind) -> (id: Id, kind: Kind, error: Error) {
	id = from
	for _ in 0 ..< 16 { // our choice
		data: []u8
		kind, data = object_read(s, id) or_return
		switch {
		case kind == wanted:
			return
		case kind == .Tag:
			t := tag_read(data) or_return
			id = t.object
		case kind == .Commit && wanted == .Tree:
			c := commit_read(data) or_return
			id = c.tree
		case:
			return id, kind, .None if wanted == .None else .Wrong_Kind
		}
	}
	return id, kind, .Too_Deep
}

// -- Trees --

MODE_FOLDER :: 0o040000
MODE_LINK   :: 0o120000
MODE_MODULE :: 0o160000 // a commit of another repository
MODE_RUN    :: 0o100755
MODE_FILE   :: 0o100644

Item :: struct {
	name: string,
	mode: u32, // 0: there is none
	id:   Id,
}

// Takes the next one off a tree: its mode in octal, a space, the name, a zero and the hash.
item_next :: proc "contextless" (rest: ^[]u8) -> (i: Item, error: Error) {
	if len(rest) == 0 {
		return
	}
	text := string(rest^)
	mode := to_first(text[:min(8, len(text))], ' ')
	for c in transmute([]u8)mode {
		if c < '0' || c > '7' {
			return {}, .Damaged
		}
		i.mode = i.mode << 3 | u32(c - '0')
	}
	if i.mode == 0 || len(mode) > 6 {
		return {}, .Damaged
	}
	name := to_first(text[min(len(mode) + 1, len(text)):], 0)
	end := len(mode) + 1 + len(name) + 1
	if end + ID_BYTES > len(text) || !is_path(name) || to_first(name, '/') != name {
		return {}, .Damaged
	}
	i.name = name
	copy(i.id[:], rest[end:])
	rest^ = rest[end + ID_BYTES:]
	return
}

// What a tree has at a path: that tree itself if it is empty, and mode 0 if there is nothing.
tree_find :: proc "contextless" (s: ^Store, tree: Id, path: string) -> (item: Item, error: Error) {
	item = {mode = MODE_FOLDER, id = tree}
	rest := path
	for rest != "" {
		if item.mode != MODE_FOLDER {
			return {}, .None
		}
		name := to_first(rest, '/')
		rest = rest[min(len(name) + 1, len(rest)):]
		data := object_expect(s, item.id, .Tree) or_return
		for {
			item = item_next(&data) or_return
			if item.mode == 0 {
				return
			}
			if item.name == name {
				break
			}
		}
	}
	item.name = ""
	return
}
