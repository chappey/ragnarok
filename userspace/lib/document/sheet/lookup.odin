package lib_sheet

import "lib:document/formulas"

/*
Tables for exact searches in a column, as a sheet with 10000 VLOOKUPs over 10000 rows would read a hundred million cells. One
is made once a column was searched a few times, only from cells that the formula which asks reads itself, as these are
computed by then; it grows when another one reads further down. The rows with the same key are in a list from the top, so
that the first one that is equal is what reading them all would find. They hold until something changes.
*/

LOOKUPS_MOST  :: 4 // our choice, as the next one
LOOKUPS_FIRST :: 8 // searches that read the cells one by one

@(private)
Lookup_Entry :: struct {
	cell: u32, // its index
	next: u32, // with the same key. One more than the index in `entries`, as those of the slots
}

@(private)
Lookup_Slot :: struct {
	key:         u64,
	first, last: u32,
}

@(private)
Lookup :: struct {
	column:  i32,
	tab:     u8, // its sheet
	rows:    [2]i32, // the first, and the one after the last
	entries: Room(Lookup_Entry),
	slots:   Room(Lookup_Slot), // a table with a power of two of places
	used:    u32, // when it was used last. 0 if there is none here
}

@(private)
Lookups :: struct {
	tables: [LOOKUPS_MOST]Lookup,
	asked:  [1024]u8, // searches that had no table. Columns of several sheets can share one, which only makes a table earlier
	clock:  u32,
}

@(private="file")
lookup_drop :: proc "contextless" (s: ^Sheet, t: ^Lookup) {
	room_drop(s, &t.entries)
	room_drop(s, &t.slots)
	t^ = {}
}

@(private)
lookups_clear :: proc "contextless" (s: ^Sheet) {
	l := &s.graph.lookups
	if l.clock == 0 {
		return
	}
	for &t in l.tables {
		lookup_drop(s, &t)
	}
	l^ = {}
}

@(private="file")
slot_find :: proc "contextless" (t: ^Lookup, key: u64) -> ^Lookup_Slot {
	mask := len(t.slots.items) - 1
	place := int(key * 0x9E37_79B9_7F4A_7C15 >> 32) & mask
	for t.slots.items[place].first != 0 && t.slots.items[place].key != key {
		place = (place + 1) & mask
	}
	return &t.slots.items[place]
}

// A table for a column, or nil if there is none yet, or no memory for it
@(private="file")
lookup_table :: proc "contextless" (s: ^Sheet, r: formulas.Area) -> ^Lookup {
	l := &s.graph.lookups
	l.clock += 1
	oldest := &l.tables[0]
	for &t in l.tables {
		if t.used != 0 && t.column == r.first.column && i32(t.tab) == r.tab {
			t.used = l.clock
			return &t
		}
		oldest = &t if t.used < oldest.used else oldest
	}
	asked := &l.asked[(r.first.column + 97 * r.tab) % len(l.asked)]
	if asked^ < LOOKUPS_FIRST {
		asked^ += 1
		return nil
	}
	asked^ = 0
	lookup_drop(s, oldest)
	count, size := int(s.tabs[r.tab].columns[r.first.column]), 16
	for size < 2 * count {
		size *= 2
	}
	if !room_make(s, &oldest.entries, max(count, 1), CELLS_MOST) || !room_make(s, &oldest.slots, size, 1 << 20) {
		lookup_drop(s, oldest)
		return nil
	}
	oldest.column, oldest.tab, oldest.rows, oldest.used = r.first.column, u8(r.tab), r.first.row, l.clock
	return oldest
}

@(private)
lookup_find :: proc "contextless" (cells: ^formulas.Cells, r: formulas.Area, wanted: formulas.Value) -> (at: formulas.Cell, found, known: bool) {
	s := (^Sheet)(cells.user_ptr)
	t := lookup_table(s, r)
	if t == nil {
		return
	}
	if r.first.row < t.rows[0] || r.first.row > t.rows[1] { // what is between them may not be computed yet
		for &slot in t.slots.items {
			slot = {}
		}
		s.graph.left -= len(t.slots.items) / 16
		t.entries.count, t.rows = 0, r.first.row
	}
	for end := min(r.last.row + 1, i32(s.tabs[r.tab].row_end)); t.rows[1] < end; t.rows[1] += 1 {
		left := left_of(&s.graph)
		if left^ <= 0 {
			cells.stopped = true
			return
		}
		left^ -= 1
		c := cell_find(s, {t.column, t.rows[1]}, &s.tabs[r.tab])
		if c == nil || c.source.count == 0 {
			continue
		}
		s.graph.left -= int(c.result.count / 64) if c.kind == .Text else 0
		key, _, can_match := formulas.lookup_key(value_of(s, c))
		if !can_match {
			continue
		}
		room_add(&t.entries, Lookup_Entry{cell = u32(index_of(s, c))})
		slot := slot_find(t, key)
		if slot.first == 0 {
			slot.key, slot.first = key, u32(t.entries.count)
		} else {
			t.entries.items[slot.last - 1].next = u32(t.entries.count)
		}
		slot.last = u32(t.entries.count)
	}
	key, is_number, can_match := formulas.lookup_key(wanted)
	if !can_match {
		return {}, false, true
	}
	for near in (u64(0) if is_number else 1) ..= (u64(2) if is_number else 1) {
		for e := slot_find(t, key + near - 1).first; e != 0; e = t.entries.items[e - 1].next {
			s.graph.left -= 1
			c := &s.cells.items[t.entries.items[e - 1].cell]
			if c.row > r.last.row || found && c.row >= at.row {
				break
			}
			if c.row >= r.first.row && formulas.lookup_equal(wanted, value_of(s, c)) {
				at, found = c.at, true
				break
			}
		}
	}
	return at, found, true
}