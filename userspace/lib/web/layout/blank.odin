package layout

import "lib:web/css"

/*
Spaces and tabs in a line, and what becomes of them at its end. https://www.w3.org/TR/css-text-3/#white-space-phase-2

A space that collapses is gone there. All others but those of `pre` and `break-spaces` hang: they are still there, but
where the line is put does not go by them. With `break-spaces` each is like a letter that the line can be broken behind.
*/

// What is at the end of a line so far
@(private)
Blanks :: struct {
	spaces:  f32, // how wide all of it is that hangs or is gone, without what closes behind it
	gap:     f32, // where that begins
	gone:    f32, // of it, at its end: what is gone
	gone_at: f32, // where that begins
	gone_text: ^u8, // and the space itself, or nil if it is in a frag
	gone_item: ^Item, // the text that it is of
	gone_up: f32, // how far that is up, and which one of Line.apart that is from
	gone_apart: u8,
	loose:   f32, // of it, at its end: what only hangs before a forced break as far as there is no room for it
	hung:    f32, // how much of the sign before it all does not count either: see hung_wide and trimmed_wide
}

// How many bytes a space or a tab has, or 0 if there is something else. The line cannot be broken behind one that is `glued`.
// https://www.w3.org/TR/css-text-3/#white-space
@(private)
blank_at :: proc "contextless" (text: string, at: int) -> (size: int, glued: bool) {
	c := text[at]
	if c == ' ' || c == '\t' {
		return 1, false
	}
	if c < 0xE1 || c > 0xE3 || at + 2 >= len(text) {
		return
	}
	switch rune(c & 0x0F) << 12 | rune(text[at + 1] & 0x3F) << 6 | rune(text[at + 2] & 0x3F) {
	case 0x1680, 0x2000 ..= 0x2006, 0x2008 ..= 0x200A, 0x205F, 0x3000: return 3, false
	case 0x2007, 0x202F: return 3, true
	}
	return
}

// How many bytes those spaces from there on have that the line cannot be broken behind because of the sign that follows. It
// is so for all but U+0020 and tabs. https://www.unicode.org/reports/tr14/#LB13
@(private)
held_blanks :: proc "contextless" (text: string, from: int) -> int {
	at := from
	for at < len(text) {
		size, _ := blank_at(text, at)
		if size < 3 {
			break
		}
		at += size
	}
	if at > from && at < len(text) {
		switch text[at] {
		case '!', '?', ')', ']', '}', ',', '.', ':', ';', '/': return at - from
		}
	}
	return 0
}

// How far it is from a place in a line of the block with the style `own` to the next tab stop.
// https://www.w3.org/TR/css-text-3/#tab-size-property
@(private)
tab_wide :: proc "contextless" (l: ^Layout, own, s: ^css.Style, x: f32) -> f32 {
	size := s.length[.Tab_Size]
	step := size.px * l.measure(l.user_ptr, own, " ") if size.kind == .Spaces else size.px
	if step <= 0 {
		return 0
	}
	wide := (f32(int(x / step + 0.0001)) + 1) * step - x if x >= 0 else -x
	if wide < (l.measure(l.user_ptr, own, "0") - own.length[.Letter_Spacing].px) / 2 {
		wide += step
	}
	return wide
}

// How wide a text is that begins at `x` in the block, with its tabs
@(private)
wide_of :: proc "contextless" (l: ^Layout, own, s: ^css.Style, text: string, x: f32) -> (wide: f32) {
	from := 0
	for i in 0 ..< len(text) {
		if text[i] == '\t' {
			wide += l.measure(l.user_ptr, s, text[from:i])
			wide += tab_wide(l, own, s, x + wide)
			from = i + 1
		}
	}
	return wide + l.measure(l.user_ptr, s, text[from:])
}

// As many letters of a word as there is room for, or at least one of them if it is the `first` in the line. `keeps`: a space
// stays with the letter before it, and so do the signs that is_held says.
@(private)
letters_fit :: proc "contextless" (l: ^Layout, own, s: ^css.Style, text: string, x, room: f32, first, keeps: bool, w: Wrap) -> (cut: int, wide: f32) {
	for at := 0; at < len(text); {
		last := char_next(text, &at)
		if keeps && at < len(text) {
			next := at
			if size, _ := blank_at(text, at); size > 0 || is_held(last, char_next(text, &next), w) {
				continue
			}
		}
		more := wide_of(l, own, s, text[:at], x)
		if more > room + 0.01 && (cut > 0 || !first) {
			break
		}
		cut, wide = at, more
	}
	return
}

// Puts a part of a text into the line. Each tab is a frag of its own, as nothing but the line knows how wide it is.
// `known` is the width of all of it, or -1.
@(private)
run_put :: proc "contextless" (l: ^Layout, line: ^Line, own: ^css.Style, frag: ^u32, item: ^Item, from, to: int, ascent, descent, up: f32, apart: u8, s: ^css.Style, known := f32(-1)) {
	for at := from; at < to; {
		end := at
		for end < to && item.text[end] != '\t' {
			end += 1
		}
		if end > at {
			wide := known if known >= 0 && at == from && end == to else l.measure(l.user_ptr, s, item.text[at:end])
			frag_put(l, line, frag, item, at, end, wide, ascent, descent, up, apart)
			line.x += wide
		} else {
			end += 1
			frag^ = 0
			wide := tab_wide(l, own, s, line.left + line.x)
			frag_put(l, line, frag, item, at, end, wide, ascent, descent, up, apart)
			line.x += wide
			frag^ = 0
		}
		at = end
	}
}

