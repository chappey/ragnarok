package svg

import "lib:draw"
import "lib:encoding/xml"
import "lib:math"
import "lib:strings"

// Numbers, lengths, and what is made of them

@(private)
FAR :: 1e9 // our choice: no coordinate is further out

@(private)
Reader :: struct {
	text: string,
	at:   int,
	em:   f64, // how large the letters are, or 0 for 16 pixels
}

@(private)
Length :: struct {
	number:  f64, // in pixels
	is_part: bool, // or in percent
}

@(private)
Direction :: enum u8 {
	Across,
	Down,
	Both,
}

@(private)
trimmed :: proc "contextless" (text: string) -> string {
	from, to := 0, len(text)
	for from < to && strings.is_space(text[from]) {
		from += 1
	}
	for to > from && strings.is_space(text[to - 1]) {
		to -= 1
	}
	return text[from:to]
}

// What is in front of the next `sign`. Both are gone from `text` then.
@(private)
part_take :: proc "contextless" (text: ^string, sign: u8) -> (part: string) {
	for at in 0 ..< len(text) {
		if text[at] == sign {
			part = text[:at]
			text^ = text[at + 1:]
			return
		}
	}
	part = text^
	text^ = ""
	return
}

@(private)
same :: proc "contextless" (text, word: string) -> bool {
	return strings.equal_fold(text, word)
}

// Spaces, and one comma
@(private)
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

@(private)
digit_at :: proc "contextless" (r: ^Reader, at: int) -> (digit: int, ok: bool) {
	if at < len(r.text) && r.text[at] >= '0' && r.text[at] <= '9' {
		return int(r.text[at] - '0'), true
	}
	return
}

// `number` of https://www.w3.org/TR/SVG2/paths.html#PathDataBNF, and the exponent that CSS allows as well. The next one may follow
// without a space.
@(private)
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

// https://www.w3.org/TR/css-values-3/#absolute-lengths
@(private)
length_next :: proc "contextless" (r: ^Reader) -> (v: Length, ok: bool) {
	v.number = number_next(r) or_return
	first := r.at
	for r.at < len(r.text) && (r.text[r.at] == '%' || (strings.lower(r.text[r.at]) >= 'a' && strings.lower(r.text[r.at]) <= 'z')) {
		r.at += 1
	}
	unit := r.text[first:r.at]
	switch {
	case unit == "", same(unit, "px"):
	case unit == "%":       v.is_part = true
	case same(unit, "pt"):  v.number *= 96.0 / 72
	case same(unit, "pc"):  v.number *= 16
	case same(unit, "in"):  v.number *= 96
	case same(unit, "cm"):  v.number *= 96 / 2.54
	case same(unit, "mm"):  v.number *= 96 / 25.4
	case same(unit, "q"):   v.number *= 96 / 101.6
	case same(unit, "rem"): v.number *= 16
	case same(unit, "em"):  v.number *= r.em if r.em > 0 else 16
	case same(unit, "ex"), same(unit, "ch"): v.number *= (r.em if r.em > 0 else 16) / 2
	case: return v, false
	}
	return v, true
}

// Nothing may follow it.
@(private)
length_read :: proc "contextless" (text: string, em := f64(0)) -> (v: Length, ok: bool) {
	r := Reader{text = text, em = em}
	v = length_next(&r) or_return
	return v, trimmed(text[r.at:]) == ""
}

@(private)
length_find :: proc "contextless" (attributes, name: string) -> (v: Length, ok: bool) {
	text := xml.attribute(attributes, name) or_return
	return length_read(text)
}

@(private)
length_whole :: proc "contextless" (r: ^Render, v: Length, way: Direction) -> f64 {
	return length_in(r.view, v, way)
}

@(private)
length_in :: proc "contextless" (view: [2]f64, v: Length, way: Direction) -> f64 {
	if !v.is_part {
		return v.number
	}
	whole := view.x if way == .Across else view.y if way == .Down else diagonal(view)
	return v.number / 100 * whole
}

@(private)
length_of :: proc "contextless" (r: ^Render, attributes, name: string, way: Direction, usual := f64(0)) -> f64 {
	v, ok := length_find(attributes, name)
	return length_whole(r, v, way) if ok else usual
}

