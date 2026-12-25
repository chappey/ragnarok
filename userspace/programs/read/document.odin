package read

import "lib:charset"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:office"
import "lib:ui"
import "lib:xml"

/*
What is shown: a book of lines or a file of pages. There are two of them, one on show and one that a new version of
the file is loaded into, so what is on show stays until the other is ready.
*/

// Our choices. A long novel has 3 MiB
TEXT_BYTES   :: 8 << 20
REFERENCES_MOST :: 8192 // links
ADDRESS_BYTES :: 256 * 1024 // of all of them
BLOCKS_MOST  :: 256 * 1024
SPANS_MOST   :: 256 * 1024
OUTLINE_MOST :: 4096
TITLE_BYTES  :: 256 * 1024 // of the outline of a PDF
PIECES_MOST  :: 8 + STORES_MOST

// What we leave of the memory of a program, for what is not counted here.
BESIDE_BYTES :: 16 << 20

Form :: enum u8 {
	None,
	Lines,
	Pages,
}

// A place in a document that stays the same when it is shown at another size.
Place :: struct {
	unit: int, // a page, or a block
	at:   int, // in the text of a book
	part: f32, // points below the top of the page, or pixels below that of the line
}

Entry :: struct {
	place:       Place,
	first, count: u32, // of `titles`
	level:       int, // from 0
}

Document :: struct {
	form:          Form,
	flow:          Flow,
	paged:         Paged,
	outline:       [OUTLINE_MOST]Entry,
	outline_count: int,
	titles:        []u8,
	mark:          u64, // of all bytes of the file: another file has another
	version:       u32,
	is_cut:        bool, // the disk failed before the end
	is_workbook:   bool,
	is_text:       bool, // a file of letters and no more
	encoding:      charset.Encoding, // of that
	extras:        bit_set[office.Extra], // what a workbook has that is not shown
	pieces:        [PIECES_MOST]struct { // of memory
		at:    [^]u8,
		bytes: int,
	},
	piece_count:   int,
}

g_documents: [2]Document
g_shown: int
g_versions: u32
g_taken: int // bytes of all pieces, and of the tiles
g_wrong: ui.Phrase // why the last one could not be loaded
g_epub: Epub
g_markdown: Markdown
g_encoding: charset.Encoding // that the user wants a text read as which does not say itself; .Unknown: UTF-8

document :: proc "contextless" () -> ^Document {
	return &g_documents[g_shown]
}

wrong_set :: proc "contextless" (parts: ..string) -> bool {
	g_wrong = {}
	ui.phrase_add(&g_wrong, ..parts)
	return false
}

// -- Memory --

memory_fits :: proc "contextless" (bytes: int) -> bool {
	screen := app_pixels() * size_of(u32)
	return g_taken + screen + bytes <= ipc.memory_most() - BESIDE_BYTES
}

// Nil if there is no room.
piece_take :: proc "contextless" (d: ^Document, bytes: int) -> [^]u8 {
	if d.piece_count == PIECES_MOST || !memory_fits(bytes) {
		return nil
	}
	at, error := ipc.memory_try(max(bytes, 1))
	if error != .None {
		return nil
	}
	d.pieces[d.piece_count] = {at, max(bytes, 1)}
	d.piece_count += 1
	g_taken += max(bytes, 1)
	return at
}

piece_drop :: proc "contextless" (d: ^Document) {
	d.piece_count -= 1
	p := d.pieces[d.piece_count]
	ipc.memory_free(p.at, p.bytes)
	g_taken -= p.bytes
}

document_drop :: proc "contextless" (d: ^Document) {
	for d.piece_count > 0 {
		piece_drop(d)
	}
	d^ = {}
}

// -- Loading --

