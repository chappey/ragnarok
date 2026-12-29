package read

import "lib:checksum"
import "lib:document/model"
import "lib:document/office"
import "lib:document/pdf"
import "lib:encoding/xml"
import "lib:ipc"
import "lib:strings"
import "lib:text/utf8"
import "lib:ui"

// Texts of office programs. lib:document/office hands out what is in them, and here it becomes blocks.

// Our choices

PLACES_MOST   :: 8192 // that links can lead to
SIGN_MOST     :: 24 // a picture that is smaller, in 1/96 of an inch, is only an ornament of a line
ROW_PICTURES  :: 16 // of one row of a table. They come below it
SPANS_SHOWN   :: 8 // a table with more columns may be a form, whose cells do not stand below each other
HELD_MOST     :: 64 * 1024 // letters of one row. One that is longer goes on in another row
CELLS_MOST    :: 64 // of one row. The last has the rest


@(private = "file")
Spot :: struct {
	hash, at: u32,
}

// A row of a table waits until it is whole: the first lines of all its cells make a row of the book, then the second
// ones, and so on, as many tables have several lines in a cell that belong to those beside them.
@(private = "file")
Held :: struct {
	value: u32,
	kind:  enum u8 {Letter, Line, Link, Link_End, Place},
	style: model.Style,
}

@(private = "file")
Cell :: struct {
	at, end: int, // of `held`
	columns: int, // from the one before
}

@(private = "file")
Reader :: struct {
	d:           ^Document,
	b:           ^Flow,
	tables:      [office.TABLES_MOST]bool, // each is a grid, or only room for paragraphs
	table_count: int,
	grids:       int, // that are open. One in another is a part of its cell
	columns:     int, // of the outer one
	in_row:      bool,
	has_text:    bool, // the last line of this cell
	cells:       [CELLS_MOST]Cell,
	cell_count:  int,
	left:        int, // of the last paragraph
	is_strong:   bool, // a heading in a cell
	is_quote:    bool,
	in_link:     bool,
	note:        [office.NOTE_BYTES]u8, // the number that the next paragraph gets, with a dot
	note_count:  int,
	has_notes:   bool,
	waiting:     [ROW_PICTURES]u32,
	wait_count:  int,
}

@(private = "file")
g_held: [HELD_MOST]Held
@(private = "file")
g_held_count: int
@(private = "file")
g_places: [PLACES_MOST]Spot
@(private = "file")
g_place_count: int

// False with g_wrong if there is nothing to show.
office_load :: proc "contextless" (d: ^Document, files: ^ipc.Files, size: u64, name: string) -> bool {
	is_text := false
	for ending in ([4]string{".docx", ".docm", ".dotx", ".dotm"}) {
		is_text ||= strings.ends_fold(name, ending)
	}
	error: office.Error
	for _ in 0 ..< 2 { // the name says only what to try first
		text: string
		if is_text {
			error, text = word_read(d, files, size)
		} else {
			error, text = workbook_read(d, files, size)
		}
		if error == .None {
			d.is_workbook = !is_text
			break
		}
		wrong_set("Cannot open it: " if error == .Archive else "", text)
		if error != .Not_Document && error != .Not_Workbook {
			break
		}
		is_text = !is_text
	}
	if error == .Not_Document || error == .Not_Workbook {
		return wrong_set("Of office files only texts and workbooks can be read here")
	}
	if error != .None {
		return false
	}
	losses_put(d)
	return true
}

@(private = "file")
word_read :: proc "contextless" (d: ^Document, files: ^ipc.Files, size: u64) -> (error: office.Error, text: string) {
	memory, failed := ipc.memory_try(size_of(office.Document))
	if failed != .None {
		return .Damaged, "There is not enough memory for it"
	}
	defer ipc.memory_free(memory, size_of(office.Document))
	w, b := (^office.Document)(memory), &d.flow
	error = office.document_open(w, size, ipc.fs_fill, files, {office_take, office_drop}, office_watch)
	defer office.document_close(w)
	if error != .None {
		return error, office.error_text(w, error)
	}
	if !links_take(d) {
		return .Damaged, "There is not enough memory for it"
	}
	g_place_count = 0
	r := Reader{d = d, b = b}
	error = office.document_read(w, &r, piece_put)
	if b.block_count == 0 && error != .None && error != .Stopped {
		return error, office.error_text(w, error)
	}
	model.block_end(b)
	b.next = {}
	b.is_cut ||= error == .Too_Long
	b.damaged += 1 if error != .None && error != .Stopped && error != .Too_Long else 0
	for count, extra in w.extras {
		d.extras += {extra} if count > 0 else {}
	}
	pictures_load(d, w)
	return .None, ""
}

