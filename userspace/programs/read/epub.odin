package read

import "lib:fmt"
import "lib:inflate"
import "lib:zip"
import "lib:xml"

/*
The text of an EPUB book, which is a ZIP archive with a list of its parts and their order. EPUB 3.3, 4.2.6.3.1 and 5.7:
https://www.w3.org/TR/epub-33/#sec-spine-elem. Everything in it is bounded, and a chapter that is damaged or missing is
counted, so that the rest can still be read.
*/

// Our choices
LIST_BYTES    :: 4 << 20 // the list of files, as for unzip
PACKAGE_BYTES :: 2 << 20
CHAPTER_BYTES :: 8 << 20
UNPACKED_MOST :: 64 << 20 // of all chapters together
ITEMS_MOST    :: 4096
PATH_MOST     :: 1024
EPUB_BYTES    :: LIST_BYTES + PACKAGE_BYTES + CHAPTER_BYTES // of memory while it is read
#assert(LIST_BYTES >= zip.ROOM_LEAST)

Epub_Error :: enum u8 {
	None,
	No_Container,
	No_Package,
	Package_Damaged,
	Package_Too_Long,
	Too_Many_Items,
	Encrypted,
	Encryption_Unknown,
	No_Order,
}

Error :: union {
	Epub_Error,
	zip.Error,
}

error_text :: proc "contextless" (error: Error) -> string {
	switch e in error {
	case zip.Error: return zip.error_text(e)
	case Epub_Error:
		switch e {
		case .None:
		case .No_Container:       return "it is an archive, but no EPUB book"
		case .No_Package:         return "it does not say what is in it"
		case .Package_Damaged:    return "the list of its parts is damaged"
		case .Package_Too_Long:   return "the list of its parts is too long"
		case .Too_Many_Items:     return "it has more than 4096 parts"
		case .Encrypted:          return "it is encrypted (DRM), and only the program it was sold for has the key"
		case .Encryption_Unknown: return "what it says about encryption is damaged"
		case .No_Order:           return "it does not say in which order to read it"
		}
	}
	return ""
}

@(private = "file")
Item :: struct {
	id, href, type: string, // as they are written
	hash:           u32, // of the id
	is_used:        bool,
}

Epub :: struct {
	archive:    zip.Archive,
	decoder:    inflate.Decoder,
	hashes:     [zip.ENTRIES_MOST]u32, // of the name of each entry
	places:     [zip.ENTRIES_MOST]u32, // of each entry in the list
	items:      [ITEMS_MOST]Item,
	item_count: int,
	folder:     [PATH_MOST]u8, // that the package document is in, with a slash at the end, or nothing
	unpacked:   int,
}

