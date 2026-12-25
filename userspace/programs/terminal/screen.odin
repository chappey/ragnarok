package terminal

import "base:intrinsics"
import "lib:draw"
import "lib:fmt"
import "lib:font"
import "lib:ipc"
import "lib:shown"
import "lib:sys"
import "lib:theme"

/*
What is shown: all that was printed, in one long row of characters that the window breaks into lines
as wide as it is now. Without a window it goes to COM1.
*/

HISTORY       :: 1 << 19 // our choice: characters, which are 2000 lines of 262
HISTORY_FIRST :: 1 << 16 // our choice: room for these at first, as few windows ever have more. Then it doubles
LINES         :: 1 << 13 // and lines
CELLS_STEP    :: 4096 // our choice: more than a row of any screen has

Ink :: enum u8 {
	Plain,
	Typed,
	Prompt,
	Mark, // at the end of the prompt
	Error,
	Folder,
	Match, // what a pattern found
	Quiet, // what stands beside it
	// Those behind are colors that a tool chose: see colors.odin
}

Glyph :: bit_field u32 {
	character: rune | 24,
	ink:       Ink  | 8,
}

// All that only a window needs. A tool's line has none, and starts in a third of the memory without.
Screen :: struct {
	grid:  font.Grid,
	lines: [LINES]u64, // where each begins
}

// Into one Screen, as soon as there is a window
g_grid: ^font.Grid
g_lines: ^[LINES]u64

g_glyphs: []Glyph // at their number modulo its length
g_places: []u64 // the glyph in each cell
g_cells: [^]u8 // the memory of g_places and of the cells of the grid

g_top_line: u64 // after a clear, lines above it are only seen by scrolling
g_line_count: u64 // the last one is where output goes
g_end: u64 // of the glyphs
g_at: u64 // where the next one goes, in the last line
g_ink: Ink
g_above: int // rows that the view is scrolled up
g_changed := true

g_out: proc "contextless" (data: []u8) // where commands print instead: into a pipe or a file
g_result_put: proc "contextless" (data: []u8) // where they do if nothing else is said; nil: to the screen

// Before anything else happens in the window.
screen_new :: proc "contextless" () {
	s := (^Screen)(ipc.memory_new(size_of(Screen)))
	g_grid, g_lines = &s.grid, &s.lines
	g_glyphs = ([^]Glyph)(ipc.memory_new(HISTORY_FIRST * size_of(Glyph)))[:HISTORY_FIRST]
}

// Doubles what is remembered, before the first character of it is forgotten. Without memory it stays as it is.
history_grow :: proc "contextless" () {
	count := len(g_glyphs)
	at, error := ipc.memory_try(2 * count * size_of(Glyph))
	if error != .None {
		return
	}
	more := ([^]Glyph)(at)[:2 * count]
	copy(more, g_glyphs)
	ipc.memory_free(([^]u8)(raw_data(g_glyphs)), count * size_of(Glyph))
	g_glyphs = more
}

// Room for the cells of a window of that size, once the size of the text is known. Without memory for more the grid has
// only as many rows as fit.
cells_fit :: proc "contextless" (width, height: int) {
	EACH :: 2 * size_of(font.Cell) + size_of(u64)
	count := min(max(width / g_grid.width, 1) * max(height / g_grid.height, 1), font.CELLS_MOST)
	count = (count + CELLS_STEP - 1) / CELLS_STEP * CELLS_STEP
	had := len(g_places)
	if count <= had {
		return
	}
	at, error := ipc.memory_try(count * EACH)
	if error != .None {
		if had == 0 {
			ipc.exit("Not enough memory")
		}
		return
	}
	if had > 0 {
		ipc.memory_free(g_cells, had * EACH)
	}
	g_cells = at
	font.grid_open(g_grid, ([^]font.Cell)(at)[:2 * count])
	g_places = ([^]u64)(at[2 * count * size_of(font.Cell):])[:count]
}

screen_open :: proc "contextless" () {
	g_grid.padding = theme.PADDING
	if !font.text_open(&g_grid.renderer, ipc.font_map(), ipc.window_text_size()) {
		ipc.exit("There is no font")
	}
	g_line_count = 1
}

screen_clear :: proc "contextless" () {
	if ipc.g_window == nil {
		show_puts("\x1B[2J\x1B[H") // ECMA-48, 8.3.39 and 8.3.21
		return
	}
	g_lines[g_line_count % LINES] = g_end
	g_line_count += 1
	g_at = g_end
	// The view begins here, until there is more than fits.
	g_top_line = g_line_count - 1
	g_changed = true
}

out_color :: proc "contextless" (ink: Ink) {
	g_ink = ink
}

// -- For commands: the screen, or a pipe or file --

