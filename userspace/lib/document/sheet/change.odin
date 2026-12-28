#+vet !unused-procedures
package lib_sheet

import "lib:document/formulas"
import "lib:dsa"

/*
All that a user does to a sheet. A step begins with step_begin and ends with step_end, which computes what depends on it.
Every change within it is noted in a list of bytes, with what was there before and what is there now, so undo and redo
only go through that list. If one thing in a step has no room, all of the step is taken back.
*/

HISTORY_MOST :: 24 << 20 // bytes. Our choice, as the next one: beyond them the oldest steps are forgotten
STEPS_MOST   :: 1000

Axis :: enum u8 {
	Columns,
	Rows,
}

@(private)
Entry_Kind :: enum u8 {
	Cell,
	Insert, // columns or rows, which were blank
	Delete,
	Width,
	Settings,
	Name, // of a sheet
	Tabs, // which there are, and in which order
}

// In front of the two texts of a cell, or of two Settings, two names or two Tab_Lists
@(private)
Entry :: struct {
	kind:           Entry_Kind,
	axis:           Axis,
	tab:            u8, // that it is about
	format:         [2]Format, // before and after, as the next one
	counts:         [2]u32, // bytes
	at:             formulas.Cell, // or the first line in both
	number:         [2]i32, // how many lines, or the two widths
	back:           u32, // bytes of the entry before, 0 if it is the first of its step
}

@(private)
Step_Mark :: struct {
	first, end: u32, // in the list
	last:       u32, // where the last entry is
	range:      formulas.Range, // what was selected, to go back there
	tabs:       [2]u8, // which sheet was open before it, and after it
}

@(private)
History :: struct {
	log:         Room(u8),
	steps:       Room(Step_Mark),
	done:        int, // steps that are not undone
	saved:       int, // so many were done when it was saved, or -1 if that state cannot come back
	is_open:     bool,
	has_failed:  bool,
	open:        Step_Mark,
	entry_last:  u32,
	has_entries: bool,
	needs_all:   bool, // cells have moved, or the list of what changed is not complete
	held:        int, // bytes of texts that stay free, so that the step can be taken back
}

history_clear :: proc "contextless" (s: ^Sheet) {
	s.log.count, s.steps.count, s.done, s.saved = 0, 0, 0, 0
	s.is_open, s.has_failed, s.has_entries, s.needs_all = false, false, false, false
}

is_modified :: proc "contextless" (s: ^Sheet) -> bool {
	return s.saved != s.done
}

saved_set :: proc "contextless" (s: ^Sheet) {
	s.saved = s.done
}

// -- Steps --

step_begin :: proc "contextless" (s: ^Sheet, selected: formulas.Range) {
	s.refusal = .None
	if s.done < s.steps.count { // what was undone cannot come back after this
		s.log.count = int(s.steps.items[s.done].first)
		s.steps.count = s.done
		s.saved = -1 if s.saved > s.done else s.saved
	}
	s.is_open, s.has_failed, s.has_entries, s.needs_all, s.held = true, false, false, false, 0
	s.open = {first = u32(s.log.count), range = selected, tabs = s.tab.index}
}

// False if it was taken back, and `refusal` has the reason.
step_end :: proc "contextless" (s: ^Sheet) -> bool {
	s.is_open, s.held = false, 0
	if s.graph.is_stale && !s.has_failed {
		s.needs_all = true
		if !graph_make(s) {
			s.has_failed = true
		}
	}
	if s.has_failed {
		why := s.refusal
		if s.has_entries {
			s.open.end, s.open.last = u32(s.log.count), s.entry_last
			graph_stale(s) // made anew it needs no more memory than it had
			step_apply(s, s.open, back = true)
		}
		s.tab = &s.tabs[s.open.tabs[0]]
		s.log.count = int(s.open.first)
		finish(s)
		s.refusal = why
		return false
	}
	finish(s)
	if !s.has_entries {
		return true
	}
	s.open.tabs[1] = s.tab.index
	s.open.end, s.open.last = u32(s.log.count), s.entry_last
	if s.steps.count == STEPS_MOST || !room_make(s, &s.steps, 1, STEPS_MOST) {
		steps_forget(s, max(s.steps.count / 4, min(s.steps.count, 1)))
	}
	if s.steps.count < len(s.steps.items) {
		room_add(&s.steps, s.open)
		s.done += 1
	} else { // no memory for it
		s.log.count = int(s.open.first)
		s.saved = -1
	}
	s.refusal = .None
	return true
}

