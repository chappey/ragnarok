package page

import "lib:math"
import "lib:web/css"
import "lib:web/html"
import "lib:web/layout"

/*
Where the frames of lib:web/layout are when the page is scrolled to some place. All on the page has the coordinates of the
layout; here those get to where it is seen. What is only shifted needs just that; what is scaled or turned has a space
of its own, that of the frame which does it, and is drawn aside first: see paint.odin.

https://www.w3.org/TR/css-position-3/#stickypos-insets https://www.w3.org/TR/css-overflow-3/#scrolling
https://www.w3.org/TR/css-transforms-1/#transform-rendering
*/

SCROLLS_MOST :: 64 // our choice: boxes that were scrolled and keep their place

Scroll :: struct {
	node: html.Ref,
	at:   [2]f32,
}

Seen :: struct {
	shift:  [2]f32, // from the layout to the space that it is in
	clip:   layout.Rect, // in that space
	painted: layout.Rect, // the same without what is around a filter, as that can move what is outside into it
	space:  u16, // the frame that made it, or 0 for the page
	effect: u16, // the innermost frame, itself or around it, that is not only shift and clip
	filter: u16, // the innermost Filtered frame, itself or around it, or 0
	view:   layout.Rect, // Scroll: what is seen of it, before the clips around it. In the space
}

FAR :: layout.Rect{-1e7, -1e7, 2e7, 2e7}

@(private)
cut :: proc "contextless" (a, b: layout.Rect) -> layout.Rect {
	x, y := max(a.x, b.x), max(a.y, b.y)
	return {x, y, max(min(a.x + a.w, b.x + b.w) - x, 0), max(min(a.y + a.h, b.y + b.h) - y, 0)}
}

@(private)
shifted :: #force_inline proc "contextless" (r: layout.Rect, by: [2]f32) -> layout.Rect {
	return {r.x + by.x, r.y + by.y, r.w, r.h}
}

// Says which part of the page is in the window, and finds out where everything is then.
look :: proc "contextless" (p: ^Page, view: layout.Rect) {
	p.looks += int(p.view != view)
	p.view = view
	p.seen[0] = {clip = FAR, painted = FAR, view = view}
	for i in 1 ..< max(p.l.frame_count, 1) {
		f, s := &p.frames[i], &p.seen[i]
		s^ = p.seen[f.outer]
		switch f.kind {
		case .Inked:
		case .Cut:
			s.clip = cut(s.clip, shifted(f.cut, s.shift))
			s.painted = cut(s.painted, shifted(f.cut, s.shift))
			if f.open.x || f.open.y { // https://www.w3.org/TR/css-overflow-3/#corner-clipping
			} else if is_rounded(&p.styles[f.style]) || css.has_border_shape(&p.c, &p.styles[f.style]) {
				s.effect = u16(i)
			}
			if one := scroll_of(p, f.node, false); one != nil { // by a script
				one.at = {clamp(one.at.x, 0, max(f.all_w - f.w, 0)), clamp(one.at.y, 0, max(f.all_h - f.h, 0))}
				s.shift -= one.at
			}
		case .Scroll:
			s.view = shifted(f.rect, s.shift)
			s.clip, s.painted = cut(s.clip, shifted(f.cut, s.shift)), cut(s.painted, shifted(f.cut, s.shift))
			if is_rounded(&p.styles[f.style]) || css.has_border_shape(&p.c, &p.styles[f.style]) {
				s.effect = u16(i)
			}
			if one := scroll_of(p, f.node, false); one != nil {
				one.at = {clamp(one.at.x, 0, max(f.all_w - f.w, 0)), clamp(one.at.y, 0, max(f.all_h - f.h, 0))}
				s.shift -= one.at
			}
		case .Fixed: s^ = {shift = {view.x, view.y}, clip = view, painted = view, view = view, effect = s.effect, filter = s.filter}
		case .Sticky: s.shift += sticky_shift(p, f, s)
		case .Following:
			by := scrolled_by(p, f.anchor) - scrolled_by(p, f.outer)
			s.shift += {by.x if f.along.x else 0, by.y if f.along.y else 0}
		case .Moved:
			if m := css.flat_of(f.m); f.scene == 0 && !f.is_away && css.flat_is_shift(m) {
				s.shift += {f32(m[2]), f32(m[5])}
			} else {
				s^ = {clip = {} if f.is_away else FAR, painted = {} if f.is_away else FAR, space = u16(i), effect = u16(i), filter = s.filter, view = FAR}
			}
		case .Filtered:
			s.effect, s.filter = u16(i), u16(i)
			if css.rare_of(&p.c, &p.styles[f.style]).filter.count > 0 {
				s.painted = FAR
			}
		}
	}
}

