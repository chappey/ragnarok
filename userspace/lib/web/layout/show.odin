package layout

import "lib:web/css"
import "lib:web/html"

/*
From boxes to the list of what to draw, back to front. https://www.w3.org/TR/CSS22/zindex.html#painting-order

In each stacking context: its own box, what has a negative z-index, all in the flow, floats, and then the positioned
boxes by their z-index. Floats come after all lines and not before them, which looks the same, as they lie beside them.
Only those with a shape can have lines on them, so these go below the lines of their group: see unders_show.
Of what is in the flow, the backgrounds of all blocks go behind all text and pictures. That only shows where a block lies
on others, so the list has the order of the page unless there is such a place.
*/

TOPS_MOST :: 64 // our choice: what is in the top layer at once

@(private)
Shower :: struct {
	owner:  u32, // the style whose background is that of the page
	later:  [1024]Late, // our choice: floats and positioned boxes, of all contexts that are not done yet
	count:  int,
	back:   int, // how many were drawn after the box itself of the last context
	tops:   [TOPS_MOST]Late, // those of Layout.tops that were found, each at its place there
	waits:  [TOPS_MOST]bool, // which of them are not shown yet
}

@(private)
Late :: struct {
	box:   u32,
	order: i32, // twice the z-index, or FLOAT
	frame: u16,
	x, y:  f32, // of the parent
	view:  u16, // as in Layout
	whole: bool,
	under: bool, // a float that lines can lie on
}

@(private)
FLOAT :: -1
@(private)
DONE :: max(i32) // Late.order, which is even otherwise

// What is drawn as one: a stacking context, a float, and what stands in a line, a flex container or a grid
@(private)
Group :: struct {
	level: u8, // how many groups are around it, with itself
	mixed: bool, // a background lies on something before it, and has to go behind that
	from:  int, // where in the list the box itself ends, or -1 as long as it is not there
	front: Area, // around all in it so far that backgrounds go behind
	whole: Area, // around all of it
}

@(private)
Area :: struct {
	x0, y0, x1, y1: f32,
}
@(private)
AREA_NONE :: Area{1e9, 1e9, -1e9, -1e9}

@(private)
area_add :: #force_inline proc "contextless" (a: ^Area, b: Area) {
	a^ = {min(a.x0, b.x0), min(a.y0, b.y0), max(a.x1, b.x1), max(a.y1, b.y1)}
}

// Shows a box and what is in it, as far as that does not wait for the context around it, as a group.
@(private)
group_show :: #force_no_inline proc "contextless" (l: ^Layout, sh: ^Shower, one: Late, now: bool) {
	around := l.group
	l.group = {level = min(around.level, 254) + 1, from = -1, front = AREA_NONE, whole = AREA_NONE}
	view, is_whole := l.view, l.whole
	l.view, l.whole = one.view, one.whole
	first := sh.count
	box_show(l, sh, one.box, one.x, one.y, one.frame, now)
	if !unders_show(l, sh, first) && l.group.mixed {
		grounds_first(l, l.group.from, l.group.level)
	}
	l.view, l.whole = view, is_whole
	whole := l.group.whole
	l.group = around
	area_add(&l.group.front, whole)
	area_add(&l.group.whole, whole)
}

// Shows the floats with a shape that a group has, between the backgrounds of its blocks and all else in it. `first` is the
// first one that waits since the group began. False if there are none, or no room: then they come after all lines, as others.
@(private)
unders_show :: proc "contextless" (l: ^Layout, sh: ^Shower, first: int) -> bool {
	back, bottom := sh.back, -1
	for i := first; i < sh.count; i += 1 { // more of them can be found on the way
		if !sh.later[i].under || sh.later[i].order == DONE {
			continue
		}
		if bottom < 0 {
			if l.group.from < 0 {
				return false
			}
			bottom = grounds_first(l, l.group.from, l.group.level) or_return
		}
		next := sh.later[i]
		sh.later[i].order = DONE
		start, waits := l.out_count, sh.count
		group_show(l, sh, next, true)
		waits_turn(sh, i + 1, waits)
		outs_move(l, start, bottom)
		bottom += l.out_count - start
	}
	sh.back = back
	return bottom >= 0
}

// What was found last, from `waits` on, comes before all from `at` on.
@(private)
waits_turn :: proc "contextless" (sh: ^Shower, at, waits: int) {
	if sh.count > waits {
		turn(sh.later[at:waits])
		turn(sh.later[waits:sh.count])
		turn(sh.later[at:sh.count])
	}
}

// Moves what is in the list from `start` on to a place before it.
@(private)
outs_move :: proc "contextless" (l: ^Layout, start, to: int) {
	if start > to {
		turn(l.outs[to:start])
		turn(l.outs[start:l.out_count])
		turn(l.outs[to:l.out_count])
	}
}

// Moves the backgrounds of a group before the rest of it, which waits behind the end of the list for that. Gives where they
// end then. If there is no room, all stays where it is.
@(private)
grounds_first :: proc "contextless" (l: ^Layout, from: int, level: u8) -> (end: int, ok: bool) #optional_ok {
	rest := l.outs[l.out_count:]
	count := 0
	for &out in l.outs[from:l.out_count] {
		count += int(out.ground != level)
	}
	if count > len(rest) {
		return
	}
	at := from
	count = 0
	for i in from ..< l.out_count {
		if l.outs[i].ground == level {
			l.outs[at] = l.outs[i]
			at += 1
		} else {
			rest[count] = l.outs[i]
			count += 1
		}
	}
	copy(l.outs[at:], rest[:count])
	return at, true
}

@(private)
page_show :: proc "contextless" (l: ^Layout, root, owner: u32) {
	sh := Shower{owner = owner}
	l.group = {}
	context_show(l, &sh, {box = root})
	for { // one can have others in it
		at := 0
		for at < len(l.tops) && !sh.waits[at] {
			at += 1
		}
		if at == len(l.tops) {
			break
		}
		sh.waits[at] = false
		context_show(l, &sh, sh.tops[at])
	}
}

// Where a box is in the top layer, or -1. https://drafts.csswg.org/css-position-4/#top-layer
// (Limit: what is transformed or see-through around it still changes it, and it has no ::backdrop.)
@(private = "file")
top_at :: proc "contextless" (l: ^Layout, box: u32) -> int {
	if len(l.tops) > 0 && l.boxes[box].node != 0 {
		ref := html.ref_of(l.d, l.boxes[box].node)
		for top, i in l.tops {
			if top == ref {
				return i
			}
		}
	}
	return -1
}

