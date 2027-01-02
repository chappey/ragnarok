#+vet !unused-procedures
package outline

import "lib:draw"
import "lib:math"
import "lib:strings"

/*
Paths as text, the way SVG and CSS write them: https://www.w3.org/TR/SVG2/paths.html
This is apart from `lib:draw/svg`, which reads style sheets, so that style sheets can have paths as well.
*/

FAR :: 1e9 // our choice: no coordinate is further out

Reader :: struct {
	text: string,
	at:   int,
	em:   f64, // how large the letters are, or 0 for 16 pixels
}

// Spaces, and one comma
gap_skip :: proc "contextless" (r: ^Reader) {
	comma := false
	for r.at < len(r.text) {
		c := r.text[r.at]
		if c == ',' && !comma {
			comma = true
		} else if !strings.is_space(c) {
			return
		}
		r.at += 1
	}
}

@(private = "file")
digit_at :: proc "contextless" (r: ^Reader, at: int) -> (digit: int, ok: bool) {
	if at < len(r.text) && r.text[at] >= '0' && r.text[at] <= '9' {
		return int(r.text[at] - '0'), true
	}
	return
}

// `number` of https://www.w3.org/TR/SVG2/paths.html#PathDataBNF, and the exponent that CSS allows as well. The next one may follow
// without a space.
number_next :: proc "contextless" (r: ^Reader) -> (value: f64, ok: bool) {
	gap_skip(r)
	at := r.at
	negative := false
	if at < len(r.text) && (r.text[at] == '+' || r.text[at] == '-') {
		negative = r.text[at] == '-'
		at += 1
	}
	digits, power := 0, 0
	for digit in digit_at(r, at) {
		value = value * 10 + f64(digit)
		at += 1
		digits += 1
	}
	if at < len(r.text) && r.text[at] == '.' {
		at += 1
		for digit in digit_at(r, at) {
			if value < 1e15 { // more has no place in the number
				value = value * 10 + f64(digit)
				power -= 1
			}
			at += 1
			digits += 1
		}
	}
	if digits == 0 {
		return 0, false
	}
	if at < len(r.text) && (r.text[at] == 'e' || r.text[at] == 'E') {
		next := at + 1
		down := false
		if next < len(r.text) && (r.text[next] == '+' || r.text[next] == '-') {
			down = r.text[next] == '-'
			next += 1
		}
		if _, has := digit_at(r, next); has { // else it is a unit, such as em
			exponent := 0
			for digit in digit_at(r, next) {
				exponent = min(exponent * 10 + digit, 1000)
				next += 1
			}
			power += -exponent if down else exponent
			at = next
		}
	}
	r.at = at
	if value != 0 {
		value *= math.pow(f64(10), f64(clamp(power, -300, 300)))
	}
	value = min(value, FAR)
	return -value if negative else value, true
}

// A `flag` of an arc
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
path_read :: proc "contextless" (p: ^draw.Path, text: string) -> (is_whole: bool) {
	r := Reader{text = text}
	at, start, pull: [2]f64 // pull: the last point that a curve was drawn to but did not go to
	last := u8(0)
	for p.error == .None {
		gap_skip(&r)
		if r.at == len(text) {
			return true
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
	return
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
