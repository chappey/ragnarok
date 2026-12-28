package inspect

import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/theme"

// The picture.

HEX_ROWS     :: 5 // the least: what is below gives way first
TITLE_LINES  :: 20 // a lower window has no title
CELL_COLUMNS :: 19 // of a reading: a name, and a number of 32 bits with its sign
NAME_COLUMNS :: 7
ROWS_MOST    :: 256 // our choice

// Where the bytes are, in pixels and as of the last picture, since the pointer is about that one.
Layout :: struct {
	bytes, digits: int, // in a row, and of its offset
	split:         int, // the byte with a gap in front, or 0
	rows:          int,
	offset_x:      int,
	hex_x, text_x: int,
	y:             int,
	width, height: int, // of a character, and of a row
}

g_layout := Layout{bytes = 16, rows = 1}
g_top: int // the first row on show
g_draw_again: bool // something has changed while the picture was made
// What is on show, with as much around it as a pattern can reach
@(private="file")
g_shown: [ROWS_MOST * 16 + 2 * PATTERN_MOST]u8
@(private="file")
g_shown_at, g_shown_count: int
@(private="file")
g_cover: [ROWS_MOST * 16]u32 // the nodes of the bytes on show

// That the largest offset in the file needs
@(private="file")
offset_digits :: proc "contextless" () -> int {
	digits := 4
	for (g_size - 1) >> uint(4 * digits) > 0 {
		digits += 1
	}
	return digits
}

// The first of these that fits. 0 digits: as many as needed.
@(private="file")
Shape :: struct {
	bytes, digits, gap: int,
}
@(private="file", rodata)
shapes := [?]Shape {
	{16, 8, 3}, {16, 8, 2}, {16, 0, 2}, {16, 0, 1},
	{8, 8, 3}, {8, 8, 2}, {8, 0, 2}, {8, 0, 1},
	{4, 0, 2}, {4, 0, 1},
}

@(private="file")
hex_columns :: proc "contextless" (bytes: int) -> int {
	return 3 * bytes - 1 + (1 if bytes == 16 else 0)
}

@(private="file")
layout_make :: proc "contextless" (r: draw.Rect) {
	columns := r.w / g_ui.text.width
	for shape in shapes {
		digits := shape.digits if shape.digits > 0 else offset_digits()
		wide := digits + shape.gap + hex_columns(shape.bytes) + shape.gap + shape.bytes
		if wide > columns && shape != shapes[len(shapes) - 1] {
			continue
		}
		x := r.x + max(r.w - ui.columns(&g_ui, wide), 0) / 2
		g_layout = {
			bytes    = shape.bytes,
			digits   = digits,
			split    = 8 if shape.bytes == 16 else 0,
			offset_x = x,
			hex_x    = x + ui.columns(&g_ui, digits + shape.gap),
			text_x   = x + ui.columns(&g_ui, wide - shape.bytes),
			width    = g_ui.text.width,
			height   = ui.line_height(&g_ui),
		}
		break
	}
}

@(private="file")
hex_place :: proc "contextless" (column: int) -> int {
	return g_layout.hex_x + (3 * column + (1 if g_layout.split > 0 && column >= g_layout.split else 0)) * g_layout.width
}

// The byte at a pixel, and which of its two pictures that is.
view_place :: proc "contextless" (p: [2]int) -> (at: int, column: Column, ok: bool) {
	l := &g_layout
	if l.width == 0 || p.y < l.y || p.y >= l.y + l.rows * l.height {
		return
	}
	for i in 0 ..< l.bytes {
		if x := l.text_x + i * l.width; p.x >= x && p.x < x + l.width {
			at, column, ok = i, .Text, true
		}
		if x := hex_place(i) - l.width / 2; p.x >= x && p.x < x + 3 * l.width {
			at, column, ok = i, .Hex, true
		}
	}
	at += (g_top + (p.y - l.y) / l.height) * l.bytes
	return at, column, ok && at < g_size
}

view_draw :: proc "contextless" () {
	g_draw_again = false
	picture_draw()
	if g_draw_again {
		g_draw_again = false
		picture_draw()
	}
}

