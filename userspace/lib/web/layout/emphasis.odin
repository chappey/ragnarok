package layout

import "lib:web/css"

/*
Room for the marks over or under each letter of a text: https://www.w3.org/TR/css-text-decor-4/#emphasis-marks

A mark is half as large as the text and stands right at it, as if it was its annotation, but takes no room along the line. What is an
annotation itself is between both. Where the marks go along the line is only worked out when they are drawn, by lib:web/page.
*/

// The signs of the general category P that get one all the same, with those that are equivalent to them
@(private = "file", rodata)
MARKED_SIGNS := [?][2]rune {
	{0x23, 0x23}, {0x25, 0x26}, {0x40, 0x40}, {0xA7, 0xA7}, {0xB6, 0xB6}, {0x609, 0x60A}, {0x66A, 0x66A}, {0x2030, 0x2031},
	{0x204A, 0x204B}, {0x2053, 0x2053}, {0x303D, 0x303D}, {0xFE5F, 0xFE60}, {0xFE6A, 0xFE6B}, {0xFF03, 0xFF03}, {0xFF05, 0xFF06},
	{0xFF20, 0xFF20},
}

// Whether a mark stands at a letter: not at spaces, controls and most punctuation, nor at a sign that stands on another letter.
// https://www.w3.org/TR/css-text-decor-4/#text-emphasis-style-property
is_emphasized :: proc "contextless" (c: rune) -> bool {
	switch {
	case c <= ' ' || c >= 0x7F && c <= 0xA0 || c == 0xAD: return false
	case c < 0x80 && (c >= '0' && c <= '9' || c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z'): return true
	case is_space(c) || c == 0x3000 || is_unseen(c) || hangs(c): return false
	case c >= 0x200B && c <= 0x200F || c == 0x2028 || c == 0x2029 || c >= 0x2060 && c <= 0x206F || c == 0xFEFF || c >= 0xE0000 && c <= 0xE0FFF: return false
	}
	return !is_within(PUNCTUATION[:], c) || is_within(MARKED_SIGNS[:], c)
}

// The mark for a text, or "" if it has none. Of several letters only the first counts, with the signs that stand on it.
emphasis_of :: proc "contextless" (c: ^css.Sheets, s: ^css.Style) -> string {
	if s.emphasis.shape == .None {
		return ""
	}
	mark := css.emphasis_mark(c, s)
	end := 0
	for at := 0; at < len(mark); end = at {
		if char := char_next(mark, &at); end > 0 && !hangs(char) {
			break
		}
	}
	return mark[:end]
}

// How high the marks at a text are, or 0 if there are none
@(private)
marks_tall :: proc "contextless" (l: ^Layout, s: ^css.Style, text: string) -> f32 {
	if s.emphasis.shape == .None || emphasis_of(l.c, s) == "" {
		return 0
	}
	for at := 0; at < len(text); {
		if is_emphasized(char_next(text, &at)) {
			like := css.emphasis_style(s)
			ascent, descent := l.metrics(l.user_ptr, &like)
			return ascent + descent
		}
	}
	return 0
}

// Makes room in the line for the marks at a text that reaches from `top` to `bottom`, both as ways up from the baseline.
@(private)
marks_grow :: proc "contextless" (l: ^Layout, line: ^Line, s: ^css.Style, text: string, top, bottom: f32, apart: u8) {
	if tall := marks_tall(l, s, text); tall > 0 {
		if css.emphasis_is_under(s) {
			reach_grow(line, apart, -1e9, tall - bottom)
		} else {
			reach_grow(line, apart, top + tall, -1e9)
		}
	}
}

// Where a text in a line begins and ends with its marks, as ways up from the baseline
@(private)
marked_reach :: proc "contextless" (l: ^Layout, frag: ^Frag) -> (top, bottom: f32) {
	top, bottom = frag.y, frag.y - frag.h
	if frag.kind != .Text {
		return
	}
	s := &l.c.styles[frag.style]
	tall := marks_tall(l, s, frag.text)
	switch {
	case tall == 0:
	case css.emphasis_is_under(s): bottom -= tall + frag.marked
	case:                          top += tall + frag.marked
	}
	return
}
