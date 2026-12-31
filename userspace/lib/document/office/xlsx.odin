#+vet !unused-procedures
package lib_office

import "lib:compress/zip"
import "lib:document/bundle"
import "lib:encoding/hex"
import "lib:encoding/xml"
import "lib:math"
import "lib:strconv"
import "lib:strings"
import "lib:text/utf8"

/*
Workbooks: ECMA-376-1, clause 18. The main part names the sheets (18.2), and each is a part of its own (18.3) whose cells
have their results beside the formulas. Texts that several cells share are in one table (18.4), and how a number looks is in
another part (18.8). A sheet is read while it is unpacked, so its length does not matter.

	workbook_open(&w, size, read, user_ptr, memory, watch)
	workbook_read(&w, 0, &me, take)      each cell with something in it
	workbook_close(&w)                   after an error too
*/
// [spec:ecma-376-1#18]

// Our choices, but for the last two
SHEETS_MOST   :: 256
NAMES_MOST    :: 1024 // of ranges. Others are unknown to formulas
FORMATS_MOST  :: 4096
STYLES_MOST   :: 1 << 16
KEPT_BYTES    :: 256 << 10 // names of sheets, parts, and ranges, and codes of formats
STRINGS_BYTES :: 32 << 20
STRINGS_MOST  :: 1 << 21
VALUE_BYTES   :: 128 << 10 // a cell has at most 32,767 characters
FORMULA_BYTES :: 32 << 10
WIDTHS_MOST   :: 1024
COLUMNS_MOST  :: 16384 // 18.17.5.1
ROWS_MOST     :: 1 << 20

Sheet :: struct {
	name, path: string,
	order:      int, // among all, also those without cells
	is_hidden:  bool,
}

// What stands for a range or a value in formulas. 18.2.5
Name :: struct {
	name, text: string,
	order:      int, // of the only sheet that knows it, or -1
}

// What is in the file and not in the cells. How often
Extra :: enum u8 {
	Macros,
	Objects, // of other programs
	Controls, // such as buttons
	Links, // to other workbooks. None is followed
	Charts,
	Pictures,
	Comments,
	Pivot_Tables,
	Merged, // ranges. What they show is in the first cell
	Hidden_Rows,
	Hidden_Columns,
	Rules, // that color cells by their value
	Checks, // of what may be typed
	Recovered, // the archive was damaged, and parts of it may be gone. 1 if so

	// Of texts only
	Changes, // that somebody was to look at. The text is as if all were taken
	Equations, // which are written in one line
	Foreign, // parts that are files of another kind
	Headers, // and footers
	Notes, // for which there was no room
}

Workbook :: struct {
	using file:     File,
	sheets:         [SHEETS_MOST]Sheet,
	sheet_count:    int,
	names:          [NAMES_MOST]Name,
	name_count:     int,
	formats:        [FORMATS_MOST]struct {
		id:   int,
		code: string,
	},
	format_count:   int,
	styles:         [STYLES_MOST]u16, // the id of the format of each
	style_count:    int,
	kept:           [KEPT_BYTES]u8,
	kept_count:     int,
	strings_path:   string,
	strings:        []u8,
	strings_used:   int,
	ends:           []u32, // of each in `strings`
	string_count:   int,
	is_1904:        bool, // days are counted from 1904 on. 18.17.4.1
	computes_anew:  bool, // the results in it are not to be believed
	open:           int, // the `order` of the sheet that was open
	wants_blank:    bool, // whoever reads it takes cells that have a format and nothing else, too
	extras:         [Extra]int, // the macros and links of the workbook, and the rest of the sheets that were read
	widths:         [WIDTHS_MOST]f32, // of the columns of the last sheet, in characters. 0 if the file does not say
	frozen:         [2]int, // its columns and rows that stay in sight
	value:          [VALUE_BYTES]u8,
	formula:        [FORMULA_BYTES]u8,
}

// 18.18.11
Cell_Kind :: enum u8 {
	Blank, // for a formula without a result, and with `wants_blank` for a format alone
	Number,
	Text,
	Boolean,
	Error,
	Date, // as text, by ISO 8601
}

// 18.18.6
Formula_Kind :: enum u8 {
	None,
	Normal,
	Shared, // the one of the cell that had a text and the same `group`, moved to here
	Array, // over several cells
	Table, // of what-if values
}

