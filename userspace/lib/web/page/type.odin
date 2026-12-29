package page

import "lib:draw"
import "lib:draw/font"
import "lib:web/css"
import "lib:web/layout"

// Letters in all sizes that a page asks for, each drawn once and then kept.

@(private)
GLYPHS_MOST :: 4096 // a power of two
@(private)
GLYPH_BYTES :: 2 << 20 // our choice: for the pictures of all of them. Once it is full, all are drawn anew
@(private)
WIDTHS      :: 0x250 // the letters whose width is looked up only once: those of Europe
@(private)
STRONG      :: 40 // our choice: a letter that is drawn twice is wider by its size through this
@(private)
FACES_MOST  :: 32 // our choice: fonts at one size

@(private)
Face :: struct {
	family:  css.Family,
	strong:  bool, // from a font that is
	size:    i32,
	used:    u64,
	ascent, descent: f32,
	hints:   [css.Family]font.Hints,
	hinted:  bit_set[css.Family],
	widths:  [WIDTHS]u16, // 0xFFFF: not known yet
}

@(private)
Glyph :: struct {
	key:           u64, // 0: a free place
	at:            u32,
	left, top:     i16,
	width, height: u16,
}

Type :: struct {
	fonts, bold: [css.Family]font.Font,
	has_bold:    bit_set[css.Family],
	faces:       [FACES_MOST]Face,
	face_count:  int,
	clock:       u64,
	last:        int, // the face that was asked for last
	glyphs:      [GLYPHS_MOST]Glyph,
	glyph_count: int,
	ink:         [GLYPH_BYTES]u8,
	ink_used:    int,
	scratch:     font.Scratch,
}

@(private)
is_strong :: proc "contextless" (s: ^css.Style) -> bool {
	return s.weight >= 600
}

// Letters are only drawn in whole sizes.
@(private)
face_size :: #force_inline proc "contextless" (size: f32) -> i32 {
	return i32(clamp(size + 0.5, 4, 200))
}

// How far a font goes up and down from a baseline, in whole pixels
@(private)
reach_of :: proc "contextless" (f: ^font.Font, size: i32) -> (ascent, descent: f32) {
	m := font.metrics(f, size)
	return f32(int(m.ascent + 32) / 64), f32(int(m.descent + 32) / 64)
}

@(private)
face_of :: proc "contextless" (t: ^Type, s: ^css.Style) -> ^Face {
	size := face_size(s.size)
	strong := is_strong(s) && s.family in t.has_bold
	if last := &t.faces[t.last]; last.size == size && last.family == s.family && last.strong == strong {
		return last
	}
	t.clock += 1
	oldest := 0
	for &f, i in t.faces[:t.face_count] {
		if f.size == size && f.family == s.family && f.strong == strong {
			f.used = t.clock
			t.last = i
			return &f
		}
		if f.used < t.faces[oldest].used {
			oldest = i
		}
	}
	if t.face_count < FACES_MOST {
		oldest = t.face_count
		t.face_count += 1
	}
	f := &t.faces[oldest]
	f.family, f.strong, f.size, f.used, f.hinted = s.family, strong, size, t.clock, {}
	f.ascent, f.descent = reach_of(font_of(t, f, s.family), size)
	for &w in f.widths {
		w = 0xFFFF
	}
	t.last = oldest
	return f
}

// How much wider a letter is that is drawn twice, as there is no bold font for it
@(private)
strong_more :: #force_inline proc "contextless" (f: ^Face, s: ^css.Style) -> int {
	return int(f.size) * 64 / STRONG if is_strong(s) && !f.strong else 0
}

@(private)
font_of :: #force_inline proc "contextless" (t: ^Type, f: ^Face, which: css.Family) -> ^font.Font {
	return &t.bold[which] if f.strong && which == f.family else &t.fonts[which]
}

// What comes behind each letter, and more behind a space, in 1/64 of a pixel.
// https://www.w3.org/TR/css-text-3/#letter-spacing-property https://www.w3.org/TR/css-text-3/#word-spacing-property
@(private)
gaps_of :: #force_inline proc "contextless" (f: ^Face, s: ^css.Style) -> (letter, space: int) {
	letter = strong_more(f, s) + int(s.length[.Letter_Spacing].px * 64)
	return letter, letter + int(s.length[.Word_Spacing].px * 64)
}

@(private)
is_gap :: #force_inline proc "contextless" (c: rune) -> bool {
	return c == ' ' || c == 0xA0
}

