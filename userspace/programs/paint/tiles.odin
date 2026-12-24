package paint

import "lib:draw"

/*
The pixels of all layers, in tiles from one pool. Whoever has a tile counts as a reference to it, and only one with a
single reference is ever painted on: any other is copied first. So a copy of a layer, a step of the history and what
is on show cost no memory until they differ. Pixels are 0xAARRGGBB, not premultiplied, and 0 where nothing is.
*/

SIDE_MOST   :: 4096 // our choice, as the others
PIXELS_MOST :: 8 << 20
TILE        :: 64 // pixels, each way
TILE_PIXELS :: TILE * TILE
TILES_SIDE  :: SIDE_MOST / TILE
TILES_MOST  :: 5120 // 80 MiB: ten times all of a 1920x1080 canvas, for 8 layers, what is on show, and one change
CHUNK_TILES :: 256 // 1 MiB of pixels is 64 tiles, so memory comes 4 MiB at a time
LAYERS_MOST :: 8

#assert(TILES_MOST % CHUNK_TILES == 0 && TILES_MOST <= int(max(u16)))

// The tiles of one layer, by row and column. 0 is one where nothing is.
Table :: [TILES_SIDE * TILES_SIDE]u16

g_width, g_height: int // of the canvas. 0: there is none
g_tables: [LAYERS_MOST]Table // by the slot of the layer
g_shown: Table // all layers together
g_shown_owned: [TILES_SIDE * TILES_SIDE]bool // its tile is no layer's
g_shown_count: int // of those
g_stale: [TILES_SIDE * TILES_SIDE]bool // what is on show there is of before
g_is_stale: bool // any is

g_chunks: [TILES_MOST / CHUNK_TILES][^]u32
g_refs: [TILES_MOST + 1]u32
g_free: [TILES_MOST]u16
g_free_count: int
g_grown: int // tiles that there is memory for
g_pool_most: int
g_short: bool // something was not painted, as there was no memory for it
g_nothing: [TILE_PIXELS]u32 // tile 0, never written

canvas_rect :: proc "contextless" () -> draw.Rect {
	return {0, 0, g_width, g_height}
}

tile_at :: proc "contextless" (column, row: int) -> int {
	return row * TILES_SIDE + column
}

// The part of the canvas that a tile has
tile_rect :: proc "contextless" (at: int) -> draw.Rect {
	return draw.intersect({at % TILES_SIDE * TILE, at / TILES_SIDE * TILE, TILE, TILE}, canvas_rect())
}

tile_pixels :: proc "contextless" (tile: u16) -> [^]u32 {
	if tile == 0 {
		return raw_data(g_nothing[:])
	}
	return g_chunks[(int(tile) - 1) / CHUNK_TILES][(int(tile) - 1) % CHUNK_TILES * TILE_PIXELS:]
}

// How many tiles all of a canvas takes
tiles_of :: proc "contextless" (width, height: int) -> int {
	return ((width + TILE - 1) / TILE) * ((height + TILE - 1) / TILE)
}

// Goes through the tiles that a rectangle touches. Start with `at` -1. The rectangle has to be on the canvas.
tile_next :: proc "contextless" (r: draw.Rect, at: ^int) -> (tile: int, ok: bool) {
	if draw.is_empty(r) {
		return
	}
	left, right := r.x / TILE, (r.x + r.w - 1) / TILE
	switch {
	case at^ < 0:                   at^ = tile_at(left, r.y / TILE)
	case at^ % TILES_SIDE == right: at^ += TILES_SIDE - (right - left)
	case:                           at^ += 1
	}
	return at^, at^ / TILES_SIDE <= (r.y + r.h - 1) / TILE
}

// -- The pool --

pool_open :: proc "contextless" (most: int) {
	g_pool_most = clamp(most, 0, TILES_MOST)
}

// Gives back all memory, and leaves no tile in any table.
pool_close :: proc "contextless" () {
	for &chunk in g_chunks {
		if chunk != nil {
			memory_give(chunk, CHUNK_TILES * TILE_PIXELS * size_of(u32))
			chunk = nil
		}
	}
	for &table in g_tables {
		table = {}
	}
	for &refs in g_refs {
		refs = 0
	}
	g_shown, g_shown_owned, g_stale = {}, {}, {}
	g_shown_count, g_free_count, g_grown, g_pool_most = 0, 0, 0, 0
	g_is_stale, g_short = false, false
}

