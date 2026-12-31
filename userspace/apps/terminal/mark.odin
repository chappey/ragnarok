package terminal

import "lib:fmt"
import "lib:ipc"
import "lib:text/utf8"
import "lib:ui/keys"
import "lib:ui/theme"

/*
Selecting what was printed. With the mouse: a drag, two clicks for a word, three for a line, and Shift with a click to go
on from what is selected. With the keys: Ctrl+Shift+M gives a cursor that goes through all lines that are still kept,
with the keys of Vim. [doc:services/09-terminal#9] (9.7, 9.21)
*/

CLICKS_US :: u64(400_000) // our choice: between two clicks that belong together
EDGE_US   :: u64(40_000) // our choice: for each row, while the pointer is held above or below the window

Unit :: enum u8 {
	Character,
	Word,
	Line,
}

g_mark: struct {
	on:        bool, // the keys move the cursor
	selecting: bool,
	unit:      Unit, // Character or Line
	at, from:  u64, // the cursor, and where the selection began
	column:    int, // that going up and down keeps to
	row:       int, // of the window, as of the last picture, or -1
	copied:    int, // characters
}

g_dragging: bool
g_drag_from, g_drag_to: u64 // the selection, both within it; none if g_selected is false
g_selected: bool
@(private="file")
g_drag: struct {
	unit:       Unit,
	from, to:   u64, // what the button went down on
	pressed_us: u64,
	pressed_at: u64,
	x, y:       int, // the cell under the pointer
	edge:       int, // -1: it is above the window, 1: below
	edge_us:    u64, // when the next row comes
}

selection :: proc "contextless" () -> (from, to: u64) {
	return min(g_drag_from, g_drag_to), max(g_drag_from, g_drag_to)
}

// The line that a character is in.
line_of :: proc "contextless" (at: u64) -> u64 {
	low, high := line_first(), g_line_count - 1
	for low < high {
		middle := (low + high + 1) / 2
		if g_lines[middle % LINES] <= at {
			low = middle
		} else {
			high = middle - 1
		}
	}
	return low
}

// Its first character, and the end of the line, or where the next character goes.
line_span :: proc "contextless" (number: u64) -> (start, end: u64) {
	return g_lines[number % LINES], g_lines[(number + 1) % LINES] - 1 if number + 1 < g_line_count else g_end
}

@(private="file")
is_part :: proc "contextless" (at: u64) -> bool {
	if at >= g_end {
		return false
	}
	switch glyph_at(at).character {
	case 0 ..= ' ', '"', '\'', '<', '>', '|', '(', ')', '[', ']', '{', '}', '`', ',', ';', 0xA0: return false
	}
	return true
}

// The word or line around a character. In the screen that is lent to a program there are only characters.
@(private="file")
unit_at :: proc "contextless" (at: u64, unit: Unit) -> (from, to: u64) {
	if unit == .Character || at >= LENT || at > g_end {
		return at, at
	}
	from, to = at, at
	start, end := line_span(line_of(at))
	if unit == .Line {
		return start, end
	}
	for is_part(at) && from > start && is_part(from - 1) {
		from -= 1
	}
	for is_part(at) && to + 1 < end && is_part(to + 1) {
		to += 1
	}
	return
}

// Selects with the left button, and copies that once it is let go.
screen_drag :: proc "contextless" (event: ipc.Event, down: bool) {
	if g_grid.columns == 0 { // nothing is on show yet
		return
	}
	d := &g_drag
	was := g_dragging
	g_dragging = down
	d.x = clamp((int(event.x) - g_grid.padding) / g_grid.width, 0, g_grid.columns - 1)
	d.y = clamp((int(event.y) - g_grid.padding) / g_grid.height, 0, g_grid.rows - 1)
	link_look(g_places[d.y * g_grid.columns + d.x] if event.kind != .Blur else g_end)
	if !was && !down {
		return
	}
	if !was && event.kind == .Button && recall_click(d.y) {
		g_dragging = false
		return
	}
	if event.kind != .Blur {
		at := place_under()
		if was {
			drag_to(at)
		} else {
			now := ipc.now_us()
			is_again := now - d.pressed_us < CLICKS_US && at == d.pressed_at
			d.unit = Unit((int(d.unit) + 1) % len(Unit)) if is_again && at < g_end else .Character
			d.pressed_us, d.pressed_at = now, at
			if !(g_selected && g_typing.modifiers & keys.SHIFT_BITS != 0) {
				d.from, d.to = unit_at(at, d.unit)
				g_selected = d.unit == .Line || (d.unit == .Word && is_part(at))
				g_drag_from, g_drag_to = d.from, d.to
			} else {
				d.unit = .Character
				d.from, d.to = selection()
				drag_to(at)
			}
			g_changed = true
		}
		d.edge = -1 if int(event.y) < g_grid.padding else 1 if int(event.y) >= g_grid.padding + g_grid.rows * g_grid.height else 0
		if d.edge == 0 || g_lent.on {
			d.edge_us = 0
		} else if d.edge_us == 0 {
			d.edge_us = ipc.now_us() + EDGE_US
		}
	}
	if !down {
		d.edge_us = 0
	}
	if was && !down && g_selected {
		selection_copy()
	} else if was && !down && event.kind == .Button {
		link_open(g_places[d.y * g_grid.columns + d.x])
	}
}

