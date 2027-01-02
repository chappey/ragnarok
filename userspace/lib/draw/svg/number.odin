package svg

import "lib:draw"
import "lib:draw/outline"
import "lib:encoding/xml"
import "lib:strings"

// Numbers, lengths, and what is made of them

// How numbers and paths are written is known to that package, as CSS has them too.
@(private)
FAR :: outline.FAR
@(private)
Reader :: outline.Reader
gap_skip :: outline.gap_skip
number_next :: outline.number_next
path_read :: outline.path_read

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

// https://www.w3.org/TR/css-values-3/#absolute-lengths
@(private)
length_next :: proc "contextless" (r: ^Reader) -> (v: Length, ok: bool) {
	v.number = number_next(r) or_return
	first := r.at
	for r.at < len(r.text) && (r.text[r.at] == '%' || strings.is_letter(r.text[r.at])) {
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
	return v, strings.trim_controls(text[r.at:]) == ""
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

// Whether it is a right one without any area. https://www.w3.org/TR/SVG2/coords.html#ViewBoxAttribute
@(private)
box_is_flat :: proc "contextless" (attributes: string) -> bool {
	text := xml.attribute(attributes, "viewBox") or_else ""
	r := Reader{text = text}
	box: [4]f64
	for &one in box {
		ok: bool
		if one, ok = number_next(&r); !ok {
			return false
		}
	}
	return box[2] >= 0 && box[3] >= 0 && (box[2] == 0 || box[3] == 0)
}

// https://www.w3.org/TR/SVG2/coords.html#PreserveAspectRatioAttribute
@(private)
fit_read :: proc "contextless" (attributes: string) -> (fit: Fit) {
	fit.part = 0.5
	text, _ := xml.attribute(attributes, "preserveAspectRatio")
	text = strings.trim_controls(text)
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
	fit.slice = strings.trim_controls(text) == "slice"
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