// Tiles that can still be had, but for those that showing the layers together may take: with them kept, that never
// fails.
pool_left :: proc "contextless" () -> int {
	kept := tiles_of(g_width, g_height) - g_shown_count if g_layers_most > 1 else 0
	return g_free_count + g_pool_most - g_grown - kept
}

// Makes room for so many tiles, for which the oldest changes are forgotten. False if there is none.
pool_room :: proc "contextless" (count: int) -> bool {
	for pool_left() < count {
		if !oldest_forget() {
			return false
		}
	}
	return true
}

pool_grow :: proc "contextless" () -> bool {
	count := min(g_pool_most - g_grown, CHUNK_TILES)
	if count <= 0 {
		return false
	}
	chunk := memory_take(CHUNK_TILES * TILE_PIXELS * size_of(u32))
	if chunk == nil {
		g_pool_most = g_grown // the machine has no more
		return false
	}
	g_chunks[g_grown / CHUNK_TILES] = chunk
	for i in 0 ..< count {
		g_free[g_free_count + i] = u16(g_grown + count - i)
	}
	g_free_count += count
	g_grown += count
	return true
}

// A tile of any pixels with one reference, or 0.
tile_new :: proc "contextless" (shown := false) -> u16 {
	for {
		if shown || pool_left() > 0 {
			if g_free_count > 0 || pool_grow() {
				g_free_count -= 1
				tile := g_free[g_free_count]
				g_refs[tile] = 1
				return tile
			}
		}
		if (shown || pool_left() <= 0) && !oldest_forget() {
			g_short = true
			return 0
		}
	}
}

tile_hold :: proc "contextless" (tile: u16) {
	g_refs[tile] += 1 if tile != 0 else 0
}

tile_release :: proc "contextless" (tile: u16) {
	if tile == 0 {
		return
	}
	g_refs[tile] -= 1
	if g_refs[tile] == 0 {
		g_free[g_free_count] = tile
		g_free_count += 1
	}
}

table_release :: proc "contextless" (table: ^Table) {
	for &tile in table {
		tile_release(tile)
		tile = 0
	}
}

// The pixels of a tile that nobody else has, to paint on. Nil if there is no memory for a copy.
table_own :: proc "contextless" (table: ^Table, at: int) -> [^]u32 {
	old := table[at]
	if old != 0 && g_refs[old] == 1 {
		return tile_pixels(old)
	}
	new := tile_new()
	if new == 0 {
		return nil
	}
	pixels := tile_pixels(new)
	copy(pixels[:TILE_PIXELS], tile_pixels(old)[:TILE_PIXELS])
	tile_release(old)
	table[at] = new
	return pixels
}

// Makes a part of the canvas empty in a table that no layer has.
table_clear :: proc "contextless" (table: ^Table, r: draw.Rect) {
	seen, cursor := draw.intersect(r, canvas_rect()), -1
	for at in tile_next(seen, &cursor) {
		part := draw.intersect(tile_rect(at), seen)
		if table[at] == 0 {
			continue
		}
		if part == tile_rect(at) {
			tile_release(table[at])
			table[at] = 0
		} else if pixels := table_own(table, at); pixels != nil {
			tile_clear(pixels, part)
		}
	}
}

// `part` is on the canvas.
tile_clear :: proc "contextless" (pixels: [^]u32, part: draw.Rect) {
	for y in part.y ..< part.y + part.h {
		for &pixel in pixels[y % TILE * TILE + part.x % TILE:][:part.w] {
			pixel = 0
		}
	}
}

pixel_get :: proc "contextless" (table: ^Table, x, y: int) -> u32 {
	return tile_pixels(table[tile_at(x / TILE, y / TILE)])[y % TILE * TILE + x % TILE]
}

// Copies pixels of a row, from `x` on, which all are on the canvas.
row_read :: proc "contextless" (table: ^Table, x, y: int, into: []u32) {
	for done := 0; done < len(into); {
		at := x + done
		pixels := tile_pixels(table[tile_at(at / TILE, y / TILE)])
		done += copy(into[done:], pixels[y % TILE * TILE + at % TILE:][:TILE - at % TILE])
	}
}

// -- Putting one color over another --

