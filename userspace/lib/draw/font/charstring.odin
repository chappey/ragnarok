#+vet !unused-procedures
package font

import "lib:draw"
import "lib:math"

/*
Type 2 charstrings: small programs for a stack machine that draw a glyph. The hints in them are skipped. Sections are
those of Adobe Technical Note #5177, "The Type 2 Charstring Format", 16 March 2000. Services 15.9
*/
// [doc:services/15#15]

@(private)
STACK_MOST :: 48 // these three from appendix B
@(private)
NEST_MOST :: 10
@(private)
TRANSIENT_MOST :: 32
@(private)
STEPS_MOST :: 1 << 18 // our choice: operators and numbers of one glyph, with all its subroutines

@(private)
Charstring :: struct {
	path:      ^draw.Path,
	at:        [2]f64,
	stack:     [STACK_MOST]f64,
	count:     int,
	transient: [TRANSIENT_MOST]f64,
	stems:     int,
	width:     f64,
	has_width: bool, // or it is known that there is none
	is_open:   bool,
	steps:     int,
	seed:      u32,
}

@(private)
Charstring_Place :: struct {
	data: []u8,
	at:   int,
}

// Adds the outline to a path, in font units.
@(private)
cff_path :: proc "contextless" (c: ^Cff, glyph: u32, path: ^draw.Path) -> (width: f64, error: Outline_Error) {
	if glyph >= c.glyphs {
		return 0, .No_Glyph
	}
	if !cff_font_choose(c, glyph) {
		return 0, .Damaged
	}
	s := Charstring{path = path, width = c.private.default_width, seed = 1}
	error = charstring_run(c, &s, glyph, false)
	if s.is_open {
		draw.path_close(path)
	}
	return s.width, .Too_Complex if error == .None && path.error != .None else error
}

@(private)
charstring_run :: proc "contextless" (c: ^Cff, s: ^Charstring, glyph: u32, is_part: bool) -> Outline_Error {
	calls: [NEST_MOST + 1]Charstring_Place
	data, found := cff_object(&c.charstrings, int(glyph))
	if !found {
		return .Damaged
	}
	calls[0].data = data
	depth := 0
	for {
		place := &calls[depth]
		if place.at >= len(place.data) { // a font may leave out the last return or endchar
			if depth == 0 {
				return .None
			}
			depth -= 1
			continue
		}
		s.steps += 1
		if s.steps > STEPS_MOST {
			return .Too_Complex
		}
		b := int(place.data[place.at])
		place.at += 1
		if b >= 32 || b == 28 { // section 3.2
			value: f64
			switch {
			case b == 28:
				value = f64(get_i16(place.data, place.at))
				place.at += 2
			case b <= 246:
				value = f64(b - 139)
			case b <= 250:
				value = f64((b - 247) * 256 + int(get_u8(place.data, place.at)) + 108)
				place.at += 1
			case b <= 254:
				value = f64(-(b - 251) * 256 - int(get_u8(place.data, place.at)) - 108)
				place.at += 1
			case:
				value = f64(i32(get_u32(place.data, place.at))) / 65536
				place.at += 4
			}
			if s.count == STACK_MOST {
				return .Damaged
			}
			s.stack[s.count] = value
			s.count += 1
			continue
		}

		switch b {
		case 10, 29: // callsubr, callgsubr. Section 4.7
			subrs := &c.private.subrs if b == 10 else &c.global_subrs
			if s.count == 0 || depth == NEST_MOST {
				return .Damaged
			}
			s.count -= 1
			bias := 107 if subrs.count < 1240 else 1131 if subrs.count < 33900 else 32768
			depth += 1
			calls[depth].at = 0
			calls[depth].data, found = cff_object(subrs, bias + charstring_int(s.stack[s.count]))
			if !found {
				return .Damaged
			}
		case 11: // return
			if depth == 0 {
				return .Damaged
			}
			depth -= 1
		case 14: // endchar
			if s.count == 1 || s.count == 5 {
				width_take(c, s, true)
			}
			if s.count >= 4 && !is_part {
				return charstring_accent(c, s)
			}
			return .None
		case 1, 3, 18, 23: // hstem, vstem, hstemhm, vstemhm
			width_take(c, s, s.count % 2 == 1)
			s.stems += s.count / 2
			s.count = 0
		case 19, 20: // hintmask, cntrmask: a bit for each stem, and a vstem before them may be left out
			width_take(c, s, s.count % 2 == 1)
			s.stems += s.count / 2
			s.count = 0
			place.at += (s.stems + 7) / 8
		case 12:
			b = int(get_u8(place.data, place.at))
			place.at += 1
			if b >= 34 && b <= 37 {
				flex_draw(s, b)
				s.count = 0
			} else if !charstring_compute(s, b) {
				return .Damaged
			}
		case:
			charstring_draw(c, s, b)
			s.count = 0
		}
	}
}

