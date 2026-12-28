package paint

import "lib:draw"
import "lib:math"
import "lib:ui"
import "lib:ui/theme"

// The canvas in the window: which part of it, how large, and what is drawn on top

SAMPLES_MOST :: 4 // each way, of the block that one pixel of the window shows
GRID_LEAST   :: 8 // our choice: pixels of the window for one of the canvas, from which on they have lines between them
CHECKER      :: 8 // our choice: pixels of the window, for what is behind transparent parts

// How many pixels of the window show how many of the canvas.
@(rodata)
ZOOMS := [15][2]int{
	{1, 8}, {1, 6}, {1, 4}, {1, 3}, {1, 2}, {1, 1}, {2, 1}, {3, 1}, {4, 1}, {6, 1}, {8, 1}, {12, 1}, {16, 1}, {24, 1}, {32, 1},
}
ZOOM_ONE :: 5

g_view: draw.Rect // where the canvas can be seen, as of the last picture
g_place: draw.Rect // all of the canvas, which can reach out of that
g_zoom := ZOOM_ONE
g_fitted: bool // all of it stays in sight, but no larger than it is
g_lines: [SAMPLES_MOST][SIDE_MOST]u32 // rows of the canvas, all layers together
// -- The canvas in the window --

canvas_at :: proc "contextless" (p: [2]int) -> [2]int {
	zoom := ZOOMS[g_zoom]
	at := p - {g_place.x, g_place.y}
	// A pointer far outside is as good as one a bit outside, and the numbers of an ellipse stay small.
	return {
		clamp(math.floor_div(at.x * zoom[1] + zoom[1] / 2, zoom[0]), -SIDE_MOST, 2 * SIDE_MOST),
		clamp(math.floor_div(at.y * zoom[1] + zoom[1] / 2, zoom[0]), -SIDE_MOST, 2 * SIDE_MOST),
	}
}

view_middle :: proc "contextless" () -> [2]int {
	return {g_view.x + g_view.w / 2, g_view.y + g_view.h / 2}
}

view_pan :: proc "contextless" (by: [2]int) {
	g_place.x += by.x
	g_place.y += by.y
	g_fitted = false
	view_settle()
}

// The pixel of the canvas at `around` stays there.
zoom_step :: proc "contextless" (by: int, around: [2]int) {
	was := ZOOMS[g_zoom]
	g_zoom = clamp(g_zoom + by, 0, len(ZOOMS) - 1)
	now := ZOOMS[g_zoom]
	g_place.x = around.x - (around.x - g_place.x) * was[1] * now[0] / (was[0] * now[1])
	g_place.y = around.y - (around.y - g_place.y) * was[1] * now[0] / (was[0] * now[1])
	g_fitted = false
	view_settle()
}

// The largest up to `most` that shows all of the canvas.
zoom_fit :: proc "contextless" (most: int) {
	g_zoom = 0
	for i in 1 ..= most {
		up, down := ZOOMS[i][0], ZOOMS[i][1]
		if g_width * up <= g_view.w * down && g_height * up <= g_view.h * down {
			g_zoom = i
		}
	}
	g_fitted = false
	view_settle()
}

// Puts a canvas with room around it in the middle, and lets no other leave a gap.
view_settle :: proc "contextless" () {
	zoom := ZOOMS[g_zoom]
	w, h := max(g_width * zoom[0] / zoom[1], 1), max(g_height * zoom[0] / zoom[1], 1)
	x := g_view.x + (g_view.w - w) / 2 if w <= g_view.w else clamp(g_place.x, g_view.x + g_view.w - w, g_view.x)
	y := g_view.y + (g_view.h - h) / 2 if h <= g_view.h else clamp(g_place.y, g_view.y + g_view.h - h, g_view.y)
	g_place = {x, y, w, h}
}

