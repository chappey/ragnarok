#+vet !unused-procedures
package lib_sheet

import "lib:document/formulas"
import "lib:encoding/xml"
import "lib:fmt"

/*
CSV as https://www.rfc-editor.org/rfc/rfc4180.html#section-2 has it, and as it is found: with semicolons or tabs instead
of commas, and lines that end without a CR. Each cell keeps the text that it has in the file. One that begins with = is a
text here, since a file from somewhere else must not compute anything.
*/

Read_Error :: enum u8 {
	None,
	Not_Text, // zeroes, as in pictures and in UTF-16
	Quote_Open, // a " that never ends
	Quote_Text, // something between a closing " and the next cell
	Columns, // more than COLUMNS_MOST
	Rows,
	No_Room, // `refusal` says of what
	Not_Sheet, // it does not begin as file.odin wants it
	Bad_Line, // nobody knows what it means
	Formats, // they go over the same cells again and again
	Name, // of a sheet, and `fault` says what is wrong with it
	Tabs, // more than TABS_MOST
}

// How a file was written, and how it is written again
Csv :: struct {
	separator: u8,
	crlf:      bool,
	is_latin:  bool, // it was no UTF-8, and was taken for Windows-1252
}

csv_read :: proc "contextless" (s: ^Sheet, data: []u8, separator: u8 = 0) -> (how: Csv, error: Read_Error, line: int) {
	clear(s)
	defer if error != .None {
		clear_failed(s)
	}
	data := data
	if len(data) >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF {
		data = data[3:]
	}
	line = 1
	for i := 0; i < len(data); {
		if data[i] == 0 {
			return how, .Not_Text, line
		}
		line += 1 if data[i] == '\n' else 0
		if data[i] < 0x80 {
			i += 1
			continue
		}
		_, count := fmt.utf8_read(data[i:])
		how.is_latin |= count == 0
		i += max(count, 1)
	}
	how.separator = separator if separator != 0 else separator_find(data)
	s.comma = how.separator == ';' && decimals_find(data)
	text := string(data)
	at := formulas.Cell{}
	line = 1
	graph_stale(s) // nothing reads anything here
	for i := 0; i < len(text); {
		count := 0
		put :: proc "contextless" (s: ^Sheet, count: ^int, c: u8) {
			if count^ < CELL_TEXT_MOST + 1 {
				s.made[count^] = c
				count^ += 1
			}
		}
		take :: proc "contextless" (s: ^Sheet, count: ^int, text: string, i: ^int, is_latin: bool) {
			if text[i^] < 0x80 || !is_latin {
				put(s, count, text[i^])
				i^ += 1
				return
			}
			bytes, size := fmt.utf8_put(xml.char_next(text, i))
			for b in bytes[:size] {
				put(s, count, b)
			}
		}
		if text[i] == '"' {
			first := line
			i += 1
			for {
				if i == len(text) {
					return how, .Quote_Open, first
				}
				if text[i] == '"' {
					if i + 1 == len(text) || text[i + 1] != '"' {
						break
					}
					i += 1
				} else if text[i] == '\n' {
					line += 1
				} else if text[i] == '\r' && i + 1 < len(text) && text[i + 1] == '\n' { // one line break is one character
					i += 1
					continue
				}
				take(s, &count, text, &i, how.is_latin)
			}
			i += 1
			if i < len(text) && text[i] != how.separator && text[i] != '\n' && !(text[i] == '\r' && (i + 1 == len(text) || text[i + 1] == '\n')) {
				return how, .Quote_Text, line
			}
		} else {
			for i < len(text) && text[i] != how.separator && text[i] != '\n' {
				if text[i] == '\r' && (i + 1 == len(text) || text[i + 1] == '\n') {
					break
				}
				take(s, &count, text, &i, how.is_latin)
			}
		}
		if count > 0 {
			if at.column >= formulas.COLUMNS_MOST || at.row >= formulas.ROWS_MOST {
				return how, .Columns if at.column >= formulas.COLUMNS_MOST else .Rows, line
			}
			source := string(s.made[:count])
			if source[0] == '=' || source[0] == '\'' {
				if count <= CELL_TEXT_MOST {
					copy(s.made[1:], s.made[:count])
				}
				s.made[0] = '\''
				source = string(s.made[:min(count + 1, len(s.made))])
			}
			if !cell_put(s, at, source, {}) {
				return how, .No_Room, line
			}
		}
		if i < len(text) && text[i] == how.separator {
			i += 1
			at.column += 1
			continue
		}
		if i < len(text) && text[i] == '\r' {
			i += 1
			how.crlf = true
		}
		if i < len(text) {
			i += 1
			line += 1
			at = {0, at.row + 1}
		}
	}
	graph_make(s)
	compute_all(s)
	history_clear(s)
	return how, .None, 0
}

