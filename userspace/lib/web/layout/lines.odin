package layout

import "lib:web/css"
import "lib:web/html"

// Text and what stands in it, in lines. https://www.w3.org/TR/CSS22/visuren.html#inline-formatting

@(private)
attr_of :: proc "contextless" (l: ^Layout, id: Id, name: string) -> (string, bool) {
	return html.attr(l.d, id, name)
}

// The edges of an inline element that take room in the line
@(private)
inline_edges :: proc "contextless" (s: ^css.Style, around: f32) -> (left, right, margin_left, margin_right: f32) {
	left = length(s.length[.Padding_Left], around) + s.length[.Border_Left_Width].px
	right = length(s.length[.Padding_Right], around) + s.length[.Border_Right_Width].px
	return left, right, length(s.length[.Margin_Left], around), length(s.length[.Margin_Right], around)
}

// Of an Open or a Close: the edge and the margin that it brings, which are those at the right first if it runs from there
@(private)
item_edges :: proc "contextless" (l: ^Layout, item: ^Item, around: f32) -> (edge, margin: f32) {
	left, right, margin_left, margin_right := inline_edges(&l.c.styles[item.twin if item.twin != 0 else item.style], around)
	if from_right(&l.c.styles[item.style]) {
		left, right, margin_left, margin_right = right, left, margin_right, margin_left
	}
	if item.kind == .Close {
		return right, margin_right
	}
	return 0 if item.again else left, 0 if item.again else margin_left
}

@(private)
Wrap :: struct {
	wraps:  bool, // at spaces
	breaks: bool, // in a word that is too long
	all:    bool, // between any two letters
	any:    bool, // and before a space too
	lines:  bool, // at \n
	keeps:  bool, // spaces
	each:   bool, // and behind each of those, which do not hang
	loose, strict: bool, // see is_held
}

@(private)
wrap_of :: proc "contextless" (s: ^css.Style) -> (w: Wrap) {
	white := s.word[.White_Space]
	w.wraps = s.word[.Text_Wrap_Mode] != .Nowrap
	w.lines = white != .Normal && white != .Nowrap
	w.keeps = white == .Pre || white == .Pre_Wrap || white == .Break_Spaces
	w.each = white == .Break_Spaces
	w.breaks = s.word[.Overflow_Wrap] != .Normal || s.word[.Word_Break] == .Break_Word
	w.any = s.word[.Line_Break] == .Anywhere
	w.loose, w.strict = s.word[.Line_Break] == .Loose, s.word[.Line_Break] == .Strict
	w.all = s.word[.Word_Break] == .Break_All || w.any
	return
}

// The next piece of a text that is not broken: a word with the spaces behind it. If each of those is like a letter, it is
// the word with the first of them.
// https://www.w3.org/TR/css-text-3/#line-breaking
@(private)
word_next :: proc "contextless" (text: string, at: int, w: Wrap) -> (solid, end: int, breaks, line: bool) {
	i := at
	is_sign := false // of East Asia: the line can be broken behind it
	is_glued := false // but not here
	last: rune
	for i < len(text) {
		c := text[i]
		if c == '\n' && w.lines {
			break
		}
		if blank, glued := blank_at(text, i); blank > 0 {
			if !w.each {
				held := held_blanks(text, i)
				if held == 0 {
					break
				}
				i, is_sign, is_glued = i + held, false, true
				continue
			}
			i += blank
			if !glued {
				return i, i, w.wraps, false
			}
			is_sign, is_glued = false, true
			continue
		}
		next, char := i + 1, rune(c)
		if c >= 0x80 {
			next = i
			char = char_next(text, &next)
		}
		is_next := is_east(char)
		if (is_sign || is_next && i > at && !is_glued) && !is_held(last, char, w) {
			return i, i, w.wraps, false
		}
		// Behind a hyphen in a word, and behind U+200B
		if c == '-' && i > at && i + 1 < len(text) && html.is_letter(text[i + 1]) {
			return i + 1, i + 1, w.wraps, false
		}
		switch char {
		case 0x200B: return i, next, w.wraps, false
		case 0x2028, 0x2029: return i, next, false, true // https://www.w3.org/TR/css-text-3/#line-break-details
		}
		is_sign = is_next || is_sign && hangs(char)
		is_glued = false
		i, last = next, char
	}
	solid = i
	breaks = is_sign && !is_held(last, 0, w)
	for i < len(text) {
		blank, glued := blank_at(text, i)
		if blank == 0 {
			break
		}
		i += blank
		breaks = !glued
	}
	if i < len(text) && text[i] == '\n' && w.lines {
		return solid, i + 1, false, true
	}
	return solid, i, breaks && w.wraps, false
}

// Where the spaces behind a word end, if that ends its line: before the sign that says so
@(private)
before_break :: #force_inline proc "contextless" (text: string, end: int) -> int {
	return end - (1 if text[end - 1] == '\n' else 3)
}

