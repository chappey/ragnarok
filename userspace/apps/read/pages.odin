package read

import "lib:document/model"
import "lib:document/pdf"
import "lib:draw"
import "lib:ipc"
import "lib:text/regex"
import "lib:text/utf8"
import "lib:ui/theme"

/*
The pages of a PDF: where each is, in rows of one or two, and the letters and links of those in sight.

lib:document/pdf does one thing at a time. While it draws a page nothing else may ask it, so view_draw only uses what is kept:
the tiles of tiles.odin, and the sheets here.
*/

PAGE_GAP     :: 10 // our choice, pixels: between two pages, whichever way
SPREAD_LEAST :: 48 // our choice: the narrowest window with two pages side by side, in sizes of the text
SHEETS_MOST  :: 9 // one of them is for looking through other pages
SHEET_CHARS  :: 48 * 1024 // our choice. Letters of a page beyond that are not found
LINKS_MOST   :: 256
URI_BYTES    :: 8192
MATCHES_MOST :: 1024 // our choice: of a page

Paged :: struct {
	document: pdf.Document,
	count:    int,
	sizes:    [][2]f32, // points
	scales:   []f32, // pixels for one, of each page
	tops:     []int, // of the row that each is in, and one more, for the end
	// What those are for
	area:     [2]int,
	fit:      Fit,
	percent:  int,
	spread:   Spread,
}

// How many pages are side by side
Spread :: enum u8 {
	Single,
	Covered, // two, but the first page is alone on the right, so odd pages are there, as in a bound book
	Even, // two, from the first page on
}

Fit :: enum u8 {
	Width,
	Page,
	None, // but `percent`
}

Sheet :: struct {
	version:    u32, // 0: empty
	page:       int,
	chars:      []pdf.Char,
	count:      int,
	links:      [LINKS_MOST]struct {
		box:         pdf.Box,
		target:      pdf.Target,
		first, count: int, // of `uris`
	},
	link_count: int,
	uris:       [URI_BYTES]u8,
	marked:     u32, // the pattern that `matches` are of
	matches:    [MATCHES_MOST][2]int, // letters
	match_count: int,
	used:       u64,
}

g_sheet: [SHEETS_MOST]Sheet
g_letters_wait: bool // for the keys: reading the letters of a page ends when one comes
g_letters_stopped: bool // so that has happened
g_text: [SHEET_CHARS * 4]u8 // the letters of a page for a search

// -- Loading --

paged_load :: proc "contextless" (d: ^Document, files: ^ipc.Files, size: u64) -> bool {
	SMALL :: 8 << 20 // our choice: files up to that size try with half of the memory
	p := &d.paged
	if size > u64(ipc.memory_most()) {
		return wrong_set("The file is too large")
	}
	need := int(size) + pdf.MEMORY_BYTES_GOOD
	if !memory_fits(need) {
		if !memory_fits(need - tiles_bytes()) {
			return wrong_set("There is not enough memory for it")
		}
		tiles_drop() // what is on the screen stays there
	}
	bytes := piece_take(d, int(size))
	if bytes == nil {
		return wrong_set("The file is too large")
	}
	count, error := ipc.fs_load(files, bytes[:size])
	if error != .None {
		return wrong_set(ipc.fs_error_text(error))
	}
	d.mark = bytes_mark(bytes[:count])
	trouble := pdf.Error.Too_Large
	for room := pdf.MEMORY_BYTES_GOOD / 2 if size <= SMALL else pdf.MEMORY_BYTES_GOOD; room <= pdf.MEMORY_BYTES_GOOD && trouble == .Too_Large; room *= 2 {
		memory := piece_take(d, room)
		if memory == nil {
			return wrong_set("There is not enough memory for it")
		}
		if trouble = pdf.open(&p.document, bytes[:count], memory[:room]); trouble != .None {
			piece_drop(d)
		}
	}
	if trouble != .None {
		return wrong_set(pdf.error_text(trouble))
	}
	p.count = pdf.page_count(&p.document)
	sizes := ([^][2]f32)(piece_take(d, p.count * size_of([2]f32)))
	scales := ([^]f32)(piece_take(d, p.count * size_of(f32)))
	tops := ([^]int)(piece_take(d, (p.count + 1) * size_of(int)))
	titles := piece_take(d, TITLE_BYTES)
	if sizes == nil || scales == nil || tops == nil || titles == nil {
		return wrong_set("There is not enough memory for it")
	}
	p.sizes, p.scales, p.tops = sizes[:p.count], scales[:p.count], tops[:p.count + 1]
	for &s, i in p.sizes {
		s = pdf.page_size(&p.document, i)
		s = {max(s.x, 1), max(s.y, 1)}
	}
	d.titles = titles[:TITLE_BYTES]
	used := 0
	outline := pdf.outline_begin(&p.document)
	for d.outline_count < OUTLINE_MOST {
		entry := pdf.outline_next(&p.document, &outline, d.titles[used:]) or_break
		length := copy(d.titles[used:], entry.title)
		e := &d.outline[d.outline_count]
		e^ = {{-1, 0, 0}, u32(used), u32(length), min(entry.level, 8)}
		if entry.target.kind == .Page {
			e.place = target_place(entry.target)
		}
		used += length
		d.outline_count += 1
	}
	d.form = .Pages
	return true
}

