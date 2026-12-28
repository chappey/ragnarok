package notes

import "lib:draw"
import "lib:draw/font"
import "lib:ipc"
import "lib:text/utf8"
import "lib:ui"
import "lib:ui/theme"

// The preview: the open note as markdown.odin lays it out, beside its text or in the place of that.

RUN_BYTES :: 512 // of a row: characters of one look are drawn together

g_preview: bool
g_sheet: Sheet
g_sheet_stale: bool // the text is another one
g_sheet_widths: [Shape]int // that it was made for
g_sheet_top: int // the first row in sight
g_sheet_line := -1 // the picked line that was brought in sight last
g_large: [2]font.Renderer // for Title and Heading
g_large_file: []u8

// Makes the rows anew if they are of another text.
sheet_fit :: proc "contextless" () {
	if !g_sheet_stale {
		return
	}
	g_sheet_stale = false
	for &width in g_sheet_widths {
		width = max(width, 1)
	}
	sheet_make(&g_sheet, &g_page, text_now(), g_sheet_widths)
	g_sheet_top = clamp(g_sheet_top, 0, max(g_sheet.row_count - 1, 0))
}

// The letters for a shape. Those of headings are of the same font, only larger.
renderer_of :: proc "contextless" (text: ^font.Renderer, shape: Shape) -> ^font.Renderer {
	if shape != .Title && shape != .Heading {
		return text
	}
	if g_large_file == nil {
		if g_large_file = ipc.font_map(); g_large_file == nil {
			return text
		}
	}
	t := &g_large[0 if shape == .Title else 1]
	size := min(int(text.size) * (3 if shape == .Title else 5) / (2 if shape == .Title else 4), 48)
	if t.size == i32(size) || (font.text_open(t, g_large_file, size) if t.size == 0 else font.text_resize(t, size)) {
		return t
	}
	return text
}

row_height :: proc "contextless" (c: ^ui.Context, shape: Shape) -> int {
	switch shape {
	case .Gap:             return ui.line_height(c) / 2
	case .Title, .Heading: return renderer_of(c.text, shape).height + theme.GAP_OUT
	case .Text, .Rule, .Code:
	}
	return ui.line_height(c)
}

// What was clicked in the preview.
Sheet_Click :: struct {
	link: int, // or -1
	tag:  string, // in the text
	box:  bool, // of the task that is picked now
}

sheet_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) -> (click: Sheet_Click) {
	click.link = -1
	area := r
	o := &g_open
	switch {
	case !o.is_open:             empty_draw(c, area, "There is no note open", "Pick one, or n makes one")
	case o.error != .None:       empty_draw(c, area, "It cannot be read", ipc.fs_error_text(o.error))
	case g_page.line_count == 0: empty_draw(c, area, "This note is empty", "a adds lines and tasks")
	}
	if !o.is_open || o.error != .None || g_page.line_count == 0 {
		return
	}
	area = {area.x + theme.PADDING, area.y, area.w - 2 * theme.PADDING, area.h}
	if area.w < c.text.width || area.h <= 0 {
		return
	}
	widths: [Shape]int
	for &width, shape in widths {
		width = max(area.w / renderer_of(c.text, shape).width, 1)
	}
	if widths != g_sheet_widths {
		g_sheet_widths, g_sheet_stale, g_sheet_line = widths, true, -1
	}
	sheet_fit()
	s := &g_sheet
	if s.row_count == 0 {
		return
	}

	// The highest row that can be the first, so that the end of the note is at the end of the window
	last, left := s.row_count - 1, area.h - row_height(c, s.rows[s.row_count - 1].shape)
	for last > 0 && left >= row_height(c, s.rows[last - 1].shape) {
		last -= 1
		left -= row_height(c, s.rows[last].shape)
	}
	if c.wheel != 0 && draw.contains(r, c.pointer) {
		g_sheet_top -= c.wheel
	} else if g_sheet_line != g_line {
		first := sheet_row_of(s, g_line)
		if first < g_sheet_top {
			g_sheet_top = first
		}
		top := first + 1
		for top < s.row_count && int(s.rows[top].line) == g_line {
			top += 1
		}
		for room := area.h; top > 0; { // up from its end until the window is full
			room -= row_height(c, s.rows[top - 1].shape)
			if room < 0 {
				break
			}
			top -= 1
		}
		g_sheet_top = max(g_sheet_top, min(top, first))
	}
	g_sheet_line = g_line
	g_sheet_top = clamp(g_sheet_top, 0, last)

	pressed_line := -1
	y := area.y
	for index := g_sheet_top; index < s.row_count && y < area.y + area.h; index += 1 {
		row := &s.rows[index]
		line := &g_page.lines[row.line]
		height := row_height(c, row.shape)
		place := draw.intersect({area.x, y, area.w, height}, area)
		y += height
		if int(row.line) == g_line && g_in_note {
			draw.fill(c.surface, {r.x, place.y, theme.BORDER_SIZE, place.h}, theme.ACCENT)
		}
		if ui.clicked(c, place) {
			pressed_line = int(row.line)
		}
		#partial switch row.shape {
		case .Gap: continue
		case .Rule:
			draw.fill(c.surface, {place.x, place.y + place.h / 2, place.w, 1}, theme.BORDER_HI)
			continue
		case .Code: draw.fill(c.surface, place, theme.SURFACE)
		case:
			if line.kind == .Heading {
				break
			}
			draw.split_left(&place, ui.columns(c, min(int(line.indent), g_sheet_widths[.Text] / 2)))
			mark := draw.split_left(&place, ui.columns(c, int(line.column)))
			if row.is_first || line.kind == .Quote {
				mark_draw(c, mark, line)
			}
			if (line.kind == .Task || line.kind == .Done) && row.is_first && ui.clicked(c, mark) {
				click.box = true
			}
		}
		text := c.text
		c.text = renderer_of(text, row.shape)
		looks_draw(c, place, row, line, &click)
		c.text = text
		if row.shape == .Title && (index + 1 == s.row_count || s.rows[index + 1].line != row.line) {
			draw.fill(c.surface, {place.x, place.y + place.h - 1, place.w, 1}, theme.BORDER_HI)
		}
	}
	if pressed_line >= 0 {
		line_pick(pressed_line)
		g_sheet_line = g_line // it is in sight
		g_in_note = true
	}
	return
}

