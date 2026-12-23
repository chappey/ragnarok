package read

import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:pattern"
import "lib:pdf"
import "lib:theme"

/*
The pages of a PDF, one below the other. A page is drawn into tiles: all of it into one if it has room there, or else
one for each strip of it. That happens a tile at a time between two looks at the keys, and what is not drawn yet
shows an old tile of that page, stretched, or an empty page.

lib:pdf does one thing at a time. While it draws a page nothing else may ask it, so view_draw only uses what is kept
here: the tiles, and for each page in sight its letters and links.
*/

TILE_PIXELS :: 5 << 19 // our choice: a page of A4 with 1360 columns
TILES_MOST  :: 5
PAGE_GAP    :: 10 // our choice, pixels
SHEETS_MOST :: 5 // one of them is for looking through other pages
SHEET_CHARS :: 48 * 1024 // our choice. Letters of a page beyond that are not found
LINKS_MOST  :: 256
URI_BYTES   :: 8192
MATCHES_MOST :: 256

Paged :: struct {
	document: pdf.Document,
	count:    int,
	sizes:    [][2]f32, // points
	scales:   []f32, // pixels for one, of each page
	tops:     []int, // and one more, for the end
	// What those are for
	area:     [2]int,
	fit:      Fit,
	percent:  int,
}

Fit :: enum u8 {
	Width,
	Page,
	None, // but `percent`
}

