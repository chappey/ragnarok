package page

import "lib:draw"
import "lib:math"
import "lib:web/css"
import "lib:web/layout"

// The lines at texts. https://www.w3.org/TR/css-text-decor-4/#line-decoration

// A text where it is drawn
@(private)
Written :: struct {
	o:            ^layout.Out,
	r:            draw.Rect, // its box, without the spaces at the ends of its line
	pen:          int, // where it begins, in 1/64 of a pixel
	baseline:     int,
	from, corner: [2]int, // the place on the page that is seen at `corner` of the surface
}

@(private)
LINES_ALL :: bit_set[css.Decoration; u8]{.Underline, .Overline, .Through}

@(private)
HOLES_MOST :: 128 // our choice: places in one text where a line is left out

@(private = "file")
SKIP_INK :: 64 // our choice: how solid a pixel of a letter is at least, of 255, for a line to leave it out
@(private = "file")
SKIP_ROOM_MOST :: 13 // our choice: the most room at both sides of it, else that is as wide as the line is thick

// Where a line is left out, from the left
@(private = "file")
Holes :: struct {
	all:   [HOLES_MOST][2]int, // left and right
	count: int,
}

// How far a text is above the baseline of an element around it whose lines it has
@(private = "file")
above_by :: proc "contextless" (o: ^layout.Out, s, by: ^css.Style) -> f32 {
	return s.risen - by.risen + (o.apart_up if s.apart && !by.apart else 0)
}

// How far what is drawn for a text can reach out of its box
@(private)
text_reach :: proc "contextless" (p: ^Page, o: ^layout.Out) -> (reach: f32) {
	s := &p.styles[o.style]
	if s.decoration != {} {
		number := o.style
		for _ in 0 ..< layout.LINED_MOST {
			by := &p.styles[number]
			if look := &by.look; look.lines != {} {
				far := (0 if .Thick in look.is_auto else 3 * look.thick) + (0 if .Offset in look.is_auto else abs(look.offset))
				size := look.size if by.word[.Display] == .Inline else s.root_size
				reach = max(reach, far + abs(above_by(o, s, by)) + (size if size != s.size else 0))
			}
			number = by.lined
			if number == 0 {
				break
			}
		}
	}
	if s.emphasis.shape != .None {
		like := css.emphasis_style(s)
		f := face_of(&p.type, &like)
		reach = max(reach, o.marked + f.ascent + f.descent)
	}
	if s.text_shadow.count > 0 {
		reach += shadows_find(p, s).reach
	}
	return
}

// Draws the lines of all elements around a text, the outermost first, each in its own color or all in the one that is given.
// `by` is how far away from their place.
@(private)
lines_paint :: proc "contextless" (p: ^Page, to: draw.Surface, w: ^Written, which: bit_set[css.Decoration; u8], by := [2]int{}, color := u32(0)) {
	o := w.o
	s := &p.styles[o.style]
	if s.decoration & which == {} {
		return
	}
	around: [layout.LINED_MOST]u32
	count := 0
	for number := o.style; count < len(around); {
		if p.styles[number].look.lines & which != {} {
			around[count] = number
			count += 1
		}
		number = p.styles[number].lined
		if number == 0 {
			break
		}
	}
	for i := count - 1; i >= 0; i -= 1 {
		own := &p.styles[around[i]]
		look := &own.look
		left, right := w.r.x, w.r.x + w.r.w
		if o.cut != 0 {
			left, right = cut_ends(p, w, around[i])
		}
		if left >= right {
			continue
		}
		// In whole parts of a pixel, or it would not come out the same for each of the texts beside each other
		base_y := math.floor((o.y + o.baseline + above_by(o, s, own)) * 64 + 0.5) / 64
		base := at_pixel(base_y, w.from.y, w.corner.y) + by.y
		size := look.size if own.word[.Display] == .Inline else s.root_size
		letters := size * own.own.size if .Size in own.own.has else size // what the page does not say goes by these
		usual := max(int(letters / 14), 1)
		thick := usual if .Thick in look.is_auto else max(int(look.thick), 1) // which goes down to a whole pixel
		scroll := w.from.x - w.corner.x - by.x // so that the pieces of a pattern under one text and the next go on
		for line in look.lines & which {
			y: int
			switch line {
			case .Underline: y = base + (max(int(letters / 10), 1) if .Offset in look.is_auto else int(math.floor(look.offset + 0.5)))
			case .Through:   y = base - int(letters * 0.28) - (0 if .Thick in look.is_auto else thick / 2)
			case .Overline: // it grows away from the text
				y = base - ascent_of(p, own, size) - max(thick - usual, 0)
				y -= 2 * thick if look.style == .Wavy else 0
			}
			band := [2]int{y, y + thick}
			#partial switch look.style {
			case .Double: band = {y - 2 * thick, y + thick} if line == .Overline else {y, y + 3 * thick}
			case .Wavy:   band.y = y + 3 * thick
			}
			holes: Holes
			holes_find(p, w, s, line, band - by.y, thick, &holes)
			ink := color if color != 0 else look.color
			at := left + by.x
			for hole in holes.all[:holes.count] {
				line_paint(to, at, min(hole[0] + by.x, right + by.x), look.style, line, y, thick, scroll, ink)
				at = max(at, hole[1] + by.x)
			}
			line_paint(to, at, right + by.x, look.style, line, y, thick, scroll, ink)
		}
	}
}