// Shows a box and then those in it that had to wait. Those of a box that is no context wait for the one around it.
@(private)
context_show :: #force_no_inline proc "contextless" (l: ^Layout, sh: ^Shower, one: Late) {
	first := sh.count
	start, frames := l.out_count, l.frame_count
	group_show(l, sh, one, true)
	back := sh.back
	waits := true // for what comes after all in the flow
	for { // they stay in the order of the page, and more of them can be found on the way
		best := -1
		for i in first ..< sh.count {
			if order := sh.later[i].order; order != DONE && (best < 0 || order < sh.later[best].order) {
				best = i
			}
		}
		if waits && (best < 0 || sh.later[best].order >= 0) {
			waits = false
			inlines_last(l, start, frames)
		}
		if best < 0 {
			break
		}
		next := sh.later[best]
		sh.later[best].order = DONE
		begin, found := l.out_count, sh.count
		if is_context(l, next.box) {
			context_show(l, sh, next)
			sh.count = found
		} else {
			group_show(l, sh, next, true)
			waits_turn(sh, best + 1, found) // those in it come right behind it
		}
		if next.order < FLOAT { // behind all others but the box itself, and before those that went there already
			outs_move(l, begin, back)
			back += l.out_count - begin
		} else {
			bars_last(l, frames, next.frame)
		}
	}
	sh.count = first
}

// Moves the bars of what scrolls `frame` behind all that is drawn so far, as they lie on what is in there. `frames` is how many
// there were before this context.
@(private = "file")
bars_last :: proc "contextless" (l: ^Layout, frames: int, frame: u16) {
	for at := frame; at != 0 && int(at) >= frames; at = l.frames[at].outer {
		if l.frames[at].kind != .Scroll {
			continue
		}
		for i := l.out_count - 1; i >= 0; i -= 1 {
			if bars := l.outs[i]; bars.kind == .Bars && bars.inner == at {
				copy(l.outs[i:], l.outs[i + 1:l.out_count])
				l.outs[l.out_count - 1] = bars
				break
			}
		}
	}
}

// Moves what is in inline elements with filters behind all else since `start`, as they are stacking contexts. `frames` is how
// many there were then. If there is no room, it stays where it is.
@(private = "file")
inlines_last :: proc "contextless" (l: ^Layout, start, frames: int) {
	is_last :: proc "contextless" (l: ^Layout, frame: u16, frames: int) -> bool {
		for at := frame; int(at) >= frames; at = l.frames[at].outer {
			if l.frames[at].is_inline {
				return true
			}
		}
		return false
	}
	any := false
	for &f in l.frames[min(frames, l.frame_count):l.frame_count] {
		any ||= f.is_inline
	}
	rest := l.outs[l.out_count:]
	if !any || len(rest) < l.out_count - start {
		return
	}
	at, count := start, 0
	for i in start ..< l.out_count {
		if is_last(l, l.outs[i].frame, frames) {
			rest[count] = l.outs[i]
			count += 1
		} else {
			l.outs[at] = l.outs[i]
			at += 1
		}
	}
	copy(l.outs[at:], rest[:count])
}

@(private)
turn :: proc "contextless" (list: []$T) {
	for i, j := 0, len(list) - 1; i < j; i, j = i + 1, j - 1 {
		list[i], list[j] = list[j], list[i]
	}
}

// https://www.w3.org/TR/CSS22/zindex.html#stacking-defs
@(private)
is_context :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	s := style(l, box)
	return !s.z_auto && is_layered(l, box) || s.word[.Position] == .Fixed || s.word[.Position] == .Sticky || s.opacity < 1 || moves(l, box) || .Context in effects_of(l, box)
}

// Whether its z-index counts
@(private)
is_layered :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	b := &l.boxes[box]
	if style(l, box).word[.Position] != .Static {
		return true
	}
	around := l.boxes[b.parent].kind
	return around == .Flex || around == .Grid
}

// Where the axis that runs backwards begins if the page is turned: far enough away that what is on the page is not below 0
TURN_FROM :: 65536

// What is drawn, and a place of the page, as if that was turned so that the line of the text runs across
in_line :: proc "contextless" (o: ^Out) -> (line: Out) {
	line = o^
	line.run = .Across
	switch o.run {
	case .Across:
	case .Down: line.x, line.y, line.w, line.h = o.y, TURN_FROM - o.x - o.w, o.h, o.w
	case .Up:   line.x, line.y, line.w, line.h = TURN_FROM - o.y - o.h, o.x, o.h, o.w
	}
	return
}

at_line :: proc "contextless" (run: Run, at: [2]f32) -> [2]f32 {
	switch run {
	case .Across:
	case .Down: return {at.y, TURN_FROM - at.x}
	case .Up:   return {TURN_FROM - at.y, at.x}
	}
	return at
}

@(private)
out_add :: proc "contextless" (l: ^Layout, out: Out, hangs := f32(0)) {
	if l.out_count == len(l.outs) {
		l.cut = true
		return
	}
	l.outs[l.out_count] = out
	l.out_count += 1
	long := out.w if out.run == .Across else out.h
	if long > hangs && out.kind != .Outline { // nobody has to scroll to spaces at the end of a line, or to what takes no room
		extent_note(l, out.frame, {out.x, out.y, out.w - hangs, out.h} if out.run == .Across else {out.x, out.y, out.w, out.h - hangs})
	}
	if out.w <= 0 || out.h <= 0 {
		return
	}
	g, area := &l.group, Area{out.x, out.y, out.x + out.w, out.y + out.h}
	area_add(&g.whole, area)
	if out.ground == 0 {
		area_add(&g.front, area)
	} else {
		NEAR :: 0.01
		f := g.front
		g.mixed |= area.x0 + NEAR < f.x1 && f.x0 + NEAR < area.x1 && area.y0 + NEAR < f.y1 && f.y0 + NEAR < area.y1
	}
}

// What there is to scroll to. https://www.w3.org/TR/css-overflow-3/#scrollable
@(private)
extent_note :: proc "contextless" (l: ^Layout, frame: u16, r: Rect) {
	r := r
	at := frame
	for {
		f := &l.frames[at]
		switch f.kind {
		case .Cut:
			f.all_w = max(f.all_w, r.x + r.w - f.x)
			f.all_h = max(f.all_h, r.y + r.h - f.y)
			right, bottom := min(r.x + r.w, f.cut.x + f.cut.w), min(r.y + r.h, f.cut.y + f.cut.h)
			r.x, r.y = max(r.x, f.cut.x), max(r.y, f.cut.y)
			r.w, r.h = right - r.x, bottom - r.y
			if f.open.y && r.w <= 0 { // it can still be scrolled to on the other axis
				r.x, r.w = clamp(r.x, f.cut.x, f.cut.x + f.cut.w), 0
			} else if f.open.x && r.h < 0 {
				r.y, r.h = clamp(r.y, f.cut.y, f.cut.y + f.cut.h), 0
			}
			if r.w <= 0 && !f.open.y || r.h < 0 {
				return
			}
		case .Scroll:
			f.all_w = max(f.all_w, r.x + r.w - f.x)
			f.all_h = max(f.all_h, r.y + r.h - f.y)
			return
		case .Fixed, .Inked: return
		case .Sticky, .Following, .Filtered:
		case .Moved: r = rect_moved(css.flat_of(f.m), r)
		}
		if at == 0 {
			break
		}
		at = f.outer // always one that was there before
	}
	back := l.boxes[1].axes.back // that of the page
	if (r.x < l.width if back.x else r.x + r.w > 0) && (r.y < l.height if back.y else r.y + r.h > 0) {
		if back.x {
			l.page_from.x = min(l.page_from.x, r.x)
		} else {
			l.page_width = max(l.page_width, r.x + r.w)
		}
		if back.y {
			l.page_from.y = min(l.page_from.y, r.y)
		}
		l.page_height = max(l.page_height, min(r.y + r.h, l.height) if back.y else r.y + r.h)
	}
}

