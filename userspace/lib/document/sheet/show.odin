#+vet !unused-procedures
package lib_sheet

import "lib:document/formulas"
import "lib:fmt"
import "lib:math"
import "lib:strings"

// What a cell looks like, and finding one by that.

Style :: enum u8 {
	Auto, // as it was typed, or as the result of a formula suggests
	Number,
	Grouped, // 1,234.50
	Percent,
	Dollar,
	Euro,
	Pound,
	Scientific,
	Date, // 2026-12-24
	Date_Long, // 24 Dec 2026
	Time,
	Moment, // a date and a time
	Text, // as it was typed
}

Format :: struct {
	style:  Style,
	places: u8, // decimals, for those with a number
}

// As in files and for the user
@(rodata)
STYLE_NAMES := [Style]string {
	.Auto = "auto", .Number = "number", .Grouped = "grouped", .Percent = "percent", .Dollar = "dollar", .Euro = "euro", .Pound = "pound",
	.Scientific = "scientific", .Date = "date", .Date_Long = "date_long", .Time = "time", .Moment = "moment", .Text = "text",
}

@(rodata)
STYLES_WITH_PLACES := bit_set[Style]{.Number, .Grouped, .Percent, .Dollar, .Euro, .Pound, .Scientific}

@(private="file", rodata)
MONTHS := [12]string{"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}

SHOW_BYTES :: formulas.FORMAT_BYTES + 32

WAITING :: "…" // stands in cells whose result is still to come

// The text of a cell in a column of that many characters. A number that does not fit becomes a row of #, since one
// without its end would be another number; a text is as long as it is.
cell_show :: proc "contextless" (s: ^Sheet, c: ^Record, columns: int, hour_24: bool, buffer: ^[SHOW_BYTES]u8) -> string {
	if c == nil {
		return ""
	}
	if is_waiting(s, c) {
		return WAITING
	}
	switch c.kind {
	case .Blank, .Range: return ""
	case .Text:          return text_of(s, c.result)
	case .Boolean:       return "TRUE" if c.number != 0 else "FALSE"
	case .Error:         return formulas.error_code(c.error)
	case .Number:
	}
	style := c.format.style
	if !c.is_formula && (style == .Auto || style == .Text) {
		if text := formulas.trim(text_of(s, c.source)); len(text) <= columns {
			return text
		}
	}
	text: string
	if style == .Auto || style == .Text {
		switch c.look {
		case .None:
			text = formulas.number_fit((^[formulas.FORMAT_BYTES]u8)(buffer), c.number, columns)
			comma_apply(s, text)
			return text if text != "" else hashes(buffer, columns)
		case .Date:   style = .Date
		case .Time:   style = .Time
		case .Moment: style = .Moment
		}
	}
	text = number_show(s.comma, c.number, {style, c.format.places}, hour_24, buffer)
	return text if fmt_columns(text) <= columns else hashes(buffer, columns)
}

@(private="file")
fmt_columns :: proc "contextless" (text: string) -> (count: int) {
	for i in 0 ..< len(text) {
		count += 1 if text[i] & 0xC0 != 0x80 else 0
	}
	return
}

@(private="file")
hashes :: proc "contextless" (buffer: ^[SHOW_BYTES]u8, columns: int) -> string {
	count := min(columns, len(buffer))
	for &c in buffer[:count] {
		c = '#'
	}
	return string(buffer[:count])
}

// 1,234.5 becomes 1.234,5.
@(private)
comma_swap :: proc "contextless" (text: []u8) {
	for &c in text {
		c = ',' if c == '.' else '.' if c == ',' else c
	}
}

@(private="file")
comma_apply :: proc "contextless" (s: ^Sheet, text: string) {
	if s.comma {
		comma_swap(transmute([]u8)text)
	}
}

// `comma`: 1.234,5 in place of 1,234.5
number_show :: proc "contextless" (comma: bool, number: f64, format: Format, hour_24: bool, buffer: ^[SHOW_BYTES]u8) -> string {
	inner: [formulas.FORMAT_BYTES]u8
	places := int(format.places)
	front, back := "", ""
	text: string
	switch format.style {
	case .Auto, .Text: text = formulas.number_format(&inner, number)
	case .Number:      text = formulas.number_fixed(&inner, number, places)
	case .Grouped, .Dollar, .Euro, .Pound:
		text = formulas.number_fixed(&inner, number, places, grouped = true)
		front = "$" if format.style == .Dollar else "€" if format.style == .Euro else "£" if format.style == .Pound else ""
	case .Percent:
		text, back = formulas.number_fixed(&inner, number * 100, places), "%" if abs(number) <= max(f64) / 100 else ""
	case .Scientific: text = formulas.exponent_format(&inner, number, places + 1, fixed = true)
	case .Date:       return formulas.date_text(buffer[:], number)
	case .Date_Long:
		date, ok := formulas.number_date(int(clamp(math.floor(number), formulas.DATE_LEAST - 1, formulas.DATE_MOST + 1)))
		if !ok {
			return formulas.error_code(.Not_Date)
		}
		return fmt.bprintf(buffer[:], "%i %s %i", date[2], MONTHS[date[1] - 1], date[0])
	case .Time: return formulas.time_text(buffer[:], number, hour_24)
	case .Moment:
		day := math.floor(number)
		seconds := math.round((number - day) * 86400)
		if seconds == 86400 {
			day, seconds = day + 1, 0
		}
		count := len(formulas.date_text(buffer[:], day))
		if count != 10 {
			return formulas.error_code(.Not_Date)
		}
		buffer[count] = ' '
		return string(buffer[:count + 1 + len(formulas.time_text(buffer[count + 1:], seconds / 86400, hour_24))])
	}
	if comma {
		comma_swap(transmute([]u8)text)
	}
	count := 0
	if text != "" && text[0] == '-' {
		count = copy(buffer[:], "-")
		text = text[1:]
	}
	count += copy(buffer[count:], front)
	count += copy(buffer[count:], text)
	count += copy(buffer[count:], back)
	return string(buffer[:count])
}

// What a cell is outside of this sheet, such as in a CSV: a constant as it was typed, and a result with all digits.
cell_plain :: proc "contextless" (s: ^Sheet, c: ^Record, buffer: ^[SHOW_BYTES]u8) -> string {
	if c == nil {
		return ""
	}
	if !c.is_formula {
		return text_of(s, c.result) if c.kind == .Text else text_of(s, c.source)
	}
	text := formulas.value_text((^[formulas.FORMAT_BYTES]u8)(buffer), value_of(s, c))
	if c.kind == .Number && c.look == .None {
		comma_apply(s, text)
	}
	return text
}

// The next cell from there that has the text in what was typed or in what it shows, whatever the case, row by row and
// around the end. False if there is none; the cell itself comes last.
find_next :: proc "contextless" (s: ^Sheet, text: string, from: formulas.Cell, back: bool) -> (at: formulas.Cell, ok: bool) {
	if text == "" || s.filled == 0 {
		return
	}
	sorted := cells_sorted(s, by_column = false)
	next := 0 // how many are before the first one to look at
	for index in sorted {
		c := &s.cells.items[index]
		if c.row > from.row || c.row == from.row && (c.column > from.column || back && c.column == from.column) {
			break
		}
		next += 1
	}
	for i in 0 ..< len(sorted) {
		place := next - 1 - i if back else next + i
		if place < 0 {
			place += len(sorted)
		} else if place >= len(sorted) {
			place -= len(sorted)
		}
		c := &s.cells.items[sorted[place]]
		if c.source.count == 0 {
			continue
		}
		buffer: [SHOW_BYTES]u8
		if strings.find_fold(text_of(s, c.source), text) >= 0 || strings.find_fold(cell_show(s, c, WIDTH_MOST, true, &buffer), text) >= 0 {
			return c.at, true
		}
	}
	return
}

// The sum, the average and how many numbers there are in a range, and how many cells are filled
Summary :: struct {
	sum, average:   f64,
	numbers, filled: int,
	look:            formulas.Look, // of the average, if all have the same
	error:          formulas.Error,
}

range_summary :: proc "contextless" (s: ^Sheet, range: formulas.Range) -> (r: Summary) {
	lower, largest := f64(0), f64(0)
	mixed := false
	each: Each
	for c in cell_each(s, range, &each) {
		if c.source.count == 0 {
			continue
		}
		r.filled += 1
		if c.kind == .Error {
			r.error = c.error if r.error == .None else r.error
		}
		if c.kind != .Number {
			continue
		}
		r.numbers += 1
		sum := r.sum + c.number
		lower += (r.sum - sum) + c.number if abs(r.sum) >= abs(c.number) else (c.number - sum) + r.sum
		r.sum = sum
		largest = max(largest, abs(c.number))
		mixed |= r.numbers > 1 && c.look != r.look
		r.look = c.look
	}
	r.sum = formulas.noise_drop(r.sum + lower, largest)
	r.average = r.sum / f64(max(r.numbers, 1))
	if mixed {
		r.look = .None
	}
	return
}

first_line :: proc "contextless" (text: string) -> string {
	for i in 0 ..< len(text) {
		if text[i] == '\n' || text[i] == '\r' {
			return text[:i]
		}
	}
	return text
}

// Whether the first row of a range has names above numbers or dates
has_names :: proc "contextless" (s: ^Sheet, r: formulas.Range) -> bool {
	if r.last.row == r.first.row {
		return false
	}
	names, values := false, false
	for column in r.first.column ..= min(r.last.column, i32(s.column_end)) {
		c := cell_find(s, {column, r.first.row})
		if c != nil && c.source.count > 0 {
			if c.kind != .Text {
				return false
			}
			names = true
		}
		below := cell_find(s, {column, r.first.row + 1})
		values |= below != nil && (below.kind == .Number || below.is_formula)
	}
	return names && values
}
