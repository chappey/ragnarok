#+vet !unused-procedures
package lib_sheet

import "lib:document/formulas"
import "lib:fmt"
import "lib:strconv"

/*
The file of a sheet with all that it has. A line for each thing, in an order that only depends on the sheet, so that two
of them can be compared line by line:

	sheet 1
	decimal comma
	freeze 0 1
	chart bars A1:B12
	width A 24
	format B2:B14 dollar 2
	A1 Rent
	B1 1200
	B2 =B1*1.05

Behind the name of a cell comes what was typed into it, with \n for a line break, \r, and \\ for a \.

One with several sheets, or a name for its only one, begins with another number, so that a program that knows of none does not
read it, and could not save it without them. `show` has the one that was open; all lines from `tab` on are of that sheet:

	sheet 2
	decimal comma
	show Costs
	tab Rooms
	A1 Rent
	tab Costs
	B2 =SUM(Rooms!B1:B9)
*/

FILE_HEAD   :: "sheet 1"
FILE_HEAD_2 :: "sheet 2"

FORMATTED_MOST :: 4 * CELLS_MOST // our choice: cells that all lines with formats have together

// Which of both a file is, or 0. A higher number, of a later version, is below 0.
file_version :: proc "contextless" (data: []u8) -> int {
	WORD :: "sheet "
	head := len(FILE_HEAD)
	if len(data) < head || string(data[:len(WORD)]) != WORD || len(data) > head && data[head] != '\n' && data[head] != '\r' {
		return 0
	}
	switch data[head - 1] {
	case '1', '2':     return int(data[head - 1] - '0')
	case '3' ..= '9': return -1
	}
	return 0
}

is_sheet :: proc "contextless" (data: []u8) -> bool {
	return file_version(data) != 0
}

file_write :: proc "contextless" (s: ^Sheet, o: ^Output) -> bool {
	output_put(o, FILE_HEAD + "\n" if is_only(s) else FILE_HEAD_2 + "\n")
	if s.comma {
		output_put(o, "decimal comma\n")
	}
	if is_only(s) {
		tab_write(s, o)
		return output_flush(o)
	}
	output_put(o, "show ")
	output_put(o, tab_name(s.tab))
	output_put(o, "\n")
	open := s.tab
	defer s.tab = open
	for index in s.list.order[:s.list.count] {
		s.tab = &s.tabs[index]
		output_put(o, "tab ")
		output_put(o, tab_name(s.tab))
		output_put(o, "\n")
		tab_write(s, o)
	}
	return output_flush(o)
}

@(private="file")
tab_write :: proc "contextless" (s: ^Sheet, o: ^Output) {
	line: [128]u8
	names: [2][formulas.REFERENCE_BYTES]u8
	if s.frozen != {} {
		output_put(o, fmt.bprintf(line[:], "freeze %i %i\n", s.frozen.column, s.frozen.row))
	}
	if s.chart != .None {
		output_put(o, fmt.bprintf(line[:], "chart %s %s\n", "bars" if s.chart == .Bars else "lines", formulas.range_write(&names[0], s.chart_range)))
	}
	for width, column in s.widths {
		if width > 0 {
			count := formulas.column_write(names[0][:], i32(column))
			output_put(o, fmt.bprintf(line[:], "width %s %i\n", string(names[0][:count]), width))
		}
	}
	formats_write(s, o)
	for index in cells_sorted(s, by_column = false) {
		c := &s.cells.items[index]
		if c.source.count == 0 {
			continue
		}
		count := formulas.cell_write(names[0][:], c.at)
		names[0][count] = ' '
		output_put(o, string(names[0][:count + 1]))
		text, first := text_of(s, c.source), 0
		for i in 0 ..< len(text) {
			if escape := "\\n" if text[i] == '\n' else "\\r" if text[i] == '\r' else "\\\\" if text[i] == '\\' else ""; escape != "" {
				output_put(o, text[first:i])
				output_put(o, escape)
				first = i + 1
			}
		}
		output_put(o, text[first:])
		output_put(o, "\n")
	}
}

// Column by column, and cells below each other with the same format together
@(private="file")
formats_write :: proc "contextless" (s: ^Sheet, o: ^Output) {
	open: Format
	range: formulas.Range
	for index in cells_sorted(s, by_column = true) {
		c := &s.cells.items[index]
		if c.format == {} { // a blank cell can have one, too
			continue
		}
		if c.format == open && c.at == {range.last.column, range.last.row + 1} {
			range.last = c.at
			continue
		}
		format_write(o, range, open)
		range, open = {c.at, c.at}, c.format
	}
	format_write(o, range, open)
}

@(private="file")
format_write :: proc "contextless" (o: ^Output, range: formulas.Range, format: Format) {
	if format == {} {
		return
	}
	line: [128]u8
	name: [formulas.REFERENCE_BYTES]u8
	where_to := formulas.range_write(&name, range)
	if format.style in STYLES_WITH_PLACES {
		output_put(o, fmt.bprintf(line[:], "format %s %s %i\n", where_to, STYLE_NAMES[format.style], format.places))
	} else {
		output_put(o, fmt.bprintf(line[:], "format %s %s\n", where_to, STYLE_NAMES[format.style]))
	}
}

@(private="file")
Reader :: struct {
	version:   int,
	formatted: int, // cells that got a format
	is_begun:  bool, // there was a `tab`
	show:      string,
}

