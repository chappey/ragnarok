package launcher

import "lib:app"
import "lib:draw"
import "lib:opener"
import "lib:theme"
import "lib:tool"
import "lib:ui"

// The picture: a field to type in, the apps of every day, the list, and at the bottom the tabs.

// Our choices
MARGIN        :: 12 // pixels, around all
ROW_MORE      :: 10 // pixels that a row is higher than its text
NAME_COLUMNS  :: 16 // characters, for what has a word about it behind
FILE_COLUMNS  :: 32
VOLUME_WIDTH  :: 10
ABOUT_LEAST   :: 12 // no word about it is shown in less room
TILE_COLUMNS  :: 10 // in the strip
ROWS_LEAST    :: 5 // of the list, or there is no strip

g_strip_shown: int // of g_strip, as of the last picture
@(private = "file")
g_changed_event: u64 // the first one after the list was another one
@(private = "file")
g_top_shown: int // the first row, as of the last picture

view_draw :: proc "contextless" () {
	if !app.frame_begin(&g_ui) {
		return
	}
	c := &g_ui
	draw.fill(c.surface, c.surface.clip, theme.SURFACE)
	area := draw.inset(c.surface.clip, MARGIN)
	query_draw(draw.split_top(&area, c.text.height + 2 * MARGIN))
	draw.split_top(&area, theme.GAP_OUT)
	footer := draw.split_bottom(&area, c.text.height + ROW_MORE)
	draw.split_bottom(&area, theme.GAP_OUT)
	draw.fill(c.surface, {area.x, area.y + area.h + theme.GAP_IN - 1, area.w, 1}, theme.LINE)

	opened := strip_draw(&area)
	if g_list.count == 0 {
		empty_draw(area)
	}
	chosen := list_draw(area)
	tab, clicked := footer_draw(footer)
	is_new := g_changed || g_list.top != g_top_shown
	g_top_shown = g_list.top
	app.frame_end(c)
	g_changed_event = c.shown_event if is_new else min(g_changed_event, c.shown_event) // it can count from 0 again
	g_changed = false
	switch {
	case clicked:
		tab_show(tab)
		view_draw()
	case opened >= 0:
		g_strip_at = opened
		choose()
	case chosen >= 0:
		g_strip_at, g_list.picked = -1, chosen
		choose()
	}
}

row_height :: proc "contextless" () -> int {
	return g_ui.text.height + ROW_MORE
}

icon_size :: proc "contextless" () -> int {
	return clamp(int(g_ui.text.size), 16, ICON_MOST / 2)
}

// A ground with one line around it
@(private = "file")
pill :: proc "contextless" (r: draw.Rect, ground, line: u32) {
	draw.rounded_rect(g_ui.surface, r, theme.RADIUS_HIGH, line)
	draw.rounded_rect(g_ui.surface, draw.inset(r, 1), theme.RADIUS_HIGH - 1, ground)
}

// An icon off the left of `r`, with a gap behind it
@(private = "file")
icon_next :: proc "contextless" (r: ^draw.Rect, icon: Icon, color: u32) {
	size := icon_size()
	icon_draw(g_ui.surface, icon, draw.split_left(r, size + g_ui.text.width), size, color)
}

// Text with some of its letters in another color, and also underlined where that alone would not show. What has no room
// ends in a sign for that.
@(private = "file")
text_draw :: proc "contextless" (r: draw.Rect, text: string, color: u32, marks := Marks{}, mark_color: u32 = 0, underlined := false) {
	c := &g_ui
	r, room := r, max(r.w / c.text.width, 0)
	is_cut := ui.text_columns(text) > room
	left := room - 1 if is_cut else room
	for from := 0; from < len(text) && left > 0; {
		is_marked := from < TEXT_MOST && from in marks
		to := from
		count := 0
		for to < len(text) && count < left && (to < TEXT_MOST && to in marks) == is_marked {
			to += 1
			for to < len(text) && text[to] & 0xC0 == 0x80 {
				to += 1
			}
			count += 1
		}
		if is_marked && underlined {
			draw.fill(draw.clipped(c.surface, r), {r.x, r.y + (r.h + c.text.height) / 2, count * c.text.width, 1}, mark_color)
		}
		ui.label_next(c, &r, text[from:to], mark_color if is_marked else color)
		from, left = to, left - count
	}
	if is_cut && room > 0 {
		ui.label(c, r, "\u2026", color)
	}
}