// Reads a file into an empty document. False with g_wrong if it cannot be shown.
document_load :: proc "contextless" (d: ^Document, files: ^ipc.Files, path, name: string) -> bool {
	if error := ipc.fs_call(files, .Open, path); error != .None {
		return wrong_set(ipc.fs_error_text(error))
	}
	size, modified := files.channel.size, files.channel.modified
	start, _ := ipc.fs_read(files, 0, 1024)
	head := string(start)
	g_versions += 1
	d.version = g_versions
	switch {
	case fmt.ends_fold(name, ".pdf") || head_has(head, "%PDF-"):
		return paged_load(d, files, size)
	case !fmt.ends_fold(name, ".epub") && office.is_office(head) && !head_has(head, "application/epub+zip"):
		d.mark = size * 0x9E37_79B9_7F4A_7C15 ~ u64(modified)
		if !book_take(d, TEXT_BYTES) {
			return false
		}
		office_load(d, files, size, name) or_return
	case fmt.ends_fold(name, ".epub"), xml.begins(head, "PK\x03\x04"):
		d.mark = size * 0x9E37_79B9_7F4A_7C15 ~ u64(modified)
		if !book_take(d, TEXT_BYTES) {
			return false
		}
		if !memory_fits(EPUB_BYTES) {
			return wrong_set("There is not enough memory for it")
		}
		memory := ipc.memory_new(EPUB_BYTES)
		error := epub_read(&g_epub, &d.flow, size, file_read, files, memory[:EPUB_BYTES], loading_check)
		ipc.memory_free(memory, EPUB_BYTES)
		if error != nil {
			return wrong_set("Cannot open the book: ", error_text(error))
		}
	case:
		text_load(d, files, size, path, name) or_return
	}
	b := &d.flow
	if b.block_count == 0 {
		return wrong_set("There is no text in it" if b.missing + b.damaged == 0 else "Nothing in it can be read")
	}
	d.form = .Lines
	tables_find(b)
	d.titles = b.text
	for block, i in b.blocks[:b.block_count] {
		if (block.kind == .Heading || block.opens_chapter) && d.outline_count < OUTLINE_MOST {
			d.outline[d.outline_count] = {{i, int(block.first), 0}, block.first, block.end - block.first, clamp(int(block.level) - 1, 0, 5)}
			d.outline_count += 1
		}
	}
	return true
}

// A PDF may begin with something else. ISO 32000-1, Annex H.3, note 13
@(private = "file")
head_has :: proc "contextless" (head, what: string) -> bool {
	for i in 0 ..= len(head) - len(what) {
		if head[i:][:len(what)] == what {
			return true
		}
	}
	return false
}

// Room for a book of so many bytes, and for all lines that it can have.
@(private = "file")
book_take :: proc "contextless" (d: ^Document, bytes: int) -> bool {
	blocks, spans := min(bytes / 2 + 16, BLOCKS_MOST), min(bytes / 2 + 16, SPANS_MOST)
	steps := (bytes + (int(GAP_CHAPTER) + 1) * blocks) / INDEX_LINES + 2
	text_at := piece_take(d, bytes)
	blocks_at := ([^]Block)(piece_take(d, blocks * size_of(Block)))
	spans_at := ([^]Span)(piece_take(d, spans * size_of(Span)))
	index_at := ([^]Step)(piece_take(d, steps * size_of(Step)))
	if text_at == nil || blocks_at == nil || spans_at == nil || index_at == nil {
		return wrong_set("There is not enough memory for it")
	}
	d.flow.text, d.flow.blocks, d.flow.spans, d.flow.index = text_at[:bytes], blocks_at[:blocks], spans_at[:spans], index_at[:steps]
	return true
}

// Room for its links
links_take :: proc "contextless" (d: ^Document) -> bool {
	links_at := ([^]Link)(piece_take(d, REFERENCES_MOST * size_of(Link)))
	addresses_at := piece_take(d, ADDRESS_BYTES)
	if links_at == nil || addresses_at == nil {
		return false
	}
	d.flow.links, d.flow.addresses = links_at[:REFERENCES_MOST], addresses_at[:ADDRESS_BYTES]
	return true
}