// https://www.w3.org/TR/css-sizing-3/#intrinsic-sizes, of the content of a Lines
@(private)
lines_widths :: proc "contextless" (l: ^Layout, box: u32) -> (least, most: f32) {
	word, line, floated: f32
	spaces, held: f32 // that hang or are gone if nothing follows in the line, and those of them that it is not broken behind
	begun := false // there is something in the line
	own := style(l, box)
	number := l.boxes[box].item
	noted := l.boxes[box].noted
	gone: f32 // of `spaces`: what is gone at the end of a base
	beside: Beside
	for at := number; at != 0 && noted; at = l.items[at].next { // before `pens` is used for this line
		if item := &l.items[at]; item.kind == .Atom || item.kind == .Float {
			if !l.boxes[item.box].sized {
				edges_make(l, item.box, 0)
			}
			widths_find(l, item.box)
		}
	}
	p := &l.pens
	if noted {
		pens_clear(p)
	}
	for ; number != 0 || noted && p.depth > 0; number = l.items[number].next {
		item := &l.items[number]
		s := &l.c.styles[item.style]
		if noted { // as in lines_lay
			for p.depth > 0 && !is_part_in(l, item.part, p.notes[p.depth - 1].head) {
				p.depth -= 1
				note := p.notes[p.depth]
				fit := note_fit(l, p, note.head, number, note.x, line - note.x, l.boxes[box].turned)
				line, word = note.x + fit.before + fit.after, note.word + fit.before + fit.after
				spaces, held = 0, 0
				note_leave(p, fit)
				begun &&= !p.bare
				if p.owes && p.depth == 0 && !is_noted_next(l, number, 0) {
					least = max(least, word)
					word, p.owes = 0, false
				}
			}
			if number == 0 {
				break
			}
			for p.depth < len(p.notes) {
				note := note_of(l, item.part, p.notes[p.depth - 1].head if p.depth > 0 else 0)
				if note == 0 {
					break
				}
				if from, _, _, ok := base_place(l, p, note, line); !ok || spaces == 0 || line + spaces - gone < from - 0.01 {
					gone = 0
				}
				line += spaces - gone
				word += max(held - gone, 0)
				spaces, held, gone = 0, 0, 0
				note_begin(p, note, line, word, !begun)
			}
		}
		noting := noted && p.depth > 0
		began := line + spaces
		switch item.kind {
		case .Text:
			w := wrap_of(s)
			for at := 0; at < len(item.text); {
				if !w.keeps && !begun && item.text[at] == ' ' { // at the start of a line
					at += 1
					continue
				}
				begun = true
				solid, end, breaks, ends := word_next(item.text, at, w)
				if solid > at {
					space := beside_space(l, own, &beside, number, at).wide
					line += space
					word += space if word > 0 else 0 // where the line can be broken there is none
				}
				wide := wide_of(l, own, s, item.text[at:solid], line + spaces) - hung_wide(l, box, s, item, at, solid, end)
				if solid > at {
					beside_note(&beside, item.text[at:solid], number, 0)
					if !noting && (w.all || (w.breaks && s.word[.Overflow_Wrap] == .Anywhere)) {
						first := at
						if is_east(char_next(item.text, &first)) {
							least = max(least, l.measure(l.user_ptr, s, item.text[at:first]))
						}
						least = max(least, l.measure(l.user_ptr, s, "M " if w.each && !w.any && !w.breaks else "M"))
					} else {
						word += held + wide
					}
					line += spaces + wide
					spaces, held = 0, 0
				}
				if end > solid {
					beside = {}
				}
				if stop := before_break(item.text, end) if ends else end; stop > solid {
					blank := wide_of(l, own, s, item.text[solid:stop], line + spaces)
					if w.keeps { // they only hang where the line is broken
						line += spaces + blank
						word += held + blank if !w.wraps else 0
						spaces, held = 0, 0
					} else {
						spaces += blank
						held += blank
						gone = l.measure(l.user_ptr, s, " ") if item.text[stop - 1] == ' ' else 0
					}
				}
				if (ends || breaks && !(solid == len(item.text) && is_held_behind(l, item, w))) && !noting {
					if noted && !ends && end == len(item.text) && is_noted_next(l, item.next, 0) {
						p.owes = true
					} else {
						least = max(least, word)
						word, held = 0, 0
					}
				}
				if ends && !noting {
					most = max(most, line)
					line, spaces, begun, began = 0, 0, false, 0
					if noted {
						pens_clear(p)
					}
				}
				at = end
			}
		case .Open, .Close:
			if item.kind == .Open {
				if space := beside_open(l, own, &beside, number).wide; space > 0 {
					line += space
					word += space if word > 0 else 0
					beside = {}
				}
			}
			edge, margin := item_edges(l, item, 0)
			beside = beside if edge == 0 && margin == 0 else {}
			word += edge + margin
			line += edge + margin
			begun |= edge > 0 || margin != 0
		case .Atom:
			b := &l.boxes[item.box]
			if !b.sized {
				edges_make(l, item.box, 0)
			}
			widths_find(l, item.box)
			l.boxes[box].leans |= b.leans // see widths_find
			extra := across(b.margin)
			above := style(l, box)
			line += spaces + b.most + extra
			spaces = 0
			if !wrap_of(above).wraps || noting {
				word += held + b.least + extra
			} else {
				least = max(least, word, b.least + extra)
				word = 0
			}
			held, begun = 0, true
			beside = {}
		case .Float:
			b := &l.boxes[item.box]
			if !b.sized {
				edges_make(l, item.box, 0)
			}
			widths_find(l, item.box)
			l.boxes[box].leans |= b.leans // see widths_find
			least = max(least, b.least + across(b.margin))
			floated += b.most + across(b.margin)
		case .Break:
			beside = {}
			if noting {
				break
			}
			least = max(least, word)
			most = max(most, line)
			word, line, spaces, held, begun, began = 0, 0, 0, 0, false, 0
			if noted {
				pens_clear(p)
			}
		case .Chance:
			beside = {}
			if noting {
				break
			}
			least = max(least, word)
			word, held = 0, 0
		case .Out:
		}
		if noted {
			pens_grow(l, p, item, began, line + spaces)
		}
	}
	if indent := indent_of(l, box, 0); indent > 0 {
		most += indent
	}
	return max(least, word), max(most, line) + floated
}

// How far in the first line begins. Lines behind another box in the same block are not the first ones of it.
// https://www.w3.org/TR/css-text-3/#text-indent-property
@(private)
indent_of :: proc "contextless" (l: ^Layout, box: u32, around: f32) -> f32 {
	if above := &l.boxes[l.boxes[box].parent]; above.kind == .Block || above.kind == .Cell || above.kind == .Caption {
		for at := l.boxes[above.first].next if above.has_legend else above.first; at != box && at != 0; at = l.boxes[at].next {
			if k := &l.boxes[at]; !k.out && !k.floats && (k.kind != .Lines || k.solid) {
				return 0
			}
		}
	}
	return length(style(l, box).length[.Text_Indent], around)
}

// What the ends of inline elements right behind an item take in the line, as it cannot be broken before them
@(private)
ends_behind :: proc "contextless" (l: ^Layout, item: ^Item, around: f32) -> (wide: f32) {
	for number := item.next; number != 0 && l.items[number].kind == .Close; number = l.items[number].next {
		edge, margin := item_edges(l, &l.items[number], around)
		wide += edge + margin
	}
	return
}

@(private)
Line :: struct {
	x:       f32, // the pen, from the left edge of the line
	using blanks: Blanks,
	left, right: f32, // the free space, from the corner of the Lines
	y:       f32, // from the same
	first:   int, // of the frags
	indent:  f32, // where the pen began
	filled:  bool, // there is something in it
	using reach: Reach,
	apart:   [APART_MOST]Apart,
	apart_count: int,
	began:   f32, // where the pen was before the item that it is at
	using pens: ^Pens, // those of Layout
	beside:  Beside,
	using even: Even,
	is_centered: bool, // its baseline goes through the middle of letters
	using trim: Trim,
}

// A place in the items of a Lines
@(private)
Place :: struct {
	item: u32,
	at:   int,
}

// For lines that are to be about as long as each other: see lines_even
@(private)
Even :: struct {
	balances: bool, // lines_run ends behind each forced break
	inset:    f32, // so much of the room is not used
	most:     int, // more lines than these are too many, if that is not 0
	ended:    int, // so many lines
	fails:    bool, // there are too many
	parted:   bool, // it has ended at a forced break, and not at the end of all
	stopped:  bool, // nothing more is shown: see line_close
	from:     Place, // where this line begins
	next:     Place, // and the one behind the break
	next_above: u32,
	rest:     Place, // where that begins which is left out for the dots, or PLACE_END
}

@(private)
PLACE_END :: Place{max(u32), 0}

// How far something goes up and down from a baseline
@(private)
Reach :: struct {
	ascent, descent: f32,
}

@(private)
REACH_NONE :: Reach{-1e9, -1e9}

/*
An inline element at the top or the bottom of its line, with all that is aligned to it: it has a baseline of its own
until the height of the line is known. https://www.w3.org/TR/css-inline-3/#aligned-subtree
*/
@(private)
Apart :: struct {
	item:   u32,
	bottom: bool,
	using reach: Reach,
}

@(private)
APART_MOST :: 4 // our choice: in one line. More of them share the last one

@(private)
ALONE :: 255 // Frag.apart: a box that is at the top or the bottom of its line by itself

// Where the line could have been broken last
@(private)
Mark :: struct {
	item:   u32, // 0: nowhere
	at:     int,
	above:  u32,
	frags:  int,
	x:      f32,
	blanks: Blanks,
	text:   int, // how long the last frag was
	floats: int,
	w:      f32,
	reach:  Reach,
	aparts: int,
	depth:  int, // how many elements it is in that should not be broken
}

@(private)
mark_make :: proc "contextless" (l: ^Layout, line: ^Line, item: u32, at: int, above, frag: u32) -> (mark: Mark) {
	mark = {item, at, above, l.frag_count, line.x, line.blanks, -1, l.float_count, 0, line.reach, line.apart_count, 0}
	if frag != 0 {
		mark.text, mark.w = len(l.frags[frag].text), l.frags[frag].w
	}
	return
}

// How many inline elements around something should not be broken as long as the line can be broken further out.
// https://drafts.csswg.org/css-text-4/#wrap-inside
@(private)
depth_of :: proc "contextless" (l: ^Layout, above: u32) -> (depth: int) {
	for at := above; at != 0; at = l.items[at].above {
		depth += 1 if l.c.styles[l.items[at].style].word[.Wrap_Inside] == .Avoid else 0
	}
	return
}

// The line can be broken here too: that counts if it could not be broken further out before.
@(private)
mark_set :: proc "contextless" (mark: ^Mark, new: Mark, depth: int) {
	if mark.item == 0 || depth <= mark.depth {
		mark^ = new
		mark.depth = depth
	}
}