out_putc :: proc "contextless" (c: u8) {
	if g_out != nil {
		g_out({c})
	} else {
		show_putc(c)
	}
}

out_puts :: proc "contextless" (parts: ..string) {
	if g_out == nil {
		show_puts(..parts)
		return
	}
	for part in parts {
		g_out(transmute([]u8)part)
	}
}

// Text from outside.
out_text :: proc "contextless" (text: []u8) {
	if g_out != nil {
		g_out(text)
	} else {
		show_text(text)
	}
}

out_u64 :: proc "contextless" (value: u64, width := 0) {
	buffer: [20]u8
	text := fmt.format_u64(&buffer, value)
	for _ in len(text) ..< width {
		out_putc(' ')
	}
	out_puts(text)
}

out_hex :: proc "contextless" (value: u64, digits: int) {
	letters := "0123456789abcdef"
	for i := digits - 1; i >= 0; i -= 1 {
		out_putc(letters[value >> u64(i * 4) & 15])
	}
}

// -- The screen itself --

show_puts :: proc "contextless" (parts: ..string) {
	for part in parts {
		for i in 0 ..< len(part) {
			show_putc(part[i])
		}
	}
}

show_putc :: proc "contextless" (c: u8) {
	if g_serial != nil {
		if c == '\n' {
			serial_put('\r')
		}
		serial_put(c)
		sys.event_raise(g_serial_notify)
	}
	if ipc.g_window != nil {
		show_glyph(rune(c))
	}
	note_put(c)
}

serial_put :: proc "contextless" (c: u8) {
	s := g_serial
	for s.put.count - intrinsics.atomic_load(&s.put_read.count) >= ipc.SERIAL_BYTES {
		sys.event_raise(g_serial_notify)
		ipc.wake_wait()
	}
	s.put_bytes[s.put.count % ipc.SERIAL_BYTES] = c
	intrinsics.atomic_store(&s.put.count, s.put.count + 1)
}

show_glyph :: proc "contextless" (c: rune) {
	g_changed = true
	switch c {
	case '\b':
		if g_at > g_lines[(g_line_count - 1) % LINES] {
			g_at -= 1
		}
		return
	case '\n':
		g_at = g_end
	case '\t':
		for {
			show_glyph(' ')
			if (g_at - g_lines[(g_line_count - 1) % LINES]) % 8 == 0 {
				return
			}
		}
	}
	if g_at == u64(len(g_glyphs)) && g_end == g_at && g_at < HISTORY {
		history_grow()
	}
	glyph_at(g_at)^ = {character = c, ink = g_ink}
	g_at += 1
	more := g_at > g_end
	g_end = max(g_end, g_at)
	if c == '\n' {
		g_lines[g_line_count % LINES] = g_end
		g_line_count += 1
	}
	// Whoever looks at what was before goes on seeing the same rows.
	if (g_above > 0 || (g_mark.on && !g_lent.on)) && more && (g_end - g_lines[(g_line_count - 1) % LINES]) % u64(g_grid.columns) == 0 {
		g_above += 1
	}
}

// What can be shown of some bytes: UTF-8 in a window, ASCII at COM1.
// https://www.rfc-editor.org/rfc/rfc3629.html#section-3
show_text :: proc "contextless" (text: []u8) {
	@(static) partial: rune
	@(static) more: int
	if g_headless { // whoever reads the notes sees to that
		for c in text {
			note_put(c)
		}
		return
	}
	for c in text {
		switch {
		case c == '\n' || c == '\t' || (c >= 0x20 && c <= 0x7E): show_putc(c)
		case c == '\r':
		case c & 0xC0 == 0x80:
			partial = partial << 6 | rune(c & 0x3F)
			more -= 1
			if more == 0 && ipc.g_window != nil {
				show_glyph(partial if partial >= 0xA0 && partial <= 0x10FFFF else 0xFFFD)
			}
			continue
		case c >= 0xC0:
			more = 1 if c < 0xE0 else 2 if c < 0xF0 else 3
			partial = rune(c & (0x3F >> u8(more)))
			if ipc.g_window == nil {
				show_putc('?')
			}
			continue
		case: show_putc('.')
		}
		more = 0
	}
}

glyph_at :: proc "contextless" (at: u64) -> ^Glyph {
	return &g_glyphs[at % u64(len(g_glyphs))]
}

rows_of :: proc "contextless" (number: u64) -> int {
	from := g_lines[number % LINES]
	end := g_lines[(number + 1) % LINES] - 1 if number + 1 < g_line_count else g_end
	return int(end - from) / g_grid.columns + 1
}

