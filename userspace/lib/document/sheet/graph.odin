#+vet !unused-procedures
package lib_sheet

import "lib:document/formulas"

/*
Which formulas read a cell, and the order to compute them in.

A formula with SUM(A1:A50000) would need 50000 links to its cells. Instead its rows are cut into blocks of 1, 2, 4 and so
on, each of which begins at a multiple of its size, so there are at most two of each size. A cell is in one block of each
size, and finds all formulas that read it by looking at those 19. The blocks of ranges of one column are kept for that
column, and the others for all columns, one behind the other. All that is on another sheet has other blocks.

A change marks whatever depends on it, counts for each formula how many of those it has to wait for, and computes one
once that is 0 (Kahn's algorithm). It is blocks that formulas wait for, and blocks that wait for the cells in them, or
10000 formulas that read the same 10000 others would be a hundred million things to count. What is left over then waits
for itself, or for one that does. The circles among
them are found with Tarjan's, and get an error; what only reads them is computed as usual, and gets that error by it.
Nothing here calls itself, so a chain of formulas can be as long as the sheet.

A sheet can need hours for that, so all of it stops after so much work and goes on when it is asked again. Until then the
cells that are still to come are known as such. A change in the middle begins again with what it touches and what was still
to come; what is done stays.
*/

LEVELS       :: 19 // blocks of up to 2^18 rows
EDGES_MOST   :: 1 << 20 // our choice, as the next one
LEAST_WORK   :: 256

#assert(formulas.ROWS_MOST == 1 << (LEVELS - 1))

@(private)
Edge :: struct {
	owner:    u32, // index of the cell with the formula
	next:     u32, // of the same block, one more than the index as all of these
	previous: u32,
	own_next: u32, // of the same formula
	block:    u32, // its index
}

// A cell of any sheet
@(private)
Tab_Cell :: struct {
	using at: formulas.Cell,
	tab:      u8,
}

@(private)
place_of :: proc "contextless" (c: ^Record) -> Tab_Cell {
	return {c.at, c.tab}
}

// Some rows of some columns that formulas read
@(private)
Row_Block :: struct {
	first:   u32, // edge
	next:    u32, // with the same rows and other columns
	columns: [2]i16, // first and last
	level:   u32,
	round:   u32, // the last one that looked at it
	waiting: u32, // cells in it that are still to come
}

@(private)
Block_Slot :: struct {
	key:   u64, // 0 if there is none
	first: u32, // block
}

@(private)
Graph :: struct {
	edges:       Room(Edge),
	free_first:  u32, // through `next`
	free_count:  int,
	blocks:      Room(Row_Block), // also those that have no edges any more
	slots:       Room(Block_Slot), // a table of them with a power of two of places
	levels:      [LEVELS]u32, // edges with blocks of that size
	is_stale:    bool, // it is made anew before anything is computed
	changed:     Room(Tab_Cell), // since the last time
	order, ready: Room(u32), // of cells, while computing
	round:       u32,
	calc_cells:  formulas.Cells,
	phase:       Phase,
	at:          int, // in the list of the phase
	at_ready:    int, // where to go on in `ready` after the circles
	item_open:   bool, // `readers` is in the middle of that one
	touched:     Blocks_At,
	edge:        u32, // the next one of that block
	left:        int, // cells and edges to look at until it stops
	least:       int, // cells that a formula may read all the same
	computed:    int,
	progress:    formulas.Progress, // of one formula
	progress_of: u32, // one more than its index, or 0
	progress_now: f64, // the time that this one goes by
	circles:     Circles,
	lookups:     Lookups,
}

graph_clear :: proc "contextless" (s: ^Sheet) {
	edges_clear(s)
	s.graph.changed.count = 0
	s.graph.is_stale = false
	compute_forget(s)
}

// Nothing is still to come.
@(private)
compute_forget :: proc "contextless" (s: ^Sheet) {
	circles_drop(s)
	lookups_clear(s)
	progress_drop(s)
	s.graph.phase = .Done
}