// The box around a rectangle that was transformed, without what of it is behind the eye
rect_moved :: proc "contextless" (m: css.Flat, r: Rect) -> Rect {
	NEAR :: 1e-4 // our choice: as much as is still in front of it
	FAR :: 1e7
	x0, y0, x1, y1 := f64(FAR), f64(FAR), f64(-FAR), f64(-FAR)
	corners := [4][2]f64{{f64(r.x), f64(r.y)}, {f64(r.x) + f64(r.w), f64(r.y)}, {f64(r.x) + f64(r.w), f64(r.y) + f64(r.h)}, {f64(r.x), f64(r.y) + f64(r.h)}}
	before: [3]f64
	for i in 0 ..= 4 {
		at := corners[i & 3]
		one := [3]f64{m[0] * at.x + m[1] * at.y + m[2], m[3] * at.x + m[4] * at.y + m[5], m[6] * at.x + m[7] * at.y + m[8]}
		add: [2][3]f64
		count := 0
		if i > 0 && (one.z < NEAR) != (before.z < NEAR) { // where the side goes behind it
			add[0] = before + (one - before) * ((NEAR - before.z) / (one.z - before.z))
			add[0].z = NEAR
			count = 1
		}
		if i < 4 && one.z >= NEAR {
			add[count] = one
			count += 1
		}
		for q in add[:count] {
			x, y := clamp(q.x / q.z, -FAR, FAR), clamp(q.y / q.z, -FAR, FAR)
			x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x), max(y1, y)
		}
		before = one
	}
	if x0 > x1 {
		return {}
	}
	return {f32(x0), f32(y0), f32(x1 - x0), f32(y1 - y0)}
}

// The box of the element around that of another one, or 0. An inline element in between is one that has none.
// https://www.w3.org/TR/css-transforms-2/#3d-rendering-contexts
@(private)
box_around :: proc "contextless" (l: ^Layout, box: u32) -> (around: u32) {
	b := &l.boxes[box]
	if b.kind == .Lines || b.item != 0 || b.node == 0 && !b.generated {
		return
	}
	around = b.parent
	for around != 0 && (l.boxes[around].kind == .Lines || l.boxes[around].node == 0) {
		around = l.boxes[around].parent
	}
	return
}

// As css.moves, and also for what hides its back in a space that it shares: that is a plane of its own there.
@(private)
moves :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	s := style(l, box)
	if css.moves(l.c, s) {
		return true
	}
	if s.word[.Backface_Visibility] != .Hidden {
		return false
	}
	around := box_around(l, box)
	return around != 0 && css.is_deep(l.c, style(l, around))
}

// Those of parts of a table are left out, as their backgrounds are drawn by the cells.
@(private)
effects_of :: proc "contextless" (l: ^Layout, box: u32) -> (effects: css.Effects) {
	b := &l.boxes[box]
	if b.kind == .Row || b.kind == .Group || b.kind == .Column || b.kind == .Lines {
		return
	}
	effects = css.effects_of(l.c, style(l, box))
	if .Moves in effects {
		effects += {.Context, .Holds}
	}
	if .Layer in effects && is_layered(l, box) {
		effects += {.Context}
	}
	return
}

/*
The frame for what an inline element has in it: that of the innermost one with filters around it, which is made with the first
that is shown, or `outer`. `x` and `y` are where the box with all of its lines is.
https://www.w3.org/TR/filter-effects-1/#FilterProperty
*/
@(private)
inline_frame :: #force_no_inline proc "contextless" (l: ^Layout, item, holder: u32, x, y: f32, outer: u16) -> u16 {
	frame := outer
	last := u32(0)
	for { // from the outermost one to the innermost
		next := u32(0)
		for at := item; at != last; at = l.items[at].above {
			if s := &l.c.styles[l.items[at].style]; s.rare != 0 && .Root in css.effects_of(l.c, s) && !(last != 0 && l.items[at].node == l.items[last].node && l.items[at].style == l.items[last].style) {
				next = at
			}
		}
		if next == 0 {
			return frame
		}
		last = next
		node, style_ := l.items[next].node, l.items[next].style
		made := u16(0)
		for i := l.frame_count - 1; i > 0 && made == 0; i -= 1 {
			if f := &l.frames[i]; f.kind == .Filtered && f.node == node && f.style == style_ && f.outer == frame {
				made = u16(i)
			}
		}
		if made == 0 {
			r := inline_bounds(l, holder, next)
			dx, dy := moved_by(l, next, holder)
			r.x, r.y = r.x + x + dx, r.y + y + dy
			first := inline_bounds(l, holder, next, true)
			first.x, first.y = first.x + x + dx, first.y + y + dy
			if made = frame_add(l, {kind = .Filtered, outer = frame, node = node, style = style_, rect = r, limit = first, is_inline = true}); made == frame {
				return frame
			}
			out_add(l, {kind = .Filter, frame = made, style = style_, x = r.x, y = r.y, w = r.w, h = r.h})
		}
		frame = made
	}
}

// Whether an inline element is, or is in, the one of another item. One that a block interrupts has several.
@(private = "file")
is_part_of :: proc "contextless" (l: ^Layout, item, whole: u32) -> bool {
	for at := item; at != 0; at = l.items[at].above {
		if l.items[at].node == l.items[whole].node && l.items[at].style == l.items[whole].style {
			return true
		}
	}
	return false
}

// Around all boxes of an inline element, with the blocks in it, or only the first one, from the corner of the box that holds it
@(private)
inline_bounds :: proc "contextless" (l: ^Layout, holder, item: u32, is_first := false) -> Rect {
	area := AREA_NONE
	for child := l.boxes[holder].first; child != 0; child = l.boxes[child].next {
		b := &l.boxes[child]
		if b.kind != .Lines {
			if b.item != 0 && !b.floats && !b.out && is_part_of(l, b.item, item) {
				area_add(&area, {b.x, b.y, b.x + b.w, b.y + b.h})
			}
			continue
		}
		for &frag in l.frags[b.frag_first:][:b.frag_count] {
			if frag.kind == .Back && frag.node == l.items[item].node && frag.style == l.items[item].style {
				if is_first {
					return {b.x + frag.x, b.y + frag.y, frag.w, frag.h}
				}
				area_add(&area, {b.x + frag.x, b.y + frag.y, b.x + frag.x + frag.w, b.y + frag.y + frag.h})
			}
		}
	}
	return {area.x0, area.y0, area.x1 - area.x0, area.y1 - area.y0} if area.x0 <= area.x1 else {}
}

