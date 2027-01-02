package svg

import "lib:draw"
import "lib:draw/font"
import "lib:encoding/xml"
import "lib:strings"

/*
Text in lines, letter by letter, in one of the fonts that the caller has. https://www.w3.org/TR/SVG2/text.html
A <text> is gone through twice: first to see how wide each part is that has a place of its own, as its anchor may be in
the middle of several <tspan>, and then to draw it. Left out: text on a path, turned letters, and from right to left.
*/

@(private)
CHUNKS_MOST :: 256 // our choice: parts of one text with an anchor. All others begin at their place
@(private)
LISTS_MOST  :: 8 // our choice: elements within each other that say where their letters go

// https://www.w3.org/TR/SVG2/text.html#TermTextChunk
@(private)
Chunk :: struct {
	from, wide, anchor: f64,
}

@(private)
Way :: enum u8 {X, Y, DX, DY}

@(private)
Text :: struct {
	pen:          [2]f64, // where the next letter goes
	spaced:       bool, // the text so far ends in a space
	is_measuring: bool,
	is_new:       bool, // no letter was there yet
	lists:        [LISTS_MOST][Way]Reader, // what is left of each, from 1 on
	chunks:       [CHUNKS_MOST]Chunk,
	chunk_count:  int,
	chunk:        int, // the next one, while it is drawn
	low, high:    [2]f64, // the box around all of it
	has_box:      bool,
}

// Before a <text> is drawn that begins at `at`: how wide its parts are
@(private)
text_measure :: proc "contextless" (r: ^Render, at, level, uses: int) {
	t := &r.text
	t.is_measuring, t.chunk_count = true, 0
	t.low, t.high = 1e300, -1e300
	tree_draw(r, at, level, uses, nil)
	t.is_measuring = false
	for one in t.chunks[:t.chunk_count] {
		t.low.x = min(t.low.x, one.from - one.wide * one.anchor)
		t.high.x = max(t.high.x, one.from + one.wide * (1 - one.anchor))
	}
}

// What the paint of a shape is as large as, if it goes by that: the shape in r.path, or the whole text around a letter
@(private)
shape_box :: proc "contextless" (r: ^Render) -> [4]f64 {
	if t := &r.text; t.has_box && t.high.x > t.low.x {
		return {t.low.x, t.low.y, t.high.x - t.low.x, t.high.y - t.low.y}
	}
	return path_box(&r.path)
}

@(private)
text_begin :: proc "contextless" (r: ^Render, s: ^State, t: ^xml.Token) {
	if !s.in_text {
		r.text.pen, r.text.spaced, r.text.is_new, r.text.chunk = {}, true, true, 0
		s.lists = 0
	}
	s.in_text = true
	s.spread = 0
	a := t.attributes
	lists: [Way]Reader // https://www.w3.org/TR/SVG2/text.html#TextElementXAttribute
	any := false
	for name, way in ([Way]string{.X = "x", .Y = "y", .DX = "dx", .DY = "dy"}) {
		text, ok := xml.attribute(a, name)
		lists[way] = {text = text, em = s.letter}
		any |= ok
	}
	if any {
		s.lists = min(s.lists + 1, LISTS_MOST - 1)
		r.text.lists[s.lists] = lists
	}
	if text, ok := xml.attribute(a, "textLength"); ok { // https://www.w3.org/TR/SVG2/text.html#TextElementTextLengthAttribute
		if v, fine := length_read(text, s.letter); fine {
			s.spread = max(length_whole(r, v, .Across), 0)
		}
	}
}

// Moves to where the next letter goes. The lists of the elements around go on meanwhile, but the innermost counts.
@(private = "file")
letter_place :: proc "contextless" (r: ^Render, s: ^State) {
	t := &r.text
	values: [Way]f64
	has: bit_set[Way]
	for depth := s.lists; depth > 0; depth -= 1 {
		for &reader, way in t.lists[depth] {
			if reader.text == "" {
				continue
			}
			v, ok := length_next(&reader)
			if !ok {
				reader.text = ""
			} else if way not_in has {
				has += {way}
				values[way] = length_whole(r, v, .Across if way == .X || way == .DX else .Down)
			}
		}
	}
	t.pen.x = values[.X] if .X in has else t.pen.x
	t.pen.y = values[.Y] if .Y in has else t.pen.y
	if t.is_new || .X in has || .Y in has {
		t.is_new = false
		if t.is_measuring {
			if t.chunk_count < CHUNKS_MOST {
				t.chunks[t.chunk_count] = {from = t.pen.x, anchor = s.anchor}
			}
			t.chunk_count = min(t.chunk_count + 1, CHUNKS_MOST)
		} else {
			if t.chunk < t.chunk_count { // https://www.w3.org/TR/SVG2/text.html#TextAnchoringProperties
				t.pen.x -= t.chunks[t.chunk].wide * t.chunks[t.chunk].anchor
			}
			t.chunk += 1
		}
	}
	t.pen += {values[.DX], values[.DY]}
}

// The next letter of a text, with white space made one space. https://www.w3.org/TR/SVG2/text.html#TextWhiteSpace
@(private = "file")
letter_next :: proc "contextless" (text: string, at: ^int, is_raw: bool, spaced: ^bool) -> (c: rune, ok: bool) {
	for at^ < len(text) {
		c = xml.char_next(text, at, !is_raw)
		if c == ' ' || (c >= '\t' && c <= '\r') {
			if spaced^ {
				continue
			}
			c = ' '
		}
		spaced^ = c == ' '
		return c, true
	}
	return
}

