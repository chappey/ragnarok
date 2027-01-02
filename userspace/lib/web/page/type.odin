package page

import "lib:draw"
import "lib:draw/font"
import "lib:math"
import "lib:text/unicode"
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
@(private = "file")
CAPITAL     :: 0.7 // our choice: how large a small capital is for its font
@(private = "file")
POSITIONED  :: 0.65 // our choice, like both below: how large a letter is that stands lower or higher
@(private = "file")
RAISED      :: 0.35 // how much higher, for the size of its font
@(private = "file")
LOWERED     :: 0.15

@(private)
Face :: struct {
	family:  css.Family,
	strong:  bool, // from a font that is
	size:    i32,
	used:    u64,
	ascent, descent: f32,
	said:    Reach_Said,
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
	is_own:      bit_set[css.Family], // where a font of the page is in place of ours
	faces:       [FACES_MOST]Face,
	face_count:  int,
	clock:       u64,
	last:        int, // the face that was asked for last
	glyphs:      [GLYPHS_MOST]Glyph,
	glyph_count: int,
	ink:         [GLYPH_BYTES]u8,
	ink_used:    int,
	scratch:     font.Scratch,
	sheets:      ^css.Sheets, // for what a page says of its fonts
}

@(private)
is_strong :: proc "contextless" (s: ^css.Style) -> bool {
	return css.letters_weight(s) >= 600
}

// Whether a font that is not strong is made so
@(private)
is_made_strong :: proc "contextless" (s: ^css.Style) -> bool {
	return is_strong(s) && s.word[.Synthesis_Weight] != .None
}

// Letters are only drawn in whole sizes.
@(private)
face_size :: #force_inline proc "contextless" (size: f32) -> i32 {
	return i32(clamp(size + 0.5, 4, 200))
}

// How far a page says that a font goes up and down, in pixels, or -1 where it says nothing
@(private)
Reach_Said :: [2]f32

@(private)
reach_said :: proc "contextless" (own: ^css.Own_Font, size: f32) -> Reach_Said {
	return {own.ascent * size if .Ascent in own.has else -1, own.descent * size if .Descent in own.has else -1}
}

// How far a font goes up and down from a baseline, in whole pixels
@(private)
reach_of :: proc "contextless" (f: ^font.Font, size: i32, said: Reach_Said) -> (ascent, descent: f32) {
	m := font.metrics(f, size)
	ascent, descent = f32(int(m.ascent + 32) / 64), f32(int(m.descent + 32) / 64)
	if said[0] >= 0 {
		ascent = f32(int(said[0] + 0.5))
	}
	if said[1] >= 0 {
		descent = f32(int(said[1] + 0.5))
	}
	return
}

// Ours are as strong as 400 and 700, of which the latter is nearer to all above 500.
// https://www.w3.org/TR/css-fonts-4/#font-style-matching
@(private)
face_of :: proc "contextless" (t: ^Type, s: ^css.Style) -> ^Face {
	size := css.letters_size(s)
	strong := s.own.look == .Bold || s.own.look == .Any && css.letters_weight(s) > 500 || s.own.look == .Alone && is_made_strong(s)
	return face_at(t, s.family, face_size(size), strong && s.family in t.has_bold, reach_said(&s.own, size))
}

