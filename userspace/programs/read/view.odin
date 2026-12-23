package read

import "lib:app"
import "lib:draw"
import "lib:font"
import "lib:ipc"
import "lib:math"
import "lib:pattern"
import "lib:theme"
import "lib:ui"

// Our choices, in characters
MEASURE         :: 76 // the longest line
OUTLINE_COLUMNS :: 34
BESIDE_COLUMNS  :: OUTLINE_COLUMNS + 48 // from here on the headings stand beside the text, and not in its place

LEADING    :: 7 // pixels between two lines
MARKS_US   :: u64(30_000) // of a picture, for marking matches
MARK_REACH :: 1024 // bytes of a block around the page in which matches are looked for

outline_is_beside :: proc "contextless" () -> bool {
	return g_ui.text != nil && g_ui.surface.width >= ui.columns(&g_ui, BESIDE_COLUMNS)
}

Click :: enum u8 {
	None,
	Heading,
	Contents,
	Line, // the slider was pulled to it
}

view_draw :: proc "contextless" () {
	if !app.frame_begin(&g_ui) {
		return
	}
	c := &g_ui
	area := draw.inset(c.surface.clip, theme.PADDING)
	if g_refused.count > 0 {
		refused_draw(c, area)
		app.frame_end(c)
		return
	}
	status := ui.status_bar(c, &area)
	part: draw.Rect
	if g_outline_open {
		part = area
		if outline_is_beside() {
			part = draw.split_left(&area, ui.columns(c, OUTLINE_COLUMNS))
			draw.split_left(&area, theme.GAP_OUT)
		} else {
			area = {}
		}
	}
	if !draw.is_empty(area) {
		text_draw(c, area)
	}
	click: Click
	if g_outline_open && outline_draw(c, part) {
		click = .Heading
	}
	line := 0
	if click == .None {
		click, line = status_draw(c, status)
	} else {
		status_draw(c, status)
	}
	app.frame_end(c)
	switch click {
	case .None:     return
	case .Contents: outline_toggle()
	case .Line:     top_set(line)
	case .Heading:  heading_choose()
	}
	view_draw()
}

refused_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	text := transmute([]u8)ui.phrase_text(&g_refused)
	room := max(r.w / c.text.width, 1)
	area := r
	draw.split_top(&area, max(r.h / 2 - ui.line_height(c) * math.ceil_div(len(text), room), 0))
	for at := 0; at < len(text); {
		end, next := line_wrap(text, at, room, whole_words = true)
		ui.label(c, ui.line_take(c, &area), string(text[at:end]), theme.WARN, .Center)
		at = next
	}
}

// -- The headings --

outline_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) -> bool {
	inside := ui.panel(c, r, border = theme.BORDER_HI if g_focus == .Outline else theme.BORDER)
	now := outline_now()
	if g_focus != .Outline && c.wheel == 0 && !c.pressed {
		g_outline_list.picked = max(now, 0)
	}
	rows, click := ui.list(c, inside, &g_outline_list)
	for row, index in ui.list_row(&rows) {
		row, block := row, &g_book.blocks[g_outline[index]]
		draw.split_left(&row, ui.columns(c, 2 * clamp(int(block.level) - 1, 0, 3)))
		color := theme.ACCENT if index == now else theme.FG if block.level <= 2 else theme.MUTED_HI
		heading_label(c, row, block, color)
	}
	return click != .None
}

// In one line, and with two points if it has no room
heading_label :: proc "contextless" (c: ^ui.Context, r: draw.Rect, block: ^Block, color: u32) {
	text := string(g_book.text[block.first:block.end])
	room := r.w / max(c.text.width, 1)
	x := r.x
	for at, i := 0, 0; at < len(text) && i < room; i += 1 {
		char := char_next(text, &at)
		if i == room - 1 && at < len(text) {
			char = '…'
		}
		font.ink_put(c.text, draw.clipped(c.surface, r), x, r.y + (r.h - c.text.height) / 2, ' ' if char == '\n' else char, color, theme.BG)
		x += c.text.width
	}
}

// -- The bar --

