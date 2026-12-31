#+vet !unused-procedures
package lib_sheet

import "lib:compress/zip"
import "lib:document/formulas"
import "lib:encoding/hex"
import "lib:fmt"
import "lib:math"
import "lib:strings"

/*
All sheets as a workbook for other programs: an archive (ECMA-376-2) with the parts that ECMA-376-1, clause 18 and its schema
(sml.xsd, the transitional one of ECMA-376-4) want, and no others. office.odin reads it again. Results are beside their
formulas, for programs that compute nothing, so whoever asks waits until all is computed.

What a formula means there is told from what it means here, the other way around than in office.odin. A sign in front and a
second ^ bind in another order there, so they get parentheses. One that cannot be said there gives way to its result, and
workbook_loss counts those before anything is written.
*/
// [spec:ecma-376-2] [spec:ecma-376-1#18] [spec:ecma-376-4]

WORKBOOK_LIST :: (TABS_MOST + 8) * 96 // bytes of the list of its parts, which all have short names
LITERAL_MOST  :: 255 // characters of a text within a formula, as Excel has it
EARLY_DAYS    :: 61 // the 1st of March 1900. Before it others count a day that never was. [spec:ecma-376-1#18.17.4.1]

// Why a formula cannot be one there
Untold :: enum u8 {
	None,
	Unreadable, // it is none here either
	No_Sheet, // it reads one that is not there
	Long, // it, or a text in it, is too long
	Sign, // it has one that XML cannot have
}

// What a workbook cannot keep
Workbook_Loss :: struct {
	results:   int, // formulas that become what they come to
	texts:     int, // those that become a text, as they are none here either
	first:     formulas.Cell, // of both
	first_tab: u8,
	why:       Untold, // for that one
	charts:    int,
	early:     int, // dates before EARLY_DAYS, which look different there
}

@(private="file")
Clock :: enum u8 {
	Short, // 14:30
	Seconds, // 14:30:05
	Long, // 31:15
	Long_Seconds,
}

// How a number looks there: a format, and what of a time there is to show, as a code has one or the other
@(private="file")
Look_There :: struct {
	using format: Format,
	clock:        Clock,
}

LOOKS_MOST :: 128 // all that there can be: 7 styles with 10 numbers of decimals, and a few others

Export :: struct {
	writer:     zip.Writer,
	list:       [WORKBOOK_LIST]u8,
	looks:      [LOOKS_MOST]Look_There, // the first is General
	look_count: int,
	hour_24:    bool,
	formula:    [formulas.FORMULA_MOST]u8,
	buffer:     [4096]u8,
	out:        Output, // into the open part
}

workbook_loss :: proc "contextless" (s: ^Sheet) -> (loss: Workbook_Loss) {
	formula: [formulas.FORMULA_MOST]u8
	for &c in s.cells.items[:s.cells.count] {
		if c.row < 0 {
			continue
		}
		loss.early += 1 if is_early(&c) else 0
		if !c.is_formula {
			continue
		}
		_, why := formula_tell(s, &s.tabs[c.tab], text_of(s, c.source)[1:], formula[:])
		if why == .None {
			continue
		}
		is_first := loss.results + loss.texts == 0
		first := &s.tabs[loss.first_tab]
		if !is_first && c.tab == first.index {
			is_first = c.row < loss.first.row || c.row == loss.first.row && c.column < loss.first.column
		} else if !is_first {
			is_first = tab_place(s, &s.tabs[c.tab]) < tab_place(s, first)
		}
		if is_first {
			loss.first, loss.first_tab, loss.why = c.at, c.tab, why
		}
		loss.texts += 1 if why == .Unreadable else 0
		loss.results += 1 if why != .Unreadable else 0
	}
	for index in s.list.order[:s.list.count] {
		loss.charts += 1 if s.tabs[index].chart != .None else 0
	}
	return
}

@(private="file")
is_early :: proc "contextless" (c: ^Record) -> bool {
	if c.kind != .Number || c.number >= EARLY_DAYS {
		return false
	}
	#partial switch c.format.style {
	case .Date, .Date_Long, .Moment: return true
	case .Auto, .Text:               return c.look == .Date || c.look == .Moment
	}
	return false
}

