#+vet !unused-procedures
package lib_sheet

import "lib:calc"

/*
Which formulas read a cell, and the order to compute them in.

A formula with SUM(A1:A50000) would need 50000 links to its cells. Instead its rows are cut into blocks of 1, 2, 4 and so
on, each of which begins at a multiple of its size, so there are at most two of each size. A cell is in one block of each
size, and finds all formulas that read it by looking at those 19. The blocks of ranges of one column are kept for that
column, and the others for all columns, with a check.

A change marks whatever depends on it, counts for each formula how many of those it has to wait for, and computes one
once that is 0 (Kahn's algorithm). What is left over then waits for itself, or for one that does. The circles among
them are found with Tarjan's, and get an error; what only reads them is computed as usual, and gets that error by it.
Nothing here calls itself, so a chain of formulas can be as long as the sheet.
*/

LEVELS       :: 19 // blocks of up to 2^18 rows
EDGES_MOST   :: 1 << 20 // our choice

#assert(calc.ROWS_MOST == 1 << (LEVELS - 1))

@(private)
Edge :: struct {
	owner:    u32, // index of the cell with the formula
	columns:  [2]i16, // first and last
	next:     u32, // of the same block, one more than the index as all of these
	previous: u32,
	own_next: u32, // of the same formula
	block:    u32, // its place in the table
}

@(private)
Block_Slot :: struct {
	key:   u64, // 0 if there is none
	first: u32, // edge
}

@(private)
Graph :: struct {
	edges:       Room(Edge),
	free_first:  u32, // through `next`
	free_count:  int,
	blocks:      Room(Block_Slot), // a table with a power of two of places
	block_count: int, // also those that have no edges any more
	levels:      [LEVELS]u32, // edges with blocks of that size
	is_stale:    bool, // it is made anew before anything is computed
	changed:     Room(calc.Cell), // since the last time
	order, ready: Room(u32), // of cells, while computing
	round:       u32,
	calc_cells:  calc.Cells,
}

graph_clear :: proc "contextless" (s: ^Sheet) {
	edges_clear(s)
	s.graph.changed.count = 0
	s.graph.is_stale = false
}

@(private="file")
edges_clear :: proc "contextless" (s: ^Sheet) {
	g := &s.graph
	g.edges.count, g.free_first, g.free_count, g.block_count = 0, 0, 0, 0
	g.levels = {}
	for &slot in g.blocks.items {
		slot = {}
	}
}

// Nothing is right any more, as cells have moved.
@(private)
graph_stale :: proc "contextless" (s: ^Sheet) {
	if !s.graph.is_stale {
		s.graph.is_stale = true
		edges_clear(s)
		for &c in s.cells.items[:s.cells.count] {
			c.first_edge = 0 if c.row >= 0 else c.first_edge
		}
	}
}

// The lists that computing needs grow together with the cells, so that it never lacks memory later.
@(private)
graph_room :: proc "contextless" (s: ^Sheet) -> bool {
	g := &s.graph
	g.order.count, g.ready.count = 0, 0
	for list in ([4]^Room(u32){&g.order, &g.ready, &s.sorting[0], &s.sorting[1]}) {
		if count := len(s.cells.items); len(list.items) < count {
			room_make(s, list, count - list.count, CELLS_MOST) or_return
		}
	}
	return true
}

@(private)
changed_add :: proc "contextless" (s: ^Sheet, at: calc.Cell) {
	if s.graph.is_stale || s.needs_all {
		return
	}
	if refusal := s.refusal; !room_make(s, &s.graph.changed, 1, 1 << 24) { // then all are computed
		s.refusal, s.needs_all = refusal, true
		return
	}
	room_add(&s.graph.changed, at)
}

// -- Edges --

@(private="file")
Span :: struct {
	level, index: int,
	key:          u64,
	columns:      [2]i16,
}

@(private="file")
block_key :: proc "contextless" (level, index: int, column: i32) -> u64 { // with column -1 for all
	return 1 << 40 | u64(level) << 32 | u64(index) << 10 | u64(column + 1)
}