Cell :: struct {
	column, row:  int,
	kind:         Cell_Kind,
	number:       f64, // also of a Boolean
	text:         string, // of a Text, Error or Date, valid until the next cell
	style:        int,
	formula_kind: Formula_Kind,
	formula:      string, // without a =
	group:        int, // or -1
}

Cell_Take :: proc "contextless" (user_ptr: rawptr, c: ^Cell) -> bool

workbook_open :: proc "contextless" (w: ^Workbook, size: u64, read: zip.Read, user_ptr: rawptr, memory: Memory, watch: Watch = nil) -> Error {
	w.sheet_count, w.name_count, w.format_count, w.style_count, w.kept_count = 0, 0, 0, 0, 0
	w.strings, w.ends, w.strings_used, w.string_count, w.strings_path = nil, nil, 0, 0, ""
	w.is_1904, w.computes_anew, w.wants_blank, w.open, w.extras = false, false, false, 0, {}
	file_open(w, size, read, user_ptr, memory, watch) or_return
	w.extras[.Recovered] = int(w.is_recovered)
	main := main_path(w)
	if strings.ends_fold(main, ".bin") {
		return .Binary
	}
	styles_path := ""
	s, _ := relations_open(w, main)
	relations_index(w, s)
	for r in relation_next(&s) {
		switch r.type {
		case "sharedStrings": w.strings_path = path_keep(w, main, r)
		case "styles":        styles_path = path_keep(w, main, r)
		case "vbaProject":    w.extras[.Macros] += 1 // its type is of Microsoft, not of the standard
		case "externalLink":  w.extras[.Links] += 1
		}
	}
	main_read(w) or_return
	if styles_path != "" {
		styles_read(w, styles_path) or_return
	}
	return .None
}

workbook_close :: proc "contextless" (w: ^Workbook) {
	if w.strings != nil {
		w.memory.drop(w.strings)
	}
	if w.ends != nil {
		w.memory.drop(([^]u8)(raw_data(w.ends))[:len(w.ends) * size_of(u32)])
	}
	w.strings, w.ends = nil, nil
	file_close(w)
}

// -- The parts of the workbook --

@(private = "file")
keep :: proc "contextless" (w: ^Workbook, text: string, has_references := false) -> (kept: string, ok: bool) {
	first := w.kept_count
	t := xml.Token{text = text, is_raw = !has_references}
	text_put(w.kept[:], &w.kept_count, &t) or_return
	return string(w.kept[first:w.kept_count]), true
}

@(private = "file")
path_keep :: proc "contextless" (w: ^Workbook, from: string, r: Relation) -> string {
	buffer: [bundle.PATH_MOST]u8
	path, _ := target_path(w, from, r, buffer[:])
	kept, _ := keep(w, path)
	return kept
}

// A part that is needed as a whole
@(private)
part_read :: proc "contextless" (f: ^File, path: string) -> (s: xml.Scanner, error: Error) {
	text, state := bundle.load(f, path, f.loaded)
	switch state {
	case .Whole:
	case .Missing, .Damaged: error = .Damaged
	case .Cut:               error = .Too_Long
	}
	return {text = text}, error
}

// The sheets, the names, and what counts for all. 18.2.27
@(private = "file")
main_read :: proc "contextless" (w: ^Workbook) -> Error {
	s := part_read(w, main_path(w)) or_return
	is_first, in_name, order := true, false, 0
	for {
		t := xml.token_next(&s) or_break
		if !watch_token(w, &t) {
			return .Stopped
		}
		if in_name {
			name := &w.names[w.name_count - 1]
			if t.kind == .Text { // the pieces of it follow each other
				more, _ := keep(w, t.text, !t.is_raw)
				name.text = string(raw_data(name.text)[:len(name.text) + len(more)]) if name.text != "" else more
				continue
			}
			in_name = false
		}
		if t.kind != .Open {
			continue
		}
		if is_first {
			if t.name != "workbook" {
				return .Not_Workbook
			}
			is_first = false
		}
		switch t.name {
		case "workbookPr": w.is_1904 = is_on(t.attributes, "date1904") // 18.2.28
		case "workbookView": // 18.2.30. Of several windows the first counts
			if w.open == 0 {
				w.open, _ = number_of(t.attributes, "activeTab")
			}
		case "calcPr":     w.computes_anew = is_on(t.attributes, "fullCalcOnLoad") // 18.2.2
		case "sheet": // 18.2.19
			defer order += 1
			id := attribute_prefixed(t.attributes, "id")
			r, _, found := relation_of(w, id)
			if !found || r.type != "worksheet" {
				w.extras[.Charts] += 1 if found && r.type == "chartsheet" else 0
				continue
			}
			if w.sheet_count == SHEETS_MOST {
				return .Too_Many
			}
			sheet := Sheet{path = path_keep(w, main_path(w), r), order = order}
			name, _ := xml.attribute(t.attributes, "name")
			ok: bool
			if sheet.name, ok = keep(w, name, true); !ok {
				return .Too_Long
			}
			state, _ := xml.attribute(t.attributes, "state")
			sheet.is_hidden = state == "hidden" || state == "veryHidden" // 18.18.68
			w.sheets[w.sheet_count] = sheet
			w.sheet_count += 1
		case "definedName":
			name, _ := xml.attribute(t.attributes, "name")
			if t.is_empty || w.name_count == NAMES_MOST || xml.begins(name, "_xlnm.") {
				continue
			}
			kept, ok := keep(w, name, true)
			if !ok {
				continue
			}
			local, is_local := number_of(t.attributes, "localSheetId")
			w.names[w.name_count] = {name = kept, order = local if is_local else -1}
			w.name_count += 1
			in_name = true
		}
	}
	if is_first {
		return .Damaged
	}
	return .None if w.sheet_count > 0 else .No_Sheets
}

