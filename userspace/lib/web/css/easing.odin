#+vet !unused-procedures
package css

import "lib:math"
import "lib:web/html"

// How fast something goes on its way from one value to another. https://drafts.csswg.org/css-easing-2/

@(private)
Easing_Kind :: enum u8 {
	Ease,
	Linear,
	Ease_In,
	Ease_Out,
	Ease_In_Out,
	Bezier,
	Steps,
	Points, // linear() with a list
}

@(private)
Jump :: enum u8 {
	End, // also said as jump-end
	Start,
	Jump_Start, // the same, but it is written as it was said
	Jump_None,
	Jump_Both,
}

@(private)
Easing :: struct {
	kind:   Easing_Kind,
	jump:   Jump,
	count:  i32, // of steps
	n:      [4]f32, // the two points of a curve
	points: Span, // the text between the ( and the ) of a linear()
}

@(private, rodata)
EASING_NAMES := [?]string{"ease", "linear", "ease-in", "ease-out", "ease-in-out"} // the first ones of Easing_Kind

@(private, rodata)
JUMP_NAMES := [Jump]string{.End = "end", .Start = "start", .Jump_Start = "jump-start", .Jump_None = "jump-none", .Jump_Both = "jump-both"}

@(private)
JUMPS_MOST :: 1_000_000 // our choice

// The one that begins with `t`. https://drafts.csswg.org/css-easing-2/#easing-functions
@(private)
easing_read :: proc "contextless" (r: ^Reader, t: ^Token, sizes: ^Sizes) -> (e: Easing, ok: bool) {
	c := r.c
	name := text_of(c, t.text)
	if t.kind == .Ident {
		for one, i in EASING_NAMES {
			if html.same(name, one) {
				return {kind = Easing_Kind(i)}, true
			}
		}
		is_start := html.same(name, "step-start")
		return {kind = .Steps, count = 1, jump = .Start if is_start else .End}, is_start || html.same(name, "step-end")
	}
	if t.kind != .Function {
		return
	}
	switch {
	case html.same(name, "cubic-bezier"):
		e.kind = .Bezier
		for &n, i in e.n {
			n, _ = number_in(r, sizes) or_return
			if i % 2 == 0 && (n < 0 || n > 1) { // that of a time
				return
			}
			after := next_solid(r)
			if after.kind != (.Comma if i < 3 else .Close) {
				return
			}
		}
		return e, true
	case html.same(name, "steps"):
		e.kind = .Steps
		count, is_worked_out := number_in(r, sizes) or_return
		after := next_solid(r)
		if after.kind == .Comma {
			word := next_solid(r)
			said := text_of(c, word.text) if word.kind == .Ident else ""
			known := html.same(said, "jump-end")
			for one, jump in JUMP_NAMES {
				if html.same(said, one) {
					e.jump, known = jump, true
				}
			}
			if !known {
				return
			}
			after = next_solid(r)
		}
		least := f32(2 if e.jump == .Jump_None else 1)
		if after.kind != .Close || !is_worked_out && (count < least || count != math.floor(count)) {
			return
		}
		e.count = i32(clamp(math.floor(count + 0.5), least, JUMPS_MOST))
		return e, true
	case html.same(name, "linear"):
		from := r.at
		block_skip(r)
		e.kind, e.points = .Points, span(from, max(r.at - 1, from))
		points: [POINTS_MOST]Point
		return e, points_read(c, e.points, sizes, &points) > 0
	}
	return
}

// The next token as a number, and whether a calculation has said it
@(private = "file")
number_in :: proc "contextless" (r: ^Reader, sizes: ^Sizes) -> (number: f32, is_worked_out, ok: bool) {
	t := next_solid(r)
	#partial switch t.kind {
	case .Number: return t.number, false, true
	case .Function:
		if name := text_of(r.c, t.text); math_is(name) {
			other := Sizes{font = 16, root = 16, line = 18}
			sum := function_read(r, sizes if sizes != nil else &other, name, 0)
			return sum.px, true, sum.ok && sum.type == .Number
		}
	}
	return
}

@(private = "file")
POINTS_MOST :: 64 // our choice

@(private = "file")
Point :: struct {
	at, value: f32,
}

// What is in a linear(), where each has its place. None if that is not valid. https://drafts.csswg.org/css-easing-2/#create-a-linear-easing-function
@(private = "file")
points_read :: proc "contextless" (c: ^Sheets, text: Span, sizes: ^Sizes, points: ^[POINTS_MOST]Point) -> (count: int) {
	r := Reader{c, int(text.at), int(text.at + text.count)}
	UNKNOWN :: f32(-1e30)
	largest := UNKNOWN
	for {
		one := Point{at = UNKNOWN}
		places: [2]f32
		place_count := 0
		has_value, is_behind := false, false // the number, which cannot stand between two places
		t := next_solid(&r)
		for ; t.kind != .Comma && t.kind != .End; t = next_solid(&r) {
			if t.kind == .Percent {
				if place_count == 2 || is_behind {
					return 0
				}
				places[place_count] = t.number / 100
				place_count += 1
				continue
			}
			if has_value {
				return 0
			}
			r.at = int(t.at)
			value, _, ok := number_in(&r, sizes)
			if !ok {
				return 0
			}
			one.value, has_value, is_behind = value, true, place_count > 0
		}
		if !has_value || count + max(place_count, 1) > len(points) {
			return 0
		}
		for i in 0 ..< max(place_count, 1) {
			if place_count > 0 {
				largest = max(largest, places[i])
				one.at = largest
			} else if count == 0 {
				largest = 0
				one.at = 0
			}
			points[count] = one
			count += 1
		}
		if t.kind == .End {
			break
		}
	}
	if points[count - 1].at == UNKNOWN {
		points[count - 1].at = max(largest, 1)
	}
	for i := 1; i < count; i += 1 { // those without a place share the way between the ones that have one
		if points[i].at != UNKNOWN {
			continue
		}
		to := i
		for points[to].at == UNKNOWN {
			to += 1
		}
		before := points[i - 1].at
		for j in i ..< to {
			points[j].at = before + (points[to].at - before) * f32(j - i + 1) / f32(to - i + 1)
		}
		i = to
	}
	return
}