// The one that was asked for last is never the next to make room.
@(private = "file")
face_at :: proc "contextless" (t: ^Type, family: css.Family, size: i32, strong: bool, said: Reach_Said) -> ^Face {
	if last := &t.faces[t.last]; last.size == size && last.family == family && last.strong == strong && last.said == said {
		return last
	}
	t.clock += 1
	oldest := 0
	for &f, i in t.faces[:t.face_count] {
		if f.size == size && f.family == family && f.strong == strong && f.said == said {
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
	f.family, f.strong, f.size, f.used, f.hinted = family, strong, size, t.clock, {}
	f.said = said
	f.ascent, f.descent = reach_of(font_of(t, f, family), size, said)
	for &w in f.widths {
		w = 0xFFFF
	}
	t.last = oldest
	return f
}

// Whether letters are drawn twice, as there is no bold font for them. A page can only forbid it for a font of its own: that there is
// none of a fixed width is our lack, and bold text would look like all other. https://www.w3.org/TR/css-fonts-4/#font-synthesis-weight
@(private)
is_doubled :: proc "contextless" (f: ^Face, s: ^css.Style) -> bool {
	switch s.own.look {
	case .Any:
	case .Alone:    return is_made_strong(s) && !f.strong
	case .Regular:  return is_made_strong(s)
	case .As_It_Is: return false
	case .Bold:     return !f.strong
	}
	return is_strong(s) && !f.strong
}

@(private)
LEAN_ONE :: 1024

// How far letters are moved to the right for each row above the baseline, in 1/LEAN_ONE of a pixel, as no font here leans by itself.
// https://www.w3.org/TR/css-fonts-4/#font-synthesis-style
@(private)
lean_of :: proc "contextless" (s: ^css.Style) -> int {
	STEEPEST :: 80 // our choice: of 90 degrees nothing would be left to see
	style, made := s.word[.Font_Style], s.word[.Synthesis_Style]
	if !s.own.has_lean && (style == .Normal || made == .None || style == .Italic && made == .Oblique_Only) {
		return 0
	}
	degrees := s.own.lean if s.own.has_lean else s.lean if style == .Oblique else css.LEAN_USUAL
	return int(math.round(math.tan(clamp(degrees, -STEEPEST, STEEPEST) * math.PI / 180) * LEAN_ONE))
}

// How much wider a letter is that is drawn twice
@(private)
strong_more :: #force_inline proc "contextless" (f: ^Face, s: ^css.Style) -> int {
	return int(f.size) * 64 / STRONG if is_doubled(f, s) else 0
}

// How a text is written. No font here has small capitals, so they are made from larger ones.
// https://www.w3.org/TR/css-fonts-4/#font-variant-caps-prop Nor has one letters that stand lower or higher, so all of such a text is
// made smaller and moved. https://www.w3.org/TR/css-fonts-4/#font-variant-position-prop
@(private)
Writing :: struct {
	face:    ^Face, // of its letters. That of the line is face_of
	capital: ^Face, // for those, or nil if there are none
	caps:    css.Word, // which letters are such ones
	rest:    ^Face, // for letters that the font of the page is not for, or nil if those look the same
	part:    u8, // which those are, for css.font_has
	letter, space, capital_gap: int, // what comes behind each of them
	raise:   int, // how many pixels above the baseline of the line it stands
}

// One letter of it
@(private)
Letter :: struct {
	face:  ^Face,
	char:  rune, // what stands for it
	more:  [2]rune, // and behind that, if it takes several
	count: int, // of all those. 0: there is nothing to see of it, and it takes no room
	gap:   int, // what comes behind all of it
	apart: int, // what comes between those that stand for it
	wide:  int, // all of it, with both
}

// One of those that stand for it
@(private)
letter_part :: #force_inline proc "contextless" (l: ^Letter, i: int) -> rune {
	return l.char if i == 0 else l.more[i - 1]
}

@(private)
writing_of :: proc "contextless" (t: ^Type, s: ^css.Style) -> (w: Writing) {
	w.face, w.caps = face_of(t, s), s.word[.Font_Caps]
	part := f32(1) // how large its letters are for those of other texts
	if position := s.word[.Font_Position]; position != .Normal && s.word[.Synthesis_Position] != .None {
		part = POSITIONED
		w.raise = int(math.round(css.letters_size(s) * (RAISED if position == .Super else -LOWERED)))
		w.face = face_at(t, s.family, face_size(css.letters_size(s) * part), w.face.strong, w.face.said)
	}
	w.letter, w.space = gaps_of(w.face, s)
	if w.caps != .Normal && w.caps != .Titling_Caps && s.word[.Synthesis_Caps] != .None {
		w.capital = face_at(t, s.family, face_size(css.letters_size(s) * part * CAPITAL), w.face.strong, w.face.said)
		w.capital_gap, _ = gaps_of(w.capital, s)
	}
	if css.has_rest(s) {
		w.rest = face_at(t, s.own.behind, face_size(s.size * s.own.rest * part), w.face.strong && s.own.behind in t.has_bold, {-1, -1})
		w.part = s.own.part
	}
	return
}