// Plain text or Markdown. One byte more than has room shows whether there is more.
@(private = "file")
text_load :: proc "contextless" (d: ^Document, files: ^ipc.Files, size: u64, path, name: string) -> bool {
	most := int(min(size, TEXT_BYTES)) + 1
	book_take(d, min(most * 2 + 4096, TEXT_BYTES)) or_return // tables get wider, and tabs
	is_markdown := fmt.ends_fold(name, ".md") || fmt.ends_fold(name, ".markdown")
	if is_markdown && !links_take(d) {
		return wrong_set("There is not enough memory for it")
	}
	memory := piece_take(d, most)
	if memory == nil {
		return wrong_set("There is not enough memory for it")
	}
	count, error := ipc.fs_load(files, memory[:most])
	if error != .None && count == 0 {
		return wrong_set(ipc.fs_error_text(error))
	}
	d.is_cut = error != .None
	d.mark = bytes_mark(memory[:count])
	bytes := memory[:min(count, TEXT_BYTES)]
	encoding, mark := charset.marked(bytes)
	if mark == 0 { // or else it says itself what it is. https://encoding.spec.whatwg.org/#decode
		encoding = g_encoding
	}
	bytes = bytes[mark:]
	d.is_text, d.encoding = true, encoding
	text: string
	if encoding != .Unknown && encoding != .Utf8 {
		room := clamp(len(bytes) * 3, 1, TEXT_BYTES) // the most that a character of one byte becomes
		into := piece_take(d, room)
		if into == nil {
			return wrong_set("There is not enough memory for it")
		}
		length, cut := charset.decode(into[:room], bytes, encoding)
		text, d.flow.is_cut = string(into[:length]), cut
	} else {
		text = xml.newlines_unify(bytes)
	}
	if ipc.has(text, 0) {
		return wrong_set("Not a text file, or in another encoding: E picks one")
	}
	if is_markdown {
		cites_begin(files, path, name, text)
		markdown_read(&g_markdown, &d.flow, text)
	} else {
		plain_read(&d.flow, text)
	}
	d.flow.is_cut ||= count > TEXT_BYTES
	if raw_data(text) != raw_data(bytes) { // it was in another encoding
		piece_drop(d)
	}
	piece_drop(d) // the file itself
	return true
}

// FNV-1a, but by eight bytes at a time. It is only for seeing that nothing has changed.
bytes_mark :: proc "contextless" (bytes: []u8) -> u64 {
	mark := u64(0xCBF2_9CE4_8422_2325)
	at := 0
	for ; at + 8 <= len(bytes); at += 8 {
		mark = (mark ~ (^u64)(raw_data(bytes[at:]))^) * 0x100_0000_01B3
		mark ~= mark >> 32
	}
	for ; at < len(bytes); at += 1 {
		mark = (mark ~ u64(bytes[at])) * 0x100_0000_01B3
	}
	return mark ~ u64(len(bytes))
}

file_read :: proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> bool {
	for done := 0; done < len(into); {
		data, error := ipc.fs_read((^ipc.Files)(user_ptr), offset + u64(done), min(len(into) - done, ipc.FILE_BYTES))
		if error != .None || len(data) == 0 {
			return false
		}
		done += copy(into[done:], data)
	}
	return true
}

title_text :: proc "contextless" (d: ^Document, index: int) -> string {
	e := d.outline[index]
	return string(d.titles[e.first:][:e.count])
}

@(private = "file")
MARGIN_POINTS :: f32(144) // our choice: a heading this far below the top of a page begins with the page

// The last entry of the outline that begins above a place, or -1. They need not be in order in a PDF. At the top of a
// page it is the heading below its margin.
outline_at :: proc "contextless" (d: ^Document, p: Place) -> (index: int) {
	index = -1
	best: Place
	for e, i in d.outline[:d.outline_count] {
		if !place_is_after(e.place, p) && (index < 0 || !place_is_after(best, e.place)) {
			index, best = i, e.place
		}
	}
	if d.form != .Pages || (index >= 0 && best.unit == p.unit) {
		return
	}
	limit := p.part + MARGIN_POINTS
	for e, i in d.outline[:d.outline_count] {
		if e.place.unit == p.unit && e.place.part < limit {
			index, limit = i, e.place.part
		}
	}
	return
}

place_is_after :: proc "contextless" (a, b: Place) -> bool {
	if a.unit != b.unit {
		return a.unit > b.unit
	}
	return a.at > b.at if a.at != b.at else a.part > b.part + 1
}