// The character in the cell under the pointer. Behind the end of a line it is that end.
@(private="file")
place_under :: proc "contextless" () -> (at: u64) {
	d := &g_drag
	at = g_places[d.y * g_grid.columns + d.x]
	for left := d.x; left > 0 && at == g_end; left -= 1 {
		at = g_places[d.y * g_grid.columns + left - 1]
	}
	return
}

@(private="file")
drag_to :: proc "contextless" (at: u64) {
	d := &g_drag
	from, to := unit_at(at, d.unit)
	if from != d.from || to != d.to {
		g_selected = true
	}
	g_drag_from, g_drag_to = min(from, d.from), max(to, d.to)
	g_changed = true
}

// When the next row is due while the pointer is held outside of the window, or 0
drag_due :: proc "contextless" () -> u64 {
	return g_drag.edge_us if g_dragging else 0
}

drag_step :: proc "contextless" () {
	d := &g_drag
	if due := drag_due(); due == 0 || ipc.now_us() < due {
		return
	}
	d.edge_us = ipc.now_us() + EDGE_US
	screen_scroll(-d.edge)
	screen_draw() // so that there is something else under the pointer
	drag_to(place_under())
}

// Offers what is selected to the clipboard, as far as it is still remembered and has room. Returns how many characters.
selection_copy :: proc "contextless" () -> (copied: int) {
	@(static) bytes: [ipc.CLIP_BYTES_MOST]u8
	count := 0
	from, to := selection()
	oldest := g_end - min(g_end, u64(len(g_glyphs)))
	for at in max(from, oldest) ..< min(to + 1, g_end) {
		if count + 4 > len(bytes) {
			break
		}
		character, length := utf8.encode_rune(glyph_at(at).character)
		count += copy(bytes[count:], character[:length])
		copied += 1
	}
	count = lent_copy(from, to, bytes[:], count)
	ipc.clip_copy(bytes[:count])
	return
}

// -- With the keys --

// The cursor begins at what was found, if that is on show, or else where the next character would go.
mark_open :: proc "contextless" () {
	if g_lent.on || g_grid.columns == 0 {
		return
	}
	g_recall.on = false
	was_found := g_find.on && g_find.matches > 0
	g_mark = {on = true, row = -1}
	g_selected = false
	mark_go(g_find.at if was_found else g_at)
	g_find.typing = false
}

@(private="file")
mark_close :: proc "contextless" () {
	g_mark.on, g_find.on, g_changed = false, false, true
	g_above = 0
}

// Takes the cursor somewhere, the selection along with it, and scrolls there.
mark_go :: proc "contextless" (to: u64, keeps_column := false) {
	m := &g_mark
	number := line_of(clamp(to, g_lines[line_first() % LINES], g_end))
	start, end := line_span(number)
	m.at = clamp(to, start, end)
	if !keeps_column {
		m.column = int(m.at - start) % g_grid.columns
	}
	if m.selecting {
		a, _ := unit_at(min(m.at, m.from), m.unit)
		_, b := unit_at(max(m.at, m.from), m.unit)
		g_drag_from, g_drag_to, g_selected = a, b, true
	}
	below := rows_below(m.at)
	g_above = clamp(g_above, max(below - g_grid.rows + 1, 0), below)
	g_changed = true
}

// What is printed meanwhile can take the oldest lines away, and the cursor with them.
mark_keep :: proc "contextless" () {
	m := &g_mark
	oldest := g_lines[line_first() % LINES]
	m.at, m.from, m.row = max(m.at, oldest), max(m.from, oldest), -1
}

// How many rows there are below the one with that character.
rows_below :: proc "contextless" (at: u64) -> (below: int) {
	for number := g_line_count - 1; ; number -= 1 {
		if start := g_lines[number % LINES]; start <= at || number == line_first() {
			return below + rows_of(number) - 1 - int(at - min(start, at)) / g_grid.columns
		}
		below += rows_of(number)
	}
}

@(private="file")
mark_rows :: proc "contextless" (by: int) {
	m := &g_mark
	number := line_of(m.at)
	start, _ := line_span(number)
	row := int(m.at - start) / g_grid.columns
	for _ in 0 ..< abs(by) {
		row += 1 if by > 0 else -1
		if row < 0 {
			if number == line_first() {
				row = 0
				break
			}
			number -= 1
			row = rows_of(number) - 1
		} else if row >= rows_of(number) {
			if number + 1 == g_line_count {
				row -= 1
				break
			}
			number += 1
			row = 0
		}
	}
	end: u64
	start, end = line_span(number)
	mark_go(min(start + u64(row * g_grid.columns + m.column), end), keeps_column = true)
}

