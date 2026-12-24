package browse

import "lib:draw"
import "lib:fmt"
import "lib:theme"
import "lib:ui"

// The bookmarks in a row below the address, and the menu of one. Services 65.17

PILLS_MOST   :: 28 // our choice, like the next one
PILL_COLUMNS :: 22 // of a title. The rest is left out

g_shelf: draw.Rect // empty if there is none
@(private = "file")
g_pills: [PILLS_MOST]draw.Rect
@(private = "file")
g_pill_count: int
@(private = "file")
g_menu: struct {
	is_on:  bool,
	number: int,
	place:  draw.Rect, // of the bookmark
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
	draw.fill(c.surface, r, theme.SURFACE)
	if over {
		draw.rounded_rect(c.surface, r, r.h / 2, theme.HOVER)
	}
	return
}

// As many whole pills as there is room for, and then one that leads to all.
shelf_draw :: proc "contextless" (c: ^ui.Context, wish: ^Wish) {
	draw.fill(c.surface, g_shelf, theme.SURFACE)
	rest := draw.Rect{g_shelf.x + theme.GAP_OUT, g_shelf.y, max(g_shelf.w - 2 * theme.GAP_OUT, 0), g_shelf.h - theme.GAP_IN}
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
			wish^ = {.Drawer, int(Drawer.Bookmarks)}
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
			letter_draw(c, inset_square(draw.split_left(&inside, ICON_SIDE), ICON_SIDE), address_text(&b.address), pill_title(&b))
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

// Sites that most people have here from the start, and in which colors they know them
@(private = "file", rodata)
g_known := [?]struct {
	host:         string,
	ground, text: u32,
} {
	{"news.ycombinator.com", 0xFF6600, 0xFFFFFF},
	{"lobste.rs", 0xAC130D, 0xFFFFFF},
	{"en.wikipedia.org", 0xF8F9FA, 0x202122},
}

// Stands in, in a square, for the icon of a site that nobody was at since the window opened: asking for it would tell the
// site.
letter_draw :: proc "contextless" (c: ^ui.Context, place: draw.Rect, address, title: string) {
	if address == LOCAL {
		draw.rounded_rect(c.surface, place, place.h / 4, theme.BG)
		mark_draw(c.surface, inset_square(place, place.h * 3 / 4), theme.ACCENT)
		return
	}
	grounds := [?]u32{theme.ACCENT, theme.OK, theme.WARN, theme.ERR, theme.CODE_NUMBER, theme.CODE_CONSTANT}
	ground, color := grounds[address_hash(address_host(address)) % len(grounds)], theme.ON_ACCENT
	for known in g_known {
		if fmt.equal_fold(address_host(address), known.host) {
			ground, color = known.ground, known.text
		}
	}
	draw.rounded_rect(c.surface, place, place.h / 4, ground)
	letter: [1]u8 = '?'
	for l in transmute([]u8)(title if title != "" else address_plain(address)) {
		if l > ' ' && l <= '~' {
			letter = l - 32 if l >= 'a' && l <= 'z' else l
			break
		}
	}
	x := place.x + (place.w - c.text.width) / 2
	ui.label(c, {x, place.y, c.text.width, place.h}, string(letter[:]), color)
}
// The icon of a site at the left of a place, or that letter, and takes its room off.
site_draw :: proc "contextless" (c: ^ui.Context, r: ^draw.Rect, address, title: string) {
	if icon := icon_of_site(address); icon != 0 {
		icon_draw(c, r, icon)
		return
	}
	letter_draw(c, inset_square(draw.split_left(r, ICON_SIDE), ICON_SIDE), address, title)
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

// To a place that the user has picked, of ours or on the web. `front`: another tab does not stay behind.
address_go :: proc "contextless" (address, title: string, new_tab: bool, front := false) {
	if !new_tab {
		focus_set(0)
	}
	if address == LOCAL {
		if g_local == nil {
			note_set("That page is not there")
			return
		}
		if number, ok := local_open(new_tab); ok && front {
			tab_show(number)
		}
		return
	}
	if !new_tab {
		navigate(g_tab, address, "")
	} else if at, ok := tab_new(front = false); ok {
		g_tabs[at].title_count = copy(g_tabs[at].title[:], title if title != "" else address)
		navigate(at, address, "")
		if front {
			tab_show(at)
		}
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
	number := max(shelf_at(at), card_at(at))
	switch {
	case number >= 0 && button == 2:
		place := g_pills[number] if draw.contains(g_shelf, at) else card_place(number)
		g_menu.is_on, g_menu.number, g_menu.place = true, number, place
	case number >= 0 && button == 3: bookmark_go(number, new_tab = true)
	case:                            return was && draw.contains(g_view, at) // this click only closes it
	}
	return true
}

shelf_menu_covers :: proc "contextless" (at: [2]int) -> bool {
	return g_menu.is_on && draw.contains(g_menu.area, at)
}

// True if there was one.
shelf_menu_close :: proc "contextless" () -> (was: bool) {
	was, g_menu.is_on = g_menu.is_on, false
	return
}

shelf_menu_draw :: proc "contextless" (c: ^ui.Context, wish: ^Wish) {
	if !g_menu.is_on || g_menu.number >= g_bookmark_count {
		g_menu.is_on = false
		return
	}
	Choice :: struct {
		text: string,
		sign: Sign,
		wish: Wish,
	}
	choices := [3]Choice {
		{"Open in a new tab", .Plus, {.Bookmark_Behind, g_menu.number}},
		{"All bookmarks", .Ribbon, {.Drawer, int(Drawer.Bookmarks)}},
		{"Remove", .Trash, {.Bookmark_Drop, g_menu.number}},
	}
	line, size := ui.line_height(c) + 2 * theme.GAP_IN, sign_size(c)
	width := ui.columns(c, 18) + size + 7 * theme.GAP_IN
	x, y := clamp(g_menu.place.x, 0, max(g_view.x + g_view.w - width, 0)), g_menu.place.y + g_menu.place.h + theme.GAP_IN
	g_menu.area = {x, y, width, len(choices) * line + 2 * theme.GAP_IN}
	if y + g_menu.area.h > g_view.y + g_view.h {
		g_menu.area.y = max(g_menu.place.y - theme.GAP_IN - g_menu.area.h, 0)
	}
	float_draw(c, g_menu.area)
	area := draw.inset(g_menu.area, theme.GAP_IN)
	for choice in choices {
		r := draw.split_top(&area, line)
		if draw.contains(r, c.pointer) {
			draw.rounded_rect(c.surface, r, theme.RADIUS - 2, theme.HOVER)
		}
		if ui.clicked(c, r) {
			wish^ = choice.wish
			g_menu.is_on = false
		}
		color := theme.ERR if choice.wish.what == .Bookmark_Drop else theme.FG
		draw.split_left(&r, theme.PADDING)
		sign_draw(c.surface, draw.split_left(&r, size), choice.sign, size, color)
		draw.split_left(&r, theme.PADDING)
		ui.label(c, r, choice.text, color)
	}
}