// An accented letter, of two glyphs with codes of the StandardEncoding. Appendix C
@(private)
charstring_accent :: proc "contextless" (c: ^Cff, s: ^Charstring) -> Outline_Error {
	from := s.count - 4
	move := [2]f64{s.stack[from], s.stack[from + 1]}
	codes := [2]f64{s.stack[from + 2], s.stack[from + 3]}
	for code, i in codes {
		if !(code >= 0 && code < 256) || c.is_cid {
			return .Damaged
		}
		glyph, ok := cff_sid_glyph(c, cff_encoding_sid(g_encoding_standard[:], u8(code)))
		if !ok {
			return .Damaged
		}
		if s.is_open {
			draw.path_close(s.path)
		}
		s.is_open, s.count, s.stems = false, 0, 0
		s.at = move if i == 1 else 0
		// The widths of the two do not count.
		width := s.width
		s.has_width = false
		charstring_run(c, s, glyph, true) or_return
		s.width, s.has_width = width, true
	}
	return .None
}

@(private)
charstring_int :: proc "contextless" (value: f64) -> int {
	return int(value) if value > -1e6 && value < 1e6 else -1 << 20
}

// Before the operands of the first operator that empties the stack, there may be a width. Section 3.1
@(private)
width_take :: proc "contextless" (c: ^Cff, s: ^Charstring, there: bool) {
	if there && s.count > 0 {
		if !s.has_width {
			s.width = c.private.nominal_width + s.stack[0]
		}
		copy(s.stack[:], s.stack[1:s.count])
		s.count -= 1
	}
	s.has_width = true
}

// -- Drawing, section 4.1 --

@(private)
pen_move :: proc "contextless" (s: ^Charstring, dx, dy: f64) {
	if s.is_open {
		draw.path_close(s.path)
	}
	s.at += {dx, dy}
	s.is_open = true
	draw.move_to(s.path, s.at.x, s.at.y)
}

@(private)
pen_open :: proc "contextless" (s: ^Charstring) {
	if !s.is_open { // damaged, but there is a place to begin at
		pen_move(s, 0, 0)
	}
}

@(private)
pen_line :: proc "contextless" (s: ^Charstring, dx, dy: f64) {
	pen_open(s)
	s.at += {dx, dy}
	draw.line_to(s.path, s.at.x, s.at.y)
}

@(private)
pen_curve :: proc "contextless" (s: ^Charstring, ax, ay, bx, by, cx, cy: f64) {
	pen_open(s)
	a := s.at + {ax, ay}
	b := a + {bx, by}
	s.at = b + {cx, cy}
	draw.cubic_to(s.path, a.x, a.y, b.x, b.y, s.at.x, s.at.y)
}

// Operands that do not come out even are left over.
@(private)
charstring_draw :: proc "contextless" (c: ^Cff, s: ^Charstring, operator: int) {
	switch operator {
	case 21: width_take(c, s, s.count > 2)
	case 4, 22: width_take(c, s, s.count > 1)
	}
	v := s.stack[:s.count]
	switch operator {
	case 21: // rmoveto
		if len(v) >= 2 {
			pen_move(s, v[0], v[1])
		}
	case 22: // hmoveto
		if len(v) >= 1 {
			pen_move(s, v[0], 0)
		}
	case 4: // vmoveto
		if len(v) >= 1 {
			pen_move(s, 0, v[0])
		}
	case 5: // rlineto
		for ; len(v) >= 2; v = v[2:] {
			pen_line(s, v[0], v[1])
		}
	case 6, 7: // hlineto, vlineto: by turns
		level := operator == 6
		for d in v {
			pen_line(s, d if level else 0, 0 if level else d)
			level = !level
		}
	case 8, 24: // rrcurveto, rcurveline
		for ; len(v) >= 6; v = v[6:] {
			pen_curve(s, v[0], v[1], v[2], v[3], v[4], v[5])
		}
		if operator == 24 && len(v) >= 2 {
			pen_line(s, v[0], v[1])
		}
	case 25: // rlinecurve
		for ; len(v) >= 8; v = v[2:] {
			pen_line(s, v[0], v[1])
		}
		if len(v) >= 6 {
			pen_curve(s, v[0], v[1], v[2], v[3], v[4], v[5])
		}
	case 26, 27: // vvcurveto, hhcurveto: begin and end upright, or level
		aside := f64(0)
		if len(v) % 4 == 1 {
			aside = v[0]
			v = v[1:]
		}
		for ; len(v) >= 4; v = v[4:] {
			if operator == 26 {
				pen_curve(s, aside, v[0], v[1], v[2], 0, v[3])
			} else {
				pen_curve(s, v[0], aside, v[1], v[2], v[3], 0)
			}
			aside = 0
		}
	case 30, 31: // vhcurveto, hvcurveto: by turns
		level := operator == 31
		for ; len(v) >= 4; v = v[4:] {
			last := v[4] if len(v) == 5 else 0
			if level {
				pen_curve(s, v[0], 0, v[1], v[2], last, v[3])
			} else {
				pen_curve(s, 0, v[0], v[1], v[2], v[3], last)
			}
			level = !level
		}
	}
}

