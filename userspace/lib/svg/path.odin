package svg

import "lib:draw"
import "lib:math"

// Outlines: https://www.w3.org/TR/SVG2/paths.html and https://www.w3.org/TR/SVG2/shapes.html

@(private)
flag_next :: proc "contextless" (r: ^Reader) -> (flag, ok: bool) {
	gap_skip(r)
	if r.at < len(r.text) && (r.text[r.at] == '0' || r.text[r.at] == '1') {
		r.at += 1
		return r.text[r.at - 1] == '1', true
	}
	return
}

// Adds what the attribute `d` of a path has, up to the first mistake:
// https://www.w3.org/TR/SVG2/paths.html#PathDataErrorHandling
path_read :: proc "contextless" (p: ^draw.Path, text: string) {
	r := Reader{text = text}
	at, start, pull: [2]f64 // pull: the last point that a curve was drawn to but did not go to
	last := u8(0)
	for p.error == .None {
		gap_skip(&r)
		if r.at == len(text) {
			return
		}
		command := text[r.at]
		if (command >= 'a' && command <= 'z') || (command >= 'A' && command <= 'Z') {
			r.at += 1
		} else { // the same again
			switch last {
			case 0, 'z', 'Z': return
			case 'm': command = 'l'
			case 'M': command = 'L'
			case:     command = last
			}
		}
		if last == 0 && command != 'm' && command != 'M' {
			return
		}
		kind := command | 0x20
		from := at if command == kind else {}
		if (last == 'z' || last == 'Z') && kind != 'm' && kind != 'z' {
			draw.move_to(p, start.x, start.y)
		}
		n: [6]f64
		count := 0
		switch kind {
		case 'm', 'l', 't': count = 2
		case 'h', 'v':      count = 1
		case 's', 'q':      count = 4
		case 'c':           count = 6
		case 'a', 'z':
		case: return
		}
		for &one in n[:count] {
			ok: bool
			if one, ok = number_next(&r); !ok {
				return
			}
		}
		a, b, c := from + {n[0], n[1]}, from + {n[2], n[3]}, from + {n[4], n[5]}
		before := last | 0x20
		switch kind {
		case 'm':
			draw.move_to(p, a.x, a.y)
			at, start = a, a
		case 'l':
			draw.line_to(p, a.x, a.y)
			at = a
		case 'h':
			at.x = from.x + n[0]
			draw.line_to(p, at.x, at.y)
		case 'v':
			at.y = from.y + n[0]
			draw.line_to(p, at.x, at.y)
		case 'c':
			draw.cubic_to(p, a.x, a.y, b.x, b.y, c.x, c.y)
			at, pull = c, b
		case 's': // https://www.w3.org/TR/SVG2/paths.html#ReflectedControlPoints
			first := 2 * at - pull if before == 'c' || before == 's' else at
			draw.cubic_to(p, first.x, first.y, a.x, a.y, b.x, b.y)
			at, pull = b, a
		case 'q':
			quad_add(p, at, a, b)
			at, pull = b, a
		case 't':
			pull = 2 * at - pull if before == 'q' || before == 't' else at
			quad_add(p, at, pull, a)
			at = a
		case 'a':
			rx, ry, turn: f64
			large, sweep, ok: bool
			if rx, ok = number_next(&r); !ok { return }
			if ry, ok = number_next(&r); !ok { return }
			if turn, ok = number_next(&r); !ok { return }
			if large, ok = flag_next(&r); !ok { return }
			if sweep, ok = flag_next(&r); !ok { return }
			end: [2]f64
			if end.x, ok = number_next(&r); !ok { return }
			if end.y, ok = number_next(&r); !ok { return }
			end += from
			arc_add(p, at, end, abs(rx), abs(ry), turn, large, sweep)
			at = end
		case 'z':
			draw.path_close(p)
			at = start
		}
		at.x, at.y = clamp(at.x, -FAR, FAR), clamp(at.y, -FAR, FAR) // relative ones add up
		last = command
	}
}

