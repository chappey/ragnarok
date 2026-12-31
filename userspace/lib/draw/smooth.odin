#+vet !unused-procedures
package draw

import "lib:math"

// Lines, discs and shadows with soft edges, at places between pixels. What a pixel gets goes by the distance of its middle
// from the edge, which is all but the exact area for edges that bend little. Mixed in linear light (Services 18.3
// [doc:services/18#18]), but for
// shadows, which only darken.

// With round ends. `a` and `b` are in pixels, whose middles are at a half.
line_smooth :: proc "contextless" (to: Surface, a, b: [2]f32, width: f32, color: u32) {
	reach := max(width, 0) / 2 + 0.5
	low := [2]f32{min(a.x, b.x), min(a.y, b.y)} - reach
	high := [2]f32{max(a.x, b.x), max(a.y, b.y)} + reach
	r := intersect(to.clip, rect_around(low, high))
	along := b - a
	square := along.x * along.x + along.y * along.y
	for y in r.y ..< r.y + r.h {
		row := to.pixels[y * to.pitch:]
		for x in r.x ..< r.x + r.w {
			from := [2]f32{f32(x) + 0.5, f32(y) + 0.5} - a
			part := clamp((from.x * along.x + from.y * along.y) / square, 0, 1) if square > 0 else 0
			away := from - along * part
			if left := reach * reach - away.x * away.x - away.y * away.y; left > 0 {
				covered := clamp(reach - math.sqrt(away.x * away.x + away.y * away.y), 0, min(width, 1))
				row[x] = blend(row[x], color, u32(covered * 255 + 0.5))
			}
		}
	}
}

circle_smooth :: proc "contextless" (to: Surface, center: [2]f32, radius: f32, color: u32) {
	reach := radius + 0.5
	if radius <= 0 {
		return
	}
	r := intersect(to.clip, rect_around(center - reach, center + reach))
	for y in r.y ..< r.y + r.h {
		row := to.pixels[y * to.pitch:]
		down := f32(y) + 0.5 - center.y
		for x in r.x ..< r.x + r.w {
			side := f32(x) + 0.5 - center.x
			if away := side * side + down * down; away < reach * reach {
				row[x] = blend(row[x], color, u32(clamp(reach - math.sqrt(away), 0, 1) * 255 + 0.5))
			}
		}
	}
}

// The pixels that such a part of the plane touches. No larger than any surface, whatever the numbers are.
@(private)
rect_around :: proc "contextless" (low, high: [2]f32) -> Rect {
	MOST :: f32(1 << 20)
	if !(low.x <= high.x && low.y <= high.y) { // also if one is no number
		return {}
	}
	x, y := int(math.floor(clamp(low.x, -MOST, MOST))), int(math.floor(clamp(low.y, -MOST, MOST)))
	return {x, y, int(math.ceil(clamp(high.x, -MOST, MOST))) - x, int(math.ceil(clamp(high.y, -MOST, MOST))) - y}
}

SHADOW_MOST :: 64 // our choice: pixels

/*
The shadow of a box with round corners, to be drawn before the box. It fades over `reach` pixels, up to 64, begins with `dark` of 255,
and lies `down` pixels below the box, as if light came from above. What the box hides is left alone.
*/
shadow :: proc "contextless" (to: Surface, box: Rect, radius, reach, dark: int, down := 0, color := u32(0)) {
	if is_empty(box) || reach <= 0 || dark <= 0 {
		return
	}
	size := radius_of(box, radius)
	reach := reach
	reach = min(reach, SHADOW_MOST)
	level :: proc "contextless" (away: f32, size, reach, dark: int) -> u32 {
		left := clamp(1 - (away - f32(size)) / f32(reach), 0, 1)
		return u32(f32(min(dark, 255)) * left * left + 0.5)
	}
	levels: [RADIUS_MOST + SHADOW_MOST + 1]u32 // straight away from a side, which most of it is
	for &l, i in levels {
		l = level(f32(i), size, reach, dark)
	}
	cast_by := Rect{box.x, box.y + down, box.w, box.h}
	inner := inset(cast_by, size) // it goes by the distance from this
	r := intersect(to.clip, inset(cast_by, -reach))
	for y in r.y ..< r.y + r.h {
		row := to.pixels[y * to.pitch:]
		below := max(inner.y - y, y - (inner.y + inner.h - 1), 0)
		hidden := Rect{r.x + r.w, y, 0, 1} // the columns of this row that the box covers whole
		if from_end := min(y - box.y, box.y + box.h - 1 - y); from_end >= 0 {
			hidden = intersect(r, {box.x, y, box.w, 1} if from_end >= size else {box.x + size, y, box.w - 2 * size, 1})
		}
		for x := r.x; x < r.x + r.w; x += 1 {
			if hidden.w > 0 && x >= hidden.x && x < hidden.x + hidden.w {
				x = hidden.x + hidden.w - 1
				continue
			}
			if x >= inner.x && x < inner.x + inner.w { // the same up to the other corner, or to what is hidden
				end := min(inner.x + inner.w, r.x + r.w, hidden.x if hidden.w > 0 && hidden.x > x else max(int))
				run_blend(row[x:], end - x, color, levels[below])
				x = end - 1
				continue
			}
			side := max(inner.x - x, x - (inner.x + inner.w - 1))
			part := levels[side] if below == 0 else level(math.sqrt(f32(side * side + below * below)), size, reach, dark)
			row[x] = blend_plain(row[x], color, part)
		}
	}
}