// How much of two versions of a book is the same, in bytes: at the start, and at the end.
Change :: struct {
	same, same_end: int,
}

change_find :: proc "contextless" (old, new: ^Document) -> (c: Change) {
	if old.form != .Lines || new.form != .Lines {
		return
	}
	a, b := old.flow.text[:old.flow.count], new.flow.text[:new.flow.count]
	for c.same < min(len(a), len(b)) && a[c.same] == b[c.same] {
		c.same += 1
	}
	for c.same_end < min(len(a), len(b)) - c.same && a[len(a) - 1 - c.same_end] == b[len(b) - 1 - c.same_end] {
		c.same_end += 1
	}
	return
}

// Where a place of the old version of a book is in the new one: what is in front of all changes keeps its distance
// from the start, and what is behind them that from the end. Between two changes it is where the same paragraph is
// now, or else one of the next.
place_moved :: proc "contextless" (old, new: ^Document, c: Change, p: Place) -> Place {
	p := p
	if new.form != old.form {
		return {}
	}
	if new.form == .Pages {
		p.unit = clamp(p.unit, 0, new.paged.count - 1)
		return p
	}
	a, b := old.flow.text[:old.flow.count], new.flow.text[:new.flow.count]
	same, same_end := c.same, c.same_end
	if p.at > same {
		if p.at >= len(a) - same_end {
			p.at += len(b) - len(a)
		} else {
			p.at = paragraph_find(&old.flow, p, b[same:len(b) - same_end], same)
		}
	}
	p.at = clamp(p.at, 0, max(len(b) - 1, 0))
	p.unit = block_of(&new.flow, p.at)
	return p
}

// The nearest paragraph in the changed part of a text that is like the one of a place, or else the start of it.
@(private = "file")
paragraph_find :: proc "contextless" (old: ^Flow, p: Place, changed: []u8, first: int) -> int {
	// Our choices: paragraphs that are looked for, and bytes of one
	TRIES :: 8
	LEAST :: 8
	MOST  :: 160
	for step in 0 ..< TRIES {
		if p.unit + step >= old.block_count {
			break
		}
		block := &old.blocks[p.unit + step]
		text := old.text[block.first:block.end]
		text = text[:min(len(text), MOST)]
		if len(text) < LEAST {
			continue
		}
		best := -1
		for at in 0 ..= len(changed) - len(text) {
			if changed[at] == text[0] && string(changed[at:][:len(text)]) == string(text) {
				if best >= 0 && abs(first + at - int(block.first)) >= abs(first + best - int(block.first)) {
					break // from here on they are only further away
				}
				best = at
			}
		}
		if best >= 0 {
			return first + best + (p.at - int(block.first) if step == 0 else 0)
		}
	}
	return first
}

// The pixels of the window, whose picture is made in memory of our own.
@(private = "file")
app_pixels :: proc "contextless" () -> int {
	return g_ui.surface.width * g_ui.surface.height
}

tint :: proc "contextless" (to: draw.Surface, all: draw.Rect, color: u32, part: u32) {
	r := draw.intersect(all, to.clip)
	for y in r.y ..< r.y + r.h {
		for &pixel in to.pixels[y * to.pitch + r.x:][:r.w] {
			pixel = mixed(pixel, color, part)
		}
	}
}

// `part` of 256 of `b` over `a`
@(private = "file")
mixed :: #force_inline proc "contextless" (a, b, part: u32) -> u32 {
	rb := ((a & 0xFF00FF) * (256 - part) + (b & 0xFF00FF) * part) >> 8 & 0xFF00FF
	g := ((a & 0x00FF00) * (256 - part) + (b & 0x00FF00) * part) >> 8 & 0x00FF00
	return rb | g
}

// Turns dark into light, and leaves the hue as it is.
inverted :: proc "contextless" (pixels: []u32) {
	for &pixel in pixels {
		r, g, b := i32(pixel >> 16 & 0xFF), i32(pixel >> 8 & 0xFF), i32(pixel & 0xFF)
		by := 255 - max(r, g, b) - min(r, g, b)
		pixel = u32(r + by) << 16 | u32(g + by) << 8 | u32(b + by)
	}
}
