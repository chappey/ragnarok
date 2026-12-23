package diffview

import "lib:app"
import "lib:draw"
import "lib:fmt"
import "lib:font"
import "lib:keys"
import "lib:theme"
import "lib:ui"

// The window.

FITTING_COLUMNS :: 88 // our choice: from here on both sides have room for a line of a usual text
SIDES_COLUMNS   :: 72 // our choice: with less, there is only the unified view
NUMBERS_COLUMNS :: 30 // our choice: with less, there are no numbers of lines
END_COLUMNS     :: 13 // what is said of the end of a line, and a space on both sides
SOFT            :: 36 // of 255, our choice: how much color the ground of a changed line has
STRONG          :: 92 // and the part of it that differs
MAP_WIDTH       :: 3 * theme.GAP_IN
MAP_HEIGHT_MOST :: 4096 // pixels

// Which rows are changed, small, at the right edge: a bit for each side of a line of pixels
g_map: [MAP_HEIGHT_MOST]u8
g_map_height: int // that it was made for; 0: none

// A click in the picture is as good as a key.
window_draw :: proc "contextless" () {
	for key := view_draw(); key != 0; key = view_draw() {
		key_take(key)
	}
}

view_draw :: proc "contextless" () -> (key: keys.Key) {
	c := &g_ui
	if !app.frame_begin(c) {
		return
	}
	defer app.frame_end(c)
	area := draw.inset(c.surface.clip, theme.PADDING)
	if g_refused != "" {
		refused_draw(area)
		return
	}
	head := ui.line_take(c, &area)
	draw.split_top(&area, theme.GAP_IN)
	status := ui.status_bar(c, &area)
	columns := area.w / max(c.text.width, 1)
	view_choose(columns)
	g_fitting = max(area.h / max(c.text.height, 1), 1)
	bar: draw.Rect
	if g_count > g_fitting {
		bar = draw.split_right(&area, MAP_WIDTH)
		draw.split_right(&area, theme.GAP_OUT)
	}

	digits := digits_of(max(g_files[0].count, g_files[1].count))
	panes := [2]draw.Rect{area, {}}
	numbers := 2 * (digits + 1)
	if !g_unified {
		panes[0] = draw.split_left(&area, (area.w - theme.GAP_OUT) / 2)
		draw.split_left(&area, theme.GAP_OUT)
		panes[1] = area
		numbers = digits + 1
	}
	width := min(panes[0].w, panes[1].w if !g_unified else panes[0].w) / max(c.text.width, 1)
	numbers = 0 if width < NUMBERS_COLUMNS else numbers
	width = max(width - numbers - 2, 1) // the sign and a space

	if over := g_columns_most - width; over > 0 {
		foot := draw.split_bottom(&area, 3 * theme.GAP_IN)
		foot.x = panes[0].x
		foot.w = area.x + area.w - foot.x
		for &pane in panes {
			pane.h = max(pane.h - foot.h, 0)
		}
		bar.h = max(bar.h - foot.h, 0)
		g_fitting = max(panes[0].h / max(c.text.height, 1), 1)
		g_left = clamp(g_left, 0, over)
		left, _ := ui.slider(c, foot, u64(g_left), u64(over), theme.BORDER_HI)
		g_left = int(left)
	} else {
		g_left = 0
	}
	if bar.w > 0 {
		map_pull(bar)
	}
	if c.wheel != 0 {
		g_top -= c.wheel
	}
	view_settle()

	key = status_draw(status, columns)
	head_draw(head)
	if !g_unified {
		draw.fill(c.surface, {panes[1].x - theme.GAP_OUT / 2, panes[1].y, 1, panes[1].h}, theme.BORDER)
	}
	for row, i in g_rows[g_top:min(g_top + g_fitting, g_count)] {
		for pane, side in panes {
			r := draw.Rect{pane.x, pane.y + i * c.text.height, pane.w, c.text.height}
			r = draw.intersect(r, pane)
			if side == 0 || !g_unified {
				row_draw(r, row, side, numbers, digits)
			}
		}
	}
	if bar.w > 0 {
		map_draw(bar)
	}
	return
}

// Takes the view that the user wants if there is room for it, and stays at the same lines.
view_choose :: proc "contextless" (columns: int) {
	unified := g_view == .Unified || columns < (FITTING_COLUMNS if g_view == .Fitting else SIDES_COLUMNS)
	if unified == g_unified {
		return
	}
	g_unified, g_map_height = unified, 0
	if g_count == 0 {
		return
	}
	at := g_rows[clamp(g_top, 0, g_count - 1)]
	g_count, g_hunks = rows_build(&g_files[0], &g_files[1], g_rows, unified)
	g_top = row_find(g_rows[:g_count], at)
}

