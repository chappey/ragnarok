#+vet !unused-procedures
package lib_sheet

import "lib:calc"

/*
Sheets of cells with texts, numbers, dates and formulas. Nothing here makes a system call: memory comes from whoever has
them, and files are bytes. A Sheet can have several, of which tabs.odin has the names and the order; one is open, and all that
says nothing else is about that one.

Only cells with something in them take room. A table finds each by its place, and graph.odin knows which formulas read
it. All changes go through change.odin, which can take them back, also halfway if there is no room for the rest of one.

Files: this one has the store, graph.odin the order in which formulas are computed, change.odin what a user does and
undoes, show.odin what a cell looks like, csv.odin and file.odin the two formats of files. Services 80
*/

CELLS_MOST     :: 1 << 18 // our choice, as all of these. They are what fits into the 128 MiB of a program
TEXTS_MOST     :: 24 << 20 // bytes, of all cells together
TEXTS_SPARE    :: 1 << 20 // more, so that a full sheet is not copied for each change
CELL_TEXT_MOST :: 32767 // of one, as elsewhere
WIDTH          :: 10 // characters of a column that nobody has set
WIDTH_MOST     :: 120
WORK_AT_ONCE   :: 20_000

// All memory of a sheet comes from here. `take` gives zeroes, or nil if there is none.
Memory :: struct {
	take: proc "contextless" (bytes: int) -> []u8,
	drop: proc "contextless" (part: []u8),
}

// An array that doubles when it is full
Room :: struct($T: typeid) {
	items: []T,
	count: int,
}

// Why something was not done
Refusal :: enum u8 {
	None,
	Memory,
	Cells, // more than CELLS_MOST
	Texts, // the same for TEXTS_MOST
	Long, // one text is
	References, // too many of them in all formulas
	Outside, // it would leave the sheet
	History, // too much to be taken back
	Waiting, // it needs results that are still to come
	Tabs, // more than TABS_MOST
}

Text :: struct {
	first, count: u32, // in `texts`
}

Record :: struct {
	using at:      calc.Cell, // with a row below 0 if the record is free
	tab:           u8, // the index of its sheet
	number:        f64,
	source:        Text, // as it was typed
	result:        Text, // if that is a text
	kind:          calc.Kind,
	look:          calc.Look,
	error:         calc.Error,
	format:        Format,
	is_formula:    bool,
	uses_now:      bool,
	is_circle:     bool, // it is on one, and does not only depend on one
	is_pending:    bool, // its result is an old one, and the new one is still to come
	first_edge:    u32, // of what the formula reads. One more than the index, as all of these: 0 is none
	round:         u32, // the last one that it was computed in
	waiting:       u32, // while computing: how many it depends on are still to come
}

Chart_Kind :: enum u8 {
	None,
	Bars,
	Lines,
}

// What there is besides cells
Settings :: struct {
	chart:       Chart_Kind,
	chart_range: calc.Range,
	frozen:      calc.Cell, // so many columns and rows stay in sight
}

Sheet :: struct {
	memory:         Memory,
	cells:          Room(Record),
	free_first:     u32, // through first_edge
	free_count:     int,
	table:          Room(u32), // the places of cells. Its length is a power of two
	texts:          Room(u8),
	tabs:           [TABS_MOST]Tab,
	list:           Tab_List, // those that are there
	using tab:      ^Tab, // the open one. It points into `tabs`, so a Sheet stays where it is
	comma:          bool, // decimals are behind a comma
	now:            f64, // set by the one who has it
	revision:       u64, // grows with whatever changes
	graph:          Graph,
	using history:  History,
	refusal:        Refusal, // why the last change was not made
	fault:          Name_Fault, // what was wrong with the name of a sheet in a file
	scratch:        Block, // for what moves within the sheet
	sorting:        [2]Room(u32), // cells in the order of a file
	work_at_once:   int, // cells that may be read for a change before others compute the rest with compute_go
	made:           [CELL_TEXT_MOST + 1]u8, // texts of formulas, and formulas that are rewritten
}

make_empty :: proc "contextless" (s: ^Sheet, memory: Memory) -> bool {
	s.memory, s.work_at_once = memory, WORK_AT_ONCE
	for &t, i in s.tabs {
		t.index = u8(i)
	}
	tabs_clear(s)
	return room_make(s, &s.table, 1024, 1024)
}

// After a file that could not be read
@(private)
clear_failed :: proc "contextless" (s: ^Sheet) {
	why := s.refusal
	clear(s)
	s.refusal = why
}

