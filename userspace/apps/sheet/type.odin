package sheet

import "lib:document/formulas"
import "lib:document/sheet"
import "lib:strings"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"

/*
The cell that is being typed. A formula can take the names of cells from the grid: where one can stand, the arrows and the
mouse point at cells instead of moving the cursor, and put their name in.
*/

g_type: struct {
	bytes:   [sheet.CELL_TEXT_MOST]u8,
	count:   int,
	at:      int, // the cursor
	again:   bool, // what was there is changed, so the arrows move in the text
	points:  bool, // the last thing in the text is a name that the arrows still change
	first:   int, // where that begins and ends
	end:     int,
	from:    formulas.Cell, // what it names
	to:      formulas.Cell,
	tab:     ^sheet.Tab, // that the cell is on
}

type_text :: proc "contextless" () -> string {
	return string(g_type.bytes[:g_type.count])
}

type_begin :: proc "contextless" (text: string, again := false) {
	g_mode, g_type.tab = .Type, g_sheet.tab
	g_type.count = copy(g_type.bytes[:], text)
	g_type.at, g_type.again, g_type.points = g_type.count, again, false
	g_follows = true
	if g_whole != .None {
		g_whole = .None
		g_anchor = g_cursor
	}
}

is_formula :: proc "contextless" () -> bool {
	return g_type.count > 0 && g_type.bytes[0] == '='
}

// Puts what was typed into the cell. False if it is a formula that cannot be read, and then the cursor is where.
type_end :: proc "contextless" (everywhere := false) -> bool {
	tab_show(g_type.tab)
	if is_formula() && g_type.count > 1 {
		error, at := formulas.formula_check(type_text()[1:])
		for error == .Unclosed && g_type.count < len(g_type.bytes) { // the ) at the end is what one forgets
			g_type.bytes[g_type.count] = ')'
			g_type.count += 1
			if error, at = formulas.formula_check(type_text()[1:]); error != .None && error != .Unclosed {
				g_type.count -= 1
				error, at = formulas.formula_check(type_text()[1:])
				break
			}
		}
		if error != .None {
			g_type.at, g_type.points = clamp(at + 1, 1, g_type.count), false
			g_type.again = true
			return note_set(true, formulas.error_text(error), ". Escape drops the formula")
		}
	}
	g_mode = .Grid
	if !everywhere && type_text() == sheet.source_of(&g_sheet, g_cursor) {
		return true
	}
	step_begin()
	sheet.source_set(&g_sheet, g_cursor, type_text())
	if everywhere && !is_single() {
		if sheet.block_copy(&g_sheet, &g_fill, {g_cursor, g_cursor}) {
			sheet.block_paste(&g_sheet, &g_fill, selection())
		}
	}
	if step_end() {
		widths_grow(selection() if everywhere else {g_cursor, g_cursor})
	}
	return true
}

g_fill: sheet.Block

type_put :: proc "contextless" (text: string) {
	t := &g_type
	if t.count + len(text) > len(t.bytes) {
		note_set(true, sheet.refusal_text(.Long))
		return
	}
	copy(t.bytes[t.at + len(text):], t.bytes[t.at:t.count])
	copy(t.bytes[t.at:], text)
	t.count += len(text)
	t.at += len(text)
}

@(private="file")
type_cut :: proc "contextless" (from, to: int) {
	t := &g_type
	copy(t.bytes[from:], t.bytes[to:t.count])
	t.count -= to - from
	t.at = from
}

@(private="file")
place_before :: proc "contextless" (at: int) -> int {
	at := at
	at = max(at - 1, 0)
	for at > 0 && g_type.bytes[at] & 0xC0 == 0x80 {
		at -= 1
	}
	return at
}

place_after :: proc "contextless" (at: int) -> int {
	at := at
	at = min(at + 1, g_type.count)
	for at < g_type.count && g_type.bytes[at] & 0xC0 == 0x80 {
		at += 1
	}
	return at
}

@(private="file")
is_word_byte :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9' || strings.lower(c) >= 'a' && strings.lower(c) <= 'z' || c >= 0x80 || c == '$'
}

@(private="file")
word_before :: proc "contextless" (at: int) -> int {
	at := at
	for at > 0 && !is_word_byte(g_type.bytes[at - 1]) {
		at -= 1
	}
	for at > 0 && is_word_byte(g_type.bytes[at - 1]) {
		at -= 1
	}
	return at
}

@(private="file")
word_after :: proc "contextless" (at: int) -> int {
	at := at
	for at < g_type.count && !is_word_byte(g_type.bytes[at]) {
		at += 1
	}
	for at < g_type.count && is_word_byte(g_type.bytes[at]) {
		at += 1
	}
	return at
}