// To the start of the next word, or of this one or the one before.
@(private="file")
mark_word :: proc "contextless" (forward: bool) {
	at := g_mark.at
	if forward {
		for is_part(at) {
			at += 1
		}
		for at < g_end && !is_part(at) {
			at += 1
		}
	} else {
		first := g_lines[line_first() % LINES]
		for at > first && !is_part(at - 1) {
			at -= 1
		}
		for at > first && is_part(at - 1) {
			at -= 1
		}
	}
	mark_go(at)
}

// To the line above or below that has a prompt.
@(private="file")
mark_prompt :: proc "contextless" (forward: bool) {
	first := line_first()
	for number := line_of(g_mark.at); number != (g_line_count - 1 if forward else first); {
		number = number + 1 if forward else number - 1
		if start, end := line_span(number); start < end && glyph_at(start).ink == .Prompt {
			mark_go(start)
			return
		}
	}
}

@(private="file")
mark_select :: proc "contextless" (unit: Unit) {
	m := &g_mark
	if m.selecting && m.unit == unit {
		m.selecting, g_selected = false, false
	} else {
		m.from = m.from if m.selecting else m.at
		m.selecting, m.unit = true, unit
	}
	mark_go(m.at)
}

mark_key :: proc "contextless" (key: keys.Key) {
	m := &g_mark
	mark_keep()
	m.copied = 0
	g_changed = true
	key := key
	switch key {
	case keys.SHIFT | keys.LEFT, keys.SHIFT | keys.RIGHT, keys.SHIFT | keys.UP, keys.SHIFT | keys.DOWN, keys.SHIFT | keys.HOME, keys.SHIFT | keys.END:
		if !m.selecting {
			mark_select(.Character)
		}
		key &~= keys.SHIFT
	}
	start, end := line_span(line_of(m.at))
	switch key {
	case 'h', keys.LEFT:                      mark_go(m.at - 1 if m.at > 0 else 0)
	case 'l', keys.RIGHT:                     mark_go(m.at + 1)
	case 'j', keys.DOWN:                      mark_rows(1)
	case 'k', keys.UP:                        mark_rows(-1)
	case keys.CONTROL | 'd':                  mark_rows(g_grid.rows / 2)
	case keys.CONTROL | 'u':                  mark_rows(-g_grid.rows / 2)
	case keys.PAGE_DOWN, keys.CONTROL | 'f':  mark_rows(g_grid.rows - 1)
	case keys.PAGE_UP, keys.CONTROL | 'b':    mark_rows(1 - g_grid.rows)
	case 'w', keys.CONTROL | keys.RIGHT:      mark_word(forward = true)
	case 'b', keys.CONTROL | keys.LEFT:       mark_word(forward = false)
	case '0', keys.HOME:                      mark_go(start)
	case '$', keys.END:                       mark_go(max(end, start + 1) - 1)
	case 'g':                                 mark_go(0)
	case 'G':                                 mark_go(g_end)
	case '[', ']':                            mark_prompt(forward = key == ']')
	case 'v', ' ':                            mark_select(.Character)
	case 'V':                                 mark_select(.Line)
	case 'o':
		if m.selecting {
			m.at, m.from = m.from, m.at
			mark_go(m.at)
		}
	case 'y', keys.ENTER:
		if !m.selecting {
			mark_select(.Line)
		}
		m.copied = selection_copy()
		m.selecting = false
		if key == keys.ENTER {
			mark_close()
		}
	case '/': find_open()
	case 'n', 'N':
		if g_find.count > 0 {
			g_find.on, g_find.typing, g_find.at = true, false, m.at
			find_go(older = key == 'n')
			if g_find.matches > 0 {
				mark_go(g_find.at)
			}
		}
	case keys.ESCAPE:
		if m.selecting {
			m.selecting, g_selected = false, false
		} else {
			mark_close()
		}
	case 'q', keys.CONTROL | 'c':
		g_selected = false
		mark_close()
	}
}

// Says which keys there are, in the last row, or in the first one if the cursor is there.
mark_draw :: proc "contextless" () {
	m := &g_mark
	if !m.on || g_grid.rows < 2 {
		return
	}
	y := 0 if m.row == g_grid.rows - 1 else g_grid.rows - 1
	bar_begin(y, theme.SURFACE)
	at := 1
	text: [64]u8
	if m.copied > 0 {
		bar_put(y, &at, fmt.bprintf(text[:], "Copied %i characters  ", m.copied), theme.OK)
	} else {
		bar_put(y, &at, "Select " if !m.selecting else "Lines " if m.unit == .Line else "Characters ", theme.ACCENT)
	}
	if g_find.on && g_find.matches > 0 {
		bar_put(y, &at, fmt.bprintf(text[:], "%i of %i  ", g_find.number, g_find.matches), theme.FG)
	}
	bar_put(y, &at, "y copies  o other end  Esc" if m.selecting else "v or V selects  / finds  [ ] prompts  Esc", theme.MUTED_HI)
}
