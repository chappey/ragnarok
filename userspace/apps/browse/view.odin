package browse

import "lib:draw"
import "lib:ipc"
import "lib:net/url"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/theme"
import "lib:web/page"

// The window from top to bottom, what lies over the page, and what is said at the bottom.

SCROLL_BAR :: 10 // our choice
OPTIONS_IN_SIGHT :: 12 // our choice
@(private = "file")
HOST_MOST :: 64 // our choice: bytes of a host that is loading. Its end says whose it is

g_ui: ui.Context
g_view: draw.Rect // of the page
g_bar: Typing // the address that is being typed
g_bar_inside: bool // it is typed in the middle of an empty tab, and not in the bar
@(private = "file")
g_bar_bytes: [2048]u8
g_options: ui.List
g_options_area: draw.Rect
g_hover: Address // of the link under the mouse

bar_open :: proc "contextless" () {
	g_bar.bytes = g_bar_bytes[:]
}

view_draw :: proc "contextless" () {
	if !app.frame_begin(&g_ui) {
		g_view_due, g_sight_ok = false, false // nobody looks, and app.wait comes back once somebody does
		return
	}
	g_sight_ok = true
	moving_begin()
	c := &g_ui
	area := c.surface.clip
	line := ui.line_height(c)
	wish := Wish{}
	// What lies below something else does not see the pointer.
	input := c.input
	if drag_moves() || covers(c.pointer) || covers(c.pressed_at) {
		c.input = {pointer = -1, pressed_at = -1}
	}
	tabs_draw(c, draw.split_top(&area, strip_height(c)), &wish)
	bar_draw(c, draw.split_top(&area, line + 4 * theme.GAP_IN), &wish)
	g_shelf = {}
	if has_shelf() {
		g_shelf = draw.split_top(&area, line + 2 * theme.GAP_IN)
		shelf_draw(c, &wish)
	}
	draw.fill(c.surface, draw.split_top(&area, 1), theme.LINE)
	if area != g_view {
		hints_end()
		if area.w != g_view.w {
			page_now(.Styles)
		}
		g_view = area
		scroll_to(g_scroll)
	}
	page_step(ipc.now_us())
	whole := c.surface
	c.surface = draw.clipped(whole, area)
	if is_start() {
		start_draw(c, area, &wish)
	} else if entry() == nil { // it is still to come
		draw.fill(c.surface, area, theme.BG)
	} else {
		marks_make()
		g_painting = true
		vectors_begin()
		from := ipc.now_us()
		page.paint(g_page, c.surface, g_scroll.x, g_scroll.y)
		cost_note(.Drawing, from)
		ahead := glide_goal().y
		pictures_ahead(ahead - area.h / 2, ahead + 2 * area.h)
		g_painting = false
		vector_room_drop()
	}
	if most := page_high() - area.h; most > 0 {
		length := max(area.h * area.h / (area.h + most), 24)
		draw.rounded_rect(c.surface, {area.x + area.w - 7, area.y + (area.h - length) * (g_scroll.y - int(g_page.l.page_from.y)) / most, 5, length}, 2, 0x9A9A9A)
	}
	if choosing() != 0 {
		options_draw(c)
	}
	hints_draw(c)
	c.surface = whole
	status_draw(c, area)
	c.input = input
	drawer_draw(c, &wish)
	popup_draw(c, &wish)
	suggest_draw(c, &wish)
	menu_draw(c, &wish)
	tip_draw(c)
	drag_draw(c)
	app.frame_end(c)
	g_view_due = false
	wish_do(wish)
}

// Whether something lies over that place, so that what is below it gets nothing.
covers :: proc "contextless" (at: [2]int) -> bool {
	return suggest_covers(at) || menu_covers(at) || drawer_covers(at) || popup_covers(at)
}

// What a click asks for, once the picture is done
Wish :: struct {
	what:   enum {
		None,
		Back,
		On,
		Reload,
		Stop,
		Show,
		Close,
		Close_Others, // but that one
		Tab_Duplicate,
		Tab_Detach,
		New,
		Type,
		Type_Inside, // in the middle of an empty tab
		Menu,
		Drawer, // that one
		Drawer_Go, // to what that row says
		Drawer_Behind, // in another tab
		Drawer_Drop,
		Drawer_Sure, // to do what cannot be taken back
		Drawer_Unsure,
		Drawer_Folder,
		Bar_Flip,
		Zoom_In,
		Zoom_Out,
		Zoom_Whole,
		Source,
		Save,
		Read,
		Scripts, // of this site, on or off
		Keep, // or not any more
		Bookmark, // that number
		Bookmark_Behind, // in another tab
		Bookmark_Drop,
		Suggestion, // that number
		Copy, // what is selected
		Link_Behind, // what the menu of the page is about
		Link_Copy,
		Picture_Behind,
		Picture_Copy,
		Picture_Save,
	},
	number: int,
}

