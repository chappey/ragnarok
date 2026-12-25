package compare

import "lib:app"
import "lib:draw"
import "lib:fmt"
import "lib:font"
import "lib:keys"
import "lib:theme"
import "lib:ui"

// The window with two texts.

FITTING_COLUMNS :: 88 // our choice: from here on both sides have room for a line of a usual text
SIDES_COLUMNS   :: 72 // our choice: with less, there is only the unified view
NUMBERS_COLUMNS :: 30 // our choice: with less, there are no numbers of lines
END_COLUMNS     :: 13 // what is said of the end of a line, and a space on both sides
SOFT            :: 36 // of 255, our choice: how much color the ground of a changed line has
MIDDLE          :: 60 // and a word that differs in a part
STRONG          :: 104 // and that part, or all of the word
CACHE_LINES     :: 512 // our choice: lines whose words were compared
MAP_WIDTH       :: 3 * theme.GAP_IN
MAP_HEIGHT_MOST :: 4096 // pixels
COPIED          :: u8(4) // in g_map, beside a bit for each side

// Which rows are changed, small, at the right edge: a bit for each side of a line of pixels
g_map: [MAP_HEIGHT_MOST]u8
g_map_height: int // that it was made for; 0: none

@(private="file")
Known :: struct {
	lines: [2]i32, // from 1; 0: nothing is here
	ok:    bool,
	marks: Marks,
}
@(private="file")
g_known: [CACHE_LINES]Known

Button :: struct {
	text: string,
	key:  keys.Key,
}

// A click in the picture is as good as a key.
window_draw :: proc "contextless" () {
	for {
		key, fold := view_draw()
		if fold >= 0 {
			fold_toggle(fold)
		} else if key != 0 {
			key_take(key)
		} else {
			return
		}
	}
}