// Makes one of the last two steps, for something that belongs to what the user did but could only be known after it.
step_join :: proc "contextless" (s: ^Sheet) {
	if s.done < 2 || s.done != s.steps.count {
		return
	}
	first, last := &s.steps.items[s.done - 2], s.steps.items[s.done - 1]
	(^Entry)(&s.log.items[last.first]).back = last.first - first.last
	first.end, first.last, first.tabs[1] = last.end, last.last, last.tabs[1]
	s.steps.count -= 1
	s.done -= 1
	s.saved = s.done if s.saved == s.done + 1 else -1 if s.saved == s.done else s.saved
}

@(private="file")
finish :: proc "contextless" (s: ^Sheet) {
	all := s.graph.is_stale || s.needs_all
	s.needs_all = false
	if s.graph.is_stale && !graph_make(s) { // better no result than an old one
		for &c in s.cells.items[:s.cells.count] {
			if c.row >= 0 && c.is_formula {
				c.kind, c.error, c.is_pending = .Error, .No_Memory, false
			}
		}
		compute_forget(s)
		s.revision += 1
		return
	}
	compute_begin(s, all)
	compute_go(s, s.work_at_once)
}

// Drops the oldest steps.
@(private="file")
steps_forget :: proc "contextless" (s: ^Sheet, count: int) {
	if count == 0 {
		return
	}
	gone := s.steps.items[count].first if count < s.steps.count else s.open.first
	copy(s.log.items, s.log.items[gone:s.log.count])
	s.log.count -= int(gone)
	copy(s.steps.items, s.steps.items[count:s.steps.count])
	s.steps.count -= count
	for &step in s.steps.items[:s.steps.count] {
		step.first, step.end, step.last = step.first - gone, step.end - gone, step.last - gone
	}
	s.open.first, s.open.end, s.open.last = s.open.first - gone, s.open.end - gone, s.open.last - gone
	s.entry_last -= gone if s.has_entries else 0
	s.done -= count
	s.saved = s.saved - count if s.saved >= count else -1
}

// Notes something with its bytes before and after it.
@(private="file")
entry_add :: proc "contextless" (s: ^Sheet, entry: Entry, before, after: string) -> bool {
	entry := entry
	entry.tab = s.tab.index
	size := (size_of(Entry) + len(before) + len(after) + 7) &~ 7
	for s.log.count + size > HISTORY_MOST && s.steps.count > 0 {
		steps_forget(s, max(s.steps.count / 4, 1))
	}
	if s.log.count + size > HISTORY_MOST {
		return refuse(s, .History)
	}
	if !room_make(s, &s.log, size, HISTORY_MOST) {
		return false
	}
	entry.counts = {u32(len(before)), u32(len(after))}
	entry.back = u32(s.log.count) - s.entry_last if s.has_entries else 0
	s.entry_last, s.has_entries = u32(s.log.count), true
	(^Entry)(&s.log.items[s.log.count])^ = entry
	bytes := s.log.items[s.log.count + size_of(Entry):]
	copy(bytes[copy(bytes, before):], after)
	s.log.count += size
	return true
}

// Which sheet is open afterwards is for the caller to say.
@(private="file")
step_apply :: proc "contextless" (s: ^Sheet, step: Step_Mark, back: bool) {
	at := step.last if back else step.first
	for at < step.end {
		entry := (^Entry)(&s.log.items[at])
		bytes := string(s.log.items[int(at) + size_of(Entry):][:entry.counts[0] + entry.counts[1]])
		way := 0 if back else 1
		text := bytes[:entry.counts[0]] if back else bytes[entry.counts[0]:]
		s.tab = &s.tabs[entry.tab]
		switch entry.kind {
		case .Cell:     cell_put(s, entry.at, text, entry.format[way])
		case .Width:    s.widths[entry.at.column] = u8(entry.number[way])
		case .Settings: s.settings = (^Settings)(raw_data(text))^
		case .Name:
			s.name_count = copy(s.name_bytes[:], text)
			names_changed(s)
		case .Tabs:
			list := (^Tab_List)(raw_data(text))^
			if list.count != s.list.count {
				names_changed(s)
			}
			s.list = list
		case .Insert, .Delete:
			line, count := int(entry.at.column if entry.axis == .Columns else entry.at.row), int(entry.number[0])
			if (entry.kind == .Insert) != back {
				cells_shift(s, entry.axis, line, count)
			} else {
				cells_shift(s, entry.axis, line + count, -count)
			}
		}
		if back {
			if at == step.first {
				break
			}
			at -= entry.back
		} else {
			at += u32((size_of(Entry) + len(bytes) + 7) &~ 7)
		}
	}
}