// -- Into the book, or into the row that waits --

@(private = "file")
put :: proc "contextless" (r: ^Reader, h: Held) {
	if !r.in_row {
		held_do(r.b, h)
		return
	}
	if r.cell_count == 0 {
		cell_begin(r, 0)
	}
	if g_held_count == HELD_MOST {
		row_flush(r)
		cell_begin(r, 0)
	}
	r.has_text |= h.kind == .Letter && h.value != ' '
	g_held[g_held_count] = h
	g_held_count += 1
	r.cells[r.cell_count - 1].end = g_held_count
}

@(private = "file")
held_do :: proc "contextless" (b: ^model.Document, h: Held) {
	switch h.kind {
	case .Letter: model.char_put(b, rune(h.value), h.style)
	case .Line:   model.break_put(b)
	case .Link: // all of it is known but where it begins, which matters once it is counted
		b.links[h.value].first = u32(b.count)
	case .Link_End: b.links[h.value].end = u32(b.count)
	case .Place:
		if g_place_count < PLACES_MOST {
			g_places[g_place_count] = {h.value, u32(b.count)}
			g_place_count += 1
		}
	}
}

@(private = "file")
cell_begin :: proc "contextless" (r: ^Reader, columns: int) {
	r.has_text = false
	if r.cell_count < CELLS_MOST {
		r.cells[r.cell_count] = {g_held_count, g_held_count, columns}
		r.cell_count += 1
	}
}

@(private = "file")
row_flush :: proc "contextless" (r: ^Reader) {
	b := r.b
	model.block_end(b)
	is_form := r.columns > SPANS_SHOWN && 2 * r.cell_count <= r.columns // most of its cells take several columns
	for cell in r.cells[:r.cell_count if is_form else 0] { // so each stands alone
		b.next = {}
		for h in g_held[cell.at:cell.end] {
			if h.kind == .Line {
				model.block_end(b)
			} else {
				held_do(b, h)
			}
		}
		model.block_end(b)
	}
	for is_more := !is_form; is_more && !b.is_cut; {
		is_more = false
		model.block_end(b)
		b.next = {kind = .Row}
		for &cell in r.cells[:r.cell_count] {
			for _ in 0 ..< cell.columns {
				model.cell_end(b)
			}
			for cell.at < cell.end {
				h := g_held[cell.at]
				cell.at += 1
				if h.kind == .Line {
					break
				}
				held_do(b, h)
			}
			is_more |= cell.at < cell.end
		}
	}
	model.block_end(b)
	r.cell_count, g_held_count, r.has_text = 0, 0, false
}

@(private = "file")
text_put :: proc "contextless" (r: ^Reader, text: string, style: model.Style = {}, is_raw := true) {
	for at := 0; at < len(text); {
		put(r, {value = u32(xml.char_next(text, &at, !is_raw)), style = style})
	}
}

// Ends the block, or the line of a cell.
@(private = "file")
boundary :: proc "contextless" (r: ^Reader) {
	if !r.in_row {
		model.block_end(r.b)
	} else if r.has_text {
		put(r, {kind = .Line})
		r.has_text = false
	}
}