// False if `put` or the archive says no. Then what was put out is no workbook.
workbook_write :: proc "contextless" (s: ^Sheet, e: ^Export, hour_24: bool, put: zip.Put, user_ptr: rawptr = nil) -> bool {
	e.hour_24, e.look_count = hour_24, 1
	e.looks[0] = {}
	for &c in s.cells.items[:s.cells.count] {
		if c.row >= 0 {
			look_index(e, look_there(s, &c))
		}
	}
	zip.write_begin(&e.writer, put, user_ptr, e.list[:])
	HEAD      :: "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
	MAIN      :: "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
	OFFICE    :: "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
	RELATIONS :: "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
	TYPE      :: "application/vnd.openxmlformats-officedocument.spreadsheetml."
	line: [256]u8
	o := &e.out

	// [spec:ecma-376-2#7.2.3]
	part_begin(e, "[Content_Types].xml")
	output_put(o, HEAD + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">")
	output_put(o, "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>")
	output_put(o, "<Default Extension=\"xml\" ContentType=\"application/xml\"/>")
	output_put(o, "<Override PartName=\"/xl/workbook.xml\" ContentType=\"" + TYPE + "sheet.main+xml\"/>")
	output_put(o, "<Override PartName=\"/xl/styles.xml\" ContentType=\"" + TYPE + "styles+xml\"/>")
	for i in 1 ..= s.list.count {
		output_put(o, fmt.bprintf(line[:], "<Override PartName=\"/xl/worksheets/sheet%i.xml\" ContentType=\"" + TYPE + "worksheet+xml\"/>", i))
	}
	output_put(o, "</Types>")
	part_end(e)

	part_begin(e, "_rels/.rels")
	output_put(o, HEAD + RELATIONS + "<Relationship Id=\"rId1\" Type=\"" + OFFICE + "/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>")
	part_end(e)

	// 18.2
	part_begin(e, "xl/workbook.xml")
	output_put(o, HEAD + "<workbook xmlns=\"" + MAIN + "\" xmlns:r=\"" + OFFICE + "\">")
	output_put(o, fmt.bprintf(line[:], "<bookViews><workbookView activeTab=\"%i\"/></bookViews><sheets>", max(tab_place(s, s.tab), 0)))
	for i in 1 ..= s.list.count {
		output_put(o, "<sheet name=\"")
		xml_put(o, tab_name(tab_at(s, i - 1)))
		output_put(o, fmt.bprintf(line[:], "\" sheetId=\"%i\" r:id=\"rId%i\"/>", i, i))
	}
	output_put(o, "</sheets></workbook>")
	part_end(e)

	part_begin(e, "xl/_rels/workbook.xml.rels")
	output_put(o, HEAD + RELATIONS)
	for i in 1 ..= s.list.count {
		output_put(o, fmt.bprintf(line[:], "<Relationship Id=\"rId%i\" Type=\"" + OFFICE + "/worksheet\" Target=\"worksheets/sheet%i.xml\"/>", i, i))
	}
	output_put(o, fmt.bprintf(line[:], "<Relationship Id=\"rId%i\" Type=\"" + OFFICE + "/styles\" Target=\"styles.xml\"/></Relationships>", s.list.count + 1))
	part_end(e)

	part_begin(e, "xl/styles.xml")
	output_put(o, HEAD + "<styleSheet xmlns=\"" + MAIN + "\">")
	styles_write(e)
	output_put(o, "</styleSheet>")
	part_end(e)

	open := s.tab
	defer s.tab = open
	for i in 1 ..= s.list.count {
		s.tab = tab_at(s, i - 1)
		part_begin(e, fmt.bprintf(line[:], "xl/worksheets/sheet%i.xml", i))
		output_put(o, HEAD + "<worksheet xmlns=\"" + MAIN + "\">")
		sheet_write(s, e, is_open = s.tab == open)
		output_put(o, "</worksheet>")
		part_end(e)
	}
	return zip.write_end(&e.writer) == .None
}

@(private="file")
part_begin :: proc "contextless" (e: ^Export, name: string) {
	zip.write_file(&e.writer, name, 0)
	e.out = {buffer = e.buffer[:], user_ptr = &e.writer, flush = proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		return zip.write_data((^zip.Writer)(user_ptr), bytes) == .None
	}}
}

@(private="file")
part_end :: proc "contextless" (e: ^Export) {
	output_flush(&e.out)
	zip.write_file_end(&e.writer)
}