@(private="file")
picture_draw :: proc "contextless" () {
	if !app.frame_begin(&g_ui) {
		return
	}
	c := &g_ui
	line := ui.line_height(c)
	area := draw.inset(c.surface.clip, theme.PADDING)
	saves := false
	if area.h >= TITLE_LINES * line {
		title := ui.panel(c, draw.split_top(&area, line + 2 * theme.PADDING), theme.SURFACE)
		saves = title_draw(title)
		draw.split_top(&area, theme.GAP_OUT)
	}
	status := ui.status_bar(c, &area)

	lines := (area.h - 4 * theme.PADDING - theme.GAP_OUT) / line
	all := (area.w - 2 * theme.PADDING) / c.text.width
	columns := 6 if all >= 6 * CELL_COLUMNS else 4 if all >= 4 * CELL_COLUMNS else 2 if all >= 2 * CELL_COLUMNS else 1
	wide := all / columns
	box: draw.Rect
	place := 1 if g_format != .None && lines >= 2 * HEX_ROWS else 0 // a line that tells where the cursor is
	if lines = min(readings_draw({}, columns, wide, max(int)) + place, lines - max(HEX_ROWS, lines / 2)); lines > 0 {
		box = draw.split_bottom(&area, lines * line + 2 * theme.PADDING)
		draw.split_bottom(&area, theme.GAP_OUT)
	}
	if tree_is_wanted() {
		// Beside the bytes if both have room, or else in their place as long as it has the keys
		least := offset_digits() + 2 + hex_columns(8) + 8
		tree_columns := clamp(all / 3, TREE_COLUMNS_LEAST, TREE_COLUMNS_MOST)
		tree_width := ui.columns(c, tree_columns) + 2 * theme.PADDING
		if area.w - tree_width - theme.GAP_OUT >= ui.columns(c, least) + 2 * theme.PADDING {
			part := draw.split_right(&area, tree_width)
			draw.split_right(&area, theme.GAP_OUT)
			tree_draw(ui.panel(c, part, border = theme.ACCENT if g_focus == .Tree else theme.BORDER))
		} else if g_focus == .Tree {
			tree_draw(ui.panel(c, area, border = theme.ACCENT))
			area = {}
			g_layout.rows = 0 // no byte can be clicked
		}
	}
	if area.w > 0 {
		bytes_draw(ui.panel(c, area)) // before what tells about the cursor, as the wheel can move that
	}
	if lines > 0 {
		inside := ui.panel(c, box, theme.SURFACE)
		if place > 0 {
			place_draw(draw.split_top(&inside, line))
		}
		if lines > place {
			readings_draw(inside, columns, wide, lines - place)
		}
	}
	status_draw(status)
	title_set()
	app.frame_end(c)
	if saves {
		save(force = false)
		g_draw_again = true
	}
}

// The path, and a button once there is something to save. True if that was pressed.
@(private="file")
title_draw :: proc "contextless" (r: draw.Rect) -> (saves: bool) {
	c, rest := &g_ui, r
	if g_path == "" {
		ui.label(c, rest, NOTHING, theme.MUTED_HI)
		return
	}
	if g_patch_count > 0 {
		saves = ui.button(c, draw.split_right(&rest, ui.columns(c, 8)), "Save", color = theme.WARN)
		draw.split_right(&rest, theme.GAP_OUT)
	}
	text: ui.Phrase
	if g_patch_count > 0 {
		ui.phrase_number(&text, u64(g_patch_count))
		ui.phrase_add(&text, " changed, ")
	} else if !g_file.writable {
		ui.phrase_add(&text, "read-only, ")
	}
	if g_format != .None {
		ui.phrase_add(&text, format_name(g_format), ", ")
	}
	size: [fmt.SIZE_BYTES]u8
	ui.phrase_add(&text, fmt.size_text(size[:], u64(g_size)))
	if wide := ui.columns(c, len(ui.phrase_text(&text)) + 2); rest.w >= 2 * wide {
		ui.label(c, draw.split_right(&rest, wide), ui.phrase_text(&text), theme.MUTED_HI, .Right)
	}
	ui.label(c, rest, g_path, theme.ACCENT, .Tail)
	return
}