@(private = "file")
piece_put :: proc "contextless" (user_ptr: rawptr, p: ^office.Piece) -> bool {
	r := (^Reader)(user_ptr)
	b := r.b
	switch p.kind {
	case .Paragraph: paragraph_begin(r, p)
	case .Paragraph_End:
		if !r.in_row && !b.is_open && r.left == 0 {
			model.gap_want(b, 1) // an empty one is there for its room
		}
		boundary(r)
	case .Text:
		style: model.Style
		style += {.Strong} if .Strong in p.look || r.is_strong else {}
		style += {.Emphasis} if .Emphasis in p.look else {}
		style += {.Link} if r.in_link else {}
		if p.look & {.Raised, .Lowered} == {} {
			text_put(r, p.text, style, p.is_raw)
			break
		}
		for at := 0; at < len(p.text); {
			put(r, {value = u32(letter_moved(xml.char_next(p.text, &at, !p.is_raw), .Raised in p.look)), style = style})
		}
	case .Break:
		if r.in_row {
			boundary(r)
		} else {
			model.break_put(b)
		}
	case .Table:
		is_grid := p.number > 1
		r.tables[r.table_count] = is_grid
		r.table_count += 1
		if is_grid {
			r.grids += 1
			if r.grids == 1 {
				r.columns = p.number
				model.block_end(b)
				model.gap_want(b, 1)
			}
		}
	case .Table_End:
		r.table_count -= 1
		if r.tables[r.table_count] {
			r.grids -= 1
			if r.grids == 0 {
				model.gap_want(b, 1)
				r.left = 0
			}
		}
	case .Row:
		if r.grids == 1 && r.tables[r.table_count - 1] {
			r.in_row, r.cell_count, g_held_count = true, 0, 0
		}
	case .Row_End:
		if r.grids == 1 && r.tables[r.table_count - 1] {
			row_flush(r)
			b.next = {}
			r.in_row = false
			for index in r.waiting[:r.wait_count] {
				picture_block(r, int(index))
			}
			r.wait_count = 0
		}
		boundary(r)
	case .Cell:
		if r.grids == 1 && r.tables[r.table_count - 1] {
			boundary(r)
			cell_begin(r, p.number if r.columns <= SPANS_SHOWN else min(p.number, 1))
		} else {
			boundary(r)
		}
	case .Link:
		r.in_link = b.link_count < len(b.links)
		if r.in_link {
			link := &b.links[b.link_count]
			link^ = {address = u32(b.address_count)}
			if p.is_inside {
				link.target = text_hash(p.text, p.is_raw)
			}
			for at := 0; at < len(p.text); {
				bytes, count := utf8.encode_rune(xml.char_next(p.text, &at, !p.is_raw))
				if b.address_count + count > len(b.addresses) || int(link.count) + count > office.ADDRESS_BYTES {
					break
				}
				link.count += u32(copy(b.addresses[b.address_count:], bytes[:count]))
				b.address_count += count
			}
			put(r, {kind = .Link, value = u32(b.link_count)})
		}
	case .Link_End: link_end(r)
	case .Place:    put(r, {kind = .Place, value = text_hash(p.text, p.is_raw)})
	case .Note:
		is_new := !r.in_link && b.link_count < len(b.links)
		if is_new {
			b.links[b.link_count] = {target = note_hash(p.text)}
			r.in_link = true
			put(r, {kind = .Link, value = u32(b.link_count)})
		}
		LINK :: model.Style{.Link}
		text_put(r, "[", LINK)
		text_put(r, p.text, LINK)
		text_put(r, "]", LINK)
		if is_new {
			link_end(r)
		}
	case .Note_Text:
		if !r.has_notes {
			r.has_notes = true
			model.block_end(b)
			b.next = {}
			model.rule_put(b)
		}
		model.block_end(b)
		put(r, {kind = .Place, value = note_hash(p.text)})
		r.note_count = copy(r.note[:len(r.note) - 1], p.text)
		r.note_count += copy(r.note[r.note_count:], ".")
	case .Picture: picture_put(r, p)
	}
	return !b.is_cut
}

