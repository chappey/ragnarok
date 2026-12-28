package read

import "lib:document/model"
import "lib:document/pdf_export"
import "lib:document/pdf"
import "lib:encoding/xml"
import "lib:ipc"
import "lib:strconv"
import "lib:ui"

// A text as a PDF. lib:document/pdf gives it its pages, and here it is said what each block of the book is.

@(private = "file")
g_marker: [24]u8
@(private = "file")
g_ids: [PICTURES_MOST]u32 // of the pictures, in the document that is being made

paper_ask :: proc "contextless" () {
	if document().form == .Pages {
		g_message = "This is a PDF already"
		return
	}
	path: [ipc.PATH_BYTES_MOST * 2]u8
	pdf_export.ask(paper_source(), path_or_name(path[:]))
	paper_say()
}

// Goes on with counting or writing. True if that shows.
paper_step :: proc "contextless" () -> bool {
	shows := pdf_export.step(paper_source())
	paper_say()
	return shows
}

// The name of the text: what the file says, or the heading that it begins with, or else the name of the file
@(private = "file")
title_of :: proc "contextless" (d: ^Document) -> string {
	f := &d.flow
	if f.title_count > 0 {
		return string(f.title[:f.title_count])
	}
	if f.block_count > 0 {
		if first := f.blocks[0]; first.kind == .Heading && first.level == 1 {
			return string(f.text[first.first:first.end])
		}
	}
	return g_name
}

// Writes it if the user has chosen a file.
paper_save :: proc "contextless" () {
	path: [ipc.PATH_BYTES_MOST * 2]u8
	pdf_export.chosen_save(paper_source(), path_or_name(path[:]), title_of(document()), picture_put)
	paper_say()
}

@(private = "file")
path_or_name :: proc "contextless" (into: []u8) -> string {
	path := document_path(into)
	return path if path != "" else g_name
}

paper_say :: proc "contextless" () {
	if pdf_export.g_note.count > 0 {
		g_message = ui.phrase_text(&pdf_export.g_note)
	}
}

// Whether what is in the bar says that it is done
paper_is_saved :: proc "contextless" () -> bool {
	return raw_data(g_message) == &pdf_export.g_note.bytes[0] && !pdf_export.g_is_trouble
}

@(private = "file")
paper_source :: proc "contextless" () -> pdf.Prose_Source {
	d := document()
	return {d, d.flow.block_count if d.form == .Lines else 0, block_get, look_get}
}

@(private = "file")
picture_put :: proc "contextless" (p: ^pdf.Paper, index: int) -> bool {
	f := &document().flow
	if index >= f.picture_count {
		return false
	}
	picture := &f.pictures[index]
	g_ids[index] = 0
	if picture.pixels == nil {
		return true
	}
	for other, i in f.pictures[:index] { // the same one again
		if other.pixels == picture.pixels {
			g_ids[index] = g_ids[i]
			return true
		}
	}
	g_ids[index] = pdf.paper_picture_new(p, picture.pixels[:picture.size.x * picture.size.y], picture.size.x, picture.size.y, picture.size.x, false)
	return true
}

@(private = "file")
block_get :: proc "contextless" (user_ptr: rawptr, index: int) -> (to: pdf.Prose_Block) {
	f := &(^Document)(user_ptr).flow
	block := &f.blocks[index]
	to = {
		kind       = .Paragraph,
		text       = string(f.text[block.first:block.end]),
		left       = int(block.left),
		bars       = block.bars,
		gap        = int(block.gap),
		table      = int(block.table),
		opens_page = block.gap >= model.GAP_CHAPTER, // a chapter of a book
		is_entry   = block.kind == .Heading || block.opens_chapter,
		level      = int(block.level),
	}
	switch block.kind {
	case .Paragraph:
	case .Heading: to.kind = .Heading
	case .Code:    to.kind = .Code
	case .Row:     to.kind = .Row
	case .Rule:    to.kind = .Rule
	case .Picture:
		p := &f.pictures[block.number]
		to.kind, to.picture, to.text = .Picture, g_ids[block.number], ""
		size := p.natural if p.natural.x > 0 && p.natural.y > 0 else p.size
		to.size = {f64(size.x), f64(size.y)} * 0.75 // 1/96 of an inch
		return
	}
	switch block.number {
	case 0:      to.marker = string(block.marker[:block.marker_count])
	case model.BULLET: to.marker = "•" if block.left <= 3 else "◦"
	case model.TASK:   to.marker = pdf.PROSE_TASK
	case model.DONE:   to.marker = pdf.PROSE_DONE
	case:
		digits: [20]u8
		count := copy(g_marker[:], strconv.format_u64(&digits, u64(block.number)))
		g_marker[count] = '.'
		to.marker = string(g_marker[:count + 1])
	}
	return
}

@(private = "file")
look_get :: proc "contextless" (user_ptr: rawptr, index, at: int) -> (look: pdf.Prose_Look) {
	f := &(^Document)(user_ptr).flow
	block := &f.blocks[index]
	place, end := int(block.first) + at, int(block.end)
	if block.number == model.DONE && block.kind != .Picture {
		look.style = {.Struck, .Muted}
	}
	if span := model.span_find(f, place); span < f.span_count {
		if s := f.spans[span]; int(s.first) > place {
			end = min(end, int(s.first))
		} else {
			end = min(end, int(s.end))
			look.style += {.Strong} if .Strong in s.style else {}
			look.style += {.Emphasis} if .Emphasis in s.style else {}
			look.style += {.Code} if .Code in s.style else {}
			if .Link in s.style {
				look.uri, end = link_uri(f, place, end)
			}
		}
	}
	look.end = end - int(block.first)
	return
}

// Where a letter leads on the web, and up to where, but not behind `most`. On paper no other link can be followed.
@(private = "file")
link_uri :: proc "contextless" (f: ^Flow, at, most: int) -> (uri: string, end: int) {
	end = most
	for link in f.links[:f.link_count] {
		if at < int(link.first) {
			end = min(end, int(link.first))
		} else if at < int(link.end) {
			end = min(end, int(link.end))
			address := string(f.addresses[link.address:][:link.count])
			for scheme in ([3]string{"https://", "http://", "mailto:"}) {
				uri = address if xml.begins(address, scheme) && link.target == 0 else uri
			}
		}
	}
	return
}