// The frame of the box of an element, if that says how what is in it is seen, or 0
@(private)
frame_around :: proc "contextless" (l: ^Layout, around: u32) -> (frame: u16) {
	if around == 0 || !css.moves(l.c, style(l, around)) {
		return
	}
	for frame = l.boxes[around].frame; frame != 0; frame = l.frames[frame].outer {
		if f := &l.frames[frame]; f.kind == .Moved && f.style == l.boxes[around].style && f.node == l.boxes[around].node {
			return
		}
	}
	return
}

// The box that an `offset-path` goes by: that of the element that makes the containing block. `corner` is that of its own border box.
// https://drafts.csswg.org/motion-1/#typedef-coord-box
@(private = "file")
ground_of :: #force_no_inline proc "contextless" (l: ^Layout, box: u32, corner: [2]f32) -> (g: css.Motion_Ground) {
	g.d = l.d
	g.size = {l.width, l.height}
	holder := l.boxes[box].parent
	if position := style(l, box).word[.Position]; position == .Absolute || position == .Fixed {
		item: u32
		if holder, item = holder_of(l, box); item != 0 {
			if area, ok := inline_area(l, holder, item); ok {
				r, _ := box_place(l, holder)
				g.at, g.size = {r.x + area.x, r.y + area.y}, {area.w, area.h}
				return
			}
		}
	} else {
		for holder != 0 && (l.boxes[holder].kind == .Lines || l.boxes[holder].node == 0 && !l.boxes[holder].generated) {
			holder = l.boxes[holder].parent
		}
	}
	if holder != 0 {
		r, _ := box_place(l, holder)
		g.at, g.size, g.pad, g.style = {r.x, r.y}, {r.w, r.h}, l.boxes[holder].pad, style(l, holder)
	}
	return
}

// Adds the frame of a box that is moved by a transform, and gives it, or `place` if there is nothing to do.
@(private)
moved_frame :: #force_no_inline proc "contextless" (l: ^Layout, box: u32, place: u16, frame: Frame) -> u16 {
	b := &l.boxes[box]
	s := style(l, box)
	f := frame
	around := box_around(l, box)
	outer := frame_around(l, around)
	shares := outer != 0 && outer == place && l.frames[outer].scene != 0 && css.is_deep(l.c, style(l, around))
	if !shares && !css.moves(l.c, s) {
		return place
	}
	at := f.rect
	#partial switch s.word[.Transform_Box] { // https://www.w3.org/TR/css-transforms-1/#transform-box
	case .Content_Box, .Fill_Box:
		at = {f.x + b.pad[.Left], f.y + b.pad[.Top], b.w - across(b.pad), b.h - upright(b.pad)}
	}
	f.kind = .Moved
	ground: css.Motion_Ground
	if css.rare_of(l.c, s).offset_path.count > 0 {
		ground = ground_of(l, box, {f.x, f.y})
		ground.at -= {at.x, at.y}
		ground.own = {f.x - at.x, f.y - at.y}
	}
	f.m = css.moved(l.c, s, at.w, at.h, &ground)
	begins := !shares && css.is_deep(l.c, s)
	if f.m == css.MATRIX_ONE && !shares && !begins && !css.rare_of(l.c, s).has_view {
		return place
	}
	f.m = css.matrix_around(f.m, at.x, at.y)
	if outer != 0 {
		o := &l.frames[outer]
		if view, ok := css.view_of(l.c, style(l, around), o.w, o.h); ok {
			f.m = css.matrix_join(f.m, css.matrix_around(view, o.x, o.y))
		}
		if shares {
			f.m = css.matrix_join(f.m, o.m)
			f.scene, f.outer = o.scene, l.frames[o.scene].outer
		}
	}
	f.is_away = css.is_lost(f.m, s.word[.Backface_Visibility] == .Hidden)
	made := frame_add(l, f)
	if made == f.outer { // there was no room
		return place
	}
	if begins {
		l.frames[made].scene = made
	}
	return made
}

// Another frame within `outer`, or that one itself if there is no room
@(private)
frame_add :: proc "contextless" (l: ^Layout, frame: Frame) -> u16 {
	if l.frame_count >= min(len(l.frames), 65535) {
		return frame.outer
	}
	l.frames[l.frame_count] = frame
	l.frame_count += 1
	return u16(l.frame_count - 1)
}

// Shows a box and what is in it. This calls itself for each level of the page, so all that takes room is in others.
@(private)
box_show :: #force_no_inline proc "contextless" (l: ^Layout, sh: ^Shower, box: u32, x, y: f32, frame: u16, now: bool) {
	if l.boxes[box].hidden {
		hidden_show(l, sh, box, box, x, y, frame)
		return
	}
	place := Late{box = box, frame = frame, x = x, y = y, view = l.view, whole = l.whole}
	view, whole := l.view, l.whole
	defer l.view, l.whole = view, whole
	own, ok := box_begin(l, sh, &place, now)
	if now {
		sh.back = l.out_count
	}
	if l.group.from < 0 {
		l.group.from, l.group.front = l.out_count, AREA_NONE
	}
	b := &l.boxes[box]
	b.frame, b.is_shown = place.frame, ok || b.kind == .Picture || b.kind == .Control
	if !ok {
		return
	}
	if b.kind == .Lines {
		for i in 0 ..< b.frag_count {
			if inner := frag_show(l, b.frag_first + i, &place); inner != 0 {
				group_show(l, sh, {box = inner, x = place.x, y = place.y, frame = place.frame, view = l.view, whole = l.whole}, false)
			}
		}
		for number := b.item; number != 0; number = l.items[number].next {
			if item := &l.items[number]; item.kind == .Float || item.kind == .Out || item.kind == .Atom && l.boxes[item.box].hidden {
				box_show(l, sh, item.box, place.x, place.y, place.frame, false)
			}
		}
		return
	}
	if b.strip != 0 {
		if b.has_legend {
			box_show(l, sh, b.first, place.x, place.y, place.frame, false)
		}
		columns_show(l, sh, box, &place, own)
	}
	if b.kind == .Table && l.view != 0 && !l.whole {
		head_show(l, sh, &place)
		foot_show(l, sh, &place)
	}
	if b.gaps != 0 {
		gaps_show(l, box, &place)
	}
	for child := b.first; child != 0 && b.strip == 0; child = l.boxes[child].next {
		if b.kind == .Flex || b.kind == .Grid { // https://www.w3.org/TR/css-flexbox-1/#painting
			group_show(l, sh, {box = child, x = place.x, y = place.y, frame = place.frame, view = l.view, whole = l.whole}, false)
		} else {
			box_show(l, sh, child, place.x, place.y, place.frame, false)
		}
	}
	if style(l, box).word[.Visibility] == .Visible {
		if l.view == 0 || l.whole {
			outline_show(l, b.style, own, {place.x, place.y, b.w, b.h})
		} else if v := &l.views[l.view]; is_viewed(v, place.y, b.h) {
			cut, r := cut_frame(l, v, own, place.y, b.h, b.goes_out), Rect{place.x, place.y, b.w, b.h}
			if cut != own && style(l, box).word[.Box_Decoration_Break] == .Clone {
				above, below := clones_around(l, box)
				cut, r = own, clone_rect(v, r, above, below, b.goes_out)
			}
			outline_show(l, b.style, cut, r)
		}
	}
	if place.frame != own && l.frames[place.frame].kind == .Scroll {
		bars_show(l, own, place.frame, b.pad[.Bottom])
	}
}

