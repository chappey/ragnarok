package paint

import "lib:draw"

/*
A part of the active layer that is being moved, turned or mirrored, or was pasted. It floats: the layer from below it
is kept, so moving it on never leaves a hole behind. Nothing is lost by turning, as `Placement` only says how to
walk through the pixels, which stay what they were. Every step is a change of its own.
*/

Placement :: struct {
	rect:               draw.Rect, // on the canvas, or beyond
	origin, right, down: [2]int, // the pixel of `source` at its top left, and the way to the next ones
}

g_float: struct {
	is_active: bool,
	base:      Table, // the layer without it
	source:    Table,
	now, from: Placement, // and as it was at the start of the change that is open
}
g_nudging: bool // the change that is open is one of the arrow keys, and the next one goes on with it

// Tiles that painting on any part of that size can need
@(private)
tiles_touched :: proc "contextless" (r: draw.Rect) -> int {
	seen := draw.intersect(r, canvas_rect())
	return min((seen.w / TILE + 2) * (seen.h / TILE + 2), tiles_of(g_width, g_height)) if !draw.is_empty(seen) else 0
}

// Takes the selection off its layer. If there is none, all of it.
float_lift :: proc "contextless" () -> Refusal {
	if g_float.is_active {
		return .None
	}
	r := paint_clip()
	change_end()
	// To paint it, and for the edge of the hole
	if !pool_room(tiles_touched(r) + 2 * (r.w / TILE + r.h / TILE) + 8) {
		return .Memory_Short
	}
	g_state.selection = r
	g_float.base = g_tables[active_slot()]
	for tile in g_float.base {
		tile_hold(tile)
	}
	cursor := -1
	for at in tile_next(r, &cursor) {
		g_float.source[at] = g_float.base[at]
		tile_hold(g_float.source[at])
	}
	table_clear(&g_float.base, r)
	g_float.now = {r, {r.x, r.y}, {1, 0}, {0, 1}}
	g_float.from = g_float.now
	g_float.is_active = true
	return .None
}

// Lets pixels of the caller float, in 0xAARRGGBB. What is more than a side of the largest canvas is left out.
float_paste :: proc "contextless" (pixels: [^]u32, width, height: int, at: [2]int) -> Refusal {
	float_drop()
	w, h := min(width, SIDE_MOST), min(height, SIDE_MOST)
	r := draw.Rect{at.x, at.y, w, h}
	if !pool_room(tiles_of(w, h) + tiles_touched(r)) {
		return .Memory_Short
	}
	for row in 0 ..< (h + TILE - 1) / TILE {
		for column in 0 ..< (w + TILE - 1) / TILE {
			tile := tile_new()
			if tile == 0 {
				table_release(&g_float.source)
				return .Memory_Short
			}
			g_float.source[tile_at(column, row)] = tile
			to := tile_pixels(tile)
			for y in 0 ..< min(TILE, h - row * TILE) {
				for &pixel, x in to[y * TILE:][:min(TILE, w - column * TILE)] {
					new := pixels[(row * TILE + y) * width + column * TILE + x]
					pixel = new if new >> 24 != 0 else 0
				}
			}
		}
	}
	change_begin()
	g_float.base = g_tables[active_slot()]
	for tile in g_float.base {
		tile_hold(tile)
	}
	g_float.from = {} // it was nowhere
	g_float.is_active = true
	float_show({r, {0, 0}, {1, 0}, {0, 1}})
	change_end()
	return .None
}

// Begins a change to it.
float_step :: proc "contextless" () -> Refusal {
	change_end()
	need := tiles_touched(g_float.now.rect)
	if !pool_room(need + need / 2) { // it can come to more of the canvas than it is on now
		// The pixels from before it was taken off may be what is too much.
		float_drop()
		float_lift() or_return
	}
	change_begin()
	g_float.from = g_float.now
	return .None
}