// The codes of formats, and which one each style has. 18.8.10, 18.8.30, 18.8.45
@(private = "file")
styles_read :: proc "contextless" (w: ^Workbook, path: string) -> Error {
	s := part_read(w, path) or_return
	in_cells := false
	for {
		t := xml.token_next(&s) or_break
		if !watch_token(w, &t) {
			return .Stopped
		}
		if t.name == "cellXfs" {
			in_cells = t.kind == .Open && !t.is_empty
		}
		if t.kind != .Open {
			continue
		}
		switch t.name {
		case "numFmt":
			id, ok := number_of(t.attributes, "numFmtId")
			code, _ := xml.attribute(t.attributes, "formatCode")
			if !ok || w.format_count == FORMATS_MOST {
				continue
			}
			kept, has_room := keep(w, code, true)
			if !has_room {
				return .Too_Long
			}
			w.formats[w.format_count] = {id, kept}
			w.format_count += 1
		case "xf":
			if in_cells && w.style_count < STYLES_MOST {
				id, _ := number_of(t.attributes, "numFmtId")
				w.styles[w.style_count] = u16(min(id, int(max(u16))))
				w.style_count += 1
			}
		}
	}
	return .None
}

// The code of a format. Those of the first ids are not in the file: 18.8.30, "All Languages". "" is General.
format_code :: proc "contextless" (w: ^Workbook, id: int) -> string {
	for f in w.formats[:w.format_count] {
		if f.id == id {
			return f.code
		}
	}
	switch id {
	case 1:  return "0"
	case 2:  return "0.00"
	case 3:  return "#,##0"
	case 4:  return "#,##0.00"
	case 9:  return "0%"
	case 10: return "0.00%"
	case 11: return "0.00E+00"
	case 12: return "# ?/?"
	case 13: return "# ??/??"
	case 14: return "mm-dd-yy"
	case 15: return "d-mmm-yy"
	case 16: return "d-mmm"
	case 17: return "mmm-yy"
	case 18: return "h:mm AM/PM"
	case 19: return "h:mm:ss AM/PM"
	case 20: return "h:mm"
	case 21: return "h:mm:ss"
	case 22: return "m/d/yy h:mm"
	case 37, 38: return "#,##0 ;(#,##0)"
	case 39, 40: return "#,##0.00;(#,##0.00)"
	case 45: return "mm:ss"
	case 46: return "[h]:mm:ss"
	case 47: return "mmss.0"
	case 48: return "##0.0E+0"
	case 49: return "@"
	case 27 ..= 31, 36, 50 ..= 54, 57, 58: return "yyyy-mm-dd" // some date in each of the languages that have them
	case 32 ..= 35, 55, 56: return "h:mm"
	}
	return ""
}

// -- Texts that cells share. 18.4 --

