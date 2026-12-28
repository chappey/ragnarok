#+vet !unused-procedures
package lib_sheet

import "lib:document/formulas"
import "lib:document/office"
import "lib:math"
import "lib:strings"

/*
The sheets of a workbook of another program, or one of them, as lib:document/office takes it apart. What a formula means here is told
from what it means there, and one that uses what is not known here gives way to the result that the file has. Nothing is left
out without being counted, so that the user can be told. Afterwards kept_compare looks whether all others come to the same.
*/

DAYS_1904 :: 1462 // from the first day of one way to count to that of the other. ECMA-376-1, 18.17.4.1

// Why a formula could not stay one
Unknown :: enum u8 {
	None,
	Name, // of a function or a range
	Other_Sheet, // one that is not read
	Sheets, // several at once, as in Jan:Dec!B2
	Other_File,
	Array, // it fills several cells, or is a table of what-if values
	Power, // -2^2 is 4 there and -4 here
	Outside, // it reads cells that a sheet cannot have here
	Other,
}

Losses :: struct {
	unknown:       int, // formulas whose result is there instead
	unknown_text:  int, // the same without a result, so that the formula is there as a text
	first:         formulas.Cell, // of both
	first_tab:     u8, // where that is
	why:           Unknown, // for that one
	name:          [32]u8, // that is not known, if it is that
	name_count:    int,
	looks:         int, // cells whose numbers look different in a way that matters
	outside:       int, // cells behind the last row or column
	cut:           int, // texts
	differs:       int, // formulas that come to something else than in the file. Set by kept_compare
	differs_first: formulas.Cell,
	differs_tab:   u8,
	renamed:       int, // sheets whose name cannot be one
	renamed_first: int, // of those in the workbook
	hidden:        int, // sheets that can be seen here
	blank:         int, // cells with a format and nothing else, for which there was no room
}

@(private)
Kept :: struct {
	at:     formulas.Cell,
	number: f64, // of a text, what text_mark makes of it
	kind:   formulas.Kind,
	tab:    u8,
}

GROUPS_MOST :: 1 << 16 // our choice: formulas that several cells share. Of any more only the results are read

Import :: struct {
	using book: office.Workbook,
	looks:      [office.STYLES_MOST]Format,
	near:       [office.STYLES_MOST]bool, // the format is not quite the one of the file
	masters:    []formulas.Cell, // where the formula of each group is, with a row of -1 for none
	results:    Room(Kept), // those in the file
	losses:     Losses,
	index:      int, // of the sheet that is read
	is_whole:   bool, // the others are too, each into the Tab with the number that it has in the workbook
	has_blank:  bool, // some cells have a format and nothing else
	drops_blank: bool, // there is no room for them
	into:       ^Sheet,
	line:       int,
	translated: [formulas.FORMULA_MOST]u8,
}

import_open :: proc "contextless" (m: ^Import, size: u64, read: proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> bool, user_ptr: rawptr, memory: Memory, watch: office.Watch = nil) -> office.Error {
	m.masters, m.results, m.losses = nil, {}, {}
	office.workbook_open(m, size, read, user_ptr, {memory.take, memory.drop}, watch) or_return
	formats_read(m)
	return .None
}

// After an error too
import_close :: proc "contextless" (m: ^Import) {
	office.workbook_close(m)
	if m.masters != nil {
		m.memory.drop(([^]u8)(raw_data(m.masters))[:len(m.masters) * size_of(formulas.Cell)])
		m.masters = nil
	}
	kept_drop(m)
}

@(private="file")
kept_drop :: proc "contextless" (m: ^Import) {
	if m.results.items != nil {
		m.memory.drop(([^]u8)(raw_data(m.results.items))[:len(m.results.items) * size_of(Kept)])
		m.results = {}
	}
}

@(private="file")
formats_read :: proc "contextless" (m: ^Import) {
	CODE_MOST :: 1024 // our choice: looked at of one. Another program takes 255 characters
	for id, i in m.styles[:m.style_count] {
		if i > 0 && id == m.styles[i - 1] {
			m.looks[i], m.near[i] = m.looks[i - 1], m.near[i - 1]
			continue
		}
		code := office.format_code(m, int(id))
		m.looks[i], m.near[i] = format_of_code(code[:min(len(code), CODE_MOST)])
	}
}

