#+vet !unused-procedures
package draw

import "lib:math"

// Signs that say the same in every program: lines in a square of 16 by 16, so they are sharp at any size of the text.

Icon :: enum u8 {
	Arrow_Left, Arrow_Right, Arrow_Up, Arrow_Down,
	Chevron_Left, Chevron_Right, Chevron_Up, Chevron_Down,
	Close,
	Search,
	Gear,
	Star,
	Folder,
	Bell,
	Check,
}

ICON_MOST  :: 64 // our choice: pixels, each way
@(private)
ICON_EDGES :: 512 // our choice: more than any of them has

// In the middle of `r`, as large as fits. Those with an inside can be `filled`, such as a star that was given.
icon :: proc "contextless" (to: Surface, r: Rect, which: Icon, color: u32, filled := false) {
	@(static) memory: [ICON_EDGES * (size_of(Edge) + size_of(Piece) + size_of(Crossing)) + ICON_MOST * 16 + 1024]u8
	@(static) raster: Raster
	size := min(r.w, r.h, ICON_MOST)
	if size <= 0 || raster.edges == nil && !raster_open(&raster, memory[:], ICON_MOST, ICON_MOST, ICON_EDGES) {
		return
	}
	ops: [64]Path_Op
	points: [96][2]f64
	path := path_open(ops[:], points[:])
	scale, x, y := f64(size) / 16, f64(r.x + (r.w - size) / 2), f64(r.y + (r.h - size) / 2)
	place := Mat2D{scale, 0, 0, scale, x, y}
	fills := filled
	#partial switch which { // the others are the one to the left, mirrored and turned
	case .Arrow_Right, .Chevron_Right: place = {-scale, 0, 0, scale, x + f64(size), y}
	case .Arrow_Up, .Chevron_Up:       place = {0, scale, scale, 0, x, y}
	case .Arrow_Down, .Chevron_Down:   place = {0, -scale, scale, 0, x, y + f64(size)}
	}
	switch which {
	case .Arrow_Left, .Arrow_Right, .Arrow_Up, .Arrow_Down:
		icon_line(&path, {{13, 8}, {3, 8}})
		icon_line(&path, {{7, 4}, {3, 8}, {7, 12}})
		fills = false
	case .Chevron_Left, .Chevron_Right, .Chevron_Up, .Chevron_Down:
		icon_line(&path, {{10, 3.5}, {5.5, 8}, {10, 12.5}})
		fills = false
	case .Close:
		icon_line(&path, {{4, 4}, {12, 12}})
		icon_line(&path, {{12, 4}, {4, 12}})
		fills = false
	case .Check:
		icon_line(&path, {{3, 8.5}, {6.5, 12}, {13, 4.5}})
		fills = false
	case .Search:
		icon_circle(&path, {7, 7}, 4.5)
		icon_line(&path, {{10.3, 10.3}, {13.8, 13.8}})
		fills = false
	case .Gear:
		TEETH :: 8
		for i in 0 ..< TEETH * 4 { // two points outside, two inside
			far := 6.6 if i % 4 < 2 else 4.8
			s, c := math.sincos((f64(i) - 0.5 + (0.12 if i % 2 == 0 else -0.12)) * math.TAU / (TEETH * 4))
			if i == 0 {
				move_to(&path, 8 + far * c, 8 + far * s)
			} else {
				line_to(&path, 8 + far * c, 8 + far * s)
			}
		}
		path_close(&path)
		icon_circle(&path, {8, 8}, 2.2)
	case .Star:
		for i in 0 ..< 10 {
			far := 6.8 if i % 2 == 0 else 2.9
			s, c := math.sincos(f64(i) * math.TAU / 10)
			if i == 0 {
				move_to(&path, 8 + far * s, 8.5 - far * c)
			} else {
				line_to(&path, 8 + far * s, 8.5 - far * c)
			}
		}
		path_close(&path)
	case .Folder:
		icon_line(&path, {{1.5, 3.5}, {6, 3.5}, {7.5, 5.5}, {14.5, 5.5}, {14.5, 13}, {1.5, 13}})
		path_close(&path)
	case .Bell:
		move_to(&path, 8, 1.8)
		cubic_to(&path, 5.7, 1.8, 3.8, 3.7, 3.8, 6)
		icon_on(&path, {{3.8, 9.2}, {2.3, 11.5}, {13.7, 11.5}, {12.2, 9.2}, {12.2, 6}})
		cubic_to(&path, 12.2, 3.7, 10.3, 1.8, 8, 1.8)
		path_close(&path)
		move_to(&path, 6.4, 13.4)
		cubic_to(&path, 6.7, 14.7, 9.3, 14.7, 9.6, 13.4)
	}
	clip := clip_open(intersect(to.clip, {int(x), int(y), size, size}), nil)
	paint := Paint{color = color, alpha = 255, blend = .Light}
	if fills {
		path_fill(&raster, to, &clip, &path, place, .Even_Odd, &paint)
	}
	pen := Stroke{width = 1.25, least = 1, cap = .Round, join = .Round}
	path_stroke(&raster, to, &clip, &path, place, &pen, &paint)
}

@(private)
icon_line :: proc "contextless" (p: ^Path, points: [][2]f64) {
	move_to(p, points[0].x, points[0].y)
	icon_on(p, points[1:])
}

@(private)
icon_on :: proc "contextless" (p: ^Path, points: [][2]f64) {
	for v in points {
		line_to(p, v.x, v.y)
	}
}

// Of four curves, which are off by less than 0.03 % of the radius.
@(private)
icon_circle :: proc "contextless" (p: ^Path, center: [2]f64, radius: f64) {
	BEND :: 0.5522847498 // 4 / 3 * (sqrt(2) - 1): the middle of each curve is then on the circle
	r, k := radius, radius * BEND
	x, y := center.x, center.y
	move_to(p, x + r, y)
	cubic_to(p, x + r, y + k, x + k, y + r, x, y + r)
	cubic_to(p, x - k, y + r, x - r, y + k, x - r, y)
	cubic_to(p, x - r, y - k, x - k, y - r, x, y - r)
	cubic_to(p, x + k, y - r, x + r, y - k, x + r, y)
	path_close(p)
}
