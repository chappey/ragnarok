#+vet !unused-procedures
/*
Shapes and pictures in memory of 32-bit pixels, 0x00RRGGBB. Nothing here allocates or has state but a
table of corners, and nothing is drawn outside of the clip of a surface. Services 18
*/
package draw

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
	for y in part.y ..< part.y + part.h {
		for &pixel in to.pixels[y * to.pitch + part.x:][:part.w] {
			pixel = color
		}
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
	for row in r.y ..< r.y + r.h {
		source := from.pixels[(row - y + part.y) * from.pitch + r.x - x + part.x:]
		target := to.pixels[row * to.pitch + r.x:]
		first, end := straight(whole, r, row, radius)
		if end > first {
			sys.pixels_copy(target[first - r.x:], source[first - r.x:], end - first)
		}
		for column in r.x ..< first {
			pixel := &target[column - r.x]
			pixel^ = blend(pixel^, source[column - r.x], cover(whole, column, row, radius))
		}
		for column in end ..< r.x + r.w {
			pixel := &target[column - r.x]
			pixel^ = blend(pixel^, source[column - r.x], cover(whole, column, row, radius))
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
	for row in r.y ..< r.y + r.h {
		source := from.pixels[(row - y + part.y) * from.pitch + r.x - x + part.x:]
		first, end := straight(whole, r, row, radius)
		for &pixel, i in to.pixels[row * to.pitch + r.x:][:r.w] {
			color := source[i]
			mixed := blend_plain(pixel, color & 0xFFFFFF, color >> 24)
			is_corner := r.x + i < first || r.x + i >= end
			pixel = blend(pixel, mixed, cover(whole, r.x + i, row, radius)) if is_corner else mixed
		}
	}
}

// Filled, with round corners.
rounded_rect :: proc "contextless" (to: Surface, r: Rect, radius: int, color: u32) {
	part := intersect(r, to.clip)
	for y in part.y ..< part.y + part.h {
		row := to.pixels[y * to.pitch:]
		first, end := straight(r, part, y, radius)
		for x in part.x ..< first {
			row[x] = blend(row[x], color, cover(r, x, y, radius))
		}
		for &pixel in row[first:end] {
			pixel = color
		}
		for x in end ..< part.x + part.w {
			row[x] = blend(row[x], color, cover(r, x, y, radius))
		}
	}
}

// -- Round corners --

RADIUS_MOST :: 16 // our choice

@(private)
Corner :: [RADIUS_MOST][RADIUS_MOST]u8 // how much of each pixel is inside, up to 255; the outermost first

@(private)
g_corners: [RADIUS_MOST + 1]Corner // for each radius. The innermost pixel is never 0 once it is made

@(private)
corner_make :: proc "contextless" (radius: int) -> ^Corner {
	FINE :: 8 // samples of a pixel, each way
	corner := &g_corners[radius]
	if corner[radius - 1][radius - 1] != 0 {
		return corner
	}
	limit := radius * 2 * FINE // in half samples
	for y in 0 ..< radius {
		for x in 0 ..< radius {
			inside := 0
			for i in 0 ..< FINE * FINE {
				dx := limit - 2 * (x * FINE + i % FINE) - 1
				dy := limit - 2 * (y * FINE + i / FINE) - 1
				inside += 1 if dx * dx + dy * dy <= limit * limit else 0
			}
			corner[y][x] = u8(inside * 255 / (FINE * FINE))
		}
	}
	return corner
}

// How round `r` can be.
@(private)
radius_of :: proc "contextless" (r: Rect, radius: int) -> int {
	return clamp(radius, 0, min(r.w / 2, r.h / 2, RADIUS_MOST))
}

// The columns of a row, of those in `part`, that no corner of `r` touches.
@(private)
straight :: proc "contextless" (r, part: Rect, row, radius: int) -> (first, end: int) {
	size := radius_of(r, radius)
	first, end = part.x, part.x + part.w
	if min(row - r.y, r.y + r.h - 1 - row) < size {
		first = clamp(r.x + size, first, end) // a narrow part can lie all in one corner
		end = clamp(r.x + r.w - size, first, end)
	}
	return
}

@(private)
cover :: proc "contextless" (r: Rect, x, y, radius: int) -> u32 {
	size := radius_of(r, radius)
	from_side, from_end := min(x - r.x, r.x + r.w - 1 - x), min(y - r.y, r.y + r.h - 1 - y)
	if from_side >= size || from_end >= size {
		return 255
	}
	return u32(corner_make(size)[from_end][from_side])
}