// Room for all that a step brings back, before any of it is done
@(private="file")
step_room :: proc "contextless" (s: ^Sheet, step: Step_Mark) -> bool {
	s.refusal = .None
	cells := min(int(step.end - step.first) / size_of(Entry), CELLS_MOST - (s.cells.count - s.free_count))
	return texts_room(s, int(step.end - step.first)) && cells_room(s, cells)
}

// Takes back the last step, or does it again, and opens the sheet that was open then. Tells what was selected there before the
// step. False if there is none, or no memory, which `refusal` tells then.
undo :: proc "contextless" (s: ^Sheet) -> (range: formulas.Range, ok: bool) {
	s.refusal = .None
	if s.done == 0 || !step_room(s, s.steps.items[s.done - 1]) {
		return
	}
	s.done -= 1
	step := s.steps.items[s.done]
	step_apply(s, step, back = true)
	s.tab = &s.tabs[step.tabs[0]]
	finish(s)
	return step.range, true
}

redo :: proc "contextless" (s: ^Sheet) -> (range: formulas.Range, ok: bool) {
	s.refusal = .None
	if s.done == s.steps.count || !step_room(s, s.steps.items[s.done]) {
		return
	}
	step := s.steps.items[s.done]
	s.done += 1
	step_apply(s, step, back = false)
	s.tab = &s.tabs[step.tabs[1]]
	finish(s)
	return step.range, true
}

// -- Within a step. All are false once one thing had no room --

cell_set :: proc "contextless" (s: ^Sheet, at: formulas.Cell, source: string, format: Format) -> bool {
	if s.has_failed {
		return false
	}
	if at.column < 0 || at.row < 0 || at.column >= formulas.COLUMNS_MOST || at.row >= formulas.ROWS_MOST {
		s.has_failed = true
		return refuse(s, .Outside)
	}
	c := cell_find(s, at)
	before := text_of(s, c.source) if c != nil else ""
	format_before := c.format if c != nil else {}
	if before == source && format_before == format {
		return true
	}
	if !entry_add(s, {kind = .Cell, at = at, format = {format_before, format}}, before, source) {
		s.has_failed = true
		return false
	}
	s.held += int(c.source.count + c.result.count) if c != nil else 0
	if !cell_put(s, at, source, format) {
		s.has_failed = true
		return false
	}
	return true
}

source_set :: proc "contextless" (s: ^Sheet, at: formulas.Cell, source: string) -> bool {
	return cell_set(s, at, source, format_of(s, at))
}

width_set :: proc "contextless" (s: ^Sheet, column, width: int) -> bool {
	if s.has_failed {
		return false
	}
	set := clamp(width, 1, WIDTH_MOST)
	if width_of(s, column) == set {
		return true
	}
	if !entry_add(s, {kind = .Width, at = {i32(column), 0}, number = {i32(s.widths[column]), i32(set)}}, "", "") {
		s.has_failed = true
		return false
	}
	s.widths[column] = u8(set)
	return true
}

@(private="file")
as_text :: proc "contextless" (value: ^$T) -> string {
	return string(([^]u8)(value)[:size_of(T)])
}

settings_set :: proc "contextless" (s: ^Sheet, settings: Settings) -> bool {
	settings := settings
	if s.has_failed || settings == s.settings {
		return !s.has_failed
	}
	if !entry_add(s, {kind = .Settings}, as_text(&s.settings), as_text(&settings)) {
		s.has_failed = true
		return false
	}
	s.settings = settings
	return true
}

@(private)
name_set :: proc "contextless" (s: ^Sheet, t: ^Tab, name: string) -> bool {
	open := s.tab
	s.tab = t
	defer s.tab = open
	if s.has_failed || !entry_add(s, {kind = .Name}, tab_name(t), name) {
		s.has_failed = true
		return false
	}
	t.name_count = copy(t.name_bytes[:], name)
	names_changed(s)
	return true
}

@(private)
list_set :: proc "contextless" (s: ^Sheet, list: Tab_List) -> bool {
	list := list
	if s.has_failed || !entry_add(s, {kind = .Tabs}, as_text(&s.list), as_text(&list)) {
		s.has_failed = true
		return false
	}
	if list.count != s.list.count {
		names_changed(s)
	}
	s.list = list
	return true
}

// Empties all cells of a range. Their formats can stay.
range_clear :: proc "contextless" (s: ^Sheet, range: formulas.Range, formats: bool) -> bool {
	each: Each
	for c in cell_each(s, range, &each) {
		cell_set(s, c.at, "", {} if formats else c.format) or_return
	}
	return !s.has_failed
}