@(private="file")
bytes_draw :: proc "contextless" (r: draw.Rect) {
	c, area := &g_ui, r
	each := g_layout.bytes
	layout_make(area)
	l := &g_layout
	if l.bytes != each { // what was on top stays there
		g_top = g_top * each / l.bytes
	}
	if area.h >= (HEX_ROWS + 1) * l.height {
		head_draw(draw.split_top(&area, l.height))
	}
	l.y, l.rows = area.y, clamp(area.h / l.height, 1, ROWS_MOST)

	// The wheel moves the picture, and the cursor comes along if it would be left behind.
	all := (g_size + l.bytes - 1) / l.bytes
	if c.wheel != 0 && draw.contains(r, c.pointer) {
		g_top = clamp(g_top - 3 * c.wheel, 0, max(all - l.rows, 0))
		row := g_at / l.bytes
		if to := clamp(row, g_top, g_top + l.rows - 1); to != row {
			move_rows(to - row)
		}
	}
	row := g_at / l.bytes
	g_top = clamp(clamp(g_top, row - l.rows + 1, row), 0, max(all - l.rows, 0))

	if g_size == 0 {
		ui.label(c, draw.split_top(&area, l.height), "The file is empty" if g_path != "" else "", theme.MUTED_HI, .Center)
		return
	}
	first := g_top * l.bytes
	g_shown_at = max(first - PATTERN_MOST, 0)
	g_shown_count = bytes_get(g_shown_at, g_shown[:first - g_shown_at + l.rows * l.bytes + PATTERN_MOST])
	tree_cover(first, g_cover[:l.rows * l.bytes])
	mark := -1
	if g_marking {
		mark = mark_find(first - g_pattern.count + 1, g_size)
	}
	for i in 0 ..< min(l.rows, all - g_top) {
		row_draw({area.x, area.y + i * l.height, area.w, l.height}, first + i * l.bytes, g_cover[i * l.bytes:][:l.bytes], &mark)
	}
	if all > l.rows { // which part of the file that is
		length := max(area.h * l.rows / all, l.height)
		y := area.y + (area.h - length) * g_top / (all - l.rows)
		bar := draw.Rect{r.x + r.w + theme.GAP_IN / 2, y, theme.GAP_IN, length}
		draw.rounded_rect(c.surface, bar, theme.GAP_IN / 2, theme.MUTED)
	}
}

// The last digit of the offset of each column. The color tells where typing goes.
@(private="file")
head_draw :: proc "contextless" (r: draw.Rect) {
	c, l := &g_ui, &g_layout
	hex, text := theme.MUTED_HI, theme.MUTED_HI
	if g_column == .Hex {
		hex = theme.ACCENT
	} else {
		text = theme.ACCENT
	}
	ui.label(c, {l.offset_x, r.y, l.digits * l.width, r.h}, "Offset" if l.digits >= 6 else "At", theme.MUTED_HI)
	for i in 0 ..< l.bytes {
		digits: [2]u8
		ui.label(c, {hex_place(i), r.y, 2 * l.width, r.h}, hex_format(digits[:], u64(i)), hex)
	}
	ui.label(c, {l.text_x, r.y, l.bytes * l.width, r.h}, "Text", text)
}

// Where the next one of what was searched for begins, among what is on show, or -1
@(private="file")
mark_find :: proc "contextless" (from, end: int) -> int {
	found := pattern_find(&g_pattern, g_shown[:g_shown_count], from - g_shown_at, end - g_shown_at)
	return found + g_shown_at if found >= 0 else -1
}

