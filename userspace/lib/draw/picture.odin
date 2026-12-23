#+vet !unused-procedures
package draw

import "lib:math"
import "lib:sys"

// Lines, circles and triangles, and pictures of another size or with holes

// Both ends are drawn, and from b to a it is the same line. Bresenham's algorithm:
// https://xlinux.nist.gov/dads/HTML/bresenham.html. It starts where the line enters the clip, so one that is
// mostly outside costs no more than what can be seen.
line :: proc "contextless" (to: Surface, a, b: [2]int, color: u32) {
	along := 0 if abs(b.x - a.x) >= abs(b.y - a.y) else 1 // the axis on which each pixel is one further
	across := 1 - along
	from, until := a, b
	if from[along] > until[along] {
		from, until = until, from
	}
	run, rise := until[along] - from[along], until[across] - from[across]
	if run == 0 {
		fill(to, {a.x, a.y, 1, 1}, color)
		return
	}
	step := 1 if rise >= 0 else -1
	rise = abs(rise)
	low := [2]int{to.clip.x, to.clip.y}
	high := low + {to.clip.w, to.clip.h}
	first := max(from[along], low[along])
	error := 2 * rise * (first - from[along]) + run
	place: [2]int
	place[across] = from[across] + step * (error / (2 * run))
	error %= 2 * run
	for at in first ..< min(until[along] + 1, high[along]) {
		place[along] = at
		if place[across] >= low[across] && place[across] < high[across] {
			to.pixels[place.y * to.pitch + place.x] = color
		}
		error += 2 * rise
		if error >= 2 * run {
			error -= 2 * run
			place[across] += step
		}
	}
}

// Filled: each pixel that is no further from the center than the radius. With 0 it is the center alone.
circle :: proc "contextless" (to: Surface, center: [2]int, radius: int, color: u32) {
	for y in max(-radius, to.clip.y - center.y) ..< min(radius + 1, to.clip.y + to.clip.h - center.y) {
		half := int(math.sqrt(f64(radius * radius - y * y)))
		hline(to, center.x - half, center.y + y, 2 * half + 1, color)
	}
}

/*
Filled. The points are corners of pixels, so (0, 0), (8, 0), (0, 8) is half of 8 by 8. A pixel is drawn if its
middle is inside. One on an edge belongs to the triangle that has it as its top or left edge, so two side by side
leave no gap and share no pixel. Edge functions with the top-left rule:
https://fgiesen.wordpress.com/2013/02/08/triangle-rasterization-in-practice/. There each pixel is tested. Here each
edge is solved for the first and the last pixel of a row.
*/
triangle :: proc "contextless" (to: Surface, a, b, c: [2]int, color: u32) {
	area := (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
	if area == 0 {
		return
	}
	// In this order all that is inside is to the same side of each edge.
	corners := [3][2]int{a, b, c} if area > 0 else [3][2]int{a, c, b}
	for y in max(min(a.y, b.y, c.y), to.clip.y) ..< min(max(a.y, b.y, c.y), to.clip.y + to.clip.h) {
		first, end := to.clip.x, to.clip.x + to.clip.w
		for from, i in corners {
			edge := corners[(i + 1) % 3] - from
			least := 0 if edge.y < 0 || edge.y == 0 && edge.x > 0 else 1 // 0: a top or left edge has its pixels
			// The middle of pixel x is inside if at_0 - 2 * edge.y * x >= least.
			at_0 := edge.x * (2 * (y - from.y) + 1) - edge.y * (1 - 2 * from.x)
			switch {
			case edge.y < 0:   first = max(first, math.ceil_div(least - at_0, -2 * edge.y))
			case edge.y > 0:   end = min(end, math.floor_div(at_0 - least, 2 * edge.y) + 1)
			case at_0 < least: end = first
			}
		}
		hline(to, first, y, end - first, color)
	}
}

// Puts `part` of a picture on all of `r`, larger or smaller. Each pixel is the one of the picture that its
// middle lies on. `part` has to be inside of the clip of the picture, or nothing is drawn.
stretch :: proc "contextless" (to: Surface, r: Rect, from: Surface, part: Rect) {
	seen := intersect(r, to.clip)
	if is_empty(seen) || is_empty(part) || intersect(part, from.clip) != part {
		return
	}
	// Columns of the picture for each on the screen, 32.32. Rounded up, or a middle that lies right between two
	// columns would get the wrong one.
	step := math.ceil_div(u64(part.w) << 32, u64(r.w))
	above := -1 // the row of the picture that the row above shows
	for y in seen.y ..< seen.y + seen.h {
		row := to.pixels[y * to.pitch + seen.x:]
		source := part.y + (2 * (y - r.y) + 1) * part.h / (2 * r.h)
		if source == above && to.pitch != 0 {
			sys.pixels_copy(row, to.pixels[(y - 1) * to.pitch + seen.x:], seen.w)
			continue
		}
		above = source
		pixels := from.pixels[source * from.pitch + part.x:]
		at := (step + 1) / 2 + u64(seen.x - r.x) * step
		for &pixel in row[:seen.w] {
			pixel = pixels[at >> 32]
			at += step
		}
	}
}

// As blit, but without the pixels of one color, and mirrored left to right if asked.
sprite :: proc "contextless" (to: Surface, x, y: int, from: Surface, part: Rect, hole: u32, mirrored := false) {
	there := intersect(part, from.clip)
	left := part.x + part.w - there.x - there.w if mirrored else there.x - part.x
	whole := Rect{x + left, y + there.y - part.y, there.w, there.h}
	r := intersect(whole, to.clip)
	for row in r.y ..< r.y + r.h {
		source := from.pixels[(there.y + row - whole.y) * from.pitch + there.x:]
		for &pixel, i in to.pixels[row * to.pitch + r.x:][:r.w] {
			column := r.x - whole.x + i
			if color := source[there.w - 1 - column if mirrored else column]; color != hole {
				pixel = color
			}
		}
	}
}