target_place :: proc "contextless" (t: pdf.Target) -> Place {
	if document().form == .Lines { // it is a byte of the text there
		return {model.block_find(&document().flow, t.page), t.page, 0}
	}
	return {t.page, 0, max(t.y - 8, 0) if t.has_y else 0}
}

// -- Where the pages are --

// What the user wishes, as far as the window has room for it.
spread_fit :: proc "contextless" (p: ^Paged, width: int) -> Spread {
	if !g_dual || p.count < 2 || width < SPREAD_LEAST * int(ipc.window_text_size()) {
		return .Single
	}
	return .Covered if g_cover && p.count > 2 else .Even // of two pages none is a cover
}

// The first page of the row that a page is in.
row_first :: proc "contextless" (p: ^Paged, page: int) -> int {
	switch p.spread {
	case .Single:
	case .Covered: return page if page & 1 == 1 else max(page - 1, 0)
	case .Even:    return page &~ 1
	}
	return page
}

// The page behind the last one of that row
row_end :: proc "contextless" (p: ^Paged, page: int) -> int {
	first := row_first(p, page)
	is_alone := p.spread == .Single || p.spread == .Covered && first == 0
	return min(first + (1 if is_alone else 2), p.count)
}

// True if they are at other places now. Both pages of a row have the same scale, and one that is alone in a row for
// two is no larger than if it had another like it beside it.
paged_settle :: proc "contextless" (p: ^Paged, area: [2]int, fit: Fit, percent: int) -> bool {
	spread := spread_fit(p, area.x)
	if p.area == area && p.fit == fit && (p.percent == percent || fit != .None) && p.spread == spread {
		return false
	}
	p.area, p.fit, p.percent, p.spread = area, fit, percent, spread
	at := 0
	for first := 0; first < p.count; {
		end := row_end(p, first)
		size := p.sizes[first]
		gap := 0
		if spread != .Single {
			other := p.sizes[end - 1]
			size = {size.x + other.x, max(size.y, other.y)}
			gap = PAGE_GAP
		}
		wide, high := f32(max(area.x - 2 - gap, 16)) / size.x, f32(max(area.y, 16)) / size.y
		scale := POINT_PIXELS * f32(percent) / 100
		switch fit {
		case .Width: scale = wide
		case .Page:  scale = min(wide, high)
		case .None:
		}
		height := 0
		for page in first ..< end {
			p.scales[page] = clamp(scale, 0.02, SCALE_MOST)
			p.tops[page] = at
			height = max(height, page_pixels(p, page).y)
		}
		at += height + PAGE_GAP
		first = end
	}
	p.tops[p.count] = at
	return true
}

page_pixels :: proc "contextless" (p: ^Paged, page: int) -> [2]int {
	size := p.sizes[page] * p.scales[page]
	return {int(size.x + 0.5), int(size.y + 0.5)}
}

// The last page that begins at a height or above it.
page_at :: proc "contextless" (p: ^Paged, y: int) -> int {
	low, high := 0, p.count - 1
	for low < high {
		middle := (low + high + 1) / 2
		if p.tops[middle] > y {
			high = middle - 1
		} else {
			low = middle
		}
	}
	return low
}

// Where a page begins in its row, and how wide that is.
row_place :: proc "contextless" (p: ^Paged, page: int) -> (left, width: int) {
	first, end := row_first(p, page), row_end(p, page)
	a := page_pixels(p, first).x
	if p.spread == .Single {
		return 0, a
	}
	is_right := page > first || p.spread == .Covered && first == 0
	return a + PAGE_GAP if is_right else 0, a + PAGE_GAP + page_pixels(p, end - 1).x
}