// Puts the spaces behind a word into the line. `turned`: the line is still to be put in order, and a space has a side too.
@(private)
blanks_put :: proc "contextless" (l: ^Layout, line: ^Line, own: ^css.Style, frag: ^u32, item: ^Item, from, to: int, wrap: Wrap, turned: bool, ascent, descent, up: f32, apart: u8, s: ^css.Style) {
	if size, _ := blank_at(item.text, from); size == 0 { // U+200B
		if turned {
			run_put(l, line, own, frag, item, from, to, ascent, descent, up, apart, s)
		}
		return
	}
	gap := line.x
	shown := to // what is there even at the end of a line
	if !wrap.keeps && item.text[to - 1] == ' ' {
		shown -= 1
	}
	run_put(l, line, own, frag, item, from, to if turned else shown, ascent, descent, up, apart, s)
	gone := l.measure(l.user_ptr, s, " ") if shown < to else 0
	line.x += gone if !turned else 0
	if shown > from {
		line_grow(line, s, ascent, descent, up, apart)
		line.filled = true
	}
	if wrap.keeps && !wrap.wraps {
		line.blanks = {}
		return
	}
	if line.spaces == 0 {
		line.gap, line.loose = gap, 0
	}
	line.spaces += line.x - gap
	line.gone, line.gone_at = gone, line.x - gone
	line.gone_text = &(transmute([]u8)item.text)[to - 1] if gone > 0 && !turned else nil
	line.gone_item, line.gone_up, line.gone_apart = item, up, apart
	line.loose = line.loose + line.x - gap if wrap.keeps else 0
}

// The last space so far is in no frag, as it is gone if the line ends there. Something comes behind it now, so it goes to the
// text that it stands behind. If that is another one, as behind an element, it has a frag of its own, or the element would be
// too wide. Behind a box it stays in none.
@(private)
gone_take :: proc "contextless" (l: ^Layout, line: ^Line) {
	if line.gone_text == nil {
		return
	}
	frag, is_same := gone_owner(l, line, 0)
	if frag == nil {
		return
	}
	if is_same {
		frag.text = string(raw_data(frag.text)[:len(frag.text) + 1])
		frag.w += line.gone
	} else {
		item := line.gone_item
		ascent, descent := letters_reach(l, line, &l.c.styles[item.style])
		frag_add(l, {
			kind = .Text, node = item.node, style = item.style, x = line.gone_at, y = line.gone_up + ascent, w = line.gone, h = ascent + descent,
			ascent = ascent, text = string(([^]u8)(line.gone_text)[:1]), apart = line.gone_apart, level = item.level, above = item.above, part = item.part,
			gap = item.gap if line.gone_text == raw_data(item.text) else 255,
		})
	}
	line.gone_text = nil
}

// And back, when the line is broken there after all
@(private)
gone_give :: proc "contextless" (l: ^Layout, line: ^Line) {
	if frag, is_same := gone_owner(l, line, 1); is_same {
		frag.text = frag.text[:len(frag.text) - 1]
		frag.w -= line.gone
	}
}

// The last text in the line, if so many bytes before its end is that space, and whether the space is of the same text
@(private = "file")
gone_owner :: proc "contextless" (l: ^Layout, line: ^Line, before: int) -> (frag: ^Frag, is_same: bool) {
	if line.gone_text == nil {
		return
	}
	at := l.frag_count - 1
	for at >= line.first && l.frags[at].kind == .Back {
		at -= 1
	}
	if at < line.first || l.frags[at].kind != .Text || len(l.frags[at].text) <= before || l.frags[at].text == "\t" {
		return
	}
	last := &l.frags[at]
	if &raw_data(last.text)[len(last.text) - before] != line.gone_text {
		return
	}
	return last, last.node == line.gone_item.node && last.above == line.gone_item.above
}

// How much of the end of a line does not count for where it is put
@(private)
hanging :: proc "contextless" (line: ^Line, forced: bool) -> f32 {
	if over := line.x - line.right + line.left; forced && line.loose > 0 && over < line.loose {
		return max(over, 0)
	}
	return line.spaces + line.hung
}

// The box of an inline element does not go around the spaces that are gone from the end of its line, which began at `gap`.
@(private)
blank_leave :: proc "contextless" (frag: ^Frag, gap, wide: f32) {
	if wide > 0 && frag.kind == .Back && frag.w > 0 && frag.x + frag.w > gap {
		if frag.x > gap {
			frag.x -= wide
		} else {
			frag.w -= min(wide, frag.x + frag.w - gap)
		}
	}
}

// The same for the texts of a line. `all`: also those spaces that hang, and not only the one that collapses.
@(private)
blanks_leave :: proc "contextless" (l: ^Layout, line: ^Line, end: int, gap: f32, all: bool) {
	for i := end - 1; i >= line.first; i -= 1 {
		frag := &l.frags[i]
		if frag.kind == .Back {
			continue
		}
		if frag.kind != .Text || frag.x + frag.w <= gap {
			break
		}
		frag.text = frag.text[:blanks_begin(frag.text, all)]
		frag.w = max(gap - frag.x, 0)
		if frag.text != "" {
			break
		}
	}
}

// Where the spaces at the end of a text begin
@(private)
blanks_begin :: proc "contextless" (text: string, all: bool) -> (at: int) {
	at = len(text)
	for at > 0 {
		last := at - 1
		for last > 0 && text[last] & 0xC0 == 0x80 {
			last -= 1
		}
		size, _ := blank_at(text, last)
		if !(size > 0 && (all || text[last] == ' ')) && !is_all_unseen(text[last:at]) {
			break
		}
		at = last
	}
	return
}