status_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) -> (click: Click, line: int) {
	if g_focus == .Search {
		ui.text_input(c, r, "/", &g_field)
		return
	}
	r := r
	most := top_most()
	text: ui.Phrase
	ui.phrase_number(&text, u64((g_top + g_rows - 1) / g_rows + 1))
	ui.phrase_add(&text, "/")
	ui.phrase_number(&text, u64((most + g_rows - 1) / g_rows + 1))
	ui.phrase_add(&text, "  ")
	ui.phrase_number(&text, u64(g_top * 100 / most if most > 0 else 100))
	ui.phrase_add(&text, "%")
	ui.label(c, draw.split_right(&r, ui.columns(c, len(ui.phrase_text(&text)))), ui.phrase_text(&text), theme.FG)
	draw.split_right(&r, 2 * theme.GAP_OUT)

	if r.w >= ui.columns(c, 60) && most > 0 {
		value, slide := ui.slider(c, draw.split_right(&r, ui.columns(c, 18)), u64(g_top), u64(most))
		if slide != .None && int(value) != g_top {
			click, line = .Line, int(value)
		}
		draw.split_right(&r, 2 * theme.GAP_OUT)
	}
	if g_message != "" {
		ui.label(c, r, g_message, theme.WARN)
		return
	}
	note: ui.Phrase
	trouble_say(&note)
	if g_outline_list.count > 0 && r.w >= ui.columns(c, 10 + note.count) {
		if ui.button(c, draw.split_left(&r, ui.columns(c, 10)), "Contents", color = theme.ACCENT) {
			click = .Contents
		}
		draw.split_left(&r, theme.GAP_OUT)
	}
	if note.count > 0 {
		ui.label(c, r, ui.phrase_text(&note), theme.WARN)
	} else if g_focus == .Outline {
		ui.label(c, r, fitting(c, r.w, "Enter go there  Tab to the text  t close", "Enter go  t close"), theme.MUTED_HI)
	} else {
		ui.label(c, r, fitting(c, r.w,
			"Space page  j k line  t contents  / find  n N next  [ ] chapter  q quit",
			"Space page  t contents  / find  n N next  q quit", "Space page  / find  t contents", "Space page  / find"), theme.MUTED_HI)
	}
	return
}

// What is not here of the text
trouble_say :: proc "contextless" (note: ^ui.Phrase) {
	b := &g_book
	if b.is_cut {
		ui.phrase_add(note, "Too long: the end is missing. ")
	}
	if g_unread {
		ui.phrase_add(note, "The disk failed: the end is missing. ")
	}
	if b.missing > 0 {
		ui.phrase_add(note, "Chapters missing: ")
		ui.phrase_number(note, u64(b.missing))
		ui.phrase_add(note, ". ")
	}
	if b.damaged > 0 {
		ui.phrase_add(note, "Chapters damaged: ")
		ui.phrase_number(note, u64(b.damaged))
	}
}

// The first of some texts that has room, or nothing
fitting :: proc "contextless" (c: ^ui.Context, width: int, texts: ..string) -> string {
	for text in texts {
		if ui.columns(c, len(text)) <= width {
			return text
		}
	}
	return ""
}

// -- The page --

Page :: struct {
	c:       ^ui.Context,
	x, y:    int, // of the line
	width:   int, // columns
	height:  int, // of a line
	mark:    [2]int, // the next match
	mark_to: int, // how far they are looked for
	until:   u64,
}

text_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) {
	height := c.text.height + LEADING
	lines_settle(clamp(area.w / c.text.width - 2, 1, MEASURE), area.h / height)
	if c.wheel != 0 && draw.contains(area, c.pointer) {
		top_set(g_top - c.wheel * WHEEL_LINES)
	}
	p := Page{c = c, y = area.y, width = g_width, height = height, mark = -1, until = ipc.now_us() + MARKS_US}
	p.x = area.x + (area.w - ui.columns(c, g_width)) / 2
	whole := c.surface
	c.surface = draw.clipped(whole, area)
	b := &g_book
	w := line_walk(b, g_width, g_index[:], g_top)
	for _ in 0 ..< g_rows {
		line := line_next(b, &w, g_width) or_break
		line_draw(&p, line)
		p.y += height
	}
	c.surface = whole
}

line_draw :: proc "contextless" (p: ^Page, line: Line) {
	b, c := &g_book, p.c
	block := &b.blocks[line.block]
	left := left_of(block, p.width)
	bars := block.bars
	if line.kind == .Gap && line.block > 0 {
		bars &= b.blocks[line.block - 1].bars // it goes on between two paragraphs
	}
	for column in 0 ..< left {
		if bars & (1 << uint(column)) != 0 {
			draw.fill(c.surface, {p.x + ui.columns(c, column) + c.text.width / 2 - 1, p.y, theme.BORDER_SIZE + 1, p.height}, theme.BORDER_HI)
		}
	}
	x := p.x + ui.columns(c, left)
	room := ui.columns(c, p.width - left)
	switch line.kind {
	case .Gap:  return
	case .Rule:
		draw.fill(c.surface, {x + room / 4, p.y + p.height / 2, room / 2, theme.BORDER_SIZE}, theme.BORDER_HI)
		return
	case .Text:
	}
	if line.is_first && block.number != 0 {
		marker_draw(p, block, x)
	}
	if block.kind == .Code {
		draw.fill(c.surface, {x - theme.PADDING, p.y, room + 2 * theme.PADDING, p.height}, theme.SURFACE)
	}
	if !line.is_first {
		x += ui.columns(c, hang_of(block, p.width))
	}
	chars_draw(p, block, line, x)
	if block.kind == .Heading && block.level <= 2 && line.end == int(block.end) {
		thick := theme.BORDER_SIZE if block.level == 1 else 1
		draw.fill(c.surface, {x, p.y + p.height - thick, room, thick}, theme.BORDER_HI if block.level == 1 else theme.BORDER)
	}
}

