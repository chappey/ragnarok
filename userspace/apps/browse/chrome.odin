package browse

import "lib:draw"
import "lib:ipc"
import "lib:strings"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/theme"

// What is above the page and never comes from one: the tabs, and the bar with the address.
// [doc:services/65-browse#65] (65.17)

@(private = "file")
TAB_COLUMNS :: 26 // our choice, like the next one: the widest that a tab gets
@(private = "file")
TAB_LEAST   :: 5

g_field: draw.Rect // where the address is typed
g_menu_place: draw.Rect // the button of the menu
g_stop_place: draw.Rect // the one that stops what is loading, or a script, or loads again
@(private = "file")
DOUBLE_US :: u64(500_000) // our choice: between two clicks that are one
g_strip: draw.Rect // of the tabs
g_tab_places: [TABS_MOST]draw.Rect // empty for those that have no room
@(private = "file")
g_tab_closes: [TABS_MOST]draw.Rect // the crosses in them
@(private = "file")
g_strip_free: draw.Rect // behind the last tab, where nothing is
@(private = "file")
g_strip_us: u64 // when that was clicked
@(private = "file")
g_tip: struct { // what the button below the pointer does
	about: draw.Rect,
	text:  string,
}

strip_height :: proc "contextless" (c: ^ui.Context) -> int {
	return ui.line_height(c) + 3 * theme.GAP_IN
}

// How large a sign is beside text.
sign_size :: proc "contextless" (c: ^ui.Context) -> int {
	return clamp(c.text.height, 14, 28)
}

// A button without a border: quiet, until the pointer is on it. `at` is for the sign.
@(private)
quiet_button :: proc "contextless" (c: ^ui.Context, r: draw.Rect, tip := "", is_dead := false, ground := u32(0)) -> (is_clicked: bool) {
	is_clicked = ui.button(c, r, "") && !is_dead
	over := draw.contains(r, c.pointer) && !is_dead
	draw.fill(c.surface, r, ground)
	if over {
		draw.rounded_rect(c.surface, r, theme.RADIUS, theme.SELECTED if c.down && draw.contains(r, c.pressed_at) else theme.HOVER)
	}
	if draw.contains(r, c.pointer) && tip != "" {
		g_tip = {r, tip}
	}
	return
}

// -- Tabs --

