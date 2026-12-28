package read

import "lib:checksum"
import "lib:compress/zip"
import "lib:document/bundle"
import "lib:document/model"
import "lib:document/xhtml"
import "lib:encoding/xml"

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
PATH_MOST     :: bundle.PATH_MOST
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
	using parts: bundle.Package,
	items:      [ITEMS_MOST]Item,
	item_count: int,
	folder:     [PATH_MOST]u8, // that the package document is in, with a slash at the end, or nothing
	unpacked:   int,
}

// `meanwhile` is called now and then, if it is set. `memory` has EPUB_BYTES, and nothing of it is needed afterwards.
epub_read :: proc "contextless" (e: ^Epub, b: ^model.Document, size: u64, read: zip.Read, user_ptr: rawptr, memory: []u8, meanwhile: proc "contextless" () = nil) -> Error {
	if error := bundle.open(&e.parts, size, read, user_ptr, memory[:LIST_BYTES]); error != .None {
		return error
	}
	room := memory[LIST_BYTES:][:PACKAGE_BYTES]
	encryption_check(e, room) or_return

	path_memory: [PATH_MOST]u8
	container, state := bundle.load(e, "META-INF/container.xml", room)
	#partial switch state {
	case .Missing: return .No_Container
	case .Damaged, .Cut: return .Package_Damaged
	}
	path := ""
	s := xml.Scanner{text = container}
	for t in xml.token_next(&s) {
		if path == "" && t.kind == .Open && t.name == "rootfile" {
			href, _ := xml.attribute(t.attributes, "full-path")
			path, _ = bundle.path_resolve(path_memory[:], "", href)
		}
	}
	package_text: string
	package_text, state = bundle.load(e, path, room)
	#partial switch state {
	case .Missing: return .No_Package
	case .Damaged: return .Package_Damaged
	case .Cut:     return .Package_Too_Long
	}
	base := string(e.folder[:copy(e.folder[:], bundle.folder_of(path))])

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
					model.title_put(b, xml.char_next(t.text, &i, !t.is_raw))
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
			item.hash = checksum.fnv32a_fold(item.id)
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
chapter_read :: proc "contextless" (e: ^Epub, b: ^model.Document, item: ^Item, base: string, room: []u8) {
	switch item.type {
	case "application/xhtml+xml", "text/html", "application/x-dtbook+xml", "text/x-oeb1-document", "":
	case: return // a picture
	}
	if e.unpacked >= UNPACKED_MOST {
		b.is_cut = true
		return
	}
	path_memory: [PATH_MOST]u8
	path, _ := bundle.path_resolve(path_memory[:], base, item.href)
	text, state := bundle.load(e, path, room)
	e.unpacked += len(text)
	if state == .Missing || xml.begins(text, "\xFE\xFF") || xml.begins(text, "\xFF\xFE") { // UTF-16 is allowed, but rare
		b.missing += 1
		return
	}
	first := b.block_count
	model.gap_want(b, model.GAP_CHAPTER)
	xhtml.read(b, text)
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
	hash := checksum.fnv32a_fold(id)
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
	text, state := bundle.load(e, "META-INF/encryption.xml", room)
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
