/*
All characters that a font of the system has, to look at and to copy. Services 48

  glyphs.odin  the window, the keys and the mouse
  strip.odin   the row with the fonts, and the characters that are kept
  blocks.odin  the characters, their blocks and the filter
  cache.odin   the font, and the glyphs that were drawn
  state.odin   the file with what is kept
*/
package glyphs

import "lib:app"
import "lib:draw"
import "lib:fmt"
import "lib:font"
import "lib:ipc"
import "lib:keys"
import "lib:theme"
import "lib:ui"

SIDE_COLUMNS  :: 28 // our choice: of text, what is beside the characters
STRIP_LINES   :: 4 // of text, what is below them in a narrow window
CELLS_LEAST   :: 8 // our choice: in a line, if there is something beside them
LINES_LEAST   :: 3 // our choice: of cells, if there is something below them
PREVIEW_LINES :: 5 // our choice: of text, that the preview has at least before there are buttons
PREVIEW_MOST  :: 200 // pixels for one em, our choice
GLYPH_BYTES   :: 512 * 1024 // of coverage: more than three times as wide and high as one em of that
MARKED        :: '\u25CC' // a dotted circle, which a combining mark is shown on

g_ui: ui.Context
g_glyphs: font.Renderer // the usual font at the size of the cells, which are the same for all fonts
g_coverage: [GLYPH_BYTES]u8 // of one glyph before it is cut to its cell

g_all: Set // what g_font has
g_set: Set // what the filter leaves of it
g_picked: int // index in g_set
g_filter: ui.Field
g_typing: bool // keys go to the filter
g_copied: bool // the picked one, just now
g_message: string // why something could not be done, until the next key or click

// As of the last picture
g_cells: draw.Rect
g_cell: [2]int // pixels
g_columns: int
g_rows: int
g_top: int // the first line in sight
g_follow: bool // the picked one has to be in sight in the next picture
g_hover := -1

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.g_closes = .Later
	app.open(start, "glyphs")
	if !font.text_open(&g_glyphs, ipc.font_map(), ipc.window_text_size()) {
		ipc.exit("There is no font")
	}
	g_columns = 1
	state_begin()
	if !face_take(g_state.face) && !face_take(.Mono) {
		ipc.exit("There is no font")
	}
	for is_blank(picked()) && g_picked + 1 < g_set.count { // the first one to see something of
		g_picked += 1
	}
	window_draw()
	for {
		stale, idle := false, true
		moved: ipc.Event // the last of several in a row: only where the pointer ends up is worth a picture
		for event, key in app.next() {
			idle = false
			if event.kind == .Motion {
				moved = event
				continue
			}
			stale |= motion_take(&moved)
			seen := ui.event(&g_ui, event)
			#partial switch event.kind {
			case .Button:
				if event.code == 1 && event.down {
					g_copied, g_message = false, ""
					cell_press({int(event.x), int(event.y)})
				}
				window_draw()
			case .Paste:
				paste_take(ipc.clip_pasted())
				stale = true
			case: stale |= seen
			}
			if key != 0 {
				key_take(key)
				stale = true
			}
		}
		stale |= motion_take(&moved)
		if app.g_closes == .Wished {
			quit()
		}
		if !state_look() {
			g_message, stale = STATE_FILE + " cannot be written", true
		}
		if stale || idle { // waking for nothing may mean a new size
			window_draw()
		}
		app.wait(state_due())
	}
}

quit :: proc "contextless" () -> ! {
	state_look(now = true)
	ipc.exit()
}

// Shows the characters of another font. False if it is not there.
face_take :: proc "contextless" (face: Face) -> bool {
	was := picked()
	face_open(face) or_return
	g_all.count, g_all.group_count = 0, 0
	for character in rune(0) ..= 0x10FFFF {
		if font.glyph_find(&g_font, character) != 0 {
			set_add(&g_all, character)
		}
	}
	filter_apply()
	pick(set_near(&g_set, was))
	return true
}

face_choose :: proc "contextless" (face: Face) {
	if face == g_face {
		return
	}
	if face_take(face) {
		state_change({kind = .Face, face = face})
	} else {
		g_message = "That font is not there"
	}
}