canvas_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	g_view = r
	if g_fitted {
		zoom_fit(ZOOM_ONE)
		g_fitted = true
	}
	view_settle()
	compose()
	to := draw.clipped(c.surface, draw.inset(r, -1))
	draw.stroke(to, draw.inset(g_place, -1), 1, theme.BORDER_HI)
	to = draw.clipped(c.surface, r)
	if g_zoom >= ZOOM_ONE {
		canvas_stretch(to)
		if g_grid && ZOOMS[g_zoom][0] >= GRID_LEAST {
			grid_draw(to)
		}
	} else {
		canvas_shrink(to)
	}
	if !draw.is_empty(g_state.selection) {
		selection_draw(to)
	}
	if g_mode == .Paint && has_size(g_tool) && g_tool != .Text && draw.contains(r, g_pointer) {
		brush_draw(to)
	}
}

checker_colors :: proc "contextless" () -> [2]u32 {
	return {theme.SURFACE | 0xFF00_0000, theme.BORDER | 0xFF00_0000}
}

// Each pixel of the canvas is a square with sharp edges.
canvas_stretch :: proc "contextless" (to: draw.Surface) {
	up, seen := ZOOMS[g_zoom][0], draw.intersect(g_place, to.clip)
	if draw.is_empty(seen) {
		return
	}
	first := (seen.x - g_place.x) / up
	line := g_lines[0][:(seen.x + seen.w - 1 - g_place.x) / up + 1 - first]
	above, band := -1, -1 // the row of the canvas and of the checkerboard that the row above shows
	checkers := checker_colors()
	for y in seen.y ..< seen.y + seen.h {
		out := to.pixels[y * to.pitch + seen.x:][:seen.w]
		row, dark := (y - g_place.y) / up, (y - seen.y) / CHECKER & 1
		if row == above && dark == band {
			copy(out, to.pixels[(y - 1) * to.pitch + seen.x:][:seen.w])
			continue
		}
		if row != above {
			row_read(&g_shown, first, row, line)
		}
		above, band = row, dark
		at, left := 0, up - (seen.x - g_place.x) % up // of this square
		for &pixel, x in out {
			color := line[at]
			if color >> 24 != 255 {
				color = over(checkers[(x / CHECKER + dark) & 1], color, color >> 24)
			}
			pixel = color & 0xFF_FFFF
			if left -= 1; left == 0 {
				at, left = at + 1, up
			}
		}
	}
}

// Each pixel is the average of some of its block, so that no thin line is lost. Red and blue are added up in one word.
canvas_shrink :: proc "contextless" (to: draw.Surface) {
	block := ZOOMS[g_zoom][1]
	samples := min(block, SAMPLES_MOST)
	across, down: [SAMPLES_MOST]int // from the start of a block. Only a canvas smaller than one has less
	for i in 0 ..< samples {
		across[i], down[i] = min(i * block / samples, g_width - 1), min(i * block / samples, g_height - 1)
	}
	part := u32(1 << 16 / (samples * samples) + 1) // of a sum, in 16.16. Exact for all that these can be
	seen := draw.intersect(g_place, to.clip)
	if draw.is_empty(seen) {
		return
	}
	first := (seen.x - g_place.x) * block
	count := min(seen.w * block, g_width - first)
	checkers := checker_colors()
	for y in seen.y ..< seen.y + seen.h {
		for j in 0 ..< samples {
			row_read(&g_shown, first, (y - g_place.y) * block + down[j], g_lines[j][:count])
		}
		dark := (y - seen.y) / CHECKER & 1
		for &pixel, x in to.pixels[y * to.pitch + seen.x:][:seen.w] {
			red_blue, green: u32
			ground := checkers[(x / CHECKER + dark) & 1]
			for j in 0 ..< samples {
				at := g_lines[j][x * block:]
				for i in across[:samples] {
					color := at[i]
					if color >> 24 != 255 {
						color = over(ground, color, color >> 24)
					}
					red_blue += color & 0xFF00FF
					green += color >> 8 & 0xFF
				}
			}
			pixel = (red_blue >> 16) * part >> 16 << 16 | green * part >> 16 << 8 | (red_blue & 0xFFFF) * part >> 16
		}
	}
}

