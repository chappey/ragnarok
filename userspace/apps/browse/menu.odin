package browse

import "lib:draw"
import "lib:strconv"
import "lib:ui"
import "lib:ui/keys"
import "lib:ui/theme"

// The menu of the window, below its button at the right. [doc:services/65-browse#65] (65.17)

@(private = "file")
Item :: struct {
	sign:       Sign,
	text, keys: string,
	wish:       Wish,
}

@(private = "file")
ZOOM_ITEM :: 6
@(private = "file", rodata)
g_items := [?]Item {
	{.Plus, "New tab", "Ctrl+T", {what = .New}},
	{.Ribbon, "Bookmarks", "Ctrl+B", {.Drawer, int(Drawer.Bookmarks)}},
	{.Clock, "History", "Ctrl+H", {.Drawer, int(Drawer.History)}},
	{.Download, "Downloads", "Ctrl+J", {.Drawer, int(Drawer.Downloads)}},
	{.Star_Bar, "Show bookmarks bar", "Ctrl+Shift+B", {what = .Bar_Flip}},
	{.Book, "Reader mode", "R", {what = .Read}},
	{.Zoom, "Zoom", "", {what = .Zoom_Whole}},
	{.Script, "Run scripts of this site", "J", {what = .Scripts}},
	{.Code, "View source", "Ctrl+U", {what = .Source}},
	{.Save, "Save page", "Ctrl+S", {what = .Save}},
	{.Keys, "Keys", "", {.Drawer, int(Drawer.Keys)}},
}
@(private = "file")
g_picked: int // -1: none yet
@(private = "file")
g_area: draw.Rect

menu_flip :: proc "contextless" () {
	if g_keys == .Menu {
		g_keys = .Page
		return
	}
	focus_set(0)
	g_keys, g_picked, g_area = .Menu, -1, {}
}

menu_covers :: proc "contextless" (at: [2]int) -> bool {
	return g_keys == .Menu && draw.contains(g_area, at)
}

menu_key :: proc "contextless" (key: keys.Key) {
	count := len(g_items)
	switch key {
	case keys.ESCAPE:                   g_keys = .Page
	case keys.DOWN, keys.TAB, 'j':      g_picked = (g_picked + 1) % count
	case keys.UP, keys.SHIFT | keys.TAB, 'k': g_picked = (max(g_picked, 0) + count - 1) % count
	case keys.LEFT, '-':                wish_do({what = .Zoom_Out})
	case keys.RIGHT, '+', '=':          wish_do({what = .Zoom_In})
	case keys.ENTER, ' ':
		if g_picked >= 0 {
			wish := g_items[g_picked].wish
			g_keys = .Page
			wish_do(wish)
		}
	}
}

menu_draw :: proc "contextless" (c: ^ui.Context, wish: ^Wish) {
	if g_keys != .Menu {
		return
	}
	whole := c.surface.clip
	top := g_menu_place.y + g_menu_place.h + theme.GAP_IN
	line := min(ui.line_height(c) + 2 * theme.GAP_IN, (whole.h - top - 4 * theme.GAP_IN) / len(g_items))
	width := min(ui.columns(c, 36) + 4 * theme.PADDING, whole.w)
	g_area = {max(whole.x + whole.w - width - theme.GAP_OUT, whole.x), top, width, len(g_items) * line + 2 * (theme.GAP_IN + theme.GAP_OUT + 1)}
	float_draw(c, g_area)
	rest := draw.inset(g_area, theme.GAP_IN)
	size := sign_size(c)
	for &item, i in g_items {
		if i == 1 || i == 5 {
			gap := draw.split_top(&rest, theme.GAP_OUT + 1)
			draw.fill(c.surface, {gap.x + theme.GAP_IN, gap.y + theme.GAP_IN, gap.w - 2 * theme.GAP_IN, 1}, theme.LINE)
		}
		r := draw.split_top(&rest, line)
		is_picked := i == g_picked || draw.contains(r, c.pointer)
		if is_picked {
			draw.rounded_rect(c.surface, r, theme.RADIUS - 2, theme.SELECTED if i == g_picked else theme.HOVER)
		}
		inside := draw.Rect{r.x + theme.PADDING, r.y, r.w - 2 * theme.PADDING, r.h}
		sign_draw(c.surface, draw.split_left(&inside, size), item.sign, size, theme.FG if is_picked else theme.MUTED_HI)
		draw.split_left(&inside, 3 * theme.GAP_IN)
		if i == ZOOM_ITEM {
			zoom_draw(c, &inside, wish)
		} else if ui.clicked(c, r) {
			wish^ = item.wish
			g_keys = .Page
		}
		text := item.text
		#partial switch item.wish.what {
		case .Bar_Flip: text = "Hide bookmarks bar" if has_shelf() else text
		case .Read:     text = "Leave reader mode" if tab().reader else text
		case .Scripts:  text = "Stop scripts of this site" if g_scripts.state == .On || g_scripts.state == .Ended else text
		}
		ui.label(c, inside, item.keys, theme.MUTED_HI, .Right)
		ui.label(c, inside, text, theme.FG_HI if is_picked else theme.FG)
	}
}

// Smaller, how large it is, and larger. A click on the middle makes it as it was.
@(private = "file")
zoom_draw :: proc "contextless" (c: ^ui.Context, inside: ^draw.Rect, wish: ^Wish) {
	side := inside.h
	for part in 0 ..< 3 {
		r := draw.split_right(inside, side if part != 1 else ui.columns(c, 6))
		if draw.contains(r, c.pointer) {
			draw.rounded_rect(c.surface, draw.inset(r, 1), theme.RADIUS - 2, theme.BORDER_HI)
		}
		digits: [20]u8
		p: ui.Phrase
		switch part {
		case 0: sign_draw(c.surface, r, .Plus, sign_size(c) - 2, theme.FG)
		case 1:
			ui.phrase_add(&p, strconv.format_u64(&digits, u64(g_zoom)), "%")
			ui.label(c, r, ui.phrase_text(&p), theme.FG_HI, .Center)
		case 2: draw.line_smooth(c.surface, {f32(r.x + r.w / 2) - 4, f32(r.y) + f32(r.h) / 2}, {f32(r.x + r.w / 2) + 4, f32(r.y) + f32(r.h) / 2}, 1.4, theme.FG)
		}
		if ui.clicked(c, r) { // and the menu stays
			wish.what = .Zoom_In if part == 0 else .Zoom_Whole if part == 1 else .Zoom_Out
		}
	}
}

// The ground of what lies over the page, with its shadow.
float_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	draw.shadow(c.surface, r, theme.RADIUS_HIGH, 24, 120, 6)
	draw.rounded_box(c.surface, r, theme.RADIUS_HIGH, 1, theme.SURFACE, theme.LINE)
}