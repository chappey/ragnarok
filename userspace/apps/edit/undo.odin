package edit

import "base:intrinsics"

/*
What undo takes back: a log of edits, one behind the other. Each has its changes, the selections before and after it,
and the bytes that went and came. Typing on is one edit with what was typed before, however many cursors there are.
Once the log is full, the oldest edits are forgotten.
*/

@(private="file")
Record :: struct {
	size:              i32, // of all of it, with what is behind this
	before:            i32, // the size of the record before it, or 0
	group:             i32, // edits that are undone together
	changes:           i32,
	removed, inserted: i32, // bytes of all changes together
	// Behind it: the changes, the selections before, the bytes removed and inserted, and the selections after.
	from, to:          i32, // how many selections there are
	from_primary, to_primary: i32,
	from_gaps, to_gaps: b32,
}

@(private="file")
Place_Pair :: [2]i32 // the anchor and the head of a selection

@(private="file")
PADDING :: 4 // everything in the log begins at a multiple of it

undo_forget :: proc "contextless" () {
	g.undo_end, g.undo_next, g.undo_last, g.undo_clean = 0, 0, -1, 0
}

// The text is what is in the file now.
undo_clean :: proc "contextless" () {
	g.undo_clean = g.undo_next
	g.group += 1
	g.modified = false
}

@(private="file")
record_at :: proc "contextless" (at: int) -> ^Record {
	return (^Record)(&g.undo[at])
}

// The parts behind a record
@(private="file")
Parts :: struct {
	changes:           [^]Change,
	from:              [^]Place_Pair,
	removed, inserted: [^]u8,
	to:                [^]Place_Pair,
}

@(private="file")
parts_of :: proc "contextless" (r: ^Record) -> (p: Parts) {
	at := ([^]u8)(r)[size_of(Record):]
	p.changes = ([^]Change)(at)
	at = at[int(r.changes) * size_of(Change):]
	p.from = ([^]Place_Pair)(at)
	p.removed = at[int(r.from) * size_of(Place_Pair):]
	p.inserted = p.removed[r.removed:]
	p.to = ([^]Place_Pair)(p.removed[padded(int(r.removed + r.inserted)):])
	return
}

@(private="file")
padded :: proc "contextless" (bytes: int) -> int {
	return (bytes + PADDING - 1) / PADDING * PADDING
}

@(private="file")
record_bytes :: proc "contextless" (changes, from, bytes, to: int) -> int {
	return size_of(Record) + changes * size_of(Change) + from * size_of(Place_Pair) + padded(bytes) + to * size_of(Place_Pair)
}

// Room for so many bytes behind the end of the log. The oldest groups go if there is none.
@(private="file")
log_room :: proc "contextless" (bytes: int) -> bool {
	if memory_grow(&g.undo, &g.undo_room, g.undo_end + bytes, g.undo_end, UNDO_MOST) {
		return true
	}
	gone, last_group := 0, i32(-1)
	for at := 0; at < g.undo_end; {
		r := record_at(at)
		if r.group != last_group { // it can begin here
			gone = at
			if at >= g.undo_room / 4 && g.undo_end - at + bytes <= g.undo_room {
				break
			}
		}
		last_group = r.group
		at += int(r.size)
		gone = at
	}
	if gone == g.undo_end {
		undo_forget()
		g.undo_clean = -1
		return memory_grow(&g.undo, &g.undo_room, bytes, 0, UNDO_MOST)
	}
	intrinsics.mem_copy(g.undo, &g.undo[gone], g.undo_end - gone)
	g.undo_end -= gone
	g.undo_next -= gone
	g.undo_last -= gone
	g.undo_clean = max(g.undo_clean - gone, -1)
	record_at(0).before = 0
	return true
}