// How far the font of an element goes up at some size
@(private = "file")
ascent_of :: proc "contextless" (p: ^Page, s: ^css.Style, size: f32) -> int {
	if s.size == size {
		return int(face_of(&p.type, s).ascent)
	}
	like := s^
	like.size = size
	return int(face_of(&p.type, &like).ascent)
}

// Where the lines of an element begin and end at a text if it has a text-decoration-inset. Beyond the first and the last text that it
// has in the line, they go on as far as that says.
@(private = "file")
cut_ends :: proc "contextless" (p: ^Page, w: ^Written, style: u32) -> (left, right: int) {
	NEAR :: 0.01
	o := w.o
	l := &p.l
	for &cut in l.cuts[o.cut:l.cut_count] {
		if cut.line != o.cut {
			break
		}
		if cut.style != style {
			continue
		}
		x0, x1 := o.x + o.plain[0] - o.gap_x, o.x + o.w - o.plain[1] - o.gap_x
		from := cut.from if x0 <= cut.x0 + NEAR else max(x0, cut.from)
		to := cut.to if x1 >= cut.x1 - NEAR else min(x1, cut.to)
		if from >= to {
			return
		}
		return at_pixel(o.gap_x + from, w.from.x, w.corner.x), at_pixel(o.gap_x + to, w.from.x, w.corner.x)
	}
	return w.r.x, w.r.x + w.r.w
}

/*
Finds where a line is left out: at spaces if the page wants that, and where letters cross the rows of `band`.
https://www.w3.org/TR/css-text-decor-4/#text-decoration-skip-ink-property
*/
@(private = "file")
holes_find :: proc "contextless" (p: ^Page, w: ^Written, s: ^css.Style, line: css.Decoration, band: [2]int, thick: int, holes: ^Holes) {
	by_ink := .Ink in s.skips && line != .Through
	if !by_ink && .Spaces not_in s.skips || is_hidden(s) || s.family == .Icons {
		return
	}
	t := &p.type
	how := writing_of(t, s)
	f := how.face
	if by_ink && .Spaces not_in s.skips && (band[0] > w.baseline + int(f.size) || band[1] < w.baseline - 2 * int(f.size)) {
		return
	}
	strong, leans := is_doubled(f, s), is_leaning(s)
	room := min(thick, SKIP_ROOM_MOST)
	turned := w.o.turned
	pen := w.pen + (text_wide(t, s, w.o.text) if turned else 0)
	last := 0 // as in letters_draw
	for at := 0; at < len(w.o.text); {
		c := layout.char_next(w.o.text, &at)
		if layout.is_unseen(c) {
			continue
		}
		shown := letter_of(t, &how, c)
		wide := shown.wide
		place := pen
		if turned {
			pen -= wide
			place = pen
			if layout.hangs(c) {
				place += last
			} else {
				last = wide
				shown.char = layout.mirrored(shown.char)
			}
		} else {
			pen += wide
		}
		if layout.is_space(c) || c == 0x3000 {
			if .Spaces in s.skips {
				hole_add(holes, (place + 32) >> 6, (place + wide + 32) >> 6)
			}
			continue
		}
		if !by_ink || c < ' ' || c >= 0xE000 && c <= 0xF8FF || is_ideograph(c) && .Ideographs not_in s.skips {
			continue
		}
		for i in 0 ..< shown.count {
			char := letter_part(&shown, shown.count - 1 - i if turned else i)
			x := (place + 32) >> 6
			place += shown.gap + char_width(t, shown.face, char)
			g := glyph_get(t, shown.face, char)
			if g == nil || g.width == 0 {
				continue
			}
			left, right := max(int), min(int)
			top := w.baseline + int(g.top)
			for row in max(band[0] - top, 0) ..< min(band[1] - top, int(g.height)) {
				lean := (w.baseline - top - row) / 5 if leans else 0
				for cover, column in t.ink[int(g.at) + row * int(g.width):][:g.width] {
					if cover >= SKIP_INK {
						left, right = min(left, column + lean), max(right, column + lean + (2 if strong else 1))
					}
				}
			}
			if left < right {
				x += int(g.left)
				hole_add(holes, x + left - room, x + right + room)
			}
		}
	}
}