type_key :: proc "contextless" (key: keys.Key) {
	t := &g_type
	shift := app.shift_held()
	by: formulas.Cell
	switch key &~ keys.SHIFT {
	case keys.LEFT:  by = {-1, 0}
	case keys.RIGHT: by = {1, 0}
	case keys.UP:    by = {0, -1}
	case keys.DOWN:  by = {0, 1}
	}
	if by != {} && (t.points || !t.again) {
		if t.points || can_point() {
			from := t.to if t.points else g_cursor
			point_at({from.column + by.column, from.row + by.row}, extends = shift && t.points)
		} else if type_end() {
			cursor_move(int(by.column), int(by.row))
		}
		return
	}
	is_pointing := t.points
	t.points = false
	if is_pointing && (key == keys.CONTROL | keys.PAGE_UP || key == keys.CONTROL | keys.PAGE_DOWN) {
		t.points = true // the name can be one there instead
	}
	switch key {
	case keys.LEFT:                                        t.at = place_before(t.at)
	case keys.RIGHT:                                       t.at = place_after(t.at)
	case keys.HOME, keys.UP, keys.CONTROL | 'a':           t.at = 0
	case keys.END, keys.DOWN, keys.CONTROL | 'e':          t.at = t.count
	case keys.CONTROL | keys.LEFT, keys.ALT | 'b':         t.at = word_before(t.at)
	case keys.CONTROL | keys.RIGHT, keys.ALT | 'f':        t.at = word_after(t.at)
	case keys.BACKSPACE:                                   type_cut(t.first if is_pointing else place_before(t.at), t.at)
	case keys.DELETE:                                      type_cut(t.at, place_after(t.at))
	case keys.CONTROL | keys.BACKSPACE, keys.ALT | keys.BACKSPACE, keys.CONTROL | 'w': type_cut(word_before(t.at), t.at)
	case keys.CONTROL | keys.DELETE, keys.ALT | 'd':       type_cut(t.at, word_after(t.at))
	case keys.CONTROL | 'u':                               type_cut(0, t.at)
	case keys.CONTROL | 'k':                               type_cut(t.at, t.count)
	case keys.F2:                                          t.again = !t.again
	case keys.F4:                                          fixed_step()
	case keys.CONTROL | keys.PAGE_UP:                      tab_step(-1)
	case keys.CONTROL | keys.PAGE_DOWN:                    tab_step(1)
	case keys.ESCAPE:
		tab_show(g_type.tab)
		g_mode = .Grid
	case keys.ALT | keys.ENTER:                            type_put("\n")
	case keys.CONTROL | keys.ENTER:                        type_end(everywhere = true)
	case keys.ENTER:
		if type_end() {
			cursor_move(0, -1 if shift else 1)
		}
	case keys.TAB:
		if name, count := name_offered(); count > 0 {
			type_cut(t.at - count, t.at)
			type_put(name)
			type_put("(")
		} else if type_end() {
			cursor_move(-1 if shift else 1, 0)
		}
	case keys.CONTROL | 's', keys.CONTROL | 'p':
		if type_end() {
			grid_key(key)
		}
	case keys.CONTROL | 'v': paste_ask()
	case ' ' ..= '~':
		c := [1]u8{u8(key)}
		type_put(string(c[:]))
	}
}

// -- Pointing at cells --

// Whether the name of a cell can stand at the cursor
can_point :: proc "contextless" () -> bool {
	t := &g_type
	if !is_formula() || t.at == 0 || t.at < t.count && is_word_byte(t.bytes[t.at]) {
		return false
	}
	at := t.at
	for at > 0 && t.bytes[at - 1] == ' ' {
		at -= 1
	}
	quotes := 0
	for c in t.bytes[:at] {
		quotes += 1 if c == '"' else 0
	}
	if quotes % 2 != 0 {
		return false
	}
	switch t.bytes[at - 1] {
	case '=', '+', '-', '*', '/', '^', '&', '<', '>', '(', ',', ';', ':': return true
	}
	return false
}

// Puts the name of a cell at the cursor, or changes the one that was put last. With `extends` it is a range.
point_at :: proc "contextless" (at: formulas.Cell, extends: bool) {
	t := &g_type
	to := formulas.Cell{clamp(at.column, 0, formulas.COLUMNS_MOST - 1), clamp(at.row, 0, formulas.ROWS_MOST - 1)}
	if !t.points {
		t.points, t.first, t.end = true, t.at, t.at
	}
	t.to = to
	if !extends {
		t.from = to
	}
	buffer: [formulas.REFERENCE_BYTES]u8
	name := formulas.range_write(&buffer, formulas.range_make(t.from, t.to))
	type_cut(t.first, t.end)
	if is_away() {
		prefix: [sheet.PREFIX_BYTES]u8
		type_put(formulas.prefix_write(prefix[:], sheet.tab_name(g_sheet.tab)))
		g_cursor, g_anchor, g_whole = t.to, t.to, .None // which follows, as the cell that is typed is not here
	}
	type_put(name)
	t.end = t.at
	g_follows = true
}

