package sheet

import "lib:document/formulas"
import "lib:document/sheet"
import "lib:draw"
import "lib:ipc"
import "lib:ui"
import "lib:ui/theme"

/*
The sheets of a file below the grid. The window has a cursor and a place for the open one, and keeps those of the others here.
While a formula is typed another one can be opened to point at its cells; the cell that is typed stays where it is.
*/

TAB_SIGNS :: 24 // our choice: of a name

g_views: [sheet.TABS_MOST]struct { // where the user was, by the index of a sheet
	cursor, anchor, first: formulas.Cell,
	whole: Whole,
}
g_view_tab: u8 // the one whose view the window has
g_tab_places: [sheet.TABS_MOST]draw.Rect // of the last picture, in the order of the list. Empty if it is out of sight
g_tab_first: int // the first in sight
g_tab_moving: int // the one that is dragged
g_tab_over: int // where it would go
g_tab_click_us: u64
g_tab_clicked: int
g_tab_input: ui.Field // its new name
g_tab_named: u8 // the index of the one that gets it

// Keeps the view of the sheet that was open and takes that of the one that is now, however that came about.
view_follow :: proc "contextless" () {
	now := g_sheet.tab.index
	if now == g_view_tab {
		return
	}
	g_views[g_view_tab] = {g_cursor, g_anchor, g_first, g_whole}
	v := &g_views[now]
	g_cursor, g_anchor, g_first, g_whole = v.cursor, v.anchor, v.first, v.whole
	g_view_tab = now
	g_follows = false
}

tab_show :: proc "contextless" (t: ^sheet.Tab) {
	sheet.tab_open(&g_sheet, t)
	view_follow()
}

// Opens another sheet, for the user. What is typed is taken, unless it is a formula that can point at a cell there.
tab_go :: proc "contextless" (t: ^sheet.Tab) {
	if t == g_sheet.tab {
		return
	}
	if g_mode == .Type {
		if can_point() || g_type.points {
			tab_show(t)
			g_type.from, g_type.to = g_cursor, g_cursor
			return
		}
		if !type_end() {
			return
		}
	}
	g_mode = .Grid
	tab_show(t)
}

tab_step :: proc "contextless" (by: int) {
	place := sheet.tab_place(&g_sheet, g_sheet.tab) + by
	if place >= 0 && place < g_sheet.list.count {
		tab_go(sheet.tab_at(&g_sheet, place))
	}
}

// Whether what is typed goes into a cell of a sheet that is not on show
is_away :: proc "contextless" () -> bool {
	return g_mode == .Type && g_sheet.tab != g_type.tab
}

tab_new :: proc "contextless" () {
	name: [sheet.NAME_BYTES]u8
	step_begin()
	if sheet.tab_add(&g_sheet, sheet.name_next(&g_sheet, &name), sheet.tab_place(&g_sheet, g_sheet.tab) + 1) {
		g_views[g_sheet.tab.index], g_fitted[g_sheet.tab.index] = {}, {}
	}
	if step_end() {
		view_follow()
		note_set(false, "A new sheet. Alt+R gives it a name")
	}
}

tab_delete :: proc "contextless" () {
	if g_sheet.list.count == 1 {
		note_set(true, "This is the only sheet")
		return
	}
	buffer: [sheet.NAME_BYTES]u8
	name := string(buffer[:copy(buffer[:], sheet.tab_name(g_sheet.tab))])
	step_begin()
	sheet.tab_delete(&g_sheet, g_sheet.tab)
	if step_end() {
		view_follow()
		note_set(false, "Deleted ", name, ". Ctrl+Z brings it back")
	}
}

tab_move :: proc "contextless" (t: ^sheet.Tab, place: int) {
	step_begin()
	sheet.tab_move(&g_sheet, t, place)
	step_end()
}

name_begin :: proc "contextless" () {
	g_mode, g_tab_named = .Name, g_sheet.tab.index
	ui.field_set(&g_tab_input, sheet.tab_name(g_sheet.tab))
}

// Takes the name, or says why not and leaves it to be changed.
name_end :: proc "contextless" () {
	t := &g_sheet.tabs[g_tab_named]
	name := formulas.trim(ui.field_text(&g_tab_input))
	if fault := sheet.name_check(&g_sheet, name, t); fault != .None {
		note_set(true, sheet.name_fault_text(fault))
		return
	}
	g_mode = .Grid
	step_begin()
	sheet.tab_rename(&g_sheet, t, name)
	step_end()
}

// -- The bar --

// The place in the list of what is there, or -1
@(private="file")
tab_under :: proc "contextless" (p: [2]int) -> int {
	for place, i in g_tab_places[:g_sheet.list.count] {
		if draw.contains(place, p) {
			return i
		}
	}
	return -1
}