/*
Porter and Duff's `over`, for colors that are not premultiplied: https://dl.acm.org/doi/10.1145/800031.808606. It
rounds once, at the end. Over an opaque pixel it is the usual mixture of both, and nothing is lost over an empty one.
*/
over :: #force_inline proc "contextless" (below, color, alpha: u32) -> u32 {
	if alpha == 255 {
		return color | 0xFF00_0000
	}
	ground := below >> 24
	if alpha == 0 || ground == 0 {
		return color & 0xFF_FFFF | alpha << 24 if alpha != 0 else below
	}
	rest := 255 - alpha
	if ground == 255 {
		red := ((color >> 16 & 255) * alpha + (below >> 16 & 255) * rest + 127) / 255
		green := ((color >> 8 & 255) * alpha + (below >> 8 & 255) * rest + 127) / 255
		blue := ((color & 255) * alpha + (below & 255) * rest + 127) / 255
		return 0xFF00_0000 | red << 16 | green << 8 | blue
	}
	own, other := alpha * 255, ground * rest
	all := own + other // 255 * 255 is opaque
	red := ((color >> 16 & 255) * own + (below >> 16 & 255) * other + all / 2) / all
	green := ((color >> 8 & 255) * own + (below >> 8 & 255) * other + all / 2) / all
	blue := ((color & 255) * own + (below & 255) * other + all / 2) / all
	return (all + 127) / 255 << 24 | red << 16 | green << 8 | blue
}

// The alpha that is left of one, for a part of 255
faded :: #force_inline proc "contextless" (alpha, part: u32) -> u32 {
	return (alpha * part + 127) / 255
}

run_over :: proc "contextless" (to: []u32, from: [^]u32, opacity: u32) {
	if opacity == 255 {
		for &pixel, i in to {
			pixel = over(pixel, from[i], from[i] >> 24)
		}
		return
	}
	for &pixel, i in to {
		pixel = over(pixel, from[i], faded(from[i] >> 24, opacity))
	}
}

// -- What is on show --

stale_set :: proc "contextless" (at: int) {
	g_stale[at], g_is_stale = true, true
}

// All of it, as when a layer is hidden.
stale_all :: proc "contextless" () {
	cursor := -1
	for at in tile_next(canvas_rect(), &cursor) {
		stale_set(at)
	}
}

shown_drop :: proc "contextless" (at: int) {
	tile_release(g_shown[at])
	g_shown[at] = 0
	if g_shown_owned[at] {
		g_shown_owned[at] = false
		g_shown_count -= 1
	}
}

// Puts the layers together where they have changed, and nowhere else. One layer alone is shown as it is.
compose :: proc "contextless" () {
	if !g_is_stale {
		return
	}
	g_is_stale = false
	cursor := -1
	for at in tile_next(canvas_rect(), &cursor) {
		if !g_stale[at] {
			continue
		}
		g_stale[at] = false
		count, first := 0, Layer{}
		for layer in g_state.layers[:g_state.count] {
			if !layer.hidden && layer.opacity > 0 && g_tables[layer.slot][at] != 0 {
				first = layer if count == 0 else first
				count += 1
			}
		}
		if count == 0 || (count == 1 && first.opacity == 255) {
			tile := g_tables[first.slot][at] if count == 1 else 0
			tile_hold(tile)
			shown_drop(at)
			g_shown[at] = tile
			continue
		}
		if !g_shown_owned[at] {
			shown_drop(at)
			g_shown[at] = tile_new(shown = true)
			if g_shown[at] == 0 {
				continue
			}
			g_shown_owned[at] = true
			g_shown_count += 1
		}
		pixels := tile_pixels(g_shown[at])
		for &pixel in pixels[:TILE_PIXELS] {
			pixel = 0
		}
		for layer in g_state.layers[:g_state.count] {
			if !layer.hidden && layer.opacity > 0 && g_tables[layer.slot][at] != 0 {
				run_over(pixels[:TILE_PIXELS], tile_pixels(g_tables[layer.slot][at]), u32(layer.opacity))
			}
		}
	}
}

// One row of all layers together, straight from them, for files.
row_compose :: proc "contextless" (y: int, into: []u32) {
	for &pixel in into[:g_width] {
		pixel = 0
	}
	for layer in g_state.layers[:g_state.count] {
		if layer.hidden || layer.opacity == 0 {
			continue
		}
		for x := 0; x < g_width; x += TILE {
			if tile := g_tables[layer.slot][tile_at(x / TILE, y / TILE)]; tile != 0 {
				run_over(into[x:min(x + TILE, g_width)], tile_pixels(tile)[y % TILE * TILE:], u32(layer.opacity))
			}
		}
	}
}
