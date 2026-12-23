#+vet !unused-procedures
package draw

import "lib:math"

/*
Paths of lines and Bezier curves, in the coordinates of whoever makes them, and the affine maps that take
those to pixels. Filled by raster.odin and stroked by stroke.odin. Services 18.5
*/

// As a matrix of PDF: x' = a x + c y + e, y' = b x + d y + f
Mat2D :: struct {
	a, b, c, d, e, f: f64,
}

MAT2D_ONE :: Mat2D{1, 0, 0, 1, 0, 0}

mat2d_translate :: proc "contextless" (x, y: f64) -> Mat2D {
	return {1, 0, 0, 1, x, y}
}

mat2d_scale :: proc "contextless" (x, y: f64) -> Mat2D {
	return {x, 0, 0, y, 0, 0}
}

// Turns x towards y.
mat2d_rotate :: proc "contextless" (radians: f64) -> Mat2D {
	s, c := math.sincos(radians)
	return {c, s, -s, c, 0, 0}
}

mat2d_concat :: proc "contextless" (first, then: Mat2D) -> Mat2D {
	return {
		first.a * then.a + first.b * then.c, first.a * then.b + first.b * then.d,
		first.c * then.a + first.d * then.c, first.c * then.b + first.d * then.d,
		first.e * then.a + first.f * then.c + then.e, first.e * then.b + first.f * then.d + then.f,
	}
}

mat2d_point :: proc "contextless" (m: Mat2D, p: [2]f64) -> [2]f64 {
	return {m.a * p.x + m.c * p.y + m.e, m.b * p.x + m.d * p.y + m.f}
}

// The same without the shift: for a distance.
mat2d_vector :: proc "contextless" (m: Mat2D, p: [2]f64) -> [2]f64 {
	return {m.a * p.x + m.c * p.y, m.b * p.x + m.d * p.y}
}

// False if it takes all to one line or point.
mat2d_invert :: proc "contextless" (m: Mat2D) -> (inverse: Mat2D, ok: bool) {
	area := m.a * m.d - m.b * m.c
	one := 1 / area
	if area == 0 || !is_finite(one) {
		return MAT2D_ONE, false
	}
	return {m.d * one, -m.b * one, -m.c * one, m.a * one, (m.c * m.f - m.d * m.e) * one, (m.b * m.e - m.a * m.f) * one}, true
}

// How much longer things get, if that differs by direction the mean of it.
mat2d_size :: proc "contextless" (m: Mat2D) -> f64 {
	return math.sqrt(abs(m.a * m.d - m.b * m.c))
}

@(private)
is_finite :: proc "contextless" (x: f64) -> bool {
	return x - x == 0
}

Path_Error :: enum u8 {
	None,
	Too_Long, // for the memory of the path
	Too_Complex, // for the memory of the raster: nothing was drawn
	No_Room, // for the mask of a clip, or in the raster for a picture of that size
}

path_error_text :: proc "contextless" (error: Path_Error) -> string {
	switch error {
	case .None:        return ""
	case .Too_Long:    return "a path has too many points"
	case .Too_Complex: return "a path has too many edges"
	case .No_Room:     return "the picture is too large"
	}
	return ""
}

Path_Op :: enum u8 {
	Move, // each takes this many points: 1
	Line, // 1
	Quad, // 2
	Cubic, // 3
	Close, // 0
}

Path :: struct {
	ops:         []Path_Op,
	points:      [][2]f64,
	op_count:    int,
	point_count: int,
	start, at:   [2]f64, // of the subpath, and where the next piece begins
	is_open:     bool, // there is a subpath to go on with
	error:       Path_Error, // Too_Long, and it stays until path_clear
}

path_open :: proc "contextless" (ops: []Path_Op, points: [][2]f64) -> Path {
	return {ops = ops, points = points}
}

path_clear :: proc "contextless" (p: ^Path) {
	p^ = {ops = p.ops, points = p.points}
}