// `meanwhile` is called now and then, if it is set. `memory` has EPUB_BYTES, and nothing of it is needed afterwards.
epub_read :: proc "contextless" (e: ^Epub, b: ^Book, size: u64, read: zip.Read, user_ptr: rawptr, memory: []u8, meanwhile: proc "contextless" () = nil) -> Error {
	if _, error := zip.open(&e.archive, size, read, user_ptr, memory[:LIST_BYTES]); error != .None {
		return error
	}
	at := 0
	for i in 0 ..< e.archive.entries {
		e.places[i] = u32(at)
		entry, _ := zip.entry_next(&e.archive, &at)
		e.hashes[i] = name_hash(entry.name)
	}
	room := memory[LIST_BYTES:][:PACKAGE_BYTES]
	encryption_check(e, room) or_return

	path_memory: [PATH_MOST]u8
	container, state := part_load(e, "META-INF/container.xml", room)
	#partial switch state {
	case .Missing: return .No_Container
	case .Damaged, .Cut: return .Package_Damaged
	}
	path := ""
	s := xml.Scanner{text = container}
	for t in xml.token_next(&s) {
		if path == "" && t.kind == .Open && t.name == "rootfile" {
			href, _ := xml.attribute(t.attributes, "full-path")
			path, _ = path_resolve(path_memory[:], "", href)
		}
	}
	package_text: string
	package_text, state = part_load(e, path, room)
	#partial switch state {
	case .Missing: return .No_Package
	case .Damaged: return .Package_Damaged
	case .Cut:     return .Package_Too_Long
	}
	folder := len(path)
	for folder > 0 && path[folder - 1] != '/' {
		folder -= 1
	}
	base := string(e.folder[:copy(e.folder[:], path[:folder])])

	// The spine comes behind the manifest. 5.7.1
	e.item_count, e.unpacked = 0, 0
	seen_spine, in_title := false, false
	s = {text = package_text}
	for t in xml.token_next(&s) {
		if b.is_cut {
			break
		}
		if t.kind != .Open {
			if t.kind == .Text && in_title {
				for i := 0; i < len(t.text); {
					title_put(b, xml.char_next(t.text, &i, !t.is_raw))
				}
			}
			in_title &&= t.kind == .Text
			continue
		}
		switch t.name {
		case "title": in_title = b.title_count == 0 && !t.is_empty
		case "item":
			if e.item_count == ITEMS_MOST {
				return .Too_Many_Items
			}
			item := &e.items[e.item_count]
			item^ = {}
			item.id, _ = xml.attribute(t.attributes, "id")
			item.href, _ = xml.attribute(t.attributes, "href")
			item.type, _ = xml.attribute(t.attributes, "media-type")
			item.hash = name_hash(item.id)
			e.item_count += 1
		case "spine": seen_spine = true
		case "itemref":
			id, _ := xml.attribute(t.attributes, "idref")
			if item := item_find(e, id); item == nil {
				b.missing += 1
			} else if !item.is_used {
				item.is_used = true
				chapter_read(e, b, item, base, memory[LIST_BYTES + PACKAGE_BYTES:][:CHAPTER_BYTES])
			}
			if meanwhile != nil {
				meanwhile()
			}
		}
	}
	if !seen_spine {
		return .No_Order
	}
	return nil
}

@(private = "file")
chapter_read :: proc "contextless" (e: ^Epub, b: ^Book, item: ^Item, base: string, room: []u8) {
	switch item.type {
	case "application/xhtml+xml", "text/html", "application/x-dtbook+xml", "text/x-oeb1-document", "":
	case: return // a picture
	}
	if e.unpacked >= UNPACKED_MOST {
		b.is_cut = true
		return
	}
	path_memory: [PATH_MOST]u8
	path, _ := path_resolve(path_memory[:], base, item.href)
	text, state := part_load(e, path, room)
	e.unpacked += len(text)
	if state == .Missing || xml.begins(text, "\xFE\xFF") || xml.begins(text, "\xFF\xFE") { // UTF-16 is allowed, but rare
		b.missing += 1
		return
	}
	first := b.block_count
	gap_want(b, GAP_CHAPTER)
	xhtml_read(b, text)
	b.damaged += 1 if state == .Damaged else 0
	b.is_cut ||= state == .Cut
	for block in b.blocks[first:b.block_count] {
		if block.kind == .Heading {
			return
		}
	}
	for &block in b.blocks[first:b.block_count] {
		if block.kind != .Rule {
			block.opens_chapter = true
			return
		}
	}
}

@(private = "file")
item_find :: proc "contextless" (e: ^Epub, id: string) -> ^Item {
	hash := name_hash(id)
	for &item in e.items[:e.item_count] {
		if item.hash == hash && item.id == id {
			return &item
		}
	}
	return nil
}

/*
Fonts can be hidden from other programs, and then stand in the same file as what is really encrypted. EPUB 3.3, 4.4.5:
https://www.w3.org/TR/epub-33/#obfus-specifying. The second way is that of Adobe, for which there is no open
specification.
*/
@(private = "file")
encryption_check :: proc "contextless" (e: ^Epub, room: []u8) -> Error {
	text, state := part_load(e, "META-INF/encryption.xml", room)
	#partial switch state {
	case .Missing:       return nil
	case .Damaged, .Cut: return .Encryption_Unknown
	}
	parts, fonts := 0, 0
	s := xml.Scanner{text = text}
	for t in xml.token_next(&s) {
		if t.kind != .Open {
			continue
		}
		switch t.name {
		case "EncryptedData": parts += 1
		case "EncryptionMethod":
			way, _ := xml.attribute(t.attributes, "Algorithm")
			fonts += 1 if way == "http://www.idpf.org/2008/embedding" || way == "http://ns.adobe.com/pdf/enc#RC" else 0
		}
	}
	if parts > fonts {
		return Epub_Error.Encrypted
	}
	return nil
}

