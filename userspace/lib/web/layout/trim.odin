package layout

import "lib:web/css"

/*
What text-box-trim leaves out above the first line of a box and below its last one. https://drafts.csswg.org/css-inline-3/#text-box-trim

The box that asks for it can be around the block that has the line, as long as no border or padding is between them, and the
line says by text-box-edge where its text ends. Lines that are not as high then still have all in them at the same place: the
first one begins above its block, and what comes after the last one begins further up.

With columns, each part of the box can begin and end like that: see is_trimmed_cut.
*/

@(private)
Trim :: struct {
	guess:       f32, // the first line begins so far above the box, as long as it is not known how high it is
	trims_start: bool, // for the first line alone
	trims_end:   bool,
	trims_cut:   bool, // the same if the box of Layout.clamp ends here
	is_under:    bool, // the lower side of letters is where the line begins
	spare:       [2]f32, // of the last line that has ended: what is above and below its text
}

// Whether a box is a block that some box asks something of by text-box-trim
@(private = "file")
is_block :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	kind := l.boxes[box].kind
	return box != 0 && (kind == .Block || kind == .Cell || kind == .Caption)
}

@(private = "file")
asks :: proc "contextless" (l: ^Layout, box: u32, at_end: bool) -> bool {
	b := &l.boxes[box]
	return (b.node != 0 || b.generated) && css.trims(style(l, box), at_end)
}

// The next box from a child on that can have the first or the last line of the box around it, or 0. Lines with nothing in them but a
// whole inline element are one too, and then that line does not exist. https://www.w3.org/TR/css-pseudo-4/#first-formatted-line
@(private = "file")
child_next :: proc "contextless" (l: ^Layout, child: u32) -> u32 {
	to := flow_next(l, child)
	for at := child; at != to; at = l.boxes[at].next {
		if l.boxes[at].kind != .Lines || l.boxes[at].floats || l.boxes[at].out {
			continue
		}
		open := 0
		for number := l.boxes[at].item; number != 0; number = l.items[number].next {
			#partial switch item := &l.items[number]; item.kind {
			case .Open: open += 0 if item.again else 1 // else a block is in it, and that counts
			case .Close:
				if open > 0 {
					return at
				}
			}
		}
	}
	return to
}

// Whether the first or the last line of a box is trimmed. `cut`: nothing follows in the box of Layout.clamp.
@(private = "file")
is_trimmed :: proc "contextless" (l: ^Layout, box: u32, at_end: bool, cut := false) -> bool {
	cut := cut
	at := box
	for {
		above := l.boxes[at].parent
		if !is_block(l, above) {
			return false
		}
		p := &l.boxes[above]
		if !at_end {
			if child_next(l, l.boxes[p.first].next if p.has_legend else p.first) != at {
				return false
			}
		} else if !cut && child_next(l, l.boxes[at].next) != 0 {
			return false
		}
		if asks(l, above, at_end) {
			return true
		}
		if p.kind != .Block || p.floats || p.out || p.line_wide || p.pad[.Bottom if at_end else .Top] > 0 {
			return false
		}
		cut &&= above != l.clamp.root
		at = above
	}
}

// What is above and below the text of a line that reaches so far from its baseline
@(private = "file")
spare_of :: proc "contextless" (l: ^Layout, line: ^Line, own: ^css.Style, ascent, descent: f32) -> [2]f32 {
	over, under := edges_reach(l, line, own)
	if line.is_under {
		return {descent - under, ascent - over}
	}
	return {ascent - over, descent - under}
}

// The edges of the text of an element, from the baseline of its line
@(private = "file")
edges_reach :: proc "contextless" (l: ^Layout, line: ^Line, s: ^css.Style) -> (over, under: f32) {
	ascent, descent := l.metrics(l.user_ptr, s)
	over, under = css.text_edges(l.c, s, ascent, descent)
	if line.is_centered {
		by := (descent - ascent) / 2
		over, under = over + by, under - by
	}
	return
}

