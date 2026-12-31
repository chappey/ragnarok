#+vet !unused-procedures
/*
Shapes and pictures in memory of 32-bit pixels, 0x00RRGGBB. Nothing here allocates or has state but
tables that are made when they are first used, and nothing is drawn outside of the clip of a surface. Services 18
*/
// [doc:services/18#18]
package draw

import "lib:math"
import "lib:sys"

Surface :: struct {
	pixels:        [^]u32,
	pitch:         int, // pixels from one row to the next. With 0 it is one row, which stands for whichever is drawn
	width, height: int,
	clip:          Rect, // never larger than the surface
}

surface :: proc "contextless" (pixels: [^]u32, pitch, width, height: int) -> Surface {
	return {pixels, pitch, width, height, {0, 0, width, height}}
}

// The same pixels, of which only those in `r` can be drawn.
clipped :: proc "contextless" (s: Surface, r: Rect) -> Surface {
	s := s
	s.clip = intersect(s.clip, r)
	return s
}

fill :: proc "contextless" (to: Surface, r: Rect, color: u32) {
	part := intersect(r, to.clip)
	if part.w == to.pitch && part.h > 0 { // whole rows follow each other, so it is one long one
		part.w, part.h = part.w * part.h, 1
	}
	for y in part.y ..< part.y + part.h {
		run_fill(to.pixels[y * to.pitch + part.x:], part.w, color)
	}
}

hline :: proc "contextless" (to: Surface, x, y, width: int, color: u32) {
	fill(to, {x, y, width, 1}, color)
}

// The border of a rectangle, on its inside.
stroke :: proc "contextless" (to: Surface, r: Rect, thick: int, color: u32) {
	inside := r
	fill(to, split_top(&inside, thick), color)
	fill(to, split_bottom(&inside, thick), color)
	fill(to, split_left(&inside, thick), color)
	fill(to, split_right(&inside, thick), color)
}

// Copies `part` of a picture so that its top left is at (x, y). Its corners can be round.
blit :: proc "contextless" (to: Surface, x, y: int, from: Surface, part: Rect, radius := 0) {
	whole := Rect{x, y, part.w, part.h}
	there := from.clip
	there.x += x - part.x
	there.y += y - part.y
	r := intersect(intersect(whole, there), to.clip)
	if radius <= 0 {
		for row in r.y ..< r.y + r.h {
			source := from.pixels[(row - y + part.y) * from.pitch + r.x - x + part.x:]
			target := to.pixels[row * to.pitch + r.x:]
			sys.pixels_copy(target, source, r.w)
		}
		return
	}
	if is_empty(r) {
		return
	}
	size := radius_of(whole, radius)
	for row in r.y ..< r.y + r.h {
		source := from.pixels[(row - y + part.y) * from.pitch + r.x - x + part.x:]
		target := to.pixels[row * to.pitch + r.x:]
		first, end := straight(whole, r, row, size)
		if end > first {
			sys.pixels_copy(target[first - r.x:], source[first - r.x:], end - first)
		}
		if end - first == r.w {
			continue
		}
		covers := corner_row(whole, row, size)
		for column in r.x ..< first {
			pixel := &target[column - r.x]
			pixel^ = blend(pixel^, source[column - r.x], u32(covers[column - whole.x]))
		}
		for column in end ..< r.x + r.w {
			pixel := &target[column - r.x]
			pixel^ = blend(pixel^, source[column - r.x], u32(covers[whole.x + whole.w - 1 - column]))
		}
	}
}

// As blit, for a picture that says in the top byte of each pixel how much it hides, up to 255.
blit_glass :: proc "contextless" (to: Surface, x, y: int, from: Surface, part: Rect, radius: int) {
	whole := Rect{x, y, part.w, part.h}
	there := from.clip
	there.x += x - part.x
	there.y += y - part.y
	r := intersect(intersect(whole, there), to.clip)
	if is_empty(r) {
		return
	}
	size := radius_of(whole, radius)
	for row in r.y ..< r.y + r.h {
		source := from.pixels[(row - y + part.y) * from.pitch + r.x - x + part.x:]
		target := to.pixels[row * to.pitch + r.x:]
		first, end := straight(whole, r, row, size)
		run_glass(target[first - r.x:], source[first - r.x:], end - first)
		if end - first == r.w {
			continue
		}
		covers := corner_row(whole, row, size)
		for column in r.x ..< first {
			pixel, color := &target[column - r.x], source[column - r.x]
			pixel^ = blend(pixel^, blend_plain(pixel^, color, color >> 24), u32(covers[column - whole.x]))
		}
		for column in end ..< r.x + r.w {
			pixel, color := &target[column - r.x], source[column - r.x]
			pixel^ = blend(pixel^, blend_plain(pixel^, color, color >> 24), u32(covers[whole.x + whole.w - 1 - column]))
		}
	}
}

// Filled, with round corners.
rounded_rect :: proc "contextless" (to: Surface, r: Rect, radius: int, color: u32) {
	part := intersect(r, to.clip)
	if is_empty(part) {
		return
	}
	size := radius_of(r, radius)
	middle := intersect(part, {r.x, r.y + size, r.w, r.h - 2 * size})
	fill(to, middle, color)
	for y in part.y ..< part.y + part.h {
		if y >= r.y + size && y < r.y + r.h - size {
			continue
		}
		row := to.pixels[y * to.pitch:]
		first, end := straight(r, part, y, size)
		run_fill(row[first:], end - first, color)
		covers := corner_row(r, y, size)
		for x in part.x ..< first {
			row[x] = blend(row[x], color, u32(covers[x - r.x]))
		}
		for x in end ..< part.x + part.w {
			row[x] = blend(row[x], color, u32(covers[r.x + r.w - 1 - x]))
		}
	}
}

