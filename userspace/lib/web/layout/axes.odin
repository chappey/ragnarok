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
	around := &l.boxes[b.parent]
	if b.kind == .Lines {
		return around.axes if around.kind == .Block || around.axes.down && !turns_itself(around) else across
	}
	if is_table_part(b) { // https://www.w3.org/TR/css-writing-modes-4/#block-flow
		return around.axes if around.axes.down && !turns_itself(around) else across
	}
	is_cell := b.kind == .Cell || b.kind == .Caption
	above := style(l, table_of(l, box) if is_cell else b.parent)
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
	if css.is_upright(above) && !(around.axes.down && !turns_itself(around) || b.kind == .Block && (around.axes.down || is_all_of_grid(l, box))) {
		return across
	}
	if is_cell && around.axes.down { // see table_runs_down
		return css.flow_axes(s)
	}
	if is_in_aside(l, b) { // it is a part of that flow, or stands in it as a whole
		return css.flow_axes(s) if goes_on(l, box) else across
	}
	runs_down := false
	#partial switch b.kind {
	case .Block: runs_down = block_runs_down(l, box)
	case .Table: runs_down = table_runs_down(l, box)
	case .Cell, .Caption: runs_down = flow_runs_down(l, box)
	case .Flex:  runs_down = flex_runs_down(l, box)
	case .Grid:  runs_down = grid_runs_down(l, box)
	}
	return css.flow_axes(s) if runs_down else across
}

// Gives the box of the page a style with the flow of <body>, which is the one of the page as a whole. Nobody else has to know where it is from.
// https://www.w3.org/TR/css-writing-modes-4/#principal-flow
@(private)
principal_make :: proc "contextless" (l: ^Layout, root: u32) {
	b, id := &l.boxes[root], l.d.body
	if b.node != l.d.html || id == 0 || l.d.nodes[id].user == 0 || keeps_page(l) {
		return
	}
	ok: bool
	own := b.style
	b.style, ok = css.flow_given(l.c, own, l.d.nodes[id].user)
	b.plain = own if b.style != own else 0
	l.cut ||= !ok
}

// Whether the columns and rows of a container have changed places
@(private)
is_turned :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	return (b.kind == .Grid || b.kind == .Flex) && b.axes.down
}

/*
Whether a block whose style asks for it gets lines that run down. All that is in its flow is turned with it, and it needs no size: see aside.odin.
Limits, which are our choice:
- What stands in a flex container or a grid needs a size of its own.
- So has a box in it that asks for lines that run down and does not get them, as it would be as large as if it did, and a positioned one that goes by
  where it would have stood: see waiting_lay.
- A table is only turned if all cells and captions in it that ask for lines that run down have its flow, or are empty.
- Grids without a size and blocks with columns are not turned yet, and neither is what has such columns in its flow, also if these have a size.
  What pages have in the same place should look like those, so these are not either: a box in a line whose letters are sideways or whose size
  is said for its flow, and a block that only holds boxes placed by such insets.
*/
@(private = "file")
block_runs_down :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	flow_runs_down(l, box) or_return
	around := l.boxes[b.parent].kind
	s := style(l, box)
	if b.line_wide || has_only_placed(l, box) {
		for p in s.flowing & {.Width, .Height} {
			if is_fixed(s.length[p]) {
				return false
			}
		}
	}
	if around == .Flex && b.first == 0 { // it looks the same, but for how far its margins can be scrolled to
		return false
	}
	if around == .Flex || around == .Grid {
		(l.boxes[b.parent].axes.down || is_all_of_grid(l, box) || !has_text(l, box)) or_return
	} else if !(b.line_wide && is_sideways(s)) {
		return true
	}
	return is_sized(l, box) || is_contained(l, box) || is_all_of_grid(l, box)
}

// Whether a table whose style asks for it gets rows that stand beside each other: only if all its cells and captions can be turned with it,
// or have lines that run across.
@(private = "file")
table_runs_down :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	mode := style(l, box).word[.Writing_Mode]
	for at := l.boxes[box].first; at != 0; {
		b := &l.boxes[at]
		if is_table_part(b) && b.first != 0 {
			at = b.first
			continue
		}
		if s := style(l, at); !is_table_part(b) && b.first != 0 && css.is_upright(s) && (s.word[.Writing_Mode] != mode || !flow_runs_down(l, at)) {
			return false
		}
		for at != box && l.boxes[at].next == 0 {
			at = l.boxes[at].parent
		}
		if at == box {
			break
		}
		at = l.boxes[at].next
	}
	return true
}

// Whether nothing is in a block but positioned boxes that have a place by insets which are said for their flow
@(private = "file")
has_only_placed :: proc "contextless" (l: ^Layout, box: u32) -> (has_some: bool) {
	for child := l.boxes[box].first; child != 0; child = l.boxes[child].next {
		k := &l.boxes[child]
		if k.out {
			has_some |= style(l, child).flowing & {.Top, .Right, .Bottom, .Left} != {}
		} else if k.kind != .Lines || k.solid {
			return false
		}
	}
	return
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
		k := &l.boxes[child]
		goes_in := is_table_part(k) || (k.kind == .Block || k.kind == .Table || k.kind == .Cell || k.kind == .Caption) && !k.out && css.is_upright(style(l, child))
		if k.kind == .Lines && k.solid || goes_in && has_text(l, child) {
			return true
		}
	}
	return false
}

