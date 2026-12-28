package read

import "lib:draw"
import "lib:ipc"
import "lib:ui"

/*
Where in the document the window is. What counts is `g_place`, which stays when all is laid out anew; the heights in
pixels follow from it.
*/

PAST_MOST    :: 64 // our choice: jumps that can be taken back
MARKS_MOST   :: 26 // a to z
GLIDE_RATE   :: 34.0 // our choice, for a second: most of the way takes a tenth of one, and all of it three
GLIDE_FADE   :: 0.58042 // e ^ -(GLIDE_RATE * FRAME_US / 1,000,000)
POINT_PIXELS :: f32(96) / 72 // at 100 %, as everywhere
SCALE_MOST   :: 8 * POINT_PIXELS

@(rodata)
g_percents := [?]int{25, 33, 50, 67, 80, 90, 100, 110, 125, 150, 175, 200, 250, 300, 400, 500, 600, 800}

g_area: draw.Rect // of the window that shows the document
g_place: Place // at the top of it
g_y: f64 // the same in pixels from the start of the document. It moves smoothly to
g_goal: f64
g_speed: f64 // pixels in a second
g_glide_us: u64 // when it was last moved; 0: it is there
g_pan: f32 // to the right, as a part of what is hidden on that side: -1 to 1
g_fit: Fit
g_percent := 100
g_dual: bool // two pages side by side, if there is room
g_cover := true // the first one alone
g_past: [PAST_MOST]Place
g_past_at, g_past_count: int
g_left: Mark // where the last jump began
g_marks: [MARKS_MOST]Mark

Mark :: struct {
	place:  Place,
	is_set: bool,
}

// Lays the document out for the window. It stays at the same place.
settle :: proc "contextless" (area: draw.Rect) {
	d := document()
	was := g_area
	g_area = area
	changed := was.h != area.h
	switch d.form {
	case .None: return
	case .Pages: changed |= paged_settle(&d.paged, {area.w, area.h}, g_fit, g_percent)
	case .Lines:
		size := max(int(ipc.window_text_size()) * clamp(g_percent, 50, 300) * 115 / 10000, 6)
		width, before := clamp(area.w - 2 * size, size, MEASURE * size), d.flow.width
		changed |= width != before || size != d.flow.size
		flow_settle(&d.flow, width, size)
	}
	if changed || g_stale {
		g_stale = false
		if g_glide_us != 0 && was.w == area.w { // it goes on to where it was going
			g_goal = clamp(g_goal, 0, f64(view_most()))
			g_y = clamp(g_y, 0, f64(view_most()))
			return
		}
		height_set(place_height(g_place))
	}
}

g_stale: bool // `g_place` is new, and `g_y` does not know

document_height :: proc "contextless" () -> int {
	d := document()
	return d.paged.tops[d.paged.count] - PAGE_GAP if d.form == .Pages else d.flow.height
}

view_top :: proc "contextless" () -> int {
	return int(g_y)
}

view_most :: proc "contextless" () -> int {
	return max(document_height() - g_area.h, 0)
}

place_height :: proc "contextless" (p: Place) -> int {
	d := document()
	if d.form == .Pages {
		page := clamp(p.unit, 0, d.paged.count - 1)
		return d.paged.tops[page] + int(p.part * d.paged.scales[page] + 0.5)
	}
	return flow_find(&d.flow, p.unit, p.at).y + int(p.part)
}

height_place :: proc "contextless" (y: int) -> Place {
	d := document()
	if d.form == .Pages {
		page := row_first(&d.paged, page_at(&d.paged, y))
		return {page, 0, f32(y - d.paged.tops[page]) / d.paged.scales[page]}
	}
	s := flow_seek(&d.flow, y)
	block := min(int(s.walk.block), max(d.flow.block_count - 1, 0))
	return {block, max(int(s.walk.at), int(d.flow.blocks[block].first)), f32(y - s.y)}
}

// At once
height_set :: proc "contextless" (y: int) {
	g_goal = f64(clamp(y, 0, view_most()))
	g_y, g_speed, g_glide_us = g_goal, 0, 0
	g_place = height_place(int(g_y))
}

// Smoothly. Of a long way only the end is to be seen, as nobody could follow the rest.
height_glide :: proc "contextless" (y: int) {
	g_goal = f64(clamp(y, 0, view_most()))
	if near := f64(g_area.h) / 3; abs(g_goal - g_y) > 6 * near {
		g_y, g_speed = g_goal - near if g_goal > g_y else g_goal + near, 0
		g_y = clamp(g_y, 0, f64(view_most()))
	}
	if g_goal != g_y && g_glide_us == 0 {
		g_glide_us = ipc.now_us()
	}
}

