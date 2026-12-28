package read

import "lib:document/pdf"
import "lib:draw"
import "lib:ipc"
import "lib:ui/theme"

/*
What was drawn of the pages of a PDF. A page is one tile if it has room there, or else one for each strip of it. Tiles
are drawn one at a time between two looks at the keys, and what is not drawn yet shows an old tile of that page,
stretched, or an empty page.

The memory is in slabs, each cut into as many tiles of one size as there is room for. So a page at a small zoom, or the
small picture of one in the overview, takes no more than it needs, and all of them share one limit.
*/

TILE_PIXELS :: 5 << 19 // our choice, of a slab: a page of A4 with 1360 columns
TILES_MOST  :: 64 // our choice: in a slab
SLABS_KEPT  :: 5 // our choice
SLABS_MOST  :: 8 // if all of what is on the screen has no room in those

Tile :: struct {
	pixels:        [^]u32,
	is_ready:      bool,
	is_dark:       bool,
	version:       u32,
	page:          int,
	top:           int, // the first row of the page that it has
	width, height: int,
	scale:         f32,
	used:          u64, // the picture that it was last needed in
}

Slab :: struct {
	pixels: [^]u32, // nil: there is none
	split:  int, // into so many tiles: a power of two
	tiles:  [TILES_MOST]Tile,
}

g_slab: [SLABS_MOST]Slab
g_work: []u8 // for drawing a page
g_pictures: u64 // that were made of the window
g_pdf_fonts: pdf.Fonts
g_drawing: ^Tile

// -- Memory --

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

tiles_bytes :: proc "contextless" () -> (bytes: int) {
	for &s in g_slab {
		bytes += TILE_PIXELS * size_of(u32) if s.pixels != nil else 0
	}
	return bytes + len(g_work)
}

tiles_drop :: proc "contextless" () {
	for &s in g_slab {
		if s.pixels != nil {
			ipc.memory_free(([^]u8)(s.pixels), TILE_PIXELS * size_of(u32))
			g_taken -= TILE_PIXELS * size_of(u32)
		}
		s = {}
	}
	if len(g_work) > 0 {
		ipc.memory_free(raw_data(g_work), len(g_work))
		g_taken -= len(g_work)
		g_work = nil
	}
}

// Another file has other pages, so none of these can stand in for them.
tiles_forget :: proc "contextless" () {
	for &s in g_slab {
		for &t in s.tiles[:s.split] {
			t.is_ready = false
		}
	}
}

// Into how many tiles a slab is cut for a page of that size
@(private = "file")
split_of :: proc "contextless" (size: [2]int) -> int {
	split := 1
	for split < TILES_MOST && size.x * size.y <= TILE_PIXELS / (2 * split) {
		split *= 2
	}
	return split
}

// The rows of a page that one tile has: all, or as many as there is room for.
@(private = "file")
rows_of :: proc "contextless" (size: [2]int) -> int {
	return max(size.y if size.x * size.y <= TILE_PIXELS else TILE_PIXELS / max(size.x, 1), 1)
}

@(private = "file")
slab_cut :: proc "contextless" (s: ^Slab, split: int) -> ^Tile {
	s.split = split
	for &t, i in s.tiles[:split] {
		t = {pixels = s.pixels[TILE_PIXELS / split * i:]}
	}
	return &s.tiles[0]
}

@(private = "file")
slab_new :: proc "contextless" (split: int) -> ^Tile {
	for &s in g_slab {
		if s.pixels == nil && memory_fits(TILE_PIXELS * size_of(u32)) {
			s.pixels = ([^]u32)(ipc.memory_new(TILE_PIXELS * size_of(u32)))
			g_taken += TILE_PIXELS * size_of(u32)
			return slab_cut(&s, split)
		}
	}
	return nil
}

// A place for a tile: a free one, then new memory, then what was not needed for the longest time. Nothing that this
// picture needs goes for it, so it can be nil.
@(private = "file")
tile_take :: proc "contextless" (split: int, is_needed: bool) -> ^Tile {
	count := 0
	tile: ^Tile
	slab: ^Slab
	oldest := g_pictures
	for &s in g_slab {
		if s.pixels == nil {
			continue
		}
		count += 1
		newest := u64(0)
		for &t in s.tiles[:s.split] {
			used := t.used if t.is_ready else 0
			newest = max(newest, used)
			if s.split == split && used < oldest {
				tile, slab, oldest = &t, nil, used
			}
		}
		if s.split != split && newest < oldest {
			tile, slab, oldest = nil, &s, newest
		}
	}
	if count < SLABS_KEPT && !(tile != nil && oldest == 0) {
		if new := slab_new(split); new != nil {
			return new
		}
	}
	if slab != nil {
		return slab_cut(slab, split)
	}
	if tile == nil && is_needed {
		return slab_new(split)
	}
	return tile
}

@(private = "file")
tile_find :: proc "contextless" (d: ^Document, page, top: int, scale: f32) -> ^Tile {
	for &s in g_slab {
		for &t in s.tiles[:s.split] {
			if t.is_ready && t.page == page && t.top == top && t.scale == scale && t.version == d.version && t.is_dark == g_dark {
				return &t
			}
		}
	}
	return nil
}

// -- Showing them --

