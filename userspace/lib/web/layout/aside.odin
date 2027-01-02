package layout

import "lib:web/css"

/*
Flows whose lines run down. https://www.w3.org/TR/css-writing-modes-4/#abstract-layout

There is one way to lay out blocks, tables, floats and lines, for lines that run across. A box whose lines run down is turned for that, with
all that is right in it: Box.aside. Then its width is how long a line is, its y is how far down the flow it is, and its style is the
twin of its own. Behind that, all of it is turned back, so that nobody else has to know: outside of crossing_lay all is on the axes of the page.

So are the boxes in it whose lines run down as well, which are a part of its flow, its lines with all frags that they get, and the parts of a
table, which have the flow of that. Only flex containers and grids turn their axes on their own: see turns_itself.
A box in there whose own lines run across is crossed: the flow sees it turned, but what is in it is laid out on the axes of the page.

Both are the same thing from two sides, and is_crossing says so: a box that the flow around it sees on other axes than what is in it. Its width
there is how far its own flow goes, which only its layout can tell. So crossing_lay turns it, lays it out and turns it back, and crossing_widths
does that to measure it. What is known of its widths is known once for each of its axes: Box.widths and Box.widths_twin.
What is positioned is no part of it. Only the place where it would have stood is turned.
*/

// Whether a box goes by Box.axes itself while it lays out what is in it, which is never turned with it then
@(private)
turns_itself :: #force_inline proc "contextless" (b: ^Box) -> bool {
	return b.kind == .Flex || b.kind == .Grid
}

// Whether it is a part of a table that has no flow of its own. https://www.w3.org/TR/css-writing-modes-4/#block-flow
@(private)
is_table_part :: #force_inline proc "contextless" (b: ^Box) -> bool {
	return b.kind == .Group || b.kind == .Row || b.kind == .Column
}

// Whether its lines cross those of the block around it, so that it has a flow of its own.
// https://www.w3.org/TR/css-writing-modes-4/#orthogonal-flows
@(private)
is_orthogonal :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	return b.kind != .Lines && b.axes.down != is_in_aside(l, b)
}

// Whether a box is in the flow of one whose lines run down, or in one of those lines
@(private)
is_in_aside :: #force_inline proc "contextless" (l: ^Layout, b: ^Box) -> bool {
	above := &l.boxes[b.parent]
	return above.axes.down && !turns_itself(above) && !b.out
}

// Whether a box is turned right now, but what is in it is not
@(private)
is_crossed :: #force_inline proc "contextless" (b: ^Box) -> bool {
	return b.aside && !b.axes.down
}

// Whether a box is on the axes of the flow around it right now, while what is in it is laid out on the other ones
@(private)
is_crossing :: #force_inline proc "contextless" (b: ^Box) -> bool {
	return b.aside != b.axes.down && (b.aside || !turns_itself(b))
}

// How wide the inside of a box is
@(private)
across_inside :: #force_inline proc "contextless" (b: ^Box) -> f32 {
	return max(b.w - across(b.pad), 0)
}

// Gives a box its other style if it is going to be turned, or the inline elements in it theirs. Those of the boxes around it have to be known.
@(private)
twin_make :: proc "contextless" (l: ^Layout, box: u32) {
	b := &l.boxes[box]
	if b.kind == .Lines && b.axes.down {
		sides := css.line_sides(style(l, box))
		above := u32(0)
		for number := b.item; number != 0; number = l.items[number].next {
			#partial switch item := &l.items[number]; item.kind {
			case .Open:
				ok: bool
				item.twin, ok = css.style_turn(l.c, item.style, sides)
				l.cut ||= !ok
				above = number
			case .Close:
				item.twin = l.items[above].twin
				above = item.above
			}
		}
	}
	if b.kind == .Lines || !(b.axes.down && !turns_itself(b)) && !is_in_aside(l, b) {
		return
	}
	ok: bool
	b.twin, ok = css.style_turn(l.c, b.style, sides_of(l, box))
	l.cut ||= !ok
}

// Where the sides that a box has while it is turned are on the page. One that is crossed and stands in a line has those of the letters beside it.
@(private)
sides_of :: proc "contextless" (l: ^Layout, box: u32) -> [css.Side]css.Side {
	b := &l.boxes[box]
	if b.axes.down {
		return css.flow_sides(style(l, table_of(l, box) if is_table_part(b) else box))
	}
	s := style(l, b.parent)
	return css.line_sides(s) if l.boxes[b.parent].kind == .Lines && !b.floats else css.flow_sides(s)
}