// Reads the next letter of a text, with the signs on it if there is a single character for all of them. `c` is that one.
@(private)
letter_next :: #force_inline proc "contextless" (t: ^Type, w: ^Writing, text: string, at: ^int) -> (c: rune, l: Letter) {
	c = layout.char_next(text, at)
	if c >= 0x34F && is_ignored(c) {
		return
	}
	if at^ < len(text) && text[at^] >= 0xCC { // U+0300, before which nothing stands on a letter
		c = signs_join(t, w, c, text, at)
	}
	l = {face = w.face, char = c, count = 1, gap = w.space if is_gap(c) else w.letter}
	if layout.hangs(c) { // the letter that it stands on has what comes behind both
		l.gap = 0
	}
	if w.rest != nil && !css.font_has(t.sheets, w.part, c) {
		l.face = w.rest
	} else if w.capital != nil && !layout.hangs(c) {
		letter_small(w, &l)
	}
	l.apart = l.gap if l.count > 1 && !layout.hangs(l.more[0]) else 0
	l.wide = l.gap + char_width(t, l.face, l.char)
	for i in 1 ..< l.count {
		l.wide += l.apart + char_width(t, l.face, letter_part(&l, i))
	}
	return
}

/*
What stands for a letter and the signs behind it: the character that means the same as all of them, if a font has it. No font here
says where a sign goes on a letter, so that looks better even if it has the signs. Goes on behind those that it took.
https://www.w3.org/TR/css-fonts-4/#cluster-matching
*/
@(private = "file")
signs_join :: proc "contextless" (t: ^Type, w: ^Writing, c: rune, text: string, at: ^int) -> (joined: rune) {
	PARTS_MOST :: 16 // our choice: no character has as many, and what is behind them stays as it is
	joined = c
	if c <= ' ' || layout.hangs(c) {
		return
	}
	parts: [PARTS_MOST]u32
	count := unicode.decompose(parts[:], c, false)
	for next := at^; next < len(text); {
		sign := layout.char_next(text, &next)
		if !layout.hangs(sign) || is_ignored(sign) {
			return
		}
		more := unicode.decompose(parts[count:], sign, false)
		if count + more > len(parts) {
			return
		}
		for i in count ..< count + more {
			if parts[i] >> unicode.CLASS_SHIFT != 0 {
				unicode.mark_place(parts[:], i)
			}
		}
		count += more
		whole := parts
		if unicode.compose(whole[:count]) != 1 {
			continue
		}
		one := rune(whole[0] & unicode.CHAR_MASK)
		own := font_of(t, w.face, w.face.family)
		if font.glyph_find(own, one) == 0 { // another font only has it if this one cannot show the sign either
			if _, glyph := glyph_of(t, w.face, one); glyph == 0 || font.glyph_find(own, sign) != 0 {
				continue
			}
		}
		joined, at^ = one, next
	}
	return
}