// Only the border of the same shape, on its inside.
stroke_rounded :: proc "contextless" (to: Surface, r: Rect, radius, thick: int, color: u32) {
	border_draw(to, r, radius, thick, color, nil)
}

// Filled, with a border on its inside. Better than one shape on top of another: where both edges cross one pixel nothing
// of what is behind shines through, and no pixel is drawn twice.
rounded_box :: proc "contextless" (to: Surface, r: Rect, radius, thick: int, ground, border: u32) {
	border_draw(to, r, radius, thick, border, ground)
}

@(private)
border_draw :: proc "contextless" (to: Surface, r: Rect, radius, thick: int, border: u32, ground: Maybe(u32)) {
	part := intersect(r, to.clip)
	if is_empty(part) {
		return
	}
	color, is_filled := ground.?
	size := radius_of(r, radius)
	thick := thick
	thick = max(thick, 0)
	inner := inset(r, thick)
	inner_size := radius_of(inner, size - thick)
	side := max(size, thick) // the columns and rows at each end that are not all the same
	for y in part.y ..< part.y + part.h {
		row := to.pixels[y * to.pitch:]
		if y >= r.y + side && y < r.y + r.h - side {
			for edge in ([2]Rect{{r.x, y, thick, 1}, {max(r.x + r.w - thick, r.x + thick), y, thick, 1}}) {
				fill(to, intersect(edge, r), border)
			}
			if is_filled {
				fill(to, {inner.x, y, inner.w, 1}, color)
			}
			continue
		}
		in_border := y < r.y + thick || y >= r.y + r.h - thick
		if in_border || is_filled {
			fill(to, {r.x + side, y, r.w - 2 * side, 1}, border if in_border else color)
		}
		for x := part.x; x < part.x + part.w; x += 1 {
			if x >= r.x + side && x < r.x + r.w - side {
				x = r.x + r.w - side - 1
				continue
			}
			outer, within := cover(r, x, y, size), u32(0)
			if contains(inner, {x, y}) {
				within = min(cover(inner, x, y, inner_size), outer)
			}
			switch {
			case outer == 0:
			case is_filled: row[x] = blend(row[x], blend(border, color, within * 255 / outer), outer)
			case:           row[x] = blend(row[x], border, outer - within)
			}
		}
	}
}

// -- Round corners --

RADIUS_MOST :: 16 // our choice

@(private)
Corner :: [RADIUS_MOST][RADIUS_MOST]u8 // how much of each pixel is inside, up to 255; the outermost first

@(private)
g_corners: [RADIUS_MOST + 1]Corner // for each radius. The innermost pixel is never 0 once it is made

// The area of each pixel that lies inside of the circle: exact from top to bottom, and in strips from side to side.
@(private)
corner_make :: proc "contextless" (radius: int) -> ^Corner {
	STRIPS :: 64 // our choice: more change no number by more than 1
	corner := &g_corners[radius]
	if corner[radius - 1][radius - 1] != 0 {
		return corner
	}
	for y in 0 ..< radius {
		for x in 0 ..= y { // the other half is the same
			inside: f64
			for i in 0 ..< STRIPS {
				along := f64(radius - 1 - x) + (f64(i) + 0.5) / STRIPS // from the middle of the circle
				height := math.sqrt(max(f64(radius * radius) - along * along, 0))
				inside += clamp(height - f64(radius - 1 - y), 0, 1)
			}
			corner[y][x] = u8(inside * 255 / STRIPS + 0.5)
			corner[x][y] = corner[y][x]
		}
	}
	return corner
}

// How round `r` can be.
@(private)
radius_of :: proc "contextless" (r: Rect, radius: int) -> int {
	return clamp(radius, 0, max(min(r.w / 2, r.h / 2, RADIUS_MOST), 0))
}

// The columns of a row, of those in `part`, that no corner of `r` touches. `size` is what radius_of gives, here and below.
@(private)
straight :: proc "contextless" (r, part: Rect, row, size: int) -> (first, end: int) {
	first, end = part.x, part.x + part.w
	if min(row - r.y, r.y + r.h - 1 - row) < size {
		first = clamp(r.x + size, first, end) // a narrow part can lie all in one corner
		end = clamp(r.x + r.w - size, first, end)
	}
	return
}

// The coverage of a row that goes through corners, from either side.
@(private)
corner_row :: proc "contextless" (r: Rect, row, size: int) -> ^[RADIUS_MOST]u8 {
	return &corner_make(size)[min(row - r.y, r.y + r.h - 1 - row)]
}

@(private)
cover :: proc "contextless" (r: Rect, x, y, size: int) -> u32 {
	from_side, from_end := min(x - r.x, r.x + r.w - 1 - x), min(y - r.y, r.y + r.h - 1 - y)
	if from_side >= size || from_end >= size {
		return 255
	}
	return u32(corner_make(size)[from_end][from_side])
}
