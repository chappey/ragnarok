#+vet !unused-procedures
package draw

import "lib:math"

/*
Strokes as polygons: a strip along the lines, and a piece for each corner, cap and sharp bend. All of them turn the same
way and are filled by the nonzero rule, so it does not matter where they overlap. The pen moves in the coordinates of the
path, so that a map which stretches or slants does that to the line as well. Services 18.7
*/
// [doc:services/18#18]

Cap :: enum u8 { // by the numbers of [spec:iso-32000#8.4.3.3], [spec:iso-32000#table-54]
	Butt,
	Round,
	Square,
}

Join :: enum u8 { // [spec:iso-32000#8.4.3.4], [spec:iso-32000#table-55]
	Miter,
	Round,
	Bevel,
}

Stroke :: struct {
	width: f64, // in the coordinates of the path
	least: f64, // in pixels: no line is thinner. If this and the width are 0, it is one pixel
	cap:   Cap,
	join:  Join,
	miter: f64, // how far the tip of a corner may reach, in widths, before it is cut off; 0: 10
	dash:  []f64, // lengths of lines and gaps in turn. None, or all 0: one line
	phase: f64, // where in there a subpath begins
}

@(private)
DASHES_MOST :: 1 << 19 // our choice: for one path. The rest is drawn without gaps

@(private)
Pen :: struct {
	r:            ^Raster,
	m:            Mat2D,
	stroke:       ^Stroke,
	half:         f64, // of the width
	miter:        f64,
	turn:         [2]f64, // the cosine and sine of one step around a circle
	smooth:       f64, // the least cosine of a bend that needs no piece of its own on a curve
	at, start:    [2]f64,
	is_drawn:     bool, // it has moved since pen_begin
	hint:         [2]f64, // where the path goes there, or 0 if it has not gone anywhere yet
	room:         int, // edges that must be free before a line, a corner or both caps
	way, first:   [2]f64, // where it goes and went at the start, of length 1
	length:       f64, // of the last line
	inner:        bool, // `at` is on a curve
	left, right:  [2]f64, // where the sides of the strip have come to
	// For dashes
	dash_sum:     f64,
	dash_index:   int,
	dash_left:    f64,
	dash_count:   int,
	low, high:    [2]f64, // pixels: a dash that is outside of this cannot be seen
}

// Shows a stroke, of what is in the target of the raster.
@(private)
stroke_show :: proc "contextless" (r: ^Raster, p: ^Path, m: Mat2D, s: ^Stroke) {
	m := m
	m.e -= f64(r.target.rect.x)
	m.f -= f64(r.target.rect.y)
	size := mat2d_size(m)
	pen := Pen{r = r, m = m, stroke = s, half = abs(s.width) / 2, miter = s.miter if s.miter >= 1 else 10}
	least := s.least if s.least > 0 else 1 if s.width == 0 else 0
	if !(pen.half * size * 2 >= least) {
		pen.half = least / 2 / size
	}
	if !math.is_finite(pen.half) || pen.half <= 0 {
		return
	}
	pixels := clamp(pen.half * size, STRAY, 1e6)
	step := 2 * math.acos(1 - STRAY / max(pixels, 4 * STRAY)) // so far a line may span on a circle
	steps := min(math.ceil(math.PI / step), f64(len(r.edges) / 16)) // of half a circle
	pen.turn.y, pen.turn.x = math.sincos(math.PI / steps)
	pen.room = 4 * int(steps) + 48
	pen.smooth = max(pen.turn.x, 0.5)
	reach := pixels * 1.5 * (pen.miter if s.join == .Miter else 1) + 2
	stretch := max(math.sqrt(m.a * m.a + m.b * m.b), math.sqrt(m.c * m.c + m.d * m.d)) / size // more one way than the other
	reach *= stretch if stretch > 1 else 1
	pen.low, pen.high = {-reach, -reach}, {f64(r.target.rect.w) + reach, f64(r.target.rect.h) + reach}
	for length in s.dash {
		if !(length >= 0) || !math.is_finite(length) {
			pen.dash_sum = 0
			break
		}
		pen.dash_sum += length
	}
	if len(s.dash) % 2 == 1 {
		pen.dash_sum *= 2 // the second time, lines and gaps change places
	}
	if pen.dash_sum * size < 0.125 || !math.is_finite(pen.dash_sum) || !math.is_finite(s.phase) {
		pen.dash_sum = 0 // too fine to be seen, or no dashes
	}

	// The sides and ends of a wide line stray further than its middle does.
	fine := clamp(pixels / 4, 1, 16)
	flat := Flat{path = p, to = MAT2D_ONE, size = {m.a * fine, m.b * fine, m.c * fine, m.d * fine, 0, 0}, low = -INFINITE, high = INFINITE}
	for flat.op < p.op_count && r.work <= WORK_ALL {
		stroke_subpath(&pen, &flat)
	}
	raster_show(r)
}