@(private = "file")
strings_read :: proc "contextless" (w: ^Workbook) -> Error {
	if w.strings != nil || w.strings_path == "" {
		return .None
	}
	entry, ok := bundle.find(w, w.strings_path)
	if !ok {
		return .Damaged
	}
	// Without its tags it can only be shorter, and of the ones without a text there can be no more than fit into it
	if entry.size > 4 * STRINGS_BYTES {
		return .Strings
	}
	if w.strings = w.memory.take(clamp(int(entry.size), 1, STRINGS_BYTES)); w.strings == nil {
		return .Memory
	}
	Reader :: struct {
		w:       ^Workbook,
		is_text: bool,
		hints:   bool, // how to say it, which is no part of it. 18.4.6
		error:   Error,
	}
	r := Reader{w = w}
	state := bundle.tokens(w, w.strings_path, w.window, proc "contextless" (user_ptr: rawptr, t: ^xml.Token) -> bool {
		r := (^Reader)(user_ptr)
		w := r.w
		if !watch_token(w, t) {
			r.error = .Stopped
			return false
		}
		if t.kind == .Text {
			if r.is_text && !text_put(w.strings, &w.strings_used, t) {
				r.error = .Strings
				return false
			}
			return true
		}
		switch t.name {
		case "t":   r.is_text = t.kind == .Open && !t.is_empty && !r.hints
		case "rPh": r.hints = t.kind == .Open && !t.is_empty
		case "si":
			if t.kind == .Open && !t.is_empty {
				return true
			}
			first := int(w.ends[w.string_count - 1]) if w.string_count > 0 else 0
			w.strings_used = first + escapes_read(w.strings[first:w.strings_used])
			if w.string_count == len(w.ends) {
				r.error = ends_grow(w)
				if r.error != .None {
					return false
				}
			}
			w.ends[w.string_count] = u32(w.strings_used)
			w.string_count += 1
		}
		return true
	}, &r)
	return part_error(state, r.error)
}

@(private = "file")
ends_grow :: proc "contextless" (w: ^Workbook) -> Error {
	if len(w.ends) == STRINGS_MOST {
		return .Strings
	}
	count := max(2 * len(w.ends), 4096)
	bytes := w.memory.take(count * size_of(u32))
	if bytes == nil {
		return .Memory
	}
	ends := ([^]u32)(raw_data(bytes))[:count]
	copy(ends, w.ends)
	if w.ends != nil {
		w.memory.drop(([^]u8)(raw_data(w.ends))[:len(w.ends) * size_of(u32)])
	}
	w.ends = ends
	return .None
}

@(private = "file")
part_error :: proc "contextless" (state: bundle.State, said: Error) -> Error {
	switch {
	case said != .None:    return said
	case state == .Whole:  return .None
	case state == .Cut:    return .Too_Long
	}
	return .Damaged
}

// Characters that XML cannot have are written as _x0008_, and a _ in front of such letters as _x005F_. 22.9.2.19. Returns
// how long the text is without them. Of those that show nothing only tabs and line breaks stay.
@(private = "file")
escapes_read :: proc "contextless" (text: []u8) -> (count: int) {
	for i := 0; i < len(text); {
		if text[i] == '_' && i + 7 <= len(text) && text[i + 1] == 'x' && text[i + 6] == '_' {
			value := rune(0)
			for c in text[i + 2:][:4] {
				digit := hex.digit_value(c)
				value = value << 4 | rune(digit) if value >= 0 && digit < 16 else -1
			}
			if value >= 0 && (value < 0xD800 || value > 0xDFFF) {
				i += 7
				if value >= ' ' || value == '\n' || value == '\t' {
					bytes, size := utf8.encode_rune(value)
					count += copy(text[count:], bytes[:size])
				}
				continue
			}
		}
		text[count] = text[i]
		count += 1
		i += 1
	}
	return
}

// -- Cells. 18.3 --

@(private = "file")
Reader :: struct {
	w:           ^Workbook,
	take:        Cell_Take,
	user_ptr:    rawptr,
	row, column: int, // of the last cell
	cell:        Cell,
	type:        string, // of the open cell, from TYPES
	in_cell:     bool,
	hints:       bool,
	into:        enum u8 {Nothing, Value, Formula},
	value:       int, // bytes
	formula:     int,
	error:       Error,
}

// Hands out the cells of a sheet that have a value or a formula, in the order of the file.
workbook_read :: proc "contextless" (w: ^Workbook, index: int, user_ptr: rawptr, take: Cell_Take) -> Error {
	strings_read(w) or_return
	w.widths, w.frozen = {}, {}
	r := Reader{w = w, take = take, user_ptr = user_ptr, row = -1, column = -1}
	path := w.sheets[index].path
	state := bundle.tokens(w, path, w.window, proc "contextless" (user_ptr: rawptr, t: ^xml.Token) -> bool {
		r := (^Reader)(user_ptr)
		r.error = token_take(r, t) if watch_token(r.w, t) else .Stopped
		return r.error == .None
	}, &r)
	part_error(state, r.error) or_return
	extras_count(w, path)
	return .None
}