format_set :: proc "contextless" (s: ^Sheet, range: formulas.Range, format: Format) -> bool {
	columns, rows := formulas.range_size(range)
	if columns * rows >= CELLS_MOST { // whole columns, of which one alone would take all cells: only what is there
		each: Each
		for c in cell_each(s, range, &each) {
			cell_set(s, c.at, text_of(s, c.source), format) or_return
		}
		return !s.has_failed
	}
	for row in range.first.row ..= range.last.row {
		for column in range.first.column ..= range.last.column {
			cell_set(s, {column, row}, source_of(s, {column, row}), format) or_return
		}
	}
	return !s.has_failed
}

// All cells of a range, also those with only a format. Cells may change or go meanwhile.
@(private)
Each :: struct {
	at:      int, // in the range, row by row, or in the store
	started: bool,
	by_cell: bool,
}

@(private)
cell_each :: proc "contextless" (s: ^Sheet, range: formulas.Range, each: ^Each) -> (c: ^Record, ok: bool) {
	columns, rows := formulas.range_size(range)
	if !each.started {
		each.started, each.by_cell = true, columns * rows > s.cells.count
	}
	if each.by_cell { // there are fewer cells than places
		for each.at < s.cells.count {
			c = &s.cells.items[each.at]
			each.at += 1
			if c.row >= 0 && c.tab == s.tab.index && formulas.range_has(range, c.at) {
				return c, true
			}
		}
		return nil, false
	}
	for each.at < columns * rows {
		at := formulas.Cell{range.first.column + i32(each.at % columns), range.first.row + i32(each.at / columns)}
		each.at += 1
		if c = cell_find(s, at); c != nil {
			return c, true
		}
	}
	return nil, false
}

// -- Rows and columns --

lines_insert :: proc "contextless" (s: ^Sheet, axis: Axis, at, count: int) -> bool {
	if s.has_failed || count <= 0 {
		return !s.has_failed
	}
	most, end := formulas.ROWS_MOST, s.row_end
	if axis == .Columns {
		most, end = formulas.COLUMNS_MOST, s.column_end
	}
	if at >= most || count > most - at || end > at && end + count > most {
		s.has_failed = true
		return refuse(s, .Outside)
	}
	if axis == .Rows && end > at && !rows_room(s, s.tab, end + count) {
		s.has_failed = true
		return false
	}
	range_clear(s, lines_range(axis, most - count, count), formats = true) or_return // of what is blank only the formats fall out
	if axis == .Columns {
		widths_clear(s, most - count, count) or_return
	}
	if !entry_add(s, {kind = .Insert, axis = axis, at = line_cell(axis, at), number = {i32(count), 0}}, "", "") {
		s.has_failed = true
		return false
	}
	cells_shift(s, axis, at, count)
	return formulas_rewrite(s, {kind = .Insert, tab = s.tab.index, axis = axis, at = i32(at), count = i32(count)})
}

lines_delete :: proc "contextless" (s: ^Sheet, axis: Axis, at, count: int) -> bool {
	most := formulas.COLUMNS_MOST if axis == .Columns else formulas.ROWS_MOST
	if s.has_failed || count <= 0 || at + count > most {
		return !s.has_failed
	}
	range_clear(s, lines_range(axis, at, count), formats = true) or_return
	if axis == .Columns {
		widths_clear(s, at, count) or_return
	}
	if !entry_add(s, {kind = .Delete, axis = axis, at = line_cell(axis, at), number = {i32(count), 0}}, "", "") {
		s.has_failed = true
		return false
	}
	cells_shift(s, axis, at + count, -count)
	return formulas_rewrite(s, {kind = .Delete, tab = s.tab.index, axis = axis, at = i32(at), count = i32(count)})
}

@(private)
widths_clear :: proc "contextless" (s: ^Sheet, at, count: int) -> bool {
	for column in at ..< at + count {
		if s.widths[column] == 0 {
			continue
		}
		if !entry_add(s, {kind = .Width, at = {i32(column), 0}, number = {i32(s.widths[column]), 0}}, "", "") {
			s.has_failed = true
			return false
		}
		s.widths[column] = 0
	}
	return true
}

@(private="file")
line_cell :: proc "contextless" (axis: Axis, at: int) -> formulas.Cell {
	return {i32(at), 0} if axis == .Columns else {0, i32(at)}
}

lines_range :: proc "contextless" (axis: Axis, at, count: int) -> formulas.Range {
	if axis == .Columns {
		return {{i32(at), 0}, {i32(at + count - 1), formulas.ROWS_MOST - 1}}
	}
	return {{0, i32(at)}, {formulas.COLUMNS_MOST - 1, i32(at + count - 1)}}
}

// -- References that follow --

