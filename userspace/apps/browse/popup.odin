package browse

import "lib:draw"
import "lib:draw/image"
import "lib:ipc"
import "lib:strings"
import "lib:ui"
import "lib:ui/theme"
import "lib:web/page"

// The menu of a bookmark, a tab or what is on the page, which the right button opens beside it.
// [doc:services/65-browse#65] (65.17, 65.25, 65.28)

Popup :: enum u8 {
	None,
	Bookmark,
	Tab,
	Page,
}

// What the menu of the page is about. The page can change below it, so nothing here is a place in its tree.
@(private = "file")
g_link: Address
@(private = "file")
g_picture: Key

@(private = "file")
g_popup: struct {
	of:     Popup,
	number: int, // of the bookmark or tab
	place:  draw.Rect, // where that is
	area:   draw.Rect,
}

@(private = "file")
Choice :: struct {
	text:    string,
	sign:    Sign,
	wish:    Wish,
	is_dead: bool, // there is nothing for it to do
}

popup_open :: proc "contextless" (of: Popup, number: int, place: draw.Rect) {
	g_popup = {of, number, place, {}}
}

page_popup_open :: proc "contextless" (at: [2]int) {
	node := node_at(at)
	g_link, g_picture = {}, {}
	if link := page.link_of(g_page, node); link != 0 {
		link_address(link, &g_link)
	}
	if node != 0 {
		g_picture, _, _ = picture_find(node, "", 0, asks = false)
	}
	popup_open(.Page, 0, {at.x, at.y - theme.GAP_IN, 0, 0})
}

// The address of the picture, or "" if it has none that could be opened: it came with the page.
@(private = "file")
picture_address :: proc "contextless" () -> string {
	r := resource_of(g_picture)
	return address_text(&r.url) if r != nil && is_web(address_text(&r.url)) else ""
}

popup_link_open :: proc "contextless" () {
	tab_behind(address_text(&g_link))
}

popup_link_copy :: proc "contextless" () {
	address_copy(address_text(&g_link))
}

popup_picture_open :: proc "contextless" () {
	tab_behind(picture_address())
}

popup_picture_copy :: proc "contextless" () {
	address_copy(picture_address())
}

popup_picture_save :: proc "contextless" () {
	r := resource_of(g_picture)
	if r == nil || r.state != .Done {
		return
	}
	address, data := picture_address(), resource_bytes(r)
	how: [128]u8
	count := 0
	if name := last_name(address); !strings.contains_byte(name, '.') { // then what it is says which program is for it
		count = copy(how[:], "filename=")
		count += copy(how[count:], name[:min(len(name), 80)] if name != "" else "picture")
		switch {
		case image.is_gif(data):                      count += copy(how[count:], ".gif")
		case strings.starts_fold(string(data), "\x89PNG"): count += copy(how[count:], ".png")
		case strings.starts_fold(string(data), "\xFF\xD8"): count += copy(how[count:], ".jpg")
		case strings.starts_fold(string(data), "RIFF"):    count += copy(how[count:], ".webp")
		case r.vector:                                count += copy(how[count:], ".svg")
		}
	}
	if wrong := save_begin(g_picture, string(how[:count]), address, len(data)); wrong != "" {
		note_set(wrong)
		return
	}
	save_put(data) // what goes wrong comes out at the end
	save_end("")
}

address_copy :: proc "contextless" (text: string) {
	if text != "" {
		ipc.clip_copy(transmute([]u8)text)
		note_set("Copied ", text)
	}
}

popup_covers :: proc "contextless" (at: [2]int) -> bool {
	return g_popup.of != .None && draw.contains(g_popup.area, at)
}

// True if there was one.
popup_close :: proc "contextless" () -> (was: bool) {
	was, g_popup.of = g_popup.of != .None, .None
	return
}