@(private = "file")
token_take :: proc "contextless" (r: ^Reader, t: ^xml.Token) -> Error {
	w := r.w
	if t.kind == .Text {
		switch r.into {
		case .Nothing:
		case .Value:   return .None if text_put(w.value[:], &r.value, t) else .Damaged
		case .Formula: return .None if text_put(w.formula[:], &r.formula, t) else .Damaged
		}
		return .None
	}
	if t.kind == .Close {
		r.into = .Nothing
		switch t.name {
		case "c":   return cell_end(r) if r.in_cell else .None
		case "rPh": r.hints = false
		}
		return .None
	}
	switch t.name {
	case "row": // 18.3.1.73
		number, ok := number_of(t.attributes, "r")
		r.row, r.column = number - 1 if ok else r.row + 1, -1
		if r.row < 0 || r.row >= ROWS_MOST {
			return .Damaged
		}
		w.extras[.Hidden_Rows] += 1 if is_on(t.attributes, "hidden") else 0
	case "c": // 18.3.1.4
		r.column += 1
		if place, has_place := xml.attribute(t.attributes, "r"); has_place {
			ok: bool
			if r.column, r.row, ok = place_read(place); !ok {
				return .Damaged
			}
		}
		if r.column >= COLUMNS_MOST || r.row < 0 {
			return .Damaged
		}
		r.cell = {column = r.column, row = r.row, group = -1}
		r.cell.style, _ = number_of(t.attributes, "s")
		type, _ := xml.attribute(t.attributes, "t")
		r.type = "n"
		@(static, rodata) TYPES := [?]string{"s", "str", "inlineStr", "b", "e", "d"}
		for known in TYPES { // the one of the token goes away
			r.type = known if type == known else r.type
		}
		r.value, r.formula, r.hints, r.into = 0, 0, false, .Nothing
		r.in_cell = !t.is_empty || w.wants_blank
		if t.is_empty && r.in_cell {
			return cell_end(r)
		}
	case "v": r.into = .Value if r.in_cell && !t.is_empty else .Nothing
	case "t": r.into = .Value if r.in_cell && !t.is_empty && !r.hints else .Nothing // 18.3.1.53
	case "rPh": r.hints = !t.is_empty
	case "f": // 18.3.1.40
		if !r.in_cell {
			return .None
		}
		r.into = .Formula if !t.is_empty else .Nothing
		type, _ := xml.attribute(t.attributes, "t")
		switch type {
		case "shared":
			r.cell.formula_kind = .Shared
			if group, ok := number_of(t.attributes, "si"); ok {
				r.cell.group = group
			}
		case "array":     r.cell.formula_kind = .Array
		case "dataTable": r.cell.formula_kind = .Table
		case:             r.cell.formula_kind = .Normal
		}
	case "col": // 18.3.1.13
		first, _ := number_of(t.attributes, "min")
		last, _ := number_of(t.attributes, "max")
		if first < 1 || last < first {
			return .None
		}
		if is_on(t.attributes, "hidden") {
			w.extras[.Hidden_Columns] += last - first + 1 if last < COLUMNS_MOST else 0 // or it hides all that is not used
			return .None
		}
		text, _ := xml.attribute(t.attributes, "width")
		if width, ok := number_read(text); ok {
			for i in first - 1 ..< min(last, WIDTHS_MOST) {
				w.widths[i] = f32(clamp(width, 0, 255))
			}
		}
	case "pane": // 18.3.1.66
		state, _ := xml.attribute(t.attributes, "state")
		if state != "frozen" && state != "frozenSplit" {
			return .None
		}
		for key, i in ([2]string{"xSplit", "ySplit"}) {
			text, _ := xml.attribute(t.attributes, key)
			lines, _ := number_read(text)
			w.frozen[i] = int(clamp(lines, 0, ROWS_MOST))
		}
	case "mergeCell":             w.extras[.Merged] += 1
	case "conditionalFormatting": w.extras[.Rules] += 1
	case "dataValidation":        w.extras[.Checks] += 1
	}
	return .None
}