wish_do :: proc "contextless" (w: Wish) {
	switch w.what {
	case .None:   return
	case .Back:   history_go(-1)
	case .On:     history_go(1)
	case .Reload:
		if g_scripts.swallow { // that click has ended a script
			g_scripts.swallow = false
			return
		}
		reload()
	case .Stop:   stop()
	case .Show:   tab_show(w.number)
	case .Close:  tab_close(w.number)
	case .Close_Others:
		typing_leave()
		tab_close_others(w.number)
	case .Tab_Duplicate: tab_duplicate(w.number)
	case .Tab_Detach:    tab_detach(w.number)
	case .New:
		if _, ok := tab_new(); ok {
			bar_type(inside = true)
		}
	case .Type:          bar_type()
	case .Type_Inside:   bar_type(inside = true)
	case .Menu:          menu_flip()
	case .Drawer:        drawer_flip(Drawer(w.number))
	case .Drawer_Go:     drawer_go(w.number, new_tab = false)
	case .Drawer_Behind: drawer_go(w.number, new_tab = true)
	case .Drawer_Drop:   drawer_drop(w.number)
	case .Drawer_Sure:   drawer_sure(all = true)
	case .Drawer_Unsure: g_drawer.sure = 0
	case .Drawer_Folder: drawer_folder()
	case .Bar_Flip:      shelf_flip()
	case .Zoom_In:       zoom_set(g_zoom + 10)
	case .Zoom_Out:      zoom_set(g_zoom - 10)
	case .Zoom_Whole:    zoom_set(100)
	case .Source:        source_flip()
	case .Save:          page_save()
	case .Read:    reader_flip()
	case .Scripts: scripts_flip()
	case .Keep:    bookmark_flip()
	case .Bookmark, .Bookmark_Behind: bookmark_go(w.number, new_tab = w.what == .Bookmark_Behind)
	case .Bookmark_Drop: bookmark_remove(w.number)
	case .Suggestion: suggest_go(w.number, new_tab = false)
	case .Copy:           selection_copy()
	case .Link_Behind:    popup_link_open()
	case .Link_Copy:      popup_link_copy()
	case .Picture_Behind: popup_picture_open()
	case .Picture_Copy:   popup_picture_copy()
	case .Picture_Save:   popup_picture_save()
	}
	g_view_due = true
}

// A line that is being typed, with its caret in sight. All characters that are typed are as wide as each other.
typing_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, t: ^Typing) {
	room := max(r.w / c.text.width - 1, 1)
	text := typing_text(t)
	from := max(t.caret - room, 0)
	for from < t.count && t.bytes[from] & 0xC0 == 0x80 {
		from += 1
	}
	if t.all {
		draw.fill(c.surface, {r.x, r.y + 2, min(ui.text_columns(text[from:]) * c.text.width, r.w), r.h - 4}, theme.SELECTED)
	}
	ui.label(c, r, text[from:], theme.FG_HI)
	x := r.x + ui.text_columns(text[from:max(t.caret, from)]) * c.text.width
	draw.fill(c.surface, {x, r.y + (r.h - c.text.height) / 2, theme.BORDER_SIZE, c.text.height}, theme.FG_HI)
}

@(private = "file")
options_draw :: proc "contextless" (c: ^ui.Context) {
	o := out_of(choosing())
	if o == nil {
		choosing_end()
		return
	}
	columns := 8
	for i in 0 ..< min(g_options.count, 200) {
		columns = max(columns, min(ui.text_columns(option_label(i)), 60))
	}
	line := ui.line_height(c)
	size := [2]int{ui.columns(c, columns) + 5 * theme.PADDING, min(g_options.count, OPTIONS_IN_SIGHT) * line + 2 * theme.PADDING}
	place := page.rect_of(g_page, o)
	at := [2]int{g_view.x + int(place.x) - g_scroll.x, g_view.y + int(place.y + place.h) - g_scroll.y}
	if at.y + size.y > g_view.y + g_view.h {
		at.y = max(at.y - int(place.h) - size.y, g_view.y)
	}
	at.x = clamp(at.x, g_view.x, max(g_view.x + g_view.w - size.x, g_view.x))
	g_options_area = {at.x, at.y, size.x, size.y}
	rows, click := ui.list(c, ui.panel(c, g_options_area, theme.BG, theme.BORDER_HI), &g_options)
	for r, i in ui.list_row(&rows) {
		ui.label(c, r, option_label(i), theme.FG_HI if i == g_options.picked else theme.FG)
	}
	if click != .None {
		option_take()
		g_view_due = true
	}
}