// Also if there is only one, so that nothing below it moves when there are more.
tabs_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, wish: ^Wish) {
	g_strip, g_tip, g_tab_places, g_tab_closes = r, {}, {}, {}
	draw.fill(c.surface, r, theme.BG)
	strip := draw.clipped(c.surface, r)
	rest := draw.Rect{r.x + theme.GAP_OUT, r.y + theme.GAP_IN, r.w - 2 * theme.GAP_OUT, r.h - theme.GAP_IN}
	small := rest.h - theme.GAP_OUT
	room := rest.w - small - theme.GAP_OUT
	wide := max(min(room / g_tab_count, ui.columns(c, TAB_COLUMNS)), ui.columns(c, TAB_LEAST))
	size := sign_size(c)
	for &t, i in g_tabs[:g_tab_count] {
		whole := draw.split_left(&rest, wide)
		if whole.w < ICON_SIDE {
			break
		}
		at := draw.Rect{whole.x, whole.y, whole.w - 2, whole.h}
		g_tab_places[i] = at
		is_front := i == g_tab
		over := draw.contains(at, c.pointer)
		is_clicked := ui.button(c, at, "")
		draw.fill(c.surface, at, theme.BG)
		if is_front { // it goes on into the bar below
			draw.rounded_rect(strip, {at.x, at.y, at.w, at.h + theme.RADIUS_HIGH}, theme.RADIUS_HIGH, theme.SURFACE)
		} else if over {
			draw.rounded_rect(c.surface, {at.x, at.y, at.w, at.h - theme.GAP_IN}, theme.RADIUS, theme.HOVER)
		} else if i + 1 != g_tab && i + 1 < g_tab_count {
			draw.fill(c.surface, {at.x + at.w, at.y + at.h / 4, 1, at.h / 2 - theme.GAP_IN / 2}, theme.LINE)
		}
		inner := draw.Rect{at.x + theme.PADDING, at.y, at.w - theme.PADDING - theme.GAP_IN, at.h - theme.GAP_IN}
		if is_front || over && at.w > ui.columns(c, 9) {
			side := size + theme.GAP_IN
			close := draw.split_right(&inner, side)
			close = {close.x, close.y + (close.h - side) / 2, side, side}
			g_tab_closes[i] = close
			hot := draw.contains(close, c.pointer)
			if ui.button(c, close, "") {
				wish^, is_clicked = {.Close, i}, false
			}
			draw.fill(c.surface, close, theme.SURFACE if is_front else theme.HOVER)
			if hot {
				draw.rounded_rect(c.surface, close, theme.RADIUS / 2, theme.BORDER)
			}
			draw.icon(c.surface, draw.inset(close, 3), .Close, theme.FG_HI if hot else theme.MUTED_HI)
		}
		if is_clicked {
			wish^ = {.Show, i}
		}
		title := string(t.title[:t.title_count])
		if resource_of(t.pending) != nil {
			sign_draw(c.surface, draw.split_left(&inner, ICON_SIDE), .Reload, ICON_SIDE - 2, theme.ACCENT)
			draw.split_left(&inner, theme.GAP_IN)
		} else if has_icon(t.icon) {
			icon_draw(c, &inner, t.icon)
		} else if t.count > 0 && address_text(&t.entries[t.at].address) == START {
			mark_draw(c.surface, inset_square(draw.split_left(&inner, ICON_SIDE), ICON_SIDE - 2), theme.MUTED_HI)
			draw.split_left(&inner, theme.GAP_IN)
		} else if t.count > 0 {
			letter_draw(c, inset_square(draw.split_left(&inner, ICON_SIDE), ICON_SIDE), address_text(&t.entries[t.at].address), "")
			draw.split_left(&inner, theme.GAP_IN)
		}
		if inner.w > ui.columns(c, 2) {
			ui.label(c, inner, title if title != "" else "New tab", theme.FG_HI if is_front else theme.MUTED_HI)
		}
	}
	add := draw.Rect{rest.x + theme.GAP_IN, r.y + (r.h - small) / 2, small, small}
	if quiet_button(c, add, "New tab (Ctrl+T)", ground = theme.BG) {
		wish.what = .New
	}
	sign_draw(c.surface, add, .Plus, size, theme.FG)
	end := add.x + add.w + theme.GAP_IN
	g_strip_free = {end, r.y, max(r.x + r.w - end, 0), r.h}
}

// A button goes down on the tabs. True if it does nothing else then: the right one opens the menu of a tab, the wheel
// closes one, and two clicks behind the last one open another. Button page of HID Usage Tables 1.7
strip_press :: proc "contextless" (at: [2]int, button: int) -> bool {
	switch button {
	case 1:
		for place, i in g_tab_places {
			if g_tab_count > 1 && draw.contains(place, at) && !draw.contains(g_tab_closes[i], at) {
				drag_begin(i, at)
			}
		}
		if !draw.contains(g_strip_free, at) {
			return false
		}
		now := ipc.now_us()
		if now - g_strip_us > DOUBLE_US {
			g_strip_us = now
			return false
		}
		g_strip_us = 0
		if _, ok := tab_new(); ok {
			bar_type(inside = true)
		}
		return true
	case 2:
		for place, i in g_tab_places {
			if draw.contains(place, at) {
				popup_open(.Tab, i, place)
				return true
			}
		}
	case 3:
		for place, i in g_tab_places {
			if draw.contains(place, at) {
				g_tab_places = {} // they stand elsewhere now
				popup_close()
				typing_leave()
				tab_close(i)
				return true
			}
		}
	}
	return false
}

// A square in the middle of a place.
@(private)
inset_square :: proc "contextless" (r: draw.Rect, side: int) -> draw.Rect {
	return {r.x + (r.w - side) / 2, r.y + (r.h - side) / 2, side, side}
}

// -- The bar with the address --

