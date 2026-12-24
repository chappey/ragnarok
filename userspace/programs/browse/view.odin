package browse

import "lib:app"
import "lib:draw"
import "lib:ipc"
import "lib:page"
import "lib:theme"
import "lib:ui"

// The window: tabs, the bar with the address, the page, and what is said at the bottom.

SCROLL_BAR :: 10 // our choice
OPTIONS_IN_SIGHT :: 12 // our choice

g_ui: ui.Context
g_view: draw.Rect // of the page
g_bar: Typing // the address that is being typed
g_field: draw.Rect // where that is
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
		return
	}
	c := &g_ui
	area := c.surface.clip
	line := ui.line_height(c)
	wish := Wish{}
	if g_tab_count > 1 {
		tabs_draw(c, draw.split_top(&area, line + theme.GAP_IN), &wish)
	}
	bar_draw(c, draw.split_top(&area, line + 2 * theme.GAP_IN), &wish)
	// What lies below the list of suggestions does not see the pointer.
	input := c.input
	if suggest_covers(c.pointer) || suggest_covers(c.pressed_at) {
		c.input = {pointer = -1, pressed_at = -1}
	}
	g_shelf = {}
	if has_shelf() {
		g_shelf = draw.split_top(&area, line + 2 * theme.GAP_IN)
		shelf_draw(c, &wish)
	}
	if area != g_view {
		hints_end()
		if area.w != g_view.w {
			page_now(.Looks)
		}
		g_view = area
		scroll_to(g_scroll)
	}
	page_step(ipc.now_us())
	whole := c.surface
	c.surface = draw.clipped(whole, area)
	marks_make()
	g_painting = true
	vectors_begin()
	page.paint(g_page, c.surface, g_scroll.x, g_scroll.y)
	ahead := glide_goal().y
	pictures_ahead(ahead - area.h / 2, ahead + 2 * area.h)
	g_painting = false
	vector_room_drop()
	if most := int(g_page.l.page_height) - area.h; most > 0 {
		length := max(area.h * area.h / (area.h + most), 24)
		draw.rounded_rect(c.surface, {area.x + area.w - 7, area.y + (area.h - length) * g_scroll.y / most, 5, length}, 2, 0x9A9A9A)
	}
	if g_choosing != 0 {
		options_draw(c)
	}
	hints_draw(c)
	c.surface = whole
	shelf_menu_draw(c, &wish)
	status_draw(c, area)
	c.input = input
	suggest_draw(c, &wish)
	app.frame_end(c)
	g_view_due = false
	wish_do(wish)
}

// What a click on the bar asks for, once the picture is done
Wish :: struct {
	what:   enum {
		None,
		Back,
		On,
		Reload,
		Stop,
		Show,
		Close,
		New,
		Type,
		Read,
		Keep, // or not any more
		Bookmark, // that number
		Bookmark_Behind, // in another tab
		Bookmark_Drop,
		Bookmarks,
		Suggestion, // that number
	},
	number: int,
}

@(private = "file")
wish_do :: proc "contextless" (w: Wish) {
	switch w.what {
	case .None:   return
	case .Back:   history_go(-1)
	case .On:     history_go(1)
	case .Reload: reload()
	case .Stop:   stop()
	case .Show:   tab_show(w.number)
	case .Close:  tab_close(w.number)
	case .New:
		if _, ok := tab_new(); ok {
			bar_type()
		}
	case .Type: bar_type()
	case .Read: reader_flip()
	case .Keep: bookmark_flip()
	case .Bookmark, .Bookmark_Behind: bookmark_go(w.number, new_tab = w.what == .Bookmark_Behind)
	case .Bookmark_Drop: bookmark_remove(w.number)
	case .Suggestion: suggest_go(w.number, new_tab = false)
	case .Bookmarks:
		g_keys = .Page
		navigate(g_tab, BOOKMARKS, "")
	}
	g_view_due = true
}

