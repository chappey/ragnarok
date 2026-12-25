#+vet !unused-procedures
/*
Reads files of office programs, Office Open XML by ECMA-376, 5th edition. Part 2 of it has the package: a ZIP archive in
which each part can have another beside it that names the parts it needs (6.5). xlsx.odin has the workbooks, and docx.odin the
texts.

The files are from strangers. Nothing outside of the archive is ever looked for, macros and embedded objects are only
counted, and all sizes are bounded for the whole file. No system calls: memory and bytes come from the caller.
*/
package lib_office

import "lib:dsa"
import "lib:fmt"
import "lib:parts"
import "lib:xml"
import "lib:zip"

// Our choices
LIST_BYTES    :: 1 << 20 // the names of the parts
NAMING_BYTES  :: 1 << 20 // one part that names others
LOADED_BYTES  :: 6 << 20 // any other that is loaded as a whole
WINDOW_BYTES  :: 1 << 20
UNPACKED_MOST :: 256 << 20 // of all parts together, as a small archive can hold any amount of zeroes
RELATIONS_MOST :: 1 << 15 // of one part. Those behind them lead nowhere
WATCH_BYTES   :: 256 << 10 // of the file between two calls of a Watch
#assert(WINDOW_BYTES >= parts.WINDOW_LEAST && LIST_BYTES >= zip.ROOM_LEAST)

// `take` gives zeroes, or nil if there is none.
Memory :: struct {
	take: proc "contextless" (bytes: int) -> []u8,
	drop: proc "contextless" (part: []u8),
}

// Called again and again while a file is read, whether or not anything is handed out, with the user_ptr of its `read`. False
// to stop.
Watch :: proc "contextless" (user_ptr: rawptr) -> bool

Error :: enum u8 {
	None,
	Old, // or encrypted, which looks the same from here
	Archive, // `archive_error` says why
	Not_Office,
	Binary, // .xlsb
	Not_Workbook, // but another kind of document
	Not_Document, // for reading as text
	Damaged,
	Too_Long, // a part, or all that is unpacked
	Too_Many, // sheets
	No_Sheets,
	Strings, // too much text
	Memory,
	Stopped, // by whoever takes the cells, or by the Watch
}

File :: struct {
	using package_: parts.Package,
	memory:         Memory,
	list:           []u8,
	naming:         []u8, // the last part that names others
	loaded:         []u8, // the last one that was loaded for something else
	window:         []u8,
	path:           [parts.PATH_MOST]u8, // of the main part
	path_count:     int,
	archive_error:  zip.Error,
	named:          [RELATIONS_MOST]Named, // of the part whose relations_index was called last, in order
	named_count:    int,
	watch:          Watch, // or nil
	watch_ptr:      rawptr,
	watched:        int, // bytes since the last call
}

// A relation that can be found by its id without reading the others. `at`, `type` and `target` are places in File.naming.
@(private)
Named :: struct {
	hash:                     u64, // of its id
	at:                       u32,
	type, type_count:         u32,
	target, target_count:     u32,
	entry, entry_count:       u32, // the name in the archive that it leads to, in File.list. None if that is 0 long
	is_outside, is_looked_up: bool,
}

error_text :: proc "contextless" (f: ^File, error: Error) -> string {
	switch error {
	case .None:         return ""
	case .Old:          return "This is encrypted, or of the kind before 2007. Its own program can save it as .xlsx or .docx without a password"
	case .Archive:      return zip.error_text(f.archive_error)
	case .Not_Office:   return "This archive is no file of an office program"
	case .Binary:       return "This is a binary workbook. Its own program can save it as .xlsx"
	case .Not_Workbook: return "This is no workbook, but another kind of document"
	case .Not_Document: return "This kind of document is not known here"
	case .Damaged:      return "The file is damaged"
	case .Too_Long:     return "There is more in this file than has room here"
	case .Too_Many:     return "It has more than 256 sheets"
	case .No_Sheets:    return "There is no sheet with cells in it"
	case .Strings:      return "The texts in this file are more than 32 MiB"
	case .Memory:       return "There is not enough memory for that"
	case .Stopped:      return "Stopped"
	}
	return ""
}

// Whether a file begins as an archive, or as the older files of office programs do
is_office :: proc "contextless" (head: string) -> bool {
	return xml.begins(head, "PK\x03\x04") || is_old(head)
}

@(private = "file")
is_old :: proc "contextless" (head: string) -> bool {
	return xml.begins(head, "\xD0\xCF\x11\xE0")
}

