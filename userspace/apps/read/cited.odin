package read

import "lib:checksum"
import "lib:document/markdown"
import "lib:document/model"
import "lib:fmt"
import "lib:ipc"
import "lib:strings"
import "lib:system/manual"
import "lib:ui/app"

/*
Our own documents cite each other, as in "Services 22.13", and here that becomes a link. A document is one of ours if it has
the name of one, and only sections that it really has are links in it. Those to the others are there if they are in the
folder that we were given; without a folder nothing else can be opened. [doc:services/50-read#50] (50.21)
*/

SECTIONS_MOST :: 4096 // our choice. The longest document has 1400
TRAIL_MOST    :: 16 // our choice

@(private = "file")
g_cites: struct {
	is_ours:  bool,
	own:      int, // in manual.documents, as the next
	others:   bit_set[0 ..< len(manual.documents); u16], // that can be opened
	sections: [SECTIONS_MOST]manual.Number,
	count:    int,
	reader:   manual.Reader, // of the paragraph that is being read
	address:  [64]u8, // of its last link
}
@(private = "file")
g_trail: [TRAIL_MOST]struct { // the documents that led here
	document: int,
	place:    Place,
}
@(private = "file")
g_trail_count: int
@(private = "file")
g_file: [32]u8

// Before a text becomes a book.
cites_begin :: proc "contextless" (files: ^ipc.Files, path, name, text: string) {
	g := &g_cites
	g.count, g.others = 0, {}
	g.own, g.is_ours = manual.document_find(name)
	if g.is_ours &&= strings.ends_fold(name, ".md"); !g.is_ours {
		return
	}
	fenced := false
	for at := 0; at < len(text) && g.count < SECTIONS_MOST; at += 1 {
		first := at
		for at < len(text) && text[at] != '\n' {
			at += 1
		}
		line := text[first:at]
		if len(line) >= 3 && line[:3] == "```" {
			fenced = !fenced
		}
		if mark, ok := manual.mark_read(line); ok && !fenced && mark.number != {} {
			g.sections[g.count] = mark.number
			g.count += 1
		}
	}
	if !g_picks || files != &app.g_folders[0].files || path != name {
		return
	}
	for _, i in manual.documents {
		buffer: [32]u8
		if i != g.own && ipc.fs_call(files, .Open, file_of(i, &buffer)) == .None {
			g.others += {i}
		}
	}
}

@(private = "file")
file_of :: proc "contextless" (document: int, buffer: ^[32]u8) -> string {
	name := fmt.bprintf(buffer[:], "%s.md", manual.documents[document])
	for &c in buffer[:len(name)] {
		c = strings.lower(c)
	}
	return name
}

// What Markdown asks for while it reads one of our documents
CITE_HOOKS :: markdown.Hooks{cites_read, cite_link_next, section_anchor}

@(private = "file")
cites_read :: proc "contextless" (text: string) {
	g_cites.reader = {text = text if g_cites.is_ours else "", has_own = true}
}

// The next citation as a link, such as services.md#22.13
@(private = "file")
cite_link_next :: proc "contextless" () -> (link: markdown.Auto_Link, ok: bool) {
	g := &g_cites
	c := cite_next(&g.reader) or_return
	is_own := c.document == manual.OWN || c.document == g.own
	buffer: [32]u8
	name := file_of(g.own if is_own else c.document, &buffer)
	link = {first = c.from, end = c.to, target = section_hash(c.number) if is_own else 0}
	link.address = fmt.bprintf(g.address[:], "%s#%i", name, c.number.section)
	if c.number.point > 0 {
		link.address = fmt.bprintf(g.address[:], "%s#%i.%i", name, c.number.section, c.number.point)
	}
	return link, true
}

// The next citation that leads somewhere
@(private = "file")
cite_next :: proc "contextless" (r: ^manual.Reader) -> (c: manual.Citation, ok: bool) {
	next: for {
		c = manual.next(r) or_return
		if c.document != manual.OWN && c.document != g_cites.own {
			if c.document in g_cites.others {
				return c, true
			}
			continue
		}
		for number in g_cites.sections[:g_cites.count] {
			if number == c.number {
				return c, true
			}
		}
	}
}

// The number that a block begins with, if it is a heading or if that is in strong letters. Zero if there is none.
section_of :: proc "contextless" (b: ^model.Document, block: ^model.Block) -> (number: manual.Number) {
	first := int(block.first)
	text := string(b.text[first:block.end])
	if text == "" || text[0] < '1' || text[0] > '9' {
		return
	}
	if block.kind != .Heading {
		span := model.span_find(b, first)
		if span == b.span_count || int(b.spans[span].first) > first || .Strong not_in b.spans[span].style {
			return
		}
	}
	number, _ = manual.number_read(text)
	if block.kind != .Heading && number.point == 0 {
		return {}
	}
	return
}

@(private = "file")
section_anchor :: proc "contextless" (b: ^model.Document, block: ^model.Block) -> u32 {
	number := section_of(b, block)
	return section_hash(number) if number != {} else 0
}

// No heading has a name such as these.
@(private = "file")
section_hash :: proc "contextless" (number: manual.Number) -> u32 {
	buffer: [24]u8
	return max(checksum.fnv32a_fold(fmt.bprintf(buffer[:], "\x01%i.%i", number.section, number.point)), 1)
}

// Follows a link such as services.md#22.13 to another of our documents. False if it is none.
cited_open :: proc "contextless" (link: string) -> bool {
	buffer: [256]u8 // it goes with the document
	address := string(buffer[:copy(buffer[:], link)])
	file, anchor := address, ""
	for i in 0 ..< len(address) {
		if address[i] == '#' {
			file, anchor = address[:i], address[i + 1:]
			break
		}
	}
	other, ok := manual.document_find(file)
	if !ok || !g_cites.is_ours || other not_in g_cites.others || !strings.ends_fold(file, ".md") {
		return false
	}
	trail, count := g_trail, g_trail_count
	if count == TRAIL_MOST {
		copy(trail[:], trail[1:])
		count -= 1
	}
	trail[count] = {g_cites.own, place_aim()}
	state_end()
	file_open(file_of(other, &g_file))
	g_trail, g_trail_count = trail, count + 1
	d := document()
	if anchor == "" || d.form != .Lines {
		return true
	}
	place: Place
	if _, digits := manual.number_read(anchor); digits == len(anchor) {
		place = section_find(d, anchor)
	} else {
		if i, found := markdown.heading_find(&d.flow, anchor); found {
			place = {i, int(d.flow.blocks[i].first), 0}
		}
	}
	g_note = ""
	if place == {} {
		note_set("that section is not there")
	}
	place_keep(place)
	return true
}

// Back to the document that the last such link was in, where it was. False if there is none.
cited_back :: proc "contextless" () -> bool {
	if g_trail_count == 0 {
		return false
	}
	trail, count := g_trail, g_trail_count - 1
	state_end()
	file_open(file_of(trail[count].document, &g_file))
	g_trail, g_trail_count = trail, count
	g_note = ""
	place_keep(trail[count].place)
	return true
}

// Another document was opened in another way.
cited_forget :: proc "contextless" () {
	g_trail_count = 0
}