// Where a page is in the window now.
page_rect :: proc "contextless" (p: ^Paged, page: int) -> draw.Rect {
	size := page_pixels(p, page)
	left, width := row_place(p, page)
	return {g_area.x + (g_area.w - width) / 2 - pan_of(width) + left, page_y(p.tops[page]), size.x, size.y}
}

// The page at a point of the window, or the nearest one of that row.
page_under :: proc "contextless" (p: ^Paged, at: [2]int) -> int {
	page := page_at(p, clamp(height_at(at.y), 0, max(p.tops[p.count] - 1, 0)))
	first := row_first(p, page)
	return first if at.x < page_rect(p, page).x - PAGE_GAP / 2 else page
}

// A box of a page in the window.
box_rect :: proc "contextless" (p: ^Paged, page: int, r: draw.Rect, box: pdf.Box) -> draw.Rect {
	s := p.scales[page]
	x, y := r.x + int(box.x0 * s), r.y + int(box.y0 * s)
	return {x, y, max(r.x + int(box.x1 * s + 0.999) - x, 1), max(r.y + int(box.y1 * s + 0.999) - y, 1)}
}

// -- Letters and links --

sheet_find :: proc "contextless" (d: ^Document, page: int) -> ^Sheet {
	for &s in g_sheet[1:] {
		if s.version == d.version && s.page == page {
			return &s
		}
	}
	return nil
}

@(private = "file")
sheet_fill :: proc "contextless" (d: ^Document, s: ^Sheet, page: int) -> bool {
	if s.chars == nil {
		bytes := SHEET_CHARS * size_of(pdf.Char)
		if !memory_fits(bytes) {
			return false
		}
		g_taken += bytes
		s.chars = ([^]pdf.Char)(ipc.memory_new(bytes))[:SHEET_CHARS]
	}
	s.version, s.page, s.link_count, s.marked, s.match_count = d.version, page, 0, 0, 0
	error: pdf.Error // of others, what there is of it counts
	s.count, error = pdf.page_text(&d.paged.document, page, s.chars, letters_stop if g_letters_wait else nil)
	if error == .Stopped {
		s.version, g_letters_stopped = 0, true
		return false
	}
	return true
}

// The letters of a page in sight. Not while a page is being drawn.
sheet_get :: proc "contextless" (d: ^Document, page: int) -> ^Sheet {
	if s := sheet_find(d, page); s != nil {
		return s
	}
	s := &g_sheet[1]
	for &other in g_sheet[1:] {
		if other.used < s.used {
			s = &other
		}
	}
	if !sheet_fill(d, s, page) {
		return nil
	}
	s.used = g_pictures
	used := 0
	links := pdf.links_begin(&d.paged.document, page)
	defer pdf.links_end(&links)
	for s.link_count < LINKS_MOST {
		link := pdf.link_next(&d.paged.document, &links, s.uris[used:]) or_break
		length := copy(s.uris[used:], link.uri)
		s.links[s.link_count] = {link.box, link.target, used, length}
		s.link_count += 1
		used += length
	}
	return s
}

// Reads the letters of a page in sight, or marks what the search looks for. False if all is done.
sheets_step :: proc "contextless" () -> bool {
	d := document()
	if d.form != .Pages || g_area.h <= 0 {
		return false
	}
	p := &d.paged
	first := row_first(p, page_at(p, view_top()))
	last := min(page_at(p, view_top() + g_area.h - 1), first + SHEETS_MOST - 2)
	for page in first ..= last {
		s := sheet_find(d, page)
		if s == nil {
			return sheet_get(d, page) != nil || g_letters_stopped
		}
		if g_marking && s.marked != g_pattern_number {
			sheet_mark(s)
			return true
		}
	}
	return false
}

// Finds all matches of a page. The end of a line counts as a blank.
@(private = "file")
sheet_mark :: proc "contextless" (s: ^Sheet) {
	s.marked, s.match_count = g_pattern_number, 0
	size := 0
	for c in s.chars[:s.count] {
		bytes, count := utf8.encode_rune(' ' if c.letter == '\n' else c.letter)
		size += copy(g_text[size:], bytes[:count])
	}
	text := g_text[:size]
	byte, char := 0, 0
	char_of :: proc "contextless" (text: []u8, byte, char: ^int, to: int) -> int {
		for byte^ < to {
			byte^ += 1
			for byte^ < len(text) && text[byte^] & 0xC0 == 0x80 {
				byte^ += 1
			}
			char^ += 1
		}
		return char^
	}
	for next := 0; s.match_count < MATCHES_MOST; {
		match := regex.find(&g_pattern, &g_machine, text, next) or_break
		next = regex.after(text, match)
		if match[1] > match[0] {
			first := char_of(text, &byte, &char, int(match[0]))
			s.matches[s.match_count] = {first, char_of(text, &byte, &char, int(match[1]))}
			s.match_count += 1
		}
	}
}