// Empties it, and forgets what was undone. The memory stays for what comes next.
clear :: proc "contextless" (s: ^Sheet) {
	s.cells.count, s.texts.count, s.free_first, s.free_count = 0, 0, 0, 0
	for &slot in s.table.items {
		slot = 0
	}
	tabs_clear(s)
	s.comma = false
	graph_clear(s)
	history_clear(s)
	s.refusal = .None
	s.revision += 1
}

// -- Memory --

// Makes sure that so many more fit in. What is there moves, so nothing may point into it but `keep_alive`, which stays
// valid until the next call of anything here.
@(private)
room_make :: proc "contextless" (s: ^Sheet, r: ^Room($T), count, most: int) -> bool {
	need := r.count + count
	if need <= len(r.items) {
		return true
	}
	if need > most {
		s.refusal = .Memory if s.refusal == .None else s.refusal
		return false
	}
	bytes: []u8
	for size in ([2]int{clamp(2 * len(r.items), max(need, 4096 / size_of(T)), most), need}) {
		if bytes = s.memory.take(size * size_of(T)); bytes != nil {
			break
		}
	}
	if bytes == nil {
		s.refusal = .Memory if s.refusal == .None else s.refusal
		return false
	}
	items := ([^]T)(raw_data(bytes))[:len(bytes) / size_of(T)]
	copy(items, r.items[:r.count])
	room_drop(s, r)
	r.items = items
	return true
}

@(private)
room_drop :: proc "contextless" (s: ^Sheet, r: ^Room($T)) {
	if len(r.items) > 0 {
		s.memory.drop(([^]u8)(raw_data(r.items))[:len(r.items) * size_of(T)])
	}
	r.items = nil
}

// The caller has made sure that it fits.
@(private)
room_add :: proc "contextless" (r: ^Room($T), item: T) {
	r.items[r.count] = item
	r.count += 1
}

@(private)
refuse :: proc "contextless" (s: ^Sheet, why: Refusal) -> bool {
	s.refusal = why
	return false
}

// -- Texts --

text_of :: proc "contextless" (s: ^Sheet, t: Text) -> string {
	return string(s.texts.items[t.first:][:t.count])
}

// Texts are only added, and nobody takes one out. Once it is full, those that are still used move together.
@(private)
text_put :: proc "contextless" (s: ^Sheet, text: string) -> (put: Text, ok: bool) {
	r := &s.texts
	if text == "" {
		return {}, true
	}
	texts_room(s, len(text) + s.held, text) or_return
	copy(r.items[r.count:], text)
	put = {u32(r.count), u32(len(text))}
	r.count += len(text)
	return put, true
}

// Room for so many more bytes. `text` can be one of those that move: it is copied to where the next one goes.
@(private)
texts_room :: proc "contextless" (s: ^Sheet, extra: int, text := "") -> bool {
	r := &s.texts
	if r.count + extra > len(r.items) {
		used := 0
		for &c in s.cells.items[:s.cells.count] {
			used += int(c.source.count + (c.result.count if c.is_formula else 0)) if c.row >= 0 else 0
		}
		need := used + extra
		if need > TEXTS_MOST {
			return refuse(s, .Texts)
		}
		bytes: []u8
		for size in ([2]int{clamp(2 * need, 1 << 16, TEXTS_MOST + TEXTS_SPARE), need}) {
			if bytes = s.memory.take(size); bytes != nil {
				break
			}
		}
		if bytes == nil {
			return refuse(s, .Memory)
		}
		count := 0
		for &c in s.cells.items[:s.cells.count] {
			if c.row < 0 {
				continue
			}
			for t in ([2]^Text{&c.source, &c.result}) {
				if t == &c.result && !c.is_formula { // the end of the other one
					t.first = c.source.first + c.source.count - t.count
					continue
				}
				copy(bytes[count:], text_of(s, t^))
				t.first = u32(count)
				count += int(t.count)
			}
		}
		copy(bytes[count:], text) // before the old ones go, as it can be one of them
		room_drop(s, r)
		r.items, r.count = bytes, count
	}
	return true
}

// -- Finding cells --

@(private="file")
slot_of :: proc "contextless" (s: ^Sheet, at: calc.Cell, tab: u8) -> int {
	key := u64(tab) << 28 | u64(u32(at.row)) << 10 | u64(u32(at.column))
	return int(key * 0x9E37_79B9_7F4A_7C15 >> 32) & (len(s.table.items) - 1) // the golden ratio spreads what is close
}