// -- Parts of the archive --

@(private = "file")
Sink :: struct {
	room:  []u8,
	count: int,
}

@(private = "file")
State :: enum u8 {
	Whole,
	Missing,
	Damaged, // what is there may be wrong
	Cut, // there was no more room
}

@(private = "file")
part_load :: proc "contextless" (e: ^Epub, path: string, room: []u8) -> (text: string, state: State) {
	hash := name_hash(path)
	for i in 0 ..< e.archive.entries {
		if e.hashes[i] != hash {
			continue
		}
		at := int(e.places[i])
		entry, _ := zip.entry_next(&e.archive, &at)
		if entry.is_folder || !fmt.equal_fold(entry.name, path) {
			continue
		}
		sink := Sink{room = room}
		error := zip.entry_unpack(&e.archive, &entry, &e.decoder, sink_put, &sink)
		#partial switch error {
		case .None:
		case .Stopped: state = .Cut
		case:          state = .Damaged
		}
		return xml.newlines_unify(room[:sink.count]), state
	}
	return "", .Missing
}

@(private = "file")
sink_put :: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
	s := (^Sink)(user_ptr)
	count := copy(s.room[s.count:], bytes)
	s.count += count
	return count == len(bytes)
}

// FNV-1a, in small letters: some books do not write a name twice in the same way.
@(private = "file")
name_hash :: proc "contextless" (name: string) -> u32 {
	hash := u32(2166136261)
	for i in 0 ..< len(name) {
		hash = (hash ~ u32(fmt.lower(name[i]))) * 16777619
	}
	return hash
}

/*
The path in the archive that an address in a file of the folder `base` means, which ends with a slash. EPUB 3.3, 4.2.5
and 5.2: https://www.w3.org/TR/epub-33/#sec-container-iri. False if it is too long, leads out of the archive, or out
of the book. The path is only ever compared with the names in the archive.
*/
path_resolve :: proc "contextless" (into: []u8, base, href: string) -> (path: string, ok: bool) {
	count := 0
	name := 0 // where the last part begins
	add :: proc "contextless" (into: []u8, count, name: ^int, c: u8) -> bool {
		if c == '/' {
			switch string(into[name^:count^]) {
			case "", ".": count^ = name^
			case "..":
				if name^ == 0 {
					return false
				}
				name^ -= 1
				for name^ > 0 && into[name^ - 1] != '/' {
					name^ -= 1
				}
				count^ = name^
			case:
				if count^ == len(into) {
					return false
				}
				into[count^] = '/'
				count^ += 1
				name^ = count^
			}
			return true
		}
		if count^ == len(into) {
			return false
		}
		into[count^] = c
		count^ += 1
		return true
	}
	if !xml.begins(href, "/") {
		for i in 0 ..< len(base) {
			add(into, &count, &name, base[i]) or_return
		}
	}
	for at := 0; at < len(href); {
		if href[at] == '#' || href[at] == '?' {
			break
		}
		if href[at] == '%' && at + 2 < len(href) {
			high, low := fmt.hex_digit(href[at + 1]), fmt.hex_digit(href[at + 2])
			if high < 16 && low < 16 {
				add(into, &count, &name, high << 4 | low) or_return
				at += 3
				continue
			}
		}
		bytes, size := fmt.utf8_put(xml.char_next(href, &at, true))
		for c in bytes[:size] {
			add(into, &count, &name, c) or_return
		}
	}
	last := string(into[name:count])
	if last == "" || last == "." || last == ".." {
		return // a folder
	}
	return string(into[:count]), true
}