file_read :: proc "contextless" (s: ^Sheet, data: []u8) -> (error: Read_Error, line: int) {
	clear(s)
	f := Reader{version = file_version(data)}
	if f.version <= 0 {
		return .Not_Sheet, 1
	}
	defer if error != .None {
		clear_failed(s)
	}
	graph_stale(s) // it is made once all are there
	text := string(data)
	for at := 0; at < len(text); {
		first := at
		for at < len(text) && text[at] != '\n' {
			if text[at] == 0 {
				return .Not_Text, line + 1
			}
			at += 1
		}
		end := at
		at += 1
		line += 1
		if end > first && text[end - 1] == '\r' {
			end -= 1
		}
		if line == 1 || end == first {
			continue
		}
		line_error := line_read(s, text[first:end], &f)
		if line_error != .None {
			return line_error, line
		}
	}
	if f.version == 2 {
		if !f.is_begun {
			return .Bad_Line, line
		}
		// One that is not there is no reason to refuse all others
		if s.tab = tab_find(s, f.show); s.tab == nil {
			s.tab = tab_at(s, 0)
		}
	}
	if !graph_make(s) {
		return .No_Room, line
	}
	compute_all(s)
	history_clear(s)
	return .None, 0
}

@(private="file")
word_next :: proc "contextless" (rest: ^string) -> string {
	end := 0
	for end < len(rest) && rest[end] != ' ' {
		end += 1
	}
	word := rest[:end]
	rest^ = rest[min(end + 1, len(rest)):]
	return word
}

@(private="file")
line_read :: proc "contextless" (s: ^Sheet, line: string, f: ^Reader) -> Read_Error {
	rest := line
	first := word_next(&rest)
	if first == "" {
		return .Bad_Line
	}
	if f.version == 2 {
		switch first {
		case "tab":
			if s.fault = name_check(s, rest, s.tab if !f.is_begun else nil); s.fault != .None {
				return .Name
			}
			if f.is_begun {
				if s.list.count == TABS_MOST {
					return .Tabs
				}
				s.tab = &s.tabs[s.list.count]
				s.list.order[s.list.count] = s.tab.index
				s.list.count += 1
			}
			f.is_begun = true
			s.name_count = copy(s.name_bytes[:], rest)
			return .None
		case "show":
			if f.is_begun || f.show != "" {
				return .Bad_Line
			}
			f.show = rest
			return .None
		case "decimal":
			if f.is_begun {
				return .Bad_Line
			}
		case:
			if !f.is_begun {
				return .Bad_Line
			}
		}
	}
	if first[0] >= 'A' && first[0] <= 'Z' {
		r, ok := formulas.reference_read(first)
		if !ok || r.is_range || r.is_broken || r.prefix > 0 || r.count != len(first) || rest == "" {
			return .Bad_Line
		}
		count := 0
		for i := 0; i < len(rest); i += 1 {
			c := rest[i]
			if c == '\\' {
				if i += 1; i == len(rest) {
					return .Bad_Line
				}
				switch rest[i] {
				case 'n':  c = '\n'
				case 'r':  c = '\r'
				case '\\':
				case: return .Bad_Line
				}
			}
			if count < len(s.made) {
				s.made[count] = c
				count += 1
			}
		}
		return .None if cell_put(s, r.first, string(s.made[:count]), format_of(s, r.first)) else .No_Room
	}
	word := word_next(&rest)
	switch first {
	case "decimal":
		s.comma = word == "comma"
		return .None if s.comma && s.filled == 0 else .Bad_Line
	case "freeze":
		column, column_ok := strconv.parse_u64(word)
		row, row_ok := strconv.parse_u64(word_next(&rest))
		if !column_ok || !row_ok || column >= formulas.COLUMNS_MOST || row >= formulas.ROWS_MOST || rest != "" {
			return .Bad_Line
		}
		s.frozen = {i32(column), i32(row)}
		return .None
	case "width":
		column := -1 if len(word) == 0 || len(word) > 2 else 0
		for i in 0 ..< len(word) {
			if word[i] < 'A' || word[i] > 'Z' {
				return .Bad_Line
			}
			column = (column + (1 if i > 0 else 0)) * 26 + int(word[i] - 'A')
		}
		width, ok := strconv.parse_u64(rest)
		if column < 0 || !ok || width < 1 || width > WIDTH_MOST {
			return .Bad_Line
		}
		s.widths[column] = u8(width)
		return .None
	case "chart":
		r, ok := formulas.reference_read(rest)
		if !ok || r.is_broken || r.prefix > 0 || r.count != len(rest) || word != "bars" && word != "lines" {
			return .Bad_Line
		}
		s.chart = .Bars if word == "bars" else .Lines
		s.chart_range = formulas.range_make(r.first, r.last)
		return .None
	case "format":
		r, ok := formulas.reference_read(word)
		style := word_next(&rest)
		if !ok || r.is_broken || r.prefix > 0 || r.is_columns || r.count != len(word) {
			return .Bad_Line
		}
		format: Format
		for name, known in STYLE_NAMES {
			if name == style {
				format.style = known
			}
		}
		if format.style == .Auto {
			return .Bad_Line
		}
		if format.style in STYLES_WITH_PLACES {
			places, places_ok := strconv.parse_u64(rest)
			if !places_ok || places > formulas.PLACES_MOST {
				return .Bad_Line
			}
			format.places = u8(places)
		} else if rest != "" {
			return .Bad_Line
		}
		range := formulas.range_make(r.first, r.last)
		columns, rows := formulas.range_size(range)
		if f.formatted += columns * rows; f.formatted > FORMATTED_MOST {
			return .Formats
		}
		for row in range.first.row ..= range.last.row {
			for column in range.first.column ..= range.last.column {
				if !cell_put(s, {column, row}, source_of(s, {column, row}), format) {
					return .No_Room
				}
			}
		}
		return .None
	}
	return .Bad_Line
}
