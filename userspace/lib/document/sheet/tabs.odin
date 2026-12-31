#+vet !unused-procedures
package lib_sheet

import "lib:document/formulas"
import "lib:fmt"
import "lib:strings"
import "lib:text/utf8"

/*
Several sheets in one file. All cells are in one store with one graph and one list of changes, and each knows which sheet it is
on, so a formula can read another one, a circle can go through several, and undo takes back what was done to any of them. What
there is besides cells is in a Tab. `tab` of a Sheet is the open one, which all that takes no other means.

A Tab stays at its place in `tabs` for as long as it is there, and `list` has the order that the user sees. One that is not in
the list is blank. A formula has the name of the sheet that it reads as it was typed. If there is none of that name, it is an
error until there is one: so a formula that has lost its sheet says which, and nothing but the cells of a sheet has to come back
when its deletion is undone.
*/

TABS_MOST       :: 64 // our choice
NAME_UNITS_MOST :: 31 // of UTF-16, as Excel counts them
NAME_BYTES      :: 3 * NAME_UNITS_MOST // that so many units can have in UTF-8
PREFIX_BYTES    :: 2 * NAME_BYTES + formulas.PREFIX_MORE // for formulas.prefix_write
FIRST_NAME      :: "Sheet1" // of a sheet that nobody has named

Tab :: struct {
	index:          u8, // in `tabs`
	name_bytes:     [NAME_BYTES]u8,
	name_count:     int,
	rows:           Room(u16), // how many cells of each are not blank. Only as long as was needed
	columns:        [formulas.COLUMNS_MOST]u32, // the same
	row_end:        int, // no row from here on has any
	column_end:     int,
	filled:         int, // all of those
	formula_count:  int,
	widths:         [formulas.COLUMNS_MOST]u8, // 0: WIDTH
	using settings: Settings,
}

Tab_List :: struct {
	order: [TABS_MOST]u8,
	count: int,
}

// What is wrong with a name. The first ones are what [spec:ecma-376-1#18.17.2.3] and [spec:ecma-376-1#18.2.19] have,
// and the others are of Excel, which
// would not open a workbook with such a sheet.
Name_Fault :: enum u8 {
	None,
	Sign, // one that a formula could not have
	Quote, // at an end
	Taken,
	Blank,
	Long,
	History,
}

tab_name :: proc "contextless" (t: ^Tab) -> string {
	return string(t.name_bytes[:t.name_count])
}

// The sheet at a place in the list
tab_at :: proc "contextless" (s: ^Sheet, place: int) -> ^Tab {
	return &s.tabs[s.list.order[clamp(place, 0, s.list.count - 1)]]
}

tab_place :: proc "contextless" (s: ^Sheet, t: ^Tab) -> int {
	for index, place in s.list.order[:s.list.count] {
		if index == t.index {
			return place
		}
	}
	return -1
}

// Whether there is one sheet that nobody has named, so that its name is nothing to show
is_only :: proc "contextless" (s: ^Sheet) -> bool {
	return s.list.count == 1 && tab_name(tab_at(s, 0)) == FIRST_NAME
}

// Opens another one.
tab_open :: proc "contextless" (s: ^Sheet, t: ^Tab) {
	if s.tab != t {
		s.tab = t
		s.revision += 1 // what others keep of the open one is of another now
	}
}

// -- Names --

// A letter in lower case, for the alphabets of Europe. The others with cases are rare enough. Our choice
@(private="file")
lower :: proc "contextless" (c: rune) -> rune {
	switch c {
	case 'A' ..= 'Z':              return c + 32
	case 0xC0 ..= 0xD6, 0xD8 ..= 0xDE: return c + 32
	case 0x100 ..= 0x137, 0x14A ..= 0x177: return c | 1
	case 0x139 ..= 0x148, 0x179 ..= 0x17E: return c + 1 if c & 1 != 0 else c
	case 0x178:                    return 0xFF
	case 0x391 ..= 0x3A9:          return c + 32
	case 0x410 ..= 0x42F:          return c + 32
	case 0x400 ..= 0x40F:          return c + 80
	}
	return c
}

@(private)
names_equal :: proc "contextless" (a, b: string) -> bool {
	x, y := a, b
	for len(x) > 0 && len(y) > 0 {
		c, c_count := utf8.decode_rune(transmute([]u8)x)
		d, d_count := utf8.decode_rune(transmute([]u8)y)
		if c_count == 0 || d_count == 0 || lower(c) != lower(d) {
			return false
		}
		x, y = x[c_count:], y[d_count:]
	}
	return x == y
}