// Not ok for the word auto, a negative one, or none
@(private)
length_auto :: proc "contextless" (r: ^Render, attributes, name: string, way: Direction) -> (value: f64, ok: bool) {
	v := length_find(attributes, name) or_return
	return length_whole(r, v, way), v.number >= 0
}

// -- Views --

@(private)
Fit :: struct {
	part:    [2]f64, // of the room that is left over: 0, 0.5 or 1 of it goes in front
	slice:   bool, // to cover all, and not to be seen in full
	stretch: bool,
}

// https://www.w3.org/TR/SVG2/coords.html#ViewBoxAttribute
@(private)
box_read :: proc "contextless" (attributes: string) -> (box: [4]f64, ok: bool) {
	text := xml.attribute(attributes, "viewBox") or_return
	r := Reader{text = text}
	for &one in box {
		one = number_next(&r) or_return
	}
	return box, box[2] > 1e-9 && box[3] > 1e-9
}

// https://www.w3.org/TR/SVG2/coords.html#PreserveAspectRatioAttribute
@(private)
fit_read :: proc "contextless" (attributes: string) -> (fit: Fit) {
	fit.part = 0.5
	text, _ := xml.attribute(attributes, "preserveAspectRatio")
	text = trimmed(text)
	word := part_take(&text, ' ')
	if word == "none" {
		fit.stretch = true
		return
	}
	if len(word) != 8 {
		return
	}
	for name, axis in ([2]string{word[1:4], word[5:]}) {
		switch name {
		case "Min": fit.part[axis] = 0
		case "Max": fit.part[axis] = 1
		}
	}
	fit.slice = trimmed(text) == "slice"
	return
}

// https://www.w3.org/TR/SVG2/coords.html#ComputingAViewportsTransform
@(private)
fit_matrix :: proc "contextless" (box: [4]f64, width, height: f64, fit: Fit) -> draw.Mat2D {
	x, y := width / box[2], height / box[3]
	if !fit.stretch {
		x = max(x, y) if fit.slice else min(x, y)
		y = x
	}
	left, top := (width - box[2] * x) * fit.part.x, (height - box[3] * y) * fit.part.y
	return {x, 0, 0, y, left - box[0] * x, top - box[1] * y}
}

// https://www.w3.org/TR/css-transforms-1/#svg-syntax. With a mistake there is none at all.
@(private)
transform_read :: proc "contextless" (text: string) -> draw.Mat2D {
	r := Reader{text = text}
	m := draw.MAT2D_ONE
	for {
		gap_skip(&r)
		first := r.at
		for r.at < len(text) && strings.lower(text[r.at]) >= 'a' && strings.lower(text[r.at]) <= 'z' {
			r.at += 1
		}
		name := text[first:r.at]
		if name == "" {
			break
		}
		for r.at < len(text) && strings.is_space(text[r.at]) {
			r.at += 1
		}
		if r.at == len(text) || text[r.at] != '(' {
			return draw.MAT2D_ONE
		}
		r.at += 1
		n: [6]f64
		count := 0
		for count < 6 {
			n[count] = number_next(&r) or_break
			for r.at < len(text) && strings.lower(text[r.at]) >= 'a' && strings.lower(text[r.at]) <= 'z' { // px or deg
				r.at += 1
			}
			count += 1
		}
		gap_skip(&r)
		if r.at == len(text) || text[r.at] != ')' {
			return draw.MAT2D_ONE
		}
		r.at += 1
		one := draw.MAT2D_ONE
		switch {
		case name == "matrix" && count == 6: one = {n[0], n[1], n[2], n[3], n[4], n[5]}
		case name == "translate" && (count == 1 || count == 2): one = draw.mat2d_translate(n[0], n[1])
		case name == "scale" && (count == 1 || count == 2): one = draw.mat2d_scale(n[0], n[1] if count == 2 else n[0])
		case name == "rotate" && (count == 1 || count == 3):
			one = draw.mat2d_concat(draw.mat2d_translate(-n[1], -n[2]), draw.mat2d_rotate(math.radians(n[0])))
			one = draw.mat2d_concat(one, draw.mat2d_translate(n[1], n[2]))
		case name == "skewX" && count == 1: one.c = math.tan(math.radians(n[0]))
		case name == "skewY" && count == 1: one.b = math.tan(math.radians(n[0]))
		case: return draw.MAT2D_ONE
		}
		m = draw.mat2d_concat(one, m) // the last one is the innermost
	}
	return m
}