@(private="file")
edges_clear :: proc "contextless" (s: ^Sheet) {
	g := &s.graph
	g.edges.count, g.free_first, g.free_count, g.blocks.count = 0, 0, 0, 0
	g.levels = {}
	for &slot in g.slots.items {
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
	for list in ([4]^Room(u32){&g.order, &g.ready, &s.sorting[0], &s.sorting[1]}) {
		if count := len(s.cells.items); len(list.items) < count {
			room_make(s, list, count - list.count, CELLS_MOST) or_return
		}
	}
	return true
}

@(private)
changed_add :: proc "contextless" (s: ^Sheet, at: formulas.Cell) {
	if s.graph.is_stale || s.needs_all {
		return
	}
	if refusal := s.refusal; !room_make(s, &s.graph.changed, 1, 1 << 24) { // then all are computed
		s.refusal, s.needs_all = refusal, true
		return
	}
	room_add(&s.graph.changed, Tab_Cell{at, s.tab.index})
}

// -- Edges --

@(private="file")
Span :: struct {
	level, index: int,
	key:          u64,
	columns:      [2]i16,
}

@(private="file")
block_key :: proc "contextless" (level, index: int, column: i32, tab: u8) -> u64 { // with column -1 for all
	return 1 << 48 | u64(tab) << 40 | u64(level) << 32 | u64(index) << 10 | u64(column + 1)
}

// The next block of the rows from `low` up to but without `high`, of which the ones before are taken away
@(private="file")
span_next :: proc "contextless" (r: formulas.Range, tab: u8, low, high, level: ^int) -> (span: Span, ok: bool) {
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
			return {level^, index, block_key(level^, index, column, tab), {i16(r.first.column), i16(r.last.column)}}, true
		}
		low^ >>= 1
		high^ >>= 1
		level^ += 1
	}
	return
}