// On the open sheet if there is no other `tab`, as everywhere
cell_find :: proc "contextless" (s: ^Sheet, at: calc.Cell, tab: ^Tab = nil) -> ^Record {
	index := tab.index if tab != nil else s.tab.index
	for slot := slot_of(s, at, index); s.table.items[slot] != 0; slot = (slot + 1) & (len(s.table.items) - 1) {
		if c := &s.cells.items[s.table.items[slot] - 1]; c.at == at && c.tab == index {
			return c
		}
	}
	return nil
}

@(private)
index_of :: proc "contextless" (s: ^Sheet, c: ^Record) -> int {
	return (int(uintptr(c)) - int(uintptr(raw_data(s.cells.items)))) / size_of(Record)
}

@(private="file")
table_add :: proc "contextless" (s: ^Sheet, index: int) {
	slot := slot_of(s, s.cells.items[index].at, s.cells.items[index].tab)
	for s.table.items[slot] != 0 {
		slot = (slot + 1) & (len(s.table.items) - 1)
	}
	s.table.items[slot] = u32(index + 1)
}

// Fills the gap with one that comes later but belongs before it, and goes on with the gap that this leaves.
@(private="file")
table_remove :: proc "contextless" (s: ^Sheet, index: int) {
	mask := len(s.table.items) - 1
	gap := slot_of(s, s.cells.items[index].at, s.cells.items[index].tab)
	for s.table.items[gap] != u32(index + 1) {
		gap = (gap + 1) & mask
	}
	for slot := (gap + 1) & mask; s.table.items[slot] != 0; slot = (slot + 1) & mask {
		c := &s.cells.items[s.table.items[slot] - 1]
		wanted := slot_of(s, c.at, c.tab)
		if (slot - wanted) & mask >= (slot - gap) & mask {
			s.table.items[gap] = s.table.items[slot]
			gap = slot
		}
	}
	s.table.items[gap] = 0
}

@(private="file")
table_fill :: proc "contextless" (s: ^Sheet) {
	for &slot in s.table.items {
		slot = 0
	}
	for i in 0 ..< s.cells.count {
		if s.cells.items[i].row >= 0 {
			table_add(s, i)
		}
	}
}

// Room for so many more cells, in all that grows with their number
@(private)
cells_room :: proc "contextless" (s: ^Sheet, count: int) -> bool {
	if s.free_count >= count {
		return true
	}
	extra := count - s.free_count
	if s.cells.count + extra > CELLS_MOST {
		return refuse(s, .Cells)
	}
	if !room_make(s, &s.cells, extra, CELLS_MOST) || !graph_room(s) {
		return false
	}
	for 2 * (s.cells.count + extra) > len(s.table.items) {
		size := len(s.table.items)
		bytes := s.memory.take(2 * size * size_of(u32))
		if bytes == nil {
			return refuse(s, .Memory)
		}
		room_drop(s, &s.table)
		s.table.items = ([^]u32)(raw_data(bytes))[:2 * size]
		table_fill(s)
	}
	return true
}

@(private="file")
counts_change :: proc "contextless" (s: ^Sheet, at: calc.Cell, by: int) {
	s.rows.items[at.row] = u16(int(s.rows.items[at.row]) + by)
	s.columns[at.column] = u32(int(s.columns[at.column]) + by)
	s.filled += by
	if by > 0 {
		s.row_end, s.column_end = max(s.row_end, int(at.row) + 1), max(s.column_end, int(at.column) + 1)
		return
	}
	for s.row_end > 0 && s.rows.items[s.row_end - 1] == 0 {
		s.row_end -= 1
	}
	for s.column_end > 0 && s.columns[s.column_end - 1] == 0 {
		s.column_end -= 1
	}
}