// Between tags, or in an attribute. What XML cannot have is written as _x0008_, and the _ in front of a text that looks like
// that as _x005F_. [spec:ecma-376-1#22.9.2.19]. Line breaks are \n, as Excel has them, whatever they were.
@(private="file")
xml_put :: proc "contextless" (o: ^Output, text: string, escapes := true) {
	first := 0
	for i := 0; i < len(text); {
		c := text[i]
		size := 1
		buffer: [8]u8
		instead := ""
		switch {
		case c == '&':  instead = "&amp;"
		case c == '<':  instead = "&lt;"
		case c == '>':  instead = "&gt;"
		case c == '"':  instead = "&quot;"
		case c == '\r':
			instead = "\n"
			size = 2 if i + 1 < len(text) && text[i + 1] == '\n' else 1
		case c < ' ' && c != '\n' && c != '\t':
			instead = fmt.bprintf(buffer[:], "_x00%x_", c)
		case c == '_' && escapes && is_escape(text[i:]):
			instead = "_x005F_"
		case c == 0xEF && i + 2 < len(text) && text[i + 1] == 0xBF && text[i + 2] >= 0xBE: // U+FFFE and U+FFFF
			instead = "_xFFFE_" if text[i + 2] == 0xBE else "_xFFFF_"
			size = 3
		case:
			i += 1
			continue
		}
		output_put(o, text[first:i])
		output_put(o, instead)
		i += size
		first = i
	}
	output_put(o, text[first:])
}

@(private="file")
is_escape :: proc "contextless" (text: string) -> bool {
	if len(text) < 7 || text[1] != 'x' || text[6] != '_' {
		return false
	}
	for i in 2 ..< 6 {
		if hex.digit_value(text[i]) >= 16 {
			return false
		}
	}
	return true
}

// -- How numbers look. 18.8 --

@(private="file")
look_index :: proc "contextless" (e: ^Export, look: Look_There) -> int {
	for known, i in e.looks[:e.look_count] {
		if known == look {
			return i
		}
	}
	if e.look_count == LOOKS_MOST {
		return 0
	}
	e.looks[e.look_count] = look
	e.look_count += 1
	return e.look_count - 1
}

// What makes a cell look there as it does here. Without a format it shows what was typed, which there only a format can do.
@(private="file")
look_there :: proc "contextless" (s: ^Sheet, c: ^Record) -> (look: Look_There) {
	look.format = c.format
	if look.style not_in STYLES_WITH_PLACES {
		look.places = 0
	}
	if c.kind != .Number {
		return
	}
	if look.style == .Auto || look.style == .Text && !c.is_formula { // as text it would be 46381 there, and not a date
		switch c.look {
		case .Date:   look.style = .Date
		case .Time:   look.style = .Time
		case .Moment: look.style = .Moment
		case .None:
			if typed := format_typed(formulas.trim(text_of(s, c.source)), s.comma); !c.is_formula && typed != {} {
				look.format = typed
			}
		}
	}
	if look.style != .Time && look.style != .Moment {
		return
	}
	seconds := math.round(abs(c.number) * 86400)
	has_seconds := math.mod(seconds, 60) != 0
	if look.style == .Time && (c.number >= 1 || c.number < 0) {
		look.clock = .Long_Seconds if has_seconds else .Long
	} else {
		look.clock = .Seconds if has_seconds else .Short
	}
	return
}

// The format of a number as somebody has typed it: 5%, $1,200 or 1.50. formulas.input_read has taken it for a number.
format_typed :: proc "contextless" (text: string, comma: bool) -> (format: Format) {
	point, group := u8(','), u8('.')
	if !comma {
		point, group = group, point
	}
	places, is_behind, is_grouped, last := 0, false, false, u8(0)
	for i in 0 ..< len(text) {
		c := text[i]
		switch {
		case c == '%': format.style = .Percent
		case c == '$': format.style = .Dollar
		case c == 0xE2: format.style = .Euro // the first bytes of both, as no other sign is let through
		case c == 0xC2: format.style = .Pound
		case c | 0x20 == 'e': return {} // General has an exponent for those that need one
		case c == point: is_behind = true
		case c == group: is_grouped = true
		case c >= '0' && c <= '9':
			places += 1 if is_behind else 0
			last = c
		}
	}
	if format.style == .Auto {
		switch {
		case is_grouped:              format.style = .Grouped
		case is_behind && last == '0': format.style = .Number // or 1.50 would be 1.5
		case:                         return {}
		}
	}
	format.places = u8(min(places, formulas.PLACES_MOST))
	return
}