// Goes on with the same slice further down
@(private)
view_move :: proc "contextless" (l: ^Layout, by: f32) {
	moved := l.views[l.view]
	moved.top += by
	moved.bottom += by
	moved.under += by
	if made := view_add(l, moved); made != 0 {
		l.view = made
	}
}

// The part of a box that is in a slice. Where the box has ended before, or has not begun, that is a place without height.
@(private)
part_rect :: proc "contextless" (v: ^View, r: Rect, goes_out: bool) -> Rect {
	top := r.y if v.is_first else max(r.y, v.top)
	bottom := min(r.y + r.h, v.under if goes_out else v.bottom)
	return {r.x, top, r.w, max(bottom - top, 0)}
}

// The same for one whose parts look like a box each, between what the boxes around it repeat
@(private)
clone_rect :: proc "contextless" (v: ^View, r: Rect, above, below: f32, goes_out: bool) -> Rect {
	limit := v.under if goes_out else v.bottom
	top := r.y if v.is_first || r.y > v.top else v.top + above
	bottom := r.y + r.h if r.y + r.h <= limit + NEAR else limit - below
	return {r.x, top, r.w, bottom - top}
}

// Nothing below the pointer is an outline, so it has no node.
@(private)
outline_show :: proc "contextless" (l: ^Layout, style_: u32, frame: u16, r: Rect) {
	s := &l.c.styles[style_]
	if s.rare == 0 {
		return
	}
	if o := &css.rare_of(l.c, s).outline; o.style != .None && o.width > 0 {
		out := o.width + max(o.offset, -min(r.w, r.h) / 2)
		out_add(l, {kind = .Outline, frame = frame, style = style_, x = r.x - out, y = r.y - out, w = r.w + 2 * out, h = r.h + 2 * out})
	}
}

@(private)
bars_show :: #force_no_inline proc "contextless" (l: ^Layout, outer, frame: u16, below: f32) {
	f := &l.frames[frame]
	if f.all_h > f.h {
		f.all_h += below // https://www.w3.org/TR/css-overflow-3/#scrollable
	}
	out_add(l, {kind = .Bars, frame = outer, inner = frame, style = f.style, node = f.node, x = f.x, y = f.y, w = f.w, h = f.h})
}

// Shows one piece of a line, or returns the box that it stands for.
@(private)
frag_show :: #force_no_inline proc "contextless" (l: ^Layout, number: u32, place: ^Late) -> u32 {
	frag := &l.frags[number]
	if l.view != 0 && !l.whole && !in_view(&l.views[l.view], place.y + frag.top + frag.over + frag.pushed) {
		return 0
	}
	if frag.box != 0 {
		return frag.box
	}
	lines := &l.boxes[place.box]
	dx, dy := moved_by(l, frag.above, lines.parent)
	frame := inline_frame(l, frag.above, lines.parent, place.x - lines.x, place.y - lines.y, place.frame)
	if frag.kind == .Text && frag.text == "" { // what an end with dots has left out
		return 0
	}
	if s := &l.c.styles[frag.style]; s.word[.Visibility] == .Visible && s.opacity >= 0.05 {
		out_add(l, {
			kind = frag.kind, run = frag.run, ends = frag.ends, frame = frame, style = frag.style, node = frag.node,
			x = place.x + frag.x + dx, y = place.y + frag.y + dy, w = frag.w, h = frag.h, baseline = frag.ascent, text = frag.text,
			turned = frag.kind == .Text && frag.level & 1 == 1, plain = frag.plain, apart_up = frag.apart_up, cut = frag.cut, marked = frag.marked,
			gap_x = place.x + dx if frag.cut != 0 else 0,
		}, frag.hangs)
		if frag.kind == .Back {
			outline_show(l, frag.style, frame, {place.x + frag.x + dx, place.y + frag.y + dy, frag.w, frag.h})
		}
	}
	return 0
}