bar_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, wish: ^Wish) {
	draw.fill(c.surface, r, theme.SURFACE)
	rest := draw.inset(r, theme.GAP_IN)
	t := tab()
	side, size := rest.h, sign_size(c)
	busy := resource_of(t.pending) != nil

	back := draw.split_left(&rest, side)
	if quiet_button(c, back, "Back (Alt+Left)", t.at == 0, theme.SURFACE) {
		wish.what = .Back
	}
	draw.icon(c.surface, inset_square(back, size), .Arrow_Left, theme.FG if t.at > 0 else theme.BORDER_HI)
	on := draw.split_left(&rest, side)
	if quiet_button(c, on, "Forward (Alt+Right)", t.at + 1 >= t.count, theme.SURFACE) {
		wish.what = .On
	}
	draw.icon(c.surface, inset_square(on, size), .Arrow_Right, theme.FG if t.at + 1 < t.count else theme.BORDER_HI)
	again := draw.split_left(&rest, side)
	g_stop_place = again
	if quiet_button(c, again, "Stop (Esc)" if busy else "Load again (F5)", ground = theme.SURFACE) {
		wish.what = .Stop if busy else .Reload
	}
	if busy {
		draw.icon(c.surface, inset_square(again, size), .Close, theme.FG)
	} else {
		sign_draw(c.surface, again, .Reload, size, theme.FG)
	}

	menu := draw.split_right(&rest, side)
	g_menu_place = menu
	if quiet_button(c, menu, "Menu", ground = theme.SURFACE) {
		wish.what = .Menu
	}
	if g_keys == .Menu {
		draw.rounded_rect(c.surface, menu, theme.RADIUS, theme.HOVER)
	}
	sign_draw(c.surface, menu, .Dots, size, theme.FG)
	saves := draw.split_right(&rest, side)
	if quiet_button(c, saves, "Downloads (Ctrl+J)", ground = theme.SURFACE) {
		wish^ = {.Drawer, int(Drawer.Downloads)}
	}
	sign_draw(c.surface, saves, .Download, size, theme.ACCENT if g_keys == .Drawer && g_drawer.kind == .Downloads else theme.FG)
	if g_saving.is_on || g_saves_news != .None { // on its way, or at its end and not looked at
		color := theme.ACCENT if g_saving.is_on else theme.OK if g_saves_news == .Saved else theme.ERR
		center := [2]f32{f32(saves.x + saves.w / 2 + size / 2), f32(saves.y + saves.h / 2 - size / 2 + 1)}
		draw.circle_smooth(c.surface, center, 5.5, theme.SURFACE)
		draw.circle_smooth(c.surface, center, 3.5, color)
	}
	field_draw(c, {rest.x + theme.GAP_IN, rest.y, rest.w - 2 * theme.GAP_IN, rest.h}, wish)

	// How far the page is, along the edge
	if part := load_part(); part > 0 {
		draw.fill(c.surface, {r.x, r.y + r.h - 2, r.w * part / 100, 2}, theme.ACCENT)
	}
}

// Of 100, or 0 if nothing is on its way
@(private = "file")
load_part :: proc "contextless" () -> int {
	r := resource_of(tab().pending)
	if r == nil {
		return 90 if loading_count() > 0 else 0
	}
	if r.state != .Body {
		return 15
	}
	return 30 + 50 * min(r.count, r.expected) / r.expected if r.expected > 0 else 50
}