import_format :: proc "contextless" (m: ^Import, style: int) -> (format: Format, is_near: bool) {
	if style >= m.style_count {
		return
	}
	return m.looks[style], m.near[style]
}

/*
The format that is closest to a code of another program, by the part of it for positive numbers. ECMA-376-1, 18.8.31.
`is_near` if a number would be read in another way than there: in thousands, as a fraction, with zeroes in front, or with
a unit that is not known here. Colors, brackets around what is below 0, and the order of a date do not count.
*/
format_of_code :: proc "contextless" (code: string) -> (format: Format, is_near: bool) {
	if code == "" || strings.starts_fold(code, "General") {
		return
	}
	digits, whole_zeroes, places := 0, 0, 0
	behind, grouped, percent, exponent, named_month, dates, times, is_text := false, false, false, false, false, false, false, false
	money := Style.Auto
	unit := false
	last := u8(0) // the last sign of a date or time
	months := 0 // m that can still be minutes
	money_find :: proc "contextless" (text: string, money: ^Style, unit: ^bool) {
		switch text {
		case "":
		case "$", "US$", "USD": money^ = .Dollar
		case "€", "EUR": money^ = .Euro
		case "£", "GBP": money^ = .Pound
		case:
			for i in 0 ..< len(text) {
				unit^ |= text[i] >= 0x80 || text[i] | 0x20 >= 'a' && text[i] | 0x20 <= 'z'
			}
		}
	}
	scan: for i := 0; i < len(code); i += 1 {
		c := code[i]
		switch c {
		case ';': break scan
		case '"', '[':
			end := i + 1
			for end < len(code) && code[end] != ('"' if c == '"' else ']') {
				end += 1
			}
			inside := code[i + 1:end]
			i = end
			if c == '"' {
				money_find(formulas.trim(inside), &money, &unit)
				continue
			}
			switch {
			case inside == "":
			case inside[0] == '$': // [$€-407]
				minus := 1
				for minus < len(inside) && inside[minus] != '-' {
					minus += 1
				}
				money_find(inside[1:minus], &money, &unit)
			case inside[0] == '<' || inside[0] == '>' || inside[0] == '=': is_near = true
			case inside[0] | 0x20 == 'h' || inside[0] | 0x20 == 's' || inside == "m" || inside == "mm": times = true // how long something takes
			}
		case '\\', '_', '*': i += 1
		case '$': money = .Dollar
		case 0xC2, 0xE2: // the first bytes of £ and €
			if i + 1 < len(code) && c == 0xC2 && code[i:][:2] == "£" {
				money = .Pound
			} else if i + 2 < len(code) + 0 && code[i:][:3] == "€" {
				money = .Euro
			}
		case '0', '#', '?':
			if exponent {
				continue
			}
			digits += 1
			places += 1 if behind else 0
			whole_zeroes += 1 if !behind && c == '0' else 0
		case '.': behind = true
		case ',':
			if i + 1 < len(code) && (code[i + 1] == '0' || code[i + 1] == '#' || code[i + 1] == '?') {
				grouped = true
			} else if digits > 0 {
				is_near = true // in thousands
			}
		case '%': percent = true
		case '/': is_near |= digits > 0 && !dates
		case '@': is_text = true
		case 'y', 'Y', 'd', 'D': dates, last = true, 'd'
		case 'h', 'H': times, last = true, 'h'
		case 's', 'S':
			times, last = true, 's'
			months = 0
		case 'm', 'M':
			run := 1
			for i + 1 < len(code) && code[i + 1] | 0x20 == 'm' {
				i += 1
				run += 1
			}
			if run > 2 {
				dates, named_month = true, true
			} else if last == 'h' {
				last = 'm'
			} else {
				months += 1
				last = 'm'
			}
		case 'A', 'a': // AM/PM or A/P
			if i + 4 < len(code) && strings.equal_fold(code[i:][:5], "AM/PM") {
				i += 4
				times = true
			} else if i + 2 < len(code) && strings.equal_fold(code[i:][:3], "A/P") {
				i += 2
				times = true
			}
		case 'E', 'e':
			if i + 1 < len(code) && (code[i + 1] == '+' || code[i + 1] == '-') {
				exponent = true
			} else {
				dates = true // a year, by some calendars
			}
		}
	}
	dates |= months > 0
	places = min(places, formulas.PLACES_MOST)
	switch {
	case dates && times: return {style = .Moment}, false
	case dates:          return {style = .Date_Long if named_month else .Date}, false
	case times:          return {style = .Time}, false
	case digits == 0:    return {style = .Text} if is_text else {}, !is_text
	}
	is_near |= whole_zeroes > 1 && !grouped || unit
	switch {
	case exponent:       format = {.Scientific, u8(places)}
	case percent:        format = {.Percent, u8(places)}
	case money != .Auto: format = {money, u8(places)}
	case grouped:        format = {.Grouped, u8(places)}
	case:                format = {.Number, u8(places)}
	}
	return
}