// Back to where a line could be broken
@(private)
mark_return :: proc "contextless" (l: ^Layout, line: ^Line, mark: ^Mark) {
	l.frag_count, l.float_count = mark.frags, mark.floats
	line.x, line.blanks, line.reach, line.apart_count = mark.x, mark.blanks, mark.reach, mark.aparts
	if mark.text >= 0 && l.frag_count > line.first {
		last := &l.frags[l.frag_count - 1]
		if last.kind == .Text {
			last.text = last.text[:mark.text]
			last.w = mark.w
		}
	}
	gone_give(l, line)
}

@(private)
frag_add :: proc "contextless" (l: ^Layout, frag: Frag) -> u32 {
	if l.frag_count == len(l.frags) {
		l.cut = true
		return 0
	}
	l.frags[l.frag_count] = frag
	l.frag_count += 1
	return u32(l.frag_count - 1)
}

// How far up something stands because of the elements around it, from the baseline of the line or from that of the
// element that is at the top or bottom of the line. https://www.w3.org/TR/CSS22/visudet.html#propdef-vertical-align
@(private)
raised :: proc "contextless" (l: ^Layout, line: ^Line, box, above: u32) -> (up: f32, apart: u8) {
	for at := above; at != 0; at = l.items[at].above {
		s := &l.c.styles[l.items[at].style]
		outer := &l.c.styles[l.items[l.items[at].above].style] if l.items[at].above != 0 else style(l, box)
		#partial switch s.word[.Vertical_Align] {
		case .Sub:   up -= outer.size / 5
		case .Super: up += outer.size / 3
		case .Baseline:
			v := s.length[.Vertical_Shift]
			up += v.px + f32(v.part) * css.line_of(s) / 10000
		case .Middle:
			own := half_leading(l, line, s)
			up += outer.size / 4 - (own.ascent - own.descent) / 2
		case .Text_Top:
			ascent, _ := letters_reach(l, line, outer)
			up += ascent - half_leading(l, line, s).ascent
		case .Text_Bottom:
			_, descent := letters_reach(l, line, outer)
			up += half_leading(l, line, s).descent - descent
		case .Top, .Bottom: return up, apart_of(line, at, s.word[.Vertical_Align] == .Bottom)
		}
	}
	return
}

@(private)
apart_of :: proc "contextless" (line: ^Line, item: u32, bottom: bool) -> u8 {
	for one, i in line.apart[:line.apart_count] {
		if one.item == item {
			return u8(i + 1)
		}
	}
	if line.apart_count < APART_MOST {
		line.apart[line.apart_count] = {item, bottom, REACH_NONE}
		line.apart_count += 1
	}
	return u8(line.apart_count)
}

// The box of an inline element is only drawn if there is something to see.
@(private)
is_seen :: proc "contextless" (s: ^css.Style) -> bool {
	if s.color[.Background_Color] >> 24 != 0 || s.picture.count > 0 || s.shadowed {
		return true
	}
	return s.length[.Border_Top_Width].px + s.length[.Border_Right_Width].px + s.length[.Border_Bottom_Width].px + s.length[.Border_Left_Width].px > 0
}

// How far the inline elements around something move it from its place, without a change to what is beside it.
// https://www.w3.org/TR/css-position-3/#relpos-insets
@(private)
moved_by :: proc "contextless" (l: ^Layout, above, holder: u32) -> (x, y: f32) {
	for at := above; at != 0; at = l.items[at].above {
		if s := &l.c.styles[l.items[at].style]; s.word[.Position] == .Relative {
			dx, dy := relative_by(l, s, holder)
			x += dx
			y += dy
		}
	}
	return
}

// The same for one that is positioned itself, in the box `holder`
@(private)
relative_by :: proc "contextless" (l: ^Layout, s: ^css.Style, holder: u32) -> (x, y: f32) {
	w, h := inside_of(l, holder)
	if holder != 0 && is_auto(style(l, holder).length[.Height]) {
		h = -1
	}
	left, right := s.length[.Left], s.length[.Right]
	is_left := !is_auto(left) && (is_auto(right) || holder == 0 || !from_right(style(l, holder)))
	x = length(left, w) if is_left else -length(right, w)
	if top, ok := height_of(s.length[.Top], h); ok {
		y = top
	} else if bottom, is_known := height_of(s.length[.Bottom], h); is_known {
		y = -bottom
	}
	return
}

// How large it is inside of the padding of a box, or of the window
@(private)
inside_of :: proc "contextless" (l: ^Layout, box: u32) -> (w, h: f32) {
	if box == 0 {
		return l.width, l.height
	}
	b := &l.boxes[box]
	return max(b.w - across(b.pad), 0), max(b.h - upright(b.pad), 0)
}

// Whether an inline element needs a box in its lines: there is something to see, or what is positioned in it or
// anchored to it needs its place
@(private)
is_drawn :: proc "contextless" (l: ^Layout, s: ^css.Style) -> bool {
	if is_seen(s) || css.has_border_image(l.c, s) || s.word[.Position] != .Static {
		return true
	}
	r := css.rare_of(l.c, s)
	return s.rare != 0 && (r.outline.style != .None || l.c.has_anchored && r.anchor_name.count > 0 || css.effects_of(l.c, s) & {.Root, .Holds} != {})
}

@(private)
open_draw :: proc "contextless" (l: ^Layout, box, number: u32, line: ^Line, around: f32, begins: bool) {
	item := &l.items[number]
	s := &l.c.styles[item.style]
	item.frag = 0
	if s.look.lines != {} || s.lined != 0 { // the lines at its texts stay where they are if it goes up or down
		up, apart := raised(l, line, box, number)
		s.risen, s.apart = up, apart != 0
	}
	seen := is_drawn(l, s) || l.boxes[box].turned // then it is for line_order
	if l.d.quirks && !seen { // https://quirks.spec.whatwg.org/#the-line-height-calculation-quirk
		return
	}
	ascent, descent := letters_reach(l, line, s)
	up, apart := raised(l, line, box, number)
	over, under := ascent, descent // of what is drawn
	if s.word[.Text_Box_Trim] != .None { // https://drafts.csswg.org/css-inline-3/#text-box-trim
		over, under = inline_trimmed(l, box, line, s, ascent, descent)
	}
	if !l.d.quirks { // it counts without a text as well: https://www.w3.org/TR/CSS22/visudet.html#leading
		line_grow(line, s, ascent, descent, up, apart)
	}
	if !seen {
		return
	}
	edges := &l.c.styles[item.twin] if item.twin != 0 else s
	top := length(edges.length[.Padding_Top], around) + edges.length[.Border_Top_Width].px
	bottom := length(edges.length[.Padding_Bottom], around) + edges.length[.Border_Bottom_Width].px
	item.frag = frag_add(l, {
		kind = .Back, node = item.node, style = item.style, x = line.x, y = up + over + top, w = -1,
		h = over + under + top + bottom, ends = {.Left} if begins else {}, apart = apart, level = item.level, gap = 255, above = number, part = item.part,
	})
}

// Draws the inline elements around again that go on in the next line.
@(private)
chain_draw :: proc "contextless" (l: ^Layout, box, above: u32, line: ^Line, around: f32) {
	chain: [32]u32
	count := 0
	for at := above; at != 0 && count < len(chain); at = l.items[at].above {
		chain[count] = at
		count += 1
	}
	for i := count - 1; i >= 0; i -= 1 {
		open_draw(l, box, chain[i], line, around, false)
	}
}

@(private)
STEPS_MOST :: 4_000_000 // our choice: words and more in one box