// The one that is as often in each of the first lines, and more often than the others. A comma if there is none.
@(private="file")
separator_find :: proc "contextless" (data: []u8) -> u8 {
	best, score := u8(','), 0
	for separator in ([3]u8{',', ';', '\t'}) {
		lines, count, first, same := 0, 0, 0, 0
		quoted := false
		for c, i in data {
			if c == '"' {
				quoted = !quoted
			}
			count += 1 if c == separator && !quoted else 0
			if c == '\n' && !quoted || i == len(data) - 1 {
				if lines == 0 {
					first = count
				}
				same += 1 if count == first && count > 0 else 0
				count = 0
				if lines += 1; lines == 20 { // our choice
					break
				}
			}
		}
		if here := same * 1000 + min(first, 999) if first > 0 else 0; here > score {
			best, score = separator, here
		}
	}
	return best
}

// Whether numbers in a file with semicolons have their decimals behind a comma: there is one with other than three digits
// there, and none like that with a point.
@(private="file")
decimals_find :: proc "contextless" (data: []u8) -> bool {
	commas := 0
	for i := 0; i < len(data); {
		first := i
		for i < len(data) && data[i] != ';' && data[i] != '\n' && data[i] != '\r' && data[i] != '"' {
			i += 1
		}
		cell := data[first:i]
		i += 1
		if len(cell) < 3 || len(cell) > 32 {
			continue
		}
		mark, marks, digits := -1, 0, 0
		for c, k in cell {
			switch c {
			case ',', '.':
				mark = k
				marks += 1
			case '0' ..= '9': digits += 1
			case '-', '+':
				marks += 100 if k > 0 else 0
			case: marks += 100
			}
		}
		if marks != 1 || digits == 0 || len(cell) - mark - 1 == 3 {
			continue
		}
		if cell[mark] == '.' {
			return false
		}
		commas += 1
	}
	return commas > 0
}

// -- Writing --

// Bytes on their way into a file. `flush` gets all that has come together, and is false if it could not write them.
Output :: struct {
	buffer:   []u8,
	count:    int,
	flush:    proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool,
	user_ptr: rawptr,
	failed:   bool,
}

output_put :: proc "contextless" (o: ^Output, text: string) {
	rest := text
	for len(rest) > 0 && !o.failed {
		count := copy(o.buffer[o.count:], rest)
		o.count += count
		rest = rest[count:]
		if o.count == len(o.buffer) {
			output_flush(o)
		}
	}
}

output_flush :: proc "contextless" (o: ^Output) -> bool {
	if o.count > 0 && !o.failed {
		o.failed = !o.flush(o.user_ptr, o.buffer[:o.count])
	}
	o.count = 0
	return !o.failed
}

// What a CSV cannot keep, but for how wide columns are. It has only the open sheet.
Loss :: struct {
	sheets:   int, // others with something in them
	formulas: int,
	formats:  bool,
	chart:    bool,
}

csv_loss :: proc "contextless" (s: ^Sheet) -> (loss: Loss) {
	loss.formulas = s.formula_count
	for &c in s.cells.items[:s.cells.count] {
		loss.formats |= c.row >= 0 && c.tab == s.tab.index && c.format != {}
	}
	for index in s.list.order[:s.list.count] {
		loss.sheets += 1 if index != s.tab.index && s.tabs[index].filled > 0 else 0
	}
	loss.chart = s.chart != .None
	return
}

// All rows up to the last one that is not blank, each with the same number of cells. Results that are still to come would
// be missing, so whoever asks waits for them.
csv_write :: proc "contextless" (s: ^Sheet, how: Csv, o: ^Output) -> bool {
	separator := how.separator if how.separator != 0 else ','
	between: [64]u8
	for &c in between {
		c = separator
	}
	at := formulas.Cell{}
	go_to :: proc "contextless" (s: ^Sheet, o: ^Output, at: ^formulas.Cell, column, row: int, between: string, crlf: bool) {
		for {
			end := column if int(at.row) == row else s.column_end - 1
			for left := end - int(at.column); left > 0; left -= len(between) {
				output_put(o, between[:min(left, len(between))])
			}
			at.column = i32(end)
			if int(at.row) == row || o.failed {
				return
			}
			if s.column_end == 1 && s.rows.items[at.row] == 0 {
				output_put(o, "\"\"") // or it would be no cell
			}
			output_put(o, "\r\n" if crlf else "\n")
			at^ = {0, at.row + 1}
		}
	}
	for index in cells_sorted(s, by_column = false) {
		c := &s.cells.items[index]
		if c.source.count == 0 {
			continue
		}
		go_to(s, o, &at, int(c.column), int(c.row), string(between[:]), how.crlf)
		buffer: [SHOW_BYTES]u8
		text := cell_plain(s, c, &buffer)
		cell_put_out(o, text, separator, text == "" && s.column_end == 1)
	}
	if s.row_end > 0 {
		go_to(s, o, &at, s.column_end - 1, s.row_end - 1, string(between[:]), how.crlf)
		output_put(o, "\r\n" if how.crlf else "\n")
	}
	return output_flush(o)
}