// The next block of the rows from `low` up to but without `high`, of which the ones before are taken away
@(private="file")
span_next :: proc "contextless" (r: calc.Range, low, high, level: ^int) -> (span: Span, ok: bool) {
	for low^ < high^ {
		index := -1
		if low^ & 1 != 0 {
			index = low^
			low^ += 1
		} else if high^ & 1 != 0 {
			high^ -= 1
			index = high^
		}
		if index >= 0 {
			column := r.first.column if r.first.column == r.last.column else -1
			return {level^, index, block_key(level^, index, column), {i16(r.first.column), i16(r.last.column)}}, true
		}
		low^ >>= 1
		high^ >>= 1
		level^ += 1
	}
	return
}

// Room for all edges of a formula
@(private)
edges_room :: proc "contextless" (s: ^Sheet, formula: string) -> bool {
	g := &s.graph
	count, at := 0, 0
	for {
		r, _ := calc.reference_next(formula, &at) or_break
		if !r.is_broken {
			range := calc.range_make(r.first, r.last)
			low, high, level := int(range.first.row), int(range.last.row) + 1, 0
			for _ in span_next(range, &low, &high, &level) {
				count += 1
			}
		}
	}
	if g.edges.count - g.free_count + count > EDGES_MOST {
		return refuse(s, .References)
	}
	if g.free_count < count && !room_make(s, &g.edges, count, EDGES_MOST) {
		if s.refusal == .None {
			s.refusal = .References
		}
		return false
	}
	if 2 * (g.block_count + count) > len(g.blocks.items) {
		size := max(1024, len(g.blocks.items))
		for 2 * (g.block_count + count) > size {
			size *= 2
		}
		bytes := s.memory.take(size * size_of(Block_Slot))
		if bytes == nil {
			if 8 * (g.block_count + count) < 7 * len(g.blocks.items) { // it only gets slower
				return true
			}
			return refuse(s, .Memory)
		}
		old := g.blocks
		g.blocks.items = ([^]Block_Slot)(raw_data(bytes))[:size]
		g.block_count = 0
		for slot in old.items {
			if slot.first == 0 { // nobody reads it any more
				continue
			}
			place := block_place(g, slot.key)
			g.blocks.items[place] = slot
			g.block_count += 1
			for e := slot.first; e != 0; e = g.edges.items[e - 1].next {
				g.edges.items[e - 1].block = u32(place)
			}
		}
		room_drop(s, &old)
	}
	return true
}

// Where that key is, or a free place for it
@(private="file")
block_place :: proc "contextless" (g: ^Graph, key: u64) -> int {
	mask := len(g.blocks.items) - 1
	place := int(key * 0x9E37_79B9_7F4A_7C15 >> 32) & mask
	for g.blocks.items[place].key != 0 && g.blocks.items[place].key != key {
		place = (place + 1) & mask
	}
	return place
}

@(private)
edges_add :: proc "contextless" (s: ^Sheet, index: int) {
	g := &s.graph
	formula, at := text_of(s, s.cells.items[index].source)[1:], 0
	for {
		r, _ := calc.reference_next(formula, &at) or_break
		if r.is_broken {
			continue
		}
		range := calc.range_make(r.first, r.last)
		low, high, level := int(range.first.row), int(range.last.row) + 1, 0
		for span in span_next(range, &low, &high, &level) {
			e := g.free_first
			if e != 0 {
				g.free_first = g.edges.items[e - 1].next
				g.free_count -= 1
			} else {
				g.edges.count += 1
				e = u32(g.edges.count)
			}
			place := block_place(g, span.key)
			slot := &g.blocks.items[place]
			if slot.key == 0 {
				slot.key = span.key
				g.block_count += 1
			}
			if slot.first != 0 {
				g.edges.items[slot.first - 1].previous = e
			}
			g.edges.items[e - 1] = {u32(index), span.columns, slot.first, 0, s.cells.items[index].first_edge, u32(place)}
			slot.first = e
			s.cells.items[index].first_edge = e
			g.levels[span.level] += 1
		}
	}
}