// Picks a character of the font wherever it is, even if that ends the filter.
character_show :: proc "contextless" (character: rune) {
	if set_find(&g_set, character) < 0 {
		filter_clear()
	}
	if at := set_find(&g_set, character); at >= 0 {
		pick(at)
	}
}

// True if what is under the pointer looks different now.
motion_take :: proc "contextless" (moved: ^ipc.Event) -> bool {
	if moved.kind != .Motion {
		return false
	}
	seen := ui.event(&g_ui, moved^)
	at := [2]int{int(moved.x), int(moved.y)}
	moved^ = {}
	return seen || cell_at(at) != g_hover
}

// Shows what matches the filter. All of it again: the same one stays picked.
filter_apply :: proc "contextless" () {
	was := picked()
	text := ui.field_text(&g_filter)
	g_set.count, g_set.group_count = 0, 0
	for character in g_all.characters[:g_all.count] {
		if filter_matches(text, character) {
			set_add(&g_set, character)
		}
	}
	at := set_find(&g_set, was) if len(text) == 0 else -1
	if code, digits := code_read(text); len(text) > 1 && digits > 0 {
		at = set_find(&g_set, code)
	}
	pick(max(at, 0))
	g_cells = {} // nobody has seen these yet, so no click is for them
}

filter_clear :: proc "contextless" () {
	g_filter.count, g_typing = 0, false
	filter_apply()
}

// 0 if there is none.
picked :: proc "contextless" () -> rune {
	return g_set.characters[g_picked] if g_picked < g_set.count else 0
}

pick :: proc "contextless" (index: int) {
	g_picked, g_follow = clamp(index, 0, max(g_set.count - 1, 0)), true
}

// To the first character of the next block, or with -1 of this one and then of the one before. Its name is on top then.
block_move :: proc "contextless" (by: int) {
	if g_set.count == 0 {
		return
	}
	at := group_of(&g_set, g_picked)
	if by > 0 || g_picked == g_set.groups[at].first {
		at = clamp(at + by, 0, g_set.group_count - 1)
	}
	pick(g_set.groups[at].first)
	g_top = line_of(&g_set, g_columns, g_picked) - 1
	g_cells = {} // as above
}

copy_picked :: proc "contextless" () {
	if g_set.count > 0 {
		bytes, count := fmt.utf8_put(picked())
		ipc.clip_copy(bytes[:count])
		g_copied = true
		state_change({kind = .Copied, character = picked()})
	}
}

key_take :: proc "contextless" (key: keys.Key) {
	g_copied, g_message = false, ""
	half := max(g_rows / 2, 1)
	if g_strip.has_keys && strip_key(key) {
		return
	}
	switch key {
	case keys.LEFT:      pick(g_picked - 1)
	case keys.RIGHT:     pick(g_picked + 1)
	case keys.UP:        pick(index_move(&g_set, g_columns, g_picked, -1))
	case keys.DOWN:      pick(index_move(&g_set, g_columns, g_picked, 1))
	case keys.PAGE_UP:   pick(index_move(&g_set, g_columns, g_picked, -half))
	case keys.PAGE_DOWN: pick(index_move(&g_set, g_columns, g_picked, half))
	case keys.HOME:      pick(0)
	case keys.END:       pick(g_set.count - 1)
	case keys.ESCAPE:
		if !g_typing && g_filter.count == 0 {
			quit()
		}
		filter_clear()
	case keys.ENTER:
		if g_typing {
			g_typing = false
		} else {
			copy_picked()
		}
	case:
		if g_typing {
			if ui.field_key(&g_filter, key) {
				filter_apply()
			}
			return
		}
		switch key {
		case 'h':                pick(g_picked - 1)
		case 'l':                pick(g_picked + 1)
		case 'k':                pick(index_move(&g_set, g_columns, g_picked, -1))
		case 'j':                pick(index_move(&g_set, g_columns, g_picked, 1))
		case keys.CONTROL | 'u': pick(index_move(&g_set, g_columns, g_picked, -half))
		case keys.CONTROL | 'd': pick(index_move(&g_set, g_columns, g_picked, half))
		case 'g':                pick(0)
		case 'G':                pick(g_set.count - 1)
		case '[':                block_move(-1)
		case ']':                block_move(1)
		case 'y':                copy_picked()
		case '/':                g_typing = true
		case 'f':                keep_toggle()
		case 't':                face_choose(Face((int(g_face) + 1) % len(Face)))
		case keys.TAB:           strip_enter()
		case 'q':                quit()
		}
	}
}