@(private)
Rule_Kind :: enum u8 {
	Copy, // the formula was copied `by`, and what is not fixed goes with it
	Insert, // of lines before `at` on `tab`
	Delete, // of lines from `at` on, there
	Move, // of all cells of `range`, `by`, from `tab` to `to_tab`
	Carry, // the formula itself went with them to another sheet: what it read without a name has to have one
	Row, // from the row `at` to another one, as the whole row was sorted: only what is in it goes with it
	Rename, // `tab` was called `name`
}

@(private)
Rule :: struct {
	kind:  Rule_Kind,
	axis:  Axis,
	at:    i32,
	count: i32,
	range: formulas.Range,
	by:    formulas.Cell,
	tab:   u8,
	to_tab: u8,
	name:  string,
}

// A reference after such a change, and whether it is another one now
@(private)
reference_move :: proc "contextless" (r: ^formulas.Reference, rule: Rule) -> (changed: bool) {
	if r.is_broken {
		return false
	}
	before := r^
	switch rule.kind {
	case .Copy:
		corners := [2]^formulas.Cell{&r.first, &r.last}
		for corner, i in corners {
			fixed := r.first_fixed if i == 0 else r.last_fixed
			corner.column += 0 if fixed[0] else rule.by.column
			corner.row += 0 if fixed[1] || r.is_columns else rule.by.row
			if corner.column < 0 || corner.column >= formulas.COLUMNS_MOST || corner.row < 0 || corner.row >= formulas.ROWS_MOST {
				r.is_broken = true
			}
		}
	case .Row:
		if !r.is_columns && r.first.row == rule.at && r.last.row == rule.at && !r.first_fixed[1] && !r.last_fixed[1] {
			r.first.row += rule.by.row
			r.last.row += rule.by.row
		}
	case .Rename:
	case .Move, .Carry:
		whole := formulas.range_make(r.first, r.last)
		if formulas.range_has(rule.range, whole.first) && formulas.range_has(rule.range, whole.last) {
			r.first = {r.first.column + rule.by.column, r.first.row + rule.by.row}
			r.last = {r.last.column + rule.by.column, r.last.row + rule.by.row}
		}
	case .Insert, .Delete:
		if r.is_columns && rule.axis == .Rows {
			return false
		}
		low, high := &r.first.column, &r.last.column
		most := i32(formulas.COLUMNS_MOST)
		if rule.axis == .Rows {
			low, high, most = &r.first.row, &r.last.row, formulas.ROWS_MOST
		}
		if low^ > high^ {
			low, high = high, low
		}
		if rule.kind == .Insert {
			low^ += rule.count if low^ >= rule.at else 0
			high^ += rule.count if high^ >= rule.at else 0
			r.is_broken = low^ >= most
			high^ = min(high^, most - 1)
		} else {
			end := rule.at + rule.count
			low^ = low^ if low^ < rule.at else max(low^ - rule.count, rule.at)
			high^ = high^ if high^ < rule.at else high^ - rule.count if high^ >= end else rule.at - 1
			r.is_broken = high^ < low^
		}
	}
	return r^ != before
}

// The same formula with its references moved. The same text if none does, and false if it gets too long. `own` is the sheet that
// it is on now.
@(private)
formula_rewrite :: proc "contextless" (s: ^Sheet, source: string, own: ^Tab, rule: Rule, into: []u8) -> (text: string, ok: bool) {
	at, done, count := 0, 0, 0
	for {
		r, start := formulas.reference_next(source, &at) or_break
		prefix := source[start:][:r.prefix]
		names: [PREFIX_BYTES]u8
		is_other := false
		switch rule.kind {
		case .Copy: is_other = reference_move(&r, rule)
		case .Row:
			is_other = (prefix == "" || tab_of_prefix(s, prefix) == own) && reference_move(&r, rule)
		case .Insert, .Delete:
			on := own if prefix == "" else tab_of_prefix(s, prefix)
			is_other = on != nil && on.index == rule.tab && reference_move(&r, rule)
		case .Move:
			on := own if prefix == "" else tab_of_prefix(s, prefix)
			if on == nil || on.index != rule.tab || r.is_broken {
				break
			}
			is_other = reference_move(&r, rule)
			if range := formulas.range_make(r.first, r.last); rule.to_tab != rule.tab && (is_other || rule.by == {} && formulas.range_has(rule.range, range.first) && formulas.range_has(rule.range, range.last)) {
				is_other = true
				prefix = formulas.prefix_write(names[:], tab_name(&s.tabs[rule.to_tab])) if own.index != rule.to_tab else ""
			}
		case .Carry:
			if prefix != "" || r.is_broken {
				break
			}
			is_other = reference_move(&r, rule)
			if range := formulas.range_make(r.first, r.last); !is_other && !(rule.by == {} && formulas.range_has(rule.range, range.first) && formulas.range_has(rule.range, range.last)) {
				is_other = true
				prefix = formulas.prefix_write(names[:], tab_name(&s.tabs[rule.tab]))
			}
		case .Rename:
			name: [NAME_BYTES]u8
			if prefix != "" && names_equal(prefix_name(prefix, &name), rule.name) {
				is_other = true
				prefix = formulas.prefix_write(names[:], tab_name(&s.tabs[rule.tab]))
			}
		}
		if !is_other {
			continue
		}
		buffer: [formulas.REFERENCE_BYTES]u8
		cells := formulas.reference_write(&buffer, r)
		if count + start - done + len(prefix) + len(cells) > len(into) {
			return "", false
		}
		count += copy(into[count:], source[done:start])
		count += copy(into[count:], prefix)
		count += copy(into[count:], cells)
		done = at
	}
	if done == 0 {
		return source, true
	}
	if count + len(source) - done > len(into) {
		return "", false
	}
	count += copy(into[count:], source[done:])
	return string(into[:count]), true
}