@(private)
path_put :: proc "contextless" (p: ^Path, op: Path_Op, points: ..[2]f64) {
	for v in points {
		if !is_finite(v.x) || !is_finite(v.y) {
			return // as if it had not been said
		}
	}
	if op != .Move && !p.is_open {
		if op == .Close {
			return
		}
		path_put(p, .Move, p.at)
	}
	if op == .Move && p.op_count > 0 && p.ops[p.op_count - 1] == .Move { // only the last of several counts
		p.op_count -= 1
		p.point_count -= 1
	}
	if p.op_count == len(p.ops) || p.point_count + len(points) > len(p.points) {
		p.error = .Too_Long
		return
	}
	p.ops[p.op_count] = op
	p.op_count += 1
	p.point_count += copy(p.points[p.point_count:], points)
	#partial switch op {
	case .Move:  p.start, p.at = points[0], points[0]
	case .Close: p.at = p.start
	case:        p.at = points[len(points) - 1]
	}
	p.is_open = op != .Close
}

move_to :: proc "contextless" (p: ^Path, x, y: f64) {
	path_put(p, .Move, {x, y})
}

line_to :: proc "contextless" (p: ^Path, x, y: f64) {
	path_put(p, .Line, {x, y})
}

quad_to :: proc "contextless" (p: ^Path, x1, y1, x, y: f64) {
	path_put(p, .Quad, {x1, y1}, {x, y})
}

cubic_to :: proc "contextless" (p: ^Path, x1, y1, x2, y2, x, y: f64) {
	path_put(p, .Cubic, {x1, y1}, {x2, y2}, {x, y})
}

path_close :: proc "contextless" (p: ^Path) {
	path_put(p, .Close)
}

path_rect :: proc "contextless" (p: ^Path, x, y, w, h: f64) {
	move_to(p, x, y)
	line_to(p, x + w, y)
	line_to(p, x + w, y + h)
	line_to(p, x, y + h)
	path_close(p)
}

// Adds all of another path, moved by `m`.
path_append :: proc "contextless" (p: ^Path, from: ^Path, m: Mat2D) {
	at := 0
	for op in from.ops[:from.op_count] {
		count := points_of(op)
		moved: [3][2]f64
		for v, i in from.points[at:][:count] {
			moved[i] = mat2d_point(m, v)
		}
		path_put(p, op, ..moved[:count])
		at += count
	}
}

@(private)
points_of :: proc "contextless" (op: Path_Op) -> int {
	switch op {
	case .Move, .Line: return 1
	case .Quad:        return 2
	case .Cubic:       return 3
	case .Close:       return 0
	}
	return 0
}

// The whole pixels that hold it, or a little more where a curve does not reach its control points. False if
// it has no points.
path_bounds :: proc "contextless" (p: ^Path, m: Mat2D) -> (r: Rect, ok: bool) {
	FAR :: 1 << 30
	low, high := [2]f64{FAR, FAR}, [2]f64{-FAR, -FAR}
	for v in p.points[:p.point_count] {
		q := mat2d_point(m, v)
		low = {min(low.x, q.x), min(low.y, q.y)}
		high = {max(high.x, q.x), max(high.y, q.y)}
	}
	if !(low.x <= high.x && low.y <= high.y) {
		return
	}
	x, y := int(math.floor(max(low.x, -FAR))), int(math.floor(max(low.y, -FAR)))
	return {x, y, int(math.ceil(min(high.x, FAR))) - x, int(math.ceil(min(high.y, FAR))) - y}, true
}

// If all of it is one rectangle along the axes: that, to the nearest whole pixels.
@(private)
path_is_rect :: proc "contextless" (p: ^Path, m: Mat2D) -> (r: Rect, ok: bool) {
	count := p.point_count
	if count != 4 && count != 5 || p.op_count > 6 || p.points[0] != p.points[count - 1] && count == 5 {
		return
	}
	for op, i in p.ops[:p.op_count] {
		if op != (.Move if i == 0 else .Close if i == count else .Line) {
			return
		}
	}
	corners: [4][2]f64
	for &corner, i in corners {
		corner = mat2d_point(m, p.points[i])
	}
	a, b, c, d := corners[0], corners[1], corners[2], corners[3]
	NEAR :: 1.0 / 512
	level := abs(a.y - b.y) < NEAR && abs(b.x - c.x) < NEAR && abs(c.y - d.y) < NEAR && abs(d.x - a.x) < NEAR
	upright := abs(a.x - b.x) < NEAR && abs(b.y - c.y) < NEAR && abs(c.x - d.x) < NEAR && abs(d.y - a.y) < NEAR
	if !level && !upright {
		return
	}
	FAR :: 1 << 30
	x0, x1 := clamp(min(a.x, c.x), -FAR, FAR), clamp(max(a.x, c.x), -FAR, FAR)
	y0, y1 := clamp(min(a.y, c.y), -FAR, FAR), clamp(max(a.y, c.y), -FAR, FAR)
	r.x, r.w = side_round(x0, x1)
	r.y, r.h = side_round(y0, y1)
	return r, true
}