// Writes down the edit that is in g_edit, before it is made. False if there is no room for it.
remember :: proc "contextless" () -> bool {
	e := &g_edit
	removed := 0
	for c in e.changes[:e.count] {
		removed += int(c.removed)
	}
	s := selections()
	if g.undo_next < g.undo_end { // what was undone cannot be done again now
		g.undo_end = g.undo_next
		if g.undo_clean > g.undo_end {
			g.undo_clean = -1
		}
	}
	if record_join() {
		return true
	}
	to_most := max(e.fresh.count, s.count)
	log_room(record_bytes(e.count, s.count, removed + e.used, to_most)) or_return
	r := record_at(g.undo_end)
	r^ = {
		before = i32(g.undo_end - g.undo_last) if g.undo_last >= 0 else 0, group = i32(g.group), changes = i32(e.count),
		removed = i32(removed), inserted = i32(e.used), from = i32(s.count), from_primary = i32(s.primary), from_gaps = b32(e.from_gaps),
	}
	p := parts_of(r)
	copy(p.changes[:e.count], e.changes[:e.count])
	for range, i in s.ranges[:s.count] {
		p.from[i] = {i32(range.anchor), i32(range.head)}
	}
	at := 0
	for c in e.changes[:e.count] {
		at += copy(p.removed[at:][:int(c.removed)], g.text[int(c.at):][:int(c.removed)])
	}
	copy(p.inserted[:e.used], e.bytes[:e.used])
	g.undo_last = g.undo_end
	return true
}

/*
If the edit goes on with the last one, both become one: the same number of changes in the same group, each at what the
other left there or right beside it. So a word that is typed is one record, and so is what Backspace takes out of it.
The new record is put together behind the old one, and then takes its place.
*/
@(private="file")
record_join :: proc "contextless" () -> bool {
	e := &g_edit
	if g.undo_last < 0 || g.undo_clean == g.undo_end {
		return false
	}
	old := record_at(g.undo_last)
	if int(old.group) != g.group || int(old.changes) != e.count {
		return false
	}
	p := parts_of(old)
	// How much of the text beside its place each change takes as well
	beside :: proc "contextless" (start, end: int, c: Change) -> (left, right: int) {
		return max(start - int(c.at), 0), max(int(c.at + c.removed) - end, 0)
	}
	removed, inserted, shift, behind := 0, 0, 0, 0
	for c, i in e.changes[:e.count] {
		o := p.changes[i]
		start := int(o.at) + shift
		end := start + int(o.inserted)
		shift += int(o.inserted - o.removed)
		next := int(p.changes[i + 1].at) + shift if i + 1 < e.count else g.count
		if int(c.at) > end || int(c.at + c.removed) < start || int(c.at) < behind || int(c.at + c.removed) > next {
			return false
		}
		behind = end
		left, right := beside(start, end, c)
		removed += int(o.removed) + left + right
		inserted += int(o.inserted + c.inserted - c.removed) + left + right
	}
	to_most := max(e.fresh.count, selections().count)
	size := record_bytes(e.count, int(old.from), removed + inserted, to_most)
	if !memory_grow(&g.undo, &g.undo_room, g.undo_end + size, g.undo_end, UNDO_MOST) {
		return false
	}
	old = record_at(g.undo_last)
	p = parts_of(old)
	r := record_at(g.undo_end)
	r^ = old^
	r.removed, r.inserted = i32(removed), i32(inserted)
	q := parts_of(r)
	copy(q.from[:old.from], p.from[:old.from])
	shift = 0
	old_removed, old_inserted, came := p.removed, p.inserted, e.bytes
	at_removed, at_inserted := 0, 0
	for c, i in e.changes[:e.count] {
		o := p.changes[i]
		start := int(o.at) + shift
		end := start + int(o.inserted)
		shift += int(o.inserted - o.removed)
		left, right := beside(start, end, c)
		q.changes[i] = {o.at - i32(left), o.removed + i32(left + right), o.inserted + c.inserted - c.removed + i32(left + right)}
		at_removed += copy(q.removed[at_removed:][:left], g.text[start - left:][:left])
		at_removed += copy(q.removed[at_removed:][:int(o.removed)], old_removed[:o.removed])
		at_removed += copy(q.removed[at_removed:][:right], g.text[end:][:right])
		head := max(int(c.at) - start, 0) // of what the old one has put there, this much stays
		tail := max(end - int(c.at + c.removed), 0)
		at_inserted += copy(q.inserted[at_inserted:][:head], old_inserted[:head])
		at_inserted += copy(q.inserted[at_inserted:][:int(c.inserted)], came[:c.inserted])
		at_inserted += copy(q.inserted[at_inserted:][:tail], old_inserted[int(o.inserted) - tail:][:tail])
		old_removed, old_inserted, came = old_removed[o.removed:], old_inserted[o.inserted:], came[c.inserted:]
	}
	intrinsics.mem_copy(old, r, size)
	return true
}