// Whether all that is in the flow of a block can be turned with it
@(private = "file")
flow_runs_down :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	is_held :: proc "contextless" (l: ^Layout, s: ^css.Style) -> bool {
		texts := &css.rare_of(l.c, s).anchored
		for p in ([2]css.Lengths{.Left, .Right}) {
			if !is_auto(s.length[p]) || s.rare != 0 && texts[p].count > 0 {
				return true
			}
		}
		return false
	}
	// Whether it is as large as if its lines ran down, though they do not. A picture has none.
	can_stand :: proc "contextless" (l: ^Layout, box: u32) -> bool {
		s := style(l, box)
		if !css.is_upright(s) || l.boxes[box].kind == .Picture {
			return true
		}
		return !(s.rare != 0 && css.has_columns(l.c, s)) && (is_sized(l, box) || is_sized_by_ratio(l, box))
	}
	b, s := &l.boxes[box], style(l, box)
	if b.has_legend || s.rare != 0 && css.has_columns(l.c, s) {
		return false
	}
	if (scrolls(s.word[.Overflow_X]) || scrolls(s.word[.Overflow_Y])) && has_text(l, box) { // nobody can scroll to what goes out at the left or the top
		return false
	}
	for child := b.first; child != 0; child = l.boxes[child].next {
		k := &l.boxes[child]
		if k.out {
			if !is_held(l, style(l, child)) {
				is_sized(l, child) or_return
			}
			continue
		}
		if k.kind != .Lines {
			if !goes_on(l, child) {
				can_stand(l, child) or_return
			}
			continue
		}
		if k.solid {
			if s.word[.Display] == .List_Item || !lines_run_down(l, child) { // a marker is not turned
				return false
			}
		}
		it: Inner
		for inner in inner_next(l, child, &it) { // boxes, floats and what is positioned
			switch {
			case l.boxes[inner].out:
				if !k.solid && !is_held(l, style(l, inner)) {
					is_sized(l, inner) or_return
				}
			case !goes_on(l, inner): can_stand(l, inner) or_return
			}
		}
	}
	return true
}

// Whether a block or a table whose lines run down has the same flow as the block around it
@(private = "file")
goes_on :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	if b.kind != .Block && b.kind != .Table || b.out || style(l, box).word[.Writing_Mode] != style(l, b.parent).word[.Writing_Mode] {
		return false
	}
	if b.kind == .Table {
		return table_runs_down(l, box)
	}
	if s := style(l, box); scrolls(s.word[.Overflow_X]) || scrolls(s.word[.Overflow_Y]) { // as in flow_runs_down
		return false
	}
	return (is_sized(l, box) || has_text(l, box) || !is_asking(l, box)) && flow_runs_down(l, box)
}

// Whether the size of a block without text goes by something that is not known where lines run down: where it stands in its room, a ratio,
// parts of a size that follows from what is in it, or how far the box around it can be scrolled
@(private = "file")
is_asking :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b, s := &l.boxes[box], style(l, box)
	above := style(l, b.parent)
	if s.word[.Justify_Self] != .Auto && s.word[.Justify_Self] != .Normal || ratio_of(l, box) > 0 || scrolls(above.word[.Overflow_X]) || scrolls(above.word[.Overflow_Y]) {
		return true
	}
	for child := b.first; child != 0; child = l.boxes[child].next {
		if k := style(l, child); l.boxes[child].kind != .Lines && !l.boxes[child].out && (k.length[.Width].part != 0 || k.length[.Height].part != 0) {
			return true
		}
	}
	return false
}

// Limit: no letters that would stay upright.
// https://www.w3.org/TR/css-writing-modes-4/#text-orientation
@(private = "file")
lines_run_down :: proc "contextless" (l: ^Layout, lines: u32) -> bool {
	BORDERS :: bit_set[css.Lengths; u64]{.Border_Top_Width, .Border_Right_Width, .Border_Bottom_Width, .Border_Left_Width}
	mode := style(l, lines).word[.Writing_Mode]
	for number := l.boxes[lines].item; number != 0; number = l.items[number].next {
		item := &l.items[number]
		s := &l.c.styles[item.style]
		#partial switch item.kind {
		case .Atom:
			if is_sideways(s) { // a grid whose lines run down only is laid out like that with a size, and then stands beside others that are not
				return false
			}
		case .Open:
			if s.word[.Writing_Mode] != mode || s.flowing & BORDERS != {} && !is_sized(l, l.boxes[lines].parent) { // no item has a style of css.flow_named
				return false
			}
		case .Text:
			if !css.has_vertical_type(s) || s.word[.Text_Orientation] == .Sideways {
				continue
			}
			for at := 0; at < len(item.text); {
				c := char_next(item.text, &at)
				if is_wide(c) || s.word[.Text_Orientation] == .Upright && c > ' ' && !runs_down_itself(c) {
					return false
				}
			}
		}
	}
	return true
}

// Whether the letters of a box are all turned with its lines, as `text-orientation` says
@(private = "file")
is_sideways :: proc "contextless" (s: ^css.Style) -> bool {
	return css.has_vertical_type(s) && s.word[.Text_Orientation] == .Sideways
}

// Whether a letter is of a script that is written in lines that run down, Mongolian or Phags-pa, so that it is turned with any.
// https://www.w3.org/TR/css-writing-modes-4/#vertical-orientations
@(private = "file")
runs_down_itself :: proc "contextless" (c: rune) -> bool {
	return c >= 0x1800 && c <= 0x18AF || c >= 0xA840 && c <= 0xA87F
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