@(private = "file")
quad_add :: proc "contextless" (p: ^draw.Path, from, pull, to: [2]f64) {
	a, b := from + (pull - from) * 2 / 3, to + (pull - to) * 2 / 3
	draw.cubic_to(p, a.x, a.y, b.x, b.y, to.x, to.y)
}

/*
An arc as curves of a quarter turn at most. The numbers of the equations are those of
https://www.w3.org/TR/SVG2/implnote.html#ArcConversionEndpointToCenter and #ArcCorrectionOutOfRangeRadii
*/
@(private = "file")
arc_add :: proc "contextless" (p: ^draw.Path, from, to: [2]f64, rx, ry, turn: f64, large, sweep: bool) {
	if from == to {
		return
	}
	if rx == 0 || ry == 0 {
		draw.line_to(p, to.x, to.y)
		return
	}
	s, c := math.sincos(math.radians(turn))
	half := (from - to) / 2
	q := [2]f64{c * half.x + s * half.y, c * half.y - s * half.x} // 5.1
	size := [2]f64{rx, ry}
	part := q / size
	need := part.x * part.x + part.y * part.y // 6.2
	center: [2]f64
	if need > 1 {
		size *= math.sqrt(need) // 6.3
	} else if need > 0 {
		factor := math.sqrt((1 - need) / need) // 5.2, divided by rx ry
		factor = -factor if large == sweep else factor
		center = {factor * size.x * part.y, -factor * size.y * part.x}
	}
	first, last := (q - center) / size, (-q - center) / size
	middle := [2]f64{c * center.x - s * center.y, s * center.x + c * center.y} + (from + to) / 2 // 5.3
	angle := math.atan2(first.y, first.x) // 5.5
	delta := math.atan2(last.y, last.x) - angle // 5.6
	if sweep && delta < 0 {
		delta += math.TAU
	} else if !sweep && delta > 0 {
		delta -= math.TAU
	}
	m := draw.Mat2D{c * size.x, s * size.x, -s * size.y, c * size.y, middle.x, middle.y}
	pieces := clamp(int(math.ceil(abs(delta) / (math.TAU / 4) - 1e-9)), 1, 4)
	step := delta / f64(pieces)
	pull := 4.0 / 3 * math.tan(step / 4) // so that the middle of each is on the ellipse
	a := first
	for i in 1 ..= pieces {
		sine, cosine := math.sincos(angle + step * f64(i))
		b := [2]f64{cosine, sine}
		end := draw.mat2d_point(m, b) if i < pieces else to
		one := draw.mat2d_point(m, {a.x - pull * a.y, a.y + pull * a.x})
		two := draw.mat2d_point(m, {b.x + pull * b.y, b.y - pull * b.x})
		draw.cubic_to(p, one.x, one.y, two.x, two.y, end.x, end.y)
		a = b
	}
}

@(private = "file")
QUARTER :: 0.5522847498 // how far to pull for a quarter of a circle: 4/3 (sqrt(2) - 1)

// From the right on, where dashes begin. https://www.w3.org/TR/SVG2/shapes.html#EllipseElement
@(private)
ellipse_add :: proc "contextless" (p: ^draw.Path, x, y, rx, ry: f64) {
	if rx <= 0 || ry <= 0 {
		return
	}
	cx, cy := rx * QUARTER, ry * QUARTER
	draw.move_to(p, x + rx, y)
	draw.cubic_to(p, x + rx, y + cy, x + cx, y + ry, x, y + ry)
	draw.cubic_to(p, x - cx, y + ry, x - rx, y + cy, x - rx, y)
	draw.cubic_to(p, x - rx, y - cy, x - cx, y - ry, x, y - ry)
	draw.cubic_to(p, x + cx, y - ry, x + rx, y - cy, x + rx, y)
	draw.path_close(p)
}

