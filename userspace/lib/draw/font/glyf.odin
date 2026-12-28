// Turns a glyph into straight edges in pixels, the curves flattened and the composites resolved.
package font

import "lib:math"

PARTS_MOST :: 128 // glyphs one picture is put together from, itself included
DEPTH_MOST :: 8 // composites within composites; real fonts have 3
POINTS_MOST :: 1 << 16 // over all parts
SCALE_MOST :: 64 << 16 // the largest entry of a part's matrix, in 16.16
SHIFT_MOST :: i64(1) << 36 // the furthest a part is moved, in 16.16 font units
REACH_MOST :: 4096 << 8 // the furthest a point may be from the pen, in 1/256 pixel

// Pixels in 1/256, from the pen on the baseline, y downward. It points the way the contour goes.
Edge :: struct {
	x0, y0, x1, y1: i32,
}

Point :: struct {
	x, y: i32, // as in Edge
}

// Takes font units to those of the whole glyph: X = xx x + xy y + dx. All in 16.16.
Transform :: struct {
	xx, xy, yx, yy, dx, dy: i64,
}

// One part of a composite glyph.
Part :: struct {
	flags, glyph: u32,
	place:        Transform, // within the composite
}

// Where a reader of a simple glyph's flags is.
Flags :: struct {
	at, repeat: int,
	flag:       u32,
}

// Where a reader of its points is: flags, x and y each have a place of their own.
Points :: struct {
	flags:      Flags,
	x_at, y_at: int,
	x, y:       i32, // of the last point, in font units
}

// https://learn.microsoft.com/en-us/typography/opentype/spec/glyf#simple-glyph-description
ON_CURVE :: 0x01
X_SHORT :: 0x02
Y_SHORT :: 0x04
REPEAT :: 0x08
X_SAME_OR_POSITIVE :: 0x10
Y_SAME_OR_POSITIVE :: 0x20

// https://learn.microsoft.com/en-us/typography/opentype/spec/glyf#composite-glyph-description
ARGS_ARE_WORDS :: 0x0001
ARGS_ARE_XY :: 0x0002
HAS_SCALE :: 0x0008
MORE_PARTS :: 0x0020
HAS_XY_SCALE :: 0x0040
HAS_MATRIX :: 0x0080
OFFSET_SCALED :: 0x0800
OFFSET_UNSCALED :: 0x1000

// The glyph's bytes, none for an empty one.
// https://learn.microsoft.com/en-us/typography/opentype/spec/loca#loca--index-to-location
glyph_data :: proc "contextless" (f: ^Font, glyph: u32) -> (data: []u8, ok: bool) {
	if glyph >= f.glyphs {
		return
	}
	g := int(glyph)
	start, end: int
	if f.long_loca {
		if len(f.loca) < 4 * g + 8 {
			return
		}
		start, end = int(get_u32(f.loca, 4 * g)), int(get_u32(f.loca, 4 * g + 4))
	} else {
		if len(f.loca) < 2 * g + 4 {
			return
		}
		start, end = 2 * int(get_u16(f.loca, 2 * g)), 2 * int(get_u16(f.loca, 2 * g + 2))
	}
	if start > end || end > len(f.glyf) {
		return
	}
	return f.glyf[start:end], true
}

// Adds the edges of `glyph`, placed by `t`, to the scratch.
// https://learn.microsoft.com/en-us/typography/opentype/spec/glyf#glyph-headers
outline :: proc "contextless" (f: ^Font, glyph: u32, size: i32, t: Transform, depth: int, scratch: ^Scratch) -> bool {
	scratch.parts += 1
	if depth > DEPTH_MOST || scratch.parts > PARTS_MOST {
		return false
	}
	data := glyph_data(f, glyph) or_return
	if len(data) == 0 {
		return true
	}
	if len(data) < 10 {
		return false
	}
	if get_i16(data, 0) >= 0 {
		return outline_simple(f, data, size, t, scratch)
	}
	at := 10
	for {
		part := part_read(data, &at) or_return
		place := transform_join(t, part.place) or_return
		outline(f, part.glyph, size, place, depth + 1, scratch) or_return
		if part.flags & MORE_PARTS == 0 {
			return true
		}
	}
}