// Opens the package and finds its main part, as Part 2, 6.5.4.1 has it. After an error too file_close has to follow.
@(private)
file_open :: proc "contextless" (f: ^File, size: u64, read: zip.Read, user_ptr: rawptr, memory: Memory, watch: Watch) -> Error {
	f.memory, f.path_count, f.named_count = memory, 0, 0
	f.watch, f.watch_ptr, f.watched = watch, user_ptr, 0
	f.list, f.naming, f.loaded, f.window = nil, nil, nil, nil
	head: [4]u8
	if size < len(head) || !read(user_ptr, 0, head[:]) {
		return .Damaged
	}
	if is_old(string(head[:])) {
		return .Old
	}
	for need in ([4]struct{to: ^[]u8, bytes: int}{{&f.list, LIST_BYTES}, {&f.naming, NAMING_BYTES}, {&f.loaded, LOADED_BYTES}, {&f.window, WINDOW_BYTES}}) {
		if need.to^ = memory.take(need.bytes); need.to^ == nil {
			return .Memory
		}
	}
	if f.archive_error = parts.open(&f.package_, size, read, user_ptr, f.list); f.archive_error != .None {
		return .Archive
	}
	f.left = UNPACKED_MOST
	r, ok := relation_find(f, "", "officeDocument")
	if !ok {
		return .Not_Office
	}
	path: string
	if path, ok = target_path(f, "", r, f.path[:]); !ok {
		return .Not_Office
	}
	f.path_count = len(path)
	return .None
}

@(private)
file_close :: proc "contextless" (f: ^File) {
	for part in ([4]^[]u8{&f.list, &f.naming, &f.loaded, &f.window}) {
		if part^ != nil {
			f.memory.drop(part^)
			part^ = nil
		}
	}
}

// Counts what was read, tags as if they were longer, as each is work. False if the user wants no more of it.
@(private)
watch_token :: proc "contextless" (f: ^File, t: ^xml.Token) -> bool {
	f.watched += len(t.text) + len(t.attributes) + 64
	if f.watched < WATCH_BYTES {
		return true
	}
	f.watched = 0
	return f.watch == nil || f.watch(f.watch_ptr)
}

main_path :: proc "contextless" (f: ^File) -> string {
	return string(f.path[:f.path_count])
}

// -- Relationships. Part 2, 6.5 --

Relation :: struct {
	id, type, target: string, // as they are written, in `naming`. Of the type only what is behind the last slash
	is_outside:       bool,
}

// Loads what a part says that it needs. "" is the package itself. True if it says anything.
@(private)
relations_open :: proc "contextless" (f: ^File, path: string) -> (s: xml.Scanner, ok: bool) {
	buffer: [parts.PATH_MOST]u8
	folder := parts.folder_of(path)
	count := 0
	for piece in ([4]string{folder, "_rels/", path[len(folder):], ".rels"}) { // 6.5.2.3
		if count + len(piece) > len(buffer) {
			return
		}
		count += copy(buffer[count:], piece)
	}
	text, state := parts.load(f, string(buffer[:count]), f.naming)
	return {text = text}, state != .Missing
}

@(private)
relation_next :: proc "contextless" (s: ^xml.Scanner) -> (r: Relation, ok: bool) {
	for t in xml.token_next(s) {
		if t.kind != .Open || t.name != "Relationship" {
			continue
		}
		r.id, _ = xml.attribute(t.attributes, "Id")
		r.target, _ = xml.attribute(t.attributes, "Target")
		r.type, _ = xml.attribute(t.attributes, "Type")
		r.type = r.type[len(parts.folder_of(r.type)):] // the strict and the usual files differ in what is before it
		mode, _ := xml.attribute(t.attributes, "TargetMode")
		r.is_outside = mode == "External"
		return r, true
	}
	return
}

// Puts the relations of a part in an order in which relation_of finds them, as any number of elements can ask for one.
@(private)
relations_index :: proc "contextless" (f: ^File, s: xml.Scanner) {
	place_of :: proc "contextless" (f: ^File, text: string) -> (at, count: u32) {
		return u32(uintptr(raw_data(text)) - uintptr(raw_data(f.naming))) if text != "" else 0, u32(len(text))
	}
	f.named_count = 0
	s := s
	for r in relation_next(&s) {
		if f.named_count == RELATIONS_MOST {
			break
		}
		if r.id == "" {
			continue
		}
		n := &f.named[f.named_count]
		n^ = {hash = id_hash_long(r.id), is_outside = r.is_outside}
		n.at, _ = place_of(f, r.id)
		n.type, n.type_count = place_of(f, r.type)
		n.target, n.target_count = place_of(f, r.target)
		f.named_count += 1
	}
	dsa.sort(f.named[:f.named_count], proc "contextless" (a, b: ^Named) -> bool {
		return a.hash < b.hash || a.hash == b.hash && a.at < b.at
	})
}