// Where the window is, or will be once it does not move any more.
place_aim :: proc "contextless" () -> Place {
	return height_place(int(g_goal)) if g_glide_us != 0 else g_place
}

// Goes to a place without a trace in the past. It may be wished for before all is laid out.
place_keep :: proc "contextless" (p: Place) {
	g_place, g_stale, g_glide_us = p, true, 0
}

// Puts what the search has found in the middle of the window.
found_show :: proc "contextless" () {
	if y, high, ok := found_height(); ok && g_area.h > 0 {
		height_glide(y + high / 2 - g_area.h / 2)
	}
}

place_last :: proc "contextless" () -> Place {
	return height_place(view_most())
}

// A page of a PDF, or as much of a book as the window shows.
place_of_page :: proc "contextless" (page: int) -> Place {
	d := document()
	if d.form == .Pages {
		return {min(page, d.paged.count - 1), 0, 0}
	}
	return height_place(clamp(min(page, 1 << 24) * max(g_area.h, 1), 0, view_most()))
}

page_now :: proc "contextless" () -> (page, count: int) {
	d := document()
	if d.form == .Pages { // the one in the middle
		return page_at(&d.paged, view_top() + g_area.h / 2), d.paged.count
	}
	high := max(g_area.h, 1)
	return (view_top() + high - 1) / high, (view_most() + high - 1) / high + 1
}

places_forget :: proc "contextless" () {
	g_past_at, g_past_count, g_pan = 0, 0, 0
	g_marks, g_left = {}, {}
	g_marking, g_seeking.is_on = false, false
	g_found.unit = -1
	selection_clear()
	place_keep({})
}

// -- Moving smoothly --

scroll :: proc "contextless" (by: int) {
	g_goal = clamp(g_goal + f64(by), 0, f64(view_most()))
	if g_goal != g_y && g_glide_us == 0 {
		g_glide_us = ipc.now_us()
	}
}

// True if it has moved. It is a spring that is damped just enough not to swing, so that a key that is held, or one more
// step of the wheel, changes the speed and never the place at once.
glide_step :: proc "contextless" (now: u64) -> bool {
	if g_selecting && g_area.h > 0 && document().form != .None { // the mouse pulls at the edge
		if over := g_ui.pointer.y - (g_area.y + g_area.h - 1); over > 0 {
			scroll(min(over, LINE_PIXELS))
		} else if g_ui.pointer.y < g_area.y {
			scroll(-min(g_area.y - g_ui.pointer.y, LINE_PIXELS))
		}
	}
	if g_glide_us == 0 {
		return false
	}
	for ; g_glide_us + FRAME_US <= now && g_y != g_goal; g_glide_us += FRAME_US {
		SECONDS :: f64(FRAME_US) / 1_000_000
		away := g_y - g_goal
		push := (g_speed + GLIDE_RATE * away) * SECONDS
		g_speed = (g_speed - GLIDE_RATE * push) * GLIDE_FADE
		g_y = clamp(g_goal + (away + push) * GLIDE_FADE, 0, f64(view_most()))
		if abs(g_goal - g_y) < 0.5 && abs(g_speed) < 30 {
			g_y = g_goal
		}
	}
	g_place = height_place(int(g_y))
	if g_y == g_goal {
		g_glide_us, g_speed = 0, 0
	}
	return true
}

pan_of :: proc "contextless" (width: int) -> int {
	return int(g_pan * f32(max(width - g_area.w, 0)) / 2)
}

pan :: proc "contextless" (by: int) {
	d := document()
	if d.form != .Pages {
		return
	}
	page, _ := page_now()
	_, width := row_place(&d.paged, page)
	if hidden := width - g_area.w; hidden > 0 {
		g_pan = clamp(g_pan + f32(2 * by) / f32(hidden), -1, 1)
	}
}

// Moves sideways if a part of a page, from one column to another, is hidden there.
pan_show :: proc "contextless" (page, first, end: int) {
	p := &document().paged
	left, width := row_place(p, page)
	x := page_rect(p, page).x
	if hidden := width - g_area.w; hidden > 0 && (x + first < g_area.x || x + end > g_area.x + g_area.w) {
		g_pan = clamp(f32(2 * (left + (first + end) / 2) - width) / f32(hidden), -1, 1)
	}
}

