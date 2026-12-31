package terminal

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"
import "lib:system/registry"
import "lib:terminal/vt"
import "lib:text/utf8"
import "lib:ui/keys"
import "lib:ui/theme"

/*
A program that `talks` can have the whole screen and all keys, until it gives them back or ends. The title says which
one it is, since it could draw a prompt like ours. What it leaves goes behind our own lines, as plain text.
[doc:services/09-terminal#9] (9.14)
*/

LENT       :: u64(1) << 63 // in g_places: the rest is a cell of its screen, and not one of our own characters
LENT_BYTES :: 2 * size_of(vt.Cell) * CELLS_MOST
CELLS_MOST :: 48 * 1024 // as lib:draw/font has
LENT_PART  :: 8 * 1024 // our choice: how much of its output is taken between two looks at the keys

g_lent: struct {
	on:       bool,
	lendable: bool, // to the program that runs now
	colors:   bool, // the program that runs now may put some out, up to the end of its line
	written:  bool, // its first row has gone to our lines
	name:     string,
	screen:   vt.Terminal,
	memory:   [^]u8,
	typed:    [8192]u8, // for the program
	typed_count: int,
}

// Whether it can ask for it, or put out colors: it stands alone at a prompt in a window.
lent_allowed :: proc "contextless" (id: registry.Id, known: bool) -> bool {
	return known && (registry.utilities[id].talks || registry.utilities[id].colors) && ipc.g_window != nil && g_result_put == nil
}

// Instead of files, the program gets the keys as its one file.
lent_feed :: proc "contextless" (name: string, colors: bool) {
	g_lent.name, g_lent.lendable, g_lent.colors, g_lent.typed_count = name, true, colors, 0
	lent_size()
	if !file_begin("") {
		return
	}
	for !line_over() {
		lent_follow()
		if g_lent.typed_count > 0 {
			@(static) part: [len(g_lent.typed)]u8 // as more can be typed meanwhile
			count := copy(part[:], g_lent.typed[:g_lent.typed_count])
			g_lent.typed_count = 0
			feed(part[:count])
			feed_tell()
		} else if !drain() {
			wait()
		}
	}
	g_lent.lendable = false
}

// Tells the program how large its screen is, or would be.
lent_size :: proc "contextless" () {
	if !g_lent.lendable || g_drain.pipe == nil || g_grid.columns == 0 {
		return
	}
	if g_lent.on {
		vt.resize(&g_lent.screen, g_grid.columns, g_grid.rows)
	}
	p := g_drain.pipe
	columns, rows := u32(max(g_grid.columns, 2)), u32(g_grid.rows)
	if p.columns != columns || p.rows != rows {
		intrinsics.atomic_store(&p.columns, columns)
		intrinsics.atomic_store(&p.rows, rows)
		sys.event_raise(g_drain.peer)
	}
}

// Does what the program last said of the screen.
lent_follow :: proc "contextless" () {
	if g_drain.pipe == nil {
		return
	}
	wants := bool(intrinsics.atomic_load(&g_drain.pipe.raw))
	if !wants {
		lent_end()
	} else if g_lent.lendable && !g_lent.on {
		g_lent.memory = ipc.memory_new(LENT_BYTES)
		cells := ([^]vt.Cell)(g_lent.memory)[:2 * CELLS_MOST]
		vt.open(&g_lent.screen, cells, g_grid.columns, g_grid.rows, lent_row_keep)
		g_lent.on, g_lent.written = true, false
		g_above, g_selected, g_changed = 0, false, true
		ipc.window_title(g_lent.name)
	}
}

lent_end :: proc "contextless" () {
	if !g_lent.on {
		return
	}
	s := &g_lent.screen
	vt.write(s, transmute([]u8)string("\x1B[?1049l")) // what it left on the other screen is not worth keeping
	used := 0
	for number in 0 ..< s.rows {
		used = number + 1 if row_used(vt.row(s, number)) > 0 else used
	}
	for number in 0 ..< used {
		lent_row_keep(nil, vt.row(s, number))
	}
	if g_lent.written {
		show_glyph('\n')
	}
	g_lent.on, g_selected, g_changed = false, false, true
	ipc.memory_free(g_lent.memory, LENT_BYTES)
	ipc.window_title("terminal")
}

row_used :: proc "contextless" (row: []vt.Cell) -> (count: int) {
	for cell, i in row {
		if cell.character != 0 && cell.character != ' ' {
			count = i + 1
		}
	}
	return
}

// A row that leaves its screen becomes a line of ours. The end of a line goes in front of the next one, so that the
// last line touches the screen below it.
lent_row_keep :: proc "contextless" (_: rawptr, row: []vt.Cell) {
	if g_lent.written {
		show_glyph('\n')
	}
	g_lent.written = true
	for cell in row[:row_used(row)] {
		if .Second not_in cell.marks {
			show_glyph(cell.character if cell.character != 0 else ' ')
		}
	}
}

lent_show :: proc "contextless" (data: []u8) {
	s := &g_lent.screen
	vt.write(s, data)
	typed_add(s.answer[:s.answer_count])
	s.answer_count = 0
	g_changed = true
	g_selected &&= g_dragging || max(g_drag_from, g_drag_to) < LENT // what was selected may have moved
}

// -- Keys --

typed_add :: proc "contextless" (bytes: []u8) {
	if g_lent.typed_count + len(bytes) <= len(g_lent.typed) {
		g_lent.typed_count += copy(g_lent.typed[g_lent.typed_count:], bytes)
	}
}

lent_key :: proc "contextless" (key: keys.Key) {
	buffer: [8]u8
	if key != 0 {
		typed_add(vt.key_bytes(&g_lent.screen, key, &buffer))
	}
}

