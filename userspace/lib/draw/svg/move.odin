package svg

import "lib:draw"
import "lib:encoding/xml"
import "lib:math"
import "lib:strings"

// How elements are moved: https://www.w3.org/TR/css-transforms-1/#svg-transform

// What a page says of a drawing in it, whose sheets it has read itself: ten numbers. They are those of matrix(), and how much
// more of the last two there is for each pixel of the width of the box that `transform-box` names, and of its height. The
// second one goes on top of any other transform.
PAGE_TRANSFORM :: "-page-transform"
PAGE_SINGLE    :: "-page-single"
// Between both: where it puts a point of the box, by how many degrees it turns it around that, and which point that is: how far
// from the corner, and what part of the width or height of the box on top of that, for each axis
PAGE_OFFSET    :: "-page-offset"
@(private)
SHEET_TRANSFORM :: "-sheet-transform" // `transform` in a sheet, where numbers have units

@(private)
Moves :: struct {
	list:   string,
	kind:   enum u8 {Attribute, Sheet, Page},
	single: string,
	offset: string,
	origin: string,
	box:    string,
}

@(private)
moves_apply :: proc "contextless" (r: ^Render, s: ^State, t: ^xml.Token, level, at, uses: int, used: ^Used) {
	moves := s.moves
	if moves.list == "" && moves.single == "" && moves.offset == "" {
		return
	}
	box: [4]f64
	switch moves.box { // https://www.w3.org/TR/css-transforms-1/#transform-box
	case "fill-box", "content-box":  box = own_box(r, s, t, level, at, uses, used, false)
	case "stroke-box", "border-box": box = own_box(r, s, t, level, at, uses, used, true)
	case:                            box.zw = s.view
	}
	m := draw.MAT2D_ONE
	switch moves.kind {
	case .Attribute: m = transform_read(moves.list, false)
	case .Sheet:     m = transform_read(moves.list, true)
	case .Page:      m = page_read(moves.list, box.zw)
	}
	origin := box.xy + origin_read(moves.origin, box.zw)
	if moves.offset != "" {
		to := draw.mat2d_concat(offset_read(moves.offset, box), draw.mat2d_translate(-origin.x, -origin.y))
		m = draw.mat2d_concat(m, draw.mat2d_concat(draw.mat2d_translate(origin.x, origin.y), to))
	}
	if moves.single != "" {
		m = draw.mat2d_concat(m, page_read(moves.single, box.zw))
	}
	m = draw.mat2d_concat(draw.mat2d_concat(draw.mat2d_translate(-origin.x, -origin.y), m), draw.mat2d_translate(origin.x, origin.y))
	s.m = draw.mat2d_concat(m, s.m)
}

@(private = "file")
offset_read :: proc "contextless" (text: string, box: [4]f64) -> draw.Mat2D {
	r := Reader{text = text}
	n: [7]f64
	for &v in n {
		ok: bool
		if v, ok = number_next(&r); !ok {
			return draw.MAT2D_ONE
		}
	}
	anchor := box.xy + {n[3] + n[4] * box.z, n[5] + n[6] * box.w}
	m := draw.mat2d_concat(draw.mat2d_translate(-anchor.x, -anchor.y), draw.mat2d_rotate(math.radians(n[2])))
	return draw.mat2d_concat(m, draw.mat2d_translate(n[0], n[1]))
}

@(private = "file")
page_read :: proc "contextless" (text: string, box: [2]f64) -> draw.Mat2D {
	r := Reader{text = text}
	n: [10]f64
	for &v in n {
		ok: bool
		if v, ok = number_next(&r); !ok {
			return draw.MAT2D_ONE
		}
	}
	return {n[0], n[1], n[2], n[3], n[4] + n[6] * box.x + n[8] * box.y, n[5] + n[7] * box.x + n[9] * box.y}
}

// From the corner of the box. Without one it is there: https://www.w3.org/TR/css-transforms-1/#transform-origin-property
@(private = "file")
origin_read :: proc "contextless" (text: string, box: [2]f64) -> (at: [2]f64) {
	rest := strings.trim_controls(text)
	if rest == "" {
		return
	}
	parts := [2]f64{0.5, 0.5} // of the box
	values: [2]f64
	ways: [2]Direction // Both: it can be any of them
	count := 0
	for rest != "" && count < 2 {
		word := part_take(&rest, ' ')
		rest = strings.trim_controls(rest)
		way, part, value := Direction.Both, 0.5, f64(0)
		switch {
		case same(word, "left"):   way, part = .Across, 0
		case same(word, "right"):  way, part = .Across, 1
		case same(word, "top"):    way, part = .Down, 0
		case same(word, "bottom"): way, part = .Down, 1
		case same(word, "center"):
		case:
			v, ok := length_read(word)
			if !ok {
				return
			}
			part, value = v.number / 100 if v.is_part else 0, 0 if v.is_part else v.number
			way = .Across if count == 0 else .Down // a length has its place
		}
		parts[count], values[count], ways[count] = part, value, way
		count += 1
	}
	if ways[0] == .Down || count == 2 && ways[1] == .Across { // the other way around
		if count == 2 && (ways[0] == .Across || ways[1] == .Down) {
			return
		}
		parts, values = parts.yx, values.yx
	}
	return parts * box + values
}