@(private)
edges_remove :: proc "contextless" (s: ^Sheet, index: int) {
	g := &s.graph
	for e := s.cells.items[index].first_edge; e != 0; {
		edge := &g.edges.items[e - 1]
		slot := &g.blocks.items[edge.block]
		if edge.previous != 0 {
			g.edges.items[edge.previous - 1].next = edge.next
		} else {
			slot.first = edge.next
		}
		if edge.next != 0 {
			g.edges.items[edge.next - 1].previous = edge.previous
		}
		g.levels[slot.key >> 32 & 0xFF] -= 1
		own_next := edge.own_next
		edge.next = g.free_first
		g.free_first = e
		g.free_count += 1
		e = own_next
	}
	s.cells.items[index].first_edge = 0
}

// The formulas that read a cell, one after the other
@(private)
Readers :: struct {
	at:   calc.Cell,
	step: int, // two for each size of blocks
	edge: u32,
}

@(private)
reader_next :: proc "contextless" (s: ^Sheet, r: ^Readers) -> (index: int, ok: bool) {
	g := &s.graph
	for {
		for r.edge != 0 {
			edge := &g.edges.items[r.edge - 1]
			r.edge = edge.next
			if r.at.column >= i32(edge.columns[0]) && r.at.column <= i32(edge.columns[1]) {
				return int(edge.owner), true
			}
		}
		if r.step == 2 * LEVELS || len(g.blocks.items) == 0 {
			return 0, false
		}
		level := r.step / 2
		if g.levels[level] == 0 {
			r.step = 2 * (level + 1)
			continue
		}
		key := block_key(level, int(r.at.row) >> uint(level), r.at.column if r.step % 2 == 0 else -1)
		r.step += 1
		r.edge = g.blocks.items[block_place(g, key)].first
	}
}

// -- Computing --

// All edges from nothing. False if there is no room.
@(private)
graph_make :: proc "contextless" (s: ^Sheet) -> bool {
	graph_stale(s)
	for i in 0 ..< s.cells.count {
		c := &s.cells.items[i]
		if c.row >= 0 && c.is_formula {
			if !edges_room(s, text_of(s, c.source)[1:]) {
				s.graph.is_stale = false // so that the first ones go too
				graph_stale(s)
				return false
			}
			edges_add(s, i)
		}
	}
	s.graph.is_stale = false
	return true
}

// Computes what has changed and all that depends on it, or everything.
@(private)
compute :: proc "contextless" (s: ^Sheet, all: bool) {
	g := &s.graph
	g.round += 1
	g.order.count, g.ready.count = 0, 0
	if all {
		for i in 0 ..< s.cells.count {
			if s.cells.items[i].row >= 0 && s.cells.items[i].is_formula {
				mark(s, i)
			}
		}
	} else {
		for at in g.changed.items[:g.changed.count] {
			if c := cell_find(s, at); c != nil && c.is_formula {
				mark(s, index_of(s, c))
			}
			readers := Readers{at = at}
			for i in reader_next(s, &readers) {
				mark(s, i)
			}
		}
		for done := 0; done < g.order.count; done += 1 {
			readers := Readers{at = s.cells.items[g.order.items[done]].at}
			for i in reader_next(s, &readers) {
				mark(s, i)
			}
		}
	}
	g.changed.count = 0
	for index in g.order.items[:g.order.count] {
		readers := Readers{at = s.cells.items[index].at}
		for i in reader_next(s, &readers) {
			s.cells.items[i].waiting += 1
		}
	}
	for index in g.order.items[:g.order.count] {
		if s.cells.items[index].waiting == 0 {
			room_add(&g.ready, index)
		}
	}
	done := 0
	ready_compute(s, &done)
	if done < g.order.count {
		circles_mark(s)
		ready_compute(s, &done)
	}
	s.revision += 1
}