// Ends of lines only go in if the program can tell that they were not typed, so that nothing runs by itself. No control
// character does, as the mark behind the text begins with one.
lent_paste :: proc "contextless" (text: []u8) {
	before, after := vt.paste_marks(&g_lent.screen)
	if len(text) + len(before) + len(after) + g_lent.typed_count > len(g_lent.typed) {
		return // half of it would be worse
	}
	typed_add(transmute([]u8)before)
	for c in text {
		if c == '\n' && before != "" {
			typed_add({'\r'})
		} else if c >= ' ' && c != 0x7F {
			typed_add({c})
		} else if c == '\n' || c == '\t' {
			typed_add({' '})
		}
	}
	typed_add(transmute([]u8)after)
}

// A program with the other screen, such as an editor, has no lines above that could be scrolled to: it gets arrows, as
// xterm sends them there.
lent_wheel :: proc "contextless" (steps: int) -> bool {
	if !g_lent.on || !g_lent.screen.alternate {
		return false
	}
	for _ in 0 ..< 3 * min(abs(steps), 8) {
		lent_key(keys.UP if steps > 0 else keys.DOWN)
	}
	return true
}

// -- The picture --

// Its screen, below as many of our own lines as are scrolled to.
lent_draw :: proc "contextless" () {
	lent_size()
	s := &g_lent.screen
	if s.alternate {
		g_above = 0
	}
	above := 0
	if g_above > 0 {
		most := min(g_above, g_grid.rows)
		more, count := lines_draw(most, g_above - most)
		above = min(most, count)
		g_above = above + more
	}
	from, to := selection()
	for number in 0 ..< min(s.rows, g_grid.rows - above) {
		row := vt.row(s, number)
		for cell, column in row[:min(s.columns, g_grid.columns)] {
			i := (number + above) * g_grid.columns + column
			place := LENT | u64(number * s.columns + column)
			g_places[i] = place
			to_show := &g_grid.wanted[i]
			to_show.character = cell.character if cell.character != 0 else ' '
			to_show.color, to_show.ground = colors_of(cell)
			if .Underline in cell.marks {
				to_show.cursor = .Underline
			}
			if g_selected && place >= from && place <= to {
				to_show.ground = theme.SELECTED
			}
			if s.cursor && number == s.at.row && column == s.at.column {
				to_show.cursor, to_show.color = .Block, theme.FG_HI
			}
		}
	}
}

colors_of :: proc "contextless" (cell: vt.Cell) -> (color, ground: u32) {
	ink := cell.color
	if .Bold in cell.marks && ink >= vt.INDEXED && ink < vt.INDEXED + 8 {
		ink += 8 // there is one weight of letters
	}
	color = color_of(ink, theme.FG_HI if .Bold in cell.marks else theme.FG)
	ground = color_of(cell.ground, theme.BG)
	if .Reverse in cell.marks {
		color, ground = ground, color
	}
	if .Faint in cell.marks {
		color = (color & 0xFEFEFE) / 2 + (ground & 0xFEFEFE) / 2
	}
	if .Hidden in cell.marks {
		color = ground
	}
	return
}

// The first 16 are those of the theme, as everywhere. The rest is xterm's: a cube of 6 x 6 x 6 colors, and 24 grays.
// https://invisible-island.net/xterm/ctlseqs/ctlseqs.html#h3-Functions-using-CSI-_-ordered-by-the-final-character_s_
color_of :: proc "contextless" (color: vt.Color, otherwise: u32) -> u32 {
	if color < vt.INDEXED {
		return otherwise
	}
	if color >= vt.DIRECT {
		return u32(color) & 0xFFFFFF
	}
	number := u32(color) & 0xFF
	switch number {
	case 0:     return theme.BORDER
	case 1, 9:  return theme.ERR
	case 2, 10: return theme.OK
	case 3, 11: return theme.WARN
	case 4, 12: return theme.ACCENT
	case 5, 13: return theme.CODE_CONSTANT
	case 6, 14: return theme.CODE_NUMBER
	case 7:     return theme.FG
	case 8:     return theme.MUTED
	case 15:    return theme.FG_HI
	case 232 ..= 255: return (8 + 10 * (number - 232)) * 0x010101
	}
	@(static, rodata) levels := [6]u32{0, 95, 135, 175, 215, 255}
	n := number - 16
	return levels[n / 36] << 16 | levels[n / 6 % 6] << 8 | levels[n % 6]
}

// Adds what is selected of its screen, each row as a line.
lent_copy :: proc "contextless" (from, to: u64, bytes: []u8, already: int) -> (count: int) {
	count = already
	if !g_lent.on || to < LENT {
		return
	}
	s := &g_lent.screen
	first := int(from &~ LENT) if from >= LENT else 0
	last := min(int(to &~ LENT), s.columns * s.rows - 1)
	if count > 0 {
		bytes[min(count, len(bytes) - 1)] = '\n'
		count = min(count + 1, len(bytes))
	}
	for number in first / s.columns ..= last / s.columns {
		row := vt.row(s, number)
		begin := first % s.columns if number == first / s.columns else 0
		end := last % s.columns + 1 if number == last / s.columns else s.columns
		for cell in row[begin:max(min(end, row_used(row)), begin)] {
			if count + 5 > len(bytes) {
				return
			}
			if .Second not_in cell.marks {
				character, length := utf8.encode_rune(cell.character if cell.character != 0 else ' ')
				count += copy(bytes[count:], character[:length])
			}
		}
		if number < last / s.columns {
			if count == len(bytes) {
				return
			}
			bytes[count] = '\n'
			count += 1
		}
	}
	return
}
