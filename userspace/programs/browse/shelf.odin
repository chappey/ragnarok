package browse

import "lib:draw"
import "lib:svg"
import "lib:theme"
import "lib:ui"

// The bookmarks in a row below the address, the menu of one, and the star that keeps a page. Services 65.17

PILLS_MOST   :: 28 // our choice, like the next ones: SPOTS_MOST of lib:ui has room for these and the tabs
PILL_COLUMNS :: 22 // of a title. The rest is left out
@(private = "file")
STAR_MOST    :: 64 // pixels
@(private = "file")
STAR_EDGES   :: 256
@(private = "file")
STAR         :: "M8 1.6l1.95 4.1 4.45.6-3.25 3.1.8 4.45L8 11.7l-3.95 2.15.8-4.45L1.6 6.3l4.45-.6z" // in 16 by 16

g_shelf: draw.Rect // empty if there is none
@(private = "file")
g_pills: [PILLS_MOST]draw.Rect
@(private = "file")
g_pill_count: int
@(private = "file")
g_menu: struct {
	is_on:  bool,
	number: int,
	area:   draw.Rect,
}

@(private = "file")
pill_title :: proc "contextless" (b: ^Bookmark) -> string {
	return string(b.title[:b.title_count]) if b.title_count > 0 else address_text(&b.address)
}

// As much of a title as a pill has room for, up to the end of a word if that is not too short.
@(private = "file")
title_cut :: proc "contextless" (title: string) -> (text: string, is_cut: bool) {
	if ui.text_columns(title) <= PILL_COLUMNS {
		return title, false
	}
	columns, end, word := 0, 0, 0
	for i in 0 ..< len(title) {
		if title[i] & 0xC0 == 0x80 {
			continue
		}
		if columns == PILL_COLUMNS - 1 {
			end = i
			break
		}
		if title[i] == ' ' && columns > PILL_COLUMNS / 2 {
			word = i
		}
		columns += 1
	}
	return title[:word if word > 0 else end], true
}

@(private = "file")
pill_width :: proc "contextless" (c: ^ui.Context, b: ^Bookmark) -> int {
	text, is_cut := title_cut(pill_title(b))
	return ICON_SIDE + theme.GAP_IN + ui.columns(c, ui.text_columns(text) + int(is_cut)) + 5 * theme.GAP_IN
}

@(private = "file")
pill_ground :: proc "contextless" (c: ^ui.Context, r: draw.Rect) -> (is_clicked: bool) {
	is_clicked = ui.button(c, r, "")
	over := draw.contains(r, c.pointer)
	draw.rounded_rect(c.surface, r, r.h / 2, theme.LINE)
	draw.rounded_rect(c.surface, draw.inset(r, 1), r.h / 2 - 1, theme.HOVER if over else theme.SURFACE)
	return
}

// As many whole pills as there is room for, and then one that leads to all.
shelf_draw :: proc "contextless" (c: ^ui.Context, wish: ^Wish) {
	draw.fill(c.surface, g_shelf, theme.BG)
	rest := draw.inset(g_shelf, theme.GAP_IN / 2)
	rest.x, rest.w = rest.x + theme.GAP_IN / 2, max(rest.w - theme.GAP_IN, 0)
	g_pill_count = 0
	if g_bookmark_count == 0 {
		ui.label(c, rest, "Ctrl+D or the star keeps a page here", theme.MUTED)
		return
	}
	whole := 0
	for &b in g_bookmarks[:g_bookmark_count] {
		whole += pill_width(c, &b) + theme.GAP_IN
	}
	if whole - theme.GAP_IN > rest.w || g_bookmark_count > PILLS_MOST {
		if pill := draw.split_right(&rest, ui.columns(c, 3)); pill_ground(c, pill) {
			wish.what = .Bookmarks
		} else {
			ui.label(c, pill, "»", theme.FG, .Center)
		}
		draw.split_right(&rest, theme.GAP_IN)
	}
	for &b, i in g_bookmarks[:min(g_bookmark_count, PILLS_MOST)] {
		width := pill_width(c, &b)
		if width > rest.w {
			break
		}
		pill := draw.split_left(&rest, width)
		draw.split_left(&rest, theme.GAP_IN)
		g_pills[i] = pill
		g_pill_count += 1
		if pill_ground(c, pill) {
			wish^ = {.Bookmark, i}
		}
		inside := draw.Rect{pill.x + 2 * theme.GAP_IN, pill.y, pill.w - 2 * theme.GAP_IN, pill.h}
		if icon := icon_of_site(address_text(&b.address)); icon != 0 {
			icon_draw(c, &inside, icon)
		} else {
			letter_draw(c, draw.split_left(&inside, ICON_SIDE), address_text(&b.address), pill_title(&b))
			draw.split_left(&inside, theme.GAP_IN)
		}
		text, is_cut := title_cut(pill_title(&b))
		color := theme.FG_HI if draw.contains(pill, c.pointer) else theme.FG
		ui.label_next(c, &inside, text, color)
		if is_cut {
			ui.label(c, inside, "…", theme.MUTED_HI)
		}
	}
}

// Stands in for the icon of a site that nobody was at since the window opened: asking for it would tell the site.
@(private = "file")
letter_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, address, title: string) {
	grounds := [?]u32{theme.ACCENT, theme.OK, theme.WARN, theme.ERR, theme.CODE_NUMBER, theme.CODE_CONSTANT}
	place := draw.Rect{r.x, r.y + (r.h - ICON_SIDE) / 2, ICON_SIDE, ICON_SIDE}
	draw.rounded_rect(c.surface, place, theme.GAP_IN, grounds[address_hash(address) % len(grounds)])
	letter: [1]u8 = '?'
	for l in transmute([]u8)(title if title != "" else address_plain(address)) {
		if l > ' ' && l <= '~' {
			letter = l - 32 if l >= 'a' && l <= 'z' else l
			break
		}
	}
	ui.label(c, place, string(letter[:]), theme.ON_ACCENT, .Center)
}