tab_find :: proc "contextless" (s: ^Sheet, name: string) -> ^Tab {
	for index in s.list.order[:s.list.count] {
		if t := &s.tabs[index]; names_equal(tab_name(t), name) {
			return t
		}
	}
	return nil
}

// The name in a formulas.Reference.prefix. Nothing if it is longer than any can be.
prefix_name :: proc "contextless" (prefix: string, into: ^[NAME_BYTES]u8) -> string {
	count, at := 0, 0
	for c in formulas.prefix_byte(prefix, &at) {
		if count == len(into) {
			return ""
		}
		into[count] = c
		count += 1
	}
	return string(into[:count])
}

@(private)
tab_of_prefix :: proc "contextless" (s: ^Sheet, prefix: string) -> ^Tab {
	name: [NAME_BYTES]u8
	return tab_find(s, prefix_name(prefix, &name))
}

// The sheet that a name in a formula is on. Nil if it is not there.
tab_read :: proc "contextless" (s: ^Sheet, formula: string, start: int, r: formulas.Reference, own: ^Tab) -> ^Tab {
	return own if r.prefix == 0 else tab_of_prefix(s, formula[start:][:r.prefix])
}

// `own` is the one that has or gets the name, if it is there already.
name_check :: proc "contextless" (s: ^Sheet, name: string, own: ^Tab = nil) -> Name_Fault {
	units, blank := 0, true
	for at := 0; at < len(name); {
		c, count := utf8.decode_rune((transmute([]u8)name)[at:])
		switch {
		case count == 0 || c < ' ' || c == 0x7F: return .Sign
		case c == '[' || c == ']' || c == ':' || c == '*' || c == '?' || c == '/' || c == '\\': return .Sign
		}
		blank &&= c == ' ' || c == 0xA0
		units += 2 if c > 0xFFFF else 1
		at += count
	}
	switch {
	case blank:                                         return .Blank
	case units > NAME_UNITS_MOST:                       return .Long
	case name[0] == '\'' || name[len(name) - 1] == '\'': return .Quote
	case strings.equal_fold(name, "History"):               return .History
	}
	if other := tab_find(s, name); other != nil && other != own {
		return .Taken
	}
	return .None
}

name_fault_text :: proc "contextless" (fault: Name_Fault) -> string {
	switch fault {
	case .None:    return ""
	case .Sign:    return "A name cannot have any of [ ] : * ? / \\"
	case .Quote:   return "A name cannot begin or end with a '"
	case .Taken:   return "Another sheet has that name"
	case .Blank:   return "A sheet needs a name"
	case .Long:    return "A name has at most 31 characters"
	case .History: return "Excel keeps that name for itself"
	}
	return ""
}

// The next name like Sheet2 that is free
name_next :: proc "contextless" (s: ^Sheet, into: ^[NAME_BYTES]u8) -> string {
	for number := s.list.count + 1; ; number += 1 {
		if name := fmt.bprintf(into[:], "Sheet%i", number); tab_find(s, name) == nil {
			return name
		}
	}
}

// A name that is allowed, as close to the wanted one as it gets. `is_other` if it is not that one.
name_make :: proc "contextless" (s: ^Sheet, wanted: string, into: ^[NAME_BYTES]u8) -> (name: string, is_other: bool) {
	if name_check(s, wanted) == .None {
		return string(into[:copy(into[:], wanted)]), false
	}
	kept: [NAME_BYTES]u8
	count, units := 0, 0
	for at := 0; at < len(wanted); {
		c, size := utf8.decode_rune((transmute([]u8)wanted)[at:])
		part := wanted[at:][:max(size, 1)]
		at += len(part)
		if size == 0 || c < ' ' || c == 0x7F || c == '[' || c == ']' || c == ':' || c == '*' || c == '?' || c == '/' || c == '\\' || c == '\'' && units == 0 {
			part = "_"
		}
		if units += 2 if c > 0xFFFF && size > 0 else 1; units > NAME_UNITS_MOST {
			break
		}
		count += copy(kept[count:], part)
	}
	if count > 0 && kept[count - 1] == '\'' {
		kept[count - 1] = '_'
	}
	for number := 1; ; number += 1 {
		end: [8]u8
		tail := fmt.bprintf(end[:], " %i", number) if number > 1 else ""
		base := string(kept[:count])
		for base != "" && name_units(base) + len(tail) > NAME_UNITS_MOST {
			last := len(base) - 1
			for last > 0 && base[last] & 0xC0 == 0x80 {
				last -= 1
			}
			base = base[:last]
		}
		size := copy(into[:], base)
		name = string(into[:size + copy(into[size:], tail)])
		fault := name_check(s, name)
		if fault == .None {
			return name, true
		}
		if fault == .Blank || number > 2 * TABS_MOST {
			return name_next(s, into), true
		}
	}
}