/*
Shows the box itself. `place` is that of its parent, and becomes that of what is in it; `own` is the frame of the box.
False if there is no more to show.
*/
@(private)
box_begin :: #force_no_inline proc "contextless" (l: ^Layout, sh: ^Shower, place: ^Late, now: bool) -> (own: u16, ok: bool) {
	b := &l.boxes[place.box]
	s := style(l, place.box)
	if b.kind == .Column {
		return
	}
	if b.kind == .Lines {
		place.x += b.x
		place.y += b.y
		return place.frame, true
	}
	if b.spans && l.view != 0 && !now && l.views[l.view].spanner != place.box && l.spanner != place.box && !l.whole {
		if b.leaks {
			leaks_show(l, sh, place)
		}
		return // it has a slice of its own
	}
	position := s.word[.Position]
	is_cut := s.clips == .All || s.word[.Clip] == .Hidden && (position == .Absolute || position == .Fixed)
	if s.opacity < 0.05 || is_cut {
		return
	}
	is_out := position == .Absolute || position == .Fixed
	if is_out && l.view != 0 && !now { // what holds it can be around the columns
		holder, item := holder_of(l, place.box)
		if l.again != 0 && (holder == 0 || !box_within(l, holder, l.again)) {
			return
		}
		for l.view != 0 && box_within(l, l.strips[l.views[l.view].strip].box, holder) {
			v := &l.views[l.view]
			if item != 0 && l.strips[v.strip].box == holder { // that element is in the columns
				break
			}
			if !v.is_first && !l.whole {
				return
			}
			place.x -= v.dx
			place.y -= v.dy
			l.view, l.whole = v.outer, false
		}
		if l.whole && l.view != 0 { // is that because of a box around the holder?
			l.whole = false
			for at := holder; at != 0 && at != l.strips[l.views[l.view].strip].box; at = l.boxes[at].parent {
				l.whole ||= l.boxes[at].whole
			}
		}
		if _, y := moved_between(l, place.box, holder); y != 0 && item == 0 && l.view != 0 && !l.whole { // it is cut where the holder is
			view_move(l, -y)
		}
		place.view, place.whole = l.view, l.whole
	}
	if l.view != 0 && !l.whole && b.whole {
		if !in_view(&l.views[l.view], place.y + b.y) {
			if b.leaks {
				leaks_show(l, sh, place)
			}
			return
		}
		l.whole, place.whole = true, true
	}
	if b.item != 0 && !now && !is_out { // else it has that of the inline element already
		holder, x, y := b.parent, place.x, place.y
		if l.boxes[holder].kind == .Lines {
			x, y = x - l.boxes[holder].x, y - l.boxes[holder].y
			holder = l.boxes[holder].parent
		}
		place.frame = inline_frame(l, b.item, holder, x, y, place.frame)
	}
	is_moved, effects := moves(l, place.box), effects_of(l, place.box)
	if !now && sh.count < len(sh.later) && b.kind != .Cell && b.kind != .Row {
		is_late := position != .Static || is_moved || .Context in effects || s.opacity < 1 || !s.z_auto && is_layered(l, place.box)
		if is_late || b.floats {
			if is_out { // nothing cuts it off between it and that box
				holder, item := holder_of(l, place.box)
				if item != 0 && is_left_out(l, holder, item) {
					return
				}
				place.frame = l.boxes[holder].frame if holder != 0 else l.root_frame
				if item != 0 && .Root in css.effects_of(l.c, &l.c.styles[l.items[item].style]) {
					corner, _ := box_place(l, holder)
					place.frame = inline_frame(l, item, holder, corner.x, corner.y, place.frame)
				}
			} else if b.floats {
				place.frame = float_frame(l, place.box, place.y, place.frame)
			}
			top := top_at(l, place.box) if is_out else -1
			if is_out && top < 0 {
				place.frame = clipped_frame(l, place.box, place.frame)
			}
			if top >= 0 {
				sh.tops[top], sh.waits[top] = place^, true
				return
			}
			place.order = FLOAT
			place.under = !is_late && css.rare_of(l.c, s).shape.count > 0
			if is_late {
				place.order = 0 if s.z_auto || !is_layered(l, place.box) else 2 * i32(s.z)
			}
			sh.later[sh.count] = place^
			sh.count += 1
			return
		}
	}
	px, py := place.x, place.y
	place.x += b.x
	place.y += b.y + b.raised
	if b.item != 0 || position == .Relative {
		around := l.boxes[b.parent].parent if l.boxes[b.parent].kind == .Lines else b.parent
		dx, dy := moved_by(l, b.item, around)
		if position == .Relative {
			x, y := relative_by(l, s, around)
			dx, dy = dx + x, dy + y
		}
		place.x += dx
		place.y += dy
	}
	x, y := place.x, place.y
	if l.view != 0 && !l.whole && y != py + b.y { // each part is moved by itself
		view_move(l, y - py - b.y)
	}
	frame := Frame{outer = place.frame, node = b.node, style = b.style, rect = {x, y, b.w, b.h}}
	if position == .Fixed && (place.frame == l.root_frame || is_in_window(l, place.box, place.frame)) { // else it is in one that is transformed
		frame.kind = .Fixed
		place.frame = frame_add(l, frame)
		frame.outer = place.frame
	} else if position == .Sticky && b.parent != 0 { // https://www.w3.org/TR/css-position-3/#sticky-pos
		parent := &l.boxes[b.parent]
		frame.kind = .Sticky
		frame.limit = {px + parent.pad[.Left], py + parent.pad[.Top], parent.w - across(parent.pad), parent.h - upright(parent.pad)}
		place.frame = frame_add(l, frame)
		frame.outer = place.frame
	}
	if b.follows != 0 { // https://drafts.csswg.org/css-anchor-position-1/#scroll
		if _, anchor := box_place(l, b.follows); anchor != place.frame {
			frame.kind, frame.anchor, frame.along = .Following, anchor, b.along
			place.frame = frame_add(l, frame)
			frame.outer = place.frame
		}
	}
	if is_moved || l.frames[place.frame].is_away { // what is in something that shares its space can be seen without that
		part := frame
		if l.view != 0 && !l.whole { // each part goes by its own size. https://www.w3.org/TR/css-break-3/#transforms
			part.rect = part_rect(&l.views[l.view], frame.rect, b.goes_out)
		}
		place.frame = moved_frame(l, place.box, place.frame, part)
		frame.outer = place.frame
	}
	if .Root in effects {
		frame.kind, frame.box = .Filtered, place.box
		place.frame = frame_add(l, frame)
		frame.box = 0
		if place.frame != frame.outer {
			out_add(l, {kind = .Filter, frame = place.frame, style = b.style, x = x, y = y, w = b.w, h = b.h, ground = l.group.level})
			if b.node == l.d.html {
				l.root_frame = place.frame
			}
		}
		frame.outer = place.frame
	}
	own = place.frame
	cut, seen := own, true
	if l.view != 0 && !l.whole {
		seen = is_viewed(&l.views[l.view], y, b.h)
		if seen {
			cut = cut_frame(l, &l.views[l.view], own, y, b.h, b.goes_out)
		}
	}
	if b.w > 0 && b.h > 0 && b.node != l.d.html && b.node != l.d.body && seen { // also if there is nothing of it to see
		extent_note(l, cut, {x, y, b.w, b.h})
	}
	if s.word[.Visibility] == .Visible && seen {
		is_row := b.kind == .Row || b.kind == .Group
		if b.kind == .Cell {
			cell_grounds(l, place.box, px, py, x, y, cut)
		}
		out := Out{kind = .Back, ends = {.Left, .Right}, frame = cut, style = b.style, node = b.node, x = x, y = y + b.above, w = b.w, h = b.h - b.above - b.below}
		if b.shared || is_row {
			out.ends += {.Shared} if b.kind == .Cell else {.Bare}
		}
		if b.has_legend {
			k := &l.boxes[b.first]
			out.gap_x, out.gap_w = x + k.x, k.w
		}
		has_image := css.has_border_image(l.c, s)
		if is_row && (!has_ground(s) || cells_apart(l, table_of(l, place.box))) {
			// its borders are for the cells, and so is its background if there is something between them
		} else if is_owner := b.style == sh.owner || b.plain != 0 && b.plain == sh.owner; (is_seen(s) || has_image) && !is_owner || (is_owner && (border_seen(s) || has_image)) {
			ground := out
			ground.ground = l.group.level if !css.is_text_ground(l.c, s) else 0 // that is only seen through the text behind it
			if cut != own && s.word[.Box_Decoration_Break] == .Clone { // each part looks like a box
				above, below := clones_around(l, place.box)
				r := clone_rect(&l.views[l.view], {ground.x, ground.y, ground.w, ground.h}, above, below, b.goes_out)
				ground.y, ground.h, ground.frame = r.y, r.h, own
			}
			out_add(l, ground)
		} else if b.node == l.d.html || b.node == l.d.body {
			if l.boxes[1].axes.down {
				extent_note(l, out.frame, {max(out.x, -1e6), max(out.y, -1e6), min(out.w, 1e6), min(out.h, 1e6)})
			} else { // our choice: how wide it is without anything to see in it gives nothing to scroll to
				l.page_height = max(l.page_height, min(out.y + out.h, 1e6))
			}
		}
		if b.kind == .Picture || b.kind == .Control {
			out.kind = .Picture if b.kind == .Picture else .Control
			out.x += b.pad[.Left]
			out.y += b.pad[.Top]
			out.w -= across(b.pad)
			out.h -= upright(b.pad)
			out_add(l, out)
			outline_show(l, b.style, own, {x, y, b.w, b.h})
			return own, false
		}
		if s.word[.Display] == .List_Item && (b.node != 0 || b.generated) && s.word[.List_Style_Type] != .None && !marker_is_text(s) && !b.marked &&
			!(.Paint in keeps_of(l, place.box) && s.word[.List_Style_Position] != .Inside) { // that would be cut off
			if first := y + max(b.baseline, 0); l.view == 0 || l.whole || in_view(&l.views[l.view], first) || b.baseline < 0 {
				marker_show(l, place.box, x, y, own)
			}
		}
	}
	if is_skipping(l, b) { // what is in it has its place, for scripts, but in a frame where nothing is seen. https://www.w3.org/TR/css-contain-2/#content-visibility
		place.frame = frame_add(l, {kind = .Cut, outer = own, style = b.style, rect = {x, y, 0, 0}, cut = {x, y, 0, 0}})
		if place.frame == own {
			return own, false
		}
		frame.outer = place.frame
	}
	// https://www.w3.org/TR/css-overflow-3/#overflow-control. That of the page itself is the one of the window.
	across_, down := s.word[.Overflow_X], s.word[.Overflow_Y]
	is_visible := across_ == .Visible && down == .Visible
	keeps := keeps_of(l, place.box)
	cuts_all := .Paint in keeps // https://www.w3.org/TR/css-contain-2/#containment-paint
	is_page := b.node != 0 && (b.node == l.d.html || b.node == l.d.body && body_is_page(l))
	if is_visible && !cuts_all || is_page || b.kind == .Row || b.kind == .Group {
		if .Layout in keeps && !is_page && b.first != 0 { // https://www.w3.org/TR/css-contain-2/#containment-layout
			frame.kind, frame.node = .Inked, 0
			place.frame = frame_add(l, frame)
		}
		return own, true
	}
	wide := s.length[.Border_Left_Width].px
	high := s.length[.Border_Top_Width].px
	frame.kind = .Scroll if across_ == .Auto || across_ == .Scroll || down == .Auto || down == .Scroll else .Cut
	frame.rect = {x + wide, y + high, max(b.w - wide - s.length[.Border_Right_Width].px, 0), max(b.h - high - s.length[.Border_Bottom_Width].px, 0)}
	if l.view != 0 && !l.whole {
		v := &l.views[l.view]
		top, bottom := frame.y if v.is_first else max(frame.y, v.top), min(frame.y + frame.h, v.under if b.goes_out else v.bottom)
		frame.y, frame.h = top, max(bottom - top, 0)
	}
	frame.cut = cut_rect(l, place.box, {x, y, b.w, b.h})
	if scrolls(across_) {
		r := frame.cut
		frame.cut.x, frame.cut.y = max(r.x, frame.x), max(r.y, frame.y)
		frame.cut.w, frame.cut.h = max(min(r.x + r.w, frame.x + frame.w) - frame.cut.x, 0), max(min(r.y + r.h, frame.y + frame.h) - frame.cut.y, 0)
	}
	if is_visible { // no script can scroll it
		frame.node = 0
	}
	if frame.kind == .Cut && across_ == .Visible && !cuts_all { // only `clip` leaves the other direction as it is
		frame.cut.x, frame.cut.w, frame.open.x = -1e6, 1.1e7, true
	}
	if frame.kind == .Cut && down == .Visible && !cuts_all {
		frame.cut.y, frame.cut.h, frame.open.y = -1e6, 1.1e7, true
	}
	place.frame = frame_add(l, frame)
	return own, true
}

