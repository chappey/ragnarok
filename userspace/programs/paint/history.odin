package paint

import "lib:draw"

/*
The changes, for undo and redo, without a window. A change keeps the tiles that were in a layer before it, each once,
and what the layers were. Undo swaps them with what is there now, so the same memory then has what redo needs. The
oldest changes make room: for the 33rd, and whenever the pool has no tile left.
*/

CHANGES_MOST :: 32 // our choice
RECORDS_MOST :: 1 << 16 // our choice. One change has at most one for each tile of each layer
#assert(LAYERS_MOST * TILES_SIDE * TILES_SIDE <= RECORDS_MOST)

Layer :: struct {
	slot:    u8, // its table
	opacity: u8,
	hidden:  bool,
	number:  u8, // in its name
}

// Besides the tiles, all that undo brings back
State :: struct {
	layers:        [LAYERS_MOST]Layer, // from the bottom
	count, active: int,
	selection:     draw.Rect, // on the canvas, but for a part that is being moved. Empty: there is none
}

Record :: struct {
	at:   u16, // which tile of the layer
	tile: u16, // that is not there now
	slot: u8,
}

Change :: struct {
	number: u32,
	first:  u64, // of its records
	count:  int,
	state:  State, // the one that is not now
}

g_state: State
g_layers_most: int // for a canvas of this size
g_records: [RECORDS_MOST]Record // a ring, as the changes are. The numbers only rise
g_records_first, g_records_end: u64
g_changes: [CHANGES_MOST]Change
g_changes_first: int
g_changes_done: int // so many are for undo,
g_changes_count: int // and those behind them for redo
g_change: u32 // the number of the last one that was begun. None is used twice
g_change_forgotten: u32 // the last one that had to make room, or the one before all
g_is_open: bool // between change_begin and change_end
g_is_kept: bool // and it has a place in g_changes, as something is different
g_before: State // as of change_begin
g_touched: [LAYERS_MOST][TILES_SIDE * TILES_SIDE]u32 // the last change that has kept the tile
g_kept_tiles: [LAYERS_MOST]Table // which one that was. Only of use for the change that is open

history_reset :: proc "contextless" () {
	g_records_first, g_records_end = 0, 0
	g_changes_first, g_changes_done, g_changes_count = 0, 0, 0
	g_is_open, g_is_kept = false, false
	g_change += 1
	g_change_forgotten = g_change
}

change_at :: proc "contextless" (number: int) -> ^Change {
	return &g_changes[(g_changes_first + number) % CHANGES_MOST]
}

record_at :: proc "contextless" (c: ^Change, number: int) -> ^Record {
	return &g_records[(c.first + u64(number)) % RECORDS_MOST]
}

// What happens to the layers from here on is undone together.
change_begin :: proc "contextless" () {
	change_end()
	g_change += 1
	g_is_open, g_before = true, g_state
}

// One that has changed nothing leaves no trace, and what was undone before can still be done again.
change_end :: proc "contextless" () {
	if g_is_open && (g_state.layers != g_before.layers || g_state.count != g_before.count) {
		change_keep()
	}
	g_is_open, g_is_kept, g_nudging = false, false, false
}

@(private)
change_keep :: proc "contextless" () {
	if g_is_kept {
		return
	}
	for g_changes_count > g_changes_done { // no way leads there any more
		g_changes_count -= 1
		c := change_at(g_changes_count)
		for i in 0 ..< c.count {
			tile_release(record_at(c, i).tile)
		}
		g_records_end = c.first
	}
	if g_changes_count == CHANGES_MOST {
		oldest_forget()
	}
	change_at(g_changes_count)^ = {number = g_change, first = g_records_end, state = g_before}
	g_changes_count += 1
	g_changes_done += 1
	g_is_kept = true
}

// The change that the canvas is as it was after. The same number stands for the same picture.
change_now :: proc "contextless" () -> u32 {
	return change_at(g_changes_done - 1).number if g_changes_done > 0 else g_change_forgotten
}

// Takes back what was done since change_begin, and begins anew.
change_restart :: proc "contextless" () {
	if g_is_kept {
		c := change_at(g_changes_done - 1)
		change_swap(c)
		for i in 0 ..< c.count {
			tile_release(record_at(c, i).tile)
		}
		g_records_end = c.first
		g_changes_done -= 1
		g_changes_count -= 1
		g_is_kept = false
	} else {
		state_set(g_before)
	}
	g_change += 1
}

@(private)
state_set :: proc "contextless" (state: State) {
	differs := state.layers != g_state.layers || state.count != g_state.count
	g_state = state
	if differs {
		stale_all()
	}
}

@(private)
change_swap :: proc "contextless" (c: ^Change) {
	for i := c.count - 1; i >= 0; i -= 1 {
		r := record_at(c, i)
		tile := &g_tables[r.slot][r.at]
		tile^, r.tile = r.tile, tile^
		stale_set(int(r.at))
	}
	state := c.state
	c.state = g_state
	state_set(state)
}

// False if there is nothing left to undo.
undo :: proc "contextless" () -> bool {
	change_end()
	if g_changes_done == 0 {
		return false
	}
	g_changes_done -= 1
	change_swap(change_at(g_changes_done))
	return true
}

redo :: proc "contextless" () -> bool {
	change_end()
	if g_changes_done == g_changes_count {
		return false
	}
	change_swap(change_at(g_changes_done))
	g_changes_done += 1
	return true
}

// Never the one that is open. False if there is no other.
oldest_forget :: proc "contextless" () -> bool {
	if g_changes_done == 0 || (g_is_kept && g_changes_done == 1) {
		return false
	}
	c := change_at(0)
	for i in 0 ..< c.count {
		tile_release(record_at(c, i).tile)
	}
	g_change_forgotten = c.number
	g_records_first = c.first + u64(c.count)
	g_changes_first = (g_changes_first + 1) % CHANGES_MOST
	g_changes_done -= 1
	g_changes_count -= 1
	return true
}

// -- The tiles of a layer, for the change that is open --

// Before anything happens to a tile
@(private)
tile_keep :: proc "contextless" (slot: u8, at: int) {
	if g_touched[slot][at] == g_change {
		return
	}
	change_keep()
	for g_records_end - g_records_first >= RECORDS_MOST && oldest_forget() {
	}
	g_touched[slot][at] = g_change
	tile := g_tables[slot][at]
	g_kept_tiles[slot][at] = tile
	tile_hold(tile)
	c := change_at(g_changes_done - 1)
	record_at(c, c.count)^ = {u16(at), tile, slot}
	c.count += 1
	g_records_end += 1
}

// Puts another tile there, to which the layer gets a reference of its own.
tile_set :: proc "contextless" (slot: u8, at: int, tile: u16) {
	if g_tables[slot][at] == tile {
		return
	}
	tile_keep(slot, at)
	tile_hold(tile)
	tile_release(g_tables[slot][at])
	g_tables[slot][at] = tile
	stale_set(at)
}

// The pixels of a tile, to paint on. Nil if there is no memory for them, and then g_short is set.
tile_write :: proc "contextless" (slot: u8, at: int) -> [^]u32 {
	tile_keep(slot, at)
	if !g_shown_owned[at] { // or a step of the same stroke would copy the tile only because it is on show
		shown_drop(at)
	}
	stale_set(at)
	return table_own(&g_tables[slot], at)
}