// The number of a code that need not be written, or 0. 18.8.30
@(private="file")
code_known :: proc "contextless" (look: Look_There) -> int {
	#partial switch look.style {
	case .Text: return 49
	case .Number, .Grouped, .Percent:
		if look.places == 0 || look.places == 2 {
			first := 1 if look.style == .Number else 3 if look.style == .Grouped else 9
			return first + (1 if look.places == 2 else 0)
		}
	case .Scientific: return 11 if look.places == 2 else 0
	}
	return 0
}

@(private="file")
code_write :: proc "contextless" (e: ^Export, look: Look_There, into: []u8) -> string {
	zeroes := ".000000000"
	places := zeroes[:look.places + 1] if look.places > 0 else ""
	#partial switch look.style {
	case .Number:     return fmt.bprintf(into, "0%s", places)
	case .Grouped:    return fmt.bprintf(into, "#,##0%s", places)
	case .Percent:    return fmt.bprintf(into, "0%s%%", places)
	case .Dollar:     return fmt.bprintf(into, "\"$\"#,##0%s", places)
	case .Euro:       return fmt.bprintf(into, "\"€\"#,##0%s", places)
	case .Pound:      return fmt.bprintf(into, "\"£\"#,##0%s", places)
	case .Scientific: return fmt.bprintf(into, "0%sE+00", places)
	case .Date:       return "yyyy-mm-dd"
	case .Date_Long:  return "d mmm yyyy"
	}
	clock := ""
	switch look.clock {
	case .Short:        clock = "hh:mm" if e.hour_24 else "h:mm AM/PM"
	case .Seconds:      clock = "hh:mm:ss" if e.hour_24 else "h:mm:ss AM/PM"
	case .Long:         clock = "[hh]:mm"
	case .Long_Seconds: clock = "[hh]:mm:ss"
	}
	return fmt.bprintf(into, "yyyy-mm-dd %s" if look.style == .Moment else "%s", clock)
}

// The fonts, fills and borders are the least that there have to be: Excel takes the first two fills for its own.
@(private="file")
styles_write :: proc "contextless" (e: ^Export) {
	FIRST_CODE :: 164 // of those that a file can give away
	o := &e.out
	line: [256]u8
	codes := 0
	for look in e.looks[1:e.look_count] {
		codes += 1 if code_known(look) == 0 else 0
	}
	if codes > 0 {
		output_put(o, fmt.bprintf(line[:], "<numFmts count=\"%i\">", codes))
		for look, i in e.looks[1:e.look_count] {
			if code_known(look) == 0 {
				code: [64]u8
				output_put(o, fmt.bprintf(line[:], "<numFmt numFmtId=\"%i\" formatCode=\"", FIRST_CODE + i))
				xml_put(o, code_write(e, look, code[:]))
				output_put(o, "\"/>")
			}
		}
		output_put(o, "</numFmts>")
	}
	output_put(o, "<fonts count=\"1\"><font><sz val=\"11\"/><name val=\"Calibri\"/><family val=\"2\"/></font></fonts>")
	output_put(o, "<fills count=\"2\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill></fills>")
	output_put(o, "<borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders>")
	output_put(o, "<cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs>")
	output_put(o, fmt.bprintf(line[:], "<cellXfs count=\"%i\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\"/>", e.look_count))
	for look, i in e.looks[1:e.look_count] {
		known := code_known(look)
		output_put(o, fmt.bprintf(line[:], "<xf numFmtId=\"%i\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyNumberFormat=\"1\"/>", known if known != 0 else FIRST_CODE + i))
	}
	output_put(o, "</cellXfs><cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles>")
}

// -- A sheet. 18.3 --