@(private = "file")
cell_end :: proc "contextless" (r: ^Reader) -> Error {
	w := r.w
	r.in_cell = false
	c := &r.cell
	c.formula = string(w.formula[:r.formula])
	value := string(w.value[:r.value])
	switch r.type { // 18.18.11
	case "s":
		index, ok := number_read(value)
		if value == "" {
			break
		}
		if !ok || index < 0 || index >= f64(w.string_count) {
			return .Damaged
		}
		at := int(index)
		first := w.ends[at - 1] if at > 0 else 0
		c.kind, c.text = .Text, string(w.strings[first:w.ends[at]])
	case "str", "inlineStr": c.kind, c.text = .Text, string(w.value[:escapes_read(w.value[:r.value])])
	case "b":
		c.kind = .Boolean if value != "" else .Blank
		c.number = 1 if value == "1" || value == "true" else 0
	case "e": c.kind, c.text = .Error, value
	case "d": c.kind, c.text = .Date, value
	case:
		if value == "" {
			break
		}
		ok: bool
		if c.number, ok = number_read(value); !ok {
			return .Damaged
		}
		c.kind = .Number
	}
	if c.formula_kind != .None && c.formula == "" && c.group < 0 {
		c.formula_kind = .None
	}
	if c.kind == .Blank && c.formula_kind == .None {
		if !w.wants_blank || c.style >= w.style_count || w.styles[c.style] == 0 {
			return .None
		}
	}
	if c.kind == .Text && c.text == "" && c.formula_kind == .None {
		return .None
	}
	return .None if r.take(r.user_ptr, c) else .Stopped
}

// Such as C6. 18.18.7
place_read :: proc "contextless" (text: string) -> (column, row: int, ok: bool) {
	at := 0
	for ; at < len(text) && at < 3 && text[at] >= 'A' && text[at] <= 'Z'; at += 1 {
		column = column * 26 + int(text[at] - 'A') + 1
	}
	digits := text[at:]
	if at == 0 || digits == "" || len(digits) > 7 {
		return
	}
	for i in 0 ..< len(digits) {
		if digits[i] < '0' || digits[i] > '9' {
			return
		}
		row = row * 10 + int(digits[i] - '0')
	}
	return column - 1, row - 1, column <= COLUMNS_MOST && row >= 1 && row <= ROWS_MOST
}

// A number as programs write them: 1, -0.25, 2.5E-3
number_read :: proc "contextless" (text: string) -> (number: f64, ok: bool) {
	at := 0
	minus := false
	for ; at < len(text) && (text[at] == ' ' || text[at] == '-' || text[at] == '+'); at += 1 {
		minus |= text[at] == '-'
	}
	digits, exponent, count, is_behind := u64(0), 0, 0, false
	for ; at < len(text); at += 1 {
		c := text[at]
		if c == '.' && !is_behind {
			is_behind = true
			continue
		}
		if c < '0' || c > '9' {
			break
		}
		count += 1
		if digits < 1e17 { // more of them change nothing
			digits = digits * 10 + u64(c - '0')
			exponent -= 1 if is_behind else 0
		} else if !is_behind {
			exponent += 1
		}
	}
	if count == 0 {
		return
	}
	if at < len(text) && (text[at] == 'e' || text[at] == 'E') {
		at += 1
		below := at < len(text) && text[at] == '-'
		if at < len(text) && (text[at] == '-' || text[at] == '+') {
			at += 1
		}
		size, read := strconv.read_u64(text[at:])
		if read == 0 {
			return
		}
		at += read
		exponent += int(min(size, 9999)) * (-1 if below else 1)
	}
	for at < len(text) && strings.is_space(text[at]) {
		at += 1
	}
	number = math.from_decimal(digits, exponent)
	return -number if minus else number, at == len(text) && number <= max(f64)
}

// What stands on the sheet but in no cell. It is named by the parts beside it.
@(private = "file")
extras_count :: proc "contextless" (w: ^Workbook, path: string) {
	buffer: [bundle.PATH_MOST]u8
	drawing := ""
	s, _ := relations_open(w, path)
	for r in relation_next(&s) {
		switch r.type {
		case "comments":            w.extras[.Comments] += 1
		case "pivotTable":          w.extras[.Pivot_Tables] += 1
		case "oleObject", "package": w.extras[.Objects] += 1
		case "control":             w.extras[.Controls] += 1
		case "drawing":
			if drawing == "" {
				drawing, _ = target_path(w, path, r, buffer[:])
			}
		}
	}
	if drawing == "" {
		return
	}
	s, _ = relations_open(w, drawing)
	for r in relation_next(&s) {
		switch r.type {
		case "chart", "chartEx", "diagramData": w.extras[.Charts] += 1
		case "image":                           w.extras[.Pictures] += 1
		}
	}
}