// Room for all edges of a formula on the sheet `own`. They are counted as edges_add makes them, so that a graph that had room
// for all has it again when it is made anew, in whatever order the formulas come then. A name that no sheet has takes none: once
// there is one, the graph is made anew within that step, which is refused if it was too much.
@(private)
edges_room :: proc "contextless" (s: ^Sheet, formula: string, own: ^Tab) -> bool {
	g := &s.graph
	count, at := 0, 0
	for {
		r, start := formulas.reference_next(formula, &at) or_break
		if r.is_broken || tab_read(s, formula, start, r, own) == nil {
			continue
		}
		range := formulas.range_make(r.first, r.last)
		low, high, level := int(range.first.row), int(range.last.row) + 1, 0
		for _ in span_next(range, 0, &low, &high, &level) {
			count += 1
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
	if g.blocks.count + count > len(g.blocks.items) || 2 * (g.blocks.count + count) > len(g.slots.items) {
		return blocks_make(s, count)
	}
	return true
}

// Tables with room for so many more blocks, and without those that nobody reads any more
@(private="file")
blocks_make :: proc "contextless" (s: ^Sheet, count: int) -> bool {
	g := &s.graph
	used, size := count, 1024
	for b in g.blocks.items[:g.blocks.count] {
		used += 1 if b.first != 0 else 0
	}
	for 2 * used > size {
		size *= 2
	}
	if 4 * used > 3 * size { // half of the memory is no gain if it is made again at once
		size *= 2
	}
	blocks: Room(Row_Block)
	slots: Room(Block_Slot)
	if !room_make(s, &blocks, size / 2, size / 2) || !room_make(s, &slots, size, size) {
		room_drop(s, &blocks)
		room_drop(s, &slots)
		return refuse(s, .Memory)
	}
	for old in g.slots.items {
		for b := old.first; b != 0; b = g.blocks.items[b - 1].next {
			if g.blocks.items[b - 1].first == 0 {
				continue
			}
			slot := slot_find(slots.items, old.key)
			block := g.blocks.items[b - 1]
			block.next = slot.first
			for e := block.first; e != 0; e = g.edges.items[e - 1].next {
				g.edges.items[e - 1].block = u32(blocks.count)
			}
			room_add(&blocks, block)
			slot.key, slot.first = old.key, u32(blocks.count)
		}
	}
	room_drop(s, &g.blocks)
	room_drop(s, &g.slots)
	g.blocks, g.slots = blocks, slots
	return true
}

// Where that key is, or a free place for it
@(private="file")
slot_find :: proc "contextless" (slots: []Block_Slot, key: u64) -> ^Block_Slot {
	mask := len(slots) - 1
	place := int(key * 0x9E37_79B9_7F4A_7C15 >> 32) & mask
	for slots[place].key != 0 && slots[place].key != key {
		place = (place + 1) & mask
	}
	return &slots[place]
}

// The block with these rows and columns, which is made if there is none
@(private="file")
block_of :: proc "contextless" (g: ^Graph, span: Span) -> (index: int) {
	slot := slot_find(g.slots.items, span.key)
	for b := slot.first; b != 0; b = g.blocks.items[b - 1].next {
		if g.blocks.items[b - 1].columns == span.columns {
			return int(b - 1)
		}
	}
	room_add(&g.blocks, Row_Block{next = slot.first, columns = span.columns, level = u32(span.level)})
	slot.key, slot.first = span.key, u32(g.blocks.count)
	return g.blocks.count - 1
}

@(private)
edges_add :: proc "contextless" (s: ^Sheet, index: int) {
	g := &s.graph
	formula, at := text_of(s, s.cells.items[index].source)[1:], 0
	own := &s.tabs[s.cells.items[index].tab]
	for {
		r, start := formulas.reference_next(formula, &at) or_break
		tab := tab_read(s, formula, start, r, own) if !r.is_broken else nil
		if tab == nil {
			continue
		}
		range := formulas.range_make(r.first, r.last)
		low, high, level := int(range.first.row), int(range.last.row) + 1, 0
		for span in span_next(range, tab.index, &low, &high, &level) {
			e := g.free_first
			if e != 0 {
				g.free_first = g.edges.items[e - 1].next
				g.free_count -= 1
			} else {
				g.edges.count += 1
				e = u32(g.edges.count)
			}
			place := block_of(g, span)
			block := &g.blocks.items[place]
			if block.first != 0 {
				g.edges.items[block.first - 1].previous = e
			}
			g.edges.items[e - 1] = {u32(index), block.first, 0, s.cells.items[index].first_edge, u32(place)}
			block.first = e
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
		block := &g.blocks.items[edge.block]
		if edge.previous != 0 {
			g.edges.items[edge.previous - 1].next = edge.next
		} else {
			block.first = edge.next
		}
		if edge.next != 0 {
			g.edges.items[edge.next - 1].previous = edge.previous
		}
		g.levels[block.level] -= 1
		own_next := edge.own_next
		edge.next = g.free_first
		g.free_first = e
		g.free_count += 1
		e = own_next
	}
	s.cells.items[index].first_edge = 0
}

// The blocks that a cell is in, one after the other
@(private)
Blocks_At :: struct {
	at:    Tab_Cell,
	step:  int, // two for each size of blocks
	block: u32,
}

@(private="file")
block_next :: proc "contextless" (s: ^Sheet, w: ^Blocks_At) -> ^Row_Block {
	g := &s.graph
	for {
		for w.block != 0 {
			block := &g.blocks.items[w.block - 1]
			w.block = block.next
			g.left -= 1
			if block.first != 0 && w.at.column >= i32(block.columns[0]) && w.at.column <= i32(block.columns[1]) {
				return block
			}
		}
		if w.step == 2 * LEVELS || len(g.slots.items) == 0 {
			return nil
		}
		level := w.step / 2
		if g.levels[level] == 0 {
			w.step = 2 * (level + 1)
			continue
		}
		key := block_key(level, int(w.at.row) >> uint(level), w.at.column if w.step % 2 == 0 else -1, w.at.tab)
		w.step += 1
		w.block = slot_find(g.slots.items, key).first
		g.left -= 1
	}
}

// The formulas that read a cell, one after the other
@(private)
Readers :: struct {
	using blocks: Blocks_At,
	edge:         u32,
}

@(private)
reader_next :: proc "contextless" (s: ^Sheet, r: ^Readers) -> (index: int, ok: bool) {
	g := &s.graph
	for r.edge == 0 {
		block := block_next(s, &r.blocks)
		if block == nil {
			return 0, false
		}
		r.edge = block.first
	}
	edge := &g.edges.items[r.edge - 1]
	r.edge = edge.next
	g.left -= 1
	return int(edge.owner), true
}

// -- Computing --

// All edges from nothing. False if there is no room.
@(private)
graph_make :: proc "contextless" (s: ^Sheet) -> bool {
	graph_stale(s)
	for i in 0 ..< s.cells.count {
		c := &s.cells.items[i]
		if c.row >= 0 && c.is_formula {
			if !edges_room(s, text_of(s, c.source)[1:], &s.tabs[c.tab]) {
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

// What comes next. All of it can stop anywhere and go on later.
@(private)
Phase :: enum u8 {
	Done,
	Changed, // looking at who reads what was changed
	Spread, // and at who reads those
	Count, // how many cells each block has to wait for
	Count_Blocks, // and how many blocks each formula
	Compute,
	Circles, // for what is left over
	Compute_Rest, // what reads the circles
}

// Finds out what has to be computed: what has changed and all that depends on it, or everything, and what was not computed
// yet. compute_go does it then.
@(private)
compute_begin :: proc "contextless" (s: ^Sheet, all: bool) {
	g := &s.graph
	went_on := g.phase != .Done
	circles_drop(s)
	lookups_clear(s)
	formulas.prefixes_clear(&g.progress)
	g.round += 1
	g.order.count, g.ready.count, g.at, g.item_open, g.computed = 0, 0, 0, false, 0
	g.phase = .Changed
	if all {
		progress_drop(s)
		g.changed.count = 0
		g.phase = .Count // with another round for the blocks, but nobody has looked at them in this one
	}
	if all || went_on {
		for i in 0 ..< s.cells.count {
			if c := &s.cells.items[i]; c.row >= 0 && c.is_formula && (all || c.is_pending) {
				mark(s, i)
			}
		}
	}
	s.revision += 1
}

// Computes until about so many cells were read. True once all is done. A single formula that reads more goes on where it
// was the next time.
compute_go :: proc "contextless" (s: ^Sheet, work: int) -> bool {
	g := &s.graph
	if g.phase == .Done {
		return true
	}
	refusal := s.refusal
	defer s.refusal = refusal
	g.left = work
	s.revision += 1
	for g.phase != .Done {
		switch g.phase {
		case .Done:
		case .Changed:
			for ; g.at < g.changed.count; g.at += 1 {
				at := g.changed.items[g.at]
				if !g.item_open {
					if c := cell_find(s, at, &s.tabs[at.tab]); c != nil && c.is_formula {
						mark_changed(s, index_of(s, c))
					}
				}
				blocks_go(s, at, block_new, mark_changed) or_return
			}
			g.changed.count = 0
			phase_set(g, .Spread)
		case .Spread:
			for ; g.at < g.order.count; g.at += 1 {
				blocks_go(s, place_of(&s.cells.items[g.order.items[g.at]]), block_new, mark) or_return
			}
			phase_set(g, .Count)
			g.round += 1
		case .Count:
			for ; g.at < g.order.count; g.at += 1 {
				blocks_go(s, place_of(&s.cells.items[g.order.items[g.at]]), proc "contextless" (s: ^Sheet, block: ^Row_Block) -> bool {
					if block_new(s, block) {
						block.waiting = 0
					}
					block.waiting += 1
					return false
				}, mark) or_return
			}
			phase_set(g, .Count_Blocks)
		case .Count_Blocks:
			for ; g.at < g.order.count; g.at += 1 {
				if g.left <= 0 {
					return false
				}
				c := &s.cells.items[g.order.items[g.at]]
				for e := c.first_edge; e != 0; e = g.edges.items[e - 1].own_next {
					block := &g.blocks.items[g.edges.items[e - 1].block]
					c.waiting += 1 if block.round == g.round && block.waiting > 0 else 0
					g.left -= 1
				}
			}
			if g.progress_of != 0 && s.cells.items[g.progress_of - 1].waiting > 0 { // it reads something that changes
				progress_drop(s)
			}
			// If there are many it is in the order that they were put in, mostly from the top. What was found first is at the
			// bottom after a change in the middle of it, and the user looks at the top.
			if g.order.count > s.cells.count / 8 {
				for &c, i in s.cells.items[:s.cells.count] {
					if c.row >= 0 && c.is_pending && c.waiting == 0 {
						room_add(&g.ready, u32(i))
					}
				}
			} else {
				for index in g.order.items[:g.order.count] {
					if s.cells.items[index].waiting == 0 {
						room_add(&g.ready, index)
					}
				}
			}
			phase_set(g, .Compute)
		case .Compute, .Compute_Rest:
			ready_compute(s) or_return
			if g.at < g.order.count && g.phase == .Compute {
				at := g.at
				phase_set(g, .Circles)
				g.at_ready = at
				circles_begin(s)
			} else {
				g.phase = .Done
				lookups_clear(s)
			}
		case .Circles:
			circles_mark(s) or_return
			circles_drop(s)
			phase_set(g, .Compute_Rest)
			g.at = g.at_ready
		}
	}
	return true
}

@(private="file")
phase_set :: proc "contextless" (g: ^Graph, phase: Phase) {
	g.phase, g.at, g.item_open = phase, 0, false
}

is_computing :: proc "contextless" (s: ^Sheet) -> bool {
	return s.graph.phase != .Done
}

// How many formulas are done, and of how many. The second is 0 until that is known.
compute_progress :: proc "contextless" (s: ^Sheet) -> (done, all: int) {
	if s.graph.phase < .Count {
		return 0, 0
	}
	return s.graph.computed, s.graph.order.count
}

// Whether the result of a cell is still to come, and what is there is an old one
is_waiting :: proc "contextless" (s: ^Sheet, c: ^Record) -> bool {
	return c != nil && c.is_formula && (c.is_pending || s.graph.phase == .Changed || s.graph.phase == .Spread)
}

// The same for any cell of a range
range_waiting :: proc "contextless" (s: ^Sheet, range: formulas.Range) -> bool {
	if is_computing(s) {
		for &c in s.cells.items[:s.cells.count] {
			if c.row >= 0 && c.tab == s.tab.index && is_waiting(s, &c) && formulas.range_has(range, c.at) {
				return true
			}
		}
	}
	return false
}

@(private="file")
mark :: proc "contextless" (s: ^Sheet, index: int) {
	c := &s.cells.items[index]
	if c.round != s.graph.round {
		c.round, c.waiting, c.is_circle, c.is_pending = s.graph.round, 0, false, true
		room_add(&s.graph.order, u32(index))
	}
}

@(private="file")
mark_changed :: proc "contextless" (s: ^Sheet, index: int) {
	mark(s, index)
	if s.graph.progress_of == u32(index + 1) {
		progress_drop(s)
	}
}

@(private="file")
progress_drop :: proc "contextless" (s: ^Sheet) {
	formulas.progress_clear(&s.graph.progress)
	s.graph.progress_of = 0
}

// True the first time in a round
@(private="file")
block_new :: proc "contextless" (s: ^Sheet, block: ^Row_Block) -> bool {
	is_new := block.round != s.graph.round
	block.round = s.graph.round
	return is_new
}

// Asks for each block that a cell is in, and if that is true does something for each formula that reads it. False if it has
// to go on later, which it does with the next one.
@(private="file")
blocks_go :: proc "contextless" (s: ^Sheet, at: Tab_Cell, wants: proc "contextless" (s: ^Sheet, block: ^Row_Block) -> bool, visit: proc "contextless" (s: ^Sheet, index: int)) -> bool {
	g := &s.graph
	if !g.item_open {
		g.item_open, g.touched, g.edge = true, {at = at}, 0
	}
	for g.left > 0 {
		if g.edge != 0 {
			edge := &g.edges.items[g.edge - 1]
			g.edge = edge.next
			g.left -= 1
			visit(s, int(edge.owner))
			continue
		}
		block := block_next(s, &g.touched)
		if block == nil {
			g.item_open = false
			return true
		}
		if wants(s, block) {
			g.edge = block.first
		}
	}
	return false
}

@(private="file")
ready_compute :: proc "contextless" (s: ^Sheet) -> bool {
	g := &s.graph
	for ; g.at < g.ready.count; g.at += 1 {
		index := int(g.ready.items[g.at])
		if !g.item_open {
			if g.left <= 0 {
				return false
			}
			if c := &s.cells.items[index]; !c.is_circle {
				formula_compute(s, index) or_return
			}
			s.cells.items[index].is_pending = false
			g.computed += 1
		}
		blocks_go(s, place_of(&s.cells.items[index]), proc "contextless" (s: ^Sheet, block: ^Row_Block) -> bool {
			block.waiting -= 1
			return block.waiting == 0
		}, proc "contextless" (s: ^Sheet, index: int) {
			if reader := &s.cells.items[index]; !reader.is_circle {
				if reader.waiting -= 1; reader.waiting == 0 {
					room_add(&s.graph.ready, u32(index))
				}
			}
		}) or_return
	}
	return true
}

// What a range may still read. A formula that has used up all by its small ones gets a little more, or it would never come
// further than that.
@(private)
left_of :: proc "contextless" (g: ^Graph) -> ^int {
	return &g.left if g.left > 0 else &g.least
}

// False if it was stopped, and has to be asked again.
@(private="file")
formula_compute :: proc "contextless" (s: ^Sheet, index: int) -> bool {
	g := &s.graph
	c := &s.cells.items[index]
	if g.progress_of != u32(index + 1) {
		progress_drop(s)
		g.progress_of, g.progress_now = u32(index + 1), s.now
	}
	g.progress.at, g.least = 0, LEAST_WORK
	cells := &g.calc_cells
	cells^ = {user_ptr = s, here = c.at, tab = i32(c.tab), now = g.progress_now, texts = s.made[:CELL_TEXT_MOST], progress = &g.progress, find = lookup_find}
	cells.read = proc "contextless" (cells: ^formulas.Cells, at: formulas.Cell, tab: i32) -> formulas.Value {
		s := (^Sheet)(cells.user_ptr)
		s.graph.left -= 1
		return value_of(s, cell_find(s, at, &s.tabs[tab]))
	}
	cells.tab_find = proc "contextless" (cells: ^formulas.Cells, prefix: string) -> i32 {
		tab := tab_of_prefix((^Sheet)(cells.user_ptr), prefix)
		return i32(tab.index) if tab != nil else -1
	}
	cells.next = proc "contextless" (cells: ^formulas.Cells, range: formulas.Area, walk: ^formulas.Walk) -> (value: formulas.Value, at: formulas.Cell, ok: bool) {
		s := (^Sheet)(cells.user_ptr)
		tab := &s.tabs[range.tab]
		c: ^Record
		if cells.can_stop {
			c, cells.stopped = cell_step(s, range, walk, left_of(&s.graph), tab)
			if cells.stopped && s.graph.least > 0 {
				c, cells.stopped = cell_step(s, range, walk, &s.graph.least, tab)
			}
		} else {
			left := max(int)
			c, _ = cell_step(s, range, walk, &left, tab)
			s.graph.left -= max(int) - left
		}
		if c == nil {
			return
		}
		s.graph.left -= int(c.result.count / 64) if c.kind == .Text else 0
		return value_of(s, c), c.at, true
	}
	source := text_of(s, c.source)[1:]
	value, error, _ := formulas.evaluate(source, {cells = cells})
	g.left -= 1 + len(source) / 32 + cells.work
	if cells.stopped {
		return false
	}
	g.progress_of = 0
	if error != .None {
		value = formulas.error_value(error)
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
			value = formulas.error_value(.No_Memory)
		}
	}
	c.kind, c.look, c.error, c.number, c.uses_now = value.kind, value.look, value.error, value.number, cells.uses_now
	return true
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

@(private)
Circles :: struct {
	places:     Room(Place),
	steps:      Room(Step),
	open:       Room(u32),
	found:      u32,
	has_memory: bool,
}

@(private="file")
circles_drop :: proc "contextless" (s: ^Sheet) {
	k := &s.graph.circles
	room_drop(s, &k.places)
	room_drop(s, &k.steps)
	room_drop(s, &k.open)
	k^ = {}
}

@(private="file")
circles_begin :: proc "contextless" (s: ^Sheet) {
	k, left := &s.graph.circles, s.graph.order.count - s.graph.ready.count + 1
	k.has_memory = room_make(s, &k.places, s.cells.count, CELLS_MOST) && room_make(s, &k.steps, left, CELLS_MOST + 1) && room_make(s, &k.open, left, CELLS_MOST + 1)
}

@(private="file")
circle_set :: proc "contextless" (s: ^Sheet, index: int) {
	c := &s.cells.items[index]
	c.is_circle, c.kind, c.error, c.look, c.number = true, .Error, .Circle, .None, 0
	room_add(&s.graph.ready, u32(index))
}

// https://doi.org/10.1137/0201010, with a list of steps where that calls itself. A cell is on a circle if a group of
// more than one can all reach each other, or if it reads itself. Without the memory for this, all that is left counts.
// False if it has to go on later.
@(private="file")
circles_mark :: proc "contextless" (s: ^Sheet) -> bool {
	g := &s.graph
	k := &g.circles
	if !k.has_memory {
		for index in g.order.items[:g.order.count] {
			if s.cells.items[index].waiting > 0 {
				circle_set(s, int(index))
			}
		}
		return true
	}
	places := k.places.items
	for ; g.at < g.order.count; g.at += 1 {
		root := g.order.items[g.at]
		if k.steps.count == 0 {
			if s.cells.items[root].waiting == 0 || places[root].number != 0 || s.cells.items[root].is_circle {
				continue
			}
			room_add(&k.steps, Step{root, {at = place_of(&s.cells.items[root])}})
			k.found += 1
			places[root] = {k.found, k.found, true}
			room_add(&k.open, root)
		}
		for k.steps.count > 0 {
			if g.left <= 0 {
				return false
			}
			step := &k.steps.items[k.steps.count - 1]
			place := &places[step.index]
			if i, more := reader_next(s, &step.readers); more {
				if s.cells.items[i].waiting == 0 { // it is not left over
					continue
				}
				if next := &places[i]; next.number == 0 {
					k.found += 1
					next^ = {k.found, k.found, true}
					room_add(&k.open, u32(i))
					room_add(&k.steps, Step{u32(i), {at = place_of(&s.cells.items[i])}})
				} else if next.is_open {
					place.low = min(place.low, next.number)
				}
				continue
			}
			index := step.index
			k.steps.count -= 1
			if k.steps.count > 0 {
				above := &places[k.steps.items[k.steps.count - 1].index]
				above.low = min(above.low, place.low)
			}
			if place.low != place.number {
				continue
			}
			is_alone := k.open.items[k.open.count - 1] == index
			reads_itself := false
			if is_alone {
				readers := Readers{at = place_of(&s.cells.items[index])}
				for i in reader_next(s, &readers) {
					reads_itself |= i == int(index)
				}
			}
			for {
				k.open.count -= 1
				member := k.open.items[k.open.count]
				places[member].is_open = false
				if !is_alone || reads_itself {
					circle_set(s, int(member))
				}
				if member == index {
					break
				}
			}
		}
	}
	return true
}

// -- For the user --

LOOK_MOST    :: 200_000 // our choice: cells and edges to look at for the next two, before they give up
CIRCLE_BYTES :: 512 // our choice: for circle_text, which has a few of the longest names in that

// The cells of the shortest circle through one that is on a circle, each of which reads the next, such as "B1 > C4 > B1", or
// "B1 > Costs!C4 > B1" if it goes through another sheet. If there is no room for all, "..." stands for the rest. Nothing if that
// is not easy to find, or while something is computed.
circle_text :: proc "contextless" (s: ^Sheet, at: formulas.Cell, buffer: []u8) -> string {
	g := &s.graph
	start := cell_find(s, at)
	if start == nil || !start.is_circle || is_computing(s) {
		return ""
	}
	g.left = LOOK_MOST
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
	readers := Readers{at = {at, s.tab.index}}
	for i in reader_next(s, &readers) {
		mark_only(s, i, max(u32))
	}
	for done := 0; done < g.order.count && last < 0; done += 1 {
		if int(g.order.items[done]) == first {
			last = done
			break
		}
		readers = {at = place_of(&s.cells.items[g.order.items[done]])}
		for i in reader_next(s, &readers) {
			mark_only(s, i, u32(done))
			if g.left <= 0 {
				return ""
			}
		}
	}
	MORE :: "... > "
	name: [PREFIX_BYTES + formulas.REFERENCE_BYTES]u8
	end: [formulas.REFERENCE_BYTES]u8
	end_count := formulas.cell_write(end[:], at)
	if len(MORE) + end_count > len(buffer) {
		return ""
	}
	count := 0
	for last >= 0 {
		c := &s.cells.items[g.order.items[last]]
		size := 0
		if c.tab != s.tab.index {
			size = len(formulas.prefix_write(name[:], tab_name(&s.tabs[c.tab])))
		}
		size += formulas.cell_write(name[size:], c.at)
		if count + size + len(" > ") + len(MORE) + end_count > len(buffer) {
			count += copy(buffer[count:], MORE)
			break
		}
		count += copy(buffer[count:], name[:size])
		count += copy(buffer[count:], " > ")
		last = int(c.waiting) if c.waiting != max(u32) else -1
	}
	return string(buffer[:count + copy(buffer[count:], end[:end_count])])
}

// The cell that an error comes from, and its sheet, which can be the one itself. As far as that is easy to find
error_origin :: proc "contextless" (s: ^Sheet, at: formulas.Cell) -> (origin: formulas.Cell, tab: ^Tab) {
	left := LOOK_MOST
	origin, tab = at, s.tab
	next: for _ in 0 ..< 1000 { // our choice
		c := cell_find(s, origin, tab)
		if c == nil || c.kind != .Error || !c.is_formula || c.is_circle {
			break
		}
		formula, place := text_of(s, c.source)[1:], 0
		for {
			r, start := formulas.reference_next(formula, &place) or_break
			on := tab_read(s, formula, start, r, tab) if !r.is_broken else nil
			if on == nil {
				continue
			}
			walk: formulas.Walk
			for {
				read, stopped := cell_step(s, formulas.range_make(r.first, r.last), &walk, &left, on)
				if stopped {
					return
				}
				if read == nil {
					break
				}
				if read.kind == .Error && read.error == c.error && !is_waiting(s, read) {
					origin, tab = read.at, on
					continue next
				}
			}
		}
		break
	}
	return
}

// The first name of a sheet in a formula that no sheet has, or nothing
missing_name :: proc "contextless" (s: ^Sheet, at: formulas.Cell, tab: ^Tab, into: ^[NAME_BYTES]u8) -> string {
	c := cell_find(s, at, tab)
	if c == nil || !c.is_formula {
		return ""
	}
	formula, place := text_of(s, c.source)[1:], 0
	for {
		r, start := formulas.reference_next(formula, &place) or_break
		if r.prefix > 0 && tab_of_prefix(s, formula[start:][:r.prefix]) == nil {
			return prefix_name(formula[start:][:r.prefix], into)
		}
	}
	return ""
}