// What a box at `r` shows of what is in it, as far as that is in this slice
@(private)
cut_rect :: proc "contextless" (l: ^Layout, box: u32, r: Rect) -> Rect {
	b, s := &l.boxes[box], style(l, box)
	edge := css.cut_edge(l.c, s)
	less: [css.Side]f32
	for &one, side in less {
		border := s.length[css.Lengths(int(css.Lengths.Border_Top_Width) + int(side))].px
		one = (0 if edge.box == .Border_Box else b.pad[side] if edge.box == .Content_Box else border) - edge.out
	}
	top, bottom := r.y + less[.Top], r.y + r.h - less[.Bottom]
	if l.view != 0 && !l.whole {
		v := &l.views[l.view]
		top, bottom = top if v.is_first else max(top, v.top), min(bottom, v.under if b.goes_out else v.bottom)
	}
	return {r.x + less[.Left], top, max(r.w - less[.Left] - less[.Right], 0), max(bottom - top, 0)}
}

// Whether a fixed box goes by the window, although it has the frame of a clip-path around it
@(private)
is_in_window :: proc "contextless" (l: ^Layout, box: u32, frame: u16) -> bool {
	if f := &l.frames[frame]; f.kind != .Filtered || l.c.styles[f.style].clips == .None {
		return false
	}
	holder, item := holder_of(l, box)
	return holder == 0 && item == 0
}

/*
The frame of a box that is placed by one further out than its parent: that of the innermost clip-path in between, which cuts it off
all the same, or `frame`. Our choice: whatever else cuts off the element with that one then does so too.
https://www.w3.org/TR/css-masking-1/#the-clip-path
*/
@(private)
clipped_frame :: #force_no_inline proc "contextless" (l: ^Layout, box: u32, frame: u16) -> u16 {
	holder, _ := holder_of(l, box)
	for at := l.boxes[box].parent; at != 0 && at != holder; at = l.boxes[at].parent {
		b := &l.boxes[at]
		if b.kind == .Lines || b.node == 0 && !b.generated || style(l, at).clips == .None {
			continue
		}
		for one := b.frame; one != 0; one = l.frames[one].outer {
			if l.frames[one].kind == .Filtered && l.frames[one].box == at {
				return one
			}
		}
	}
	return frame
}

// Of a box that is in another column: only what is positioned in it by a box around it.
@(private)
leaks_show :: proc "contextless" (l: ^Layout, sh: ^Shower, place: ^Late) {
	leaks_from(l, sh, place, place.x, place.y, false)
}

// The same for what is in a box with columns that has its place already, and for what that one holds: `place` is for what is in it.
@(private)
held_show :: proc "contextless" (l: ^Layout, sh: ^Shower, place: ^Late) {
	leaks_from(l, sh, place, place.x - l.boxes[place.box].x, place.y - l.boxes[place.box].y, true)
}