@(private = "file")
field_draw :: proc "contextless" (c: ^ui.Context, field: draw.Rect, wish: ^Wish) {
	t := tab()
	typing := g_keys == .Bar && !g_bar_inside
	if !g_bar_inside || g_keys != .Bar {
		g_field = field
	}
	over := draw.contains(field, c.pointer)
	size := sign_size(c)
	e := entry()
	/*
	What names a site here has sent the page below. Until an answer is there the page before it stays on show, and could
	pass for the site that it leads to, so its own address stays as well. Only with no page of a site on show is it the
	address that was asked for, and then it says so.
	*/
	has_page := e != nil && resource_of(e.key) != nil
	is_coming := !has_page && resource_of(t.pending) != nil
	text := ""
	if is_coming {
		text = address_text(&t.address)
	} else if e != nil {
		text = address_text(&e.address)
	}
	is_start := text == START || text == ""
	is_field := ui.button(c, field, "")
	draw.fill(c.surface, field, theme.SURFACE)
	draw.rounded_box(c.surface, field, field.h / 2, 1, theme.BG, theme.ACCENT if typing else theme.BORDER_HI if over else theme.BORDER)
	inside := draw.Rect{field.x + theme.GAP_OUT + 2, field.y, field.w - theme.GAP_OUT - 4, field.h}

	if !is_start && !is_coming {
		_, is_kept := bookmark_find(text)
		draw.split_right(&inside, theme.GAP_IN)
		star := draw.inset(draw.split_right(&inside, field.h), 2)
		if pill_button(c, star, "Remove the bookmark (Ctrl+D)" if is_kept else "Keep this page (Ctrl+D)", false) {
			wish.what, is_field = .Keep, false
		}
		draw.icon(c.surface, inset_square(star, size), .Star, theme.WARN if is_kept else theme.MUTED_HI, filled = is_kept)
		reader := draw.inset(draw.split_right(&inside, field.h), 2)
		if pill_button(c, reader, "Back to the whole page (R)" if t.reader else "Only the text, to read (R)", t.reader) {
			wish.what, is_field = .Read, false
		}
		sign_draw(c.surface, reader, .Book, size, theme.ON_ACCENT if t.reader else theme.MUTED_HI)
		if g_scripts.state != .None { // the page is one of a site, so it can have scripts
			tips := #partial [Scripts]string {
				.Off   = "Run the scripts of this site (J)",
				.On    = "The scripts of this site run. Turn them off (J)",
				.Ended = "The scripts of this page were ended (J turns them off)",
			}
			on := g_scripts.state == .On
			scripts := draw.inset(draw.split_right(&inside, field.h + ui.columns(c, 1)), 2)
			if pill_button(c, scripts, tips[g_scripts.state], on) {
				wish.what, is_field = .Scripts, false
			}
			ui.label(c, scripts, "JS", theme.ON_ACCENT if on else theme.WARN if g_scripts.state == .Ended else theme.MUTED_HI, .Center)
		}
	}
	if is_field && !typing {
		wish.what = .Type
	}
	mark := draw.split_left(&inside, size)
	draw.split_left(&inside, theme.PADDING)
	switch {
	case typing || is_start: draw.icon(c.surface, inset_square(mark, size - 2), .Search, theme.MUTED_HI)
	case is_coming:
		sign_draw(c.surface, mark, .Reload, size, theme.ACCENT)
		ui.label_next(c, &inside, "Loading  ", theme.MUTED_HI)
	case text == LOCAL: draw.icon(c.surface, inset_square(mark, size), .Folder, theme.MUTED_HI)
	case !has_page:     sign_draw(c.surface, mark, .Code, size, theme.MUTED_HI) // nobody has sent what is there
	case strings.starts_fold(text, "https://"): sign_draw(c.surface, mark, .Lock, size, theme.MUTED_HI)
	case strings.starts_fold(text, "http://"): // whoever is on the way can read and change it
		sign_draw(c.surface, mark, .Shield, size, theme.WARN)
		ui.label_next(c, &inside, "Not secure  ", theme.WARN)
	case: sign_draw(c.surface, mark, .Code, size, theme.MUTED_HI)
	}
	switch {
	case typing:   typing_draw(c, inside, &g_bar)
	case is_start: ui.label(c, inside, "Search, or type an address", theme.MUTED)
	case is_coming, !has_page && is_web(text): ui.label(c, inside, text, theme.MUTED_HI)
	case text == LOCAL:
		path: [ipc.PATH_BYTES_MOST + 8]u8
		ui.label(c, inside, app.folder_path(g_local, path[:]), theme.FG)
	case is_web(text): // the host is what tells whose page it is
		rest := text[8 if strings.starts_fold(text, "https://") else 7:]
		end := 0
		for end < len(rest) && rest[end] != '/' && rest[end] != '?' && rest[end] != '#' {
			end += 1
		}
		shown: [SITE_SHOWN_BYTES]u8
		site, is_other := site_shown(c, &shown, rest[:end], inside.w)
		ui.label_next(c, &inside, site, theme.FG_HI)
		if is_other {
			ui.label_next(c, &inside, "  ")
			ui.label_next(c, &inside, rest[:end], theme.MUTED_HI)
			ui.label_next(c, &inside, "  ")
		}
		if len(rest) > end + 1 {
			ui.label(c, inside, rest[end:], theme.MUTED_HI)
		}
	case: ui.label(c, inside, text, theme.FG)
	}
}

// A round one inside the field
@(private = "file")
pill_button :: proc "contextless" (c: ^ui.Context, r: draw.Rect, tip: string, on: bool) -> (is_clicked: bool) {
	is_clicked = ui.button(c, r, "")
	over := draw.contains(r, c.pointer)
	draw.fill(c.surface, r, theme.BG)
	if on || over {
		draw.rounded_rect(c.surface, r, r.h / 2, theme.ACCENT if on else theme.HOVER)
	}
	if over {
		g_tip = {r, tip}
	}
	return
}

// Says what the button below the pointer is for. It lies on top of all else.
tip_draw :: proc "contextless" (c: ^ui.Context) {
	if g_tip.text != "" && g_keys != .Menu {
		ui.tooltip(c, g_tip.about, g_tip.text)
	}
}