@(private = "file")
status_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) {
	line := ui.line_height(c)
	r := draw.Rect{area.x, area.y + area.h - line, area.w, line}
	if g_keys == .Find {
		draw.fill(c.surface, r, theme.SURFACE)
		inside := draw.Rect{r.x + theme.PADDING, r.y, r.w - 2 * theme.PADDING, r.h}
		p: ui.Phrase
		if g_find.count > 0 {
			if g_found_total == 0 {
				ui.phrase_add(&p, "not there")
			} else {
				ui.phrase_number(&p, u64(g_found_at))
				ui.phrase_add(&p, " of ")
				ui.phrase_number(&p, u64(g_found_total))
			}
		}
		ui.label(c, inside, ui.phrase_text(&p), theme.MUTED_HI, .Right)
		ui.label_next(c, &inside, "/", theme.ACCENT)
		typing_draw(c, inside, &g_find)
		return
	}
	t := tab()
	p: ui.Phrase
	whole: [SITE_SHOWN_BYTES + url.BYTES_MOST + 4]u8
	text, color := "", theme.FG
	if g_hints.is_on {
		ui.phrase_add(&p, "Opens in a new tab" if g_hints.new_tab else "Follows", ". Esc ends it")
		text = ui.phrase_text(&p)
	} else if note := note_text(); note != "" {
		text = note
	} else if t.wrong_count > 0 {
		text, color = string(t.wrong[:t.wrong_count]), theme.ERR
	} else if g_hover.count > 0 {
		text = address_text(&g_hover)
		shown: [SITE_SHOWN_BYTES]u8
		room := area.w - SCROLL_BAR - 2 * theme.GAP_OUT - 4 * theme.PADDING - ui.columns(c, len("https://"))
		if readable, is_other := site_shown(c, &shown, address_host(text), room); is_other && is_web(text) { // before the address, which stays whole
			count := copy(whole[:], readable)
			count += copy(whole[count:], "  ")
			text = string(whole[:count + copy(whole[count:], text)])
		}
	} else if number := max(shelf_at(c.pointer), card_at(c.pointer)); number >= 0 {
		path: [ipc.PATH_BYTES_MOST + 8]u8
		text = bookmark_address(&g_bookmarks[number], path[:])
	} else if g_saving.is_on {
		ui.phrase_add(&p, "Saving ", saving_name()[:min(g_saving.name_count, 60)], "  ")
		ui.phrase_number(&p, u64(g_saving.count / 1024))
		if g_saving.whole > 0 {
			ui.phrase_add(&p, " of ")
			ui.phrase_number(&p, u64(g_saving.whole / 1024))
		}
		ui.phrase_add(&p, " KiB")
		text = ui.phrase_text(&p)
	} else if count := loading_count(); count > 0 {
		ui.phrase_add(&p, "Loading ")
		if resource_of(t.pending) != nil { // the address above is still that of the page on show
			host := address_host(address_text(&t.address))
			ui.phrase_add(&p, host if len(host) <= HOST_MOST else "…", host[len(host) - HOST_MOST:] if len(host) > HOST_MOST else "", "  ")
		}
		if r := resource_of(t.pending); r != nil && r.count > 0 {
			ui.phrase_number(&p, u64(r.count / 1024))
			ui.phrase_add(&p, " KiB")
		} else if resource_of(t.pending) == nil {
			ui.phrase_number(&p, u64(count))
			ui.phrase_add(&p, " more" if count > 1 else " more part")
		}
		text = ui.phrase_text(&p)
	}
	if text == "" {
		return
	}
	// It floats in the corner, and makes way for the pointer.
	r.h = line + theme.GAP_IN
	r.w = min(ui.text_columns(text) * c.text.width + 4 * theme.PADDING, area.w - SCROLL_BAR - 2 * theme.GAP_OUT)
	r.x, r.y = area.x + theme.GAP_OUT, area.y + area.h - r.h - theme.GAP_OUT
	if draw.contains(draw.inset(r, -theme.GAP_OUT), c.pointer) {
		r.x = area.x + area.w - r.w - theme.GAP_OUT - SCROLL_BAR
	}
	draw.shadow(c.surface, r, r.h / 2, 12, 100, 3)
	draw.rounded_box(c.surface, r, r.h / 2, 1, theme.SURFACE, theme.LINE)
	ui.label(c, {r.x + 2 * theme.PADDING, r.y, r.w - 4 * theme.PADDING, r.h}, text, color)
}