// The next part of a composite, at `at`, which is moved past it.
// https://learn.microsoft.com/en-us/typography/opentype/spec/glyf#composite-glyph-description
part_read :: proc "contextless" (data: []u8, at: ^int) -> (part: Part, ok: bool) {
	part.flags = get_u16(data, at^)
	part.glyph = get_u16(data, at^ + 2)
	at^ += 4
	// A part placed by matching two points is refused.
	if part.flags & ARGS_ARE_XY == 0 {
		return
	}
	x, y: i64
	if part.flags & ARGS_ARE_WORDS != 0 {
		x, y = i64(get_i16(data, at^)), i64(get_i16(data, at^ + 2))
		at^ += 4
	} else {
		x, y = i64(i8(get_u8(data, at^))), i64(i8(get_u8(data, at^ + 1)))
		at^ += 2
	}
	m := Transform{xx = 1 << 16, yy = 1 << 16}
	if part.flags & HAS_SCALE != 0 {
		m.xx = scale_next(data, at)
		m.yy = m.xx
	} else if part.flags & HAS_XY_SCALE != 0 {
		m.xx = scale_next(data, at)
		m.yy = scale_next(data, at)
	} else if part.flags & HAS_MATRIX != 0 {
		m.xx = scale_next(data, at)
		m.yx = scale_next(data, at)
		m.xy = scale_next(data, at)
		m.yy = scale_next(data, at)
	}
	m.dx, m.dy = x << 16, y << 16
	if part.flags & (OFFSET_SCALED | OFFSET_UNSCALED) == OFFSET_SCALED {
		m.dx, m.dy = m.xx * x + m.xy * y, m.yx * x + m.yy * y
	}
	part.place = m
	return part, at^ <= len(data)
}

// The next entry of a part's matrix, from 2.14 in the file to 16.16.
scale_next :: proc "contextless" (data: []u8, at: ^int) -> i64 {
	entry := i64(get_i16(data, at^)) << 2
	at^ += 2
	return entry
}

// First `inner`, then `outer`. False if that is past what a part may be scaled or moved.
transform_join :: proc "contextless" (outer, inner: Transform) -> (t: Transform, ok: bool) {
	t = {
		xx = (outer.xx * inner.xx + outer.xy * inner.yx) >> 16,
		xy = (outer.xx * inner.xy + outer.xy * inner.yy) >> 16,
		yx = (outer.yx * inner.xx + outer.yy * inner.yx) >> 16,
		yy = (outer.yx * inner.xy + outer.yy * inner.yy) >> 16,
		dx = outer.dx + ((outer.xx * inner.dx + outer.xy * inner.dy) >> 16),
		dy = outer.dy + ((outer.yx * inner.dx + outer.yy * inner.dy) >> 16),
	}
	scale := max(abs(t.xx), abs(t.xy), abs(t.yx), abs(t.yy))
	return t, scale <= SCALE_MOST && max(abs(t.dx), abs(t.dy)) <= SHIFT_MOST
}

flag_next :: proc "contextless" (data: []u8, f: ^Flags) -> u32 {
	if f.repeat > 0 {
		f.repeat -= 1
		return f.flag
	}
	f.flag = get_u8(data, f.at)
	f.at += 1
	if f.flag & REPEAT != 0 {
		f.repeat = int(get_u8(data, f.at))
		f.at += 1
	}
	return f.flag
}

// The bytes one coordinate takes.
coordinate_bytes :: proc "contextless" (flag, short, same: u32) -> int {
	return 1 if flag & short != 0 else 0 if flag & same != 0 else 2
}

// The next coordinate, from the one before it.
coordinate_next :: proc "contextless" (data: []u8, at: ^int, flag, short, same: u32, last: i32) -> i32 {
	value := last
	if flag & short != 0 {
		change := i32(get_u8(data, at^))
		value += change if flag & same != 0 else -change
	} else if flag & same == 0 {
		value += get_i16(data, at^)
	}
	at^ += coordinate_bytes(flag, short, same)
	return value
}

point_place :: proc "contextless" (f: ^Font, size: i32, t: Transform, x, y: i32) -> (p: Point, ok: bool) {
	upem := i64(f.units_per_em) << 8
	px := math.floor_div((t.xx * i64(x) + t.xy * i64(y) + t.dx) * i64(size) + upem / 2, upem)
	py := -math.floor_div((t.yx * i64(x) + t.yy * i64(y) + t.dy) * i64(size) + upem / 2, upem)
	return {i32(px), i32(py)}, abs(px) <= REACH_MOST && abs(py) <= REACH_MOST
}

// Between two off-curve points in a row lies an on-curve one that the file leaves out.
middle :: proc "contextless" (a, b: Point) -> Point {
	return {(a.x + b.x) >> 1, (a.y + b.y) >> 1}
}

// Finds the points of a simple glyph with at least one contour. They are read as they are needed.
points_open :: proc "contextless" (data: []u8, contours: int) -> (points: Points, count: int, ok: bool) {
	start_of_flags := CONTOUR_ENDS + 2 * contours + 2
	start_of_flags += int(get_u16(data, start_of_flags - 2)) // the instructions, which we skip
	if start_of_flags > len(data) {
		return
	}
	count = int(get_u16(data, CONTOUR_ENDS + 2 * contours - 2)) + 1
	flags := Flags{at = start_of_flags}
	x_bytes, y_bytes := 0, 0
	for _ in 0 ..< count {
		flag := flag_next(data, &flags)
		x_bytes += coordinate_bytes(flag, X_SHORT, X_SAME_OR_POSITIVE)
		y_bytes += coordinate_bytes(flag, Y_SHORT, Y_SAME_OR_POSITIVE)
	}
	points = {flags = {at = start_of_flags}, x_at = flags.at, y_at = flags.at + x_bytes}
	return points, count, points.y_at + y_bytes <= len(data)
}