// Lays out the lines of a box, whose corner is at `x` and f.y in the flow.
@(private)
lines_lay :: proc "contextless" (l: ^Layout, box: u32, f: ^Flow, x, around, height_around: f32) {
	b := &l.boxes[box]
	b.w = around
	b.baseline, b.last_line = -1, -1
	own := style(l, box)
	top := f.y + (0 if b.solid else f.more + f.less)
	// What is in the lines comes first, so that the frags of this box stay together.
	for number := b.item; number != 0; number = l.items[number].next {
		item := &l.items[number]
		if item.kind == .Atom || item.kind == .Float {
			l.boxes[item.box].hidden = false
			lay_alone(l, item.box, around, height_around = height_around)
		}
	}
	b.stopped = false
	b.frag_first = u32(l.frag_count)
	line := Line{reach = REACH_NONE, pens = &l.pens, is_centered = b.axes.down && css.is_centered(own)}
	strut := half_leading(l, &line, own)
	least_height := max(strut.ascent + strut.descent, 1)
	if b.solid {
		trim_begin(l, box, &line, own, strut)
	}
	line.rest = PLACE_END
	line.next.item = b.item
	line.balances = own.word[.Text_Wrap_Style] == .Balance && may_balance(l)
	if line.balances && l.clamp.counts {
		line.balances, l.clamp.uneven = false, true
	}
	indent := indent_of(l, box, around)
	for {
		if line.balances {
			lines_even(l, box, f, &line, x, around, top, least_height, indent)
		} else {
			lines_run(l, box, f, &line, x, around, top, least_height, indent)
		}
		if !line.parted {
			break
		}
		indent = 0
	}
	b.h = line.y
	b.frag_count = u32(l.frag_count) - b.frag_first
}

// Like may_repeat, but half of what that allows is left for what has to be right, as the height of a clamped box: lines that are not
// balanced are only less pretty.
@(private = "file")
may_balance :: proc "contextless" (l: ^Layout) -> bool {
	return l.laid < l.laid_most / 2
}

/*
Lays out the lines up to the next forced break so that they are about as long as each other: in the least room that does not
take more lines, and leaves no more out if the box ends there. https://drafts.csswg.org/css-text-4/#valdef-text-wrap-style-balance
*/
@(private = "file")
lines_even :: proc "contextless" (l: ^Layout, box: u32, f: ^Flow, line: ^Line, x, around, top, least, indent: f32) {
	LINES_MOST :: 10 // our choice: more than these stay as they are
	NEAR       :: 0.25 // our choice
	b := &l.boxes[box]
	line_was, flow, clamp_was, box_was := line^, f^, l.clamp, b^
	frags, floats := l.frag_count, l.float_count
	lines_run(l, box, f, line, x, around, top, least, indent)
	most, rest := line.ended, line.rest
	if most < 2 || most > LINES_MOST {
		return
	}
	low, high := f32(0), around
	for is_last := false; !is_last && !l.cut; {
		is_last = high - low <= NEAR || !may_balance(l)
		line^, f^, l.clamp = line_was, flow, clamp_was
		l.frag_count, l.float_count = frags, floats
		b.baseline, b.last_line, b.stopped = box_was.baseline, box_was.last_line, false
		for number := line.next.item; number != 0 && clamp_was.root != 0; number = l.items[number].next {
			if item := &l.items[number]; item.kind == .Atom || item.kind == .Float {
				l.boxes[item.box].hidden = false
			}
		}
		line.inset = low if is_last else (low + high) / 2
		line.most = most if !is_last else 0
		lines_run(l, box, f, line, x, around, top, least, indent)
		if is_last {
			break
		}
		if line.fails || line.rest.item < rest.item || line.rest.item == rest.item && line.rest.at < rest.at {
			high = line.inset
		} else {
			low = line.inset
		}
	}
}

// Begins a line at a place in the items.
@(private = "file")
line_open :: proc "contextless" (l: ^Layout, box: u32, f: ^Flow, line: ^Line, x, around, top, least, indent: f32, from: Place, above: u32) {
	line.first = l.frag_count
	line_begin(l, f, line, x, around, top, least)
	line.x, line.indent, line.blanks, line.filled = indent, indent, {}, false
	line.reach, line.apart_count = REACH_NONE, 0
	line.began = 0
	line.beside = {}
	line.from = from
	pens_clear(line.pens)
	chain_draw(l, box, above, line, around)
}