@(private = "file")
paragraph_begin :: proc "contextless" (r: ^Reader, p: ^office.Piece) {
	b := r.b
	boundary(r)
	r.is_strong, r.is_quote = r.in_row && p.level > 0, false
	note := string(r.note[:r.note_count])
	r.note_count = 0
	if r.in_row {
		marker_put(r, note)
		marker_put(r, "•" if p.number == office.BULLET else p.marker)
		return
	}
	b.next = {}
	left := p.left if p.left > 0 || note == "" else 1
	marker := "" // for the text, as it has no room in front, or that is taken
	if p.is_apart && !(left > 0 && r.left > 0) || (left > 0) != (r.left > 0) {
		model.gap_want(b, 1)
	}
	r.left = left
	switch {
	case p.level > 0:
		b.next.kind, b.next.level = .Heading, u8(min(p.level, 6))
		model.gap_want(b, 1)
		marker = "" if p.number == office.BULLET else p.marker
		r.left = 0
	case p.number == office.BULLET:
		b.next.number = model.BULLET
		b.next.left = u8(min(3 * left, model.LEFT_MOST))
	case p.left > 0:
		columns := 4 if len(p.marker) <= 3 else len(p.marker) + 2
		b.next.left = u8(min(4 * (left - 1) + min(columns, 10), model.LEFT_MOST))
		if len(p.marker) <= len(b.next.marker) {
			b.next.marker_count = u8(copy(b.next.marker[:], p.marker))
		} else {
			marker = p.marker
		}
	case left > 0: // of a note
		b.next.left = 4
		if len(note) <= len(b.next.marker) { // never a part of it, which would be another number
			b.next.marker_count = u8(copy(b.next.marker[:], note))
			note = ""
		}
	}
	if p.is_quote {
		model.quote_indent(&b.next)
	}
	marker_put(r, note)
	marker_put(r, marker)
}

// Into the text, where it can be found and copied
@(private = "file")
marker_put :: proc "contextless" (r: ^Reader, marker: string) {
	if marker != "" {
		text_put(r, marker)
		text_put(r, " ")
	}
}

@(private = "file")
link_end :: proc "contextless" (r: ^Reader) {
	if r.in_link {
		put(r, {kind = .Link_End, value = u32(r.b.link_count)})
		r.b.link_count += 1
	}
	r.in_link = false
}

// Digits that are raised or lowered are letters of their own. All others stay on the line.
@(private = "file")
letter_moved :: proc "contextless" (c: rune, is_raised: bool) -> rune {
	switch {
	case c < '0' || c > '9': return c
	case !is_raised:         return c - '0' + '₀'
	case c == '1':           return '¹'
	case c == '2' || c == '3': return c - '2' + '²'
	}
	return c - '0' + '⁰'
}

// -- Where links lead to --

@(private = "file")
text_hash :: proc "contextless" (text: string, is_raw: bool) -> u32 {
	bytes: [256]u8
	count := 0
	for at := 0; at < len(text); {
		letter, length := utf8.encode_rune(xml.char_next(text, &at, !is_raw))
		if count + length > len(bytes) {
			break
		}
		count += copy(bytes[count:], letter[:length])
	}
	return max(checksum.fnv32a_fold(string(bytes[:count])), 1)
}

// Of a note. No bookmark can have such a name.
@(private = "file")
note_hash :: proc "contextless" (number: string) -> u32 {
	name: [1 + office.NOTE_BYTES]u8
	name[0] = 1
	return max(checksum.fnv32a_fold(string(name[:1 + copy(name[1:], number)])), 1)
}

// Turns the hashes into places of the text, or 0 for none.
@(private = "file")
links_settle :: proc "contextless" (b: ^Flow) {
	for &link in b.links[:b.link_count] {
		wanted := link.target
		link.target = 0
		for place in g_places[:g_place_count if wanted != 0 else 0] {
			if place.hash == wanted {
				link.target = place.at + 1
				break
			}
		}
	}
}

// The link of a book below the mouse
book_link_at :: proc "contextless" (d: ^Document, at: [2]int) -> (target: pdf.Target, uri: string, ok: bool) {
	f := &d.flow
	if f.link_count == 0 {
		return
	}
	letter := flow_hit(f, at.x - book_x(), height_at(at.y), exact = true)
	if letter < 0 {
		return
	}
	for link, i in f.links[:f.link_count] { // in a table they are not in order
		if letter < int(link.first) || letter >= int(link.end) {
			continue
		}
		if link.target > 0 {
			return {kind = .Page, page = int(link.target) - 1}, "", true
		}
		return {kind = .Uri, page = i}, string(f.addresses[link.address:][:link.count]), true
	}
	return
}