// `cover` has the node of each byte. `mark` is the next place where what was searched for begins, or one that reaches in
// here.
@(private="file")
row_draw :: proc "contextless" (r: draw.Rect, first: int, cover: []u32, mark: ^int) {
	c, l := &g_ui, &g_layout
	here := g_at >= first && g_at < first + l.bytes
	if here {
		x, end := l.offset_x - theme.GAP_IN, l.text_x + l.bytes * l.width + theme.GAP_IN
		draw.rounded_rect(c.surface, {x, r.y, end - x, r.h}, theme.GAP_IN, theme.HOVER)
	}
	digits: [16]u8
	offset := hex_format(digits[:min(l.digits, len(digits))], u64(first))
	ui.label(c, {l.offset_x, r.y, l.digits * l.width, r.h}, offset, theme.FG if here else theme.MUTED)

	for i in 0 ..< min(l.bytes, g_size - first) {
		at := first + i
		hex := draw.Rect{hex_place(i), r.y, 2 * l.width, r.h}
		text := draw.Rect{l.text_x + i * l.width, r.y, l.width, r.h}
		if at - g_shown_at >= g_shown_count {
			ui.label(c, hex, "??", theme.ERR if at == g_at else theme.MUTED)
			continue // it cannot be read
		}
		value := g_shown[at - g_shown_at]
		for mark^ >= 0 && at >= mark^ + g_pattern.count {
			mark^ = mark_find(mark^ + 1, min(first + l.bytes, g_size))
		}
		_, is_patched := patch_find(at)
		is_marked := bookmark_find(at)
		ground := u32(0)
		has_ground := true
		switch {
		case mark^ >= 0 && at >= mark^: ground = theme.FOUND
		case is_patched:                ground = theme.tint(theme.WARN, STRONG)
		case cover[i] > ROOT:
			ground = theme.tint(node_color(cover[i]), STRONG if is_picked(cover[i]) else SOFT)
		case: has_ground = false
		}
		if has_ground {
			// Without a gap to the byte before, if that is in the same row and belongs to the same thing
			left := l.width / 2
			if i == l.split && l.split > 0 && cover[i] == cover[i - 1] {
				left += l.width
			}
			draw.fill(c.surface, {hex.x - left, r.y, left + 2 * l.width + (l.width + 1) / 2, r.h}, ground)
			draw.fill(c.surface, text, ground)
		}

		printable := value >= ' ' && value <= '~'
		color := theme.FG if printable else theme.MUTED if value == 0 else theme.CODE_NUMBER
		if is_patched {
			color = theme.FG_HI
		}
		hex_color, text_color := color, color
		if at == g_at {
			// The one that is typed into, and the same byte in the other column
			block, other := &hex, &text
			block_color, other_color := &hex_color, &text_color
			if g_column == .Text {
				block, other, block_color, other_color = other, block, other_color, block_color
			}
			draw.fill(c.surface, other^, theme.SELECTED)
			other_color^ = theme.FG_HI
			if g_mode == .Edit {
				draw.fill(c.surface, block^, theme.SELECTED)
				digit := block^
				if g_column == .Hex {
					digit.w = l.width
					digit.x += l.width if g_half || g_full else 0
				}
				draw.fill(c.surface, {digit.x, digit.y + digit.h - theme.BORDER_SIZE, digit.w, theme.BORDER_SIZE}, theme.WARN)
				block_color^ = theme.FG_HI
			} else {
				draw.rounded_rect(c.surface, block^, theme.GAP_IN / 2, theme.ACCENT)
				block_color^ = theme.WHITE
			}
		}
		buffer: [2]u8
		ui.label(c, hex, hex_format(buffer[:], u64(value)), hex_color)
		buffer[0] = value if printable else '.'
		ui.label(c, text, string(buffer[:1]), text_color)
		if is_marked {
			draw.stroke(c.surface, {hex.x - l.width / 2, r.y, 3 * l.width, r.h}, 1, theme.ACCENT)
		}
	}
}

// Whether a node is the picked one or somewhere in that. The one for the whole file does not count.
@(private="file")
is_picked :: proc "contextless" (index: u32) -> bool {
	if g_picked <= ROOT || !tree_is_wanted() {
		return false
	}
	at := index
	for at != 0 && at != g_picked {
		at = node_get(at).parent
	}
	return at != 0
}

@(private="file")
reading_name :: proc "contextless" (reading: Reading) -> string {
	switch reading {
	case .U8:     return "u8"
	case .I8:     return "i8"
	case .Bits:   return "bits"
	case .Utf8:   return "utf-8"
	case .U16_Le: return "u16 le"
	case .U16_Be: return "u16 be"
	case .I16_Le: return "i16 le"
	case .I16_Be: return "i16 be"
	case .U32_Le: return "u32 le"
	case .U32_Be: return "u32 be"
	case .I32_Le: return "i32 le"
	case .I32_Be: return "i32 be"
	case .F32_Le: return "f32 le"
	case .F32_Be: return "f32 be"
	case .U64_Le: return "u64 le"
	case .U64_Be: return "u64 be"
	case .I64_Le: return "i64 le"
	case .I64_Be: return "i64 be"
	case .F64_Le: return "f64 le"
	case .F64_Be: return "f64 be"
	}
	return ""
}