// Lays out the lines from line.next on: all of them, or those up to a forced break if they are balanced.
@(private = "file")
lines_run :: proc "contextless" (l: ^Layout, box: u32, f: ^Flow, into: ^Line, x, around, top, least_height, indent: f32) {
	b := &l.boxes[box]
	own := style(l, box)
	line := into^
	defer into^ = line
	strut := half_leading(l, &line, own)
	line.ended, line.fails, line.parted, line.stopped, line.rest = 0, false, false, false, PLACE_END
	number, at, above := line.next.item, line.next.at, line.next_above
	line_open(l, box, f, &line, x, around, top, least_height, indent, line.next, above)
	mark := Mark{}
	fits := Mark{} // the last one that leaves room for the dots, if this line needs some
	dots := dots_wide(l, own) if l.clamp.root != 0 else 0
	budget := 0
	// Ends the line before a place in an item. True if the lines end here.
	finish :: proc "contextless" (l: ^Layout, box: u32, f: ^Flow, line: ^Line, fits: ^Mark, x, around, top, least: f32, number: u32, at: int, above: u32, forced: bool) -> bool {
		line.stopped = line_close(l, box, line, fits, number, at, above, forced, top)
		line.ended += 1
		if line.stopped {
			return true
		}
		if line.balances && forced {
			line.parted, line.next, line.next_above = true, {number, at}, above
			return true
		}
		if line.most > 0 && line.ended >= line.most {
			line.fails = true
			return true
		}
		fits^ = {}
		line_open(l, box, f, line, x, around, top, least, 0, {number, at}, above)
		return false
	}
	// An annotation is not broken. It gets its place when all of it is in the line.
	room_of :: #force_inline proc "contextless" (line: ^Line) -> f32 {
		return line.right - line.left - line.inset if line.depth == 0 else 1e9
	}
	loop: for number != 0 || line.depth > 0 {
		budget += 1
		if budget > STEPS_MOST {
			l.cut = true
			break
		}
		item := &l.items[number]
		if b.noted {
			for line.depth > 0 && !is_part_in(l, item.part, line.notes[line.depth - 1].head) {
				note := line.notes[line.depth - 1]
				if line.gone_text != nil && line.gone_at >= note.x - 0.01 {
					line.x -= line.gone
				}
				fit := note_fit(l, line.pens, note.head, number, note.x, line.x - note.x, b.turned)
				if note.x + fit.before + fit.after > line.right - line.left - line.inset + 0.01 && mark.item != 0 { // with its base
					number, at, above = mark.item, mark.at, mark.above
					mark_return(l, &line, &mark)
					if finish(l, box, f, &line, &fits, x, around, top, least_height, number, at, above, false) {
						break loop
					}
					mark = {}
					continue loop
				}
				note_end(l, box, &line, fit, note.x, number)
				if tall := max(line.ascent, strut.ascent) + max(line.descent, strut.descent); line.depth == 0 && tall > least_height + 0.01 && l.float_count > f.floats { // a float further down can be in its way
					line_begin(l, f, &line, x, around, top, tall)
				}
				if line.owes && line.depth == 0 && !is_noted_next(l, number, 0) {
					line.owes = false
					if number != 0 {
						new := mark_make(l, &line, number, 0, above, 0)
						fits = new if has_room(&line, dots) else fits
						mark_set(&mark, new, depth_of(l, above))
					}
				}
			}
			if number == 0 {
				break
			}
			for line.depth < len(line.notes) {
				note := note_of(l, item.part, line.notes[line.depth - 1].head if line.depth > 0 else 0)
				if note == 0 {
					break
				}
				if from, _, _, ok := base_place(l, line.pens, note, line.x); ok && line.gone_text != nil && line.gone_at >= from - 0.01 {
					line.x -= line.gone
					line.blanks = {}
				}
				note_begin(line.pens, note, line.x, 0, !line.filled)
			}
			line.began = line.x
		}
		noting := line.depth > 0
		s := &l.c.styles[item.style]
		room := room_of(&line)
		switch item.kind {
		case .Open:
			left, margin_left := item_edges(l, item, around)
			if line.x == 0 && !line.filled {
				line.blanks = {}
			}
			if space := beside_open(l, own, &line.beside, number); space.wide > 0 {
				none := u32(0)
				line.x += space.wide
				beside_put(l, &line, &none, space, b.turned)
				line.beside = {}
			}
			line.beside = line.beside if left == 0 && margin_left == 0 else {}
			line.x += margin_left
			open_draw(l, box, number, &line, around, !item.again)
			line.x += left
			line.filled |= left > 0 || margin_left != 0
			above = number
		case .Close:
			right, margin_right := item_edges(l, item, around)
			line.beside = line.beside if right == 0 && margin_right == 0 else {}
			line.x += right
			line.filled |= right > 0 || margin_right != 0
			if open := &l.items[above]; open.frag != 0 && open.frag >= u32(line.first) {
				frag := &l.frags[open.frag]
				frag.w = line.x - frag.x if frag.w < 0 else frag.w // or it is around annotations
				frag.ends += {.Right}
			}
			line.x += margin_right
			above = item.above
		case .Text:
			wrap := wrap_of(s)
			if noting {
				wrap.wraps, wrap.breaks, wrap.all = false, false, false
			}
			ascent, descent := letters_reach(l, &line, s)
			up, apart := raised(l, &line, box, item.above)
			frag := u32(0)
			depth := depth_of(l, item.above)
			for at < len(item.text) {
				budget += 1
				if budget > STEPS_MOST {
					l.cut = true
					break loop
				}
				if (!line.filled || line.bare) && !wrap.keeps && item.text[at] == ' ' { // at the start of a line
					at += 1
					frag = 0
					continue
				}
				solid, end, breaks, ends_line := word_next(item.text, at, wrap)
				space := beside_space(l, own, &line.beside, number, at) if solid > at else {}
				line.x += space.wide // for now, as it is not there if the line is broken here
				wide := wide_of(l, own, s, item.text[at:solid], line.left + line.x)
				room = room_of(&line)
				hung := hung_wide(l, box, s, item, at, solid, end)
				if over := line.x + wide - room; hung == 0 && over > 0.01 && wrap.wraps {
					hung = trimmed_wide(l, s, item.text[at:solid], over)
				}
				if line.x + wide - hung <= room + 0.01 {
					room += hung
				}
				if wrap.all && wrap.wraps && line.x + wide > room + 0.01 && solid > at && (mark.item == 0 || depth <= mark.depth) { // it is broken there before the word would go to the next line
					cut, cut_wide := letters_fit(l, own, s, item.text[at:solid], line.left + line.x, room - line.x, !line.filled && room >= around, !wrap.any, wrap)
					if cut > 0 && at + cut < solid {
						beside_put(l, &line, &frag, space, b.turned)
						text_put(l, &line, own, &frag, item, at, at + cut, cut_wide, ascent, descent, up, apart, s)
						at += cut
						if finish(l, box, f, &line, &fits, x, around, top, least_height, number, at, above, false) {
							break loop
						}
						up, apart = raised(l, &line, box, item.above)
						mark = {}
						frag = 0
						continue
					}
				}
				ends := ends_behind(l, item, around) if end == len(item.text) && end == solid else 0
				if stop := before_break(item.text, end) if ends_line else end; wrap.keeps && !wrap.wraps && stop > solid && line.filled && mark.item != 0 && mark.item != number {
					ends = wide_of(l, own, s, item.text[solid:stop], line.left + line.x + wide) // these do not hang
				}
				if !noting && !wrap.all && line.x + wide + ends > room + 0.01 && (!line.filled || mark.item == 0) {
					room += line.inset // it can go nowhere else
				}
				if line.x + wide + ends > room + 0.01 && end > at && (solid > at || ends > 0) && (line.filled || room < around) {
					if mark.item != 0 && wrap.wraps || (mark.item != 0 && mark.item != number) {
						// Back to where it could be broken
						number, at, above = mark.item, mark.at, mark.above
						mark_return(l, &line, &mark)
						if finish(l, box, f, &line, &fits, x, around, top, least_height, number, at, above, false) {
							break loop
						}
						mark = {}
						continue loop
					}
					if !line.filled && room < around { // below the floats there is more room
						_, _, until := beside(l, f, top + line.y, top + line.y + least_height, x, x + around, true)
						if until > top + line.y {
							line.y = until - top if until - top > line.y else line.y + 1 // it can round to nothing
							kept := line.x
							line_begin(l, f, &line, x, around, top, least_height)
							line.x = kept
							continue
						}
					}
				}
				if (wrap.breaks || wrap.all) && wrap.wraps && line.x + wide > room + 0.01 && solid > at + 1 {
					// As many letters as fit
					if line.filled && !wrap.all && mark.item == 0 && line.x > 0 && wide <= room && above == 0 {
						// a whole line is enough for it
						line.x -= space.wide
						if finish(l, box, f, &line, &fits, x, around, top, least_height, number, at, above, false) {
							break loop
						}
						up, apart = raised(l, &line, box, item.above)
						continue
					}
					cut, cut_wide := letters_fit(l, own, s, item.text[at:solid], line.left + line.x, room - line.x, !line.filled, !wrap.any && !wrap.breaks, wrap)
					cut += at
					if cut > at {
						beside_put(l, &line, &frag, space, b.turned)
						text_put(l, &line, own, &frag, item, at, cut, cut_wide, ascent, descent, up, apart, s)
						beside_note(&line.beside, item.text[at:cut], number, frag)
					} else {
						line.x -= space.wide
					}
					if cut < solid {
						at = cut
						if finish(l, box, f, &line, &fits, x, around, top, least_height, number, at, above, false) {
							break loop
						}
						up, apart = raised(l, &line, box, item.above)
						mark = {}
						frag = 0
						continue
					}
					at = solid
				} else if solid > at {
					line.bare = false
					beside_put(l, &line, &frag, space, b.turned)
					text_put(l, &line, own, &frag, item, at, solid, wide, ascent, descent, up, apart, s)
					line.hung = hung
					beside_note(&line.beside, item.text[at:solid], number, frag)
				}
				at = solid
				if end > at {
					line.beside = {}
				}
				if stop := before_break(item.text, end) if ends_line else end; stop > at {
					blanks_put(l, &line, own, &frag, item, at, stop, wrap, b.turned, ascent, descent, up, apart, s)
				}
				if ends_line && !noting {
					line_grow(&line, s, ascent, descent, up, apart)
					line.filled = true
					at = end
					if finish(l, box, f, &line, &fits, x, around, top, least_height, number, at, above, true) {
						break loop
					}
					up, apart = raised(l, &line, box, item.above)
					mark = {}
					frag = 0
					continue
				}
				at = end
				if breaks && !line.bare && !(solid == len(item.text) && is_held_behind(l, item, wrap)) {
					if b.noted && at == len(item.text) && is_noted_next(l, item.next, 0) {
						line.owes = true
						continue
					}
					new := mark_make(l, &line, number, at, above, frag)
					fits = new if has_room(&line, dots) else fits
					outer := item.above
					for next := item.next; at == len(item.text) && next != 0 && l.items[next].kind == .Close; next = l.items[next].next {
						outer = l.items[next].above // it is behind these elements
					}
					mark_set(&mark, new, depth if outer == item.above else depth_of(l, outer))
				}
			}
			at = 0
		case .Atom:
			line.bare = false
			k := &l.boxes[item.box]
			wide := k.w + across(k.margin)
			outer := &l.c.styles[l.items[item.above].style] if item.above != 0 else own
			wraps := wrap_of(outer).wraps && !noting
			depth := depth_of(l, item.above)
			if line.filled && line.x + wide > room + 0.01 && wraps {
				if mark.item != 0 && mark.item != number && mark.depth < depth {
					number, at, above = mark.item, mark.at, mark.above
					mark_return(l, &line, &mark)
					if finish(l, box, f, &line, &fits, x, around, top, least_height, number, at, above, false) {
						break loop
					}
					mark = {}
					continue loop
				}
				// It can be broken in front of a box.
				if finish(l, box, f, &line, &fits, x, around, top, least_height, number, 0, above, false) {
					break loop
				}
				mark = {}
				room = room_of(&line)
			} else if wraps && has_room(&line, dots) {
				fits = mark_make(l, &line, number, 0, above, 0)
			}
			room += line.inset if !line.filled else 0 // it can go nowhere else
			tall := max(least_height, k.h + upright(k.margin))
			if !line.filled && tall > least_height && l.float_count > f.floats { // a float further down can be in its way
				kept := line.x
				line_begin(l, f, &line, x, around, top, tall)
				line.x = kept
				room = line.right - line.left
			}
			for !line.filled && wide > room + 0.01 && room < around {
				_, _, until := beside(l, f, top + line.y, top + line.y + tall, x, x + around, true)
				if until <= top + line.y {
					break
				}
				line.y = until - top if until - top > line.y else line.y + 1 // it can round to nothing
				kept := line.x
				line_begin(l, f, &line, x, around, top, tall)
				line.x = kept
				room = line.right - line.left
			}
			atom_put(l, box, &line, number, wide, outer)
			line.beside = {}
			line.x += wide
			line.blanks = {}
			line.filled = true
			if wraps {
				if item.next != 0 {
					new := mark_make(l, &line, item.next, 0, above, 0)
					fits = new if has_room(&line, dots) else fits
					mark_set(&mark, new, depth)
				} else {
					mark = {}
				}
			}
		case .Float:
			k := &l.boxes[item.box]
			y := top + line.y
			if line.filled && line.x - line.spaces + k.w + across(k.margin) > room + line.inset {
				y += max(line.ascent + line.descent, least_height)
			}
			float_place(l, item.box, f, x, around, y)
			k.x -= x
			k.y -= top
			if line.y == 0 || !line.filled || k.y - k.margin[.Top] < line.y + 0.01 { // the line gets shorter
				line_begin(l, f, &line, x, around, top, least_height)
			}
		case .Out:
			k := &l.boxes[item.box]
			k.x, k.y = line.left + line.x, line.y
			if l.c.styles[k.style].word[.Display] == .Block && !l.c.styles[k.style].was_inline && line.filled { // it would have begun a line
				k.x, k.y = line.left, line.y + max(line.ascent + line.descent, least_height)
			}
			if b.from_right {
				k.x = line.left + line.right - k.x
			}
			wait(l, item.box)
		case .Break:
			if noting {
				break
			}
			line.filled = true
			ascent, descent := letters_reach(l, &line, s)
			line_grow(&line, s, ascent, descent, 0, 0)
			ends := finish(l, box, f, &line, &fits, x, around, top, least_height, item.next, 0, above, true)
			if line.stopped {
				break loop
			}
			mark = {}
			if clear := s.word[.Clear]; clear != .None {
				inner := Flow{y = top + line.y, floats = f.floats}
				clear_pass(l, &inner, clear, 0)
				line.y = inner.y - top
				line_begin(l, f, &line, x, around, top, least_height)
			}
			if ends {
				break loop
			}
		case .Chance:
			line.beside = {}
			if noting {
				break
			}
			new := mark_make(l, &line, item.next, 0, above, 0)
			mark_set(&mark, new, depth_of(l, item.above))
			fits = new if item.next != 0 && wrap_of(s).wraps && has_room(&line, dots) else fits
		}
		if b.noted {
			pens_grow(l, line.pens, item, line.began, line.x)
		}
		number = l.items[number].next
		at = 0
	}
	l.laid += 1 + budget
	if line.parted || line.fails {
		return
	}
	if line.filled && number == 0 {
		line.ended += 1
		line_close(l, box, &line, &fits, 0, 0, above, true, top)
	} else if !b.stopped {
		l.frag_count = max(line.first, int(b.frag_first)) // boxes of nothing
	}
}