// The glyph of a letter, from the font that has it, and how large and wide it is
@(private = "file")
letter_find :: proc "contextless" (r: ^Render, s: ^State, c: rune) -> (f: ^font.Font, glyph: u32, size, step: f64) {
	f = r.d.fonts[s.family]
	number := font.glyph_find(f, c)
	if mono := r.d.fonts[.Mono]; number == 0 && mono != nil && mono.units_per_em > 0 {
		f, number = mono, font.glyph_find(mono, c)
	}
	size = s.letter / f64(f.units_per_em)
	return f, u32(number), size, f64(font.advance_units(f, number)) * size
}

@(private)
text_draw :: proc "contextless" (r: ^Render, s: ^State, text: string, is_raw: bool) {
	if f := r.d.fonts[s.family]; f == nil || s.is_out || f.units_per_em <= 0 {
		return
	}
	t := &r.text
	gap := s.gap
	if s.spread > 0 { // what is missing goes between the letters
		wide, count := f64(0), 0
		spaced := t.spaced
		for at := 0; r.work > 0; {
			c := letter_next(text, &at, is_raw, &spaced) or_break
			_, _, _, step := letter_find(r, s, c)
			wide += step
			count += 1
			charge(r, USE_WORK)
		}
		gap = (s.spread - wide) / f64(max(count, 1))
	}
	t.has_box = !t.is_measuring
	defer t.has_box = false
	for at := 0; r.work > 0; {
		c := letter_next(text, &at, is_raw, &t.spaced) or_break
		f, glyph, size, step := letter_find(r, s, c)
		charge(r, USE_WORK)
		letter_place(r, s)
		if t.is_measuring {
			t.pen.x += step + gap
			if last := &t.chunks[max(t.chunk_count, 1) - 1]; c != ' ' {
				last.wide = max(last.wide, t.pen.x - last.from)
			}
			t.low.y, t.high.y = min(t.low.y, t.pen.y - s.letter), max(t.high.y, t.pen.y + s.letter / 4)
			continue
		}
		if r.sizing.is_on && !s.is_hidden {
			sizing_cell(r, s, f, t.pen + {0, s.letter * s.drop - s.lift}, size, step)
		}
		if r.pick.is_on && !r.sizing.is_on && !r.clips {
			letter_pick(r, s, f, t.pen + {0, s.letter * s.drop - s.lift}, size, step)
		} else if !s.is_hidden && c != ' ' {
			p := &r.path
			draw.path_clear(p)
			font.glyph_path(f, glyph, p)
			corner := t.pen + {0, s.letter * s.drop - s.lift}
			lean := f64(0.2) if s.leans else 0 // our choice: 11 degrees
			for &q in p.points[:p.point_count] {
				q = corner + {(q.x + q.y * lean) * size, -q.y * size}
			}
			letter_paint(r, s)
		}
		t.pen.x += step + gap
	}
}

// There is no bold font, so its letters get a thin border of their own color. One can see through that where it lies over
// the letter, so what is not solid stays as it is.
@(private = "file")
letter_paint :: proc "contextless" (r: ^Render, s: ^State) {
	rule, stroke, line, part, dashes := s.rule, s.stroke, s.line, s.stroke_opacity, s.dash_count
	s.rule = .Non_Zero
	if s.is_bold && s.stroke.kind == .None && s.opacity * s.fill_opacity >= 1 {
		s.stroke, s.stroke_opacity, s.dash_count = s.fill, 1, 0
		s.line = {width = s.letter * 0.035, miter = 4, join = .Round} // our choice
	}
	shape_paint(r, s)
	s.rule, s.stroke, s.line, s.stroke_opacity, s.dash_count = rule, stroke, line, part, dashes
}

// -- Looks of text --

// How far below its place a text stands, as a part of the size of its letters: by the fonts that come with the system.
// https://www.w3.org/TR/SVG2/text.html#DominantBaselineProperty
@(private)
baseline_find :: proc "contextless" (value: string) -> f64 {
	switch value {
	case "middle":  return 0.26
	case "central": return 0.35
	case "hanging": return 0.73
	case "text-before-edge", "before-edge", "text-top", "top":             return 0.9
	case "text-after-edge", "after-edge", "ideographic", "text-bottom", "bottom": return -0.21
	}
	return 0
}

// https://www.w3.org/TR/SVG2/text.html#BaselineShiftProperty
@(private)
baseline_shift :: proc "contextless" (s: ^State, value: string) {
	switch value {
	case "super": s.lift += s.letter / 3
	case "sub":   s.lift -= s.letter / 5
	case:
		if v, ok := length_read(value, s.letter); ok {
			s.lift += v.number / 100 * s.letter if v.is_part else v.number
		}
	}
}

@(private)
is_bold :: proc "contextless" (value: string) -> bool {
	return value == "bold" || value == "bolder" || len(value) == 3 && value[0] >= '6' && value[0] <= '9'
}

// font: bold italic 12px/1.5 name, name. https://www.w3.org/TR/css-fonts-4/#font-prop
@(private)
font_read :: proc "contextless" (s: ^State, value: string) {
	rest := value
	next := s^
	next.is_bold, next.leans = false, false
	for rest != "" {
		word := part_take(&rest, ' ')
		if word == "" {
			continue
		}
		size := part_take(&word, '/')
		v, ok := length_read(size, s.letter)
		if ok && !(len(size) == 3 && size[1:] == "00") {
			next.letter = v.number / 100 * s.letter if v.is_part else max(v.number, 0)
			next.family = family_find(rest)
			s^ = next
			return
		}
		next.is_bold |= is_bold(size)
		next.leans |= size == "italic" || size == "oblique"
	}
}

@(private)
family_find :: proc "contextless" (names: string) -> Family {
	has :: proc "contextless" (text, part: string) -> bool {
		for at in 0 ..= len(text) - len(part) {
			if strings.starts_fold(text[at:], part) {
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