@(private = "file")
query_draw :: proc "contextless" (r: draw.Rect) {
	c := &g_ui
	pill(r, theme.BG, theme.LINE)
	inside := draw.Rect{r.x + MARGIN, r.y, r.w - 2 * MARGIN, r.h}
	icon := Icon.Look
	switch search() {
	case .None:  icon = .Command if tab_now() == .Commands else .Look
	case .Sum:   icon = .Equals
	case .Files: icon = .Files
	case .Notes: icon = .Notes
	}
	icon_next(&inside, icon, theme.ACCENT)
	ui.text_input(c, inside, "", &g_query)
	if g_query.count == 0 {
		inside.x += c.text.width / 2
		inside.w -= c.text.width / 2
		hint := "Search apps, or type = / @ >"
		switch {
		case g_wallpapers:          hint = "Search wallpapers"
		case g_tab == .Windows:     hint = "Search windows"
		case g_tab == .Commands:    hint = "Search commands"
		}
		text_draw(inside, hint, theme.MUTED)
	}
}

// Of what color an icon is while it is not picked
@(private = "file")
item_color :: proc "contextless" (item: ^Item) -> u32 {
	if item.tab == .Commands {
		return theme.WARN if item.number >= u32(Command.Reboot) else theme.ACCENT
	}
	if item.tab == .Windows || g_wallpapers {
		return theme.MUTED_HI
	}
	switch item.category {
	case .System:    return theme.ACCENT
	case .Utilities: return theme.OK
	case .Media:     return theme.WARN
	case .Games:     return theme.CODE_CONSTANT
	case .Programs:
	}
	return theme.MUTED_HI
}

// The apps of every day, side by side, if there is room. Returns the one that was clicked, or -1.
@(private = "file")
strip_draw :: proc "contextless" (area: ^draw.Rect) -> (clicked: int) {
	c := &g_ui
	clicked, g_strip_shown = -1, 0
	size := icon_size() * 3 / 2
	height := size + c.text.height + 2 * MARGIN + theme.GAP_IN
	if !has_sections() || g_strip_count == 0 || area.h < height + (ROWS_LEAST + 1) * row_height() {
		g_strip_at = -1
		return
	}
	g_strip_shown = clamp(area.w / ui.columns(c, TILE_COLUMNS), 1, g_strip_count)
	g_strip_at = min(g_strip_at, g_strip_shown - 1)
	title := draw.split_top(area, row_height())
	draw.split_left(&title, theme.PADDING)
	ui.label(c, title, "Recent", theme.MUTED_HI)
	line := draw.split_top(area, height)
	draw.split_top(area, theme.GAP_IN)
	each := min((line.w + theme.GAP_OUT) / g_strip_shown, ui.columns(c, 2 * TILE_COLUMNS))
	for index, i in g_strip[:g_strip_shown] {
		item := &g_items[index]
		r := draw.Rect{line.x + i * each, line.y, each - theme.GAP_OUT, line.h}
		if ui.button(c, r, "") && c.pressed_event >= g_changed_event {
			clicked = i
		}
		is_picked := i == g_strip_at
		ground := theme.ACCENT if is_picked else theme.HOVER if draw.contains(r, c.pointer) else theme.BG
		pill(r, ground, theme.ACCENT if is_picked else theme.LINE)
		icon_draw(c.surface, item.icon, {r.x + (r.w - size) / 2, r.y + MARGIN, size, size}, size, theme.ON_ACCENT if is_picked else item_color(item))
		name: [NAME_MOST]u8
		label := draw.Rect{r.x + 2, r.y + r.h - MARGIN - c.text.height, r.w - 4, c.text.height}
		ui.label(c, label, name_shown(item, &name), theme.ON_ACCENT if is_picked else theme.FG, .Center)
	}
	return
}