@(private)
sticky_shift :: proc "contextless" (p: ^Page, f: ^layout.Frame, s: ^Seen) -> (by: [2]f32) {
	style := &p.styles[f.style]
	at, all := [2]f32{f.x, f.y} + s.shift, [2]f32{f.w, f.h}
	from := [2]f32{f.limit.x, f.limit.y} + s.shift
	to := from + {f.limit.w, f.limit.h}
	view, size := [2]f32{s.view.x, s.view.y}, [2]f32{s.view.w, s.view.h}
	if s.space != 0 && s.view == FAR {
		return
	}
	near := [2]css.Len{style.length[.Left], style.length[.Top]}
	far := [2]css.Len{style.length[.Right], style.length[.Bottom]}
	for i in 0 ..< 2 {
		if v := far[i]; v.kind == .Length {
			most := view[i] + size[i] - v.px - f32(v.part) * size[i] / 10000 - all[i]
			by[i] = max(min(most - at[i], 0), min(from[i] - at[i], 0))
		}
		if v := near[i]; v.kind == .Length {
			least := view[i] + v.px + f32(v.part) * size[i] / 10000
			if least > at[i] + by[i] {
				by[i] = min(least - at[i], max(to[i] - all[i] - at[i], 0))
			}
		}
	}
	return
}

// How far all that is scrolled around something moves it on the page
@(private)
scrolled_by :: proc "contextless" (p: ^Page, frame: u16) -> (by: [2]f32) {
	for at := frame; at != 0; at = p.frames[at].outer {
		#partial switch f := &p.frames[at]; f.kind {
		case .Cut, .Scroll:
			if one := scroll_of(p, f.node, false); one != nil {
				by -= one.at
			}
		case .Fixed: return by + {p.view.x, p.view.y}
		}
	}
	return
}

@(private)
scroll_of :: proc "contextless" (p: ^Page, node: Id, make: bool) -> ^Scroll {
	if node == 0 {
		return nil
	}
	whose := html.ref_of(&p.d, node)
	free: ^Scroll
	for &one in p.scrolls {
		if one.node == whose {
			return &one
		}
		if free == nil && (one.at == {} || html.find(&p.d, one.node) == 0) {
			free = &one
		}
	}
	if make && free != nil {
		free^ = {node = whose}
		return free
	}
	return nil
}

// The transform out of the space that a frame makes, into the one around it
@(private)
out_of_space :: proc "contextless" (p: ^Page, space: u16) -> css.Flat {
	f := &p.frames[space]
	by := p.seen[f.outer].shift
	return css.flat_of(css.matrix_join(f.m, css.matrix_shift(by.x, by.y)))
}

/*
The same for painting. All boxes there are at whole pixels, and what is moved has to go around the corner of its box as that is
drawn, so that a square that is turned upside down covers the pixels that it had.
*/
@(private)
painted_space :: proc "contextless" (p: ^Page, space: u16) -> css.Matrix {
	off :: proc "contextless" (f: ^layout.Frame, by: [2]f32) -> [2]f32 {
		return {math.floor(f.x + by.x + 0.5) - f.x - by.x, math.floor(f.y + by.y + 0.5) - f.y - by.y}
	}
	f := &p.frames[space]
	by := p.seen[f.outer].shift
	if css.flat_is_shift(css.flat_of(f.m)) { // then a box is put at whole pixels where it ends up
		return css.matrix_join(f.m, css.matrix_shift(by.x, by.y))
	}
	own := off(f, by)
	around := off(&p.frames[f.scene], by) if f.scene != 0 else own
	return css.matrix_join(css.matrix_join(css.matrix_shift(-own.x, -own.y), f.m), css.matrix_shift(by.x + around.x, by.y + around.y))
}

// Where a point of the page is in the coordinates of what has that frame. Not ok if that is cut off there. With `backs` it does not
// matter whether the back of something is hidden.
local :: proc "contextless" (p: ^Page, frame: u16, at: [2]f32, backs := false) -> (where_: [2]f32, ok: bool) {
	chain: [16]u16 // spaces in spaces; what is deeper cannot be reached
	count := 0
	for space := p.seen[frame].space; space != 0; space = p.seen[p.frames[space].outer].space {
		if count == len(chain) {
			return
		}
		chain[count] = space
		count += 1
	}
	is_seen :: proc "contextless" (p: ^Page, frame: u16, at: [2]f32) -> bool {
		inside :: #force_inline proc "contextless" (r: layout.Rect, at: [2]f32) -> bool {
			return at.x >= r.x && at.x < r.x + r.w && at.y >= r.y && at.y < r.y + r.h
		}
		space := p.seen[frame].space
		if space == 0 || !p.frames[space].is_away {
			return inside(p.seen[frame].clip, at)
		}
		for f := frame; f != space; f = p.frames[f].outer { // nothing is left of its clip, see look
			if kind := p.frames[f].kind; (kind == .Cut || kind == .Scroll) && !inside(shifted(p.frames[f].cut, p.seen[p.frames[f].outer].shift), at) {
				return false
			}
		}
		return true
	}
	at := at
	for i := count - 1; i >= 0; i -= 1 {
		if !is_seen(p, p.frames[chain[i]].outer, at) {
			return
		}
		if p.frames[chain[i]].is_away && !backs {
			return
		}
		inner := css.flat_point(css.flat_back(out_of_space(p, chain[i])) or_return, {f64(at.x), f64(at.y)}) or_return
		at = {f32(inner.x), f32(inner.y)}
	}
	s := &p.seen[frame]
	return at - s.shift, is_seen(p, frame, at)
}