// The first one of that id
@(private)
relation_of :: proc "contextless" (f: ^File, id: string) -> (r: Relation, named: ^Named, ok: bool) {
	hash := id_hash_long(id)
	at := 0
	for end := f.named_count; at < end; {
		if middle := (at + end) / 2; f.named[middle].hash < hash {
			at = middle + 1
		} else {
			end = middle
		}
	}
	if id == "" || at == f.named_count || f.named[at].hash != hash {
		return
	}
	named = &f.named[at]
	naming := string(f.naming)
	return {id = id, type = naming[named.type:][:named.type_count], target = naming[named.target:][:named.target_count], is_outside = named.is_outside}, named, true
}

// The name in the archive that a relation of the part `from` leads to, or "". It is looked for once, as there can be as
// many names as there are relations.
@(private)
relation_entry :: proc "contextless" (f: ^File, from: string, r: Relation, named: ^Named) -> string {
	if !named.is_looked_up {
		named.is_looked_up = true
		memory: [parts.PATH_MOST]u8
		if path, is_inside := target_path(f, from, r, memory[:]); is_inside {
			if entry, ok := parts.find(f, path); ok {
				named.entry = u32(uintptr(raw_data(entry.name)) - uintptr(raw_data(f.list)))
				named.entry_count = u32(len(entry.name))
			}
		}
	}
	return string(f.list[named.entry:][:named.entry_count])
}

// FNV-1a with 64 bits, so long that two ids never have the same
@(private = "file")
id_hash_long :: proc "contextless" (id: string) -> u64 {
	hash := u64(0xCBF2_9CE4_8422_2325)
	for i in 0 ..< len(id) {
		hash = (hash ~ u64(id[i])) * 0x100_0000_01B3
	}
	return hash
}

// The first part of that type that a part names. What is outside never counts.
@(private)
relation_find :: proc "contextless" (f: ^File, path, type: string) -> (r: Relation, ok: bool) {
	s := relations_open(f, path) or_return
	for one in relation_next(&s) {
		if one.type == type && !one.is_outside {
			return one, true
		}
	}
	return
}

// Where in the archive that is. Part 2, 6.4
@(private)
target_path :: proc "contextless" (f: ^File, from: string, r: Relation, into: []u8) -> (path: string, ok: bool) {
	if r.is_outside {
		return
	}
	return parts.path_resolve(into, parts.folder_of(from), r.target)
}

// -- Values --

// The value of an attribute whose prefix the file can choose, such as r:id
@(private)
attribute_prefixed :: proc "contextless" (attributes, name: string) -> string {
	at := 0
	for key, value in xml.attribute_next(attributes, &at) {
		if len(key) > len(name) + 1 && key[len(key) - len(name):] == name && key[len(key) - len(name) - 1] == ':' {
			return value
		}
	}
	return ""
}

// 1 and true, and on as older files have it. Without a value it is `otherwise`
is_on :: proc "contextless" (attributes, name: string, otherwise := false) -> bool {
	value, ok := xml.attribute(attributes, name)
	return value == "1" || value == "true" || value == "on" if ok else otherwise
}

@(private)
number_of :: proc "contextless" (attributes, name: string) -> (value: int, ok: bool) {
	text := xml.attribute(attributes, name) or_return
	for i in 0 ..< len(text) {
		if text[i] < '0' || text[i] > '9' || value > 1 << 40 {
			return 0, false
		}
		value = value * 10 + int(text[i] - '0')
	}
	return value, text != ""
}

// Puts a text without references behind what is in `into`. False if it has no room: what is there ends with a whole
// character then.
@(private)
text_put :: proc "contextless" (into: []u8, count: ^int, t: ^xml.Token) -> bool {
	for i := 0; i < len(t.text); {
		if t.text[i] == '\r' { // XML 1.0, 2.11
			i += 1
			if i < len(t.text) && t.text[i] == '\n' {
				continue
			}
			if count^ == len(into) {
				return false
			}
			into[count^] = '\n'
			count^ += 1
			continue
		}
		if c := t.text[i]; c < 0x80 && c != '&' && count^ < len(into) {
			into[count^] = c
			count^ += 1
			i += 1
			continue
		}
		bytes, size := fmt.utf8_put(xml.char_next(t.text, &i, !t.is_raw))
		if count^ + size > len(into) {
			return false
		}
		count^ += copy(into[count^:], bytes[:size])
	}
	return true
}