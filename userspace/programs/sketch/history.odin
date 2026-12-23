package sketch

import "lib:draw"

/*
What was on the canvas before each change, for undo and redo, without a window. A change saves each tile of the
canvas once, just before it paints there. The tiles follow each other in one arena, behind its end from its start
again, and the oldest changes make room for new ones. Undo swaps the saved tiles with those on the canvas, so the
same memory then has what redo needs.
*/

TILE       :: 64 // our choice: pixels, each way
TILES_MOST :: 8192 // our choice
TILES_SIDE :: SIDE_MOST / TILE
#assert(TILES_SIDE * TILES_SIDE <= TILES_MOST) // one change can have all of the canvas

// All tiles of the largest canvas fit in any order: what is left empty at the end is less than one.
HISTORY_PIXELS :: PIXELS_MOST + TILE * TILE

Tile :: struct {
	at:          int, // of its pixels in g_history
	change:      u32, // that it belongs to
	column, row: u16, // in tiles
}

g_history: [^]u32 // HISTORY_PIXELS
g_tiles: [TILES_MOST]Tile // a ring
g_tiles_first: int
g_tiles_done: int // so many are for undo,
g_tiles_count: int // and those behind them for redo
g_change: u32 // the number of the last one that was begun. None is used twice
g_change_forgotten: u32 // the last one that had to make room, or 0
g_tiles_saved: [TILES_SIDE][TILES_SIDE]u32 // by row and column: the last change that has saved it

history_reset :: proc "contextless" () {
	g_tiles_done, g_tiles_count = 0, 0
	g_change += 1
	g_change_forgotten = g_change
}

tile_number :: proc "contextless" (number: int) -> ^Tile {
	return &g_tiles[(g_tiles_first + number) % TILES_MOST]
}

tile_rect :: proc "contextless" (column, row: int) -> draw.Rect {
	return draw.intersect({column * TILE, row * TILE, TILE, TILE}, g_canvas.clip)
}

// What is painted from here on is undone together. What was undone before cannot be done again now.
change_begin :: proc "contextless" () {
	g_tiles_count = g_tiles_done
	g_change += 1
}

// The change that the canvas is as it was after. The same number stands for the same picture.
change_now :: proc "contextless" () -> u32 {
	return tile_number(g_tiles_done - 1).change if g_tiles_done > 0 else g_change_forgotten
}

// Takes back what was painted since change_begin, and begins anew.
change_restart :: proc "contextless" () {
	for g_tiles_count > 0 && tile_number(g_tiles_count - 1).change == g_change {
		g_tiles_count -= 1
		tile_swap(tile_number(g_tiles_count))
	}
	g_tiles_done = g_tiles_count
	g_change += 1
}

// False if there is nothing left to undo.
undo :: proc "contextless" () -> bool {
	if g_tiles_done == 0 {
		return false
	}
	change := tile_number(g_tiles_done - 1).change
	for g_tiles_done > 0 && tile_number(g_tiles_done - 1).change == change {
		g_tiles_done -= 1
		tile_swap(tile_number(g_tiles_done))
	}
	return true
}

redo :: proc "contextless" () -> bool {
	if g_tiles_done == g_tiles_count {
		return false
	}
	change := tile_number(g_tiles_done).change
	for g_tiles_done < g_tiles_count && tile_number(g_tiles_done).change == change {
		tile_swap(tile_number(g_tiles_done))
		g_tiles_done += 1
	}
	return true
}

// Before pixels of `r` are painted, which has to be on the canvas.
history_save :: proc "contextless" (r: draw.Rect) {
	for row in r.y / TILE ..= (r.y + r.h - 1) / TILE {
		for column in r.x / TILE ..= (r.x + r.w - 1) / TILE {
			if g_tiles_saved[row][column] != g_change {
				g_tiles_saved[row][column] = g_change
				tile_save(column, row)
			}
		}
	}
}

tile_save :: proc "contextless" (column, row: int) {
	r := tile_rect(column, row)
	size, at := r.w * r.h, 0
	if g_tiles_count > 0 {
		last := tile_number(g_tiles_count - 1)
		area := tile_rect(int(last.column), int(last.row))
		at = last.at + area.w * area.h
	}
	if at + size > HISTORY_PIXELS {
		for g_tiles_count > 0 && tile_number(0).at >= at { // they are older than those at the start
			oldest_forget()
		}
		at = 0
	}
	// The next one in the arena is always the oldest.
	for g_tiles_count > 0 {
		if place := tile_number(0).at; g_tiles_count < TILES_MOST && (place < at || place >= at + size) {
			break
		}
		oldest_forget()
	}
	tile_number(g_tiles_count)^ = {at, g_change, u16(column), u16(row)}
	g_tiles_count += 1
	g_tiles_done = g_tiles_count
	for y in 0 ..< r.h {
		copy(g_history[at + y * r.w:][:r.w], g_canvas.pixels[(r.y + y) * g_canvas.pitch + r.x:][:r.w])
	}
}

// All of the oldest change, as a part of it is of no use.
oldest_forget :: proc "contextless" () {
	g_change_forgotten = tile_number(0).change
	for g_tiles_count > 0 && tile_number(0).change == g_change_forgotten {
		g_tiles_first = (g_tiles_first + 1) % TILES_MOST
		g_tiles_count -= 1
		g_tiles_done -= 1
	}
}

tile_swap :: proc "contextless" (tile: ^Tile) {
	r := tile_rect(int(tile.column), int(tile.row))
	for y in 0 ..< r.h {
		for &pixel, x in g_canvas.pixels[(r.y + y) * g_canvas.pitch + r.x:][:r.w] {
			saved := &g_history[tile.at + y * r.w + x]
			pixel, saved^ = saved^, pixel
		}
	}
}