@(private)
leaks_from :: proc "contextless" (l: ^Layout, sh: ^Shower, place: ^Late, x, y: f32, with_own: bool) {
	x, y := x, y
	for at := place.box; at != 0; {
		b := &l.boxes[at]
		if b.out && at != place.box {
			if holder, item := holder_of(l, at); holder != 0 && (!box_within(l, holder, place.box) || with_own && holder == place.box && item == 0) {
				box_show(l, sh, at, x, y, place.frame, false)
			}
		}
		if b.leaks && (at == place.box || !b.out) {
			x += b.x
			y += b.y
			for item := b.item if b.kind == .Lines else 0; item != 0; item = l.items[item].next {
				if inner := l.items[item].box; l.items[item].kind == .Out {
					if holder, around := holder_of(l, inner); holder != 0 && (!box_within(l, holder, place.box) || with_own && holder == place.box && around == 0) {
						box_show(l, sh, inner, x, y, place.frame, false)
					}
				}
			}
			if b.first != 0 {
				at = b.first
				continue
			}
			x -= b.x
			y -= b.y
		}
		for at != place.box && l.boxes[at].next == 0 {
			at = l.boxes[at].parent
			x -= l.boxes[at].x
			y -= l.boxes[at].y
		}
		if at == place.box {
			return
		}
		at = l.boxes[at].next
	}
}

// -- Backgrounds in tables: https://www.w3.org/TR/CSS22/tables.html#table-layers --

@(private)
has_ground :: #force_inline proc "contextless" (s: ^css.Style) -> bool {
	return s.color[.Background_Color] >> 24 != 0 || s.picture.count > 0
}

// Whether each cell draws its part of a row, and not the row all of it: with room between them, or if one can have a shape
@(private)
cells_apart :: proc "contextless" (l: ^Layout, table: u32) -> bool {
	s := style(l, table)
	return s.word[.Border_Collapse] != .Collapse && (s.length[.Spacing_X].px > 0 || s.length[.Spacing_Y].px > 0 || l.c.has_border_shapes)
}

// The table that a row or a group is in
@(private)
table_of :: proc "contextless" (l: ^Layout, box: u32) -> u32 {
	parent := l.boxes[box].parent
	return l.boxes[parent].parent if l.boxes[parent].kind == .Group else parent
}

// What a cell shows of its column and row and of the groups around them. `row_x` and `row_y` are where its row is.
@(private)
cell_grounds :: proc "contextless" (l: ^Layout, cell: u32, row_x, row_y, x, y: f32, frame: u16) {
	row := l.boxes[cell].parent
	table := table_of(l, row)
	around := l.boxes[row].parent
	group := around if around != table else 0
	group_x, group_y := row_x - l.boxes[row].x, row_y - l.boxes[row].y
	table_x, table_y := group_x, group_y
	if group != 0 {
		table_x, table_y = group_x - l.boxes[group].x, group_y - l.boxes[group].y
	}
	if l.boxes[table].has_columns {
		if column := column_at(l, table, int(l.boxes[cell].column)); column != 0 {
			if above := column_group(l, table, column); above != 0 {
				part_show(l, above, cell, table_x, table_y, x, y, frame)
			}
			part_show(l, column, cell, table_x, table_y, x, y, frame)
		}
	}
	if cells_apart(l, table) {
		if group != 0 {
			part_show(l, group, cell, table_x, table_y, x, y, frame)
		}
		part_show(l, row, cell, group_x, group_y, x, y, frame)
	}
}

@(private)
part_show :: proc "contextless" (l: ^Layout, box, cell: u32, around_x, around_y, x, y: f32, frame: u16) {
	b := &l.boxes[box]
	if s := style(l, box); !has_ground(s) || s.word[.Visibility] != .Visible {
		return
	}
	out_add(l, {
		kind = .Back, ends = {.Part}, frame = frame, ground = l.group.level, style = b.style, node = b.node, x = x, y = y, w = l.boxes[cell].w, h = l.boxes[cell].h, ink = l.boxes[cell].style,
		gap_x = around_x + b.x, baseline = around_y + b.y, gap_w = b.w, gap_h = b.h,
	})
}

@(private)
border_seen :: proc "contextless" (s: ^css.Style) -> bool {
	return s.length[.Border_Top_Width].px + s.length[.Border_Right_Width].px + s.length[.Border_Bottom_Width].px + s.length[.Border_Left_Width].px > 0
}

// The triangle of a <summary>. https://www.w3.org/TR/css-counter-styles-3/#disclosure-open
@(private)
is_disclosure :: proc "contextless" (type: css.Word) -> bool {
	return type == .Disclosure_Closed || type == .Disclosure_Open
}

// Whether the marker stands in the first line, and has its place there
@(private)
marker_is_text :: proc "contextless" (s: ^css.Style) -> bool {
	return s.word[.Display] == .List_Item && s.word[.List_Style_Position] == .Inside && is_disclosure(s.word[.List_Style_Type])
}

// How the marker of a list item looks: as its ::marker, or as the item if no sheet has one
@(private)
marker_style :: proc "contextless" (l: ^Layout, item: u32) -> u32 {
	return item + u32(l.c.styles[item].marker)
}

// The number or dot of a list item. https://www.w3.org/TR/css-lists-3/#markers
@(private)
marker_show :: proc "contextless" (l: ^Layout, box: u32, x, y: f32, frame: u16) {
	b := &l.boxes[box]
	s := style(l, box)
	number := marker_style(l, b.plain if b.plain != 0 else b.style)
	own := &l.c.styles[number]
	ascent, descent := l.metrics(l.user_ptr, own)
	baseline := b.baseline if b.baseline >= 0 else ascent
	if first := b.first; b.baseline < 0 && first != 0 && l.boxes[first].baseline >= 0 { // it keeps that to itself
		baseline = l.boxes[first].y + l.boxes[first].baseline
	}
	type := s.word[.List_Style_Type]
	turned := from_right(s) // then it stands at the right
	out := Out{kind = .Marker, frame = frame, style = number, node = b.node, y = y + baseline - ascent, h = ascent + descent, baseline = ascent}
	if type != .Disc && type != .Circle && type != .Square {
		value := int(b.number)
		start := l.text_used
		count := 0
		if turned { // as it is seen
			count = copy(l.texts[start:], " " if is_disclosure(type) else " .")
		}
		digits := l.texts[start + count:]
		written := css.number_write(type, value, digits)
		if turned && written > 1 && digits[0] == '-' { // the minus belongs to no direction of its own, so it goes as the list does
			copy(digits, digits[1:written])
			digits[written - 1] = '-'
		}
		count += written
		if !turned {
			count += copy(l.texts[start + count:], " " if is_disclosure(type) else ". ")
		}
		l.text_used += count
		out.text = string(l.texts[start:][:count])
		out.w = l.measure(l.user_ptr, own, out.text)
		out.x = x - out.w if !turned else x + b.w
	} else {
		out.w = own.size * 0.4
		out.x = x - own.size * 0.9 if !turned else x + b.w + own.size * 0.9 - out.w
	}
	if s.word[.List_Style_Position] == .Inside {
		out.x = x + b.pad[.Left] - out.w - 4 if !turned else x + b.w - b.pad[.Right] + 4 // the text does not make room for it
	}
	out_add(l, out)
}
