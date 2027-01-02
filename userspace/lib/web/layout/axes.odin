package layout

import "lib:web/css"

/*
Which way each box is laid out: Box.axes. https://www.w3.org/TR/css-writing-modes-4/#block-flow

A style can ask for lines that run down, but text never does that here. So a box is laid out like that only if nothing in it would
show the difference, and else as if its lines ran across. This is decided once, when all boxes are there and before any has its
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
	// A page that is vertical as a whole is laid out as if it was not, with all that it says of blocks and lines.
	if !css.is_upright(s) || css.is_upright(above) {
		return across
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

// Our choice: only without text, and if the block has a size of its own. So has all in it that asks for vertical writing but does not
// get it, as it would be as large as if its lines ran down, and a positioned box that goes by where it would have stood: see waiting_lay.
// All else can be laid out like that: see aside.odin.
@(private = "file")
block_runs_down :: proc "contextless" (l: ^Layout, box: u32) -> bool {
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
	if b.has_legend || s.clamps || !is_sized(l, box) || s.rare != 0 && css.has_columns(l.c, s) {
		return false
	}
	has_some := false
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
			can_stand(l, child) or_return
			has_some = true
			continue
		}
		if k.solid {
			return false
		}
		for inner := k.first; inner != 0; inner = l.boxes[inner].next { // only floats and what is positioned
			if !l.boxes[inner].out {
				can_stand(l, inner) or_return
				has_some = true
			}
		}
	}
	return has_some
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
