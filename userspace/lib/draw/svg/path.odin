package svg

import "lib:draw"
import "lib:math"

// Outlines: https://www.w3.org/TR/SVG2/paths.html and https://www.w3.org/TR/SVG2/shapes.html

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
