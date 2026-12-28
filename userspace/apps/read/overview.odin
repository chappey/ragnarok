package read

import "lib:draw"
import "lib:ui"
import "lib:ui/keys"
import "lib:ui/theme"

// All pages of a PDF as small pictures, to go to one of them. They are tiles like any others, so only those in sight
// are drawn, and what has no room goes.

THUMB_COLUMNS :: 16 // our choice: how wide a picture is, in characters
THUMB_LEAST   :: 16 // pixels, for a window that is too small for it

g_overview: bool
g_overview_list: ui.List
@(private = "file")
g_thumb: [2]int // the room that each picture has

overview_toggle :: proc "contextless" () {
	if document().form != .Pages {
		g_message = "Only a PDF has pages to look over"
		return
	}
	g_overview = !g_overview
	page, count := page_now()
	g_overview_list = {count = count, picked = page}
	g_outline_open, g_focus, g_press.is_click, g_selecting = false, .Text, false, false
	if g_glide_us != 0 { // nobody sees it move now
		height_set(int(g_goal))
	}
}

// Goes to the page, and stays where it was if that is in sight there.
overview_choose :: proc "contextless" () {
	g_overview = false
	p := &document().paged
	now, _ := page_now()
	if page := clamp(g_overview_list.picked, 0, p.count - 1); row_first(p, page) != row_first(p, now) {
		jump(place_of_page(page))
	}
}

overview_key :: proc "contextless" (key: keys.Key) {
	if ui.tiles_key(&g_overview_list, key) {
		return
	}
	switch key {
	case 'g':              g_overview_list.picked = 0
	case '\n':             overview_choose()
	case 't', keys.ESCAPE: overview_toggle()
	case 'i':              g_dark = !g_dark
	case 'r':              reload(true)
	case 'q':              quit()
	}
}

// The scale of the picture of a page, and its size.
thumb_size :: proc "contextless" (p: ^Paged, page: int) -> (size: [2]int, scale: f32) {
	whole := p.sizes[page]
	scale = min(f32(g_thumb.x) / whole.x, f32(g_thumb.y) / whole.y)
	return {max(int(whole.x * scale + 0.5), 1), max(int(whole.y * scale + 0.5), 1)}, scale
}

// True if a page was clicked.
overview_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) -> bool {
	d := document()
	p := &d.paged
	EDGES :: 3 * theme.GAP_IN // that tile_next leaves around it, both sides together
	line := ui.line_height(c)
	wide := clamp(ui.columns(c, THUMB_COLUMNS), THUMB_LEAST, max(r.w - EDGES - theme.GAP_OUT, THUMB_LEAST))
	shape := clamp(p.sizes[0].y / p.sizes[0].x, 0.4, 1.8) // most pages of a file are alike
	high := clamp(int(f32(wide) * shape), THUMB_LEAST, max(r.h - EDGES - line, THUMB_LEAST))
	g_thumb = {wide, high}
	g_pictures += 1

	whole := c.surface
	c.surface = draw.clipped(whole, r)
	defer c.surface = whole
	g_overview_list.count = p.count
	now, _ := page_now()
	tiles, click := ui.tiles(c, r, &g_overview_list, {wide + EDGES, high + line + EDGES})
	for tile, index in ui.tile_next(&tiles) {
		room := tile
		name := draw.split_bottom(&room, line)
		size, scale := thumb_size(p, index)
		at := draw.Rect{room.x + (room.w - size.x) / 2, room.y + (room.h - size.y) / 2, size.x, size.y}
		is_now := row_first(p, index) == row_first(p, now)
		if is_now {
			draw.fill(c.surface, draw.inset(at, -theme.BORDER_SIZE), theme.ACCENT)
		} else {
			draw.fill(c.surface, draw.inset(at, -1), theme.BORDER)
		}
		page_draw(c.surface, d, index, at, scale)
		ui.number(c, name, u64(index + 1), theme.ACCENT if is_now else theme.MUTED_HI, .Center)
	}
	return click != .None
}