// -- Reading a sheet of it --

// Reads one into `s`, or all if `index` is below 0. `s` forgets what it had. The kinds of error exclude each other. `row` is
// where it was, from 1, of the sheet `m.index`.
import_read :: proc "contextless" (m: ^Import, index: int, s: ^Sheet) -> (error: office.Error, refusal: Refusal, row: int) {
	extras := m.extras
	m.wants_blank, m.has_blank, m.drops_blank = true, false, false
	defer m.wants_blank = false
	if error, refusal, row = sheets_read(m, index, s); refusal == .Cells && m.has_blank { // they are the first to go
		m.drops_blank, m.extras = true, extras
		error, refusal, row = sheets_read(m, index, s)
	}
	return
}

@(private="file")
sheets_read :: proc "contextless" (m: ^Import, index: int, s: ^Sheet) -> (error: office.Error, refusal: Refusal, row: int) {
	clear(s)
	m.into, m.losses, m.line, m.is_whole = s, {}, 0, index < 0
	kept_drop(m)
	first, end := 0, m.sheet_count
	if index >= 0 {
		first, end = index, index + 1
	}
	m.index = first
	if end - first > TABS_MOST {
		return .None, .Tabs, 0
	}
	if m.masters == nil {
		bytes := m.memory.take(GROUPS_MOST * size_of(formulas.Cell))
		if bytes == nil {
			return .None, .Memory, 0
		}
		m.masters = ([^]formulas.Cell)(raw_data(bytes))[:GROUPS_MOST]
	}
	graph_stale(s) // it is made once all are there
	names_take(m, m.sheets[first:end], first)
	for i in first ..< end {
		m.index, s.tab, m.line = i, &s.tabs[i - first], 0
		for &at in m.masters {
			at = {0, -1}
		}
		error = office.workbook_read(m, i, m, cell_take)
		if error == .Stopped && s.refusal != .None { // or else the Watch stopped it
			error, refusal, row = .None, s.refusal, m.line
		}
		if error != .None || refusal != .None {
			clear_failed(s)
			return
		}
		for width, column in m.widths[:min(len(m.widths), formulas.COLUMNS_MOST)] {
			if width > 0 {
				s.widths[column] = u8(clamp(math.ceil(f64(width) - 0.72), 1, WIDTH_MOST)) // without the margin that workbook_write adds
			}
		}
		if m.frozen[0] < formulas.COLUMNS_MOST && m.frozen[1] < formulas.ROWS_MOST {
			s.frozen = {i32(m.frozen[0]), i32(m.frozen[1])}
		}
	}
	if !graph_make(s) {
		refusal = s.refusal
		clear_failed(s)
		return
	}
	s.tab = tab_at(s, 0)
	found := false
	for i in first ..< end { // the one that was open there, or else the first one that is not hidden
		if !m.sheets[i].is_hidden && (!found || m.sheets[i].order == m.open) {
			s.tab, found = &s.tabs[i - first], true
		}
	}
	compute_all(s)
	history_clear(s)
	return
}