@(private)
INFINITE :: [2]f64{1e300, 1e300}

// From a Move to the one after it. The path sees to it that each Close is followed by a Move.
@(private)
stroke_subpath :: proc "contextless" (pen: ^Pen, flat: ^Flat) {
	pen.hint = {}
	start := flat^
	closed := false
	end := flat.op + 1
	for ; end < flat.path.op_count && flat.path.ops[end] != .Move; end += 1 {
		closed ||= flat.path.ops[end] == .Close
	}
	if end == flat.op + 1 { // a point alone is nothing
		flat_next(flat)
		pen.r.work += WORK_STROKE
		return
	}
	if pen.dash_sum > 0 && pen.dash_count < DASHES_MOST {
		if dashes_draw(pen, flat, end, closed) {
			return
		}
		pieces := flat.pieces
		flat^ = start
		flat.pieces = pieces
	}
	_, p, _ := flat_next(flat)
	pen_begin(pen, p)
	for (flat.op < end || flat.left > 0) && pen.r.work <= WORK_ALL {
		kind, to, inner := flat_next(flat)
		pen.r.work += WORK_STROKE
		if kind == .Line {
			pen_line(pen, to, inner)
		}
	}
	if closed {
		pen_line(pen, p, false)
	}
	pen_end(pen, closed)
}

// -- Dashes. [spec:iso-32000#8.4.3.6] --

// Sets the pattern to its start for a subpath, and says if that is in a line and not in a gap.
@(private)
dash_reset :: proc "contextless" (pen: ^Pen) -> (on: bool) {
	pen.dash_index = 0
	pen.dash_left = pen.stroke.dash[0]
	return dash_skip(pen, true, pen.stroke.phase)
}

// Goes on in the pattern without drawing.
@(private)
dash_skip :: proc "contextless" (pen: ^Pen, on: bool, length: f64) -> bool {
	on := on
	left := length - math.floor(length / pen.dash_sum) * pen.dash_sum
	for _ in 0 ..= 2 * len(pen.stroke.dash) {
		if left < pen.dash_left || left == 0 { // that may be a dash of no length: a dot
			break
		}
		left -= pen.dash_left
		on = dash_next(pen, on)
	}
	pen.dash_left = max(pen.dash_left - left, 0)
	return on
}

@(private)
dash_next :: proc "contextless" (pen: ^Pen, on: bool) -> bool {
	pen.dash_index = (pen.dash_index + 1) % len(pen.stroke.dash)
	pen.dash_left = pen.stroke.dash[pen.dash_index]
	return !on
}