// Puts a text into a cell of the open sheet and finds out what it is. Does nothing if there is no room. Nobody else may change
// a cell: this keeps the table, the counts and the graph right. Formulas are computed later.
@(private)
cell_put :: proc "contextless" (s: ^Sheet, at: calc.Cell, source: string, format: Format) -> bool {
	if len(source) > CELL_TEXT_MOST {
		return refuse(s, .Long)
	}
	c := cell_find(s, at)
	if source == "" && format == {} {
		if c == nil {
			return true
		}
		changed_add(s, at)
		if c.source.count > 0 {
			counts_change(s, at, -1)
		}
		s.formulas -= 1 if c.is_formula else 0
		index := index_of(s, c)
		edges_remove(s, index)
		table_remove(s, index)
		c^ = {at = {0, -1}, first_edge = s.free_first}
		s.free_first = u32(index + 1)
		s.free_count += 1
		return true
	}
	is_same := c != nil && text_of(s, c.source) == source
	if c == nil && !cells_room(s, 1) || source != "" && !rows_room(s, s.tab, int(at.row) + 1) {
		return false
	}
	if !is_same {
		changed_add(s, at)
	}
	if is_same || source == "" {
		if c == nil {
			c = cell_new(s, at)
		} else if !is_same {
			counts_change(s, at, -1)
			s.formulas -= 1 if c.is_formula else 0
			edges_remove(s, index_of(s, c))
			c^ = {at = at, tab = s.tab.index, kind = .Blank}
		}
		c.format = format
		return true
	}
	is_formula := len(source) > 1 && source[0] == '='
	if is_formula && !s.graph.is_stale && !edges_room(s, source[1:], s.tab) {
		return false
	}
	put := text_put(s, source) or_return
	was_filled := false
	if c = cell_find(s, at); c == nil {
		c = cell_new(s, at)
	} else {
		was_filled = c.source.count > 0
		s.formulas -= 1 if c.is_formula else 0
		edges_remove(s, index_of(s, c))
		c^ = {at = at, tab = s.tab.index}
	}
	if !was_filled {
		counts_change(s, at, 1)
	}
	c.source, c.format, c.is_formula = put, format, is_formula
	if is_formula {
		s.formulas += 1
		c.kind = .Blank
		if !s.graph.is_stale {
			edges_add(s, index_of(s, c))
		}
		return true
	}
	value := input_value(s, text_of(s, put))
	c.kind, c.number, c.look = value.kind, value.number, value.look
	if value.kind == .Text {
		left := u32(len(source) - len(value.text))
		c.result = {put.first + left, put.count - left}
	}
	return true
}

@(private="file")
cell_new :: proc "contextless" (s: ^Sheet, at: calc.Cell) -> ^Record {
	index := s.cells.count
	if s.free_first != 0 {
		index = int(s.free_first - 1)
		s.free_first = s.cells.items[index].first_edge
		s.free_count -= 1
	} else {
		s.cells.count += 1
	}
	c := &s.cells.items[index]
	c^ = {at = at, tab = s.tab.index, kind = .Blank}
	table_add(s, index)
	return c
}

// What a text in a cell stands for that is no formula. A ' in front makes a text of anything.
input_value :: proc "contextless" (s: ^Sheet, source: string) -> calc.Value {
	if source != "" && source[0] == '\'' {
		return {sheet = {kind = .Text, text = source[1:]}}
	}
	return calc.input_read(source, s.comma)
}

// The text for a cell that has to hold exactly this one, and no formula
source_of_text :: proc "contextless" (text: string, into: []u8) -> string {
	if text == "" || text[0] != '=' && text[0] != '\'' || len(text) + 1 > len(into) {
		return text
	}
	into[0] = '\''
	return string(into[:1 + copy(into[1:], text)])
}

// Everything from a row or column of the open sheet on moves by so many. What would fall out must be blank, and there must be
// room for the rows.
@(private)
cells_shift :: proc "contextless" (s: ^Sheet, axis: Axis, from, by: int) {
	for &c in s.cells.items[:s.cells.count] {
		if c.row < 0 || c.tab != s.tab.index {
			continue
		}
		place := &c.column if axis == .Columns else &c.row
		if int(place^) >= from {
			place^ += i32(by)
		}
	}
	table_fill(s)
	for &count in s.rows.items[:s.row_end] {
		count = 0
	}
	s.columns, s.filled, s.row_end, s.column_end = {}, 0, 0, 0
	for &c in s.cells.items[:s.cells.count] {
		if c.row >= 0 && c.tab == s.tab.index && c.source.count > 0 {
			counts_change(s, c.at, 1)
		}
	}
	if axis == .Columns {
		old := s.widths
		for i in from + min(by, 0) ..< len(s.widths) {
			back := i - by
			s.widths[i] = old[back] if back >= from && back < len(old) else 0
		}
	}
	graph_stale(s)
}

// -- Reading --

// What a cell comes to. The text is valid until something changes.
value_of :: proc "contextless" (s: ^Sheet, c: ^Record) -> calc.Value {
	if c == nil {
		return {sheet = {kind = .Blank}}
	}
	return {number = c.number, sheet = {kind = c.kind, look = c.look, error = c.error, text = text_of(s, c.result) if c.kind == .Text else ""}}
}