// Makes a Tab for each sheet. All have their names before the first cell is read, as formulas can read any of them.
@(private="file")
names_take :: proc "contextless" (m: ^Import, sheets: []office.Sheet, first: int) {
	s := m.into
	s.list.count = 0
	take :: proc "contextless" (m: ^Import, i: int, name: string) {
		s := m.into
		t := &s.tabs[i]
		t.name_count = copy(t.name_bytes[:], name)
		s.list.order[s.list.count] = u8(i)
		s.list.count += 1
	}
	for sheet, i in sheets { // those that keep their name come first, so that no other one takes it
		if name_check(s, sheet.name) == .None {
			take(m, i, sheet.name)
		}
		m.losses.hidden += 1 if sheet.is_hidden else 0
	}
	for sheet, i in sheets {
		if tab_place(s, &s.tabs[i]) >= 0 {
			continue
		}
		into: [NAME_BYTES]u8
		name, _ := name_make(s, sheet.name, &into)
		take(m, i, name)
		if m.losses.renamed += 1; m.losses.renamed == 1 {
			m.losses.renamed_first = first + i
		}
	}
	for i in 0 ..< s.list.count {
		s.list.order[i] = u8(i)
	}
}

@(private="file")
cell_take :: proc "contextless" (user_ptr: rawptr, c: ^office.Cell) -> bool {
	m := (^Import)(user_ptr)
	s := m.into
	m.line = c.row + 1
	if c.column >= formulas.COLUMNS_MOST || c.row >= formulas.ROWS_MOST {
		m.losses.outside += 1 if c.kind != .Blank || c.formula_kind != .None else 0
		return true
	}
	at := formulas.Cell{i32(c.column), i32(c.row)}
	format, is_near := import_format(m, c.style)
	if c.kind == .Blank && c.formula_kind == .None {
		if format == {} {
			return true
		}
		if m.drops_blank {
			m.losses.blank += 1
			return true
		}
		m.has_blank = true
		return cell_put(s, at, "", format)
	}
	m.losses.looks += 1 if is_near && (c.kind == .Number || c.formula_kind != .None) else 0
	value_shift(m, c, format)
	if c.formula_kind != .None {
		if source, ok := formula_take(m, c, at); ok {
			cell_put(s, at, source, format) or_return
			return m.computes_anew || kept_add(m, c, at)
		}
		if c.kind == .Blank || m.computes_anew {
			m.losses.unknown_text += 1
			copy(s.made[:], "'=")
			count := 2 + copy(s.made[2:], c.formula)
			return cell_put(s, at, string(s.made[:min(count, CELL_TEXT_MOST)]), format)
		}
		m.losses.unknown += 1
	}
	return cell_put(s, at, value_source(m, c, format), format)
}

// A day of a file that counts from 1904. Only the format says that it is one.
@(private="file")
value_shift :: proc "contextless" (m: ^Import, c: ^office.Cell, format: Format) {
	if m.is_1904 && c.kind == .Number && (format.style == .Date || format.style == .Date_Long || format.style == .Moment) {
		c.number += DAYS_1904
	}
}

// What a cell looks like that office.workbook_read gives, for whoever needs no sheet of it. A formula is its result.
import_show :: proc "contextless" (m: ^Import, c: ^office.Cell, hour_24: bool, buffer: ^[SHOW_BYTES]u8) -> string {
	format, _ := import_format(m, c.style)
	value_shift(m, c, format)
	switch c.kind {
	case .Blank:              return ""
	case .Boolean:            return "TRUE" if c.number != 0 else "FALSE"
	case .Text, .Error, .Date: return c.text
	case .Number:             return number_show(false, c.number, format, hour_24, buffer)
	}
	return ""
}

// What one would have typed for the value of a cell
@(private="file")
value_source :: proc "contextless" (m: ^Import, c: ^office.Cell, format: Format) -> string {
	s := m.into
	switch c.kind {
	case .Blank:
	case .Boolean: return "TRUE" if c.number != 0 else "FALSE"
	case .Error:
		if formulas.error_read(c.text) != .None {
			s.made[0] = '='
			return string(s.made[:1 + copy(s.made[1:], c.text)])
		}
		return c.text
	case .Date:
		buffer: [64]u8
		if text := date_source(c.text, buffer[:]); text != "" {
			return string(s.made[:copy(s.made[:], text)])
		}
		return c.text
	case .Number:
		buffer := (^[formulas.FORMAT_BYTES]u8)(&s.made)
		look := formulas.Look.None
		#partial switch format.style {
		case .Date, .Date_Long, .Moment: look = .Date if c.number == math.floor(c.number) else .Moment
		case .Time:                      look = .Time
		}
		if look != .None {
			text := formulas.value_text(buffer, {number = c.number, sheet = {look = look}})
			if read := formulas.input_read(text); read.kind == .Number && abs(read.number - c.number) < 1e-8 { // about a millisecond
				return text
			}
		}
		return formulas.number_format(buffer, c.number)
	case .Text:
		text := c.text
		if len(text) >= CELL_TEXT_MOST { // with a ' in front it would be longer still
			m.losses.cut += 1
			end := CELL_TEXT_MOST - 1
			for end > 0 && text[end] & 0xC0 == 0x80 {
				end -= 1
			}
			text = text[:end]
		}
		if text == "" || input_value(s, text).kind == .Text && text[0] != '=' && text[0] != '\'' {
			return text
		}
		s.made[0] = '\''
		return string(s.made[:1 + copy(s.made[1:], text)])
	}
	return ""
}