// Programs of the system may be listed in capitals.
@(private = "file")
name_shown :: proc "contextless" (item: ^Item, into: ^[NAME_MOST]u8) -> string {
	name := item_name(item)
	if item.tab != .Apps || g_wallpapers {
		return name
	}
	for i in 0 ..< len(name) {
		into[i] = name[i] + ('a' - 'A') if name[i] >= 'A' && name[i] <= 'Z' else name[i]
	}
	return string(into[:len(name)])
}

// Returns the row that was clicked, or -1.
@(private = "file")
list_draw :: proc "contextless" (area: draw.Rect) -> (clicked: int) {
	c, l := &g_ui, &g_list
	area, height := area, row_height()
	clicked = -1
	l.rows = max(area.h / height, 0)
	last := max(l.count - l.rows, 0)
	if c.wheel != 0 && draw.contains(area, c.pointer) {
		l.top = clamp(l.top - c.wheel, 0, last)
		l.picked = clamp(l.picked, l.top, max(l.top + l.rows - 1, l.top)) // it stays in sight
		header_leave(-1 if l.picked > l.top else 1)
	}
	l.picked = clamp(l.picked, 0, max(l.count - 1, 0))
	l.top = clamp(l.top, l.picked - max(l.rows, 1) + 1, l.picked)
	if l.top > 0 && l.top == l.picked && is_header(l.top - 1) && l.rows > 1 {
		l.top -= 1 // the title above it is in sight too
	}
	l.top = clamp(l.top, 0, last)
	if last > 0 && l.rows > 0 {
		bar := draw.split_right(&area, theme.GAP_OUT)
		length := max(area.h * l.rows / l.count, height)
		draw.rounded_rect(c.surface, {bar.x + bar.w - theme.GAP_IN, bar.y + (area.h - length) * l.top / last, theme.GAP_IN, length}, theme.GAP_IN / 2, theme.BORDER_HI)
	}
	for index in l.top ..< min(l.top + l.rows, l.count) {
		r := draw.split_top(&area, height)
		inside := draw.Rect{r.x + theme.PADDING, r.y, r.w - 2 * theme.PADDING, r.h}
		if is_header(index) {
			ui.label(c, inside, tool.category_names[tool.Category(g_matches[index] - HEADER)], theme.MUTED_HI)
			continue
		}
		if ui.button(c, r, "") && c.pressed_event >= g_changed_event {
			clicked = index
		}
		is_picked := index == l.picked && g_strip_at < 0
		ground := theme.ACCENT if is_picked else theme.HOVER if draw.contains(r, c.pointer) else theme.SURFACE
		draw.fill(c.surface, r, theme.SURFACE) // what the button has drawn
		draw.rounded_rect(c.surface, draw.inset(r, 1), theme.RADIUS, ground)
		switch search() {
		case .None:          item_draw(inside, &g_items[g_matches[index]], is_picked)
		case .Sum:           answer_draw(inside, &g_answers[index], is_picked)
		case .Files, .Notes: hit_draw(inside, index, is_picked)
		}
	}
	return
}