@(private)
half_leading :: proc "contextless" (l: ^Layout, line: ^Line, s: ^css.Style) -> Reach {
	ascent, descent := letters_reach(l, line, s)
	return leading(s, ascent, descent)
}

// How far letters go up and down from the baseline of a line. https://www.w3.org/TR/css-writing-modes-4/#text-baselines
@(private)
letters_reach :: proc "contextless" (l: ^Layout, line: ^Line, s: ^css.Style) -> (ascent, descent: f32) {
	ascent, descent = l.metrics(l.user_ptr, s)
	if line.is_centered {
		ascent = (ascent + descent) / 2
		descent = ascent
	}
	return
}

// How far a text reaches from its baseline, with the height of its line. https://www.w3.org/TR/CSS22/visudet.html#leading
@(private)
leading :: proc "contextless" (s: ^css.Style, ascent, descent: f32) -> Reach {
	if s.line_factor == css.LINE_NORMAL {
		over, under := css.line_gaps(s.family, &s.own, css.letters_size(s))
		return {ascent + over, descent + under}
	}
	spare := css.line_of(s) - ascent - descent
	return {ascent + spare / 2, descent + spare / 2}
}

@(private)
line_grow :: proc "contextless" (line: ^Line, s: ^css.Style, ascent, descent, up: f32, apart: u8) {
	reach := leading(s, ascent, descent)
	reach_grow(line, apart, reach.ascent + up, reach.descent - up)
}

@(private)
reach_grow :: proc "contextless" (line: ^Line, apart: u8, ascent, descent: f32) {
	if line.depth > 0 { // see note_end
		return
	}
	reach := &line.reach if apart == 0 else &line.apart[apart - 1].reach
	reach^ = {max(reach.ascent, ascent), max(reach.descent, descent)}
}

@(private)
text_put :: proc "contextless" (l: ^Layout, line: ^Line, own: ^css.Style, frag: ^u32, item: ^Item, from, to: int, wide, ascent, descent, up: f32, apart: u8, s: ^css.Style) {
	line_grow(line, s, ascent, descent, up, apart)
	if s.line_factor == css.LINE_NORMAL && css.has_rest(s) && has_others(l, s, item.text[from:to]) { // that fits all fonts in it
		rest := css.rest_style(s)
		rest_ascent, rest_descent := letters_reach(l, line, &rest)
		line_grow(line, &rest, rest_ascent, rest_descent, up, apart)
	}
	marks_grow(l, line, s, item.text[from:to], up + ascent, up - descent, apart)
	run_put(l, line, own, frag, item, from, to, ascent, descent, up, apart, s, wide)
	if wide != 0 || !is_all_unseen(item.text[from:to]) {
		line.blanks = {}
	}
	line.filled = true
}

// Whether there are letters in a text that the font of the page is not for
@(private = "file")
has_others :: proc "contextless" (l: ^Layout, s: ^css.Style, text: string) -> bool {
	for at := 0; at < len(text); {
		if c := char_next(text, &at); c > ' ' && !css.font_has(l.c, s.own.part, c) {
			return true
		}
	}
	return false
}

// Adds a part of a text to the frag that has what is before it, or to a new one.
@(private)
frag_put :: proc "contextless" (l: ^Layout, line: ^Line, frag: ^u32, item: ^Item, from, to: int, wide, ascent, descent, up: f32, apart: u8) {
	if frag^ != 0 && frag^ == u32(l.frag_count - 1) {
		last := &l.frags[frag^]
		offset := int(uintptr(raw_data(last.text)) - uintptr(raw_data(item.text)))
		last.text = item.text[offset:to]
		last.w = line.x + wide - last.x
	} else {
		x, first, wide := line.x, from, wide
		if from > 0 && line.gone_text == &raw_data(item.text)[from - 1] && item.text[from] != '\t' { // the space before it was in none
			x, first, wide = x - line.gone, from - 1, wide + line.gone
		} else {
			gone_take(l, line)
		}
		frag^ = frag_add(l, {
			kind = .Text, node = item.node, style = item.style, x = x, y = up + ascent, w = wide, h = ascent + descent,
			ascent = ascent, text = item.text[first:to], apart = apart, level = item.level, above = item.above,
			gap = item.gap if from == 0 else 255, part = item.part,
		})
	}
}