// 1976-11-22T08:30:00.000 as it is typed here. ECMA-376-1, 18.17.4. Nothing if it is no date
@(private="file")
date_source :: proc "contextless" (text: string, into: []u8) -> string {
	count := 0
	for i in 0 ..< min(len(text), len(into)) {
		if text[i] == '.' || text[i] == 'Z' {
			break
		}
		into[i] = ' ' if text[i] == 'T' else text[i]
		count += 1
	}
	if count == len("1976-11-22 08:30:00") && string(into[count - 3:count]) == ":00" {
		count -= 3
	}
	return string(into[:count]) if formulas.input_read(string(into[:count])).kind == .Number else ""
}

// -- Formulas. ECMA-376-1, 18.17.2 --

// The formula of a cell as it is written here, with its =. False if it cannot be one, with the reason in `losses`.
@(private="file")
formula_take :: proc "contextless" (m: ^Import, c: ^office.Cell, at: formulas.Cell) -> (source: string, ok: bool) {
	s := m.into
	t := Translation{m = m, into = m.translated[:]}
	switch {
	case c.formula_kind == .Array || c.formula_kind == .Table: t.why = .Array
	case c.formula_kind == .Shared && c.formula == "": // 18.3.1.40: as the cell with the text has it, moved to here
		t.why = .Other
		if c.group >= len(m.masters) || m.masters[c.group].row < 0 {
			break
		}
		from := m.masters[c.group]
		master := cell_find(s, from)
		if master == nil || !master.is_formula {
			t.why, t.name = m.losses.why, "" // that of the other one, more or less
			break
		}
		text, fits := formula_rewrite(s, text_of(s, master.source), s.tab, {kind = .Copy, by = {at.column - from.column, at.row - from.row}}, s.made[:formulas.FORMULA_MOST])
		if fits {
			return text, true
		}
	case:
		if c.group >= 0 && c.group < len(m.masters) {
			m.masters[c.group] = at
		}
		translation_put(&t, "=")
		if formula_translate(&t, c.formula, 0) && translation_check(&t) {
			return string(t.into[:t.count]), true
		}
	}
	if l := &m.losses; l.unknown + l.unknown_text == 0 {
		l.first, l.first_tab, l.why = at, s.tab.index, t.why
		l.name_count = copy(l.name[:], t.name)
	}
	return "", false
}

@(private="file")
Translation :: struct {
	m:     ^Import,
	into:  []u8,
	count: int,
	why:   Unknown,
	name:  string,
}

@(private="file")
translation_put :: proc "contextless" (t: ^Translation, text: string) -> bool {
	if t.count + len(text) > len(t.into) {
		t.why = .Other
		return false
	}
	t.count += copy(t.into[t.count:], text)
	return true
}

@(private="file")
translation_fail :: proc "contextless" (t: ^Translation, why: Unknown, name := "") -> bool {
	t.why, t.name = why, name
	return false
}

// Whether it can be read here
@(private="file")
translation_check :: proc "contextless" (t: ^Translation) -> bool {
	text := string(t.into[1:t.count])
	error, place := formulas.formula_check(text)
	if error == .Unknown_Name || error == .Arguments {
		end := place
		for end < len(text) && is_name(text[end]) {
			end += 1
		}
		return translation_fail(t, .Name, text[place:end])
	}
	if error != .None {
		return translation_fail(t, .Other)
	}
	for i := 0; i < len(text); {
		r, start := formulas.reference_next(text, &i) or_break
		if r.is_broken && text[start + r.prefix] != '#' {
			return translation_fail(t, .Outside)
		}
	}
	return true
}