// Text from the clipboard goes into the filter, up to what is not UTF-8. The keys only type ASCII.
paste_take :: proc "contextless" (text: []u8) {
	if !g_typing {
		g_filter.count = 0
	}
	for at := 0; at < len(text); {
		character, count := fmt.utf8_read(text[at:])
		if count == 0 || g_filter.count + count > len(g_filter.bytes) {
			break
		}
		if character >= ' ' && character != 0x7F {
			g_filter.count += copy(g_filter.bytes[g_filter.count:], text[at:][:count])
		}
		at += count
	}
	g_copied = false
	filter_apply()
}

// The index of the character in a place of the last picture, or -1
cell_at :: proc "contextless" (at: [2]int) -> int {
	if !draw.contains(g_cells, at) {
		return -1
	}
	cell := (at - {g_cells.x, g_cells.y}) / g_cell
	_, first, count, ok := line_get(&g_set, g_columns, g_top + cell.y)
	return first + cell.x if ok && cell.x < count else -1
}

// The first click picks, a second one copies.
cell_press :: proc "contextless" (at: [2]int) {
	index := cell_at(at)
	if index < 0 {
		return
	}
	if index == g_picked {
		copy_picked()
	}
	g_picked, g_strip.has_keys = index, false
}

// -- The picture --

// A click on a button in the picture changes what it should show.
window_draw :: proc "contextless" () {
	for view_draw() {}
}

// True if it has to be drawn again.
view_draw :: proc "contextless" () -> (again: bool) {
	if !app.frame_begin(&g_ui) {
		return
	}
	defer app.frame_end(&g_ui)
	c := &g_ui
	area := draw.inset(c.surface.clip, theme.PADDING)
	line := ui.line_height(c)
	again = filter_draw(draw.split_top(&area, line + theme.GAP_IN))
	draw.split_top(&area, theme.GAP_OUT)
	status_draw(ui.status_bar(c, &area))

	glyphs_resize(c.text.size)
	cell := g_glyphs.height + theme.GAP_OUT
	if g_strip.on_show = area.h >= (LINES_LEAST + 1) * cell + theme.GAP_OUT; g_strip.on_show {
		again |= strip_draw(draw.split_top(&area, cell), cell)
		draw.split_top(&area, theme.GAP_OUT)
	} else {
		g_strip.has_keys = false
	}
	side := ui.columns(c, SIDE_COLUMNS) + 2 * theme.PADDING
	strip := STRIP_LINES * line + 2 * theme.PADDING
	if area.w >= side + theme.GAP_OUT + CELLS_LEAST * cell && area.h >= strip + g_glyphs.height {
		again |= side_draw(draw.split_right(&area, side))
		draw.split_right(&area, theme.GAP_OUT)
	} else if area.h >= strip + theme.GAP_OUT + LINES_LEAST * cell {
		again |= low_draw(draw.split_bottom(&area, strip))
		draw.split_bottom(&area, theme.GAP_OUT)
	}
	cells_draw(area, cell)
	return
}

// Half as large again as the text, or the largest that fits.
glyphs_resize :: proc "contextless" (text_size: i32) {
	defer slots_check()
	for size := int(text_size) * 3 / 2; size > int(text_size); size -= 1 {
		if font.text_resize(&g_glyphs, size) {
			return
		}
	}
	font.text_resize(&g_glyphs, int(text_size))
}