// The signs of East Asia, which often reach below the baseline
@(private = "file")
is_ideograph :: proc "contextless" (c: rune) -> bool {
	return c >= 0x2E80 && c <= 0xD7FF || c >= 0xF900 && c <= 0xFAFF || c >= 0xFF00 && c <= 0xFFEF || c >= 0x20000
}

@(private = "file")
hole_add :: proc "contextless" (holes: ^Holes, left, right: int) {
	if holes.count == len(holes.all) {
		return
	}
	at := holes.count
	for at > 0 && holes.all[at - 1][0] > left {
		holes.all[at] = holes.all[at - 1]
		at -= 1
	}
	holes.all[at] = {left, right}
	holes.count += 1
}

// Draws one piece of a line, whose upper side is at `y`.
@(private = "file")
line_paint :: proc "contextless" (to: draw.Surface, left, right: int, style: css.Line_Style, line: css.Decoration, y, thick, scroll: int, color: u32) {
	if left >= right {
		return
	}
	wide := right - left
	switch style {
	case .Solid: fill(to, {left, y, wide, thick}, color)
	case .Double:
		fill(to, {left, y, wide, thick}, color)
		fill(to, {left, y - 2 * thick if line == .Overline else y + 2 * thick, wide, thick}, color)
	case .Dotted, .Dashed:
		step := thick * (2 if style == .Dotted else 5)
		on := thick * (1 if style == .Dotted else 3)
		seen := draw.intersect({left, y, wide, thick}, to.clip)
		for at := seen.x - (seen.x + scroll) %% step; at < seen.x + seen.w && seen.h > 0; at += step {
			fill(to, draw.intersect(seen, {at, y, on, thick}), color)
		}
	case .Wavy: wave_paint(to, {left, y, wide, 3 * thick}, thick, scroll, color)
	}
}

// A wave of that thickness, three times as high
@(private = "file")
wave_paint :: proc "contextless" (to: draw.Surface, r: draw.Rect, thick, scroll: int, color: u32) {
	seen := draw.intersect(r, to.clip)
	half := f32(thick) / 2
	turn := math.TAU / f32(6 * thick)
	for x in seen.x ..< seen.x + seen.w {
		sine, cosine := math.sincos((f32((x + scroll) %% (6 * thick)) + 0.5) * turn)
		middle := f32(r.y) + 3 * half + sine * f32(thick)
		slope := cosine * f32(thick) * turn
		tall := half * math.sqrt(1 + slope * slope) // where it is steep, more of it is above each other
		for y in seen.y ..< seen.y + seen.h {
			part := clamp(tall + 0.5 - abs(f32(y) + 0.5 - middle), 0, 1)
			pixel := &to.pixels[y * to.pitch + x]
			pixel^ = draw.blend_plain(pixel^, color & 0xFFFFFF, u32(part * f32(color >> 24) + 0.5))
		}
	}
}