/*
Draws one subpath with dashes. If it is closed and begins in a line, that one waits: the end may lead into it, and then
there is a corner and not two caps. False if there never was a gap, and nothing was drawn.
*/
@(private)
dashes_draw :: proc "contextless" (pen: ^Pen, flat: ^Flat, end: int, closed: bool) -> bool {
	start := flat^
	_, first, _ := flat_next(flat)
	after := flat^
	on := dash_reset(pen)
	waits := on && closed
	last_round := false
	past := flat^ // where it stood before the last round
	defer if last_round {
		pieces := flat.pieces
		flat^ = past
		flat.pieces = pieces
	}
	if on && !waits {
		pen_begin(pen, first)
	}
	at := first
	for {
		if pen.r.work > WORK_ALL {
			return true
		}
		to := first
		inner := false
		at_end := flat.op >= end && flat.left == 0
		if at_end {
			if !closed {
				break
			}
		} else {
			kind: Flat_Kind
			kind, to, inner = flat_next(flat)
			pen.r.work += 2 * WORK_STROKE
			if kind != .Line {
				continue
			}
		}
		d := to - at
		length := math.sqrt(d.x * d.x + d.y * d.y)
		if !math.is_finite(length) {
			length = 0
		}
		if length > 0 {
			pen.hint = d / length
		}
		from, until := line_seen(pen, at, to)
		done := f64(0) // of the length
		if from * length > pen.dash_sum && !waits {
			// None of these can be seen.
			if on {
				pen_end(pen, false)
			}
			if last_round {
				return true
			}
			on = dash_skip(pen, on, from * length)
			done = from * length
			if on {
				pen_begin(pen, at + d * from)
			}
		}
		for {
			if done > until * length && length - done > pen.dash_sum && !waits {
				if on {
					pen_end(pen, false)
				}
				if last_round {
					return true
				}
				on = dash_skip(pen, on, length - done)
				if on {
					pen_begin(pen, to)
				}
				break
			}
			if length - done < pen.dash_left {
				pen.dash_left -= length - done
				if on && !waits {
					pen_line(pen, to, inner)
				}
				break
			}
			done += pen.dash_left
			p := at + d * (done / length if length > 0 else 1)
			if on && !waits {
				pen_line(pen, p, false)
				pen_end(pen, false)
			}
			if last_round {
				return true // the line that had waited is done
			}
			waits = false
			on = dash_next(pen, on)
			if on {
				pen_begin(pen, p)
			}
			pen.dash_count += 1
			pen.r.work += WORK_STROKE
			if pen.dash_count > DASHES_MOST || pen.r.work > WORK_ALL {
				pen.dash_left = 1e300
			}
		}
		at = to
		if at_end {
			if last_round {
				break // not reached: the first gap is before this
			}
			if waits {
				flat^ = start
				return false
			}
			// Around once more, up to the first gap
			if !on {
				pen_begin(pen, first)
			}
			if !dash_reset(pen) {
				break
			}
			on, last_round = true, true
			past = flat^
			pieces := flat.pieces
			flat^ = after
			flat.pieces = pieces
		}
	}
	if on {
		pen_end(pen, false)
	}
	return true
}

// The part of a line that can be seen: from 0 at a to 1 at b. (1, 1) if there is none.
@(private)
line_seen :: proc "contextless" (pen: ^Pen, a, b: [2]f64) -> (from, until: f64) {
	from, until = 0, 1
	p, q := mat2d_point(pen.m, a), mat2d_point(pen.m, b)
	for i in 0 ..< 2 {
		d := q[i] - p[i]
		if d == 0 {
			if p[i] < pen.low[i] || p[i] > pen.high[i] {
				return 1, 1
			}
			continue
		}
		t0, t1 := (pen.low[i] - p[i]) / d, (pen.high[i] - p[i]) / d
		from, until = max(from, min(t0, t1)), min(until, max(t0, t1))
	}
	if !(from < until) {
		return 1, 1
	}
	return
}

// -- The pen --

@(private)
pen_begin :: proc "contextless" (pen: ^Pen, p: [2]f64) {
	pen.at, pen.start, pen.is_drawn = p, p, false
}

// The edge of a polygon, in the coordinates of the path.
@(private)
side_add :: proc "contextless" (pen: ^Pen, a, b: [2]f64) {
	p, q := mat2d_point(pen.m, a), mat2d_point(pen.m, b)
	pen.r.work += 1
	if !point_check(&p) || !point_check(&q) {
		return
	}
	edge_add(pen.r, p, q)
}

// Each polygon is a whole by itself, so between two of them all that there is can be shown to make room.
@(private)
room_make :: proc "contextless" (pen: ^Pen) {
	if len(pen.r.edges) - pen.r.edge_count >= pen.room {
		return
	}
	if pen.is_drawn {
		strip_end(pen)
	}
	raster_show(pen.r)
	if pen.is_drawn {
		strip_begin(pen, pen.at, pen.way)
	}
}

@(private)
across :: proc "contextless" (pen: ^Pen, way: [2]f64) -> [2]f64 {
	return {-way.y * pen.half, way.x * pen.half}
}

@(private)
dot :: proc "contextless" (a, b: [2]f64) -> f64 {
	return a.x * b.x + a.y * b.y
}