// Draws what the bytes at the cursor are, in `columns` of `wide` characters, and returns how many lines all of it
// takes. The longer ones take two columns if they have to. Without a place it only counts.
@(private="file")
readings_draw :: proc "contextless" (r: draw.Rect, columns, wide, lines: int) -> (used: int) {
	c := &g_ui
	b: [READING_BYTES]u8
	bytes := b[:bytes_get(g_at, b[:]) if r.w > 0 else 0]
	column := 0
	used = 1
	for reading in Reading {
		most := 11
		#partial switch reading {
		case .F32_Le, .F32_Be:                   most = 14
		case .U64_Le, .U64_Be, .I64_Le, .I64_Be: most = 20
		case .F64_Le, .F64_Be:                   most = 24
		}
		span := min(1 if NAME_COLUMNS + most < wide else 2, columns)
		if column + span > columns {
			column, used = 0, used + 1
		}
		if used > lines {
			return lines
		}
		if r.w > 0 {
			line := ui.line_height(c)
			cell := draw.Rect{r.x + r.w * column / columns, r.y + (used - 1) * line, r.w * span / columns, line}
			ui.label(c, draw.split_left(&cell, ui.columns(c, NAME_COLUMNS)), reading_name(reading), theme.MUTED_HI)
			text, ok := reading_text(reading, bytes)
			ui.label(c, cell, text_of(&text) if ok else "-", theme.FG_HI if ok else theme.MUTED)
		}
		column += span
	}
	return
}

@(private="file")
status_draw :: proc "contextless" (r: draw.Rect) {
	c := &g_ui
	switch g_mode {
	case .Command:
		ui.text_input(c, r, ":", &g_line)
		return
	case .Search:
		ui.text_input(c, r, "/", &g_line)
		return
	case .Move, .Edit:
	}
	if g_message != "" {
		ui.label(c, r, g_message, theme.OK if g_message_good else theme.WARN)
		return
	}
	if g_search.is_on {
		text: ui.Phrase
		ui.phrase_add(&text, "Searching: ")
		ui.phrase_number(&text, u64(search_part(&g_search)))
		ui.phrase_add(&text, "%. Escape stops it")
		ui.label(c, r, ui.phrase_text(&text), theme.ACCENT)
		return
	}
	rest := r
	mode := "EDIT  " if g_mode == .Edit else "TREE  " if g_focus == .Tree else "MOVE  "
	ui.label_next(c, &rest, mode, theme.WARN if g_mode == .Edit else theme.ACCENT)
	place: ui.Phrase
	if g_size > 0 {
		digits: [16]u8
		ui.phrase_add(&place, "0x", hex_format(digits[:min(offset_digits(), len(digits))], u64(g_at)), " = ")
		ui.phrase_number(&place, u64(g_at))
	}
	ui.label_next(c, &rest, ui.phrase_text(&place), theme.FG)
	draw.split_left(&rest, ui.columns(c, 2))
	// The longest list of keys that has room
	hints := [?]string {
		"i edit  t tree  f follow  m mark  / find  : go to  :w save  S save as  O open  q quit",
		"i edit  t tree  / find  : go to  :w save  O open",
		"i edit  t tree  / find  :w save",
		"i edit  t tree",
	}
	if g_mode == .Edit {
		hints = {"Tab hex/text  Backspace back  Escape done", "Tab hex/text  Escape done", "Escape done", ""}
	} else if g_focus == .Tree {
		hints = {"Enter open  l in  h out  f follow  t back to the bytes", "Enter open  f follow  t back", "t back", ""}
	}
	for hint in hints {
		if ui.columns(c, len(hint)) <= rest.w {
			ui.label(c, rest, hint, theme.MUTED_HI, .Right)
			break
		}
	}
}

// Its name, and whether it has changes, for the bar.
@(private="file")
title_set :: proc "contextless" () {
	w := ipc.g_window
	MARK :: " [+]"
	ipc.window_title("inspect" if g_path == "" else g_path[max(len(g_path) - len(w.title) + len(MARK), 0):])
	if g_patch_count > 0 {
		w.title_count += u32(copy(w.title[w.title_count:], MARK))
	}
}