// What there is to say instead of showing the texts
refused_draw :: proc "contextless" (area: draw.Rect) {
	c, area := &g_ui, area
	line := ui.line_height(c)
	lines := 1
	for file in g_files {
		lines += 1 if file.name != "" else 0
		lines += 1 if file.refused != "" else 0
	}
	draw.split_top(&area, max(area.h - (lines + 2) * line, 0) / 2)
	ui.label(c, draw.split_top(&area, line), g_refused, theme.FG_HI, .Center)
	draw.split_top(&area, line / 2)
	for file in g_files {
		if file.name != "" {
			r := draw.split_top(&area, line)
			fits := ui.columns(c, ui.text_columns(file.name)) <= r.w
			ui.label(c, r, file.name, theme.MUTED_HI, .Center if fits else .Tail)
		}
		if file.refused != "" {
			ui.label(c, draw.split_top(&area, line), file.refused, theme.WARN, .Center)
			draw.split_top(&area, line / 2)
		}
	}
	draw.split_top(&area, line / 2)
	if g_refused != "Comparing..." {
		ui.label(c, draw.split_top(&area, line), "q quits", theme.MUTED, .Center)
	}
}

// The names, in the colors and with the signs that their lines have. Each is above its side.
head_draw :: proc "contextless" (r: draw.Rect) {
	c, r := &g_ui, r
	if g_count > g_fitting {
		draw.split_right(&r, MAP_WIDTH + theme.GAP_OUT)
	}
	left := draw.split_left(&r, (r.w - theme.GAP_OUT) / 2)
	draw.split_left(&r, theme.GAP_OUT)
	for part, side in ([2]draw.Rect{left, r}) {
		part := part
		ui.label_next(c, &part, "- " if side == 0 else "+ ", side_color(side))
		ui.label(c, part, g_files[side].name, theme.FG, .Tail)
	}
}

// Returns the key of the button that was clicked, or 0. columns are those of the window.
status_draw :: proc "contextless" (r: draw.Rect, columns: int) -> (key: keys.Key) {
	Button :: struct {
		text: string,
		key:  keys.Key,
	}
	c, r := &g_ui, r
	place: ui.Phrase
	ui.phrase_add(&place, "Change ")
	ui.phrase_number(&place, u64(g_hunk))
	ui.phrase_add(&place, "/")
	ui.phrase_number(&place, u64(g_hunks))
	ui.label_next(c, &r, ui.phrase_text(&place), theme.FG)
	counts: [2]ui.Phrase
	columns_left := r.w / max(c.text.width, 1)
	for &lines, side in counts {
		ui.phrase_add(&lines, "  -" if side == 0 else "  +")
		ui.phrase_number(&lines, u64(g_changed[side]))
		columns_left -= lines.count
	}
	if columns_left >= 0 { // both or none, as one alone would tell the wrong thing
		for &lines, side in counts {
			ui.label_next(c, &r, ui.phrase_text(&lines), side_color(side))
		}
	}
	buttons := [?]Button{{"Next (n)", 'n'}, {"Previous (p)", 'p'}, {"Side by side (w)" if g_unified else "Unified (w)", 'w'}, {"Quit (q)", 'q'}}
	for b in buttons {
		if b.key == 'w' && g_unified && columns < SIDES_COLUMNS {
			continue
		}
		width := ui.columns(c, len(b.text) + 2)
		if width + c.text.width > r.w {
			break
		}
		if ui.button(c, draw.split_right(&r, width), b.text, color = theme.MUTED_HI) {
			key = b.key
		}
	}
	return
}

side_color :: proc "contextless" (side: int) -> u32 {
	return theme.ERR if side == 0 else theme.OK
}

// `part` of 255 of a color over the ground. draw.blend is right for the edges of shapes, but mixes light: over a dark
// ground little of a color would already be much, and over a light one much would be little.
tint :: proc "contextless" (color, part: u32) -> (mixed: u32) {
	for shift := u32(0); shift < 24; shift += 8 {
		mixed |= ((theme.BG >> shift & 0xFF) * (255 - part) + (color >> shift & 0xFF) * part + 127) / 255 << shift
	}
	return
}