// A document that is shorter than the window is in the middle of it.
page_y :: proc "contextless" (top: int) -> int {
	return g_area.y + top - view_top() + max(g_area.h - document_height(), 0) / 2
}

// How far below the start of the document a row of the window is.
height_at :: proc "contextless" (y: int) -> int {
	return y - page_y(0)
}

book_x :: proc "contextless" () -> int {
	return g_area.x + (g_area.w - document().flow.width) / 2
}

// -- Zoom --

// What is `anchor` pixels below the top stays there.
zoom_set :: proc "contextless" (fit: Fit, percent, anchor: int) {
	fit := fit
	if document().form == .Lines {
		fit = .None
	}
	if g_area.h <= 0 {
		return
	}
	place := height_place(view_top() + anchor)
	g_fit, g_percent = fit, percent
	g_glide_us, g_speed = 0, 0
	settle(g_area)
	height_set(place_height(place) - anchor)
}

zoom_now :: proc "contextless" () -> int {
	d := document()
	if d.form == .Pages {
		page, _ := page_now()
		return int(d.paged.scales[page] / POINT_PIXELS * 100 + 0.5)
	}
	return clamp(g_percent, 50, 300)
}

zoom_step :: proc "contextless" (way, anchor: int) {
	now := zoom_now()
	next := now
	if way > 0 {
		for percent in g_percents {
			if percent > now {
				next = percent
				break
			}
		}
	} else {
		#reverse for percent in g_percents {
			if percent < now {
				next = percent
				break
			}
		}
	}
	if document().form == .Lines {
		next = clamp(next, 50, 300)
	}
	zoom_set(.None, next, anchor)
}

// Lays the pages out in rows of one or of two. The page at the top stays there.
spread_set :: proc "contextless" (dual, cover: bool) {
	d := document()
	if d.form != .Pages {
		g_message = "Only a PDF has pages to put side by side"
		return
	}
	place := place_aim()
	g_dual, g_cover = dual, cover
	place_keep(place)
	switch spread_fit(&d.paged, g_area.w) {
	case .Covered: note_set("two pages, after a cover")
	case .Even:    note_set("two pages")
	case .Single:
		if !dual {
			note_set("one page")
		} else {
			g_message = "There is only one page" if d.paged.count < 2 else "Two pages need a wider window"
		}
	}
}

// -- Jumps, and back --

past_add :: proc "contextless" (p: Place) {
	g_left = {p, true}
	if g_past_at == PAST_MOST {
		copy(g_past[:], g_past[1:])
		g_past_at -= 1
	}
	g_past[g_past_at] = p
	g_past_at += 1
	g_past_count = g_past_at
}

jump :: proc "contextless" (p: Place) {
	if g_area.h <= 0 {
		return
	}
	p := p // it may be g_left, which past_add changes
	past_add(place_aim())
	height_set(place_height(p))
}

// The place that is left takes the place of the one gone to, so that both ways work.
past_go :: proc "contextless" (way: int) {
	at := g_past_at - 1 if way < 0 else g_past_at
	if at < 0 && cited_back() {
		return
	}
	if at < 0 || at >= g_past_count {
		g_message = "There is no place before this" if way < 0 else "There is no place after this"
		return
	}
	p := g_past[at]
	g_past[at] = place_aim()
	g_left = {g_past[at], true}
	g_past_at += way
	height_set(place_height(p))
}

// -- Marks --

mark_set :: proc "contextless" (letter: u8) {
	g_marks[letter - 'a'] = {place_aim(), true}
	g_mark_note = {}
	ui.phrase_add(&g_mark_note, "mark ", string([]u8{letter}))
	note_set(ui.phrase_text(&g_mark_note))
}

mark_go :: proc "contextless" (letter: u8) {
	if m := g_marks[letter - 'a']; m.is_set {
		jump(m.place)
		return
	}
	g_mark_note = {}
	ui.phrase_add(&g_mark_note, "There is no mark ", string([]u8{letter}))
	g_message = ui.phrase_text(&g_mark_note)
}

// To where the last jump began, which is a jump as well, so that the next time leads here again.
mark_left :: proc "contextless" () {
	if !g_left.is_set {
		g_message = "There was no jump yet"
		return
	}
	jump(g_left.place)
}

@(private = "file")
g_mark_note: ui.Phrase