// Shows it at another place, in the change that is open, instead of any that it had in there before.
float_show :: proc "contextless" (to: Placement) {
	change_restart()
	slot, cursor := active_slot(), -1
	for at in tile_next(draw.intersect(g_float.from.rect, canvas_rect()), &cursor) {
		tile_set(slot, at, g_float.base[at])
	}
	seen := draw.intersect(to.rect, canvas_rect())
	cursor = -1
	for at in tile_next(seen, &cursor) {
		part := draw.intersect(tile_rect(at), seen)
		pixels := tile_write(slot, at)
		if pixels == nil {
			continue
		}
		for y in part.y ..< part.y + part.h {
			from := to.origin + to.down * (y - to.rect.y) + to.right * (part.x - to.rect.x)
			for &pixel in pixels[y % TILE * TILE + part.x % TILE:][:part.w] {
				new := pixel_get(&g_float.source, from.x, from.y)
				pixel = over(pixel, new, new >> 24)
				from += to.right
			}
		}
	}
	g_float.now, g_state.selection = to, to.rect
}

// Escape: as it was before the change that is open
float_cancel :: proc "contextless" () {
	change_restart()
	change_end()
	g_float.now = g_float.from
	g_state.selection = g_float.now.rect
}

// It is a part of its layer from here on. What lies beyond the canvas is gone, but for undo.
float_drop :: proc "contextless" () {
	change_end()
	if g_float.is_active {
		table_release(&g_float.base)
		table_release(&g_float.source)
		g_float.is_active = false
	}
	g_state.selection = draw.intersect(g_state.selection, canvas_rect())
	if draw.is_empty(g_state.selection) {
		g_state.selection = {}
	}
}

placement_flip :: proc "contextless" (p: Placement, across: bool) -> Placement {
	p := p
	if across {
		p.origin += p.right * (p.rect.w - 1)
		p.right = -p.right
	} else {
		p.origin += p.down * (p.rect.h - 1)
		p.down = -p.down
	}
	return p
}

// By a quarter about its middle, clockwise or not. Four of them lead back to the same place.
placement_turn :: proc "contextless" (p: Placement, clockwise: bool) -> Placement {
	r := p.rect
	new := Placement{rect = {r.x + half_of(r.w - r.h), r.y - half_of(r.w - r.h), r.h, r.w}}
	if clockwise {
		new.origin = p.origin + p.down * (r.h - 1)
		new.right, new.down = -p.down, p.right
	} else {
		new.origin = p.origin + p.right * (r.w - 1)
		new.right, new.down = p.down, -p.right
	}
	return new
}

// Toward 0, so that half of -n is -(half of n)
@(private)
half_of :: proc "contextless" (n: int) -> int {
	return n / 2
}

Float_Change :: enum u8 {
	Flip_Across,
	Flip_Down,
	Turn_Right,
	Turn_Left,
}

// One step of its own: mirrors or turns the selection, or all of the layer if there is none.
float_change :: proc "contextless" (key: Float_Change) -> Refusal {
	float_lift() or_return
	float_step() or_return
	to := g_float.now
	switch key {
	case .Flip_Across: to = placement_flip(to, across = true)
	case .Flip_Down:   to = placement_flip(to, across = false)
	case .Turn_Right:  to = placement_turn(to, clockwise = true)
	case .Turn_Left:   to = placement_turn(to, clockwise = false)
	}
	float_show(to)
	change_end()
	return .None
}

// Moves it, for the arrow keys. Presses that follow each other are one change.
float_nudge :: proc "contextless" (by: [2]int) -> Refusal {
	if !g_nudging || !g_float.is_active {
		float_lift() or_return
		float_step() or_return
	}
	to := g_float.now
	to.rect.x = clamp(to.rect.x + by.x, -to.rect.w, g_width)
	to.rect.y = clamp(to.rect.y + by.y, -to.rect.h, g_height)
	float_show(to)
	g_nudging = true
	return .None
}

// Makes the selection empty, or all of the layer. The selection stays.
selection_clear :: proc "contextless" () {
	if g_float.is_active {
		change_begin()
		cursor := -1
		for at in tile_next(draw.intersect(g_float.now.rect, canvas_rect()), &cursor) {
			tile_set(active_slot(), at, g_float.base[at])
		}
		float_drop()
		return
	}
	change_begin()
	layer_clear(paint_clip())
	change_end()
}