CONTOUR_ENDS :: 10 // where a simple glyph has the number of the last point of each contour

outline_simple :: proc "contextless" (f: ^Font, data: []u8, size: i32, t: Transform, scratch: ^Scratch) -> bool {
	contours := int(get_i16(data, 0))
	if contours == 0 {
		return true
	}
	points, count := points_open(data, contours) or_return
	scratch.points += count
	if scratch.points > POINTS_MOST {
		return false
	}
	index := 0
	for contour in 0 ..< contours {
		last := int(get_u16(data, CONTOUR_ENDS + 2 * contour))
		if last < index || last >= count {
			return false
		}
		contour_add(f, data, &points, last + 1 - index, size, t, scratch) or_return
		index = last + 1
	}
	return true
}

// Adds the edges of the next `count` points, which are one closed line.
contour_add :: proc "contextless" (f: ^Font, data: []u8, points: ^Points, count: int, size: i32, t: Transform, scratch: ^Scratch) -> bool {
	first, at, control, first_off: Point
	started, has_control, has_first_off: bool
	for _ in 0 ..< count {
		on := point_next(data, points) or_return
		p := point_place(f, size, t, points.x, points.y) or_return
		if !started {
			// A contour may begin off the curve: then it starts further on.
			if on {
				first, at, started = p, p, true
			} else if !has_first_off {
				first_off, has_first_off = p, true
			} else {
				first = middle(first_off, p)
				at, control, started, has_control = first, p, true, true
			}
		} else if on {
			curve_add(scratch, at, control if has_control else middle(at, p), p) or_return
			at, has_control = p, false
		} else {
			if has_control {
				next := middle(control, p)
				curve_add(scratch, at, control, next) or_return
				at = next
			}
			control, has_control = p, true
		}
	}
	if !started {
		return true
	}
	if has_first_off {
		if has_control {
			next := middle(control, first_off)
			curve_add(scratch, at, control, next) or_return
			at = next
		}
		control, has_control = first_off, true
	}
	return curve_add(scratch, at, control if has_control else middle(at, first), first)
}

// Moves to the next point. `on`: it is on the curve, not a control point.
point_next :: proc "contextless" (data: []u8, p: ^Points) -> (on, ok: bool) {
	flag := flag_next(data, &p.flags)
	p.x = coordinate_next(data, &p.x_at, flag, X_SHORT, X_SAME_OR_POSITIVE, p.x)
	p.y = coordinate_next(data, &p.y_at, flag, Y_SHORT, Y_SAME_OR_POSITIVE, p.y)
	return flag & ON_CURVE != 0, p.x >= -32768 && p.x <= 32767 && p.y >= -32768 && p.y <= 32767
}

/*
A quadratic Bezier as straight edges. In n equal steps they stray at most d / 4n^2 from the curve,
where d = |a - 2 control + b|; n is taken to keep that under 1/16 pixel. A straight line comes here
with its middle as the control point, so d is next to nothing and it stays one edge.
*/
curve_add :: proc "contextless" (scratch: ^Scratch, a, control, b: Point) -> bool {
	bend := abs(a.x - 2 * control.x + b.x) + abs(a.y - 2 * control.y + b.y)
	n := i64(1)
	for n < 64 && n * n * 64 < i64(bend) {
		n += 1
	}
	if scratch.work -= 8 + 4 * int(n); scratch.work < 0 {
		return false
	}
	// Level at an end: a straight line, whose control point is on it, or the top or bottom of a curve
	if control.y == a.y {
		flat_add(scratch, a.y, control.x - a.x)
	}
	if control.y == b.y {
		flat_add(scratch, b.y, b.x - control.x)
	}
	from := a
	for i in 1 ..= n {
		u, v, half := n - i, i, n * n / 2
		to := Point{
			i32(math.floor_div(u * u * i64(a.x) + 2 * u * v * i64(control.x) + v * v * i64(b.x) + half, n * n)),
			i32(math.floor_div(u * u * i64(a.y) + 2 * u * v * i64(control.y) + v * v * i64(b.y) + half, n * n)),
		}
		// A level edge crosses no line of samples.
		if from.y != to.y {
			if scratch.count == EDGES_MOST {
				return false
			}
			scratch.edges[scratch.count] = {from.x, from.y, to.x, to.y}
			scratch.count += 1
		}
		from = to
	}
	return true
}