// All matches of any page. Not ok: the user wants something else first, so ask again.
page_matches :: proc "contextless" (d: ^Document, page: int) -> (matches: [][2]int, ok: bool) {
	s := sheet_find(d, page)
	if s == nil {
		s = &g_sheet[0]
		if (s.version != d.version || s.page != page) && !sheet_fill(d, s, page) {
			return nil, !g_letters_stopped
		}
	}
	if s.marked != g_pattern_number {
		sheet_mark(s)
	}
	return s.matches[:s.match_count], true
}

// Its letters, wherever they are kept.
page_chars :: proc "contextless" (d: ^Document, page: int) -> []pdf.Char {
	s := sheet_find(d, page)
	if s == nil {
		s = &g_sheet[0]
		if (s.version != d.version || s.page != page) && !sheet_fill(d, s, page) {
			return nil
		}
	}
	return s.chars[:s.count]
}

// Colors letters as a pen would, those next to each other in one go. A `frame` goes around each of these.
chars_tint :: proc "contextless" (to: draw.Surface, p: ^Paged, s: ^Sheet, r: draw.Rect, first, end: int, color, part: u32, frame := false) {
	put :: proc "contextless" (to: draw.Surface, r: draw.Rect, color, part: u32, frame: bool) {
		tint(to, r, color, part)
		if frame {
			draw.stroke(to, draw.inset(r, -theme.BORDER_SIZE), theme.BORDER_SIZE, theme.ACCENT)
		}
	}
	all: pdf.Box
	is_open := false
	for c in s.chars[first:min(end, s.count)] {
		b := c.box
		if c.letter == '\n' || b.x1 <= b.x0 || b.y1 <= b.y0 {
			continue
		}
		if is_open {
			high := min(all.y1, b.y1) - max(all.y0, b.y0)
			if high * 2 > min(all.y1 - all.y0, b.y1 - b.y0) && b.x0 < all.x1 + (b.y1 - b.y0) && b.x1 > all.x0 {
				all = {min(all.x0, b.x0), min(all.y0, b.y0), max(all.x1, b.x1), max(all.y1, b.y1)}
				continue
			}
			put(to, box_rect(p, s.page, r, all), color, part, frame)
		}
		all, is_open = b, true
	}
	if is_open {
		put(to, box_rect(p, s.page, r, all), color, part, frame)
	}
}

// The letter nearest to a point of the window, or the place behind it.
pages_hit :: proc "contextless" (at: [2]int) -> Caret {
	d := document()
	p := &d.paged
	page := page_under(p, at)
	s := sheet_get(d, page)
	if s == nil {
		return {page, 0}
	}
	r := page_rect(p, page)
	x, y := f32(at.x - r.x) / p.scales[page], f32(at.y - r.y) / p.scales[page]
	best, place := max(f32), 0
	for c, i in s.chars[:s.count] {
		b := c.box
		if c.letter == '\n' || b.x1 <= b.x0 {
			continue
		}
		away := max(b.x0 - x, x - b.x1, 0) + 4 * max(b.y0 - y, y - b.y1, 0) // a line is nearer than the next one
		if away < best {
			best, place = away, i + int(x > (b.x0 + b.x1) / 2)
		}
	}
	return {page, place}
}

// The link at a point of the window. Only for pages whose links are known.
link_at :: proc "contextless" (at: [2]int) -> (target: pdf.Target, uri: string, ok: bool) {
	d := document()
	if d.form == .None || !draw.contains(g_area, at) {
		return
	}
	if d.form == .Lines {
		return book_link_at(d, at)
	}
	p := &d.paged
	page := page_under(p, at)
	s := sheet_find(d, page)
	if s == nil {
		return
	}
	r := page_rect(p, page)
	for &link in s.links[:s.link_count] {
		if draw.contains(box_rect(p, page, r, link.box), at) {
			return link.target, string(s.uris[link.first:][:link.count]), true
		}
	}
	return
}