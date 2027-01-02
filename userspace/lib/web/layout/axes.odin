package layout

import "lib:web/css"

/*
Which way each box is laid out: Box.axes. https://www.w3.org/TR/css-writing-modes-4/#block-flow

A style can ask for lines that run down, but not all that can stand in such lines is known here. So a box is laid out like that only if
all in it is, and else as if its lines ran across. This is decided once, when all boxes are there and before any has its
size. Whatever lays a box out goes by Box.axes, and only what speaks of the style alone, as the names of sides do, by css.flow_axes.
*/

// A subgrid needs the axes of the grid around it, which has a lower number.
@(private)
axes_find :: proc "contextless" (l: ^Layout, box: u32) -> css.Flow_Axes {
	b, s := &l.boxes[box], style(l, box)
	across := css.Flow_Axes{back = {from_right(s), false}}
	if b.kind == .Lines {
		return l.boxes[b.parent].axes if l.boxes[b.parent].kind == .Block else across
	}
	above := style(l, b.parent)
	if b.kind == .Grid && l.boxes[b.parent].kind == .Grid {
		// Its columns are the rows of the grid around it if only one of both has vertical writing. They are counted from the top then.
		// https://www.w3.org/TR/css-writing-modes-4/#orthogonal-flows
		crosses := css.is_upright(s) != css.is_upright(above)
		return {down = true} if has_subgrid(l, s) && crosses != l.boxes[b.parent].axes.down else across
	}
	if !css.is_upright(s) {
		return across
	}
	// A page that is vertical as a whole is laid out as if it was not, with all that it says of blocks and lines.
	around := &l.boxes[b.parent]
	if css.is_upright(above) && !(b.kind == .Block && (around.axes.down && around.kind != .Flex || is_all_of_grid(l, box))) {
		return across
	}
	if is_in_aside(l, b) { // it is a part of that flow, or stands in it as a whole
		return css.flow_axes(s) if goes_on(l, box) else across
	}
	runs_down := false
	#partial switch b.kind {
	case .Block: runs_down = block_runs_down(l, box)
	case .Flex:  runs_down = flex_runs_down(l, box)
	case .Grid:  runs_down = grid_runs_down(l, box)
	}
	return css.flow_axes(s) if runs_down else across
}

// Whether the columns and rows of a container have changed places
@(private)
is_turned :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	return (b.kind == .Grid || b.kind == .Flex) && b.axes.down
}

// Our choice: only if the block has a size of its own, whatever is in it. So has all in it that asks for vertical writing but does not get it, as it would be
// as large as if its lines ran down, and a positioned box that goes by where it would have stood: see waiting_lay.
// All else can be laid out like that: see aside.odin.
@(private = "file")
block_runs_down :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	has_some, ok := flow_runs_down(l, box)
	if around := l.boxes[l.boxes[box].parent].kind; around == .Flex || around == .Grid { // these can also say how large it is
		ok &&= l.boxes[l.boxes[box].parent].axes.down || is_all_of_grid(l, box) || !has_text(l, box)
	}
	return ok && has_some && (is_sized(l, box) || is_contained(l, box) || is_all_of_grid(l, box))
}

// Whether a box says how large it is without what is in it, and with no other size
@(private = "file")
is_contained :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	if contains(l, b) != .Both {
		return false
	}
	_, is_wide_known := inner_size(l, b, 0)
	_, is_high_known := inner_size(l, b, 1)
	return is_wide_known && is_high_known
}

// Whether it is the text in a grid, and that is as large as if it was empty
@(private = "file")
is_all_of_grid :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	around := &l.boxes[b.parent]
	return around.kind == .Grid && b.node == 0 && around.first == box && b.next == 0 && is_contained(l, b.parent)
}

@(private = "file")
has_text :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	for child := l.boxes[box].first; child != 0; child = l.boxes[child].next {
		if k := &l.boxes[child]; k.kind == .Lines && k.solid || k.kind == .Block && !k.out && css.is_upright(style(l, child)) && has_text(l, child) {
			return true
		}
	}
	return false
}