filter_draw :: proc "contextless" (r: draw.Rect) -> (again: bool) {
	c, area := &g_ui, r
	draw.rounded_rect(c.surface, r, theme.RADIUS, theme.ACCENT if g_typing else theme.BORDER)
	draw.rounded_rect(c.surface, draw.inset(r, 1), theme.RADIUS - 1, theme.SURFACE)
	if g_filter.count > 0 || g_typing {
		if ui.button(c, draw.split_right(&area, ui.columns(c, 7)), "Clear") {
			filter_clear()
			return true
		}
	}
	area = {area.x + theme.PADDING, area.y, max(area.w - 2 * theme.PADDING, 0), area.h}
	click := area
	count: ui.Phrase
	ui.phrase_number(&count, u64(g_set.count))
	if g_set.count != g_all.count {
		ui.phrase_add(&count, " of ")
		ui.phrase_number(&count, u64(g_all.count))
	} else if ui.columns(c, 48) <= area.w {
		ui.phrase_add(&count, " characters")
	}
	ui.label(c, draw.split_right(&area, ui.columns(c, count.count + 1)), ui.phrase_text(&count), theme.MUTED_HI, .Right)
	switch {
	case g_typing:           ui.text_input(c, area, "/ ", &g_filter)
	case g_filter.count > 0: ui.label(c, area, ui.field_text(&g_filter), theme.FG_HI, .Tail)
	case:
		HINT :: "/ code, block or character"
		ui.label(c, area, HINT if ui.columns(c, len(HINT)) <= area.w else "/ filter", theme.MUTED_HI)
	}
	if !g_typing && ui.clicked(c, click) {
		g_typing, again = true, true
		g_strip.has_keys = false
	}
	return
}

status_draw :: proc "contextless" (r: draw.Rect) {
	c := &g_ui
	if g_message != "" {
		ui.label(c, r, g_message, theme.ERR)
		return
	}
	if g_copied {
		text: ui.Phrase
		ui.phrase_add(&text, "Copied U+")
		code: [6]u8
		ui.phrase_add(&text, code_text(&code, picked()))
		if !is_blank(picked()) {
			bytes, count := fmt.utf8_put(picked())
			ui.phrase_add(&text, "  ", string(bytes[:count]))
		}
		ui.label(c, r, ui.phrase_text(&text), theme.OK)
		return
	}
	hints := [?]string {
		"h j k l move  [ ] block  / filter  y copy  f keep  Tab kept  t font  q quit",
		"[ ] block  / filter  y copy  f keep  Tab kept  t font  q quit",
		"[ ] block  / filter  y copy  q quit",
		"/ filter  y copy  q quit",
		"y copy  q quit",
	}
	if g_strip.has_keys {
		hints = {"h l move  y or Enter copy  f keep or not  Tab back", "h l move  y copy  f keep  Tab back", "y copy  Tab back", "Tab back", ""}
	}
	if g_typing {
		hints = {"Such as 2500, box or a paste  Enter keep  Escape clear", "Enter keep  Escape clear", "Escape clear", "", ""}
	}
	for hint in hints {
		if ui.columns(c, len(hint)) <= r.w {
			ui.label(c, r, hint, theme.MUTED_HI)
			return
		}
	}
}

// All there is to know of the picked character, beside the others
side_draw :: proc "contextless" (r: draw.Rect) -> (again: bool) {
	c := &g_ui
	area := ui.panel(c, r)
	if g_set.count == 0 {
		return
	}
	line := ui.line_height(c)
	button := line + theme.GAP_IN
	below := g_glyphs.height + 3 * line + 2 * theme.GAP_OUT
	buttons := 2 * (button + theme.GAP_OUT)
	has_buttons := area.h >= below + buttons + PREVIEW_LINES * line
	below += buttons if has_buttons else 0
	preview_draw(draw.split_top(&area, min(area.w * 5 / 4, area.h - below)))
	draw.split_top(&area, theme.GAP_OUT)

	text := c.text
	c.text = &g_glyphs
	code_draw(draw.split_top(&area, g_glyphs.height))
	c.text = text
	bytes_draw(ui.line_take(c, &area))
	draw.split_top(&area, theme.GAP_OUT)
	name_draw(draw.split_top(&area, 2 * line))
	if !has_buttons {
		return
	}
	draw.split_top(&area, theme.GAP_OUT)
	row := draw.split_top(&area, button)
	half := (row.w - theme.GAP_OUT) / 2
	for text, i in ([2]string{"Previous ([)", "Next (])"}) {
		if side_button(draw.split_left(&row, half), text) {
			block_move(2 * i - 1)
			g_copied, again = false, true
		}
		draw.split_left(&row, theme.GAP_OUT)
	}
	draw.split_top(&area, theme.GAP_OUT)
	row = draw.split_top(&area, button)
	if side_button(draw.split_left(&row, half), "Copy (y)") {
		copy_picked()
		again = true
	}
	draw.split_left(&row, theme.GAP_OUT)
	if side_button(draw.split_left(&row, half), "Forget (f)" if list_find(&g_state.kept, picked()) >= 0 else "Keep (f)") {
		keep_toggle()
		again = true
	}
	return
}

