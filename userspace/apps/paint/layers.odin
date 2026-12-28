package paint

import "lib:draw"

// What can be done with whole layers. Each is one change. The one at the bottom is the first.

// Why something was not done
Refusal :: enum u8 {
	None,
	Picture_Large,
	Layers_Full,
	Memory_Short,
	Last_Layer,
	No_Layer_Beyond,
	Layer_Hidden,
}

refusal_text :: proc "contextless" (refusal: Refusal) -> string {
	@(static, rodata)
	TEXTS := [Refusal]string {
		.None            = "",
		.Picture_Large   = "This picture is so large that memory allows no more layers",
		.Layers_Full     = "There cannot be more than 8 layers",
		.Memory_Short    = "Not done: there is not enough memory. Fewer layers or a smaller part would help",
		.Last_Layer      = "The last layer stays",
		.No_Layer_Beyond = "There is no layer beyond that",
		.Layer_Hidden    = "Show both layers first",
	}
	return TEXTS[refusal]
}

// How many layers a canvas can have so that painting all of any one always finds the tiles for it.
layers_for :: proc "contextless" (width, height, pool: int) -> int {
	return clamp(pool / max(tiles_of(width, height), 1) - 2, 1, LAYERS_MOST) // those on show, and the change
}

// Begins with one layer, which is empty.
layers_reset :: proc "contextless" () {
	g_state = {count = 1}
	g_state.layers[0] = {opacity = 255, number = 1}
	g_layers_most = layers_for(g_width, g_height, g_pool_most)
}

@(private)
slot_free :: proc "contextless" () -> u8 {
	used: [LAYERS_MOST]bool
	for layer in g_state.layers[:g_state.count] {
		used[layer.slot] = true
	}
	for is_used, slot in used {
		if !is_used {
			return u8(slot)
		}
	}
	return 0
}

@(private)
number_free :: proc "contextless" () -> u8 {
	number := u8(1)
	for again := true; again; {
		again = false
		for layer in g_state.layers[:g_state.count] {
			if layer.number == number {
				number += 1
				again = true
			}
		}
	}
	return number
}

// A new one above the active one. Its table is empty, as is that of every slot without a layer.
layer_add :: proc "contextless" (copies := false) -> Refusal {
	if g_state.count >= g_layers_most {
		return .Picture_Large if g_layers_most < LAYERS_MOST else .Layers_Full
	}
	change_begin()
	from := g_state.layers[g_state.active]
	new := Layer{slot = slot_free(), opacity = 255, number = number_free()}
	if copies {
		new.opacity, new.hidden = from.opacity, from.hidden
	}
	g_state.active += 1
	for i := g_state.count; i > g_state.active; i -= 1 {
		g_state.layers[i] = g_state.layers[i - 1]
	}
	g_state.layers[g_state.active] = new
	g_state.count += 1
	if copies {
		for at in 0 ..< len(Table) {
			tile_set(new.slot, at, g_tables[from.slot][at])
		}
	}
	change_end()
	return .None
}

@(private)
layer_take_out :: proc "contextless" (index: int) {
	slot := g_state.layers[index].slot
	for at in 0 ..< len(Table) {
		tile_set(slot, at, 0)
	}
	for i in index ..< g_state.count - 1 {
		g_state.layers[i] = g_state.layers[i + 1]
	}
	g_state.count -= 1
	g_state.layers[g_state.count] = {}
	g_state.active = max(index - 1, 0)
}

layer_delete :: proc "contextless" () -> Refusal {
	if g_state.count == 1 {
		return .Last_Layer
	}
	change_begin()
	layer_take_out(g_state.active)
	change_end()
	return .None
}

// The active one changes places with the one above it, or below for -1.
layer_move :: proc "contextless" (by: int) -> Refusal {
	to := g_state.active + by
	if to < 0 || to >= g_state.count {
		return .No_Layer_Beyond
	}
	change_begin()
	layers := &g_state.layers
	layers[g_state.active], layers[to] = layers[to], layers[g_state.active]
	g_state.active = to
	stale_all()
	change_end()
	return .None
}

layer_hide :: proc "contextless" (index: int) {
	change_begin()
	g_state.layers[index].hidden = !g_state.layers[index].hidden
	stale_all()
	change_end()
}

// Within a change that is open, as a slider goes through many.
layer_fade :: proc "contextless" (opacity: int) {
	if layer := &g_state.layers[g_state.active]; int(layer.opacity) != opacity {
		layer.opacity = u8(clamp(opacity, 0, 255))
		stale_all()
	}
}

// Paints the active layer on the one below, which then looks as both did.
layer_merge :: proc "contextless" () -> Refusal {
	if g_state.active == 0 {
		return .No_Layer_Beyond
	}
	above, below := g_state.layers[g_state.active], &g_state.layers[g_state.active - 1]
	if above.hidden || below.hidden {
		return .Layer_Hidden
	}
	change_begin()
	if !pool_room(tiles_of(g_width, g_height)) {
		change_end()
		return .Memory_Short
	}
	slot, opacity := below.slot, u32(below.opacity)
	below.opacity = 255
	cursor := -1
	for at in tile_next(canvas_rect(), &cursor) {
		top := g_tables[above.slot][at]
		if top == 0 && (opacity == 255 || g_tables[slot][at] == 0) {
			continue
		}
		if g_tables[slot][at] == 0 && above.opacity == 255 {
			tile_set(slot, at, top)
			continue
		}
		pixels := tile_write(slot, at)
		if pixels == nil { // not after pool_room
			continue
		}
		if opacity < 255 {
			for &pixel in pixels[:TILE_PIXELS] {
				alpha := faded(pixel >> 24, opacity)
				pixel = pixel & 0xFF_FFFF | alpha << 24 if alpha != 0 else 0
			}
		}
		run_over(pixels[:TILE_PIXELS], tile_pixels(top), u32(above.opacity))
	}
	layer_take_out(g_state.active)
	stale_all()
	change_end()
	return .None
}

// Makes a part of the active layer empty, in the change that is open.
layer_clear :: proc "contextless" (r: draw.Rect) {
	slot, seen, cursor := active_slot(), draw.intersect(r, canvas_rect()), -1
	for at in tile_next(seen, &cursor) {
		if g_tables[slot][at] == 0 {
			continue
		}
		if part := draw.intersect(tile_rect(at), seen); part == tile_rect(at) {
			tile_set(slot, at, 0)
		} else if pixels := tile_write(slot, at); pixels != nil {
			tile_clear(pixels, part)
		}
	}
}