// What says something about the characters around it, and is not seen even if a font has a picture for it: Default_Ignorable_Code_Point,
// but for U+00AD, which lib:web/layout takes out. https://www.unicode.org/Public/UCD/latest/ucd/DerivedCoreProperties.txt
@(private = "file")
is_ignored :: proc "contextless" (c: rune) -> bool {
	switch c {
	case 0x34F, 0x61C, 0x115F ..= 0x1160, 0x17B4 ..= 0x17B5, 0x180B ..= 0x180F, 0x200B ..= 0x200F, 0x202A ..= 0x202E, 0x2060 ..= 0x206F, 0x3164,
	     0xFE00 ..= 0xFE0F, 0xFEFF, 0xFFA0, 0xFFF0 ..= 0xFFF8, 0x1BCA0 ..= 0x1BCA3, 0x1D173 ..= 0x1D17A, 0xE0000 ..= 0xE0FFF: return true
	}
	return false
}

// Makes a small capital of a letter that is to be one.
@(private = "file")
letter_small :: proc "contextless" (w: ^Writing, l: ^Letter) {
	upper := unicode.upper_of(l.char)
	several := capitals_of(l.char)
	is_small := several != {} || upper != l.char
	if w.caps == .Unicase {
		is_small = !is_small && unicode.lower_of(l.char) != l.char
	} else if w.caps == .All_Small_Caps || w.caps == .All_Petite_Caps {
		is_small ||= unicode.lower_of(l.char) != l.char
	}
	if !is_small {
		return
	}
	l.face, l.char, l.gap = w.capital, upper, w.capital_gap
	if several != {} {
		l.char, l.more = several[0], {several[1], several[2]}
		l.count = 3 if several[2] != 0 else 2
	}
}

// The capitals of a letter that has none of its own, but several of others, or one with signs on it. Those of Greek with an accent in
// front or an iota below are left out. https://www.unicode.org/Public/UCD/latest/ucd/SpecialCasing.txt
@(private = "file")
capitals_of :: proc "contextless" (c: rune) -> [3]rune {
	switch c {
	case 'ß':            return {'S', 'S', 0}
	case 0xFB00:         return {'F', 'F', 0}
	case 0xFB01:         return {'F', 'I', 0}
	case 0xFB02:         return {'F', 'L', 0}
	case 0xFB03:         return {'F', 'F', 'I'}
	case 0xFB04:         return {'F', 'F', 'L'}
	case 0xFB05, 0xFB06: return {'S', 'T', 0}
	case 0x149:          return {0x2BC, 'N', 0}
	case 0x1F0:          return {'J', 0x30C, 0}
	case 0x1E96:         return {'H', 0x331, 0}
	case 0x1E97:         return {'T', 0x308, 0}
	case 0x1E98:         return {'W', 0x30A, 0}
	case 0x1E99:         return {'Y', 0x30A, 0}
	case 0x1E9A:         return {'A', 0x2BE, 0}
	case 0x390:          return {0x399, 0x308, 0x301}
	case 0x3B0:          return {0x3A5, 0x308, 0x301}
	case 0x587:          return {0x535, 0x552, 0}
	}
	return {}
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
	if glyph == 0 && layout.is_wide(char) { // no font here has those, but all that do make them so wide
		width = f.size * 64
	}
	if char >= 0 && char < WIDTHS {
		f.widths[char] = u16(clamp(width, 0, 0xFFFE))
	}
	return int(width)
}