// Two curves that are nearly a line. They are always drawn as curves.
@(private)
flex_draw :: proc "contextless" (s: ^Charstring, operator: int) {
	v := &s.stack
	switch {
	case operator == 35 && s.count >= 12: // flex
		pen_curve(s, v[0], v[1], v[2], v[3], v[4], v[5])
		pen_curve(s, v[6], v[7], v[8], v[9], v[10], v[11])
	case operator == 34 && s.count >= 7: // hflex
		pen_curve(s, v[0], 0, v[1], v[2], v[3], 0)
		pen_curve(s, v[4], 0, v[5], -v[2], v[6], 0)
	case operator == 36 && s.count >= 9: // hflex1
		pen_curve(s, v[0], v[1], v[2], v[3], v[4], 0)
		pen_curve(s, v[5], 0, v[6], v[7], v[8], -(v[1] + v[3] + v[7]))
	case operator == 37 && s.count >= 11: // flex1
		dx, dy := v[0] + v[2] + v[4] + v[6] + v[8], v[1] + v[3] + v[5] + v[7] + v[9]
		pen_curve(s, v[0], v[1], v[2], v[3], v[4], v[5])
		if abs(dx) > abs(dy) {
			pen_curve(s, v[6], v[7], v[8], v[9], v[10], -dy)
		} else {
			pen_curve(s, v[6], v[7], v[8], v[9], -dx, v[10])
		}
	}
}

// -- Arithmetic, storage, and conditions, sections 4.4 to 4.6 --

// False if the stack does not have what it takes.
@(private)
charstring_compute :: proc "contextless" (s: ^Charstring, operator: int) -> bool {
	take, give: int
	switch operator {
	case 0:                                return true // dotsection. Appendix C
	case 3, 4, 10, 11, 12, 15, 24:         take, give = 2, 1
	case 5, 9, 14, 21, 26:                 take, give = 1, 1
	case 18:                               take = 1
	case 20:                               take = 2
	case 22:                               take, give = 4, 1
	case 23:                               give = 1
	case 27:                               take, give = 1, 2
	case 28:                               take, give = 2, 2
	case 29:                               take, give = 1, 1
	case 30:                               return stack_roll(s)
	case:
		s.count = 0 // reserved
		return true
	}
	if s.count < take || s.count - take + give > STACK_MOST {
		return false
	}
	base := s.count - take
	a, b: f64
	if take >= 1 {
		a = s.stack[base]
	}
	if take >= 2 {
		b = s.stack[base + 1]
	}
	r: f64
	switch operator {
	case 3:  r = 1 if a != 0 && b != 0 else 0 // and
	case 4:  r = 1 if a != 0 || b != 0 else 0 // or
	case 5:  r = 1 if a == 0 else 0 // not
	case 9:  r = abs(a)
	case 10: r = a + b
	case 11: r = a - b
	case 12: r = a / b if b != 0 else 0
	case 14: r = -a
	case 15: r = 1 if a == b else 0 // eq
	case 20: // put
		if b >= 0 && b < TRANSIENT_MOST {
			s.transient[int(b)] = a
		}
	case 21: r = s.transient[int(a)] if a >= 0 && a < TRANSIENT_MOST else 0 // get
	case 22: r = a if s.stack[base + 2] <= s.stack[base + 3] else b // ifelse
	case 23: // random: above 0, and up to 1. The same glyph always looks the same
		s.seed = s.seed * 1664525 + 1013904223
		r = f64(s.seed >> 16 + 1) / 65536
	case 24: r = a * b
	case 26: r = math.sqrt(max(a, 0))
	case 27: // dup
		s.stack[base + 1] = a
		r = a
	case 28: // exch
		s.stack[base + 1] = a
		r = b
	case 29: // index
		i := max(charstring_int(a), 0)
		if i >= base {
			return false
		}
		r = s.stack[base - 1 - i]
	}
	if give > 0 {
		s.stack[base] = r
	}
	s.count = base + give
	return true
}

@(private)
stack_roll :: proc "contextless" (s: ^Charstring) -> bool {
	if s.count < 2 {
		return false
	}
	s.count -= 2
	n, by := charstring_int(s.stack[s.count]), charstring_int(s.stack[s.count + 1])
	if n < 0 || n > s.count {
		return false
	}
	if n == 0 {
		return true
	}
	part := s.stack[s.count - n:s.count]
	was: [STACK_MOST]f64
	copy(was[:], part)
	for v, i in was[:n] {
		part[(i + by %% n) % n] = v
	}
	return true
}