@(private = "file")
item_draw :: proc "contextless" (r: draw.Rect, item: ^Item, is_picked: bool) {
	c := &g_ui
	r := r
	icon_next(&r, item.icon, theme.ON_ACCENT if is_picked else item_color(item))
	soft := theme.ON_ACCENT if is_picked else theme.MUTED_HI
	mark := theme.ON_ACCENT if is_picked else theme.ACCENT
	if (item.folder != 0 || g_wallpapers) && item.tab == .Apps && r.w > ui.columns(c, 3 * VOLUME_WIDTH) {
		volume: ui.Phrase
		ui.phrase_add(&volume, "volume ")
		ui.phrase_number(&volume, u64(app.g_folders[item.folder].volume))
		ui.label(c, draw.split_right(&r, ui.columns(c, VOLUME_WIDTH)), ui.phrase_text(&volume), soft, .Right)
	}
	buffer: [NAME_MOST]u8
	name, query := name_shown(item, &buffer), item_query()
	_, marks, _ := fuzzy(name, query)
	if item.about == "" || r.w < ui.columns(c, NAME_COLUMNS + ABOUT_LEAST) {
		text_draw(r, name, theme.ON_ACCENT if is_picked else theme.FG_HI, marks, mark, is_picked)
		return
	}
	left := draw.split_left(&r, ui.columns(c, NAME_COLUMNS))
	text_draw(left, name, theme.ON_ACCENT if is_picked else theme.FG_HI, marks, mark, is_picked)
	about_marks := Marks{}
	if tier := tier_of(marks, len(query)); query != "" && (marks == {} || tier == .Spread) {
		about_marks = found_marks(item.about, query)
	}
	text_draw(r, item.about, soft, about_marks, mark, is_picked)
}

// Where the text is in a longer one, as a whole
@(private = "file")
found_marks :: proc "contextless" (text, query: string) -> Marks {
	_, marks, ok := fuzzy(text, query)
	return marks if ok && query != "" && tier_of(marks, len(query)) >= .Inside else {}
}

@(private = "file")
answer_draw :: proc "contextless" (r: draw.Rect, a: ^Answer, is_picked: bool) {
	c := &g_ui
	r := r
	icon_next(&r, .Equals, theme.ON_ACCENT if is_picked else theme.ACCENT)
	if r.w > ui.columns(c, ui.text_columns(a.about) + a.count + len(a.unit) + 2) {
		ui.label(c, draw.split_right(&r, ui.columns(c, len(a.about))), a.about, theme.ON_ACCENT if is_picked else theme.MUTED_HI, .Right)
	}
	if a.unit == "" {
		text_draw(r, answer_text(a), theme.ON_ACCENT if is_picked else theme.FG_HI)
		return
	}
	ui.label_next(c, &r, answer_text(a), theme.ON_ACCENT if is_picked else theme.FG_HI)
	draw.split_left(&r, c.text.width)
	ui.label(c, r, a.unit, theme.ON_ACCENT if is_picked else theme.MUTED_HI)
}

@(private = "file")
hit_icon :: proc "contextless" (hit: ^Hit) -> Icon {
	if hit.is_folder {
		return .Folder
	}
	switch opener.app_for(hit.name) {
	case "view":   return .View
	case "play":   return .Music
	case "read":   return .Read
	case "browse": return .Browse
	case "files":  return .Archive
	case "doom":   return .Doom
	}
	return .Text
}

@(private = "file")
hit_draw :: proc "contextless" (r: draw.Rect, index: int, is_picked: bool) {
	c := &g_ui
	r, kind, query := r, search(), search_text()
	hit := &(&g_files if kind == .Files else &g_notes).hits[g_shown[index]]
	icon_next(&r, .Notes if kind == .Notes else hit_icon(hit), theme.ON_ACCENT if is_picked else theme.ACCENT if hit.is_folder else theme.MUTED_HI)
	_, marks, _ := fuzzy(hit.name, query)
	mark := theme.ON_ACCENT if is_picked else theme.ACCENT
	left := r
	if r.w >= ui.columns(c, 2 * ABOUT_LEAST) {
		left = draw.split_left(&r, min(ui.columns(c, FILE_COLUMNS), r.w * 6 / 10))
		left.w -= c.text.width
		about := note_line(hit, query) if kind == .Notes else opener.folder_of(hit.path)
		about_marks := found_marks(about, query) if is_apart(marks, query) else Marks{}
		text_draw(r, about, theme.ON_ACCENT if is_picked else theme.MUTED_HI, about_marks, mark, is_picked)
	}
	text_draw(left, hit.name, theme.ON_ACCENT if is_picked else theme.FG_HI, marks, mark, is_picked)
}

