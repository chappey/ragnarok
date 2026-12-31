#+vet !unused-procedures
package lib_formulas

import "lib:strings"

// Names of cells in a formula, such as B2, $B2, B2:C9 and B:B, and finding them in one. In front of each can be the name of
// another sheet and a !, such as Costs!B2 or 'Year 2026'!B2:C9: in quotes if it has more than letters, digits, _ and dots,
// or begins with a digit, and then a ' in it stands twice. [spec:ecma-376-1#18.17.2.3]

COLUMNS_MOST :: 702 // up to ZZ. Our choice, as the next
ROWS_MOST    :: 1 << 18

Cell :: struct {
	column, row: i32, // from 0
}

// All from one corner to the other, both included. `first` is never behind `last`.
Range :: struct {
	first, last: Cell,
}

// The same on one of several sheets, which whoever has them counts
Area :: struct {
	using range: Range,
	tab:         i32,
}

// As it stands in a text. The $ in front of a column or row keeps it from moving when the formula is copied.
Reference :: struct {
	using cells:             Range, // in the order of the text, which can be the wrong one
	first_fixed, last_fixed: [2]bool, // the column, and the row
	is_range:                bool, // or else both are the same
	is_columns:              bool, // B:C, with no rows
	is_broken:               bool, // #REF!, or a cell outside of any sheet
	prefix:                  int, // bytes of the name of a sheet in front of it, with its quotes and the !
	count:                   int, // bytes, with those
}

BROKEN          :: "#REF!" // where a cell was that is deleted
REFERENCE_BYTES :: 32 // for any that reference_write makes

range_make :: proc "contextless" (a, b: Cell) -> Range {
	return {{min(a.column, b.column), min(a.row, b.row)}, {max(a.column, b.column), max(a.row, b.row)}}
}

range_has :: proc "contextless" (r: Range, c: Cell) -> bool {
	return c.column >= r.first.column && c.column <= r.last.column && c.row >= r.first.row && c.row <= r.last.row
}

range_size :: proc "contextless" (r: Range) -> (columns, rows: int) {
	return int(r.last.column - r.first.column) + 1, int(r.last.row - r.first.row) + 1
}

@(private)
is_word :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9' || c | 0x20 >= 'a' && c | 0x20 <= 'z' || c == '_' || c == '$'
}

// One corner. Without a row if none follows the column.
@(private)
corner_read :: proc "contextless" (text: string) -> (cell: Cell, fixed: [2]bool, count: int, has_row, is_outside: bool) {
	at := 0
	if at < len(text) && text[at] == '$' {
		fixed[0] = true
		at += 1
	}
	letters, column := 0, i32(0)
	for ; at < len(text) && text[at] | 0x20 >= 'a' && text[at] | 0x20 <= 'z' && text[at] >= 'A'; at += 1 {
		if letters += 1; letters <= 3 {
			column = column * 26 + i32(text[at] | 0x20 - 'a') + 1
		}
	}
	if letters == 0 {
		return
	}
	end := at
	if at < len(text) && text[at] == '$' {
		at += 1
	}
	row, first := i32(0), at
	for ; at < len(text) && text[at] >= '0' && text[at] <= '9'; at += 1 {
		row = min(row * 10 + i32(text[at] - '0'), ROWS_MOST + 1)
	}
	has_row = at > first
	is_outside = letters > 3 || column > COLUMNS_MOST || has_row && (row == 0 || row > ROWS_MOST)
	fixed[1] = has_row && first > end
	return {column - 1, row - 1 if has_row else 0}, fixed, at if has_row else end, has_row, is_outside
}

// The bytes of the name of a sheet that a text begins with, up to and with its !, or 0.
@(private)
prefix_read :: proc "contextless" (text: string) -> int {
	at := 0
	if len(text) > 0 && text[0] == '\'' {
		for at = 1; at < len(text) && (text[at] != '\'' || at + 1 < len(text) && text[at + 1] == '\''); {
			at += 2 if text[at] == '\'' else 1
		}
		return at + 2 if at > 1 && at + 1 < len(text) && text[at + 1] == '!' else 0
	}
	for at < len(text) && is_sheet_name(text[at], at) {
		at += 1
	}
	return at + 1 if at > 0 && at < len(text) && text[at] == '!' else 0
}

// Whether a name with that byte there can do without quotes
@(private)
is_sheet_name :: proc "contextless" (c: u8, at: int) -> bool {
	return c | 0x20 >= 'a' && c | 0x20 <= 'z' || c == '_' || c >= 0x80 || at > 0 && (c >= '0' && c <= '9' || c == '.')
}

// The next byte of a name out of such a prefix, for `for`
prefix_byte :: proc "contextless" (prefix: string, at: ^int) -> (c: u8, ok: bool) {
	is_quoted := prefix[0] == '\''
	at^ = max(at^, 1 if is_quoted else 0)
	if at^ >= len(prefix) - (2 if is_quoted else 1) {
		return
	}
	c = prefix[at^]
	at^ += 2 if is_quoted && c == '\'' else 1
	return c, true
}

// Bytes for a name of so many and what prefix_write adds
PREFIX_MORE :: 3