@(private="file")
sheet_write :: proc "contextless" (s: ^Sheet, e: ^Export, is_open: bool) {
	o := &e.out
	line: [256]u8
	name: [formulas.REFERENCE_BYTES]u8
	output_put(o, "<sheetViews><sheetView tabSelected=\"1\" workbookViewId=\"0\"" if is_open else "<sheetViews><sheetView workbookViewId=\"0\"")
	if s.frozen == {} {
		output_put(o, "/></sheetViews>")
	} else { // 18.3.1.66
		output_put(o, "><pane")
		if s.frozen.column > 0 {
			output_put(o, fmt.bprintf(line[:], " xSplit=\"%i\"", s.frozen.column))
		}
		if s.frozen.row > 0 {
			output_put(o, fmt.bprintf(line[:], " ySplit=\"%i\"", s.frozen.row))
		}
		pane := "topRight" if s.frozen.row == 0 else "bottomLeft" if s.frozen.column == 0 else "bottomRight"
		count := formulas.cell_write(name[:], s.frozen)
		output_put(o, fmt.bprintf(line[:], " topLeftCell=\"%s\" activePane=\"%s\" state=\"frozen\"/></sheetView></sheetViews>", string(name[:count]), pane))
	}
	output_put(o, fmt.bprintf(line[:], "<sheetFormatPr defaultColWidth=\"%i.71\" defaultRowHeight=\"15\"/>", WIDTH))
	has_widths := false // each with a margin of 5 pixels, where a digit has 7. 18.3.1.13
	for first := 0; first < len(s.widths); { // those beside each other with the same width together
		last := first
		for last + 1 < len(s.widths) && s.widths[last + 1] == s.widths[first] {
			last += 1
		}
		if width := s.widths[first]; width > 0 {
			output_put(o, "" if has_widths else "<cols>")
			output_put(o, fmt.bprintf(line[:], "<col min=\"%i\" max=\"%i\" width=\"%i.71\" customWidth=\"1\"/>", first + 1, last + 1, width))
			has_widths = true
		}
		first = last + 1
	}
	output_put(o, "</cols><sheetData>" if has_widths else "<sheetData>")
	row := i32(-1)
	for index in cells_sorted(s, by_column = false) {
		c := &s.cells.items[index]
		if c.row != row {
			output_put(o, "</row>" if row >= 0 else "")
			row = c.row
			output_put(o, fmt.bprintf(line[:], "<row r=\"%i\">", row + 1))
		}
		cell_tell(s, e, c)
	}
	output_put(o, "</row></sheetData>" if row >= 0 else "</sheetData>")
}

// 18.3.1.4, with the type of 18.18.11
@(private="file")
cell_tell :: proc "contextless" (s: ^Sheet, e: ^Export, c: ^Record) {
	o := &e.out
	name: [formulas.REFERENCE_BYTES]u8
	output_put(o, "<c r=\"")
	output_put(o, string(name[:formulas.cell_write(name[:], c.at)]))
	if look := look_index(e, look_there(s, c)); look > 0 {
		line: [32]u8
		output_put(o, fmt.bprintf(line[:], "\" s=\"%i", look))
	}
	formula, why := "", Untold.None
	if c.is_formula {
		formula, why = formula_tell(s, s.tab, text_of(s, c.source)[1:], e.formula[:])
	}
	kind, text := c.kind, text_of(s, c.result) if c.kind == .Text else ""
	if why == .Unreadable {
		kind, text = .Text, text_of(s, c.source)
	}
	if formula == "" && kind == .Text {
		output_put(o, "\" t=\"inlineStr\"><is><t xml:space=\"preserve\">") // 18.3.1.53
		xml_put(o, text)
		output_put(o, "</t></is></c>")
		return
	}
	value := ""
	buffer: [formulas.FORMAT_BYTES]u8
	#partial switch kind {
	case .Number:  value = formulas.number_format(&buffer, c.number)
	case .Boolean:
		output_put(o, "\" t=\"b")
		value = "1" if c.number != 0 else "0"
	case .Text:    output_put(o, "\" t=\"str")
	case .Error: // others know none of a circle, and nobody has computed it there yet
		if code := formulas.error_code(c.error); formulas.error_read(code) != .None {
			output_put(o, "\" t=\"e")
			value = code
		}
	}
	if formula == "" && value == "" {
		output_put(o, "\"/>")
		return
	}
	output_put(o, "\">")
	if formula != "" {
		output_put(o, "<f>")
		xml_put(o, formula, escapes = false)
		output_put(o, "</f>")
	}
	if value != "" || kind == .Text {
		output_put(o, "<v>")
		if kind == .Text {
			xml_put(o, text)
		} else {
			output_put(o, value)
		}
		output_put(o, "</v>")
	}
	output_put(o, "</c>")
}