// What a text should not have, and is seen if it does. https://www.w3.org/TR/css-text-3/#white-space-processing
@(private)
is_control :: #force_inline proc "contextless" (c: rune) -> bool {
	return c < ' ' && c != '\t' && c != '\n' && c != '\f' && c != '\r'
}

// A space that no font here has: there is nothing to see of it, not even that. The ideographic space is still shown as missing within a
// line, like the letters around it.
@(private)
is_lost_space :: proc "contextless" (t: ^Type, f: ^Face, c: rune) -> bool {
	if c < 0x1680 || !layout.is_space(c) {
		return false
	}
	_, glyph := glyph_of(t, f, c)
	return glyph == 0
}

// The font that has a letter: that with the fixed width knows more signs.
@(private)
glyph_of :: proc "contextless" (t: ^Type, f: ^Face, char: rune) -> (which: css.Family, glyph: u16) {
	if glyph = font.glyph_find(font_of(t, f, f.family), char); glyph != 0 || f.family == .Mono {
		return f.family, glyph
	}
	return .Mono, font.glyph_find(&t.fonts[.Mono], char)
}

@(private)
char_width :: proc "contextless" (t: ^Type, f: ^Face, char: rune) -> int {
	if char >= 0 && char < WIDTHS && f.widths[char] != 0xFFFF {
		return int(f.widths[char])
	}
	which, glyph := glyph_of(t, f, char)
	width := font.advance(font_of(t, f, which), glyph, f.size)
	if char >= 0 && char < WIDTHS {
		f.widths[char] = u16(clamp(width, 0, 0xFFFE))
	}
	return int(width)
}

// A size of 0 is how some pages keep a text for those who hear it.
@(private)
is_hidden :: #force_inline proc "contextless" (s: ^css.Style) -> bool {
	return s.size < 0.5
}

// How wide a text is, in 1/64 of a pixel
@(private)
text_wide :: proc "contextless" (t: ^Type, s: ^css.Style, text: string) -> (sum: int) {
	if is_hidden(s) {
		return
	}
	if s.family == .Icons {
		return int(s.size * 64) if text != "" && text[0] > ' ' else 0
	}
	f := face_of(t, s)
	letter, space := gaps_of(f, s)
	for at := 0; at < len(text); {
		c := layout.char_next(text, &at)
		if layout.is_unseen(c) {
			continue
		}
		sum += char_width(t, f, c) + (space if is_gap(c) else letter)
	}
	return
}

// The same for a part of what was drawn. A tab stands alone there, as only the line knows how wide it is.
@(private)
part_wide :: proc "contextless" (t: ^Type, s: ^css.Style, o: ^layout.Out, from, to: int) -> int {
	return int(o.w * 64) * (to - from) if o.text == "\t" else text_wide(t, s, o.text[from:to])
}

@(private)
glyph_get :: proc "contextless" (t: ^Type, f: ^Face, char: rune) -> ^Glyph {
	key := u64(f.size) << 32 | u64(f.family) << 24 | u64(char) & 0x1F_FFFF | 1 << 40 | u64(f.strong) << 41
	first := u32((key * 0x9E37_79B9_7F4A_7C15) >> 52)
	place := first
	for {
		g := &t.glyphs[place % GLYPHS_MOST]
		if g.key == key {
			return g
		}
		if g.key == 0 {
			break
		}
		place += 1
	}
	which, glyph := glyph_of(t, f, char)
	if which not_in f.hinted {
		f.hints[which] = font.hints_make(font_of(t, f, which), f.size, &t.scratch)
		f.hinted += {which}
	}
	for _ in 0 ..< 2 {
		// Lines and blocks have to meet those of the next cell, so they stay where they are.
		hints := &f.hints[which] if char < 0x2500 || char > 0x259F else nil
		p, ok := font.glyph_draw(font_of(t, f, which), glyph, f.size, hints, &t.scratch, t.ink[t.ink_used:])
		if t.glyph_count > GLYPHS_MOST / 2 || (!ok && t.ink_used > GLYPH_BYTES / 2) {
			for &g in t.glyphs {
				g.key = 0
			}
			t.glyph_count, t.ink_used = 0, 0
			place = first
			continue
		}
		g := &t.glyphs[place % GLYPHS_MOST]
		g^ = {key = key, at = u32(t.ink_used)}
		if ok {
			g.left, g.top, g.width, g.height = i16(p.left), i16(p.top), u16(p.width), u16(p.height)
			t.ink_used += len(p.pixels)
		}
		t.glyph_count += 1
		return g
	}
	return nil
}