@(private="file")
name_units :: proc "contextless" (name: string) -> (units: int) {
	for i in 0 ..< len(name) {
		units += 0 if name[i] & 0xC0 == 0x80 else 2 if name[i] >= 0xF0 else 1
	}
	return
}

// -- Within a step. All are false once one thing had no room --

// A blank sheet at a place in the list, which is open then. The name has to be allowed.
tab_add :: proc "contextless" (s: ^Sheet, name: string, place: int) -> bool {
	if s.has_failed {
		return false
	}
	if s.list.count == TABS_MOST {
		s.has_failed = true
		return refuse(s, .Tabs)
	}
	t := tab_free(s)
	name_set(s, t, name) or_return
	list := s.list
	to := clamp(place, 0, list.count)
	copy(list.order[to + 1:], s.list.order[to:s.list.count])
	list.order[to] = t.index
	list.count += 1
	list_set(s, list) or_return
	s.tab = t
	return true
}

// One that is not in the list
@(private)
tab_free :: proc "contextless" (s: ^Sheet) -> ^Tab {
	for &t in s.tabs {
		if tab_place(s, &t) < 0 {
			return &t
		}
	}
	return nil
}

// Another name, which has to be allowed, for a sheet and in all formulas that read it
tab_rename :: proc "contextless" (s: ^Sheet, t: ^Tab, name: string) -> bool {
	if s.has_failed || tab_name(t) == name {
		return !s.has_failed
	}
	old := t.name_bytes
	rule := Rule{kind = .Rename, tab = t.index, name = string(old[:t.name_count])}
	name_set(s, t, name) or_return
	return formulas_rewrite(s, rule)
}

// Not the last one. The one beside it is open then, if it was.
tab_delete :: proc "contextless" (s: ^Sheet, t: ^Tab) -> bool {
	if s.has_failed || s.list.count == 1 {
		return !s.has_failed
	}
	open := s.tab
	s.tab = t
	range_clear(s, lines_range(.Rows, 0, formulas.ROWS_MOST), formats = true) or_return
	widths_clear(s, 0, formulas.COLUMNS_MOST) or_return
	settings_set(s, {}) or_return
	place := tab_place(s, t)
	list := s.list
	copy(list.order[place:], s.list.order[place + 1:s.list.count])
	list.count -= 1
	list_set(s, list) or_return
	s.tab = open if open != t else tab_at(s, place)
	return true
}

tab_move :: proc "contextless" (s: ^Sheet, t: ^Tab, place: int) -> bool {
	from, to := tab_place(s, t), clamp(place, 0, s.list.count - 1)
	if s.has_failed || from == to {
		return !s.has_failed
	}
	list := s.list
	copy(list.order[from:], s.list.order[from + 1:s.list.count])
	copy(list.order[to + 1:s.list.count], list.order[to:s.list.count - 1])
	list.order[to] = t.index
	return list_set(s, list)
}

// Formulas that name a sheet may find another one now, or none.
@(private)
names_changed :: proc "contextless" (s: ^Sheet) {
	for &c in s.cells.items[:s.cells.count] {
		if c.row < 0 || !c.is_formula {
			continue
		}
		source := text_of(s, c.source)
		for i in 0 ..< len(source) {
			if source[i] == '!' {
				graph_stale(s)
				return
			}
		}
	}
}

// The first one, without a name of its own, and no other
@(private)
tabs_clear :: proc "contextless" (s: ^Sheet) {
	for &t, i in s.tabs {
		tab_clear(s, &t, drops = i > 0)
	}
	s.tab = &s.tabs[0]
	s.list = {count = 1}
	s.tab.name_count = copy(s.tab.name_bytes[:], FIRST_NAME)
}

// As a sheet with nothing in it. Its memory stays, but for the rows if `drops`.
@(private)
tab_clear :: proc "contextless" (s: ^Sheet, t: ^Tab, drops: bool) {
	for &count in t.rows.items[:t.row_end] {
		count = 0
	}
	if drops {
		room_drop(s, &t.rows)
		t.rows.count = 0
	}
	t.columns, t.widths, t.settings = {}, {}, {}
	t.row_end, t.column_end, t.filled, t.formula_count = 0, 0, 0, 0
}

// Room to count the cells of so many rows
@(private)
rows_room :: proc "contextless" (s: ^Sheet, t: ^Tab, end: int) -> bool {
	if end <= len(t.rows.items) {
		return true
	}
	t.rows.count = len(t.rows.items)
	room_make(s, &t.rows, end - t.rows.count, formulas.ROWS_MOST) or_return
	t.rows.count = len(t.rows.items)
	return true
}