// The $ of the name at the cursor: B2, $B$2, B$2, $B2 and around
@(private="file")
fixed_step :: proc "contextless" () {
	t := &g_type
	if !is_formula() {
		return
	}
	place := 0
	text := type_text()[1:]
	for {
		r, start := formulas.reference_next(text, &place) or_break
		if r.is_broken || t.at < start + 1 || t.at > place + 1 {
			continue
		}
		next :: proc "contextless" (fixed: [2]bool) -> [2]bool {
			switch fixed {
			case {false, false}: return {true, true}
			case {true, true}:   return {false, true}
			case {false, true}:  return {true, false}
			}
			return {false, false}
		}
		if r.is_columns {
			r.first_fixed[0] = !r.first_fixed[0]
			r.last_fixed[0] = r.first_fixed[0]
		} else {
			r.first_fixed = next(r.first_fixed)
			r.last_fixed = r.first_fixed
		}
		buffer: [formulas.REFERENCE_BYTES]u8
		name := formulas.reference_write(&buffer, r)
		type_cut(start + r.prefix + 1, place + 1)
		type_put(name)
		return
	}
}

// -- Help while typing --

// The function whose name begins with what is typed, and how much of it that is
name_offered :: proc "contextless" () -> (name: string, count: int) {
	t := &g_type
	if !is_formula() || t.at < t.count && is_word_byte(t.bytes[t.at]) {
		return
	}
	first := t.at
	for first > 1 && is_word_byte(t.bytes[first - 1]) {
		first -= 1
	}
	typed := string(t.bytes[first:t.at])
	if len(typed) < 2 || typed[0] < 'A' {
		return
	}
	for i := 0; ; i += 1 {
		known, _ := formulas.function_name(i) or_break
		if strings.starts_fold(known, typed) {
			return known, len(typed)
		}
	}
	return
}

// The function in whose parentheses the cursor is
function_around :: proc "contextless" () -> (name, about: string) {
	t := &g_type
	if !is_formula() {
		return
	}
	depth := 0
	for at := t.at - 1; at > 0; at -= 1 {
		switch t.bytes[at] {
		case ')': depth += 1
		case '(':
			if depth -= 1; depth >= 0 {
				continue
			}
			first := at
			for first > 1 && is_word_byte(t.bytes[first - 1]) {
				first -= 1
			}
			name = string(t.bytes[first:at])
			if about = formulas.function_about(name); about != "" {
				return
			}
			depth = 0
		}
	}
	return "", ""
}

// -- Choosing a format --

@(rodata)
g_formats := [?]struct {
	format: sheet.Format,
	name:   string,
	sample: string,
}{
	{{.Auto, 0}, "As typed", ""},
	{{.Number, 2}, "Number", "1234.50"},
	{{.Grouped, 2}, "With groups", "1,234.50"},
	{{.Percent, 1}, "Percent", "12.5%"},
	{{.Dollar, 2}, "Dollar", "$1,234.50"},
	{{.Euro, 2}, "Euro", "€1,234.50"},
	{{.Pound, 2}, "Pound", "£1,234.50"},
	{{.Scientific, 2}, "Scientific", "1.23e3"},
	{{.Date, 0}, "Date", "2026-12-24"},
	{{.Date_Long, 0}, "Date with month", "24 Dec 2026"},
	{{.Time, 0}, "Time", "18:30"},
	{{.Moment, 0}, "Date and time", "2026-12-24 18:30"},
}

g_format_list: ui.List

format_begin :: proc "contextless" () {
	g_mode = .Format
	g_format_list = {count = len(g_formats)}
	now := format_now()
	for f, i in g_formats {
		if f.format.style == now.style {
			g_format_list.picked = i
		}
	}
}

format_key :: proc "contextless" (key: keys.Key) {
	if ui.list_key(&g_format_list, key) {
		return
	}
	switch key {
	case '\n':        format_pick()
	case keys.ESCAPE, 'q': g_mode = .Grid
	}
}

format_pick :: proc "contextless" () {
	g_mode = .Grid
	format := g_formats[g_format_list.picked].format
	if now := format_now(); now.style == format.style {
		format.places = now.places
	}
	format_do(format)
}