// One row of one side, or of the unified view, whose side is 0.
row_draw :: proc "contextless" (r: draw.Rect, row: Row, side, numbers, digits: int) {
	c, r, side := &g_ui, r, side
	if g_unified && row.kind == .Added {
		side = 1
	}
	number := row_line(row, side)
	if number == NONE { // the other side has more lines here
		draw.fill(c.surface, r, theme.SURFACE)
		return
	}
	changed := row.kind != .Equal
	color := side_color(side)
	ground := tint(color, SOFT) if changed else theme.BG
	draw.fill(c.surface, r, ground)
	here := changed && int(row.hunk) == g_hunk
	if numbers > 0 {
		shown := theme.FG_HI if here else theme.MUTED_HI if changed else theme.MUTED
		for s in 0 ..< 2 {
			if g_unified || s == side {
				place := draw.split_left(&r, ui.columns(c, digits + 1))
				place.w -= c.text.width
				if n := row_line(row, s); n != NONE {
					ui.number(c, place, u64(n) + 1, shown)
				}
			}
		}
	}
	sign := draw.split_left(&r, ui.columns(c, 2))
	if changed {
		ui.label(c, sign, "-" if side == 0 else "+", color)
	}
	line, end := line_get(&g_files[side], number)
	from, to := 0, 0
	note := ""
	if other := row.lines[1 - side]; changed && other != NONE {
		opposite, other_end := line_get(&g_files[1 - side], other)
		start, ends, ok := part_differs(line, opposite)
		if ok {
			from, to = start, ends[0]
		}
		note = end_text(end) if end != other_end else ""
	} else if changed && end == .Nothing {
		note = end_text(end)
	}
	line_draw(r, line, from, to, note, ground, tint(color, STRONG))
}

// The text from the column g_left on. What is between `from` and `to` is on `strong`, and so is the note behind it.
line_draw :: proc "contextless" (r: draw.Rect, line: []u8, from, to: int, note: string, ground, strong: u32) {
	c := &g_ui
	surface := draw.clipped(c.surface, r)
	width := c.text.width
	last := g_left + r.w / max(width, 1) + 1
	column := 0
	for inked in 0 ..< 2 { // first all of the ground, as characters reach over the ends of theirs
		column = 0
		for at := 0; at < len(line) && column < last; {
			character, after, count := character_next(line[at:], column)
			marked := at >= from && at < to
			if after > g_left {
				x := r.x + (column - g_left) * width
				if inked == 0 {
					if marked {
						draw.fill(surface, {x, r.y, (after - column) * width, r.h}, strong)
					}
				} else if character != ' ' && character != '\t' {
					if character < ' ' || (character >= 0x7F && character < 0xA0) || character == 0xFEFF {
						character = 0xB7 // a dot in the middle, as in edit
					}
					font.ink_put(c.text, surface, x, r.y, character, theme.FG_HI if marked else theme.FG, strong if marked else ground)
				}
			}
			column, at = after, at + count
		}
	}
	if note == "" || column >= last {
		return
	}
	x := r.x + (column + 1 - g_left) * width
	draw.fill(surface, {x, r.y, (len(note) + 2) * width, r.h}, strong)
	for letter, i in note {
		font.ink_put(c.text, surface, x + (i + 1) * width, r.y, letter, theme.FG_HI, strong)
	}
}

digits_of :: proc "contextless" (value: int) -> int {
	buffer: [20]u8
	return max(len(fmt.format_u64(&buffer, u64(value))), 3)
}

// -- The map --

// A click or a pull takes the middle of the window there.
map_pull :: proc "contextless" (r: draw.Rect) {
	c := &g_ui
	if (c.pressed || c.down) && r.h > 0 && draw.contains(r, c.pressed_at) {
		g_top = clamp(c.pointer.y - r.y, 0, r.h) * g_count / r.h - g_fitting / 2
		c.held = c.down
	}
}

map_draw :: proc "contextless" (r: draw.Rect) {
	height := min(r.h, MAP_HEIGHT_MOST)
	if height <= 0 {
		return
	}
	if height != g_map_height {
		map_make(height)
	}
	to := g_ui.surface
	draw.fill(to, {r.x, r.y, r.w, height}, theme.SURFACE)
	top, end := g_top * height / g_count, (g_top + g_fitting) * height / g_count
	view := draw.Rect{r.x, r.y + top, r.w, max(end - top, 2 * theme.GAP_IN)}
	view.y = min(view.y, r.y + height - view.h)
	draw.fill(to, view, theme.BORDER)
	for sides, y in g_map[:height] {
		for side in 0 ..< 2 {
			if sides & (1 << uint(side)) != 0 {
				draw.fill(to, {r.x + 2 + side * (r.w / 2 - 1), r.y + y, r.w / 2 - 3, 1}, side_color(side))
			}
		}
	}
	draw.stroke(to, view, 1, theme.BORDER_HI)
}

map_make :: proc "contextless" (height: int) {
	g_map_height = height
	for &sides in g_map[:height] {
		sides = 0
	}
	for row, i in g_rows[:g_count] {
		if row.kind == .Equal {
			continue
		}
		sides := (u8(1) if row_line(row, 0) != NONE else 0) | (u8(2) if row_line(row, 1) != NONE else 0)
		first := i * height / g_count
		for y in first ..< max((i + 1) * height / g_count, min(first + 2, height)) {
			g_map[y] |= sides
		}
	}
}
