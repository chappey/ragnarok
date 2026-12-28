package tools

import "lib:dsa"
import "lib:fmt"
import "lib:ipc"
import "lib:terminal/vt"
import "lib:text/pattern"

/*
Picks, sorts and shows the columns of a CSV file, which is held as a whole: its text, and lists of its cells and rows.
https://www.rfc-editor.org/rfc/rfc4180.html#section-2, but lines may also end without a CR. Services 7.14
*/

// Our choice, as all of these
CELLS_MOST        :: 4 << 20
ROWS_MOST         :: 1 << 20
COLUMNS_MOST      :: 256 // that are picked, or in a table
CELL_WIDTH_MOST   :: 100 // in a table

Cell :: struct {
	at, count: u32, // in the text, without quotes
}

Row :: struct {
	first, count: u32, // of its cells
}

g_csv: struct {
	text:    []u8,
	cells:   []Cell,
	rows:    []Row,
	widest:  int, // the most cells in a row
	header:  bool, // the first row has the names
	columns: [COLUMNS_MOST]int, // to show, from 0
	picked:  int, // how many of those; 0: all
	sort_by: int,
	back:    bool,
}

csv :: proc "contextless" () {
	c := &g_csv
	if !file_next() {
		return
	}
	csv_read(file_whole())
	if file_next() {
		fail("takes one file")
	}
	if len(c.rows) == 0 {
		return
	}
	_, c.header = long("header")
	if list, given := long("cols"); given {
		columns_read(list)
	}
	column, sorts := long("sort")
	if sorts { // before the filter, which takes the first row away unless a column was named
		c.back = len(column) > 1 && column[0] == '-'
		c.sort_by = column_find(column[1 if c.back else 0:])
	}
	if rule, given := long("filter"); given {
		rows_filter(rule)
	}
	if sorts {
		dsa.sort(c.rows[1 if c.header else 0:], row_before)
	}
	if _, table := long("table"); table {
		table_put()
		return
	}
	for row in c.rows {
		count := c.picked if c.picked > 0 else int(row.count)
		for i in 0 ..< count {
			text := cell(row, c.columns[i] if c.picked > 0 else i)
			put("," if i > 0 else "")
			cell_quoted(text, alone = count == 1)
		}
		put("\n")
	}
}

// Finds all cells, and takes the quotes off them where they lie. A line with nothing in it is no row.
csv_read :: proc "contextless" (text: []u8) {
	c := &g_csv
	cells, lines := 1, 1
	for byte in text {
		lines += 1 if byte == '\n' else 0
		cells += 1 if byte == ',' || byte == '\n' else 0
	}
	if cells > CELLS_MOST || lines > ROWS_MOST {
		fail(file_title(), " has more than 4 million cells or a million lines")
	}
	c.text = text
	c.cells = ([^]Cell)(ipc.memory_new(cells * size_of(Cell)))[:cells]
	c.rows = ([^]Row)(ipc.memory_new(lines * size_of(Row)))[:lines]
	cell_count, row_count := 0, 0
	line := u64(1)
	first := 0
	for at := 0; at < len(text); {
		if first == cell_count {
			if skipped := line_end(text, at); skipped > at {
				at = skipped
				line += 1
				continue
			}
		}
		start, end := at, at
		if text[at] == '"' {
			start, end, at = at + 1, at + 1, at + 1
			began := line
			for {
				if at == len(text) {
					line_fail(began, "a quote that nothing ends")
				}
				byte := text[at]
				at += 1
				if byte == '"' {
					if at == len(text) || text[at] != '"' {
						break
					}
					at += 1
				}
				line += 1 if byte == '\n' else 0
				text[end] = byte
				end += 1
			}
			if at < len(text) && text[at] != ',' && line_end(text, at) == at {
				line_fail(line, "text between the end of a quote and the next comma")
			}
		} else {
			for at < len(text) && text[at] != ',' && line_end(text, at) == at {
				at += 1
			}
			end = at
		}
		c.cells[cell_count] = {u32(start), u32(end - start)}
		cell_count += 1
		if at < len(text) && text[at] == ',' {
			at += 1
			if at < len(text) {
				continue
			}
			c.cells[cell_count] = {u32(at), 0} // the file ends behind a comma
			cell_count += 1
		}
		if at < len(text) {
			at = line_end(text, at)
			line += 1
		}
		c.rows[row_count] = {u32(first), u32(cell_count - first)}
		c.widest = max(c.widest, cell_count - first)
		row_count += 1
		first = cell_count
	}
	c.rows = c.rows[:row_count]
}