@(private="file")
is_name :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9' || c | 0x20 >= 'a' && c | 0x20 <= 'z' || c == '_' || c == '.' || c == '$' || c == '\\' || c >= 0x80
}

// Writes what a formula of the file is here. Whether all of it is known is only seen afterwards.
@(private="file")
formula_translate :: proc "contextless" (t: ^Translation, text: string, depth: int) -> bool {
	NESTED_MOST :: 64 // our choice, as many as formulas.DEPTH_MOST
	// For each open parenthesis, as a sign in front and a second ^ bind in another order there
	Level :: struct {
		seen, minus, power: bool, // a value of the one that is read, a sign in front of it, and a ^ behind it
	}
	levels: [NESTED_MOST]Level
	level := 0
	for i := 0; i < len(text); {
		c := text[i]
		l := &levels[level]
		if c == '"' {
			end := i + 1
			for end < len(text) && text[end] != '"' {
				end += 1
			}
			end = min(end + 1, len(text))
			translation_put(t, text[i:end]) or_return // a doubled one looks like two texts, which is the same here
			i, l.seen = end, true
			continue
		}
		if c == '\'' { // 'My sheet'!B2
			end := i + 1
			for end < len(text) && (text[end] != '\'' || end + 1 < len(text) && text[end + 1] == '\'') {
				end += 2 if text[end] == '\'' else 1
			}
			if end + 1 >= len(text) || text[end + 1] != '!' {
				return translation_fail(t, .Other)
			}
			sheet_check(t, text[i + 1:end]) or_return
			i = end + 2
			continue
		}
		if count := rows_translate(t, text[i:]); count != 0 { // 1:3
			if count < 0 {
				return false
			}
			i, l.seen = i + count, true
			continue
		}
		if c >= '0' && c <= '9' || c == '.' {
			end := i
			for end < len(text) && (text[end] >= '0' && text[end] <= '9' || text[end] == '.') {
				end += 1
			}
			if end + 1 < len(text) && text[end] | 0x20 == 'e' {
				digits := end + 2 if text[end + 1] == '-' || text[end + 1] == '+' else end + 1
				if digits < len(text) && text[digits] >= '0' && text[digits] <= '9' {
					for end = digits; end < len(text) && text[end] >= '0' && text[end] <= '9'; {
						end += 1
					}
				}
			}
			translation_put(t, text[i:end]) or_return
			i, l.seen = end, true
			continue
		}
		if is_name(c) {
			end := i
			for end < len(text) && is_name(text[end]) {
				end += 1
			}
			word := text[i:end]
			next := text[end] if end < len(text) else 0
			before := text[i - 1] if i > 0 else 0
			i = end
			switch {
			case next == '!':
				sheet_check(t, word) or_return
				i += 1
				continue
			case next == ':' && is_sheets(text[end + 1:]): return translation_fail(t, .Sheets)
			case next == '[': return translation_fail(t, .Name, word) // a column of a table
			case next == '(': translation_put(t, function_known(word)) or_return
			case:             name_translate(t, word, next == ':' || before == ':', depth) or_return
			}
			l.seen = true
			continue
		}
		if error := formulas.error_read(text[i:]); error != .None {
			code := formulas.error_code(error)
			translation_put(t, code) or_return
			i, l.seen = i + len(code), true
			continue
		}
		switch c {
		case '[': return translation_fail(t, .Other_File)
		case '(':
			if level + 1 == len(levels) {
				return translation_fail(t, .Other)
			}
			level += 1
			levels[level] = {}
		case ')':
			if level == 0 {
				return translation_fail(t, .Other)
			}
			level -= 1
			levels[level].seen = true
		case '-', '+':
			if l.seen {
				l^ = {}
			} else {
				l.minus |= c == '-'
			}
		case '^':
			if l.minus || l.power {
				return translation_fail(t, .Power)
			}
			l.power, l.seen = true, false
		case '*', '/', '&', '=', '<', '>', ',', ';': l^ = {}
		case '\n', '\r', '\t': c = ' '
		}
		one := [1]u8{c}
		translation_put(t, string(one[:])) or_return
		i += 1
	}
	return true
}