@(private)
formulas_rewrite :: proc "contextless" (s: ^Sheet, rule: Rule) -> bool {
	open := s.tab
	defer s.tab = open
	for i in 0 ..< s.cells.count {
		c := &s.cells.items[i]
		if c.row < 0 || !c.is_formula {
			continue
		}
		s.tab = &s.tabs[c.tab]
		text, ok := formula_rewrite(s, text_of(s, c.source), s.tab, rule, s.made[:formulas.FORMULA_MOST])
		if !ok {
			s.has_failed = true
			return refuse(s, .Long)
		}
		cell_set(s, c.at, text, c.format) or_return
	}
	// A chart stays with its sheet, even if the cells go to another one
	s.tab = &s.tabs[rule.tab]
	if s.chart != .None && !(rule.kind == .Move && rule.to_tab != rule.tab) {
		settings := s.settings
		r := formulas.Reference{cells = settings.chart_range, is_range = true}
		if reference_move(&r, rule) {
			settings.chart_range = r.cells
			settings.chart = .None if r.is_broken else settings.chart
			settings_set(s, settings) or_return
		}
	}
	return true
}

// -- Blocks of cells: what is copied, moved, filled in and sorted --

@(private)
Block_Cell :: struct {
	at:     formulas.Cell, // from the corner
	format: Format,
	text:   Text, // in the bytes of the block
}

Block :: struct {
	range: formulas.Range, // where it is from
	cells: Room(Block_Cell),
	bytes: Room(u8),
}

block_drop :: proc "contextless" (s: ^Sheet, b: ^Block) {
	room_drop(s, &b.cells)
	room_drop(s, &b.bytes)
	b^ = {}
}

// Takes a copy of a range.
block_copy :: proc "contextless" (s: ^Sheet, b: ^Block, range: formulas.Range) -> bool {
	b.range, b.cells.count, b.bytes.count = range, 0, 0
	each: Each
	for c in cell_each(s, range, &each) {
		source := text_of(s, c.source)
		if !room_make(s, &b.cells, 1, CELLS_MOST) || !room_make(s, &b.bytes, len(source), TEXTS_MOST) {
			b.cells.count = 0
			return false
		}
		room_add(&b.cells, Block_Cell{{c.column - range.first.column, c.row - range.first.row}, c.format, {u32(b.bytes.count), c.source.count}})
		copy(b.bytes.items[b.bytes.count:], source)
		b.bytes.count += len(source)
	}
	return true
}

@(private="file")
block_text :: proc "contextless" (b: ^Block, c: Block_Cell) -> string {
	return string(b.bytes.items[c.text.first:][:c.text.count])
}

// Puts the block down once, with its corner there. Where it is blank, so is the sheet then. `moved_from` is the sheet that it
// was on if it is gone there, and nil for a copy.
@(private="file")
block_put :: proc "contextless" (s: ^Sheet, b: ^Block, to: formulas.Cell, moved_from: ^Tab) -> bool {
	columns, rows := formulas.range_size(b.range)
	range := formulas.Range{to, {to.column + i32(columns) - 1, to.row + i32(rows) - 1}}
	if range.last.column >= formulas.COLUMNS_MOST || range.last.row >= formulas.ROWS_MOST {
		if columns == formulas.COLUMNS_MOST || rows == formulas.ROWS_MOST { // whole lines: only what is in them has to fit
			range.last = {min(range.last.column, formulas.COLUMNS_MOST - 1), min(range.last.row, formulas.ROWS_MOST - 1)}
		} else {
			s.has_failed = true
			return refuse(s, .Outside)
		}
	}
	range_clear(s, range, formats = true) or_return
	by := formulas.Cell{to.column - b.range.first.column, to.row - b.range.first.row}
	for c in b.cells.items[:b.cells.count] {
		text, ok := block_text(b, c), true
		if len(text) > 1 && text[0] == '=' && moved_from != s.tab {
			rule := Rule{kind = .Copy, by = by}
			if moved_from != nil {
				rule.kind, rule.range, rule.tab = .Carry, b.range, moved_from.index
			}
			text, ok = formula_rewrite(s, text, s.tab, rule, s.made[:formulas.FORMULA_MOST])
		}
		if !ok {
			s.has_failed = true
			return refuse(s, .Long)
		}
		cell_set(s, {to.column + c.at.column, to.row + c.at.row}, text, c.format) or_return
	}
	return true
}