// The least that a CSV of this takes. Two cells far apart can have a hundred megabytes of separators between them.
csv_size :: proc "contextless" (s: ^Sheet) -> (bytes: int) {
	bytes = s.row_end * s.column_end
	for &c in s.cells.items[:s.cells.count] {
		bytes += int(c.result.count if c.is_formula else c.source.count) if c.row >= 0 && c.tab == s.tab.index else 0
	}
	return
}

@(private="file")
cell_put_out :: proc "contextless" (o: ^Output, text: string, separator: u8, needs_quotes: bool) {
	needs_quotes := needs_quotes
	for i in 0 ..< len(text) {
		needs_quotes |= text[i] == '"' || text[i] == separator || text[i] == '\n' || text[i] == '\r'
	}
	if !needs_quotes {
		output_put(o, text)
		return
	}
	output_put(o, "\"")
	first := 0
	for i in 0 ..< len(text) {
		if text[i] == '"' {
			output_put(o, text[first:i + 1])
			first = i // so that it comes twice
		}
	}
	output_put(o, text[first:])
	output_put(o, "\"")
}

// The cells of a range between separators, and rows between line breaks, without one at the end.
range_write :: proc "contextless" (s: ^Sheet, range: formulas.Range, separator: u8, quotes: bool, o: ^Output, shown := false) {
	between := [1]u8{separator}
	last_row := min(range.last.row, max(i32(s.row_end) - 1, range.first.row))
	last_column := min(range.last.column, max(i32(s.column_end) - 1, range.first.column))
	for row in range.first.row ..= last_row {
		if o.failed {
			return
		}
		if row > range.first.row {
			output_put(o, "\n")
		}
		for column in range.first.column ..= last_column {
			if column > range.first.column {
				output_put(o, string(between[:]))
			}
			buffer: [SHOW_BYTES]u8
			c := cell_find(s, {column, row})
			text := cell_show(s, c, WIDTH_MOST, true, &buffer) if shown else cell_plain(s, c, &buffer)
			cell_put_out(o, text, separator, text == "" && range.first.column == last_column && quotes) // or it would be no cell
		}
	}
}

read_error_text :: proc "contextless" (error: Read_Error, refusal: Refusal, fault := Name_Fault.None) -> string {
	switch error {
	case .None:       return ""
	case .Not_Text:   return "This is not a text in UTF-8"
	case .Quote_Open: return "A quote begins here and never ends"
	case .Quote_Text: return "There is something between a quote and the next cell"
	case .Columns:    return "A sheet has at most 702 columns"
	case .Rows:       return "A sheet has at most 262,144 rows"
	case .No_Room:    return refusal_text(refusal)
	case .Not_Sheet:  return "This is not a sheet, or one of a later version"
	case .Bad_Line:   return "This line means nothing in a sheet"
	case .Formats:    return "The formats of this sheet are for too many cells"
	case .Name:       return name_fault_text(fault)
	case .Tabs:       return refusal_text(.Tabs)
	}
	return ""
}

// -- Pasting --

// Puts cells between tabs and line breaks into the sheet, as another program copied them. Within a step.
tsv_paste :: proc "contextless" (s: ^Sheet, text: string, to: formulas.Cell) -> (range: formulas.Range, ok: bool) {
	range = {to, to}
	at := to
	is_table := false
	for i in 0 ..< len(text) {
		is_table |= text[i] == '\t'
	}
	for i := 0; i < len(text); {
		count := 0
		quoted := is_table && text[i] == '"'
		first := i
		if quoted { // only if it ends as a cell does, or else it is just a "
			i += 1
			for i < len(text) && (text[i] != '"' || i + 1 < len(text) && text[i + 1] == '"') {
				i += 2 if text[i] == '"' else 1
			}
			i += 1
			quoted = i <= len(text) && (i == len(text) || text[i] == '\t' || text[i] == '\n' || text[i] == '\r')
			if quoted {
				for k := first + 1; k < i - 1; k += 1 {
					if count < len(s.made) {
						s.made[count] = text[k]
						count += 1
					}
					k += 1 if text[k] == '"' else 0
				}
			} else {
				i = first
			}
		}
		if !quoted {
			for i < len(text) && text[i] != '\t' && text[i] != '\n' && text[i] != '\r' {
				if count < len(s.made) {
					s.made[count] = text[i]
					count += 1
				}
				i += 1
			}
		}
		source_set(s, at, string(s.made[:count])) or_return
		range.last = {max(range.last.column, at.column), max(range.last.row, at.row)}
		if i < len(text) && text[i] == '\t' {
			i += 1
			at.column += 1
			if i == len(text) {
				source_set(s, at, "") or_return
				range.last.column = max(range.last.column, at.column)
			}
			continue
		}
		if i < len(text) && text[i] == '\r' {
			i += 1
		}
		if i < len(text) && text[i] == '\n' {
			i += 1
		}
		at = {to.column, at.row + 1}
	}
	return range, true
}