grid_draw :: proc "contextless" (to: draw.Surface) {
	STRENGTH :: 72 // our choice, of 255
	// A line of one color is not seen on some picture: these go away from what is below them.
	line_over :: #force_inline proc "contextless" (below: u32) -> u32 {
		light := (below >> 16 & 255) * 2 + (below >> 8 & 255) * 5 + (below & 255) // about how the eye weighs them
		return draw.blend_plain(below, 0 if light >= 128 * 8 else 0xFF_FFFF, STRENGTH)
	}
	up, seen := ZOOMS[g_zoom][0], draw.intersect(g_place, to.clip)
	for y in seen.y ..< seen.y + seen.h {
		row := to.pixels[y * to.pitch + seen.x:][:seen.w]
		if (y - g_place.y) % up == 0 {
			for &pixel in row {
				pixel = line_over(pixel)
			}
			continue
		}
		for x := (up - (seen.x - g_place.x) % up) % up; x < seen.w; x += up {
			row[x] = line_over(row[x])
		}
	}
}

// Where the edge of a pixel of the canvas is in the window
edge_at :: proc "contextless" (start, at: int) -> int {
	zoom := ZOOMS[g_zoom]
	return start + math.floor_div(at * zoom[0], zoom[1])
}

// Dashes of black and white, which can be seen on anything
selection_draw :: proc "contextless" (to: draw.Surface) {
	DASH :: 4
	s := g_state.selection
	x, y := edge_at(g_place.x, s.x), edge_at(g_place.y, s.y)
	r := draw.Rect{x, y, max(edge_at(g_place.x, s.x + s.w) - x, 1), max(edge_at(g_place.y, s.y + s.h) - y, 1)}
	r = draw.inset(r, -1)
	rest := r
	for side in ([4]draw.Rect{draw.split_top(&rest, 1), draw.split_bottom(&rest, 1), draw.split_left(&rest, 1), draw.split_right(&rest, 1)}) {
		seen := draw.intersect(side, to.clip)
		for row in seen.y ..< seen.y + seen.h {
			for column in seen.x ..< seen.x + seen.w {
				to.pixels[row * to.pitch + column] = 0xFFFFFF if (row - r.y + column - r.x) / DASH & 1 == 0 else 0
			}
		}
	}
}
// The outline of what one click would paint, if it is large enough to be seen.
brush_draw :: proc "contextless" (to: draw.Surface) {
	zoom, at := ZOOMS[g_zoom], canvas_at(g_pointer)
	if (2 * g_radii[g_tool] + 1) * zoom[0] < 4 * zoom[1] {
		return
	}
	brush_set(g_radii[g_tool])
	edge :: proc "contextless" (start, at: int, zoom: [2]int) -> int {
		return start + math.floor_div(at * zoom[0], zoom[1])
	}
	for y in -g_radius ..= g_radius {
		half := g_disc[abs(y)]
		top, end := edge(g_place.y, at.y + y, zoom), edge(g_place.y, at.y + y + 1, zoom)
		left, right := edge(g_place.x, at.x - half, zoom), edge(g_place.x, at.x + half + 1, zoom)
		contrast_put(to, {left, top, 1, end - top})
		contrast_put(to, {right - 1, top, 1, end - top})
		// The steps to the next row further out, or all of the last one. No pixel twice, or it is what it was.
		inner_left, inner_right := right - 1, right - 1
		if abs(y) < g_radius {
			out := g_disc[abs(y) + 1]
			inner_left, inner_right = edge(g_place.x, at.x - out, zoom), edge(g_place.x, at.x + out + 1, zoom)
		}
		for line in ([2]int{top if y <= 0 else -1, end - 1 if y >= 0 else -1}) {
			if line >= 0 {
				contrast_put(to, {left + 1, line, inner_left - left - 1, 1})
				contrast_put(to, {inner_right, line, right - 1 - inner_right, 1})
			}
		}
	}
}

// Black on what is light, and white on the rest.
contrast_put :: proc "contextless" (to: draw.Surface, r: draw.Rect) {
	seen := draw.intersect(r, to.clip)
	for y in seen.y ..< seen.y + seen.h {
		for &pixel in to.pixels[y * to.pitch + seen.x:][:seen.w] {
			light := 2 * (pixel >> 16) + 5 * (pixel >> 8 & 0xFF) + pixel & 0xFF // roughly how bright each looks
			pixel = 0 if light > 8 * 110 else 0xFFFFFF
		}
	}
}
