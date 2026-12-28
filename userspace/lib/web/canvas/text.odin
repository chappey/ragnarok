#+vet !unused-procedures
package canvas

import "lib:draw"
import "lib:draw/font"
import "lib:web/css"
import "lib:web/layout"

// Text as outlines, letter by letter from left to right. https://html.spec.whatwg.org/multipage/canvas.html#text-preparation-algorithm

Font :: struct {
	size:      f64, // pixels
	family:    css.Family,
	is_bold:   bool,
	is_italic: bool,
}

FONT_USUAL :: Font{size = 10, family = .Sans}

// The fonts of the page
Fonts :: struct {
	regular, bold: ^[css.Family]font.Font,
	has_bold:      bit_set[css.Family],
}

// `italic bold 12px/1.5 name, name`. https://www.w3.org/TR/css-fonts-4/#font-prop
font_parse :: proc "contextless" (text: string) -> (f: Font, ok: bool) {
	f = {family = .Serif}
	at := 0
	for {
		for at < len(text) && is_blank(text[at]) {
			at += 1
		}
		from := at
		for at < len(text) && !is_blank(text[at]) {
			at += 1
		}
		word := text[from:at]
		if word == "" {
			return
		}
		if word[0] == '.' || word[0] >= '0' && word[0] <= '9' {
			number, count := number_read(word)
			unit := word[count:]
			for c, i in transmute([]u8)unit {
				if c == '/' {
					unit = unit[:i]
					break
				}
			}
			switch unit {
			case "": // a weight
				f.is_bold = number >= 600
				continue
			case "px":        f.size = number
			case "pt":        f.size = number * 4 / 3
			case "em", "rem": f.size = number * 16
			case "%":         f.size = number * 0.16
			case: return
			}
			break
		}
		switch word {
		case "italic", "oblique": f.is_italic = true
		case "bold", "bolder":    f.is_bold = true
		}
	}
	// The first name that leads to one of ours
	names := text[at:]
	for names != "" {
		end := 0
		for end < len(names) && names[end] != ',' {
			end += 1
		}
		if family, known := css.family_named(names[:end]); known {
			f.family = family
			return f, true
		}
		ok ||= end > 0
		names = names[min(end + 1, len(names)):]
	}
	return
}

@(private)
is_blank :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c >= '\t' && c <= '\r'
}

@(private)
number_read :: proc "contextless" (text: string) -> (number: f64, count: int) {
	part := f64(0)
	for c in transmute([]u8)text {
		switch {
		case c == '.' && part == 0: part = 1
		case c >= '0' && c <= '9':
			number = number * 10 + f64(c - '0')
			part *= 10
		case: return number / max(part, 1), count
		}
		count += 1
	}
	return number / max(part, 1), count
}

// The next letter. It comes from the font with the fixed width if the other one does not have it, as that knows more signs.
@(private)
letter_next :: proc "contextless" (fs: ^Fonts, f: ^Font, text: string, at: ^int) -> (from: ^font.Font, glyph: u16, scale, step: f64) {
	c := layout.char_next(text, at)
	if is_blank(u8(c)) && c < 128 {
		c = ' '
	}
	from = &fs.bold[f.family] if f.is_bold && f.family in fs.has_bold else &fs.regular[f.family]
	glyph = font.glyph_find(from, c)
	if glyph == 0 && f.family != .Mono {
		from = &fs.regular[.Mono]
		glyph = font.glyph_find(from, c)
	}
	scale = f.size / f64(max(from.units_per_em, 1))
	return from, glyph, scale, f64(font.advance_units(from, glyph)) * scale
}

text_width :: proc "contextless" (fs: ^Fonts, f: ^Font, text: string) -> (width: f64) {
	for at := 0; at < len(text); {
		_, _, _, step := letter_next(fs, f, text, &at)
		width += step
	}
	return
}

// How far the letters of a font reach up and down from the line that they stand on
text_reach :: proc "contextless" (fs: ^Fonts, f: ^Font) -> (up, down: f64) {
	from := &fs.regular[f.family]
	scale := f.size / f64(max(from.units_per_em, 1))
	return f64(from.ascent) * scale, f64(from.descent) * scale
}

/*
Draws a line of text that begins at (x, y), filled or with a stroke. `p` is only used for this. A text that does not fit into it
is drawn in parts.
*/
text_draw :: proc "contextless" (b: ^Brush, p: ^draw.Path, fs: ^Fonts, f: ^Font, text: string, x, y: f64, m: draw.Mat2D, s: ^draw.Stroke = nil) {
	show :: proc "contextless" (b: ^Brush, p: ^draw.Path, f: ^Font, m: draw.Mat2D, s: ^draw.Stroke, is_thin: bool) {
		if s != nil {
			stroke(b, p, m, s)
			return
		}
		fill(b, p, m, .Non_Zero)
		if is_thin && b.paint.alpha == 255 && b.mode == .Source_Over { // there is no bold font, so the letters get a border
			more := draw.Stroke{width = f.size * 0.035, join = .Round} // our choice, as in lib:draw/svg
			stroke(b, p, m, &more)
		}
	}
	is_thin := f.is_bold && f.family not_in fs.has_bold
	lean := 0.2 if f.is_italic else 0 // our choice: 11 degrees
	pen := x
	draw.path_clear(p)
	for at := 0; at < len(text); {
		from, glyph, scale, step := letter_next(fs, f, text, &at)
		first, ops := p.point_count, p.op_count
		font.glyph_path(from, u32(glyph), p)
		if p.error != .None && ops > 0 { // all before this one, which begins the next part
			p.op_count, p.point_count = ops, first
			show(b, p, f, m, s, is_thin)
			draw.path_clear(p)
			first = 0
			font.glyph_path(from, u32(glyph), p)
		}
		for &q in p.points[first:p.point_count] {
			q = {pen + (q.x + q.y * lean) * scale, y - q.y * scale}
		}
		pen += step
	}
	show(b, p, f, m, s, is_thin)
}