// True if a tab was pressed.
tabs_press :: proc "contextless" (p: [2]int) -> bool {
	i := tab_under(p)
	if i < 0 {
		return false
	}
	now := ipc.now_us()
	twice := now - g_tab_click_us < TWICE_US && g_tab_clicked == i
	g_tab_click_us, g_tab_clicked = now, i
	tab_go(sheet.tab_at(&g_sheet, i))
	if g_mode == .Type {
		return true
	}
	if twice {
		name_begin()
		return true
	}
	g_mode = .Grid
	g_drag, g_tab_moving, g_tab_over = .Tab, i, i
	return true
}

tabs_drag :: proc "contextless" (p: [2]int) {
	if i := tab_under({p.x, g_tab_places[g_tab_moving].y}); i >= 0 {
		g_tab_over = i
	}
}

tabs_release :: proc "contextless" () {
	if g_tab_over != g_tab_moving {
		tab_move(sheet.tab_at(&g_sheet, g_tab_moving), g_tab_over)
	}
}

tabs_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	g_tab_places = {}
	if draw.is_empty(r) {
		return
	}
	r := r
	s := &g_sheet
	width_of :: proc "contextless" (c: ^ui.Context, place: int) -> int {
		return ui.columns(c, min(ui.text_columns(sheet.tab_name(sheet.tab_at(&g_sheet, place))), TAB_SIGNS) + 2)
	}
	adds := draw.Rect{r.x, r.y, ui.columns(c, 3), r.h}
	r.w = max(r.w - adds.w - theme.GAP_IN, 0)

	// The open one is in sight, and there is no gap at the end while others are left of it
	open := sheet.tab_place(s, s.tab)
	if c.wheel != 0 && draw.contains(r, c.pointer) {
		g_tab_first -= c.wheel
	} else if s.tab.index != g_tab_shown || r.w != g_tab_width {
		room := r.w
		least := open
		for ; least >= 0; least -= 1 {
			if room -= width_of(c, least) + theme.GAP_IN; room < 0 {
				break
			}
		}
		g_tab_first = clamp(g_tab_first, min(least + 1, open), open)
	}
	g_tab_shown, g_tab_width = s.tab.index, r.w
	least, room := s.list.count - 1, r.w
	for ; least >= 0; least -= 1 {
		if room -= width_of(c, least) + theme.GAP_IN; room < 0 {
			break
		}
	}
	g_tab_first = clamp(g_tab_first, 0, min(least + 1, s.list.count - 1))

	x := r.x
	over: draw.Rect
	for i in g_tab_first ..< s.list.count {
		w := width_of(c, i)
		if x + min(w, ui.columns(c, 4)) > r.x + r.w {
			break
		}
		place := draw.Rect{x, r.y, min(w, r.x + r.w - x), r.h}
		g_tab_places[i] = place
		t := sheet.tab_at(s, i)
		is_open, is_under := t == s.tab, draw.contains(place, c.pointer)
		if is_open || is_under {
			draw.rounded_box(c.surface, place, theme.RADIUS, 1, theme.SELECTED if is_open else theme.HOVER, theme.ACCENT if is_open else theme.BORDER_HI)
		}
		if is_under {
			over = place
		}
		ui.label(c, {place.x + c.text.width, place.y, place.w - 2 * c.text.width, place.h}, sheet.tab_name(t), theme.FG_HI if is_open else theme.MUTED_HI)
		x += place.w + theme.GAP_IN
	}
	if g_drag == .Tab && g_tab_over != g_tab_moving {
		at := g_tab_places[g_tab_over]
		draw.fill(c.surface, {at.x - 3 if g_tab_over < g_tab_moving else at.x + at.w + 1, at.y, 2, at.h}, theme.ACCENT)
	}
	adds.x = x
	if ui.button(c, adds, "+", color = theme.MUTED_HI) && g_mode != .Format {
		if g_mode != .Type || type_end() {
			g_mode = .Grid
			tab_new()
		}
	}
	if g_mode == .Name || g_drag != .None {
		return
	}
	// Above the bar, as the status line is below it
	end := c.surface.clip.y + c.surface.clip.h
	adds.h, over.h = end - adds.y, end - over.y if over.w > 0 else 0
	if draw.contains({adds.x, adds.y, adds.w, r.h}, c.pointer) {
		ui.tooltip(c, adds, "One more sheet, Shift+F11")
	} else if !draw.is_empty(over) {
		ui.tooltip(c, over, "Two clicks or Alt+R name it, pulling moves it, Alt+Delete deletes it" if c.surface.clip.w >= ui.columns(c, 72) else "Alt+R names it, Alt+Delete deletes it")
	}
}

@(private="file")
g_tab_shown: u8 // as of the last picture
@(private="file")
g_tab_width: int