// A size of 0 is how some pages keep a text for those who hear it.
@(private)
is_hidden :: #force_inline proc "contextless" (s: ^css.Style) -> bool {
	return css.letters_size(s) < 0.5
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
	w := writing_of(t, s)
	for at := 0; at < len(text); {
		_, l := letter_next(t, &w, text, &at)
		sum += l.wide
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
	w := writing_of(t, s)
	pen := x
	for end := len(text); end > 0; { // Turned: from the left as well, so each letter with the signs on it by itself
		start := 0
		if turned {
			start = letter_start(text[:end])
			pen += text_wide(t, s, text[start:end])
		}
		right := pen
		if !letters_draw(t, to, s, &w, &pen, y, text[start:end], color, turned) {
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
letters_draw :: proc "contextless" (t: ^Type, to: draw.Surface, s: ^css.Style, w: ^Writing, x: ^int, y: int, text: string, color: u32, turned: bool) -> bool {
	strong, lean, baseline := is_doubled(w.face, s), lean_of(s), y - w.raise
	pen := x^
	defer x^ = pen
	last := Letter{} // that a sign stands on
	for at := 0; at < len(text); {
		c, l := letter_next(t, w, text, &at)
		if l.count == 0 {
			continue
		}
		place := letter_place(&l, &last, &pen, c, turned)
		f := l.face
		c = l.char
		if (c > ' ' || is_control(c)) && c != 0xA0 && !(c >= 0xE000 && c <= 0xF8FF) { // those are only in fonts of the page
			for i in 0 ..< l.count {
				c = letter_shown(&l, i, turned)
				defer place += l.apart + char_width(t, f, c)
				left := place >> 6
				if left > to.clip.x + to.clip.w {
					return false
				}
				if left <= to.clip.x - 400 || is_lost_space(t, f, c) {
					continue
				}
				if g := glyph_get(t, f, c); g != nil && g.width > 0 {
					glyph_show(t, to, g, (place + 32) >> 6, baseline, color, strong, lean)
					if font.g_drawn != nil { // somebody wants to know what the page shows
						cell := draw.Rect{left, baseline - int(f.size), char_width(t, f, c) >> 6, int(f.size) * 5 / 4}
						ink := draw.Rect{((place + 32) >> 6) + int(g.left), baseline + int(g.top), int(g.width), int(g.height)}
						font.g_drawn(to, cell, c, ink, t.ink[g.at:])
					}
				}
			}
		}
	}
	return true
}

// Moves the pen on by a letter, and returns where that is drawn from. `last` is the one that signs behind it stand on.
@(private)
letter_place :: proc "contextless" (l, last: ^Letter, pen: ^int, c: rune, turned: bool) -> (place: int) {
	place = pen^
	pen^ += -l.wide if turned else l.wide
	place = pen^ if turned else place
	if layout.hangs(c) { // https://www.unicode.org/reports/tr9/tr9-51.html#L3
		place += last.wide - last.gap if turned else -last.gap
		return
	}
	last^ = l^
	l.char = layout.mirrored(l.char) if turned else l.char
	return
}

// Which of those that stand for a letter is drawn as number `i` from the left
@(private)
letter_shown :: #force_inline proc "contextless" (l: ^Letter, i: int, turned: bool) -> rune {
	return letter_part(l, l.count - 1 - i if turned && !layout.hangs(l.more[0]) else i)
}

// `lean` is as lean_of has it. A color that lets something through does that once for the letter as a whole, with its edges and where it is
// drawn twice, as `opacity` would. https://www.w3.org/TR/css-color-4/#transparency
@(private)
glyph_show :: proc "contextless" (t: ^Type, to: draw.Surface, g: ^Glyph, x, y: int, color: u32, strong: bool, lean: int) {
	clip := to.clip
	alpha := color >> 24
	solid := color & 0xFFFFFF
	for row in 0 ..< int(g.height) {
		at := y + int(g.top) + row
		if at < clip.y || at >= clip.y + clip.h {
			continue
		}
		left := x + int(g.left) + (y - at) * lean / LEAN_ONE
		cover := t.ink[int(g.at) + row * int(g.width):][:g.width]
		for column in max(clip.x - left, 0) ..< min(int(g.width) + (1 if strong else 0), clip.x + clip.w - left) {
			part := u32(cover[column]) if column < int(g.width) else 0
			again := u32(cover[column - 1]) if strong && column > 0 else 0
			if part | again == 0 {
				continue
			}
			pixel := &to.pixels[at * to.pitch + left + column]
			ink := solid if part == 255 || again == 255 else draw.blend(draw.blend(pixel^, solid, part), solid, again)
			pixel^ = ink if alpha == 255 else draw.blend_plain(pixel^, ink, alpha)
		}
	}
}