// Whether the name has not all of it in one piece
@(private = "file")
is_apart :: proc "contextless" (marks: Marks, query: string) -> bool {
	return marks == {} || tier_of(marks, len(query)) == .Spread
}

// In place of a list that is empty
@(private = "file")
empty_draw :: proc "contextless" (area: draw.Rect) {
	area := area
	draw.split_left(&area, theme.PADDING)
	height := row_height()
	switch search() {
	case .Sum:
		if g_sum_wrong != "" {
			text_draw(draw.split_top(&area, height), g_sum_wrong, theme.MUTED_HI)
			return
		}
		for example in ([5]string{"= 6 * 7", "= 72 F to C", "= 10 km to mi", "= 256 MiB to MB", "= 0xFF"}) {
			text_draw(draw.split_top(&area, height), example, theme.MUTED_HI)
		}
	case .Files, .Notes:
		text := "No matches"
		switch {
		case home() == nil:                             text = "There is no volume of yours to look on"
		case search() == .Files && search_text() == "": text = "The name of a file or folder on your volume"
		case search() == .Files && g_walking:           text = "Looking ..."
		case search() == .Notes && g_notes.count == 0:  text = "There are no notes yet"
		}
		text_draw(draw.split_top(&area, height), text, theme.MUTED_HI)
	case .None:
		text := "No matches"
		switch {
		case g_wallpapers && g_query.count == 0:     text = "No pictures in /wallpapers"
		case tab_now() == .Windows && g_query.count == 0: text = "No windows are open"
		}
		text_draw(draw.split_top(&area, height), text, theme.MUTED_HI)
	}
}

// The tabs, what Enter does, and what went wrong
@(private = "file")
footer_draw :: proc "contextless" (r: draw.Rect) -> (tab: Tab, clicked: bool) {
	c := &g_ui
	r := r
	wrong := g_wrong if g_wrong != "" else string(app.g_trouble[:app.g_trouble_count])
	if wrong != "" {
		text_draw(r, wrong, theme.ERR)
		return
	}
	if !g_wallpapers {
		is_searching := search() != .None
		for title, i in ([Tab]string{.Apps = "Apps", .Windows = "Windows", .Commands = "Commands"}) {
			width := ui.columns(c, len(title) + 2)
			if r.w < width {
				return
			}
			place := draw.split_left(&r, width)
			draw.split_left(&r, theme.GAP_IN)
			if ui.button(c, place, "") {
				tab, clicked = i, true
			}
			is_on := i == tab_now() && !is_searching
			over := draw.contains(place, c.pointer)
			draw.fill(c.surface, place, theme.SURFACE)
			if is_on || over {
				pill(place, theme.SELECTED if is_on else theme.HOVER, theme.ACCENT if is_on else theme.LINE)
			}
			ui.label(c, place, title, theme.FG_HI if is_on else theme.MUTED_HI, .Center)
		}
	}
	line: ui.Phrase
	kind := search()
	cut := kind == .Files && g_files.is_cut || kind == .Notes && g_notes.is_cut
	switch {
	case kind == .Sum: ui.phrase_add(&line, "Enter copies it" if g_list.count > 0 else "")
	case kind != .None && g_list.count == 0:
	case kind != .None || g_query.count > 0:
		ui.phrase_number(&line, u64(g_found))
		ui.phrase_add(&line, "+" if cut else "", " match" if g_found == 1 else " matches")
	case: ui.phrase_add(&line, "Enter picks" if g_wallpapers else "Tab next list")
	}
	if text := ui.phrase_text(&line); r.w >= ui.columns(c, len(text) + 1) {
		ui.label(c, {r.x, r.y, r.w - theme.PADDING, r.h}, text, theme.MUTED_HI, .Right)
	}
	return
}
