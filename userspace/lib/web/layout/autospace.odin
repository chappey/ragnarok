package layout

import "lib:text/unicode"
import "lib:web/css"

/*
The small space between the signs of East Asia and other letters or digits beside them. It is there only within a line, and not where
a space, a box or something else stands between the two. https://drafts.csswg.org/css-text-4/#text-autospace-property

It goes behind the text in front of it, as the space of letter-spacing does. In a line that is still to be put in order it is a frag
of its own, as what runs from right to left has it at its other side.

Left out: around punctuation, and in lines from top to bottom, as nothing here knows which letters stand upright in them.
*/

// What stands last in a line, if nothing is between that and what comes next
@(private)
Beside :: struct {
	char: rune, // 0: nothing, or something else than a letter
	item: u32, // the text that it is in
	frag: u32, // and what shows that, if it is in a line
}

// Takes note of the end of a text. Signs that only stand on a letter leave that as it is.
@(private)
beside_note :: proc "contextless" (beside: ^Beside, text: string, item, frag: u32) {
	for end := len(text); end > 0; {
		from := end - 1
		for from > 0 && text[from] & 0xC0 == 0x80 {
			from -= 1
		}
		at := from
		if c := char_next(text, &at); !hangs(c) {
			beside^ = {c, item, frag}
			return
		}
		end = from
	}
	if beside.char != 0 {
		beside.item, beside.frag = item, frag
	}
}

// A space between two letters
@(private)
Spacing :: struct {
	wide:  f32,
	above: u32, // the innermost element around both, which says how wide it is, or 0
	level: u8, // which way it runs
}

// The space between what stands last and the text that an item has from `at` on
@(private)
beside_space :: proc "contextless" (l: ^Layout, own: ^css.Style, beside: ^Beside, number: u32, at: int) -> (space: Spacing) {
	text := l.items[number].text
	if beside.char == 0 || at >= len(text) || beside.char < 0x2E80 && text[at] < 0xE2 { // neither is one of East Asia
		return
	}
	at := at
	next := char_next(text, &at)
	before := is_ideograph(beside.char)
	if before == is_ideograph(next) || hangs(next) {
		return
	}
	last, item := &l.items[beside.item], &l.items[number]
	if last.part != item.part {
		return
	}
	above := item.above
	for above != 0 && !is_around(l, above, last.above) {
		above = l.items[above].above
	}
	s := own if above == 0 else &l.c.styles[l.items[above].style]
	if last.above == item.above {
		s = &l.c.styles[item.style]
	}
	if s.word[.Writing_Mode] == .Vertical_Rl || s.word[.Writing_Mode] == .Vertical_Lr {
		return
	}
	letters, digits := true, true
	#partial switch s.word[.Text_Autospace] {
	case .No_Autospace:      return
	case .Ideograph_Alpha:   digits = false
	case .Ideograph_Numeric: letters = false
	}
	if is_letter, is_digit := kind_of(next if before else beside.char); is_letter && letters || is_digit && digits {
		space = {css.letter_full(l.c, s) / 8, above, min(last.level, item.level)}
	}
	return
}

// The same in front of an inline element, whose first text can have the other letter
@(private)
beside_open :: proc "contextless" (l: ^Layout, own: ^css.Style, beside: ^Beside, number: u32) -> (space: Spacing) {
	if beside.char == 0 {
		return
	}
	for next := number; next != 0; next = l.items[next].next {
		#partial switch item := &l.items[next]; item.kind {
		case .Open:
			if left, margin := item_edges(l, item, 0); left != 0 || margin != 0 { // our choice: there is room enough
				return
			}
			continue
		case .Text:
			if item.text != "" {
				return beside_space(l, own, beside, next, 0)
			}
			continue
		}
		break
	}
	return
}

// Puts that space into a line, whose pen is already behind it. What comes next is not in the same frag as what was before then.
@(private)
beside_put :: proc "contextless" (l: ^Layout, line: ^Line, frag: ^u32, space: Spacing, turned: bool) {
	if space.wide == 0 || line.beside.frag == 0 || int(line.beside.frag) >= l.frag_count {
		return
	}
	frag^ = 0
	last := l.frags[line.beside.frag]
	if turned {
		frag_add(l, {
			kind = .Text, node = last.node, style = last.style, x = line.x - space.wide, y = last.y, w = space.wide, h = last.h, ascent = last.ascent,
			apart = last.apart, level = space.level, above = space.above, gap = 255, part = last.part,
		})
	} else {
		l.frags[line.beside.frag].w += space.wide
	}
}

@(private = "file")
is_around :: proc "contextless" (l: ^Layout, outer, item: u32) -> bool {
	for at := item; at != 0; at = l.items[at].above {
		if at == outer {
			return true
		}
	}
	return false
}

// https://drafts.csswg.org/css-text-4/#ideographs
@(private = "file")
is_ideograph :: proc "contextless" (c: rune) -> bool {
	return c >= 0x2E80 && is_within(IDEOGRAPHS[:], c)
}

@(private = "file", rodata)
IDEOGRAPHS := [?][2]rune {
	{0x2E80, 0x2FD5}, {0x3005, 0x3005}, {0x3007, 0x3007}, {0x3021, 0x3029}, {0x3038, 0x303B}, {0x3041, 0x309F}, {0x30A1, 0x30FA},
	{0x30FC, 0x30FF}, {0x31C0, 0x31FF}, {0x3400, 0x4DBF}, {0x4E00, 0x9FFF}, {0xF900, 0xFAD9}, {0x16FF0, 0x16FF6}, {0x20000, 0x3FFFD},
}

// Whether it is one of the letters or digits that get a space. https://drafts.csswg.org/css-text-4/#non-ideographic-letters
@(private = "file")
kind_of :: proc "contextless" (c: rune) -> (is_letter, is_digit: bool) {
	if c < 0x80 {
		return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z', c >= '0' && c <= '9'
	}
	if is_wide(c) {
		return
	}
	has :: proc "contextless" (c: rune, category: string) -> bool {
		p, ok := unicode.property_find(category, "", false)
		return ok && unicode.has_property(c, p)
	}
	return has(c, "L") || has(c, "M"), has(c, "Nd")
}