// One row, in runs of characters that look alike.
looks_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, row: ^Sheet_Row, line: ^Line, click: ^Sheet_Click) {
	text, s := text_now(), &g_sheet
	column := 0
	for at := int(row.start); at < int(row.end); {
		looks := s.looks[at]
		if .Hidden in looks {
			at += 1
			continue
		}
		cells: [RUN_BYTES + 8]u8
		used, from, first := 0, column, at
		owner := link_at(s, at) if .Link in looks else -1
		for at < int(row.end) && s.looks[at] == looks && used < RUN_BYTES && (owner < 0 || at < int(s.links[owner].to)) {
			letter, bytes := character(text[at:row.end])
			next := column_after(column, letter)
			if letter == '\t' {
				for _ in column ..< next {
					used += copy(cells[used:], " ")
				}
			} else {
				put, count := utf8.encode_rune(letter)
				used += copy(cells[used:], put[:count])
			}
			column = next
			at += bytes
		}
		place := draw.intersect({r.x + ui.columns(c, from), r.y, ui.columns(c, column - from), r.h}, r)
		if draw.is_empty(place) {
			break
		}
		color := theme.FG
		#partial switch line.kind {
		case .Heading: color = theme.FG_HI
		case .Done:    color = theme.MUTED_HI
		case .Quote:   color = theme.MUTED_HI
		case .Code:    color = theme.CODE_STRING
		}
		if .Emphasis in looks {
			color = theme.CODE_CONSTANT // the font has no slanted letters
		}
		if .Strong in looks {
			color = theme.FG_HI if .Emphasis not_in looks else color
		}
		if .Code in looks {
			draw.rounded_rect(draw.clipped(c.surface, r), {place.x - 1, place.y + 1, place.w + 2, place.h - 2}, theme.GAP_IN, theme.SURFACE)
			color = theme.CODE_STRING
		}
		if .Tag in looks {
			draw.rounded_rect(draw.clipped(c.surface, r), {place.x - 1, place.y + 1, place.w + 2, place.h - 2}, theme.GAP_IN, theme.SELECTED)
			color = theme.FG_HI
			if ui.clicked(c, place) {
				start, end := first, at // of all of it, as it can go over two rows
				for start > int(line.start) && text[start] != '#' {
					start -= 1
				}
				for end < int(line.end) && (.Tag in s.looks[end]) {
					end += 1
				}
				click.tag = text[start + 1:end]
			}
		}
		under := place.y + (place.h + c.text.height) / 2 - 1
		if owner >= 0 {
			color = theme.ACCENT
			l := &s.links[owner]
			if l.kind == .Note {
				name, _ := target_split(text[l.target:l.target_end])
				if name != "" && note_find(name) < 0 { // it is not there yet
					color = theme.MUTED_HI
				}
			}
			draw.fill(draw.clipped(c.surface, r), {place.x, under, place.w, 1}, color)
			if ui.clicked(c, place) {
				click.link = owner
			}
		}
		ui.label(c, place, string(cells[:used]), color)
		if .Strong in looks || line.kind == .Heading { // twice, as the font has no bold letters either
			ui.label(c, draw.intersect({place.x + 1, place.y, place.w, place.h}, r), string(cells[:used]), color)
		}
		if .Struck in looks || line.kind == .Done {
			draw.fill(c.surface, {place.x, place.y + place.h / 2, place.w, 1}, color)
		}
	}
}

// Which panes there is room for.
Panes :: struct {
	list, text, sheet: bool,
}

/*
All three in a wide window. With less room the pane with the keys has the preview beside it, and in a narrow window
there is one pane: the list, or the preview in place of the text, but for the time that something is typed there.
*/
panes_choose :: proc "contextless" (c: ^ui.Context, width: int) -> (p: Panes) {
	types := g_mode == .Add || g_mode == .Change
	switch {
	case width >= ui.columns(c, BOTH_LEAST):
		all := !g_preview || width >= ui.columns(c, ALL_LEAST)
		return {all || !g_in_note, all || g_in_note, g_preview}
	case !g_in_note: return {list = true}
	}
	return {text = !g_preview || types, sheet = g_preview && !types}
}

preview_switch :: proc "contextless" () {
	g_preview = !g_preview
	g_sheet_line = -1
	if g_preview && !g_in_note && g_ui.text != nil && g_ui.surface.clip.w < ui.columns(&g_ui, BOTH_LEAST) + 2 * theme.PADDING {
		g_in_note = true // or there would be nothing to see of it
	}
}