// The same in few lines, below the others
low_draw :: proc "contextless" (r: draw.Rect) -> (again: bool) {
	c := &g_ui
	area := ui.panel(c, r)
	if g_set.count == 0 {
		return
	}
	preview_draw(draw.split_left(&area, area.h))
	draw.split_left(&area, theme.PADDING)
	line := ui.line_take(c, &area)
	copy_text := "Copy (y)" if line.w >= ui.columns(c, 20) else "Copy"
	if side_button(draw.split_right(&line, ui.columns(c, len(copy_text) + 2)), copy_text) {
		copy_picked()
		again = true
	}
	code_draw(line)
	bytes_draw(ui.line_take(c, &area))
	name_draw(area)
	return
}

side_button :: proc "contextless" (r: draw.Rect, text: string) -> bool {
	draw.rounded_rect(g_ui.surface, r, theme.RADIUS, theme.SURFACE)
	return ui.button(&g_ui, r, text)
}

code_draw :: proc "contextless" (r: draw.Rect) {
	r, code := r, [6]u8{}
	ui.label_next(&g_ui, &r, "U+", theme.MUTED_HI)
	ui.label(&g_ui, r, code_text(&code, picked()), theme.FG_HI)
}

bytes_draw :: proc "contextless" (r: draw.Rect) {
	r := r
	ui.label_next(&g_ui, &r, "UTF-8 ", theme.MUTED_HI)
	bytes, count := fmt.utf8_put(picked())
	for byte in bytes[:count] {
		digits: [4]u8
		text := fmt.bprintf(digits[:], " %x", byte)
		for &digit in digits[:len(text)] {
			digit -= 32 if digit >= 'a' else 0
		}
		ui.label_next(&g_ui, &r, text)
	}
}

// The block, in two lines if it needs them
name_draw :: proc "contextless" (r: draw.Rect) {
	c, r := &g_ui, r
	name := g_set.groups[group_of(&g_set, g_picked)].name
	room := r.w / c.text.width
	if len(name) > room {
		for i := min(room, len(name) - 1); i > 0; i -= 1 {
			if name[i] == ' ' {
				ui.label(c, ui.line_take(c, &r), name[:i], theme.ACCENT)
				name = name[i + 1:]
				break
			}
		}
	}
	ui.label(c, ui.line_take(c, &r), name, theme.ACCENT)
}

// The character as large as there is room, in its cell and on its baseline
preview_draw :: proc "contextless" (r: draw.Rect) {
	to, f := draw.clipped(g_ui.surface, r), &g_font
	size := i32(min(r.h * 5 / 8, r.w * 4 / 5, PREVIEW_MOST))
	if size < g_glyphs.size {
		return
	}
	m := font.metrics(f, size)
	ascent, height := int(m.ascent) / 64, int(m.ascent + m.descent) / 64
	marks := is_mark(picked()) && set_find(&g_all, MARKED) >= 0
	width := int(font.advance(f, font.glyph_find(f, MARKED if marks else picked()), size)) / 64
	if width == 0 {
		width = int(font.advance(f, font.glyph_find(f, 'M'), size)) / 64
	}
	x, y := r.x + (r.w - width) / 2, r.y + (r.h - height) / 2
	draw.stroke(to, {x, y, width, height}, 1, theme.BORDER)
	draw.fill(to, {x, y + ascent, width, 1}, theme.BORDER)
	if marks {
		preview_glyph(to, x, y + ascent, size, MARKED, theme.MUTED, theme.BG)
		x += width
	}
	preview_glyph(to, x, y + ascent, size, picked(), theme.FG_HI, theme.BG)
}

