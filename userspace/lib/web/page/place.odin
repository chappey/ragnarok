#+vet !unused-procedures
package page

import "lib:web/css"
import "lib:web/layout"

// Where things are and how far they are scrolled, for scripts. All in pixels of the window.

// The box around all pieces of an element, on the page. Not ok if it has none. `flat`: where the layout has put it, before
// anything was scrolled or transformed.
place :: proc "contextless" (p: ^Page, id: Id, flat := false) -> (r: layout.Rect, steps: int, ok: bool) {
	parts := layout.parts_of(&p.l, id)
	for one, frame in layout.part_next(&p.l, &parts) {
		at := one if flat else place_in(p, frame, one)
		if !ok {
			r, ok = at, true
			continue
		}
		right, bottom := max(r.x + r.w, at.x + at.w), max(r.y + r.h, at.y + at.h)
		r.x, r.y = min(r.x, at.x), min(r.y, at.y)
		r.w, r.h = right - r.x, bottom - r.y
	}
	return r, parts.steps, ok
}

// The part of the page that boxes around an element leave to be seen of it. What is transformed is taken as not cut off.
clip_of :: proc "contextless" (p: ^Page, id: Id) -> layout.Rect {
	parts := layout.parts_of(&p.l, id)
	_, frame, _ := layout.part_next(&p.l, &parts)
	return p.seen[frame].clip if p.seen[frame].space == 0 else FAR
}

// How far a box is scrolled, and how far it could be. Not ok if it is none that can.
scrolled :: proc "contextless" (p: ^Page, box: u32) -> (at, most: [2]f32, ok: bool) {
	frame := layout.inner_frame(&p.l, box)
	if frame == 0 {
		return
	}
	f := &p.frames[frame]
	if one := scroll_of(p, f.node, false); one != nil {
		at = one.at
	}
	return at, {max(f.all_w - f.w, 0), max(f.all_h - f.h, 0)}, true
}

// Scrolls a box to a place, for a script. False if it is there already, or cannot. https://www.w3.org/TR/css-overflow-3/#valdef-overflow-clip
scroll_box :: proc "contextless" (p: ^Page, box: u32, to: [2]f32) -> bool {
	at, _ := scrolled(p, box) or_return
	s := &p.styles[p.boxes[box].style]
	if s.word[.Overflow_X] == .Clip || s.word[.Overflow_Y] == .Clip { // the other one is visible then
		return false
	}
	return scroll_by(p, layout.inner_frame(&p.l, box), to - at)
}

// How high the text of a <textarea> is, however much of it is seen, or 0
text_high :: proc "contextless" (p: ^Page, box: u32) -> f32 {
	b := &p.boxes[box]
	if b.kind != .Control || p.d.nodes[b.node].tag != .Textarea || p.values == nil {
		return 0
	}
	s := &p.styles[b.style]
	text, _ := p.values(p.user_ptr, b.node)
	rows := 0
	for from := 0; from <= len(text); rows += 1 {
		_, from = row_end(p, s, text, from, int(b.w - b.pad[.Left] - b.pad[.Right]) - 6)
	}
	ascent, descent := metrics(p, s)
	return f32(max(rows, 1)) * (ascent + descent)
}

// The style that an element has now, or nil
style_of :: proc "contextless" (p: ^Page, id: Id) -> ^css.Style {
	return css.style_of(&p.c, id) if id != 0 && p.c.is_made && p.d.nodes[id].user != 0 else nil
}

// Whether what is known of the places is still so. Something was changed if not, and `restyle` finds out what it did.
is_laid :: proc "contextless" (p: ^Page) -> bool {
	return p.c.is_made && !p.places_due && !css.is_marked(&p.c) && p.l.box_count > 1
}