pages_draw :: proc "contextless" (to: draw.Surface) {
	d := document()
	p := &d.paged
	g_pictures += 1
	for page in row_first(p, page_at(p, view_top())) ..< p.count {
		r := page_rect(p, page)
		if r.y >= to.clip.y + to.clip.h {
			break
		}
		page_draw(to, d, page, r, p.scales[page])
		draw.stroke(to, draw.inset(r, -theme.BORDER_SIZE), theme.BORDER_SIZE, theme.BORDER) // white on white has no end
		sheet := sheet_find(d, page)
		if sheet == nil {
			continue
		}
		sheet.used = g_pictures
		if g_marking && sheet.marked == g_pattern_number {
			for m in sheet.matches[:sheet.match_count] {
				is_found := g_found.unit == page && g_found.at == m[0]
				chars_tint(to, p, sheet, r, m[0], m[1], theme.WARN, 130 if is_found else 80, is_found)
			}
		}
		if first, end := selection_range(page, sheet.count); first < end {
			chars_tint(to, p, sheet, r, first, end, theme.ACCENT, 90)
		}
	}
}

// What there is of a page, with its size of `r` at that scale.
page_draw :: proc "contextless" (to: draw.Surface, d: ^Document, page: int, r: draw.Rect, scale: f32) {
	rows := rows_of({r.w, r.h})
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
		for is_fine in ([2]bool{false, true}) { // the small ones first, so that others cover them
			for &s in g_slab {
				for &t in s.tiles[:s.split] {
					if t.is_ready && t.page == page && t.is_dark == g_dark && is_fine == (t.scale * 2 > scale) {
						// Of the old tile, where it would be now
						grown := scale / t.scale
						place := draw.Rect{r.x, r.y + int(f32(t.top) * grown), r.w, int(f32(t.height) * grown + 0.5)}
						draw.stretch(draw.clipped(to, strip), place, draw.surface(t.pixels, t.width, t.width, t.height), {0, 0, t.width, t.height})
					}
				}
			}
		}
	}
}

// -- Drawing them --

// Draws one tile: first of what is in sight where the window comes to rest, then of what is on its way, and then of
// the rows beside that. False if there is nothing to do.
tiles_step :: proc "contextless" () -> bool {
	d := document()
	if d.form != .Pages || g_area.h <= 0 {
		return false
	}
	p := &d.paged
	if g_overview {
		for index in g_overview_list.top ..< min(g_overview_list.top + g_overview_list.rows, p.count) {
			size, scale := thumb_size(p, index)
			if t := tile_find(d, index, 0, scale); t == nil {
				return tile_draw(d, index, 0, size, scale, is_needed = true)
			}
		}
		return false
	}
	goal := int(g_goal)
	for y, i in ([2]int{goal, view_top()}) {
		if i == 1 && y == goal {
			break
		}
		for page in row_first(p, page_at(p, y)) ..= page_at(p, y + g_area.h - 1) {
			r := page_rect(p, page)
			r.y += view_top() - y
			rows := rows_of({r.w, r.h})
			for top := 0; top < r.h; top += rows {
				if draw.is_empty(draw.intersect({r.x, r.y + top, r.w, min(rows, r.h - top)}, g_area)) {
					continue
				}
				if t := tile_find(d, page, top, p.scales[page]); t == nil {
					return tile_draw(d, page, top, {r.w, r.h}, p.scales[page], is_needed = true)
				} else {
					t.used = g_pictures
				}
			}
		}
	}
	if g_glide_us != 0 {
		return false
	}
	first, last := row_first(p, page_at(p, goal)), page_at(p, goal + g_area.h - 1)
	next, before := row_end(p, min(last + 1, p.count - 1)), row_first(p, max(first - 1, 0))
	for span in ([2][2]int{{last + 1, next}, {before, first}}) {
		for page in span[0] ..< span[1] {
			size := page_pixels(p, page)
			rows := rows_of(size)
			top := 0 if page > last else max(size.y - 1, 0) / rows * rows
			if t := tile_find(d, page, top, p.scales[page]); t != nil {
				t.used = g_pictures // or one of these could go for another, again and again
			} else if tile_is_wanted(p, page, top, min(rows, size.y - top), p.scales[page]) {
				return tile_draw(d, page, top, size, p.scales[page], is_needed = false)
			}
		}
	}
	return false
}

@(private = "file")
tile_draw :: proc "contextless" (d: ^Document, page, top: int, size: [2]int, scale: f32, is_needed: bool) -> bool {
	if !render_open() {
		g_message = "There is not enough memory for the pages"
		return false
	}
	if size.x > TILE_PIXELS {
		return false
	}
	t := tile_take(split_of(size), is_needed)
	if t == nil {
		return false
	}
	t^ = {
		pixels  = t.pixels,
		page    = page,
		top     = top,
		width   = size.x,
		height  = min(rows_of(size), size.y - top),
		scale   = scale,
		version = d.version,
		is_dark = g_dark,
	}
	to := draw.surface(t.pixels, t.width, t.width, t.height)
	draw.fill(to, to.clip, 0xFFFFFF)
	g_drawing = t
	error := pdf.page_render(&d.paged.document, page, to, {0, -top}, scale, &g_pdf_fonts, g_work, meanwhile, nil)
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
	t.is_ready, t.used = true, g_pictures
	return true
}

// Whether what is being drawn is still of use.
drawing_is_wanted :: proc "contextless" () -> bool {
	t := g_drawing
	d := document()
	return t != nil && t.version == d.version && t.page < d.paged.count && t.is_dark == g_dark && tile_is_wanted(&d.paged, t.page, t.top, t.height, t.scale)
}

// Whether it is near what is in sight, or what will be.
@(private = "file")
tile_is_wanted :: proc "contextless" (p: ^Paged, page, top, height: int, scale: f32) -> bool {
	if g_overview {
		_, wanted := thumb_size(p, page)
		return scale == wanted && page >= g_overview_list.top && page < g_overview_list.top + g_overview_list.rows
	}
	if scale != p.scales[page] {
		return false
	}
	y := p.tops[page] + top
	for at in ([2]int{view_top(), int(g_goal)}) {
		if y < at + 2 * g_area.h && y + height > at - g_area.h {
			return true
		}
	}
	return false
}