// True for what is drawn over the character before it, and so lies left of the pen.
is_mark :: proc "contextless" (character: rune) -> bool {
	return font.advance(&g_font, font.glyph_find(&g_font, character), PREVIEW_MOST) == 0 && !is_blank(character)
}

// True for spaces and all else that leaves no ink.
is_blank :: proc "contextless" (character: rune) -> bool {
	data, ok := font.glyph_data(&g_font, u32(font.glyph_find(&g_font, character)))
	return !ok || len(data) == 0
}

cells_draw :: proc "contextless" (area: draw.Rect, cell: int) {
	c, area := &g_ui, area
	bar := draw.split_right(&area, theme.GAP_OUT)
	columns, line_picked := max(area.w / cell, 1), 0
	if g_set.count > 0 {
		line_picked = line_of(&g_set, g_columns, g_picked)
		if (columns != g_columns || area.h / cell != g_rows) && line_picked >= g_top && line_picked < g_top + g_rows {
			g_follow = true // it stays in sight in another size of the window
		}
		if columns != g_columns { // and otherwise what is on top
			_, first, _, _ := line_get(&g_set, g_columns, g_top)
			g_top = line_of(&g_set, columns, first)
		}
		line_picked = line_of(&g_set, columns, g_picked)
	}
	g_columns, g_rows = columns, area.h / cell
	g_cell = {max(area.w / columns, 1), cell}
	g_cells = {area.x, area.y, g_cell.x * columns, g_rows * cell}
	count := lines_count(&g_set, columns)
	if c.wheel != 0 && draw.contains(area, c.pointer) {
		g_top -= c.wheel
	}
	if g_follow { // with the name above it if there is room
		highest := line_picked - 1 if g_rows > 1 && is_first_line(columns, line_picked) else line_picked
		g_top = clamp(g_top, line_picked - max(g_rows, 1) + 1, highest)
		g_follow = false
	}
	last := max(count - g_rows, 0)
	g_top = clamp(g_top, 0, last)
	g_hover = cell_at(c.pointer)

	if g_set.count == 0 {
		ui.label(c, area, "Nothing matches", theme.MUTED_HI, .Center)
		return
	}
	if last > 0 && g_rows > 0 {
		length := max(area.h * g_rows / count, cell)
		y := area.y + (area.h - length) * g_top / last
		draw.rounded_rect(c.surface, {bar.x + bar.w - theme.GAP_IN, y, theme.GAP_IN, length}, theme.GAP_IN / 2, theme.MUTED)
	}
	for row in 0 ..< g_rows {
		group, first, in_line, ok := line_get(&g_set, columns, g_top + row)
		if !ok {
			break
		}
		y := area.y + row * cell
		if in_line == 0 {
			name_line := draw.Rect{area.x + theme.GAP_IN, y, area.w - theme.GAP_OUT, cell}
			ui.label(c, name_line, g_set.groups[group].name, theme.ACCENT)
			continue
		}
		for index in first ..< first + in_line {
			cell_draw({area.x + (index - first) * g_cell.x, y, g_cell.x, cell}, index)
		}
	}
}

// Whether the line above has the name of the group.
is_first_line :: proc "contextless" (columns, line: int) -> bool {
	_, _, count, ok := line_get(&g_set, columns, line - 1)
	return ok && count == 0
}

cell_draw :: proc "contextless" (r: draw.Rect, index: int) {
	to, ground := g_ui.surface, theme.BG
	if index == g_picked || index == g_hover {
		ground = theme.SELECTED if index == g_picked else theme.HOVER
		draw.rounded_rect(to, draw.inset(r, 1), theme.GAP_IN, ground)
	}
	glyph_put(to, r, g_set.characters[index], theme.FG_HI if index == g_picked else theme.FG, theme.MUTED, ground)
}