// Puts a copy into a range, as often as it fits in there, and at least once. Tells what it covers.
block_paste :: proc "contextless" (s: ^Sheet, b: ^Block, into: formulas.Range) -> (range: formulas.Range, ok: bool) {
	columns, rows := formulas.range_size(b.range)
	wide, high := formulas.range_size(into)
	across, down := max(wide / columns, 1), max(high / rows, 1)
	range = {into.first, {into.first.column + i32(across * columns) - 1, into.first.row + i32(down * rows) - 1}}
	for y in 0 ..< down {
		for x in 0 ..< across {
			block_put(s, b, {into.first.column + i32(x * columns), into.first.row + i32(y * rows)}, moved_from = nil) or_return
		}
	}
	return range, true
}

// Moves a range of the open sheet or of another one to a place in the open one, and all references to its cells with it. What
// was there is gone.
range_move :: proc "contextless" (s: ^Sheet, range: formulas.Range, to: formulas.Cell, from: ^Tab = nil) -> bool {
	open := s.tab
	from := from if from != nil else open
	if s.has_failed || range.first == to && from == open {
		return !s.has_failed
	}
	s.tab = from
	is_clear := block_copy(s, &s.scratch, range)
	s.has_failed = !is_clear
	is_clear &&= range_clear(s, range, formats = true)
	s.tab = open
	if !is_clear {
		return false
	}
	block_put(s, &s.scratch, to, moved_from = from) or_return
	by := formulas.Cell{to.column - range.first.column, to.row - range.first.row}
	return formulas_rewrite(s, {kind = .Move, range = range, by = by, tab = from.index, to_tab = open.index})
}

// Continues the first `count` lines of a range to its end, by rows or by columns. With `series`, a constant step between
// numbers or dates goes on, and a single date gets one day more each time; or else they are copied again and again.
range_fill :: proc "contextless" (s: ^Sheet, range: formulas.Range, axis: Axis, count: int, series: bool) -> bool {
	from := range
	columns, rows := formulas.range_size(range)
	lines := rows if axis == .Rows else columns
	if s.has_failed || count >= lines {
		return !s.has_failed
	}
	if axis == .Rows {
		from.last.row = from.first.row + i32(count) - 1
	} else {
		from.last.column = from.first.column + i32(count) - 1
	}
	rest := range
	if axis == .Rows {
		rest.first.row += i32(count)
	} else {
		rest.first.column += i32(count)
	}
	if !block_copy(s, &s.scratch, from) {
		s.has_failed = true
		return false
	}
	range_clear(s, rest, formats = true) or_return
	b := &s.scratch
	for line := count; line < lines; line += 1 {
		for c in b.cells.items[:b.cells.count] {
			place := int(c.at.row if axis == .Rows else c.at.column)
			if place != line % count {
				continue
			}
			by := i32(line - place)
			at := formulas.Cell{from.first.column + c.at.column, from.first.row + c.at.row}
			to := formulas.Cell{at.column, at.row + by} if axis == .Rows else formulas.Cell{at.column + by, at.row}
			text, ok := block_text(b, c), true
			buffer: [formulas.FORMAT_BYTES]u8
			if len(text) > 1 && text[0] == '=' {
				text, ok = formula_rewrite(s, text, s.tab, {kind = .Copy, by = {to.column - at.column, to.row - at.row}}, s.made[:formulas.FORMULA_MOST])
			} else if series {
				if first, step, goes_on := series_find(s, from, axis, at, count); goes_on {
					first.number = formulas.number_round(first.number + step * f64(line), 12, .Near)
					text = formulas.value_text(&buffer, first)
					if s.comma && first.look == .None {
						comma_swap(transmute([]u8)text)
					}
				}
			}
			if !ok {
				s.has_failed = true
				return refuse(s, .Long)
			}
			cell_set(s, to, text, c.format) or_return
		}
	}
	return true
}