@(private)
pen_line :: proc "contextless" (pen: ^Pen, to: [2]f64, inner: bool) {
	d := to - pen.at
	length := math.sqrt(dot(d, d))
	if !(length > 0) || !math.is_finite(length) {
		return
	}
	way := d / length
	n := across(pen, way)
	at := pen.at
	room_make(pen)
	if !pen.is_drawn {
		pen.is_drawn, pen.first = true, way
		strip_begin(pen, at, way)
	} else {
		bend := dot(pen.way, way)
		before := across(pen, pen.way)
		tip := (before + n) / (1 + bend)
		// The inner side must not go back behind the ends of the two lines.
		reach := pen.half * pen.half * (1 - bend) / (1 + bend)
		short := min(pen.length, length) / 2
		if bend >= (pen.smooth if pen.inner || pen.stroke.join == .Round else 0.5 if pen.stroke.join == .Miter && pen.miter > 1.2 else 1) && reach <= short * short {
			side_add(pen, pen.left, at + tip)
			side_add(pen, at - tip, pen.right)
			pen.left, pen.right = at + tip, at - tip
		} else {
			strip_end(pen)
			corner_add(pen, at, pen.way, way, .Round if pen.inner else pen.stroke.join)
			strip_begin(pen, at, way)
		}
	}
	pen.at, pen.way, pen.length, pen.inner = to, way, length, inner
}

@(private)
strip_begin :: proc "contextless" (pen: ^Pen, p, way: [2]f64) {
	n := across(pen, way)
	pen.left, pen.right = p + n, p - n
	side_add(pen, pen.right, pen.left)
}

// Takes both sides of the strip to where the pen is.
@(private)
strip_end :: proc "contextless" (pen: ^Pen) {
	n := across(pen, pen.way)
	side_add(pen, pen.left, pen.at + n)
	side_add(pen, pen.at + n, pen.at - n)
	side_add(pen, pen.at - n, pen.right)
}

@(private)
pen_end :: proc "contextless" (pen: ^Pen, closed: bool) {
	room_make(pen)
	if !pen.is_drawn { // a dash without a length has its caps, but a whole subpath only round ones. 8.5.3.2
		if pen.hint == {} {
			if pen.stroke.cap != .Round {
				return
			}
			pen.hint = {1, 0}
		}
		cap_add(pen, pen.at, pen.hint)
		cap_add(pen, pen.at, -pen.hint)
		return
	}
	strip_end(pen)
	if closed {
		corner_add(pen, pen.start, pen.way, pen.first, pen.stroke.join)
		return
	}
	cap_add(pen, pen.at, pen.way)
	cap_add(pen, pen.start, -pen.first)
}

// What stands out behind the end of a line that goes `way`.
@(private)
cap_add :: proc "contextless" (pen: ^Pen, p, way: [2]f64) {
	n, out := across(pen, way), way * pen.half
	switch pen.stroke.cap {
	case .Butt:
		return
	case .Square:
		side_add(pen, p + n, p + n + out)
		side_add(pen, p + n + out, p - n + out)
		side_add(pen, p - n + out, p - n)
	case .Round:
		arc_add(pen, p, n, out)
		arc_add(pen, p, out, -n)
	}
	side_add(pen, p - n, p + n)
}

// The piece that is missing on the outside where two lines meet.
@(private)
corner_add :: proc "contextless" (pen: ^Pen, p, way, next: [2]f64, join: Join) {
	a, b := across(pen, way), across(pen, next)
	if way.x * next.y - way.y * next.x > 0 { // to the left: the gap is on the right, and the other way around
		a, b = -b, -a
	}
	side_add(pen, p, p + a)
	bend := dot(way, next)
	// The tip is 1 / cos of half the bend away, in halves of the width. 8.4.3.5
	if join == .Miter && bend > -0.9999 && 2 <= pen.miter * pen.miter * (1 + bend) {
		tip := (a + b) / (1 + bend)
		side_add(pen, p + a, p + tip)
		side_add(pen, p + tip, p + b)
	} else if join == .Round {
		if bend < 0 {
			out := (way - next) * (pen.half / math.sqrt(2 - 2 * bend))
			arc_add(pen, p, a, out)
			arc_add(pen, p, out, b)
		} else {
			arc_add(pen, p, a, b)
		}
	} else {
		side_add(pen, p + a, p + b)
	}
	side_add(pen, p + b, p)
}

// A part of a circle around p, from a to b clockwise if y goes up, and no more than a quarter.
@(private)
arc_add :: proc "contextless" (pen: ^Pen, p, a, b: [2]f64) {
	at := a
	enough := dot(a, a) * pen.turn.x
	for _ in 0 ..< 4096 {
		if dot(at, b) >= enough { // the rest is no more than one step
			break
		}
		next := [2]f64{at.x * pen.turn.x + at.y * pen.turn.y, at.y * pen.turn.x - at.x * pen.turn.y}
		side_add(pen, p + at, p + next)
		at = next
	}
	side_add(pen, p + at, p + b)
}