// Whether the name after a : is that of a sheet. In front of it there is one too then.
@(private="file")
is_sheets :: proc "contextless" (text: string) -> bool {
	end := 0
	for end < len(text) && is_name(text[end]) {
		end += 1
	}
	return end > 0 && end < len(text) && text[end] == '!'
}

// Writes the name that the sheet in front of a ! has here, or nothing if it is this one. In quotes a ' stands twice.
@(private="file")
sheet_check :: proc "contextless" (t: ^Translation, quoted: string) -> bool {
	NAME_MOST :: 512 // our choice. Another program takes 31 characters
	name: [NAME_MOST]u8
	count := 0
	is_several := false
	for i := 0; i < len(quoted); i += 1 {
		is_several |= quoted[i] == ':'
		if quoted[i] == '[' {
			return translation_fail(t, .Other_File)
		}
		if count == len(name) {
			return translation_fail(t, .Other_Sheet)
		}
		name[count] = quoted[i]
		count += 1
		i += 1 if quoted[i] == '\'' else 0
	}
	wanted := string(name[:count])
	if names_equal(t.m.sheets[t.m.index].name, wanted) {
		return true
	}
	for i in 0 ..< t.m.sheet_count {
		if t.m.is_whole && names_equal(t.m.sheets[i].name, wanted) {
			prefix: [PREFIX_BYTES]u8
			return translation_put(t, formulas.prefix_write(prefix[:], tab_name(&t.m.into.tabs[i])))
		}
	}
	return translation_fail(t, .Sheets if is_several else .Other_Sheet)
}

// The name that a function has here
@(private="file")
function_known :: proc "contextless" (word: string) -> string {
	word := word
	for prefix in ([2]string{"_xlfn.", "_xlws."}) { // in front of all that is newer than the format
		if strings.starts_fold(word, prefix) {
			word = word[len(prefix):]
		}
	}
	switch {
	case strings.equal_fold(word, "CONCATENATE"): return "CONCAT"
	case strings.equal_fold(word, "STDEV.S"):     return "STDEV"
	}
	return word
}

// Whole rows, such as $1:$3, as a range of all columns. How long that was, 0 if it is something else, or -1 for no room.
@(private="file")
rows_translate :: proc "contextless" (t: ^Translation, text: string) -> int {
	at := 0
	rows: [2]string
	for &row, i in rows {
		if i == 1 {
			if at >= len(text) || text[at] != ':' {
				return 0
			}
			at += 1
		}
		first := at
		at += 1 if at < len(text) && text[at] == '$' else 0
		digits := at
		for at < len(text) && text[at] >= '0' && text[at] <= '9' {
			at += 1
		}
		if at == digits {
			return 0
		}
		row = text[first:at]
	}
	if at < len(text) && is_name(text[at]) {
		return 0
	}
	fits := translation_put(t, "$A") && translation_put(t, rows[0]) && translation_put(t, ":$ZZ") && translation_put(t, rows[1])
	return at if fits else -1
}

// A cell, a corner of a range, TRUE, or a name of the workbook.
@(private="file")
name_translate :: proc "contextless" (t: ^Translation, word: string, in_range: bool, depth: int) -> bool {
	letters := 1 if word[0] == '$' else 0
	first := letters
	for letters < len(word) && word[letters] | 0x20 >= 'a' && word[letters] | 0x20 <= 'z' {
		letters += 1
	}
	digits := letters + (1 if letters < len(word) && word[letters] == '$' else 0)
	is_row := digits < len(word)
	for i in digits ..< len(word) {
		is_row &&= word[i] >= '0' && word[i] <= '9'
	}
	if count := letters - first; count >= 1 && count <= 3 && (is_row || in_range && letters == len(word)) {
		// The last cell there is behind the last one here, but a range up to it means everything
		if in_range && strings.equal_fold(word[first:letters], "XFD") {
			translation_put(t, "$ZZ" if first > 0 else "ZZ") or_return
		} else {
			translation_put(t, word[:letters]) or_return
		}
		if in_range && word[digits:] == "1048576" {
			translation_put(t, word[letters:digits]) or_return
			return translation_put(t, "262144")
		}
		return translation_put(t, word[letters:])
	}
	if strings.equal_fold(word, "TRUE") || strings.equal_fold(word, "FALSE") {
		return translation_put(t, word)
	}
	order := t.m.sheets[t.m.index].order
	found: ^office.Name
	for &name in t.m.names[:t.m.name_count] {
		if strings.equal_fold(name.name, word) && (name.order == order || name.order < 0 && found == nil) {
			found = &name
		}
	}
	if found == nil || found.text == "" || depth == 4 { // our choice, as one can mean another, or itself
		return translation_fail(t, .Name, word)
	}
	// A range has to stand alone, and all else together
	is_range := true
	for i in 0 ..< len(found.text) {
		c := found.text[i]
		is_range &&= is_name(c) || c == ':' || c == '!' || c == '\'' || c == ' '
	}
	if is_range {
		return formula_translate(t, found.text, depth + 1)
	}
	translation_put(t, "(") or_return
	formula_translate(t, found.text, depth + 1) or_return
	return translation_put(t, ")")
}