@(private)
atom_put :: proc "contextless" (l: ^Layout, box: u32, line: ^Line, number: u32, wide: f32, outer: ^css.Style) {
	gone_take(l, line)
	item := &l.items[number]
	k := &l.boxes[item.box]
	s := &l.c.styles[k.style]
	h := k.h + upright(k.margin)
	up, apart := raised(l, line, box, item.above)
	ends: bit_set[End; u16]
	// Its bottom is on the baseline, or that of its last line is.
	below := f32(0)
	ascent, descent := letters_reach(l, line, outer)
	if k.kind == .Control && .Layout not_in keeps_of(l, item.box) {
		own_up, own_down := l.metrics(l.user_ptr, s)
		if kind := html.control_of(l.d, k.node); kind == .Checkbox || kind == .Radio {
			below = k.margin[.Bottom] + 2
		} else if kind != .Area {
			below = k.margin[.Bottom] + k.pad[.Bottom] + max((k.h - upright(k.pad) - own_up - own_down) / 2, 0) + own_down
		}
	} else if k.baseline >= 0 && k.kind == .Flex { // the first one: https://www.w3.org/TR/css-flexbox-1/#flex-baselines
		below = k.h - k.baseline + k.margin[.Bottom]
	} else if k.last_line >= 0 && s.word[.Overflow_X] == .Visible {
		below = k.h - k.last_line + k.margin[.Bottom]
		if k.kind == .Table {
			below = k.h - k.baseline + k.margin[.Bottom]
		}
	}
	if line.is_centered && k.last_line < 0 { // https://www.w3.org/TR/css-inline-3/#baseline-synthesis-box
		below = h / 2 if k.kind != .Table else k.h / 2 + k.margin[.Bottom] // that of a table is from its cells, so its margins do not count
	}
	#partial switch s.word[.Vertical_Align] {
	case .Middle:   below = h / 2 - (outer.size / 4 if !line.is_centered else 0)
	case .Top:      ends = {.To_Top}
	case .Bottom:   ends = {.To_Bottom}
	case .Text_Top: below = h - ascent
	case .Text_Bottom: below = descent
	case .Sub:      below += outer.size / 5
	case .Super:    below -= outer.size / 3
	case .Baseline:
		v := s.length[.Vertical_Shift]
		below -= v.px + f32(v.part) * css.line_of(s) / 10000
	}
	below -= up
	if ends == {} {
		reach_grow(line, apart, h - below, below)
	} else {
		apart = ALONE
	}
	frag_add(l, {kind = .Picture, box = item.box, x = line.x, y = h - below, w = wide, h = h, ends = ends, apart = apart, level = item.level, gap = item.gap, part = item.part})
}

// The free space of a new line
@(private)
line_begin :: proc "contextless" (l: ^Layout, f: ^Flow, line: ^Line, x, around, top, least: f32) {
	left, right, _ := beside(l, f, top + line.y, top + line.y + least, x, x + around, true)
	line.left, line.right = left - x, right - x
}

// Puts the frags of a line into their places. https://www.w3.org/TR/CSS22/visudet.html#line-height
@(private)
line_end :: proc "contextless" (l: ^Layout, box: u32, line: ^Line, forced: bool, above: u32) {
	own := style(l, box)
	turned, from_right := l.boxes[box].turned, l.boxes[box].from_right
	if !line.filled && l.frag_count == line.first && !forced {
		return
	}
	if l.frag_count == line.first && strip_of(l, box) != 0 { // so that a line with nothing in it can be cut and counted as the others
		frag_add(l, {kind = .Text, style = l.boxes[box].style})
	}
	hangs := hanging(line, forced)
	is_over := false
	if holder := l.boxes[l.boxes[box].parent]; own.word[.Text_Overflow] == .Ellipsis && own.word[.Overflow_Y if l.boxes[box].axes.down else .Overflow_X] != .Visible && !from_right &&
	   (holder.kind == .Block || holder.kind == .Cell || holder.kind == .Caption) {
		is_over = line.x - hangs > line.right - line.left + 0.5
	}
	hangs -= line.gone // that is not there any more
	dots := 0
	if is_over { // They stand on the line with the font of the block.
		ascent, descent := letters_reach(l, line, own)
		dots = int(frag_add(l, {kind = .Text, style = l.boxes[box].style, y = ascent, h = ascent + descent, ascent = ascent}))
	}
	for at := above; at != 0; at = l.items[at].above { // they go on in the next line
		if frag := l.items[at].frag; frag != 0 && int(frag) >= line.first && int(frag) < l.frag_count {
			l.frags[frag].w = line.x - line.gone - l.frags[frag].x
			l.frags[frag].ends -= {.Right}
		}
	}
	if turned {
		dots = line_order(l, box, line, dots)
		if l.boxes[box].noted {
			notes_order(l, box, line)
		}
	}
	frags := l.frags[line.first:l.frag_count]
	if !l.d.quirks || line.reach == REACH_NONE { // https://quirks.spec.whatwg.org/#the-line-height-calculation-quirk
		strut := half_leading(l, line, own)
		reach_grow(line, 0, strut.ascent, strut.descent)
	}
	// What is higher than the line makes room on the other side of it.
	height := line.ascent + line.descent
	for frag in frags {
		if frag.apart == ALONE && frag.h > height {
			line.ascent += frag.h - height if .To_Bottom in frag.ends else 0
			height = frag.h
		}
	}
	for one in line.apart[:line.apart_count] {
		if h := one.ascent + one.descent; h > height {
			line.ascent += h - height if one.bottom else 0
			height = h
		}
	}
	end := line.x - line.gone
	spare := line.right - line.left - (end - hangs)
	shift := line.left - (hangs if from_right else 0)
	align := own.word[.Text_Align]
	if last := own.word[.Text_Align_Last]; forced && last != .Auto { // https://www.w3.org/TR/css-text-3/#text-align-last-property
		align = last
	} else if forced && align == .Justify {
		align = .Start
	}
	gone_at := line.gone_at
	if spare > 0 && align == .Justify && !turned && dots == 0 && spaces_widen(l, line, end, end - hangs, spare) {
		end, gone_at, spare = end + spare, gone_at + spare, 0
		frags = l.frags[line.first:l.frag_count]
	}
	if spare <= 0 { // what is too long goes beyond the end
		shift += spare if from_right else 0
	} else {
		#partial switch align {
		case .Left:
		case .Center: shift += spare / 2
		case .Right: shift += spare
		case .End: shift += spare if !from_right else 0
		case: shift += spare if from_right else 0
		}
	}
	from, trimmed := line_trim_start(l, box, line, own, height)
	baseline := from + line.ascent
	for &frag in frags {
		frag.top, frag.tall, frag.spare = line.y + trimmed, height - trimmed, {line.spare[0] - trimmed, line.spare[1]}
		if frag.part == 0 || note_of(l, frag.part) == 0 { // an annotation can be over them
			blank_leave(&frag, gone_at, line.gone)
		}
		frag.x += shift
		switch frag.apart {
		case 0: frag.y = baseline - frag.y
		case ALONE: frag.y = from + (height - frag.h if .To_Bottom in frag.ends else 0)
		case:
			one := &line.apart[frag.apart - 1]
			own_baseline := from + (height - one.descent if one.bottom else one.ascent)
			frag.y, frag.apart_up = own_baseline - frag.y, baseline - own_baseline
		}
		if frag.w < 0 {
			frag.w = max(end + shift - frag.x, 0)
		}
		if hangs > 0 && !from_right && frag.box == 0 {
			frag.hangs = clamp(frag.x + frag.w - (end + shift - hangs), 0, min(frag.w, hangs))
		}
		if frag.box != 0 {
			k := &l.boxes[frag.box]
			k.x, k.y = frag.x + k.margin[.Left], frag.y + k.margin[.Top]
		}
	}
	if l.boxes[box].noted && !turned && dots == 0 && line.spread_count > 0 {
		spreads_put(l, line)
		frags = l.frags[line.first:l.frag_count]
	}
	ends_plain(l, frags, !is_over, from_right)
	b := &l.boxes[box]
	if b.baseline < 0 {
		b.baseline = baseline
	}
	b.last_line = baseline
	line.y += height
	if is_over && dots != 0 {
		dots_put(l, own, line.first, dots, line.right)
	}
}