// Whether all that is in the flow of a block can be turned with it. `has_some`: there is something
@(private = "file")
flow_runs_down :: proc "contextless" (l: ^Layout, box: u32) -> (has_some, ok: bool) {
	is_held :: proc "contextless" (l: ^Layout, s: ^css.Style) -> bool {
		texts := &css.rare_of(l.c, s).anchored
		for p in ([2]css.Lengths{.Left, .Right}) {
			if !is_auto(s.length[p]) || s.rare != 0 && texts[p].count > 0 {
				return true
			}
		}
		return false
	}
	can_stand :: proc "contextless" (l: ^Layout, box: u32) -> bool {
		return !css.is_upright(style(l, box)) || is_sized(l, box) || is_sized_by_ratio(l, box)
	}
	b, s := &l.boxes[box], style(l, box)
	if b.has_legend || s.clamps || s.rare != 0 && css.has_columns(l.c, s) {
		return
	}
	if (scrolls(s.word[.Overflow_X]) || scrolls(s.word[.Overflow_Y])) && has_text(l, box) { // nobody can scroll to what goes out at the left or the top
		return
	}
	for child := b.first; child != 0; child = l.boxes[child].next {
		k := &l.boxes[child]
		if k.out {
			if !is_held(l, style(l, child)) {
				is_sized(l, child) or_return
				has_some = true
			}
			continue
		}
		if k.kind != .Lines {
			if !goes_on(l, child) {
				can_stand(l, child) or_return
			}
			has_some = true
			continue
		}
		if k.solid {
			if s.word[.Display] == .List_Item || !lines_run_down(l, child) { // a marker is not turned
				return
			}
			has_some = true
		}
		it: Inner
		for inner in inner_next(l, child, &it) { // only floats and what is positioned
			switch {
			case l.boxes[inner].out:
				if !k.solid && !is_held(l, style(l, inner)) {
					is_sized(l, inner) or_return
				}
			case !goes_on(l, inner): can_stand(l, inner) or_return
			}
			has_some = true
		}
	}
	return has_some, true
}

// Whether a block whose lines run down has the same flow as the one around it. Our choice: only with
// text in it. Without, it needs a size of its own, as all else that stands there.
@(private = "file")
goes_on :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	if b.kind != .Block || b.out || style(l, box).word[.Writing_Mode] != style(l, b.parent).word[.Writing_Mode] {
		return false
	}
	if !has_text(l, box) {
		return false
	}
	_, ok := flow_runs_down(l, box)
	return ok
}

// Limits: no boxes stand in such lines, no text in them has annotations, and no letters that would stay upright.
// https://www.w3.org/TR/css-writing-modes-4/#text-orientation
@(private = "file")
lines_run_down :: proc "contextless" (l: ^Layout, lines: u32) -> bool {
	if l.has_notes {
		return false
	}
	mode := style(l, lines).word[.Writing_Mode]
	for number := l.boxes[lines].item; number != 0; number = l.items[number].next {
		item := &l.items[number]
		s := &l.c.styles[item.style]
		#partial switch item.kind {
		case .Atom: return false
		case .Open:
			if s.word[.Writing_Mode] != mode {
				return false
			}
		case .Text:
			if !css.has_vertical_type(s) || s.word[.Text_Orientation] == .Sideways {
				continue
			}
			if s.word[.Text_Orientation] == .Upright {
				return false
			}
			for at := 0; at < len(item.text); {
				if is_wide(char_next(item.text, &at)) {
					return false
				}
			}
		}
	}
	return true
}

// Our choice: only if no text stands in the container by itself. https://www.w3.org/TR/css-flexbox-1/#flex-direction-property
@(private = "file")
flex_runs_down :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	for child := l.boxes[box].first; child != 0; child = l.boxes[child].next {
		if k := &l.boxes[child]; k.kind == .Lines && k.solid {
			return false
		}
	}
	return true
}

// Our choice, as for blocks: only if the grid and all in it have a size of their own
@(private = "file")
grid_runs_down :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	if !is_sized(l, box) || contains(l, b) != .None {
		return false
	}
	if lanes, _ := lanes_is(l, box); lanes || b.first == 0 {
		return false
	}
	for child := b.first; child != 0; child = l.boxes[child].next {
		k := &l.boxes[child]
		if k.kind == .Lines && !k.solid {
			continue
		}
		if k.out || k.kind == .Lines || !is_sized(l, child) || k.kind == .Grid && has_subgrid(l, style(l, child)) {
			return false
		}
	}
	return true
}

@(private = "file")
has_subgrid :: proc "contextless" (l: ^Layout, s: ^css.Style) -> bool {
	rare := css.rare_of(l.c, s)
	return css.is_subgrid(l.c, rare.columns) || css.is_subgrid(l.c, rare.rows)
}

// Whether a box says how large it is, whatever is in it or around it
@(private = "file")
is_sized :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	s := style(l, box)
	return is_fixed(s.length[.Width]) && is_fixed(s.length[.Height])
}

// Whether it says that of one side, and the other one follows from its ratio
@(private = "file")
is_sized_by_ratio :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	w, h := style(l, box).length[.Width], style(l, box).length[.Height]
	return ratio_of(l, box) > 0 && (is_fixed(w) && is_auto(h) || is_auto(w) && is_fixed(h))
}

@(private = "file")
is_fixed :: #force_inline proc "contextless" (v: css.Len) -> bool {
	return v.kind == .Length && v.part == 0
}