// -- Formulas. 18.17.2 --

@(private="file")
Teller :: struct {
	s:     ^Sheet,
	own:   ^Tab, // that the formula is on
	text:  string,
	at:    int,
	into:  []u8,
	count: int,
	why:   Untold,
}

// What a formula of this sheet, without its =, is in a workbook. Nothing if it cannot be told there.
formula_tell :: proc "contextless" (s: ^Sheet, own: ^Tab, text: string, into: []u8) -> (told: string, why: Untold) {
	if error, _ := formulas.formula_check(text); error != .None {
		return "", .Unreadable
	}
	t := Teller{s = s, own = own, text = text, into = into}
	if !tell_binary(&t) {
		return "", t.why
	}
	return string(into[:t.count]), .None
}

@(private="file")
tell :: proc "contextless" (t: ^Teller, text: string) -> bool {
	if t.count + len(text) > len(t.into) {
		t.why = .Long
		return false
	}
	t.count += copy(t.into[t.count:], text)
	return true
}

@(private="file")
tell_not :: proc "contextless" (t: ^Teller, why: Untold) -> bool {
	t.why = why
	return false
}

// The next character that is no space, or 0
@(private="file")
tell_next :: proc "contextless" (t: ^Teller) -> u8 {
	for t.at < len(t.text) && t.text[t.at] == ' ' {
		t.at += 1
	}
	return t.text[t.at] if t.at < len(t.text) else 0
}

// The text was read by calc before, so it is right, and not too deep for these to call each other. They have the grammar of
// formulas.evaluate, but which of two operators comes first only matters for a sign and a ^.
@(private="file")
tell_binary :: proc "contextless" (t: ^Teller) -> bool {
	for {
		tell_unary(t) or_return
		c := tell_next(t)
		switch c {
		case '+', '-', '*', '/', '&', '=', '<', '>':
		case: return true
		}
		length := 1
		if t.at + 1 < len(t.text) {
			second := t.text[t.at + 1]
			length = 2 if c == '<' && (second == '=' || second == '>') || c == '>' && second == '=' else 1
		}
		tell(t, t.text[t.at:][:length]) or_return
		t.at += length
	}
}

// -2^2 is -(2^2) here, and (-2)^2 there.
@(private="file")
tell_unary :: proc "contextless" (t: ^Teller) -> bool {
	for c := tell_next(t); c == '+' || c == '-'; c = tell_next(t) {
		tell(t, t.text[t.at:][:1]) or_return
		t.at += 1
		if next := tell_next(t); next == '+' || next == '-' {
			continue
		}
		return tell_apart(t, tell_power)
	}
	_, ok := tell_power(t)
	return ok
}

// Tells something, and puts parentheses around it if it has a ^ that nothing is around yet.
@(private="file")
tell_apart :: proc "contextless" (t: ^Teller, part: proc "contextless" (t: ^Teller) -> (has_power, ok: bool)) -> bool {
	first := t.count
	if has_power := part(t) or_return; !has_power {
		return true
	}
	tell(t, "()") or_return
	copy(t.into[first + 1:t.count - 1], t.into[first:t.count - 2])
	t.into[first] = '('
	t.into[t.count - 1] = ')'
	return true
}

// 2^3^2 is 2^(3^2) here, and (2^3)^2 there.
@(private="file")
tell_power :: proc "contextless" (t: ^Teller) -> (has_power, ok: bool) {
	tell_value(t) or_return
	for tell_next(t) == '%' {
		tell(t, "%") or_return
		t.at += 1
	}
	if tell_next(t) != '^' {
		return false, true
	}
	tell(t, "^") or_return
	t.at += 1
	if c := tell_next(t); c == '+' || c == '-' {
		return true, tell_unary(t)
	}
	return true, tell_apart(t, tell_power)
}

@(private="file")
is_letter :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9' || c | 0x20 >= 'a' && c | 0x20 <= 'z' || c == '_' || c == '$'
}