@(private = "file")
list_end :: proc "contextless" (r: ^Reader) -> bool { // a comma has to have something behind it
	for r.at < len(r.text) && strings.is_space(r.text[r.at]) {
		r.at += 1
	}
	if r.at == len(r.text) || r.text[r.at] != ')' {
		return false
	}
	r.at += 1
	return true
}

// https://www.w3.org/TR/css-transforms-1/#svg-syntax. With a mistake there is none at all. In a sheet numbers have units, and
// there are some more functions: https://www.w3.org/TR/css-transforms-1/#two-d-transform-functions
@(private)
transform_read :: proc "contextless" (text: string, in_sheet := false) -> (whole: draw.Mat2D, ok: bool) #optional_ok {
	r := Reader{text = text}
	m := draw.MAT2D_ONE
	if strings.trim_controls(text) == "none" {
		return m, true
	}
	for {
		gap_skip(&r)
		first := r.at
		for r.at < len(text) && strings.is_letter(text[r.at]) {
			r.at += 1
		}
		name := text[first:r.at]
		if name == "" {
			if r.at < len(text) {
				return draw.MAT2D_ONE, false
			}
			break
		}
		for r.at < len(text) && strings.is_space(text[r.at]) {
			r.at += 1
		}
		if r.at == len(text) || text[r.at] != '(' {
			return draw.MAT2D_ONE, false
		}
		r.at += 1
		n: [6]f64
		count := 0
		for count < 6 {
			before := r.at
			value, found := number_next(&r)
			if (count == 0 || !found) && has_comma(text[before:r.at]) { // there is nothing on one side of it
				return draw.MAT2D_ONE, false
			}
			if !found {
				break
			}
			n[count] = value
			unit := r.at
			for r.at < len(text) && (strings.is_letter(text[r.at]) || text[r.at] == '%') {
				r.at += 1
			}
			if word := text[unit:r.at]; word != "" {
				by := unit_size(word) if in_sheet else 0
				if by == 0 {
					return draw.MAT2D_ONE, false
				}
				n[count] *= by
			}
			count += 1
		}
		if !list_end(&r) {
			return draw.MAT2D_ONE, false
		}
		one := draw.MAT2D_ONE
		switch {
		case name == "matrix" && count == 6: one = {n[0], n[1], n[2], n[3], n[4], n[5]}
		case name == "translate" && (count == 1 || count == 2): one = draw.mat2d_translate(n[0], n[1])
		case name == "scale" && (count == 1 || count == 2): one = draw.mat2d_scale(n[0], n[1] if count == 2 else n[0])
		case name == "rotate" && (count == 1 || count == 3 && !in_sheet):
			one = draw.mat2d_concat(draw.mat2d_translate(-n[1], -n[2]), draw.mat2d_rotate(math.radians(n[0])))
			one = draw.mat2d_concat(one, draw.mat2d_translate(n[1], n[2]))
		case name == "skewX" && count == 1: one.c = math.tan(math.radians(n[0]))
		case name == "skewY" && count == 1: one.b = math.tan(math.radians(n[0]))
		case name == "translateX" && count == 1 && in_sheet: one = draw.mat2d_translate(n[0], 0)
		case name == "translateY" && count == 1 && in_sheet: one = draw.mat2d_translate(0, n[0])
		case name == "scaleX" && count == 1 && in_sheet: one = draw.mat2d_scale(n[0], 1)
		case name == "scaleY" && count == 1 && in_sheet: one = draw.mat2d_scale(1, n[0])
		case: return draw.MAT2D_ONE, false
		}
		m = draw.mat2d_concat(one, m) // the last one is the innermost
	}
	return m, true
}

@(private = "file")
has_comma :: proc "contextless" (text: string) -> bool {
	for i in 0 ..< len(text) {
		if text[i] == ',' {
			return true
		}
	}
	return false
}

// In pixels or degrees, or 0 for what is neither
@(private = "file")
unit_size :: proc "contextless" (unit: string) -> f64 {
	switch {
	case same(unit, "deg"):  return 1
	case same(unit, "grad"): return 0.9
	case same(unit, "rad"):  return 180 / math.PI
	case same(unit, "turn"): return 360
	}
	switch {
	case same(unit, "px"): return 1
	case same(unit, "pt"): return 96.0 / 72
	case same(unit, "pc"): return 16
	case same(unit, "in"): return 96
	case same(unit, "cm"): return 96 / 2.54
	case same(unit, "mm"): return 96 / 25.4
	case same(unit, "em"), same(unit, "rem"): return 16
	}
	return 0
}