marker_draw :: proc "contextless" (p: ^Page, block: ^Block, x: int) {
	text: ui.Phrase
	if block.number == BULLET {
		ui.phrase_add(&text, "•" if block.left <= 3 else "◦")
	} else {
		ui.phrase_number(&text, u64(block.number))
		ui.phrase_add(&text, ".")
	}
	at := max(x - ui.columns(p.c, ui.text_columns(ui.phrase_text(&text)) + 1), p.x)
	ui.label(p.c, {at, p.y + LEADING / 2, x - at, p.c.text.height}, ui.phrase_text(&text), theme.ACCENT)
}

chars_draw :: proc "contextless" (p: ^Page, block: ^Block, line: Line, x: int) {
	b, c := &g_book, p.c
	text := string(b.text[:line.end])
	y := p.y + LEADING / 2
	base := theme.SURFACE if block.kind == .Code else theme.BG
	marks_seek(p, block, line)
	kept := p.mark
	for pass in 0 ..< 2 { // all grounds come before any ink, as a letter can reach out of its cell
		p.mark = kept
		span := span_find(b, line.first)
		x := x
		for at := line.first; at < line.end; x += c.text.width {
			first := at
			char := char_next(text, &at)
			for span < b.span_count && int(b.spans[span].end) <= first {
				span += 1
			}
			style := b.spans[span].style if span < b.span_count && int(b.spans[span].first) <= first else {}
			ground := theme.SURFACE if .Code in style else base
			for p.mark[0] >= 0 && first >= p.mark[1] {
				mark_next(p, block, p.mark[1])
			}
			if p.mark[0] >= 0 && first >= p.mark[0] {
				ground = theme.SELECTED if p.mark[0] == g_found[0] else theme.FOUND
			}
			if pass == 0 {
				if ground != base {
					draw.fill(c.surface, {x, y, c.text.width, c.text.height}, ground)
				}
				continue
			}
			char_draw(c, x, y, char, color_of(block, style, char), ground, .Strong in style || block.kind == .Heading, .Emphasis in style)
		}
	}
}

color_of :: proc "contextless" (block: ^Block, style: Style, char: rune) -> u32 {
	switch {
	case .Link in style: return theme.ACCENT
	case .Code in style: return theme.CODE_STRING
	case block.kind == .Heading:
		switch block.level {
		case 1, 2: return theme.ACCENT
		case 3:    return theme.CODE_CONSTANT
		case:      return theme.CODE_KEYWORD
		}
	case block.kind == .Row && char == CELL_SIGN: return theme.MUTED
	case .Strong in style:                        return theme.FG_HI
	}
	return theme.FG
}

// There is one font, so strong letters are drawn twice, and those with emphasis lean by moving their rows.
char_draw :: proc "contextless" (c: ^ui.Context, x, y: int, char: rune, color, ground: u32, strong, leans: bool) {
	BANDS :: 5 // our choice: each is a pixel further left than the one above it
	for i in 0 ..< (2 if strong else 1) {
		if !leans {
			font.ink_put(c.text, c.surface, x + i, y, char, color, ground)
			continue
		}
		for band in 0 ..< BANDS {
			top, end := c.text.height * band / BANDS, c.text.height * (band + 1) / BANDS
			part := draw.clipped(c.surface, {x - c.text.width, y + top, 3 * c.text.width, end - top})
			font.ink_put(c.text, part, x + i + BANDS / 2 - band, y, char, color, ground)
		}
	}
}

// -- What the search has found --

// Finds the first match that reaches into a line. Only that much is looked through, so it does not take long in a
// block of any length, but a match that is longer can be missed.
marks_seek :: proc "contextless" (p: ^Page, block: ^Block, line: Line) {
	p.mark = -1
	if !g_marking {
		return
	}
	from := max(line.first - MARK_REACH, int(block.first))
	for from > int(block.first) && g_book.text[from] & 0xC0 == 0x80 {
		from -= 1
	}
	p.mark_to = min(line.end + MARK_REACH, int(block.end))
	mark_next(p, block, from)
	for p.mark[0] >= 0 && p.mark[1] <= line.first {
		mark_next(p, block, p.mark[1])
	}
}

mark_next :: proc "contextless" (p: ^Page, block: ^Block, from: int) {
	p.mark = -1
	text := g_book.text[block.first:max(p.mark_to, int(block.first))]
	for next := from - int(block.first); ipc.now_us() < p.until; {
		match := pattern.find(&g_pattern, &g_machine, text, next) or_break
		if match[1] > match[0] {
			p.mark = {int(block.first) + int(match[0]), int(block.first) + int(match[1])}
			return
		}
		next = pattern.after(text, match)
	}
}