Tile :: struct {
	pixels:        [^]u32,
	is_ready:      bool,
	is_dark:       bool,
	version:       u32,
	page:          int,
	top:           int, // the first row of the page that it has
	width, height: int,
	scale:         f32,
	used:          u64, // the picture that it was last seen in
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

g_tile: [TILES_MOST]Tile
g_sheet: [SHEETS_MOST]Sheet
g_work: []u8 // for drawing a page
g_pictures: u64 // that were made of the window
g_pdf_fonts: pdf.Fonts
g_text: [SHEET_CHARS * 4]u8 // the letters of a page for a search
g_drawing: ^Tile

// -- Loading --

paged_load :: proc "contextless" (d: ^Document, files: ^ipc.Files, size: u64) -> bool {
	SMALL :: 8 << 20 // our choice: files up to that size try with half of the memory
	p := &d.paged
	if size > MEMORY_MOST {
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
	return {t.page, 0, max(t.y - 8, 0) if t.has_y else 0}
}

// Drawing needs memory and fonts, which nobody pays for who reads a text.
@(private = "file")
render_open :: proc "contextless" () -> bool {
	if g_pdf_fonts.sans == nil {
		g_pdf_fonts = {ipc.font_request(.Sans), ipc.font_request(.Serif), ipc.font_request(.Mono)}
	}
	if len(g_work) == 0 {
		bytes := pdf.RENDER_BYTES_GOOD if memory_fits(pdf.RENDER_BYTES_GOOD + TILE_PIXELS * size_of(u32)) else pdf.RENDER_BYTES_LEAST
		if !memory_fits(bytes) {
			return false
		}
		g_work = ipc.memory_new(bytes)[:bytes]
		g_taken += bytes
	}
	return true
}

@(private = "file")
tiles_bytes :: proc "contextless" () -> (bytes: int) {
	for &t in g_tile {
		bytes += TILE_PIXELS * size_of(u32) if t.pixels != nil else 0
	}
	return bytes + len(g_work)
}

tiles_drop :: proc "contextless" () {
	for &t in g_tile {
		if t.pixels != nil {
			ipc.memory_free(([^]u8)(t.pixels), TILE_PIXELS * size_of(u32))
			g_taken -= TILE_PIXELS * size_of(u32)
		}
		t = {}
	}
	if len(g_work) > 0 {
		ipc.memory_free(raw_data(g_work), len(g_work))
		g_taken -= len(g_work)
		g_work = nil
	}
}

// -- Where the pages are --

// True if they are at other places now.
paged_settle :: proc "contextless" (p: ^Paged, area: [2]int, fit: Fit, percent: int) -> bool {
	if p.area == area && p.fit == fit && (p.percent == percent || fit != .None) {
		return false
	}
	p.area, p.fit, p.percent = area, fit, percent
	at := 0
	for size, i in p.sizes {
		wide, high := f32(max(area.x - 2, 16)) / size.x, f32(max(area.y, 16)) / size.y
		scale := POINT_PIXELS * f32(percent) / 100
		switch fit {
		case .Width: scale = wide
		case .Page:  scale = min(wide, high)
		case .None:
		}
		p.scales[i] = clamp(scale, 0.02, SCALE_MOST)
		p.tops[i] = at
		at += int(size.y * p.scales[i] + 0.5) + PAGE_GAP
	}
	p.tops[p.count] = at
	return true
}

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

// Where a page is in the window now.
page_rect :: proc "contextless" (p: ^Paged, page: int) -> draw.Rect {
	size := p.sizes[page] * p.scales[page]
	w, h := int(size.x + 0.5), int(size.y + 0.5)
	return {g_area.x + (g_area.w - w) / 2 - pan_of(w), page_y(p.tops[page]), w, h}
}

// A box of a page in the window.
box_rect :: proc "contextless" (p: ^Paged, page: int, r: draw.Rect, box: pdf.Box) -> draw.Rect {
	s := p.scales[page]
	x, y := r.x + int(box.x0 * s), r.y + int(box.y0 * s)
	return {x, y, max(r.x + int(box.x1 * s + 0.999) - x, 1), max(r.y + int(box.y1 * s + 0.999) - y, 1)}
}

// -- Showing them --

@(private = "file")
rows_most :: proc "contextless" (width: int) -> int {
	return max(TILE_PIXELS / max(width, 1), 1)
}

pages_draw :: proc "contextless" (to: draw.Surface) {
	d := document()
	p := &d.paged
	g_pictures += 1
	for page in page_at(p, view_top()) ..< p.count {
		r := page_rect(p, page)
		if r.y >= to.clip.y + to.clip.h {
			break
		}
		page_draw(to, d, page, r)
		sheet := sheet_find(d, page)
		if sheet == nil {
			continue
		}
		sheet.used = g_pictures
		if g_marking && sheet.marked == g_pattern_number {
			for m in sheet.matches[:sheet.match_count] {
				is_found := g_found.unit == page && g_found.at == m[0]
				chars_tint(to, p, sheet, r, m[0], m[1], 0xFF8000 if is_found else 0xFFD000, 120 if is_found else 90)
			}
		}
		if first, end := selection_range(page, sheet.count); first < end {
			chars_tint(to, p, sheet, r, first, end, theme.ACCENT, 90)
		}
	}
}

@(private = "file")
page_draw :: proc "contextless" (to: draw.Surface, d: ^Document, page: int, r: draw.Rect) {
	scale := d.paged.scales[page]
	rows := rows_most(r.w)
	for top := 0; top < r.h; top += rows {
		strip := draw.Rect{r.x, r.y + top, r.w, min(rows, r.h - top)}
		if draw.is_empty(draw.intersect(strip, to.clip)) {
			continue
		}
		if t := tile_find(d, page, top, scale); t != nil {
			t.used = g_pictures
			draw.blit(to, strip.x, strip.y, draw.surface(t.pixels, t.width, t.width, t.height), {0, 0, t.width, t.height})
			continue
		}
		draw.fill(to, strip, 0x000000 if g_dark else 0xFFFFFF)
		for &t in g_tile {
			if t.is_ready && t.page == page && t.is_dark == g_dark {
				// Of the old tile, where it would be now
				grown := scale / t.scale
				place := draw.Rect{r.x, r.y + int(f32(t.top) * grown), r.w, int(f32(t.height) * grown + 0.5)}
				draw.stretch(draw.clipped(to, strip), place, draw.surface(t.pixels, t.width, t.width, t.height), {0, 0, t.width, t.height})
			}
		}
	}
}

@(private = "file")
tile_find :: proc "contextless" (d: ^Document, page, top: int, scale: f32) -> ^Tile {
	for &t in g_tile {
		if t.is_ready && t.page == page && t.top == top && t.scale == scale && t.version == d.version && t.is_dark == g_dark {
			return &t
		}
	}
	return nil
}

// Draws one tile that is in sight, or else on a page beside those. False if there is nothing to do.
tiles_step :: proc "contextless" () -> bool {
	d := document()
	if d.form != .Pages || g_area.h <= 0 {
		return false
	}
	p := &d.paged
	first := page_at(p, view_top())
	last := page_at(p, view_top() + g_area.h - 1)
	for page in first ..= last {
		r := page_rect(p, page)
		rows := rows_most(r.w)
		for top := 0; top < r.h; top += rows {
			strip := draw.Rect{r.x, r.y + top, r.w, min(rows, r.h - top)}
			if !draw.is_empty(draw.intersect(strip, g_area)) && tile_find(d, page, top, p.scales[page]) == nil {
				return tile_draw(d, page, top, is_needed = true)
			}
		}
	}
	for page in ([2]int{last + 1, first - 1}) {
		if page < 0 || page >= p.count {
			continue
		}
		r := page_rect(p, page)
		rows := rows_most(r.w)
		top := 0 if page > last else (r.h - 1) / rows * rows
		if tile_find(d, page, top, p.scales[page]) == nil {
			return tile_draw(d, page, top, is_needed = false)
		}
	}
	return false
}

@(private = "file")
tile_draw :: proc "contextless" (d: ^Document, page, top: int, is_needed: bool) -> bool {
	if !render_open() {
		g_message = "There is not enough memory for the pages"
		return false
	}
	// The one that was not seen for the longest time, but none that is on the screen
	chosen: ^Tile
	for &t in g_tile {
		if t.pixels == nil {
			if memory_fits(TILE_PIXELS * size_of(u32)) {
				t.pixels = ([^]u32)(ipc.memory_new(TILE_PIXELS * size_of(u32)))
				g_taken += TILE_PIXELS * size_of(u32)
				chosen = &t
				break
			}
			continue
		}
		if (t.used < g_pictures || !t.is_ready) && (chosen == nil || t.used < chosen.used) {
			chosen = &t
		}
	}
	if chosen == nil {
		return false
	}
	p := &d.paged
	r := page_rect(p, page)
	t := chosen
	t.is_ready = false
	t.page, t.top, t.width, t.height = page, top, r.w, min(rows_most(r.w), r.h - top)
	t.scale, t.version, t.is_dark, t.used = p.scales[page], d.version, g_dark, 0
	if t.width > TILE_PIXELS {
		return false
	}
	draw.fill(draw.surface(t.pixels, t.width, t.width, t.height), {0, 0, t.width, t.height}, 0xFFFFFF)
	g_drawing = t
	error := pdf.page_render(&p.document, page, draw.surface(t.pixels, t.width, t.width, t.height), {0, -top}, t.scale, &g_pdf_fonts, g_work, meanwhile, nil)
	g_drawing = nil
	if error == .Stopped {
		return true
	}
	if error != .None && is_needed {
		g_message = pdf.error_text(error)
	}
	if t.is_dark {
		inverted(t.pixels[:t.width * t.height])
	}
	t.is_ready = true
	t.used = g_pictures - 1 if !is_needed else g_pictures
	return true
}

// Whether what is being drawn is still near what is in sight.
drawing_is_wanted :: proc "contextless" () -> bool {
	t := g_drawing
	d := document()
	if t == nil || t.version != d.version || t.page >= d.paged.count || t.scale != d.paged.scales[t.page] || t.is_dark != g_dark {
		return false
	}
	r := page_rect(&d.paged, t.page)
	return r.y + t.top < g_area.y + 2 * g_area.h && r.y + t.top + t.height > g_area.y - g_area.h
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
	s.count, _ = pdf.page_text(&d.paged.document, page, s.chars) // what there is of it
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
	at, used := 0, 0
	for s.link_count < LINKS_MOST {
		link := pdf.link_next(&d.paged.document, page, &at, s.uris[used:]) or_break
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
	last := min(page_at(p, view_top() + g_area.h - 1), page_at(p, view_top()) + SHEETS_MOST - 2)
	for page in page_at(p, view_top()) ..= last {
		s := sheet_find(d, page)
		if s == nil {
			return sheet_get(d, page) != nil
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
		bytes, count := fmt.utf8_put(' ' if c.letter == '\n' else c.letter)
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
		match := pattern.find(&g_pattern, &g_machine, text, next) or_break
		next = pattern.after(text, match)
		if match[1] > match[0] {
			first := char_of(text, &byte, &char, int(match[0]))
			s.matches[s.match_count] = {first, char_of(text, &byte, &char, int(match[1]))}
			s.match_count += 1
		}
	}
}

// All matches of any page.
page_matches :: proc "contextless" (d: ^Document, page: int) -> [][2]int {
	s := sheet_find(d, page)
	if s == nil {
		s = &g_sheet[0]
		if (s.version != d.version || s.page != page) && !sheet_fill(d, s, page) {
			return nil
		}
	}
	if s.marked != g_pattern_number {
		sheet_mark(s)
	}
	return s.matches[:s.match_count]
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

// Colors letters as a pen would, those next to each other in one go.
@(private = "file")
chars_tint :: proc "contextless" (to: draw.Surface, p: ^Paged, s: ^Sheet, r: draw.Rect, first, end: int, color, part: u32) {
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
			tint(to, box_rect(p, s.page, r, all), color, part)
		}
		all, is_open = b, true
	}
	if is_open {
		tint(to, box_rect(p, s.page, r, all), color, part)
	}
}

// The letter nearest to a point of the window, or the place behind it.
pages_hit :: proc "contextless" (at: [2]int) -> Caret {
	d := document()
	p := &d.paged
	page := page_at(p, clamp(at.y - g_area.y + view_top(), 0, max(p.tops[p.count] - 1, 0)))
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
	if d.form != .Pages || !draw.contains(g_area, at) {
		return
	}
	p := &d.paged
	page := page_at(p, clamp(at.y - g_area.y + view_top(), 0, max(p.tops[p.count] - 1, 0)))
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