// The icon of a site at the left of a place, or that letter, and takes its room off.
site_draw :: proc "contextless" (c: ^ui.Context, r: ^draw.Rect, address, title: string) {
	if icon := icon_of_site(address); icon != 0 {
		icon_draw(c, r, icon)
		return
	}
	letter_draw(c, draw.split_left(r, ICON_SIDE), address, title)
	draw.split_left(r, theme.GAP_IN)
}

// The number of the bookmark at a place, or -1.
shelf_at :: proc "contextless" (at: [2]int) -> int {
	if draw.contains(g_shelf, at) {
		for pill, i in g_pills[:g_pill_count] {
			if draw.contains(pill, at) {
				return i
			}
		}
	}
	return -1
}

bookmark_go :: proc "contextless" (number: int, new_tab: bool) {
	if number >= g_bookmark_count {
		return
	}
	b := &g_bookmarks[number]
	g_keys = .Page
	address_go(address_text(&b.address), pill_title(b), new_tab)
}

// To a place that the user has picked, of ours or on the web.
address_go :: proc "contextless" (address, title: string, new_tab: bool) {
	if !new_tab {
		focus_set(0)
	}
	if address == LOCAL {
		if g_local == nil {
			note_set("That page is not there")
			return
		}
		local_open(new_tab)
		return
	}
	if !new_tab {
		navigate(g_tab, address, "")
	} else if at, ok := tab_new(front = false); ok {
		g_tabs[at].title_count = copy(g_tabs[at].title[:], title if title != "" else address)
		navigate(at, address, "")
	}
}

// -- The menu of a bookmark --

// A button goes down. True if it does nothing else then. Buttons 2 and 3 are the right one and the wheel, by the
// Button page of HID Usage Tables 1.7.
shelf_press :: proc "contextless" (at: [2]int, button: int) -> bool {
	if g_menu.is_on && draw.contains(g_menu.area, at) {
		return true
	}
	was := shelf_menu_close()
	number := shelf_at(at)
	switch {
	case number >= 0 && button == 2: g_menu.is_on, g_menu.number = true, number
	case number >= 0 && button == 3: bookmark_go(number, new_tab = true)
	case:                            return was && draw.contains(g_view, at) // this click only closes it
	}
	return true
}

// True if there was one.
shelf_menu_close :: proc "contextless" () -> (was: bool) {
	was, g_menu.is_on = g_menu.is_on, false
	return
}

shelf_menu_draw :: proc "contextless" (c: ^ui.Context, wish: ^Wish) {
	if !g_menu.is_on || g_menu.number >= g_pill_count {
		g_menu.is_on = false
		return
	}
	Choice :: struct {
		text: string,
		what: type_of(wish.what),
	}
	choices := [3]Choice{{"Open in a new tab", .Bookmark_Behind}, {"Remove", .Bookmark_Drop}, {"All bookmarks", .Bookmarks}}
	line := ui.line_height(c) + theme.GAP_IN
	pill := g_pills[g_menu.number]
	width := ui.columns(c, 20) + 2 * theme.PADDING
	g_menu.area = {clamp(pill.x, 0, max(g_view.x + g_view.w - width, 0)), pill.y + pill.h + theme.GAP_IN, width, 3 * line + 2 * theme.PADDING}
	area := ui.panel(c, g_menu.area, theme.SURFACE, theme.LINE)
	for choice in choices {
		r := draw.split_top(&area, line)
		if ui.button(c, r, "") {
			wish^ = {choice.what, g_menu.number}
			g_menu.is_on = false
		}
		ui.label(c, {r.x + theme.PADDING, r.y, r.w - theme.PADDING, r.h}, choice.text, theme.ERR if choice.what == .Bookmark_Drop else theme.FG)
	}
}

// -- The star --

// Full if the page is a bookmark.
star_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) -> (is_clicked: bool) {
	is_clicked = ui.button(c, r, "")
	@(static) raster: draw.Raster
	@(static) memory: [STAR_EDGES * 84 + STAR_MOST * 16 + 1024]u8
	if raster.edges == nil && !draw.raster_open(&raster, memory[:], STAR_MOST, STAR_MOST, STAR_EDGES) {
		return
	}
	e := entry()
	_, is_kept := bookmark_find(address_text(&e.address) if e != nil else "")
	ops: [32]draw.Path_Op
	points: [64][2]f64
	path := draw.path_open(ops[:], points[:])
	svg.path_read(&path, STAR)
	size := clamp(int(c.text.size) * 6 / 5, 16, STAR_MOST - 2)
	x, y := r.x + (r.w - size) / 2, r.y + (r.h - size) / 2
	place := draw.mat2d_concat(draw.mat2d_scale(f64(size) / 16, f64(size) / 16), draw.mat2d_translate(f64(x), f64(y)))
	clip := draw.clip_open(draw.intersect(c.surface.clip, {x - 1, y - 1, size + 2, size + 2}), nil)
	paint := draw.Paint{color = theme.WARN if is_kept else theme.MUTED_HI, alpha = 255, blend = .Light}
	if is_kept {
		draw.path_fill(&raster, c.surface, &clip, &path, place, .Non_Zero, &paint)
	}
	pen := draw.Stroke{width = 1.25, least = 1, cap = .Round, join = .Round}
	draw.path_stroke(&raster, c.surface, &clip, &path, place, &pen, &paint)
	return
}