// The oldest line that is still whole.
line_first :: proc "contextless" () -> u64 {
	number := g_line_count - min(g_line_count, LINES - 1)
	for number + 1 < g_line_count && g_lines[number % LINES] + u64(len(g_glyphs)) <= g_end {
		number += 1
	}
	return number
}

screen_scroll :: proc "contextless" (rows: int) {
	g_above = max(g_above + rows, 0)
	g_changed = true
}

screen_draw :: proc "contextless" () {
	if ipc.g_window == nil {
		return
	}
	width, height, new, ok := ipc.window_resize()
	if !ok || (!new && !g_changed && g_grid.columns != 0 && !ipc.shown_is_asked()) {
		return
	}
	g_changed = false
	began := ipc.now_us()
	target := draw.surface(ipc.pixels(ipc.g_window), width, width, height)
	if new || g_grid.columns == 0 {
		if !font.text_resize(&g_grid.renderer, ipc.window_text_size()) {
			return
		}
		cells_fit(width, height)
		font.grid_resize(g_grid, target, theme.BG)
	}
	font.grid_clear(g_grid, theme.FG, theme.BG)
	shown.begin(target.pixels)
	for &place in g_places[:g_grid.columns * g_grid.rows] {
		place = g_end
	}
	if g_lent.on {
		lent_draw()
	} else {
		mark_keep()
		g_above, _ = lines_draw(g_grid.rows, g_above)
		if g_find.on && (g_find.typing || !g_mark.on) {
			find_draw()
		} else {
			mark_draw()
		}
		recall_draw()
	}
	top, bottom := font.grid_show(g_grid, target)
	shown.end()
	if new {
		top, bottom = 0, height
	}
	if bottom > 0 {
		ipc.window_drawn(began, bottom - top)
		ipc.window_show(top, bottom)
	}
}

DRAW_US :: u64(33_000) // our choice: how long whatever never waits goes on before it shows what it prints

// For what may go on without `wait`, which draws otherwise.
screen_follow :: proc "contextless" () {
	@(static) drawn_us: u64
	if g_changed && ipc.now_us() - drawn_us > DRAW_US {
		screen_draw()
		drawn_us = ipc.now_us() // so that at least half of the time is left for the rest, however long it took
	}
}

// Shows lines in the first rows of the window, `above` rows up from the end if there are so many. Returns how many
// it is, and how many rows there were to show.
lines_draw :: proc "contextless" (rows, above: int) -> (least_above, count: int) {
	// Goes up from the end until the rows are full. The first rows of that line may be above the view, and `row` is
	// negative then.
	oldest := line_first()
	least := oldest if above > 0 || g_lent.on || g_find.on || g_mark.on else max(oldest, g_top_line)
	number := g_line_count - 1
	count = rows_of(number)
	for count < rows + above && number > least {
		number -= 1
		count += rows_of(number)
	}
	least_above = min(above, max(count - rows, 0))
	row := min(rows + least_above - count, 0)

	from, to := selection()
	found := 0 // characters left of something that was looked for
	is_shown := false // and it is the one to look at
	for ; number < g_line_count && row < rows; number += 1 {
		start := g_lines[number % LINES]
		end := g_lines[(number + 1) % LINES] if number + 1 < g_line_count else g_end + 1
		for at in start ..< end {
			y, x := row + int(at - start) / g_grid.columns, int(at - start) % g_grid.columns
			found -= 1
			if find_fits(at) && (found <= 0 || at == g_find.at) {
				found, is_shown = g_find.count, at == g_find.at
			}
			is_marked := g_mark.on && !g_lent.on && at == g_mark.at
			if y < 0 || y >= rows || (x == 0 && at + 1 == end && at != start && number + 1 < g_line_count && !is_marked) {
				continue
			}
			i := y * g_grid.columns + x
			cell := &g_grid.wanted[i]
			g_places[i] = at
			if at < g_end {
				glyph := glyph_at(at)
				cell.character = glyph.character if glyph.character != '\n' else ' '
				cell.color = ink_color(glyph.ink)
			}
			if at >= g_link_from && at < g_link_to {
				cell.cursor, cell.color = .Underline, theme.ACCENT
			}
			if g_selected && at >= from && at <= to {
				cell.ground = theme.SELECTED
			}
			if found > 0 {
				cell.ground = theme.ACCENT if is_shown else theme.FOUND
				cell.color = theme.ON_ACCENT if is_shown else theme.FG_HI
			}
			if g_mark.on && !g_lent.on {
				if is_marked {
					cell.cursor, cell.color = .Block, theme.WARN
					g_mark.row = y
				}
			} else if at == g_at && number + 1 == g_line_count && !g_busy {
				cell.cursor, cell.color = .Block, theme.FG_HI
			}
		}
		row += rows_of(number)
	}
	return
}