@(private="file")
mark :: proc "contextless" (s: ^Sheet, index: int) {
	c := &s.cells.items[index]
	if c.round != s.graph.round {
		c.round, c.waiting, c.is_circle = s.graph.round, 0, false
		room_add(&s.graph.order, u32(index))
	}
}

@(private="file")
ready_compute :: proc "contextless" (s: ^Sheet, done: ^int) {
	g := &s.graph
	for ; done^ < g.ready.count; done^ += 1 {
		index := int(g.ready.items[done^])
		c := &s.cells.items[index]
		if !c.is_circle {
			formula_compute(s, c)
		}
		readers := Readers{at = c.at}
		for i in reader_next(s, &readers) {
			if reader := &s.cells.items[i]; !reader.is_circle {
				if reader.waiting -= 1; reader.waiting == 0 {
					room_add(&g.ready, u32(i))
				}
			}
		}
	}
}

@(private="file")
formula_compute :: proc "contextless" (s: ^Sheet, c: ^Record) {
	cells := &s.graph.calc_cells
	cells^ = {user_ptr = s, here = c.at, now = s.now, texts = s.made[:CELL_TEXT_MOST]}
	cells.read = proc "contextless" (cells: ^calc.Cells, at: calc.Cell) -> calc.Value {
		s := (^Sheet)(cells.user_ptr)
		return value_of(s, cell_find(s, at))
	}
	cells.next = proc "contextless" (cells: ^calc.Cells, range: calc.Range, walk: ^calc.Walk) -> (value: calc.Value, at: calc.Cell, ok: bool) {
		s := (^Sheet)(cells.user_ptr)
		c := cell_next(s, range, walk) or_return
		return value_of(s, c), c.at, true
	}
	value, error, _ := calc.evaluate(text_of(s, c.source)[1:], {cells = cells})
	if error != .None {
		value = calc.error_value(error)
	}
	if value.kind == .Blank {
		value = {} // =A1 is 0 if that is blank
	}
	if value.kind == .Text && value.text != text_of(s, c.result) {
		if u32(len(value.text)) <= c.result.count {
			copy(s.texts.items[c.result.first:], value.text)
			c.result.count = u32(len(value.text))
		} else if put, ok := text_put(s, value.text); ok {
			c.result = put
		} else {
			value = calc.error_value(.No_Memory)
		}
	}
	c.kind, c.look, c.error, c.number, c.uses_now = value.kind, value.look, value.error, value.number, cells.uses_now
}

@(private="file")
Step :: struct {
	index:   u32,
	readers: Readers,
}

@(private="file")
Place :: struct {
	number, low: u32, // in the order that they were found in, from 1
	is_open:     bool,
}