// Returns the key of the button that was clicked, or 0, and the change before the folded lines that were, or -1.
view_draw :: proc "contextless" () -> (key: keys.Key, fold: int) {
	fold = -1
	c := &g_ui
	if !app.frame_begin(c) {
		return
	}
	defer app.frame_end(c)
	area := draw.inset(c.surface.clip, theme.PADDING)
	if g_showing == .Folders {
		key = overview_draw(area)
		return
	}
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
	g_top -= c.wheel
	view_settle()

	key = status_draw(status, columns)
	head_draw(head)
	if !g_unified {
		draw.fill(c.surface, {panes[1].x - theme.GAP_OUT / 2, panes[1].y, 1, panes[1].h}, theme.BORDER)
	}
	for row, i in g_rows[g_top:min(g_top + g_fitting, g_count)] {
		if row.kind == .Folded {
			last := panes[0] if g_unified else panes[1]
			r := draw.Rect{panes[0].x, last.y + i * c.text.height, last.x + last.w - panes[0].x, c.text.height}
			if fold_draw(draw.intersect(r, {r.x, last.y, r.w, last.h}), row) {
				fold = int(row.hunk)
			}
			continue
		}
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
	g_unified = unified
	if g_count > 0 {
		rows_make()
	}
}

// Stands for equal lines, all across. True if it was clicked.
@(private="file")
fold_draw :: proc "contextless" (r: draw.Rect, row: Row) -> bool {
	text: ui.Phrase
	ui.phrase_number(&text, u64(row.count))
	ui.phrase_add(&text, " equal lines")
	draw.fill(g_ui.surface, r, theme.SURFACE)
	return ui.button(&g_ui, r, ui.phrase_text(&text), color = theme.MUTED_HI)
}

// Both texts are other ones now.
marks_forget :: proc "contextless" () {
	for &known in g_known {
		known.lines = 0
	}
}

// What differs in two lines, which is kept, as a picture needs it for each of its rows. Empty if all of both does.
@(private="file")
marks_of :: proc "contextless" (old, new: i32, side: int) -> []Mark {
	known := &g_known[(u32(old) + 31 * u32(new)) % CACHE_LINES]
	lines := [2]i32{old + 1, new + 1}
	if known.lines != lines {
		a, _ := line_get(&g_files[0], old)
		b, _ := line_get(&g_files[1], new)
		known.lines, known.ok = lines, marks_make(&known.marks, a, b)
	}
	return known.marks.marks[side][:known.marks.counts[side]] if known.ok else nil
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
	if g_message != "" {
		ui.label(c, draw.split_top(&area, line), g_message, theme.OK if g_message_good else theme.WARN, .Center)
	} else if g_refused != "Comparing..." {
		ui.label(c, draw.split_top(&area, line), "q goes back" if g_has_folders else "q quits", theme.MUTED, .Center)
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
		if g_merge.changed[side] > 0 {
			ui.label_next(c, &part, "* ", theme.WARN)
		}
		ui.label(c, part, g_files[side].name, theme.FG, .Tail)
	}
}

// Returns the key of the button that was clicked, or 0. columns are those of the window.
status_draw :: proc "contextless" (r: draw.Rect, columns: int) -> (key: keys.Key) {
	c, r := &g_ui, r
	if g_message != "" {
		ui.label(c, r, g_message, theme.OK if g_message_good else theme.WARN)
		return
	}
	place: ui.Phrase
	ui.phrase_add(&place, "Change ")
	ui.phrase_number(&place, u64(g_hunk))
	ui.phrase_add(&place, "/")
	ui.phrase_number(&place, u64(len(g_merge.hunks) - 1))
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
	// Those at the end give way first.
	buttons: [9]Button
	count := 0
	if is_unsaved() {
		buttons[0] = {"Save (s)", 's'}
		count = 1
	}
	for b in ([?]Button {
		{"Next (n)", 'n'}, {"Previous (p)", 'p'}, {"Copy >", '>'}, {"Copy <", '<'},
		{"Side by side (w)" if g_unified else "Unified (w)", 'w'}, {"Unfold (z)" if g_folds else "Fold (z)", 'z'},
		{"Back (q)" if g_has_folders else "Quit (q)", 'q'}, {"Open (O)", 'O'},
	}) {
		if b.key != 'w' || !g_unified || columns >= SIDES_COLUMNS {
			buttons[count] = b
			count += 1
		}
	}
	return buttons_draw(&r, buttons[:count])
}

// As many as fit, the most important ones first, since the raven of the guide can sit on the last ones. Returns the key
// of the one that was clicked, or 0.
buttons_draw :: proc "contextless" (r: ^draw.Rect, buttons: []Button) -> (key: keys.Key) {
	c := &g_ui
	draw.split_left(r, 2 * c.text.width)
	for b in buttons {
		width := ui.columns(c, len(b.text) + 2)
		if width > r.w {
			break
		}
		if ui.button(c, draw.split_left(r, width), b.text, color = theme.MUTED_HI) {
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
	here := is_changed(row) && int(row.hunk) == g_hunk
	number := row_line(row, side)
	color := side_color(side)
	sign := "-" if side == 0 else "+"
	from := side // the text that the line is from
	if row.kind == .Copied {
		from = 0 if row.lines[0] != NONE else 1
		number, color = row.lines[from], theme.ACCENT
		sign = ">" if g_merge.hunks[row.hunk].from == .Old else "<"
	}
	if number == NONE { // the other side has more lines here, or what was copied is that there are none
		draw.fill(c.surface, r, tint(color, SOFT) if row.kind == .Copied else theme.SURFACE)
		if row.kind == .Copied {
			ui.label(c, r, "nothing", theme.MUTED_HI, .Center)
		}
		here_draw(r, here)
		return
	}
	changed := row.kind != .Equal
	ground := tint(color, SOFT) if changed else theme.BG
	draw.fill(c.surface, r, ground)
	here_draw(r, here)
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
	place := draw.split_left(&r, ui.columns(c, 2))
	if changed {
		ui.label(c, place, sign, color)
	}
	line, end := line_get(&g_files[from], number)
	marks: []Mark
	note := ""
	if other := row.lines[1 - side]; changed && row.kind != .Copied && other != NONE {
		_, other_end := line_get(&g_files[1 - side], other)
		marks = marks_of(row.lines[0], row.lines[1], side)
		note = end_text(end) if end != other_end else ""
	} else if changed && end == .Nothing {
		note = end_text(end)
	}
	line_draw(r, line, marks, note, ground, color)
}

// A line at the edge of the change that the user is at
@(private="file")
here_draw :: proc "contextless" (r: draw.Rect, here: bool) {
	if here {
		draw.fill(g_ui.surface, {r.x, r.y, theme.BORDER_SIZE, r.h}, theme.ACCENT)
	}
}

// The text from the column g_left on, with the note behind it.
line_draw :: proc "contextless" (r: draw.Rect, line: []u8, marks: []Mark, note: string, ground, color: u32) {
	c := &g_ui
	surface := draw.clipped(c.surface, r)
	width := c.text.width
	last := g_left + r.w / max(width, 1) + 1
	middle, strong := tint(color, MIDDLE), tint(color, STRONG)
	column := 0
	for inked in 0 ..< 2 { // first all of the ground, as characters reach over the ends of theirs
		column = 0
		next := 0 // the first mark that ends behind this character
		for at := 0; at < len(line) && column < last; {
			character, after, count := character_next(line[at:], column)
			for next < len(marks) && at >= int(marks[next].to) {
				next += 1
			}
			under, ink := ground, theme.FG
			if next < len(marks) && at >= int(marks[next].from) {
				under, ink = strong if marks[next].exact else middle, theme.FG_HI
			}
			if after > g_left {
				x := r.x + (column - g_left) * width
				if inked == 0 {
					if under != ground {
						draw.fill(surface, {x, r.y, (after - column) * width, r.h}, under)
					}
				} else if character != ' ' && character != '\t' {
					if character < ' ' || (character >= 0x7F && character < 0xA0) || character == 0xFEFF {
						character = 0xB7 // a dot in the middle, as in edit
					}
					font.ink_put(c.text, surface, x, r.y, character, ink, under)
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
		if sides & COPIED != 0 {
			draw.fill(to, {r.x + 2, r.y + y, r.w - 4, 1}, theme.ACCENT)
			continue
		}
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
		if !is_changed(row) {
			continue
		}
		sides := (u8(1) if row_line(row, 0) != NONE else 0) | (u8(2) if row_line(row, 1) != NONE else 0)
		if row.kind == .Copied {
			sides = COPIED
		}
		first := i * height / g_count
		for y in first ..< max((i + 1) * height / g_count, min(first + 2, height)) {
			g_map[y] |= sides
		}
	}
}
