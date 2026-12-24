package svg

import "lib:draw"
import "lib:font"
import "lib:fmt"
import "lib:xml"

// Text in lines, letter by letter, in one of the fonts that the caller has. https://www.w3.org/TR/SVG2/text.html
// All of a piece of text between two tags is placed by its anchor, and not what several of them make together.

@(private)
text_begin :: proc "contextless" (r: ^Render, s: ^State, t: ^xml.Token) {
	if !s.in_text {
		r.pen, r.spaced = {}, true
	}
	s.in_text = true
	s.spread = 0
	a := t.attributes
	first :: proc "contextless" (r: ^Render, a, name: string, way: Direction) -> (value: f64, ok: bool) { // of a list
		text := xml.attribute(a, name) or_return
		reader := Reader{text = text}
		v := length_next(&reader) or_return
		return length_whole(r, v, way), true
	}
	if x, ok := first(r, a, "x", .Across); ok {
		r.pen.x = x
	}
	if y, ok := first(r, a, "y", .Down); ok {
		r.pen.y = y
	}
	dx, _ := first(r, a, "dx", .Across)
	dy, _ := first(r, a, "dy", .Down)
	r.pen += {dx, dy}
	if wide, ok := first(r, a, "textLength", .Across); ok && wide > 0 { // https://www.w3.org/TR/SVG2/text.html#TextElementTextLengthAttribute
		s.spread = wide
	}
}

@(private)
text_draw :: proc "contextless" (r: ^Render, s: ^State, text: string, is_raw: bool) {
	f := r.d.fonts[s.family]
	if f == nil || s.is_out || f.units_per_em <= 0 {
		return
	}
	scale := s.letter / f64(f.units_per_em)
	// Twice: how wide it is, and then the letters
	wide, more := f64(0), f64(0)
	spaced := r.spaced
	for show in ([2]bool{false, true}) {
		count := 0
		r.spaced = spaced
		for at := 0; at < len(text); {
			c := xml.char_next(text, &at, !is_raw)
			if c == ' ' || (c >= '\t' && c <= '\r') { // https://www.w3.org/TR/SVG2/text.html#TextWhiteSpace
				if r.spaced {
					continue
				}
				c = ' '
			}
			r.spaced = c == ' '
			used := f
			glyph := font.glyph_find(f, c)
			if mono := r.d.fonts[.Mono]; glyph == 0 && mono != nil && mono.units_per_em > 0 {
				used, glyph = mono, font.glyph_find(mono, c)
			}
			size := scale if used == f else s.letter / f64(used.units_per_em)
			step := f64(font.advance_units(used, glyph)) * size
			count += 1
			charge(r, USE_WORK)
			if !show {
				wide += step
				continue
			}
			if !s.is_hidden && c != ' ' && r.work > 0 {
				p := &r.path
				draw.path_clear(p)
				font.glyph_path(used, u32(glyph), p)
				for &q in p.points[:p.point_count] {
					q = r.pen + {q.x * size, -q.y * size}
				}
				rule := s.rule
				s.rule = .Non_Zero
				shape_paint(r, s)
				s.rule = rule
			}
			r.pen.x += step + more
		}
		if !show {
			if s.spread > 0 && count > 0 {
				more = (s.spread - wide) / f64(count)
				wide = s.spread
			}
			r.pen.x -= wide * s.anchor
			if s.is_middle {
				r.pen.y += s.letter * 0.35 // our choice: half the height of small and large letters
			}
		}
	}
	if s.is_middle {
		r.pen.y -= s.letter * 0.35
	}
}

@(private)
family_find :: proc "contextless" (names: string) -> Family {
	has :: proc "contextless" (text, part: string) -> bool {
		for at in 0 ..= len(text) - len(part) {
			if fmt.starts_fold(text[at:], part) {
				return true
			}
		}
		return false
	}
	switch {
	case has(names, "mono"), has(names, "courier"), has(names, "consolas"), has(names, "menlo"): return .Mono
	case has(names, "sans"), has(names, "arial"), has(names, "helvetica"), has(names, "verdana"): return .Sans
	case has(names, "serif"), has(names, "georgia"), has(names, "times"): return .Serif
	}
	return .Sans
}