source_of :: proc "contextless" (s: ^Sheet, at: calc.Cell) -> string {
	c := cell_find(s, at)
	return text_of(s, c.source) if c != nil else ""
}

format_of :: proc "contextless" (s: ^Sheet, at: calc.Cell) -> Format {
	c := cell_find(s, at)
	return c.format if c != nil else {}
}

// The next cell in a range with something in it, row by row
cell_next :: proc "contextless" (s: ^Sheet, range: calc.Range, walk: ^calc.Walk) -> (c: ^Record, ok: bool) {
	left := max(int)
	c, _ = cell_step(s, range, walk, &left)
	return c, c != nil
}

// The same, but it stops once it has looked at so many places, and can go on there later.
cell_step :: proc "contextless" (s: ^Sheet, range: calc.Range, walk: ^calc.Walk, left: ^int, tab: ^Tab = nil) -> (c: ^Record, stopped: bool) {
	t := tab if tab != nil else s.tab
	if !walk.started {
		walk.at, walk.started = range.first, true
	}
	row_end, column_end := min(int(range.last.row) + 1, t.row_end), min(int(range.last.column) + 1, t.column_end)
	for int(walk.row) < row_end {
		if left^ <= 0 {
			return nil, true
		}
		left^ -= 1
		if t.rows.items[walk.row] > 0 {
			for int(walk.column) < column_end {
				if left^ <= 0 {
					return nil, true
				}
				at := walk.at
				walk.column += 1
				if t.columns[at.column] > 0 {
					left^ -= 1
					if c = cell_find(s, at, t); c != nil && c.source.count > 0 {
						return c, false
					}
				}
			}
		}
		walk.at = {range.first.column, walk.row + 1}
	}
	return nil, false
}

// The places in the store of all cells of the open sheet, row by row or column by column. Going through all places between the
// first and the last cell instead can be a hundred million of them for two cells. Valid until something changes, or the next
// call.
@(private)
cells_sorted :: proc "contextless" (s: ^Sheet, by_column: bool) -> []u32 {
	from, to := &s.sorting[0], &s.sorting[1]
	from.count = 0
	for i in 0 ..< s.cells.count {
		if s.cells.items[i].row >= 0 && s.cells.items[i].tab == s.tab.index {
			room_add(from, u32(i))
		}
	}
	count := from.count
	// By the lowest digits first, in an order that keeps those of the ones before. A column and a row have 28 bits
	for digit in 0 ..< 3 {
		BITS :: 10
		counts: [1 << BITS + 1]u32
		place :: proc "contextless" (c: ^Record, by_column: bool, digit: int) -> int {
			key := u32(c.column) << 18 | u32(c.row) if by_column else u32(c.row) << 10 | u32(c.column)
			return int(key >> uint(digit * BITS)) & (1 << BITS - 1)
		}
		for index in from.items[:count] {
			counts[place(&s.cells.items[index], by_column, digit) + 1] += 1
		}
		for i in 1 ..< len(counts) {
			counts[i] += counts[i - 1]
		}
		for index in from.items[:count] {
			at := &counts[place(&s.cells.items[index], by_column, digit)]
			to.items[at^] = index
			at^ += 1
		}
		from, to = to, from
	}
	return from.items[:count]
}

// All that is filled, from the first cell on
extent :: proc "contextless" (s: ^Sheet) -> calc.Range {
	return {{}, {i32(max(s.column_end - 1, 0)), i32(max(s.row_end - 1, 0))}}
}

width_of :: proc "contextless" (s: ^Sheet, column: int) -> int {
	return int(s.widths[column]) if s.widths[column] > 0 else WIDTH
}

refusal_text :: proc "contextless" (why: Refusal) -> string {
	switch why {
	case .None:       return ""
	case .Memory:     return "There is not enough memory for that"
	case .Cells:      return "All sheets together have at most 262,144 filled cells"
	case .Texts:      return "The texts of all sheets are at most 24 MiB"
	case .Long:       return "A cell has at most 32,767 characters"
	case .References: return "The formulas would read too many ranges"
	case .Outside:    return "That would leave the sheet, which ends at ZZ262144"
	case .History:    return "That is too much for one change"
	case .Waiting:    return "This needs results that are still being computed"
	case .Tabs:       return "A file has at most 64 sheets"
	}
	return ""
}