// Turns a box from the axes of the page to those of a flow, but for its place.
@(private)
aside_enter :: proc "contextless" (l: ^Layout, box: u32) {
	b, sides := &l.boxes[box], sides_of(l, box)
	margin, pad, edges, outside := b.margin, b.pad, b.edges, b.outside
	for of_page, side in sides {
		b.margin[side], b.pad[side], b.edges[side], b.outside[side] = margin[of_page], pad[of_page], edges[of_page], outside[of_page]
	}
	b.w, b.h = b.h, b.w
	twins_swap(b)
	b.aside = true
}

// Turns it back.
@(private)
aside_leave :: proc "contextless" (l: ^Layout, box: u32) {
	b, sides := &l.boxes[box], sides_of(l, box)
	margin, pad, edges, outside := b.margin, b.pad, b.edges, b.outside
	for of_page, side in sides {
		b.margin[of_page], b.pad[of_page], b.edges[of_page], b.outside[of_page] = margin[side], pad[side], edges[side], outside[side]
	}
	b.w, b.h = b.h, b.w
	twins_swap(b)
	b.aside = false
}

@(private = "file")
twins_swap :: proc "contextless" (b: ^Box) {
	if b.twin != 0 {
		b.style, b.twin = b.twin, b.style
	}
	b.widths, b.widths_twin = b.widths_twin, b.widths
}

// Turns the place of a box, from the corner of one that is as large as `around` on the axes of the flow. So is the box still, if it
// is not positioned: then that is only a point.
@(private = "file")
place_turn :: proc "contextless" (b: ^Box, around: [2]f32, sides: [css.Side]css.Side) {
	size := [2]f32{b.w, b.h} if !b.out else {}
	x, y := b.x, b.y
	b.x = around.y - y - size.y if sides[.Top] == .Right else y
	b.y = around.x - x - size.x if sides[.Left] == .Bottom else x
}

// Turns all that is laid out with a block, or with its lines.
@(private = "file")
children_enter :: proc "contextless" (l: ^Layout, box: u32) {
	it: Inner
	for child in inner_next(l, box, &it) {
		k := &l.boxes[child]
		if k.out {
			continue
		}
		aside_enter(l, child)
		if k.axes.down {
			children_enter(l, child)
		}
	}
}

// Turns it back, with the places that it has got. The box itself still has to be turned.
@(private = "file")
children_leave :: proc "contextless" (l: ^Layout, box: u32, sides: [css.Side]css.Side) {
	b := &l.boxes[box]
	it: Inner
	for child in inner_next(l, box, &it) {
		k := &l.boxes[child]
		place_turn(k, {b.w, b.h}, sides)
		if k.out {
			continue
		}
		if k.axes.down {
			frags_leave(l, child, sides)
			children_leave(l, child, sides)
			k.baseline, k.last_line = -1, -1
		}
		aside_leave(l, child)
	}
}

// Turns what stands in lines, before the boxes in there are turned. In vertical-lr the letters have their upper side where the next line is, so each line is turned over in itself.
@(private = "file")
frags_leave :: proc "contextless" (l: ^Layout, box: u32, sides: [css.Side]css.Side) {
	b := &l.boxes[box]
	if b.kind != .Lines {
		return
	}
	is_over := css.line_sides(style(l, box))[.Top] != sides[.Top]
	for &frag in l.frags[b.frag_first:][:b.frag_count] {
		x, y := frag.x, frag.y
		if is_over {
			y = 2 * frag.top + frag.tall - y - frag.h
			if frag.box != 0 {
				k := &l.boxes[frag.box]
				k.y = 2 * frag.top + frag.tall - k.y - k.h
			}
		}
		frag.x = b.h - y - frag.h if sides[.Top] == .Right else y
		frag.y = b.w - x - frag.w if sides[.Left] == .Bottom else x
		frag.w, frag.h = frag.h, frag.w
		frag.top, frag.tall = frag.y, frag.h
		#partial switch frag.kind {
		case .Text:
			frag.run = .Up if sides[.Left] == .Bottom else .Down
			frag.ascent, _ = l.metrics(l.user_ptr, &l.c.styles[frag.style]) // letters_reach has it from the baseline of the line
		case .Back:
			begins, ends := End.Goes_Above, End.Goes_Below
			if sides[.Left] == .Bottom {
				begins, ends = ends, begins
			}
			frag.ends += ({begins} if .Left not_in frag.ends else {}) + ({ends} if .Right not_in frag.ends else {}) + {.Left, .Right}
		}
	}
}