@(private)
trim_begin :: proc "contextless" (l: ^Layout, box: u32, line: ^Line, own: ^css.Style, strut: Reach) {
	line.is_under = is_under(l, box)
	line.trims_start = is_trimmed(l, box, false)
	line.trims_end = is_trimmed(l, box, true)
	line.trims_cut = line.trims_end || l.clamp.root != 0 && is_trimmed(l, box, true, true)
	if line.trims_start {
		line.guess = spare_of(l, line, own, strut.ascent, strut.descent)[0]
		line.y = -line.guess
	}
}

// How far above the box around it a float begins that is right before the first line, if that is trimmed: both begin at the same height.
@(private)
float_lift :: proc "contextless" (l: ^Layout, float: u32) -> f32 {
	next := child_next(l, l.boxes[float].next)
	if next == 0 || l.boxes[next].kind != .Lines || !l.boxes[next].solid || !is_trimmed(l, next, false) {
		return 0
	}
	own := style(l, next)
	line := Line{is_centered = l.boxes[next].axes.down && css.is_centered(own), is_under = is_under(l, next)}
	strut := half_leading(l, &line, own)
	return spare_of(l, &line, own, strut.ascent, strut.descent)[0]
}

// Whether letters have their upper side where the next line is: see frags_leave
@(private = "file")
is_under :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	s := style(l, box)
	return l.boxes[box].axes.down && css.line_sides(s)[.Top] != css.flow_sides(s)[.Top]
}

// Moves a line that is trimmed to where it begins. `from` is where its frags are counted from, and `trimmed` how much is left out.
@(private)
line_trim_start :: proc "contextless" (l: ^Layout, box: u32, line: ^Line, own: ^css.Style, height: f32) -> (from, trimmed: f32) {
	line.spare = spare_of(l, line, own, line.ascent, height - line.ascent)
	if line.trims_start {
		trimmed = line.spare[0]
		line.y += line.guess - trimmed
		line.trims_start = false
	}
	return line.y + (trimmed if line.is_under else 0), trimmed // that one is turned over in what is left
}

// Trims the line that has just ended, as it is the last one.
@(private)
line_trim :: proc "contextless" (l: ^Layout, box: u32, line: ^Line) {
	by := line.spare[1]
	line.y -= by
	line.spare[1] = 0
	for &frag in l.frags[min(line.first, l.frag_count):l.frag_count] {
		frag.tall -= by
		frag.spare[1] = 0
		if line.is_under {
			frag.y -= by
			if frag.box != 0 {
				l.boxes[frag.box].y -= by
			}
		}
	}
}

// How far the box of an inline element reaches from its baseline, without its border and padding
@(private)
inline_trimmed :: proc "contextless" (l: ^Layout, box: u32, line: ^Line, s: ^css.Style, ascent, descent: f32) -> (over, under: f32) {
	over, under = edges_reach(l, line, s)
	turned := is_under(l, box)
	return over if css.trims(s, turned) else ascent, under if css.trims(s, !turned) else descent
}

// Whether lines are trimmed where a column begins or ends with them. That is for a box with columns to ask, or for one in it whose parts
// are each like a whole one. Any other box that asks for it only means its own first or last line.
// Our choice: if something spans the columns, only those before the first and those behind the last one count.
@(private)
is_trimmed_cut :: proc "contextless" (l: ^Layout, box: u32, at_end: bool) -> bool {
	at := box
	for {
		above := l.boxes[at].parent
		if !is_block(l, above) {
			return false
		}
		if is_multicol(l, above) {
			if !asks(l, above, at_end) {
				return false
			}
			for child := l.boxes[at].next if at_end else l.boxes[above].first; child != 0 && child != at; child = l.boxes[child].next {
				if is_spanner(l, child) {
					return false
				}
			}
			return true
		}
		if asks(l, above, at_end) {
			return style(l, above).word[.Box_Decoration_Break] == .Clone
		}
		at = above
	}
}