@(private="file")
tell_value :: proc "contextless" (t: ^Teller) -> bool {
	c := tell_next(t)
	switch {
	case c == '(':
		tell(t, "(") or_return
		t.at += 1
		tell_binary(t) or_return
		tell_next(t)
		t.at += 1
		return tell(t, ")")
	case c == '"': return tell_text(t)
	case c >= '0' && c <= '9' || c == '.': return tell_number(t)
	}
	if r, is_reference := formulas.reference_read(t.text[t.at:]); is_reference {
		first := t.at
		t.at += r.count
		if !r.is_broken && r.prefix > 0 {
			tab := tab_read(t.s, t.text, first, r, t.own)
			if tab == nil {
				return tell_not(t, .No_Sheet)
			}
			// Always in quotes, as which names need none is not the same everywhere
			tell(t, "'") or_return
			name := tab_name(tab)
			for i in 0 ..< len(name) {
				tell(t, "''" if name[i] == '\'' else name[i:][:1]) or_return
			}
			tell(t, "'!") or_return
		}
		buffer: [formulas.REFERENCE_BYTES]u8
		return tell(t, formulas.reference_write(&buffer, r)) // a cell outside of our sheets is #REF!, and could be one there
	}
	if c == '#' {
		code := formulas.error_code(formulas.error_read(t.text[t.at:]))
		t.at += len(code)
		return tell(t, code)
	}
	first := t.at
	for t.at < len(t.text) && is_letter(t.text[t.at]) {
		t.at += 1
	}
	name := t.text[first:t.at]
	tell(t, "_xlfn." if strings.equal_fold(name, "CONCAT") else "") or_return // it is newer than the format
	for i in 0 ..< len(name) {
		upper := [1]u8{name[i] - 0x20 if name[i] >= 'a' && name[i] <= 'z' else name[i]}
		tell(t, string(upper[:])) or_return
	}
	if tell_next(t) != '(' {
		return true // TRUE or FALSE
	}
	tell(t, "(") or_return
	t.at += 1
	arguments := 0
	for tell_next(t) != ')' {
		tell(t, "," if arguments > 0 else "") or_return
		tell_binary(t) or_return
		arguments += 1
		if c = tell_next(t); c == ',' || c == ';' {
			t.at += 1
		}
	}
	t.at += 1
	is_round := strings.equal_fold(name, "ROUND") || strings.equal_fold(name, "ROUNDUP") || strings.equal_fold(name, "ROUNDDOWN")
	return tell(t, ",0)" if is_round && arguments == 1 else ")") // which nobody can leave out there
}

@(private="file")
tell_text :: proc "contextless" (t: ^Teller) -> bool {
	first, characters := t.at, 0
	for t.at += 1; ; t.at += 1 {
		c := t.text[t.at]
		if c == '"' {
			if t.at + 1 == len(t.text) || t.text[t.at + 1] != '"' {
				break
			}
			t.at += 1
		}
		if c < ' ' && c != '\n' && c != '\t' {
			return tell_not(t, .Sign)
		}
		characters += 1 if c & 0xC0 != 0x80 else 0
	}
	t.at += 1
	if characters > LITERAL_MOST {
		return tell_not(t, .Long)
	}
	return tell(t, t.text[first:t.at])
}

@(private="file")
tell_number :: proc "contextless" (t: ^Teller) -> bool {
	text := t.text[t.at:]
	if len(text) > 1 && text[0] == '0' && text[1] | 0x20 >= 'b' && text[1] | 0x20 != 'e' { // 0x1F, 0b101 or 0o17
		count := 0
		for count < len(text) && is_letter(text[count]) {
			count += 1
		}
		none: formulas.Cells
		value, _, _ := formulas.evaluate(text[:count], {cells = &none})
		buffer: [formulas.FORMAT_BYTES]u8
		t.at += count
		return tell(t, formulas.number_format(&buffer, value.number))
	}
	digit :: proc "contextless" (text: string, at: int) -> bool {
		return at < len(text) && text[at] >= '0' && text[at] <= '9'
	}
	count := 0
	for digit(text, count) {
		count += 1
	}
	tell(t, text[:count] if count > 0 else "0") or_return
	if count < len(text) && text[count] == '.' {
		first := count
		for count += 1; digit(text, count); {
			count += 1
		}
		tell(t, text[first:count] if count > first + 1 else "") or_return
	}
	if count < len(text) && text[count] | 0x20 == 'e' {
		end := count + 1
		end += 1 if end < len(text) && (text[end] == '-' || text[end] == '+') else 0
		if digit(text, end) {
			for digit(text, end) {
				end += 1
			}
			tell(t, "E") or_return
			tell(t, text[count + 1:end]) or_return
			count = end
		}
	}
	t.at += count
	return true
}