// Where something in a frame is on the page
place_in :: proc "contextless" (p: ^Page, frame: u16, r: layout.Rect) -> layout.Rect {
	at := shifted(r, p.seen[frame].shift)
	for space := p.seen[frame].space; space != 0; space = p.seen[p.frames[space].outer].space {
		at = layout.rect_moved(out_of_space(p, space), at)
	}
	return at
}

rect_of :: proc "contextless" (p: ^Page, o: ^layout.Out) -> layout.Rect {
	return place_in(p, o.frame, {o.x, o.y, o.w, o.h})
}

// Whether it stays where it is when the page is scrolled
is_fixed :: proc "contextless" (p: ^Page, o: ^layout.Out) -> bool {
	for at := o.frame; at != 0; at = p.frames[at].outer {
		if p.frames[at].kind == .Fixed || p.frames[at].kind == .Sticky {
			return true
		}
	}
	return false
}

// -- Scrolling --

// Whether a box can be moved in a direction by the user. https://www.w3.org/TR/css-overflow-3/#valdef-overflow-hidden
@(private)
scrolls_so :: proc "contextless" (p: ^Page, f: ^layout.Frame, axis: int) -> bool {
	if f.kind != .Scroll {
		return false
	}
	word := p.styles[f.style].word[.Overflow_X if axis == 0 else .Overflow_Y]
	return word != .Hidden && word != .Clip && (f.all_w > f.w + 1 if axis == 0 else f.all_h > f.h + 1)
}

@(private)
scroll_by :: proc "contextless" (p: ^Page, frame: u16, by: [2]f32) -> bool {
	f := &p.frames[frame]
	one := scroll_of(p, f.node, true)
	if one == nil {
		return false
	}
	was := one.at
	one.at = {clamp(one.at.x + by.x, 0, max(f.all_w - f.w, 0)), clamp(one.at.y + by.y, 0, max(f.all_h - f.h, 0))}
	if one.at == was {
		return false
	}
	p.looks += 1
	p.rolled = one.node
	look(p, p.view)
	return true
}

// Scrolls the innermost box at a place of the page that still can, by the wheel. False if it is for the page.
scroll_at :: proc "contextless" (p: ^Page, x, y: f32, by: [2]f32) -> bool {
	out := out_at(p, x, y) or_return
	axis := 0 if by.x != 0 else 1
	for at := p.outs[out].frame; at != 0; at = p.frames[at].outer {
		if scrolls_so(p, &p.frames[at], axis) && scroll_by(p, at, by) {
			return true
		}
	}
	return false
}

// The largest box in sight that can be scrolled down, for the keyboard if the page itself cannot. 0: there is none
scroll_main :: proc "contextless" (p: ^Page) -> (frame: u16) {
	best := p.view.w * p.view.h / 4 // our choice: a smaller one is not what one reads
	for i in 1 ..< max(p.l.frame_count, 1) {
		if scrolls_so(p, &p.frames[i], 1) {
			if r := cut(p.seen[i].clip, p.view); p.seen[i].space == 0 && r.w * r.h > best {
				best, frame = r.w * r.h, u16(i)
			}
		}
	}
	return
}

scroll_frame :: proc "contextless" (p: ^Page, frame: u16, by: [2]f32) -> bool {
	return scroll_by(p, frame, by)
}

// Scrolls all boxes around something so that they show it, and says where it is on the page then.
reveal :: proc "contextless" (p: ^Page, frame: u16, r: layout.Rect) -> layout.Rect {
	for at := frame; at != 0; at = p.frames[at].outer {
		f := &p.frames[at]
		if f.kind != .Scroll || p.seen[at].space != 0 {
			continue
		}
		in_page, view := place_in(p, frame, r), p.seen[at].view
		by: [2]f32
		if in_page.y < view.y || in_page.y + in_page.h > view.y + view.h {
			by.y = in_page.y - view.y - view.h / 3
		}
		if in_page.x < view.x || in_page.x + in_page.w > view.x + view.w {
			by.x = in_page.x - view.x - view.w / 3
		}
		if by != {} {
			scroll_by(p, at, by)
		}
	}
	return place_in(p, frame, r)
}