popup_draw :: proc "contextless" (c: ^ui.Context, wish: ^Wish) {
	number := g_popup.number
	switch g_popup.of {
	case .None:
	case .Bookmark:
		if number < g_bookmark_count {
			choices_draw(c, wish, {
				{text = "Open in a new tab", sign = .Plus, wish = {.Bookmark_Behind, number}},
				{text = "All bookmarks", sign = .Ribbon, wish = {.Drawer, int(Drawer.Bookmarks)}},
				{text = "Remove", sign = .Trash, wish = {.Bookmark_Drop, number}},
			})
		} else {
			g_popup.of = .None
		}
	case .Tab:
		if number < g_tab_count {
			is_alone := g_tab_count == 1
			choices_draw(c, wish, {
				{text = "New tab", sign = .Plus, wish = {what = .New}},
				{text = "Duplicate tab", sign = .Copy, wish = {.Tab_Duplicate, number}},
				{text = "Move to new window", sign = .Window, wish = {.Tab_Detach, number}, is_dead = is_alone},
				{text = "Close tab", sign = .Cross, wish = {.Close, number}},
				{text = "Close other tabs", sign = .Cross, wish = {.Close_Others, number}, is_dead = is_alone},
			})
		} else {
			g_popup.of = .None
		}
	case .Page:
		choices: [7]Choice
		count := 0
		add :: proc "contextless" (choices: ^[7]Choice, count: ^int, text: string, sign: Sign, what: type_of(Wish{}.what), is_dead := false) {
			choices[count^] = {text, sign, {what = what}, is_dead}
			count^ += 1
		}
		if g_link.count > 0 {
			add(&choices, &count, "Open link in new tab", .Plus, .Link_Behind, !is_web(address_text(&g_link)))
			add(&choices, &count, "Copy link address", .Copy, .Link_Copy)
		}
		if r := resource_of(g_picture); r != nil {
			add(&choices, &count, "Open image in new tab", .Window, .Picture_Behind, picture_address() == "")
			add(&choices, &count, "Save image", .Save, .Picture_Save, r.state != .Done)
			add(&choices, &count, "Copy image address", .Copy, .Picture_Copy, picture_address() == "")
		}
		if g_has_selection {
			add(&choices, &count, "Copy", .Copy, .Copy)
		}
		if g_link.count == 0 && resource_of(g_picture) == nil {
			t, e := tab(), entry()
			has_source := e != nil && resource_of(e.key) != nil
			add(&choices, &count, "Back", .Back, .Back, t.at == 0)
			add(&choices, &count, "Forward", .Forward, .On, t.at + 1 >= t.count)
			add(&choices, &count, "Reload", .Reload, .Reload)
			add(&choices, &count, "Save page", .Save, .Save, !has_source)
			add(&choices, &count, "Back to the page" if e != nil && e.source else "View page source", .Code, .Source, !has_source)
		}
		choices_draw(c, wish, choices[:count])
	}
}

@(private = "file")
choices_draw :: proc "contextless" (c: ^ui.Context, wish: ^Wish, choices: []Choice) {
	line, size := ui.line_height(c) + 2 * theme.GAP_IN, sign_size(c)
	columns := 19
	for choice in choices {
		columns = max(columns, ui.text_columns(choice.text) + 1)
	}
	width := ui.columns(c, columns) + size + 7 * theme.GAP_IN
	p := &g_popup
	x, y := clamp(p.place.x, 0, max(g_view.x + g_view.w - width, 0)), p.place.y + p.place.h + theme.GAP_IN
	p.area = {x, y, width, len(choices) * line + 2 * theme.GAP_IN}
	if y + p.area.h > g_view.y + g_view.h {
		p.area.y = max(p.place.y - theme.GAP_IN - p.area.h, 0)
	}
	float_draw(c, p.area)
	area := draw.inset(p.area, theme.GAP_IN)
	for choice in choices {
		r := draw.split_top(&area, line)
		if draw.contains(r, c.pointer) && !choice.is_dead {
			draw.rounded_rect(c.surface, r, theme.RADIUS - 2, theme.HOVER)
		}
		if ui.clicked(c, r) && !choice.is_dead {
			wish^ = choice.wish
			p.of = .None
		}
		color := theme.MUTED if choice.is_dead else theme.ERR if choice.wish.what == .Bookmark_Drop else theme.FG
		draw.split_left(&r, theme.PADDING)
		sign_draw(c.surface, draw.split_left(&r, size), choice.sign, size, color)
		draw.split_left(&r, theme.PADDING)
		ui.label(c, r, choice.text, color)
	}
}