// https://www.w3.org/TR/SVG2/shapes.html#RectElement
@(private)
rect_add :: proc "contextless" (r: ^Render, p: ^draw.Path, attributes: string) {
	x, y := length_of(r, attributes, "x", .Across), length_of(r, attributes, "y", .Down)
	width, height := length_of(r, attributes, "width", .Across), length_of(r, attributes, "height", .Down)
	if width <= 0 || height <= 0 {
		return
	}
	rx, has_x := length_auto(r, attributes, "rx", .Across)
	ry, has_y := length_auto(r, attributes, "ry", .Down)
	rx, ry = rx if has_x else ry if has_y else 0, ry if has_y else rx if has_x else 0
	rx, ry = min(rx, width / 2), min(ry, height / 2)
	if rx <= 0 || ry <= 0 {
		draw.path_rect(p, x, y, width, height)
		return
	}
	corners_add(p, x, y, width, height, rx, ry)
}

@(private = "file")
corners_add :: proc "contextless" (p: ^draw.Path, x, y, w, h, rx, ry: f64) {
	cx, cy := rx * (1 - QUARTER), ry * (1 - QUARTER)
	r, b := x + w, y + h
	draw.move_to(p, x + rx, y)
	draw.line_to(p, r - rx, y)
	draw.cubic_to(p, r - cx, y, r, y + cy, r, y + ry)
	draw.line_to(p, r, b - ry)
	draw.cubic_to(p, r, b - cy, r - cx, b, r - rx, b)
	draw.line_to(p, x + rx, b)
	draw.cubic_to(p, x + cx, b, x, b - cy, x, b - ry)
	draw.line_to(p, x, y + ry)
	draw.cubic_to(p, x, y + cy, x + cx, y, x + rx, y)
	draw.path_close(p)
}

// https://www.w3.org/TR/SVG2/shapes.html#PolylineElement
@(private)
points_add :: proc "contextless" (p: ^draw.Path, text: string) -> (any: bool) {
	r := Reader{text = text}
	for p.error == .None {
		x := number_next(&r) or_break
		y := number_next(&r) or_break
		if any {
			draw.line_to(p, x, y)
		} else {
			draw.move_to(p, x, y)
		}
		any = true
	}
	return
}

// The box around a path in its own coordinates, without its stroke: x, y, width and height.
// https://www.w3.org/TR/SVG2/coords.html#BoundingBoxes
@(private)
path_box :: proc "contextless" (p: ^draw.Path) -> (box: [4]f64) {
	low, high := [2]f64{1e300, 1e300}, [2]f64{-1e300, -1e300}
	next := 0
	at: [2]f64
	for op in p.ops[:p.op_count] {
		#partial switch op {
		case .Move, .Line:
			at = p.points[next]
			next += 1
			low, high = {min(low.x, at.x), min(low.y, at.y)}, {max(high.x, at.x), max(high.y, at.y)}
		case .Quad: next += 2 // there is none
		case .Cubic:
			a, b, end := p.points[next], p.points[next + 1], p.points[next + 2]
			next += 3
			for i in 0 ..< 2 {
				low[i], high[i] = min(low[i], end[i]), max(high[i], end[i])
				// Where it turns around: u t^2 + 2 v t + w = 0
				u, v, w := end[i] - 3 * b[i] + 3 * a[i] - at[i], b[i] - 2 * a[i] + at[i], a[i] - at[i]
				turns: [2]f64
				if abs(u) < 1e-12 {
					turns = -w / (2 * v) if v != 0 else 0
				} else if root := v * v - u * w; root >= 0 {
					root = math.sqrt(root)
					turns = {(-v + root) / u, (-v - root) / u}
				}
				for t in turns {
					if t > 0 && t < 1 {
						s := 1 - t
						value := s * s * s * at[i] + 3 * s * s * t * a[i] + 3 * s * t * t * b[i] + t * t * t * end[i]
						low[i], high[i] = min(low[i], value), max(high[i], value)
					}
				}
			}
			at = end
		}
	}
	return {low.x, low.y, max(high.x - low.x, 0), max(high.y - low.y, 0)}
}