// The name of a sheet as it stands in front of a cell. `into` has room for twice the name and PREFIX_MORE.
prefix_write :: proc "contextless" (into: []u8, name: string) -> string {
	needs_quotes := false
	for i in 0 ..< len(name) {
		needs_quotes |= !is_sheet_name(name[i], i)
	}
	// Those that look like a cell, here or by R1C1, or like a value are only a name for us, but not for others
	letters := 0
	for letters < len(name) && name[letters] | 0x20 >= 'a' && name[letters] | 0x20 <= 'z' {
		letters += 1
	}
	digits := letters
	for digits < len(name) && (name[digits] >= '0' && name[digits] <= '9' || name[digits] | 0x20 == 'c') {
		digits += 1
	}
	needs_quotes |= digits == len(name) && letters <= 3 && letters < digits
	for word in ([5]string{"r", "c", "rc", "true", "false"}) {
		needs_quotes |= strings.equal_fold(name, word)
	}
	count := 0
	if needs_quotes {
		into[0], count = '\'', 1
	}
	for i in 0 ..< len(name) {
		if name[i] == '\'' {
			into[count] = '\''
			count += 1
		}
		into[count] = name[i]
		count += 1
	}
	if needs_quotes {
		into[count] = '\''
		count += 1
	}
	into[count] = '!'
	return string(into[:count + 1])
}

// The one that a text begins with. No name of a function is one.
reference_read :: proc "contextless" (text: string) -> (r: Reference, ok: bool) {
	prefix := prefix_read(text)
	r, ok = cells_read(text[prefix:])
	if ok {
		r.prefix = prefix
		r.count += prefix
	}
	return
}

@(private="file")
cells_read :: proc "contextless" (text: string) -> (r: Reference, ok: bool) {
	if len(text) >= len(BROKEN) && text[:len(BROKEN)] == BROKEN {
		return {is_broken = true, count = len(BROKEN)}, true
	}
	has_row, is_outside: bool
	r.first, r.first_fixed, r.count, has_row, is_outside = corner_read(text)
	if r.count == 0 {
		return
	}
	r.last, r.last_fixed, r.is_broken = r.first, r.first_fixed, is_outside
	if r.count < len(text) && text[r.count] == ':' {
		last, fixed, count, last_row, outside := corner_read(text[r.count + 1:])
		if count > 0 && last_row == has_row {
			r.last, r.last_fixed, r.is_range, r.is_columns = last, fixed, true, !has_row
			r.is_broken |= outside
			r.count += 1 + count
			if r.is_columns {
				r.last.row = ROWS_MOST - 1
			}
		}
	}
	if !has_row && !r.is_range || r.count < len(text) && (is_word(text[r.count]) || text[r.count] == '(') {
		return {}, false
	}
	return r, true
}

// The next one in a formula, from `at` on, and where it begins. Texts, numbers and other names are passed over.
reference_next :: proc "contextless" (text: string, at: ^int) -> (r: Reference, start: int, ok: bool) {
	for at^ < len(text) {
		start = at^
		c := text[start]
		switch {
		case c == '"':
			for at^ += 1; at^ < len(text) && text[at^] != '"'; {
				at^ += 1
			}
			at^ += 1
		case c >= '0' && c <= '9' || c == '.': // as the numbers of a formula, such as 1e-5
			for at^ < len(text) && (is_word(text[at^]) || text[at^] == '.') {
				at^ += 1
				if is_exponent := text[at^ - 1] | 0x20 == 'e'; is_exponent && at^ + 1 < len(text) && (text[at^] == '-' || text[at^] == '+') && text[at^ + 1] >= '0' && text[at^ + 1] <= '9' {
					at^ += 1
				}
			}
		case is_word(c) || c == '#' || c == '\'' || c >= 0x80:
			if r, ok = reference_read(text[start:]); ok {
				at^ += r.count
				return
			}
			for at^ += 1; at^ < len(text) && is_word(text[at^]); {
				at^ += 1
			}
		case: at^ += 1
		}
	}
	return
}

// The name of a column, such as AB.
column_write :: proc "contextless" (into: []u8, column: i32) -> int {
	if column < 26 {
		into[0] = u8('A' + column)
		return 1
	}
	into[0], into[1] = u8('A' + column / 26 - 1), u8('A' + column % 26)
	return 2
}

cell_write :: proc "contextless" (into: []u8, c: Cell, fixed := [2]bool{}, has_row := true) -> (count: int) {
	if fixed[0] {
		into[0], count = '$', 1
	}
	count += column_write(into[count:], c.column)
	if !has_row {
		return
	}
	if fixed[1] {
		into[count] = '$'
		count += 1
	}
	digits: [8]u8
	first := len(digits)
	for left := c.row + 1; left > 0 || first == len(digits); left /= 10 {
		first -= 1
		digits[first] = u8('0' + left % 10)
	}
	return count + copy(into[count:], digits[first:])
}

// Without the name of a sheet
reference_write :: proc "contextless" (buffer: ^[REFERENCE_BYTES]u8, r: Reference) -> string {
	if r.is_broken {
		return BROKEN
	}
	count := cell_write(buffer[:], r.first, r.first_fixed, !r.is_columns)
	if r.is_range {
		buffer[count] = ':'
		count += 1
		count += cell_write(buffer[count:], r.last, r.last_fixed, !r.is_columns)
	}
	return string(buffer[:count])
}

// Such as B2, or B2:C9 if there is more than one, for the user.
range_write :: proc "contextless" (buffer: ^[REFERENCE_BYTES]u8, r: Range) -> string {
	is_columns := r.first.row == 0 && r.last.row == ROWS_MOST - 1
	return reference_write(buffer, {cells = r, is_range = r.first != r.last, is_columns = is_columns})
}