@(private = "file")
tabs_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, wish: ^Wish) {
	draw.fill(c.surface, r, theme.BG)
	rest := draw.inset(r, theme.GAP_IN / 2)
	add := draw.split_right(&rest, ui.columns(c, 3))
	if ui.button(c, add, "+") {
		wish.what = .New
	}
	wide := min(rest.w / g_tab_count, ui.columns(c, 30))
	for &t, i in g_tabs[:g_tab_count] {
		at := draw.Rect{rest.x + i * wide, rest.y, wide - 2, rest.h}
		draw.rounded_rect(c.surface, at, theme.GAP_IN, theme.SELECTED if i == g_tab else theme.SURFACE)
		close := draw.split_right(&at, ui.columns(c, 3))
		if ui.button(c, close, "x", color = theme.MUTED_HI) {
			wish^ = {.Close, i}
		} else if ui.clicked(c, at) {
			wish^ = {.Show, i}
		}
		inner := draw.Rect{at.x + theme.GAP_IN, at.y, at.w - theme.GAP_IN, at.h}
		if resource_of(t.pending) != nil {
			ui.label_next(c, &inner, "* ", theme.ACCENT)
		}
		icon_draw(c, &inner, t.icon)
		ui.label(c, inner, string(t.title[:t.title_count]), theme.FG_HI if i == g_tab else theme.MUTED_HI)
	}
}

@(private = "file")
bar_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, wish: ^Wish) {
	draw.fill(c.surface, r, theme.BG)
	rest := draw.inset(r, theme.GAP_IN / 2)
	t := tab()
	small := ui.columns(c, 3)
	if ui.button(c, draw.split_left(&rest, small), "<", color = theme.FG if t.at > 0 else theme.MUTED) {
		wish.what = .Back
	}
	if ui.button(c, draw.split_left(&rest, small), ">", color = theme.FG if t.at + 1 < t.count else theme.MUTED) {
		wish.what = .On
	}
	busy := resource_of(t.pending) != nil
	if ui.button(c, draw.split_left(&rest, small), "x" if busy else "r") {
		wish.what = .Stop if busy else .Reload
	}
	if ui.button(c, draw.split_right(&rest, ui.columns(c, 6)), "Read", on = t.reader) {
		wish.what = .Read
	}
	if star_draw(c, draw.split_right(&rest, small)) {
		wish.what = .Keep
	}
	field := draw.Rect{rest.x + theme.GAP_IN, rest.y, rest.w - 2 * theme.GAP_IN, rest.h}
	g_field = field
	typing := g_keys == .Bar
	draw.rounded_rect(c.surface, field, theme.GAP_IN, theme.ACCENT if typing else theme.BORDER)
	draw.rounded_rect(c.surface, draw.inset(field, 1), theme.GAP_IN - 1, theme.SURFACE)
	if ui.clicked(c, field) && !typing {
		wish.what = .Type
	}
	inside := draw.Rect{field.x + theme.PADDING, field.y, field.w - 2 * theme.PADDING, field.h}
	if typing {
		typing_draw(c, inside, &g_bar)
		return
	}
	text := address_text(&t.address) if busy else ""
	if e := entry(); !busy && e != nil {
		text = address_text(&e.address)
		if text == START {
			text = ""
		} else if text == LOCAL {
			path: [ipc.PATH_BYTES_MOST + 8]u8
			ui.label(c, inside, app.folder_path(g_local, path[:]), theme.FG)
			return
		}
	}
	if text == "" {
		ui.label(c, inside, "An address, or words to look for", theme.MUTED)
		return
	}
	if !busy {
		icon_draw(c, &inside, t.icon)
	}
	if len(text) > 7 && text[:7] == "http://" { // whoever is on the way can read and change it
		ui.label_next(c, &inside, "not safe  ", theme.WARN)
	}
	ui.label(c, inside, text, theme.FG)
}

// A line that is being typed, with its caret in sight. All characters that are typed are as wide as each other.
@(private = "file")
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
	o := out_of(g_choosing)
	if o == nil {
		g_choosing = 0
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
	text, color := "", theme.FG
	if g_hints.is_on {
		ui.phrase_add(&p, "Opens in a new tab" if g_hints.new_tab else "Follows", ". Esc ends it")
		text = ui.phrase_text(&p)
	} else if note := note_text(); note != "" {
		text = note
	} else if g_hover.count > 0 {
		text = address_text(&g_hover)
	} else if number := shelf_at(c.pointer); number >= 0 {
		path: [ipc.PATH_BYTES_MOST + 8]u8
		text = bookmark_address(&g_bookmarks[number], path[:])
	} else if t.wrong_count > 0 {
		text, color = string(t.wrong[:t.wrong_count]), theme.ERR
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
	r.w = min(ui.text_columns(text) * c.text.width + 2 * theme.PADDING, area.w - SCROLL_BAR)
	draw.fill(c.surface, r, theme.SURFACE)
	draw.fill(c.surface, {r.x, r.y - 1, r.w, 1}, theme.BORDER)
	ui.label(c, {r.x + theme.PADDING, r.y, r.w - 2 * theme.PADDING, r.h}, text, color)
}