// Behind the end of a line that is at `at`, or `at` itself if there is none.
line_end :: proc "contextless" (text: []u8, at: int) -> int {
	if text[at] == '\n' {
		return at + 1
	}
	return at + 2 if text[at] == '\r' && at + 1 < len(text) && text[at + 1] == '\n' else at
}

line_fail :: proc "contextless" (line: u64, problem: string) -> ! {
	digits: [20]u8
	fail(file_title(), ", line ", fmt.format_u64(&digits, line), ": ", problem)
}

// A row that is too short has nothing in its other columns.
cell :: proc "contextless" (row: Row, column: int) -> []u8 {
	if column >= int(row.count) {
		return nil
	}
	at := g_csv.cells[int(row.first) + column]
	return g_csv.text[at.at:][:at.count]
}

// -- What was asked for --

// Numbers from 1, ranges of them, and names, which mean that the first row has those.
columns_read :: proc "contextless" (list: string) {
	c := &g_csv
	for at := 0; at < len(list); {
		end := byte_find(list, at, ',')
		word := list[at:end]
		at = end + 1
		range, is_range := range_read(word)
		if !is_range {
			range = column_find(word) + 1
		}
		if range[0] > c.widest || (range[1] > c.widest && range[1] != max(int)) {
			column_fail(word)
		}
		for column in range[0] ..= min(range[1], c.widest) {
			if c.picked == len(c.columns) {
				fail("more than 256 columns")
			}
			c.columns[c.picked] = column - 1
			c.picked += 1
		}
	}
	if c.picked == 0 {
		fail("--cols needs columns, such as 1,3 or name,age")
	}
}

column_find :: proc "contextless" (word: string) -> int {
	c := &g_csv
	if number, ok := number_read(word); ok {
		if number < 1 || number > c.widest {
			column_fail(word)
		}
		return number - 1
	}
	for any_case in ([2]bool{false, true}) {
		for i in 0 ..< int(c.rows[0].count) {
			name := string(cell(c.rows[0], i))
			if name == word || any_case && fmt.equal_fold(name, word) {
				c.header = true
				return i
			}
		}
	}
	column_fail(word)
}

column_fail :: proc "contextless" (word: string) -> ! {
	digits: [20]u8
	fail("no column ", word, ": there are ", fmt.format_u64(&digits, u64(g_csv.widest)), ", and the first line has their names, if any")
}

rows_filter :: proc "contextless" (rule: string) {
	@(static) p: pattern.Pattern
	c := &g_csv
	equals := byte_find(rule, 0, '=')
	if equals == len(rule) {
		fail("--filter needs a column and a pattern, such as 2=^a, not ", rule)
	}
	column := column_find(rule[:equals])
	pattern_read(&p, rule[equals + 1:])
	kept := 0
	for row, i in c.rows {
		wanted := i == 0 && c.header
		if !wanted {
			_, wanted = pattern.find(&p, &g_machine, cell(row, column))
		}
		if wanted {
			c.rows[kept] = row
			kept += 1
		}
	}
	c.rows = c.rows[:kept]
}

// Numbers by what they are worth, and all of them before texts, or the order would depend on what is compared first.
// Rows that are alike stay as they were, also backwards.
row_before :: proc "contextless" (a, b: ^Row) -> bool {
	c := &g_csv
	x, y := cell(a^, c.sort_by), cell(b^, c.sort_by)
	order := 0
	switch x_number, y_number := is_number(x), is_number(y); {
	case x_number && y_number: order = compare_numbers(x, y)
	case x_number != y_number: order = -1 if x_number else 1
	case:                      order = compare_bytes(x, y)
	}
	if order == 0 {
		return a.first < b.first
	}
	return (order > 0) == c.back
}

// Digits, with a sign or a fraction if need be, and blanks around that.
is_number :: proc "contextless" (text: []u8) -> bool {
	at := blanks_end(text, 0)
	if at < len(text) && text[at] == '-' {
		at += 1
	}
	end := digits_only(text, at)
	count := end - at
	if end < len(text) && text[end] == '.' {
		at = end + 1
		end = digits_only(text, at)
		count = min(count, 1) * (end - at)
	}
	return count > 0 && blanks_end(text, end) == len(text)
}