// Adds the selections, once the edit is made. There is room for them.
remember_after :: proc "contextless" () {
	r := record_at(g.undo_last)
	s := selections()
	r.to, r.to_primary, r.to_gaps = i32(s.count), i32(s.primary), b32(are_gaps())
	p := parts_of(r)
	for range, i in s.ranges[:s.count] {
		p.to[i] = {i32(range.anchor), i32(range.head)}
	}
	r.size = i32(record_bytes(int(r.changes), int(r.from), int(r.removed + r.inserted), s.count))
	g.undo_end = g.undo_last + int(r.size)
	g.undo_next = g.undo_end
	g.modified = true
}

// Take back a group of edits, or do it again, with the selections that were there. False: there is none.
undo :: proc "contextless" () -> bool {
	if g.undo_last < 0 {
		return false
	}
	group := record_at(g.undo_last).group
	r: ^Record
	for g.undo_last >= 0 && record_at(g.undo_last).group == group {
		r = record_at(g.undo_last)
		p, e := parts_of(r), &g_edit
		e.count, e.shifts[0], e.starts_stay = int(r.changes), 0, false
		shift := i32(0)
		for i in 0 ..< e.count {
			c := p.changes[i]
			e.changes[i] = {c.at + shift, c.inserted, c.removed}
			shift += c.inserted - c.removed
		}
		apply(p.removed)
		g.undo_next = g.undo_last
		g.undo_last = g.undo_last - int(r.before) if r.before > 0 else -1
	}
	selections_restore(parts_of(r).from[:r.from], int(r.from_primary), bool(r.from_gaps))
	undo_done()
	return true
}

redo :: proc "contextless" () -> bool {
	if g.undo_next >= g.undo_end {
		return false
	}
	group := record_at(g.undo_next).group
	r: ^Record
	for g.undo_next < g.undo_end && record_at(g.undo_next).group == group {
		r = record_at(g.undo_next)
		p, e := parts_of(r), &g_edit
		e.count, e.shifts[0], e.starts_stay = int(r.changes), 0, false
		copy(e.changes[:e.count], p.changes[:e.count])
		apply(p.inserted)
		g.undo_last = g.undo_next
		g.undo_next += int(r.size)
	}
	selections_restore(parts_of(r).to[:r.to], int(r.to_primary), bool(r.to_gaps))
	undo_done()
	return true
}

@(private="file")
undo_done :: proc "contextless" () {
	g.group += 1
	g.modified = g.stale || g.undo_next != g.undo_clean
}

// Puts selections back that were made in the mode they came from, or in another.
@(private="file")
selections_restore :: proc "contextless" (pairs: []Place_Pair, primary: int, gaps: bool) {
	s := selections()
	s.count, s.primary = 0, clamp(primary, 0, max(len(pairs) - 1, 0))
	for pair in pairs[:min(len(pairs), len(s.ranges))] {
		range := Range{int(pair[0]), int(pair[1]), -1}
		if gaps && !are_gaps() {
			range = range_closed(range)
		} else if are_gaps() {
			range.anchor = range.head
		}
		s.ranges[s.count] = range
		s.count += 1
	}
	selections_fix(s)
}