package paint

import "lib:draw"
import "lib:math"

// Painting that takes all there is up to an edge: filling, and going over from one color to another

Seed :: [2]i16
#assert(SIDE_MOST <= int(max(i16)))

// Whether two pixels differ by no more than that much in anything. What is transparent has no color to differ in.
is_near :: #force_inline proc "contextless" (a, b: u32, tolerance: int) -> bool {
	return a == b || (tolerance > 0 && is_near_slow(a, b, tolerance))
}

@(private)
is_near_slow :: proc "contextless" (a, b: u32, tolerance: int) -> bool {
	alpha_a, alpha_b := int(a >> 24), int(b >> 24)
	if abs(alpha_a - alpha_b) > tolerance {
		return false
	}
	for shift := u32(0); shift < 24; shift += 8 {
		if abs(int(a >> shift & 255) * alpha_a - int(b >> shift & 255) * alpha_b) > tolerance * 255 {
			return false
		}
	}
	return true
}

/*
Puts all pixels in the mask that a way over pixels like the first one leads to, in the active layer and the
selection. The mask has to be empty. It goes by whole spans: each puts a seed on the stack for every run of such
pixels above and below it. A seed that finds no room is left out, and then the canvas is searched for pixels above or
below filled ones, until there are none. So any stack will do, and a small one only takes longer.
*/
flood_fill :: proc "contextless" (at: [2]int, tolerance: int, stack: []Seed) {
	clip := paint_clip()
	if !draw.contains(clip, at) || len(stack) == 0 {
		return
	}
	table := &g_tables[active_slot()]
	old := pixel_get(table, at.x, at.y)
	is_open :: #force_inline proc "contextless" (table: ^Table, x, y: int, old: u32, tolerance: int) -> bool {
		return g_mask[y * g_width + x] == 0 && is_near(pixel_get(table, x, y), old, tolerance)
	}
	low, high := at.y, at.y // the rows with filled pixels
	stack[0] = {i16(at.x), i16(at.y)}
	count := 1
	for count > 0 {
		dropped := count == len(stack) // then a search has stopped early
		for count > 0 {
			count -= 1
			x, y := int(stack[count].x), int(stack[count].y)
			if !is_open(table, x, y, old, tolerance) {
				continue
			}
			first, end := x, x + 1
			for first > clip.x && is_open(table, first - 1, y, old, tolerance) {
				first -= 1
			}
			for end < clip.x + clip.w && is_open(table, end, y, old, tolerance) {
				end += 1
			}
			span_put(first, y, end - first)
			low, high = min(low, y), max(high, y)
			for beside in ([2]int{y - 1, y + 1}) {
				if beside < clip.y || beside >= clip.y + clip.h {
					continue
				}
				was := false // the pixel at the left is one as well
				for i in first ..< end {
					is := is_open(table, i, beside, old, tolerance)
					if is && !was {
						if count == len(stack) {
							dropped = true
							break
						}
						stack[count] = {i16(i), i16(beside)}
						count += 1
					}
					was = is
				}
			}
		}
		if !dropped {
			break
		}
		search: for y in max(low - 1, clip.y) ..= min(high + 1, clip.y + clip.h - 1) {
			for x in clip.x ..< clip.x + clip.w {
				i := y * g_width + x
				if (y > clip.y && g_mask[i - g_width] != 0) || (y < clip.y + clip.h - 1 && g_mask[i + g_width] != 0) {
					if is_open(table, x, y, old, tolerance) {
						stack[count] = {i16(x), i16(y)}
						count += 1
						if count == len(stack) {
							break search
						}
					}
				}
			}
		}
	}
}

// All of the selection, from one color at `a` to the other at `b`: along that line, or in circles around `a`.
gradient_put :: proc "contextless" (a, b: [2]int, colors: [2]u32, circles: bool) {
	by := vector_of(b - a)
	square := by.x * by.x + by.y * by.y
	if square == 0 {
		return
	}
	mixed: [256]u32
	for &color, i in mixed {
		color = over(colors[0] | 0xFF00_0000, colors[1], u32(i))
	}
	slot, clip, cursor := active_slot(), paint_clip(), -1
	for at in tile_next(clip, &cursor) {
		part := draw.intersect(tile_rect(at), clip)
		to := tile_write(slot, at)
		if to == nil {
			continue
		}
		for y in part.y ..< part.y + part.h {
			from := vector_of({part.x - a.x, y - a.y})
			for &pixel, i in to[y % TILE * TILE + part.x % TILE:][:part.w] {
				x := from.x + f32(i)
				t := math.sqrt((x * x + from.y * from.y) / square) if circles else (x * by.x + from.y * by.y) / square
				pixel = mixed[int(clamp(t, 0, 1) * 255 + 0.5)]
			}
		}
	}
}