@(private)
easing_put :: proc "contextless" (c: ^Sheets, w: ^Writer, e: ^Easing) {
	switch e.kind {
	case .Ease, .Linear, .Ease_In, .Ease_Out, .Ease_In_Out: write(w, EASING_NAMES[int(e.kind)])
	case .Bezier:
		write(w, "cubic-bezier(")
		for n, i in e.n {
			write(w, ", " if i > 0 else "")
			write_number(w, f64(n))
		}
		write(w, ")")
	case .Steps:
		write(w, "steps(")
		write_number(w, f64(e.count))
		if e.jump != .End {
			write(w, ", ")
			write(w, JUMP_NAMES[e.jump])
		}
		write(w, ")")
	case .Points:
		write(w, "linear(")
		points: [POINTS_MOST]Point
		for point, i in points[:points_read(c, e.points, nil, &points)] {
			write(w, ", " if i > 0 else "")
			write_number(w, f64(point.value))
			write(w, " ")
			write_number(w, f64(point.at) * 100)
			write(w, "%")
		}
		write(w, ")")
	}
}

// How far it has come after a part of its time, by an easing function as text. `before`: it has not begun. Unknown ones go as fast at
// each time. https://drafts.csswg.org/css-easing-2/#easing-functions
eased :: proc "contextless" (c: ^Sheets, text: string, part: f64, before := false) -> f64 {
	used, cut := c.used, c.cut
	defer c.used, c.cut = used, cut
	kept := keep(c, text)
	r := Reader{c, int(kept.at), int(kept.at + kept.count)}
	t := next_solid(&r)
	e, ok := easing_read(&r, &t, nil)
	if !ok {
		return part
	}
	n := e.n
	switch e.kind {
	case .Linear:      return part
	case .Ease:        n = {0.25, 0.1, 0.25, 1}
	case .Ease_In:     n = {0.42, 0, 1, 1}
	case .Ease_Out:    n = {0, 0, 0.58, 1}
	case .Ease_In_Out: n = {0.42, 0, 0.58, 1}
	case .Bezier:
	case .Steps: // https://drafts.csswg.org/css-easing-2/#step-easing-algo
		count := f64(e.count)
		jumps := count + 1 if e.jump == .Jump_Both else count - 1 if e.jump == .Jump_None else count
		scaled := part * count
		at := math.floor(scaled)
		is_edge := scaled == at
		at += 1 if e.jump == .Start || e.jump == .Jump_Start || e.jump == .Jump_Both else 0
		at -= 1 if before && is_edge else 0
		at = max(at, 0) if part >= 0 else at
		at = min(at, jumps) if part <= 1 else at
		return at / jumps
	case .Points: // https://drafts.csswg.org/css-easing-2/#linear-easing-function-output
		points: [POINTS_MOST]Point
		count := points_read(c, e.points, nil, &points)
		if count < 2 {
			return f64(points[0].value)
		}
		at := 0
		for i in 0 ..< count - 1 {
			at = i if f64(points[i].at) <= part else at
		}
		a, b := points[at], points[at + 1]
		if a.at == b.at {
			return f64(b.value)
		}
		return f64(a.value) + (part - f64(a.at)) / f64(b.at - a.at) * f64(b.value - a.value)
	}
	return bezier_at({f64(n[0]), f64(n[1]), f64(n[2]), f64(n[3])}, part)
}

// https://drafts.csswg.org/css-easing-2/#cubic-bezier-algo
@(private = "file")
bezier_at :: proc "contextless" (n: [4]f64, x: f64) -> f64 {
	if x < 0 || x > 1 { // on along the way at that end
		if x < 0 {
			return n[1] / n[0] * x if n[0] > 0 else n[3] / n[2] * x if n[1] == 0 && n[2] > 0 else 0
		}
		slope := (1 - n[3]) / (1 - n[2]) if n[2] < 1 else (1 - n[1]) / (1 - n[0]) if n[3] == 1 && n[0] < 1 else 0
		return 1 + slope * (x - 1)
	}
	if x == 0 || x == 1 {
		return x
	}
	curve :: proc "contextless" (a, b, t: f64) -> f64 {
		u := 1 - t
		return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
	}
	low, high := 0.0, 1.0
	for _ in 0 ..< 48 { // the times only grow along the curve
		middle := (low + high) / 2
		if curve(n[0], n[2], middle) < x {
			low = middle
		} else {
			high = middle
		}
	}
	return curve(n[1], n[3], (low + high) / 2)
}