// https://doi.org/10.1137/0201010, with a list of steps where that calls itself. A cell is on a circle if a group of
// more than one can all reach each other, or if it reads itself. Without the memory for this, all that is left counts.
@(private="file")
circles_mark :: proc "contextless" (s: ^Sheet) {
	g := &s.graph
	places: Room(Place)
	steps: Room(Step)
	open: Room(u32)
	refusal := s.refusal
	defer {
		room_drop(s, &places)
		room_drop(s, &steps)
		room_drop(s, &open)
		s.refusal = refusal
	}
	left := g.order.count - g.ready.count + 1
	circle_set :: proc "contextless" (s: ^Sheet, index: int) {
		c := &s.cells.items[index]
		c.is_circle, c.kind, c.error, c.look, c.number = true, .Error, .Circle, .None, 0
		room_add(&s.graph.ready, u32(index))
	}
	if !room_make(s, &places, s.cells.count, CELLS_MOST) || !room_make(s, &steps, left, CELLS_MOST + 1) || !room_make(s, &open, left, CELLS_MOST + 1) {
		for index in g.order.items[:g.order.count] {
			if s.cells.items[index].waiting > 0 {
				circle_set(s, int(index))
			}
		}
		return
	}
	found := u32(0)
	for root in g.order.items[:g.order.count] {
		if s.cells.items[root].waiting == 0 || places.items[root].number != 0 || s.cells.items[root].is_circle {
			continue
		}
		steps.count = 0
		room_add(&steps, Step{root, {at = s.cells.items[root].at}})
		found += 1
		places.items[root] = {found, found, true}
		room_add(&open, root)
		for steps.count > 0 {
			step := &steps.items[steps.count - 1]
			place := &places.items[step.index]
			if i, more := reader_next(s, &step.readers); more {
				if s.cells.items[i].waiting == 0 { // it is not left over
					continue
				}
				if next := &places.items[i]; next.number == 0 {
					found += 1
					next^ = {found, found, true}
					room_add(&open, u32(i))
					room_add(&steps, Step{u32(i), {at = s.cells.items[i].at}})
				} else if next.is_open {
					place.low = min(place.low, next.number)
				}
				continue
			}
			index := step.index
			steps.count -= 1
			if steps.count > 0 {
				above := &places.items[steps.items[steps.count - 1].index]
				above.low = min(above.low, place.low)
			}
			if place.low != place.number {
				continue
			}
			is_alone := open.items[open.count - 1] == index
			reads_itself := false
			if is_alone {
				readers := Readers{at = s.cells.items[index].at}
				for i in reader_next(s, &readers) {
					reads_itself |= i == int(index)
				}
			}
			for {
				open.count -= 1
				member := open.items[open.count]
				places.items[member].is_open = false
				if !is_alone || reads_itself {
					circle_set(s, int(member))
				}
				if member == index {
					break
				}
			}
		}
	}
}

// -- For the user --

// The cells of the shortest circle through one that is on a circle, each of which reads the next, such as "B1 > C4 > B1".
circle_text :: proc "contextless" (s: ^Sheet, at: calc.Cell, buffer: []u8) -> string {
	g := &s.graph
	start := cell_find(s, at)
	if start == nil || !start.is_circle {
		return ""
	}
	g.round += 1
	g.order.count = 0
	mark_only :: proc "contextless" (s: ^Sheet, index: int, from: u32) {
		c := &s.cells.items[index]
		if c.is_circle && c.round != s.graph.round {
			c.round, c.waiting = s.graph.round, from
			room_add(&s.graph.order, u32(index))
		}
	}
	first := index_of(s, start)
	last := -1
	readers := Readers{at = at}
	for i in reader_next(s, &readers) {
		mark_only(s, i, max(u32))
	}
	for done := 0; done < g.order.count && last < 0; done += 1 {
		if int(g.order.items[done]) == first {
			last = done
			break
		}
		readers = {at = s.cells.items[g.order.items[done]].at}
		for i in reader_next(s, &readers) {
			mark_only(s, i, u32(done))
		}
	}
	count := 0
	for last >= 0 {
		c := &s.cells.items[g.order.items[last]]
		if count + 32 > len(buffer) {
			count += copy(buffer[count:], "... > ")
			break
		}
		count += calc.cell_write(buffer[count:], c.at)
		count += copy(buffer[count:], " > ")
		last = int(c.waiting) if c.waiting != max(u32) else -1
	}
	if count + 12 > len(buffer) {
		return ""
	}
	return string(buffer[:count + calc.cell_write(buffer[count:], at)])
}

// The cell that an error comes from, which can be the one itself
error_origin :: proc "contextless" (s: ^Sheet, at: calc.Cell) -> calc.Cell {
	origin := at
	next: for _ in 0 ..< 1000 { // our choice
		c := cell_find(s, origin)
		if c == nil || c.kind != .Error || !c.is_formula || c.is_circle {
			break
		}
		formula, place := text_of(s, c.source)[1:], 0
		for {
			r, _ := calc.reference_next(formula, &place) or_break
			if r.is_broken {
				continue
			}
			walk: calc.Walk
			for read in cell_next(s, calc.range_make(r.first, r.last), &walk) {
				if read.kind == .Error && read.error == c.error {
					origin = read.at
					continue next
				}
			}
		}
		break
	}
	return origin
}
