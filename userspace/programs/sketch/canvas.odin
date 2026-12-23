package sketch

import "lib:draw"
import "lib:math"

/*
Painting on the canvas, without a window. Every shape is made of spans, and span_put alone changes pixels, after
history.odin has saved what was there. Shapes can reach out of the canvas.
*/

SIDE_MOST   :: 4096 // our choice, as the others
PIXELS_MOST :: 8 << 20 // a canvas has four bytes for each, and the history as much again
RADIUS_MOST :: 40
PAPER       :: 0xFFFFFF // what an eraser leaves

g_canvas: draw.Surface // 0x00RRGGBB
g_disc: [RADIUS_MOST + 1]int // half the width of the brush, by the distance from its middle row
g_radius: int

span_put :: proc "contextless" (x, y, width: int, color: u32) {
	r := draw.intersect({x, y, width, 1}, g_canvas.clip)
	if draw.is_empty(r) {
		return
	}
	history_save(r)
	for &pixel in g_canvas.pixels[r.y * g_canvas.pitch + r.x:][:r.w] {
		pixel = color
	}
}

box_put :: proc "contextless" (r: draw.Rect, color: u32) {
	seen := draw.intersect(r, g_canvas.clip)
	for y in seen.y ..< seen.y + seen.h {
		span_put(seen.x, y, seen.w, color)
	}
}

// -- The brush: all pixels no further from its middle than the radius and a half, or just that one for 0 --

brush_set :: proc "contextless" (radius: int) {
	g_radius = clamp(radius, 0, RADIUS_MOST)
	half := g_radius
	for y in 0 ..= g_radius {
		for half * half + y * y > g_radius * g_radius + g_radius { // the square of a half more, but for a quarter
			half -= 1
		}
		g_disc[y] = half
	}
}

brush_put :: proc "contextless" (at: [2]int, color: u32) {
	for y in max(-g_radius, -at.y) ..= min(g_radius, g_canvas.height - 1 - at.y) {
		half := g_disc[abs(y)]
		span_put(at.x - half, at.y + y, 2 * half + 1, color)
	}
}

// The brush at every pixel from one place to the other, with both.
line_put :: proc "contextless" (a, b: [2]int, color: u32) {
	by := b - a
	steps := max(abs(by.x), abs(by.y))
	if steps == 0 {
		brush_put(a, color)
		return
	}
	for i in 0 ..= steps {
		x := math.floor_div(2 * by.x * i + steps, 2 * steps) // to the nearest
		y := math.floor_div(2 * by.y * i + steps, 2 * steps)
		brush_put({a.x + x, a.y + y}, color)
	}
}

// -- Shapes in the box that has two pixels in its corners --

box_between :: proc "contextless" (a, b: [2]int) -> draw.Rect {
	return {min(a.x, b.x), min(a.y, b.y), abs(a.x - b.x) + 1, abs(a.y - b.y) + 1}
}

// Its outline has the middle of the brush on the edge of the box, and sharp corners.
rectangle_put :: proc "contextless" (r: draw.Rect, filled: bool, color: u32) {
	if filled {
		box_put(r, color)
		return
	}
	THICK := 2 * g_radius + 1
	rest := draw.inset(r, -g_radius)
	box_put(draw.split_top(&rest, THICK), color)
	box_put(draw.split_bottom(&rest, THICK), color)
	box_put(draw.split_left(&rest, THICK), color)
	box_put(draw.split_right(&rest, THICK), color)
}

// The first pixel of a row that is in the ellipse of a box: its middle is, or the ellipse would not touch a side of
// a narrow box without it. The last one is as far from the other side. `width` if there is no such row.
ellipse_first :: proc "contextless" (width, height, y: int) -> int {
	if y < 0 || y >= height {
		return width
	}
	if y == (height - 1) / 2 || y == height / 2 {
		return 0
	}
	from_middle := 2 * y + 1 - height
	limit := width * width * (height * height - from_middle * from_middle)
	low, high := 0, (width - 1) / 2
	for low < high {
		x := (low + high) / 2
		if across := (2 * x + 1 - width) * height; across * across <= limit {
			high = x
		} else {
			low = x + 1
		}
	}
	return low
}

// The outline is the brush at every pixel of the ellipse with one beside, above or below it that is outside.
ellipse_put :: proc "contextless" (r: draw.Rect, filled: bool, color: u32) {
	margin := 0 if filled else g_radius
	for y in max(0, -r.y - margin) ..< min(r.h, g_canvas.height - r.y + margin) {
		first := ellipse_first(r.w, r.h, y)
		if filled {
			span_put(r.x + first, r.y + y, r.w - 2 * first, color)
			continue
		}
		end := max(ellipse_first(r.w, r.h, y - 1), ellipse_first(r.w, r.h, y + 1), first + 1)
		for x in first ..< min(end, (r.w + 1) / 2) {
			brush_put({r.x + x, r.y + y}, color)
			brush_put({r.x + r.w - 1 - x, r.y + y}, color)
		}
	}
}

// -- Filling --

Seed :: [2]i16
#assert(SIDE_MOST <= int(max(i16)))

FILLED :: 0x0100_0000 // on a pixel that this fill has reached, until its end

/*
Colors all pixels that a way over pixels of the same color leads to. It goes by whole spans: each puts a seed on the
stack for every run of the old color above and below it. A seed that finds no room is left out, and then the canvas
is searched for old pixels above or below filled ones, until there are none. So any stack will do, and a small one
only takes longer.
*/
flood_fill :: proc "contextless" (at: [2]int, color: u32, stack: []Seed) {
	if !draw.contains(g_canvas.clip, at) || len(stack) == 0 {
		return
	}
	pixels, width, height := g_canvas.pixels, g_canvas.width, g_canvas.height
	old := pixels[at.y * width + at.x]
	if old == color {
		return
	}
	low, high := at.y, at.y // the rows with filled pixels
	stack[0] = {i16(at.x), i16(at.y)}
	count := 1
	for count > 0 {
		dropped := count == len(stack) // then a search has stopped early
		for count > 0 {
			count -= 1
			x, y := int(stack[count].x), int(stack[count].y)
			row := pixels[y * width:]
			if row[x] != old {
				continue
			}
			first, end := x, x + 1
			for first > 0 && row[first - 1] == old {
				first -= 1
			}
			for end < width && row[end] == old {
				end += 1
			}
			span_put(first, y, end - first, color | FILLED)
			low, high = min(low, y), max(high, y)
			for beside in ([2]int{y - 1, y + 1}) {
				if beside < 0 || beside >= height {
					continue
				}
				other := pixels[beside * width:]
				for i in first ..< end {
					if other[i] != old || (i > first && other[i - 1] == old) {
						continue
					}
					if count == len(stack) {
						dropped = true
						break
					}
					stack[count] = {i16(i), i16(beside)}
					count += 1
				}
			}
		}
		if !dropped {
			break
		}
		search: for y in max(low - 1, 0) ..= min(high + 1, height - 1) {
			for x in 0 ..< width {
				i := y * width + x
				if pixels[i] != old {
					continue
				}
				if (y > 0 && pixels[i - width] == color | FILLED) || (y < height - 1 && pixels[i + width] == color | FILLED) {
					stack[count] = {i16(x), i16(y)}
					count += 1
					if count == len(stack) {
						break search
					}
				}
			}
		}
	}
	for &pixel in pixels[low * width:][:(high - low + 1) * width] {
		pixel &= FILLED - 1
	}
}