// -- Pictures --

@(private = "file")
picture_put :: proc "contextless" (r: ^Reader, p: ^office.Piece) {
	b := r.b
	if p.size.x > 0 && p.size.y > 0 && max(p.size.x, p.size.y) < SIGN_MOST {
		r.d.extras += {.Pictures}
		return
	}
	if p.text == "" || b.picture_count == PICTURES_MOST {
		about: [120]u8
		count := about_take(about[:], p)
		picture_name(r, "Picture elsewhere" if p.text == "" else "Picture", string(about[:count]))
		return
	}
	index := b.picture_count
	b.pictures[index] = {path = p.text, natural = p.size}
	b.picture_count += 1
	b.pictures[index].about_count = about_take(b.pictures[index].about[:], p)
	if !r.in_row {
		picture_block(r, index)
	} else if r.wait_count < ROW_PICTURES {
		r.waiting[r.wait_count] = u32(index)
		r.wait_count += 1
	} else {
		r.d.extras += {.Pictures}
	}
}

@(private = "file")
about_take :: proc "contextless" (into: []u8, p: ^office.Piece) -> (count: int) {
	for at := 0; at < len(p.about); {
		bytes, length := utf8.encode_rune(xml.char_next(p.about, &at, !p.is_raw))
		if count + length > len(into) {
			break
		}
		count += copy(into[count:], bytes[:length])
	}
	return
}

@(private = "file")
picture_name :: proc "contextless" (r: ^Reader, kind, about: string) {
	text_put(r, "[")
	text_put(r, kind)
	text_put(r, ": " if about != "" else "")
	text_put(r, about)
	text_put(r, "]")
}

// It is a block of its own, whose text can be found but is not seen.
@(private = "file")
picture_block :: proc "contextless" (r: ^Reader, index: int) {
	b := r.b
	model.block_end(b)
	kept := b.next
	b.next = {kind = .Picture, number = u32(index), left = kept.left, bars = kept.bars}
	p := &b.pictures[index]
	picture_name(r, "Picture", string(p.about[:p.about_count]))
	model.block_end(b)
	b.next = kept
}

// -- What does not come along --

EXTRA_NAMES :: [?]struct {
	extra: office.Extra,
	name:  string,
}{{.Charts, "charts"}, {.Pictures, "pictures"}, {.Comments, "comments"}, {.Objects, "objects"}, {.Controls, "controls"}, {.Foreign, "files in it"}, {.Headers, "headers and footers"}, {.Notes, "notes after the first 4096"}}
#assert(office.NOTES_MOST == 4096)

// The last lines, as the bar has not always room for all of it.
@(private = "file")
losses_put :: proc "contextless" (d: ^Document) {
	b := &d.flow
	links_settle(b)
	hidden: ui.Phrase
	NAMES := EXTRA_NAMES
	for other in NAMES {
		if other.extra in d.extras {
			ui.phrase_add(&hidden, ", " if hidden.count > 0 else "", other.name)
		}
	}
	if hidden.count == 0 && d.extras & {.Recovered, .Changes, .Equations, .Macros} == {} || b.is_cut {
		return
	}
	b.next = {}
	model.rule_put(b)
	EMPHASIS :: model.Style{.Emphasis}
	r := Reader{d = d, b = b}
	text_put(&r, "The file is damaged. This is what could be recovered, and parts may be missing. " if .Recovered in d.extras else "", EMPHASIS)
	text_put(&r, "Somebody has still to accept or reject changes in it. They are shown as if all were accepted. " if .Changes in d.extras else "", EMPHASIS)
	text_put(&r, "Its equations are written in one line. " if .Equations in d.extras else "", EMPHASIS)
	text_put(&r, "Its macros never run. " if .Macros in d.extras else "", EMPHASIS)
	if hidden.count > 0 {
		text_put(&r, "Not shown here: ", EMPHASIS)
		text_put(&r, ui.phrase_text(&hidden), EMPHASIS)
		text_put(&r, ".", EMPHASIS)
	}
	model.block_end(b)
}