// -- The results in the file --

// A text as a number that another one hardly has
@(private="file")
text_mark :: proc "contextless" (text: string) -> f64 {
	hash := u64(0xCBF2_9CE4_8422_2325) // FNV-1a
	for i in 0 ..< len(text) {
		hash = (hash ~ u64(text[i])) * 0x100_0000_01B3
	}
	return f64(hash >> 11)
}

@(private="file")
kept_add :: proc "contextless" (m: ^Import, c: ^office.Cell, at: formulas.Cell) -> bool {
	kept := Kept{at = at, tab = m.into.tab.index, number = c.number}
	switch c.kind {
	case .Blank, .Date: return true // it does not say, or not as a number
	case .Number:       kept.kind = .Number
	case .Boolean:      kept.kind = .Boolean
	case .Error:        kept.kind = .Error
	case .Text:         kept.kind, kept.number = .Text, text_mark(c.text)
	}
	room_make(m.into, &m.results, 1, CELLS_MOST) or_return
	room_add(&m.results, kept)
	return true
}

// Counts the formulas that come to something else than in the file, once all are computed. What depends on the time is
// another matter, and so is what reads that.
kept_compare :: proc "contextless" (m: ^Import, s: ^Sheet) {
	defer kept_drop(m)
	l := &m.losses
	l.differs = 0
	if is_computing(s) {
		return
	}
	timed := timed_find(s)
	for kept in m.results.items[:m.results.count] {
		c := cell_find(s, kept.at, &s.tabs[kept.tab])
		if c == nil || !c.is_formula || c.round == timed {
			continue
		}
		same := c.kind == kept.kind
		#partial switch c.kind {
		case .Number, .Boolean:
			// 1 and TRUE are the same to it, and so are numbers that only differ where 15 digits end
			number := kept.number
			if m.is_1904 && (c.look == .Date || c.look == .Moment) && abs(number + DAYS_1904 - c.number) < 1e-6 {
				number += DAYS_1904
			}
			same = (kept.kind == .Number || kept.kind == .Boolean) && abs(c.number - number) <= 1e-9 * max(abs(c.number), abs(number), 1e-3)
		case .Text: same &&= text_mark(text_of(s, c.result)) == kept.number
		}
		if !same {
			if l.differs == 0 {
				l.differs_first, l.differs_tab = kept.at, kept.tab
			}
			l.differs += 1
		}
	}
}

// Marks all formulas that depend on the time with a new round, and returns that.
@(private="file")
timed_find :: proc "contextless" (s: ^Sheet) -> u32 {
	g := &s.graph
	g.round += 1
	g.order.count = 0
	mark_timed :: proc "contextless" (s: ^Sheet, index: int) {
		if c := &s.cells.items[index]; c.round != s.graph.round {
			c.round = s.graph.round
			room_add(&s.graph.order, u32(index))
		}
	}
	for i in 0 ..< s.cells.count {
		if c := &s.cells.items[i]; c.row >= 0 && c.uses_now {
			mark_timed(s, i)
		}
	}
	for done := 0; done < g.order.count; done += 1 {
		readers := Readers{at = place_of(&s.cells.items[g.order.items[done]])}
		for i in reader_next(s, &readers) {
			mark_timed(s, i)
		}
	}
	return g.round
}