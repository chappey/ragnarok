package layout

import "lib:web/css"

/*
Where the lines at texts end: https://www.w3.org/TR/css-text-decor-4/#line-decoration

An element with a text-decoration draws its lines at all texts in it, so a text can have those of several elements, which its
style and css.Style.lined name from the innermost one out. They leave out the spaces at the ends of a line of text, and
text-decoration-inset makes them shorter or longer. That goes by all of the texts of the element, which only are known when the page
is laid out, so it is worked out then, and few pages have it.
*/

// Where the lines of one element go in one line of text, from the corner of its Lines
Cut :: struct {
	style:  u32,
	line:   u16, // the first Cut for the same line of text
	x0, x1: f32, // its texts there
	from, to: f32, // and the lines at them
}

@(private)
CUTS_MOST :: 512 // our choice: all others are as long as their texts

LINED_MOST :: 32 // our choice: elements whose lines are at one text

// Those that are in Layout.cuts for the elements with an inset. All in it has its place.
@(private)
cuts_find :: proc "contextless" (l: ^Layout) {
	if !l.c.has_insets {
		return
	}
	for &b in l.boxes[1:max(l.box_count, 1)] {
		if b.kind != .Lines || b.hidden || b.axes.down { // our choice: where lines run down, those at their texts are as long as these
			continue
		}
		frags := l.frags[b.frag_first:][:b.frag_count]
		for len(frags) > 0 {
			count := 1
			for count < len(frags) && frags[count].top == frags[0].top {
				count += 1
			}
			line_cuts(l, frags[:count])
			frags = frags[count:]
		}
	}
	cuts := l.cuts[1:l.cut_count]
	for &cut, i in cuts {
		// How long all parts of it are, and those before this one. https://www.w3.org/TR/css-break-3/#break-decoration
		s := &l.c.styles[cut.style]
		wide := cut.x1 - cut.x0
		whole, before := wide, f32(0)
		whole_box := f32(0)
		is_first, is_last := true, true
		if s.word[.Box_Decoration_Break] != .Clone {
			for other, j in cuts {
				if j != i && other.style == cut.style {
					whole += other.x1 - other.x0
					before += other.x1 - other.x0 if j < i else 0
					is_first &&= j > i
					is_last &&= j < i
				}
			}
		}
		inset := css.rare_of(l.c, s).line_inset
		if s.word[.Display] == .Inline { // a part is one of its whole box
			left, right, _, _ := inline_edges(s, 0)
			whole_box = whole + left + right
		}
		ends: [2]f32
		for len, side in inset {
			ends[side] = s.size / 16 if len.kind == .Auto else length(len, max(whole, whole_box)) // our choice: enough to tell two lines beside each other apart
		}
		from, to := ends[0], whole - ends[1]
		from = from - before if is_first else max(from - before, 0)
		to = to - before if is_last else min(to - before, wide)
		if from_right(s) {
			cut.from, cut.to = cut.x1 - to, cut.x1 - from
		} else {
			cut.from, cut.to = cut.x0 + from, cut.x0 + to
		}
	}
}

@(private = "file")
line_cuts :: proc "contextless" (l: ^Layout, frags: []Frag) {
	first := l.cut_count
	for &frag in frags {
		left, right := frag.x + frag.plain[0], frag.x + frag.w - frag.plain[1]
		if frag.kind != .Text || frag.text == "" || right <= left {
			continue
		}
		number := frag.style
		for _ in 0 ..< LINED_MOST {
			s := &l.c.styles[number]
			if s.look.lines != {} && css.rare_of(l.c, s).line_inset != {} {
				at := first
				for at < l.cut_count && l.cuts[at].style != number {
					at += 1
				}
				if at == len(l.cuts) {
					return
				}
				cut := &l.cuts[at]
				if at == l.cut_count {
					l.cut_count += 1
					cut^ = {style = number, line = u16(first), x0 = left, x1 = right}
				}
				cut.x0, cut.x1 = min(cut.x0, left), max(cut.x1, right)
				frag.cut = u16(first)
			}
			number = s.lined
			if number == 0 {
				break
			}
		}
	}
}

// Finds the spaces at both ends of a line of text, for the lines at it. The frags are in the order that they are seen in. `all`: also
// those at the right, which are not there if the end of the line is cut off.
// https://www.w3.org/TR/css-text-decor-4/#text-decoration-skip-spaces-property
@(private)
ends_plain :: proc "contextless" (l: ^Layout, frags: []Frag, all, from_right: bool) {
	for side in 0 ..< (2 if all else 1) {
		wanted := css.Line_Skip.Start if (side == 0) != from_right else .End
		for i in 0 ..< len(frags) {
			frag := &frags[i if side == 0 else len(frags) - 1 - i]
			if frag.kind == .Back || frag.kind == .Text && frag.text == "" {
				continue
			}
			s := &l.c.styles[frag.style]
			if frag.kind != .Text || wanted not_in s.skips {
				break
			}
			at_begin := (side == 0) == (frag.level & 1 == 0)
			blank := frag.text[:spacers_end(frag.text)] if at_begin else frag.text[spacers_begin(frag.text):]
			if len(blank) == len(frag.text) {
				frag.plain[side] = frag.w
				continue
			}
			if s.decoration != {} {
				frag.plain[side] = l.measure(l.user_ptr, s, blank) if blank != "" else 0
				if .Spaces in s.skips && !at_begin { // what letter-spacing puts behind the last letter
					frag.plain[side] += max(s.length[.Letter_Spacing].px, 0)
				}
			}
			break
		}
	}
}

// Where a text begins and ends without the spaces at both ends of it
text_solid :: proc "contextless" (text: string) -> (from, to: int) {
	from = spacers_end(text)
	return from, max(spacers_begin(text), from)
}

// How long the space is at a place in a text, or 0: also one that a line is not broken at
@(private = "file")
spacer_at :: proc "contextless" (text: string, at: int) -> (size: int) {
	if text[at] == 0xC2 && at + 1 < len(text) && text[at + 1] == 0xA0 {
		return 2
	}
	size, _ = blank_at(text, at)
	return
}

@(private = "file")
spacers_end :: proc "contextless" (text: string) -> (at: int) {
	for at < len(text) {
		size := spacer_at(text, at)
		if size == 0 {
			break
		}
		at += size
	}
	return
}

@(private = "file")
spacers_begin :: proc "contextless" (text: string) -> (at: int) {
	at = len(text)
	for at > 0 {
		last := at - 1
		for last > 0 && text[last] & 0xC0 == 0x80 {
			last -= 1
		}
		if spacer_at(text, last) == 0 && !is_all_unseen(text[last:at]) {
			break
		}
		at = last
	}
	return
}