// The first of the numbers in the lines to continue, and the step between all of them
@(private="file")
series_find :: proc "contextless" (s: ^Sheet, from: formulas.Range, axis: Axis, at: formulas.Cell, count: int) -> (first: formulas.Value, step: f64, ok: bool) {
	last: f64
	for i in 0 ..< count {
		place := formulas.Cell{at.column, from.first.row + i32(i)} if axis == .Rows else formulas.Cell{from.first.column + i32(i), at.row}
		c := cell_find(s, place)
		if c == nil || c.kind != .Number || c.is_formula || i > 0 && c.look != first.look {
			return
		}
		switch i {
		case 0: first = value_of(s, c)
		case 1: step = c.number - last
		case:
			if !formulas.numbers_equal(c.number - last, step) {
				return
			}
		}
		last = c.number
	}
	if count == 1 {
		return first, 1, first.look == .Date
	}
	return first, step, true
}

// -- Sorting --

@(private="file")
Sort_Row :: struct {
	value: formulas.Value,
	row:   i32,
	back:  bool,
}

// Sorts the rows of a range by one of its columns. Those that are equal keep their order, and blanks come last either
// way. A formula goes on to read the cells of its own row, and otherwise those that it did.
range_sort :: proc "contextless" (s: ^Sheet, range: formulas.Range, column: i32, back: bool) -> bool {
	range := range
	range.last.row = min(range.last.row, i32(s.row_end) - 1)
	if s.has_failed || range.last.row <= range.first.row {
		return !s.has_failed
	}
	if range_waiting(s, {{column, range.first.row}, {column, range.last.row}}) {
		s.has_failed = true
		return refuse(s, .Waiting)
	}
	rows: Room(Sort_Row)
	defer room_drop(s, &rows)
	_, count := formulas.range_size(range)
	if !room_make(s, &rows, count, formulas.ROWS_MOST) || !block_copy(s, &s.scratch, range) {
		s.has_failed = true
		return false
	}
	places: Room(i32) // where each row goes to
	defer room_drop(s, &places)
	if !room_make(s, &places, count, formulas.ROWS_MOST) {
		s.has_failed = true
		return false
	}
	for row in range.first.row ..= range.last.row {
		c := cell_find(s, {column, row})
		room_add(&rows, Sort_Row{value_of(s, c), row - range.first.row, back})
	}
	rank :: proc "contextless" (r: ^Sort_Row) -> int {
		return 2 if r.value.kind == .Blank || r.value.kind == .Text && r.value.text == "" else 1 if r.value.kind == .Error else 0
	}
	dsa.sort(rows.items[:rows.count], proc "contextless" (a, b: ^Sort_Row) -> bool {
		if x, y := rank(a), rank(b); x != y || x > 0 {
			return x < y || x == y && a.row < b.row
		}
		if order := formulas.values_compare(a.value, b.value); order != 0 {
			return (order < 0) != a.back
		}
		return a.row < b.row
	})
	for r, i in rows.items[:rows.count] {
		places.items[r.row] = i32(i)
	}
	range_clear(s, range, formats = true) or_return
	b := &s.scratch
	for c in b.cells.items[:b.cells.count] {
		row := places.items[c.at.row]
		text, ok := block_text(b, c), true
		if len(text) > 1 && text[0] == '=' {
			text, ok = formula_rewrite(s, text, s.tab, {kind = .Row, at = range.first.row + c.at.row, by = {0, row - c.at.row}}, s.made[:formulas.FORMULA_MOST])
		}
		if !ok {
			s.has_failed = true
			return refuse(s, .Long)
		}
		cell_set(s, {range.first.column + c.at.column, range.first.row + row}, text, c.format) or_return
	}
	return true
}

// Whether anything shows the time, as far as it was computed
uses_now :: proc "contextless" (s: ^Sheet) -> bool {
	for &c in s.cells.items[:s.cells.count] {
		if c.row >= 0 && c.uses_now {
			return true
		}
	}
	return false
}

// Computes what shows the time, after `now` was set. Not while something else is still computed: a formula that takes more
// than a minute would begin again and again.
now_update :: proc "contextless" (s: ^Sheet) {
	if is_computing(s) || !uses_now(s) {
		return
	}
	open := s.tab
	defer s.tab = open
	for &c in s.cells.items[:s.cells.count] {
		if c.row >= 0 && c.uses_now {
			s.tab = &s.tabs[c.tab]
			changed_add(s, c.at)
		}
	}
	compute_begin(s, all = s.needs_all)
	s.needs_all = false
	compute_go(s, s.work_at_once)
}

// Computes everything from nothing.
compute_all :: proc "contextless" (s: ^Sheet) {
	compute_begin(s, all = true)
	compute_go(s, s.work_at_once)
}