digits_only :: proc "contextless" (text: []u8, at: int) -> int {
	end := at
	for end < len(text) && text[end] >= '0' && text[end] <= '9' {
		end += 1
	}
	return end
}

// -- As CSV --

// In quotes only if it has to be. A row of one empty cell would else be an empty line, which is no row.
cell_quoted :: proc "contextless" (text: []u8, alone: bool) {
	needed := alone && len(text) == 0
	for byte in text {
		needed ||= byte == ',' || byte == '"' || byte == '\r' || byte == '\n'
	}
	if !needed {
		put(text)
		return
	}
	put("\"")
	for at := 0; at < len(text); {
		end := min(byte_find(string(text), at, '"') + 1, len(text))
		put(text[at:end])
		if text[end - 1] == '"' {
			put("\"")
		}
		at = end
	}
	put("\"")
}

// -- As a table --

table_put :: proc "contextless" () {
	@(static) widths: [COLUMNS_MOST]int
	@(static) numbers: [COLUMNS_MOST]bool // they stand at the right
	c := &g_csv
	if c.picked == 0 {
		if c.widest > len(c.columns) {
			fail("more than 256 columns. Pick some with --cols")
		}
		for i in 0 ..< c.widest {
			c.columns[i] = i
		}
		c.picked = c.widest
	}
	for column, i in c.columns[:c.picked] {
		widths[i] = 1
		texts, any := false, false
		for row, number in c.rows {
			text := cell(row, column)
			widths[i] = max(widths[i], cell_width(text))
			if len(text) > 0 && !(number == 0 && c.header) {
				texts ||= !is_number(text)
				any = true
			}
		}
		numbers[i] = any && !texts
	}
	border_put(widths[:c.picked], "┌", "┬", "┐\n")
	for row, number in c.rows {
		for column, i in c.columns[:c.picked] {
			put("│ ")
			cell_put(cell(row, column), widths[i], numbers[i])
			put(" ")
		}
		put("│\n")
		if number == 0 && c.header {
			border_put(widths[:c.picked], "├", "┼", "┤\n")
		}
	}
	border_put(widths[:c.picked], "└", "┴", "┘\n")
}

border_put :: proc "contextless" (widths: []int, left, middle, right: string) {
	for width, i in widths {
		put(left if i == 0 else middle)
		for _ in 0 ..< width + 2 {
			put("─")
		}
	}
	put(right)
}

// The next character as a table shows it, on one line and without anything that moves a cursor.
shown_next :: proc "contextless" (text: []u8, at: ^int) -> (shown: string, width: int, ok: bool) {
	if at^ >= len(text) {
		return
	}
	start := at^
	c, count := fmt.utf8_read(text[start:])
	at^ += max(count, 1)
	switch {
	case count == 0:                                     return "\uFFFD", 1, true
	case c == '\r' && at^ < len(text) && text[at^] == '\n': return "", 0, true
	case c == '\n':                                      return "¶", 1, true
	case c == '\t':                                      return " ", 1, true
	case c < ' ' || (c >= 0x7F && c < 0xA0):             return ".", 1, true
	}
	return string(text[start:at^]), vt.width_of(c), true
}

cell_width :: proc "contextless" (text: []u8) -> (width: int) {
	at := 0
	for _, wide in shown_next(text, &at) {
		width += wide
		if width > CELL_WIDTH_MOST {
			return CELL_WIDTH_MOST
		}
	}
	return
}

cell_put :: proc "contextless" (text: []u8, width: int, right: bool) {
	whole := 0
	at := 0
	for _, wide in shown_next(text, &at) {
		whole += wide
		if whole > CELL_WIDTH_MOST {
			break
		}
	}
	cut := whole > CELL_WIDTH_MOST
	if right && !cut {
		blanks_put(width - whole)
	}
	at = 0
	used := 0
	for shown, wide in shown_next(text, &at) {
		if cut && used + wide > width - 1 {
			put("…")
			used += 1
			break
		}
		put(shown)
		used += wide
	}
	if !right || cut {
		blanks_put(width - used)
	}
}

blanks_put :: proc "contextless" (count: int) {
	for _ in 0 ..< count {
		put(" ")
	}
}