// Where the part of a text that begins at `from` ends, behind a space or with the text
@(private)
space_next :: proc "contextless" (text: string, from: int) -> (to: int, has_space: bool) {
	for to = from; to < len(text); {
		switch char_next(text, &to) {
		case ' ', 0xA0, 0x1361, 0x10100, 0x10101, 0x1039F, 0x1091F: return to, true // https://www.w3.org/TR/css-text-3/#word-separator
		}
	}
	return
}

/*
Shares what a line has left among the spaces and other signs between words in it, in front of `solid`, where those at its
end begin. A text goes on in another frag behind each of them. What is in front of a tab stays where it is. Limits: lines
with something that runs from right to left stay as they are, and so do letters without spaces that are not in bases of a ruby.
https://www.w3.org/TR/css-text-3/#justification
*/
@(private = "file")
spaces_widen :: proc "contextless" (l: ^Layout, line: ^Line, end, solid, spare: f32) -> bool {
	NEAR :: 0.01
	end, solid, spare := end, solid, spare
	notes: [NOTES_MOST]Follower
	note_count := 0
	for &frag in l.frags[line.first:l.frag_count] {
		if note_of(l, frag.part) != 0 {
			count, room := notes_loosen(l, line, solid, spare, notes[:]) or_return
			note_count, end, solid, spare = count, end - room, solid - room, spare + room
			break
		}
	}
	count, more := 0, 0 // spaces, and frags that they make
	first := 0 // the frag behind the last tab, as what is in front of one stays where it is
	last := u32(0) // see is_base_next
	for &frag, i in l.frags[line.first:l.frag_count] {
		if note_of(l, frag.part) != 0 { // see notes_follow
			continue
		}
		if frag.w < 0 {
			frag.w = max(end - frag.x, 0)
		}
		frag.parts = 0
		if is_base_next(l, last, &frag) {
			count += 1
			for &around in l.frags[line.first:][:i] {
				around.parts += u32(around.kind == .Back && around.x + around.w > frag.x + NEAR)
			}
		}
		last = frag.part
		if frag.kind != .Text {
			continue
		}
		if frag.text == "\t" {
			count, more, first, last = 0, 0, i + 1, 0
			for &around in l.frags[line.first:][:i] {
				around.parts = 0
			}
			continue
		}
		if l.c.styles[frag.style].word[.Text_Justify] == .None {
			continue
		}
		x := frag.x
		for at := 0; at < len(frag.text); {
			to, has_space := space_next(frag.text, at)
			x += l.measure(l.user_ptr, &l.c.styles[frag.style], frag.text[at:to])
			if !has_space || x > solid - NEAR {
				break
			}
			count += 1
			for &around in l.frags[line.first:][:i] { // the boxes of inline elements grow with the spaces in them
				around.parts += u32(around.kind == .Back && x <= around.x + around.w + NEAR)
			}
			more += int(to < len(frag.text))
			at = to
		}
	}
	if count == 0 || l.frag_count + more > len(l.frags) {
		return false
	}
	// From the last one on, each goes to where it is then
	each := spare / f32(count)
	old := l.frag_count
	l.frag_count += more
	copy(l.frags[line.first + more:l.frag_count], l.frags[line.first:old])
	to := line.first
	before := 0 // so many spaces are in front of it
	last = 0
	for from in line.first + more ..< l.frag_count {
		frag := l.frags[from]
		if note_of(l, frag.part) != 0 {
			l.frags[to] = frag
			to += 1
			continue
		}
		if from >= line.first + more + first {
			before += int(is_base_next(l, last, &frag))
			last = frag.part
		}
		if frag.kind != .Text || from < line.first + more + first || l.c.styles[frag.style].word[.Text_Justify] == .None {
			frag.x, frag.w, frag.parts = frag.x + each * f32(before), frag.w + each * f32(frag.parts), 0
			l.frags[to] = frag
			to += 1
			continue
		}
		x, right := frag.x, frag.x + frag.w
		at := 0
		for {
			next, has_space := space_next(frag.text, at)
			wide := l.measure(l.user_ptr, &l.c.styles[frag.style], frag.text[at:next])
			is_wider := has_space && x + wide <= solid - NEAR
			part := frag
			part.x = x + each * f32(before)
			part.gap = frag.gap if at == 0 else 255
			if is_wider && next < len(frag.text) {
				part.text, part.w = frag.text[at:next], wide + each
			} else {
				part.text, part.w = frag.text[at:], right - x + (each if is_wider else 0)
			}
			l.frags[to] = part
			to += 1
			before += int(is_wider)
			if !is_wider || next == len(frag.text) {
				break
			}
			x += wide
			at = next
		}
	}
	notes_follow(l, line, notes[:note_count])
	return true
}

DOTS :: "\u2026"

/*
Leaves out what is in the way of the three dots at the end of a line, but for the first letter or box, and puts them
there. They belong to what they cut off, so they lead where that does. https://www.w3.org/TR/css-overflow-3/#text-overflow
*/
@(private)
dots_put :: proc "contextless" (l: ^Layout, s: ^css.Style, first, dots: int, right: f32) {
	wide := l.measure(l.user_ptr, s, DOTS)
	limit := right - wide
	at := &l.frags[dots]
	has_some, is_done := false, false
	for &frag in l.frags[first:dots] {
		if frag.kind != .Text && frag.kind != .Picture {
			continue
		}
		if is_done || frag.x + frag.w > limit + 0.01 {
			switch {
			case is_done || has_some && (frag.kind == .Picture || frag.x >= limit):
				frag.kind, frag.box, frag.text, frag.w = .Text, 0, "", 0
				at.node = frag.node if !is_done && frag.node != 0 else at.node
				is_done = true
				continue
			case frag.kind == .Text:
				frag.text, frag.w = text_until(l, &l.c.styles[frag.style], frag.text, limit - frag.x, !has_some)
			}
			is_done = true
		}
		has_some = true
		at.node, at.above, at.x = frag.node, frag.above, frag.x + frag.w
	}
	at.text, at.w = DOTS, wide
}

// As much of a text as there is room for, or one letter if there has to be something
@(private)
text_until :: proc "contextless" (l: ^Layout, s: ^css.Style, text: string, room: f32, has_one: bool) -> (part: string, w: f32) {
	letter_start :: proc "contextless" (text: string, at: int) -> int {
		at := at
		for at > 0 && at < len(text) && text[at] & 0xC0 == 0x80 {
			at -= 1
		}
		return at
	}
	fits, most := 0, min(32, len(text))
	for most < len(text) && l.measure(l.user_ptr, s, text[:letter_start(text, most)]) <= room {
		fits = letter_start(text, most)
		most = min(2 * most, len(text))
	}
	for fits < most {
		middle := letter_start(text, (fits + most + 1) / 2)
		if middle <= fits {
			middle = fits
			char_next(text, &middle)
		}
		if middle > most {
			break
		}
		if l.measure(l.user_ptr, s, text[:middle]) <= room {
			fits = middle
		} else {
			most = middle - 1
		}
	}
	if fits == 0 && has_one && len(text) > 0 {
		char_next(text, &fits)
	}
	return text[:fits], l.measure(l.user_ptr, s, text[:fits])
}