// To whole pixels, and at least one if there is anything.
@(private)
side_round :: proc "contextless" (low, high: f64) -> (at, size: int) {
	if high <= low {
		return int(math.floor(low)), 0
	}
	from, until := int(math.floor(low + 0.5)), int(math.floor(high + 0.5))
	if until == from {
		return int(math.floor(low)), 1
	}
	return from, until - from
}

// -- Curves as lines --

@(private)
STRAY :: 0.05 // our choice: how far, in pixels, a line may be from its curve
@(private)
PIECES_MOST :: 1024 // our choice: lines for one curve
@(private)
PIECES_ALL :: 4 << 20 // our choice: after so many for one path, each further curve is one line

@(private)
Flat_Kind :: enum u8 {
	End,
	Move,
	Line,
	Close,
}

// Goes through a path as lines.
@(private)
Flat :: struct {
	path:            ^Path,
	to:              Mat2D, // for each point, before anything else
	size:            Mat2D, // from there to pixels
	low, high:       [2]f64, // a curve that is all on one side of this may be one line. After `to`
	op, point:       int,
	at:              [2]f64,
	left:            int, // points of a curve still to come
	next, d1, d2, d3: [2]f64, // of the curve, by forward differences
	end:             [2]f64,
	pieces:          int,
}

// `inner`: the point is on a curve, not at an end of it.
@(private)
flat_next :: proc "contextless" (f: ^Flat) -> (kind: Flat_Kind, p: [2]f64, inner: bool) {
	if f.left > 0 {
		return curve_next(f)
	}
	if f.op == f.path.op_count {
		return
	}
	op := f.path.ops[f.op]
	f.op += 1
	points: [3][2]f64
	count := points_of(op)
	for v, i in f.path.points[f.point:][:count] {
		points[i] = mat2d_point(f.to, v)
	}
	f.point += count
	switch op {
	case .Move:
		f.at = points[0]
		return .Move, f.at, false
	case .Line:
		f.at = points[0]
		return .Line, f.at, false
	case .Close:
		return .Close, f.at, false
	case .Quad: // the cubic that is the same curve
		a, pull, b := f.at, points[0], points[1]
		curve_begin(f, a + (pull - a) * (2.0 / 3), b + (pull - b) * (2.0 / 3), b)
	case .Cubic:
		curve_begin(f, points[0], points[1], points[2])
	}
	return curve_next(f)
}

/*
A cubic in n equal steps of t strays at most d n^-2 / 8 from its lines, where d is the largest second derivative:
6 times the larger second difference of its points.
*/
@(private)
curve_begin :: proc "contextless" (f: ^Flat, b, c, d: [2]f64) {
	a := f.at
	f.end, f.left = d, 1
	if max(a.x, b.x, c.x, d.x) <= f.low.x || max(a.y, b.y, c.y, d.y) <= f.low.y ||
	   min(a.x, b.x, c.x, d.x) >= f.high.x || min(a.y, b.y, c.y, d.y) >= f.high.y {
		return
	}
	u, v := mat2d_vector(f.size, a - 2 * b + c), mat2d_vector(f.size, b - 2 * c + d)
	bend := math.sqrt(max(u.x * u.x + u.y * u.y, v.x * v.x + v.y * v.y)) * (0.75 / STRAY)
	if !(bend > 1) || f.pieces > PIECES_ALL {
		return
	}
	n := int(math.ceil(math.sqrt(min(bend, PIECES_MOST * PIECES_MOST))))
	f.left = n
	f.pieces += n
	h := 1 / f64(n)
	c3 := (d - a + 3 * (b - c)) * (h * h * h)
	c2 := 3 * (a - 2 * b + c) * (h * h)
	c1 := 3 * (b - a) * h
	f.next, f.d1, f.d2, f.d3 = a, c1 + c2 + c3, 2 * c2 + 6 * c3, 6 * c3
}

@(private)
curve_next :: proc "contextless" (f: ^Flat) -> (kind: Flat_Kind, p: [2]f64, inner: bool) {
	f.left -= 1
	if f.left == 0 {
		f.at = f.end
		return .Line, f.at, false
	}
	f.next += f.d1
	f.d1 += f.d2
	f.d2 += f.d3
	return .Line, f.next, true
}