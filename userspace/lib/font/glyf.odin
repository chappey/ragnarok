// Turns a glyph into straight edges in pixels, the curves flattened and the composites resolved.
package font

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

// Where a reader of a simple glyph's flags is.
Flags :: struct {
	at, repeat: int,
	flag:       u32,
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
		flags := get_u16(data, at)
		part := get_u16(data, at + 2)
		at += 4
		// A part placed by matching two points is refused.
		if flags & ARGS_ARE_XY == 0 {
			return false
		}
		x, y: i64
		if flags & ARGS_ARE_WORDS != 0 {
			x, y = i64(get_i16(data, at)), i64(get_i16(data, at + 2))
			at += 4
		} else {
			x, y = i64(i8(get_u8(data, at))), i64(i8(get_u8(data, at + 1)))
			at += 2
		}
		m: [4]i64 = {1 << 16, 0, 0, 1 << 16} // xx, yx, xy, yy, the order in the file
		if flags & HAS_SCALE != 0 {
			m[0] = i64(get_i16(data, at)) << 2
			m[3] = m[0]
			at += 2
		} else if flags & HAS_XY_SCALE != 0 {
			m[0], m[3] = i64(get_i16(data, at)) << 2, i64(get_i16(data, at + 2)) << 2
			at += 4
		} else if flags & HAS_MATRIX != 0 {
			for &entry, i in m {
				entry = i64(get_i16(data, at + 2 * i)) << 2
			}
			at += 8
		}
		if at > len(data) {
			return false
		}
		dx, dy := x << 16, y << 16
		if flags & (OFFSET_SCALED | OFFSET_UNSCALED) == OFFSET_SCALED {
			dx, dy = m[0] * x + m[2] * y, m[1] * x + m[3] * y
		}
		child := Transform{
			xx = (t.xx * m[0] + t.xy * m[1]) >> 16,
			xy = (t.xx * m[2] + t.xy * m[3]) >> 16,
			yx = (t.yx * m[0] + t.yy * m[1]) >> 16,
			yy = (t.yx * m[2] + t.yy * m[3]) >> 16,
			dx = t.dx + ((t.xx * dx + t.xy * dy) >> 16),
			dy = t.dy + ((t.yx * dx + t.yy * dy) >> 16),
		}
		if max(abs(child.xx), abs(child.xy), abs(child.yx), abs(child.yy)) > SCALE_MOST ||
		   max(abs(child.dx), abs(child.dy)) > SHIFT_MOST {
			return false
		}
		outline(f, part, size, child, depth + 1, scratch) or_return
		if flags & MORE_PARTS == 0 {
			return true
		}
	}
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
		step := i32(get_u8(data, at^))
		value += step if flag & same != 0 else -step
	} else if flag & same == 0 {
		value += get_i16(data, at^)
	}
	at^ += coordinate_bytes(flag, short, same)
	return value
}

point_place :: proc "contextless" (f: ^Font, size: i32, t: Transform, x, y: i32) -> (p: Point, ok: bool) {
	upem := i64(f.units_per_em) << 8
	px := floor_div((t.xx * i64(x) + t.xy * i64(y) + t.dx) * i64(size) + upem / 2, upem)
	py := -floor_div((t.yx * i64(x) + t.yy * i64(y) + t.dy) * i64(size) + upem / 2, upem)
	return {i32(px), i32(py)}, abs(px) <= REACH_MOST && abs(py) <= REACH_MOST
}

// Between two off-curve points in a row lies an on-curve one that the file leaves out.
middle :: proc "contextless" (a, b: Point) -> Point {
	return {(a.x + b.x) >> 1, (a.y + b.y) >> 1}
}

// The points are read as they are needed: flags, x and y each have a place of their own.
outline_simple :: proc "contextless" (f: ^Font, data: []u8, size: i32, t: Transform, scratch: ^Scratch) -> bool {
	contours := int(get_i16(data, 0))
	if contours == 0 {
		return true
	}
	ends := 10
	start_of_flags := ends + 2 * contours + 2
	start_of_flags += int(get_u16(data, start_of_flags - 2)) // the instructions, which we skip
	if start_of_flags > len(data) {
		return false
	}
	points := int(get_u16(data, ends + 2 * contours - 2)) + 1
	scratch.points += points
	if scratch.points > POINTS_MOST {
		return false
	}

	flags := Flags{at = start_of_flags}
	x_bytes, y_bytes := 0, 0
	for _ in 0 ..< points {
		flag := flag_next(data, &flags)
		x_bytes += coordinate_bytes(flag, X_SHORT, X_SAME_OR_POSITIVE)
		y_bytes += coordinate_bytes(flag, Y_SHORT, Y_SAME_OR_POSITIVE)
	}
	x_at := flags.at
	y_at := x_at + x_bytes
	if y_at + y_bytes > len(data) {
		return false
	}

	flags = {at = start_of_flags}
	x, y: i32
	index := 0
	for contour in 0 ..< contours {
		last := int(get_u16(data, ends + 2 * contour))
		if last < index || last >= points {
			return false
		}
		first, at, control, first_off: Point
		started, has_control, has_first_off: bool
		for ; index <= last; index += 1 {
			flag := flag_next(data, &flags)
			x = coordinate_next(data, &x_at, flag, X_SHORT, X_SAME_OR_POSITIVE, x)
			y = coordinate_next(data, &y_at, flag, Y_SHORT, Y_SAME_OR_POSITIVE, y)
			if x < -32768 || x > 32767 || y < -32768 || y > 32767 {
				return false
			}
			p := point_place(f, size, t, x, y) or_return
			on := flag & ON_CURVE != 0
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
			continue
		}
		if has_first_off {
			if has_control {
				next := middle(control, first_off)
				curve_add(scratch, at, control, next) or_return
				at = next
			}
			control, has_control = first_off, true
		}
		curve_add(scratch, at, control if has_control else middle(at, first), first) or_return
	}
	return true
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
	from := a
	for i in 1 ..= n {
		u, v, half := n - i, i, n * n / 2
		to := Point{
			i32(floor_div(u * u * i64(a.x) + 2 * u * v * i64(control.x) + v * v * i64(b.x) + half, n * n)),
			i32(floor_div(u * u * i64(a.y) + 2 * u * v * i64(control.y) + v * v * i64(b.y) + half, n * n)),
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