// Draws a text whose pen begins at `x`, in 1/64 of a pixel, on the baseline `y`. One that is `turned` runs from right to
// left, and ends there.
@(private)
text_draw :: proc "contextless" (t: ^Type, to: draw.Surface, s: ^css.Style, x, y: int, text: string, color: u32, turned := false) {
	if is_hidden(s) || s.family == .Icons {
		return
	}
	f := face_of(t, s)
	pen := x
	for end := len(text); end > 0; { // Turned: from the left as well, so each letter with the signs on it by itself
		start := 0
		if turned {
			start = letter_start(text[:end])
			pen += text_wide(t, s, text[start:end])
		}
		right := pen
		if !letters_draw(t, to, s, f, &pen, y, text[start:end], color, turned) {
			return
		}
		pen = right if turned else pen
		end = start
	}
}

// Where the last letter begins, before the signs that stand on it
@(private = "file")
letter_start :: proc "contextless" (text: string) -> (at: int) {
	at = len(text)
	for at > 0 {
		at -= 1
		for at > 0 && text[at] & 0xC0 == 0x80 {
			at -= 1
		}
		place := at
		if c := layout.char_next(text, &place); !layout.hangs(c) && !layout.is_unseen(c) {
			break
		}
	}
	return
}

// Draws from the pen on, or to the left of it. False if all that follows is beyond the right side.
@(private = "file")
letters_draw :: proc "contextless" (t: ^Type, to: draw.Surface, s: ^css.Style, f: ^Face, x: ^int, y: int, text: string, color: u32, turned: bool) -> bool {
	strong, leans := is_strong(s) && !f.strong, s.word[.Font_Style] != .Normal
	letter, space := gaps_of(f, s)
	pen := x^
	defer x^ = pen
	last := 0 // Turned: how wide the letter is that a sign stands on
	for at := 0; at < len(text); {
		c := layout.char_next(text, &at)
		if layout.is_unseen(c) {
			continue
		}
		wide := char_width(t, f, c) + (space if is_gap(c) else letter)
		place := pen
		if turned {
			pen -= wide
			place = pen
			if layout.hangs(c) { // https://www.unicode.org/reports/tr9/tr9-51.html#L3
				place += last
			} else {
				last = wide
				c = layout.mirrored(c)
			}
		} else {
			pen += wide
		}
		if (c > ' ' || is_control(c)) && c != 0xA0 && !(c >= 0xE000 && c <= 0xF8FF) { // those are only in fonts of the page
			if left := place >> 6; left > to.clip.x + to.clip.w {
				return false
			} else if left > to.clip.x - 400 && !is_lost_space(t, f, c) {
				if g := glyph_get(t, f, c); g != nil && g.width > 0 {
					glyph_show(t, to, g, (place + 32) >> 6, y, color, strong, leans)
					if font.g_drawn != nil { // somebody wants to know what the page shows
						cell := draw.Rect{left, y - int(f.size), char_width(t, f, c) >> 6, int(f.size) * 5 / 4}
						ink := draw.Rect{((place + 32) >> 6) + int(g.left), y + int(g.top), int(g.width), int(g.height)}
						font.g_drawn(to, cell, c, ink, t.ink[g.at:])
					}
				}
			}
		}
	}
	return true
}

@(private)
glyph_show :: proc "contextless" (t: ^Type, to: draw.Surface, g: ^Glyph, x, y: int, color: u32, strong, leans: bool) {
	clip := to.clip
	alpha := color >> 24
	solid := color & 0xFFFFFF
	for row in 0 ..< int(g.height) {
		at := y + int(g.top) + row
		if at < clip.y || at >= clip.y + clip.h {
			continue
		}
		left := x + int(g.left)
		if leans { // a fifth of the height above the baseline
			left += (y - at) / 5
		}
		cover := t.ink[int(g.at) + row * int(g.width):][:g.width]
		for i in 0 ..< (2 if strong else 1) {
			for column in max(clip.x - left - i, 0) ..< min(int(g.width), clip.x + clip.w - left - i) {
				if part := u32(cover[column]); part != 0 {
					pixel := &to.pixels[at * to.pitch + left + i + column]
					ink := solid if alpha == 255 else draw.blend_plain(pixel^, solid, alpha)
					pixel^ = ink if part == 255 else draw.blend(pixel^, ink, part)
				}
			}
		}
	}
}
