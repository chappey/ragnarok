package layout

import "lib:web/css"

/*
Flows whose lines run down. https://www.w3.org/TR/css-writing-modes-4/#abstract-layout

There is one way to lay out blocks, floats and lines, for lines that run across. A block whose lines run down is turned for that, with
all that is right in it: Box.aside. Then its width is how long a line is, its y is how far down the flow it is, and its style is the
twin of its own. Behind that, all of it is turned back, so that nobody else has to know: outside of aside_lay all is on the axes of the page.

So are the blocks in it whose lines run down as well, which are a part of its flow, and its lines with all frags that they get.
A box in there whose own lines run across is crossed: the flow sees it turned, but what is in it is laid out on the axes of the page.
What is positioned is no part of it. Only the place where it would have stood is turned.
*/

// Whether its lines cross those of the block around it, so that it has a flow of its own.
// https://www.w3.org/TR/css-writing-modes-4/#orthogonal-flows
@(private)
is_orthogonal :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	return b.kind != .Lines && b.axes.down != is_in_aside(l, b)
}

// Whether a box is in the flow of a block whose lines run down, or in one of those lines
@(private)
is_in_aside :: #force_inline proc "contextless" (l: ^Layout, b: ^Box) -> bool {
	above := &l.boxes[b.parent]
	return above.axes.down && (above.kind == .Block || above.kind == .Lines) && !b.out
}

// Whether a box is turned right now, but what is in it is not
@(private)
is_crossed :: #force_inline proc "contextless" (b: ^Box) -> bool {
	return b.aside && !b.axes.down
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
	around := box if b.kind == .Block && b.axes.down else b.parent
	if b.kind == .Lines || around != box && !is_in_aside(l, b) {
		return
	}
	ok: bool
	b.twin, ok = css.style_turn(l.c, b.style, css.flow_sides(style(l, around)))
	l.cut ||= !ok
}

// Turns a box from the axes of the page to those of a flow, but for its place.
@(private)
aside_enter :: proc "contextless" (l: ^Layout, box: u32, sides: [css.Side]css.Side) {
	b := &l.boxes[box]
	margin, pad := b.margin, b.pad
	for of_page, side in sides {
		b.margin[side], b.pad[side] = margin[of_page], pad[of_page]
	}
	b.w, b.h = b.h, b.w
	twins_swap(b)
	b.aside = true
}

// Turns it back, and gives the sides to turn it again.
@(private)
aside_leave :: proc "contextless" (l: ^Layout, box: u32) -> (sides: [css.Side]css.Side) {
	b := &l.boxes[box]
	sides = css.flow_sides(style(l, box if b.axes.down else b.parent))
	margin, pad := b.margin, b.pad
	for of_page, side in sides {
		b.margin[of_page], b.pad[of_page] = margin[side], pad[side]
	}
	b.w, b.h = b.h, b.w
	twins_swap(b)
	b.aside = false
	return
}

@(private = "file")
twins_swap :: proc "contextless" (b: ^Box) {
	if b.twin != 0 {
		b.style, b.twin = b.twin, b.style
	}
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
children_enter :: proc "contextless" (l: ^Layout, box: u32, sides: [css.Side]css.Side) {
	it: Inner
	for child in inner_next(l, box, &it) {
		k := &l.boxes[child]
		if k.out {
			continue
		}
		aside_enter(l, child, sides)
		if k.axes.down {
			children_enter(l, child, sides)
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
			children_leave(l, child, sides)
			frags_leave(l, child, sides)
			k.baseline, k.last_line = -1, -1
		}
		aside_leave(l, child)
	}
}

// Turns what stands in lines. In vertical-lr the letters have their upper side where the next line is, so each line is turned over in itself.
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

// Lays out what is in a block whose lines run down. `inside` is how long they are, or -1 if that follows from size containment, and is
// given back. See block_runs_down for what can be in it.
@(private)
aside_lay :: proc "contextless" (l: ^Layout, box: u32, inside: f32) -> (long: f32) {
	b := &l.boxes[box]
	inside := inside
	if inside < 0 {
		inside, _ = inner_size(l, b if contains(l, b) == .Both else &l.boxes[b.parent], 1)
	}
	b.h = inside + upright(b.pad)
	sides := css.flow_sides(style(l, box))
	aside_enter(l, box, sides)
	children_enter(l, box, sides)
	room := b.h - upright(b.pad)
	f := Flow{floats = l.float_count, width = inside, is_placed = true}
	children_lay(l, box, &f, 0, inside, room, true)
	commit(l, &f)
	content_align(l, box, room - f.y)
	children_leave(l, box, sides)
	aside_leave(l, box)
	b.baseline, b.last_line = -1, -1 // those of its lines run down
	return inside
}

// As lay_alone, for a box that is crossed: on the axes of the page, all that is known of its width is known of its height.
@(private)
crossed_lay :: #force_no_inline proc "contextless" (l: ^Layout, box: u32, around, w, h, height_around: f32) {
	sides := aside_leave(l, box)
	lay_alone(l, box, height_around if height_around >= 0 else l.width, h, w, around)
	aside_enter(l, box, sides)
}

// As edges_make: a table shares its borders with its cells, which are not turned.
@(private)
crossed_edges :: #force_no_inline proc "contextless" (l: ^Layout, box: u32, around: f32) {
	sides := aside_leave(l, box)
	edges_make(l, box, around)
	aside_enter(l, box, sides)
}