// Lays out a box that is crossing: turned to its own axes, where all that is known of its width is known of its height. If nobody knows how high
// the box around it is, its lines have the room of the window. Returns how far what is in it goes in its own flow,
// with its borders and whatever size was asked for. https://www.w3.org/TR/css-writing-modes-4/#orthogonal-auto
@(private)
crossing_lay :: #force_no_inline proc "contextless" (l: ^Layout, box: u32, around, w, h, height_around: f32) -> (content: f32) {
	b := &l.boxes[box]
	edges_make(l, box, max(around, 0))
	w, h := w, h
	if !b.aside { // on the page some of its margins are not in the room that it can fill, see stretch_margins
		s := style(l, box)
		if kind := s.length[.Width].kind; w < 0 && around >= 0 && (kind == .Stretch || kind == .Stretch_To) {
			w, _ = width_from(l, box, .Width, around)
		}
		if kind := s.length[.Height].kind; h < 0 && height_around >= 0 && (kind == .Stretch || kind == .Stretch_To) {
			h, _ = height_from(l, box, .Height, height_around)
			h = height_limit(l, box, h, height_around)
		}
	}
	outer_room := l.room
	defer l.room = outer_room
	l.room.w, l.room.h = l.room.h, l.room.w
	if b.aside {
		aside_leave(l, box)
		lay_alone(l, box, height_around if height_around >= 0 else l.width, h, w, around)
		aside_enter(l, box)
		b.baseline, b.last_line = -1, -1 // those of its lines cross the ones of this flow
		content = l.content_h
		l.content_h = b.h
	} else {
		sides := sides_of(l, box)
		aside_enter(l, box)
		children_enter(l, box)
		lay_alone(l, box, height_around if height_around >= 0 else l.height, h, w, around)
		content = l.content_h
		children_leave(l, box, sides)
		aside_leave(l, box)
		b.baseline, b.last_line = -1, -1 // those of its lines run down
		b.inside, b.natural = max(b.h - upright(b.pad), 0), b.h
		l.content_h, l.free_h = b.h, b.h
	}
	return
}

// Whether a box is on its own axes right now and those of the flow around it are the other ones, so that its lines are only as long as what is in them.
// A grid that has as many tracks as there is room for takes all of that.
// https://www.w3.org/TR/css-writing-modes-4/#orthogonal-auto
@(private)
fits_lines :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	return b.aside == b.axes.down && is_orthogonal(l, box) && !(b.kind == .Grid && css.has_auto_repeat(l.c, css.rare_of(l.c, style(l, box)).columns))
}

// As widths_find, for a box that is crossing. How far its flow goes is only known once it is laid out. So that is done here, and what comes of it is
// thrown away but for the size.
@(private)
crossing_widths :: #force_no_inline proc "contextless" (l: ^Layout, box: u32) {
	b := &l.boxes[box]
	margins, pads := b.margin, b.pad
	frags, floats, place := l.frag_count, l.float_count, [2]f32{b.w, b.h}
	edges_make(l, box, 0)
	b.pad_zero = across(b.pad)
	size, content := b.pad_zero, b.pad_zero
	if may_repeat(l) {
		content = crossing_lay(l, box, -1, -1, -1, b.leant)
		size = b.w
	}
	b.inner, b.widest, b.packed, b.least, b.most = size, size, size, size, size
	if b.kind == .Table { // it can be made smaller than it asks to be, but not than its cells
		b.inner, b.packed = content, content
	}
	b.leans = true
	b.margin, b.pad, b.w, b.h = margins, pads, place.x, place.y
	l.frag_count, l.float_count = frags, floats
}

// As edges_make: a table shares its borders with its cells, which are not turned.
@(private)
crossed_edges :: #force_no_inline proc "contextless" (l: ^Layout, box: u32, around: f32) {
	aside_leave(l, box)
	edges_make(l, box, around)
	aside_enter(l, box)
}
