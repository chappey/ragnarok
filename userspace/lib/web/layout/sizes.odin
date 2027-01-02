package layout

import "lib:web/css"

/*
Sizes that go by what is in a box or by the room that it is in, and what is known of a height before the box is laid out.
https://www.w3.org/TR/css-sizing-3/#sizing-values https://drafts.csswg.org/css-sizing-4/#stretch-fit-sizing
*/

// The room of one box, if that is not simply the inside of the box around it: beside floats, or between insets.
// Its margins are in there.
@(private)
Room :: struct {
	box:  u32,
	w, h: f32, // or -1
}

// What a length comes to that does not have to be of the kind .Length
@(private)
share_of :: #force_inline proc "contextless" (v: css.Len, of: f32) -> f32 {
	return v.px + f32(v.part) * of / 10000
}

// Whether a size is a word or a function that goes by what is in the box
@(private)
is_of_content :: #force_inline proc "contextless" (kind: css.Len_Kind) -> bool {
	#partial switch kind {
	case .Min_Content, .Max_Content, .Fit_Content, .Fit_To: return true
	}
	return false
}

// What a size becomes if it is in a calc-size(). It is that of the border box, of which `pad` is not what is inside.
// `around` is what a percentage is of, or -1. https://drafts.csswg.org/css-values-5/#resolving-calc-size
@(private)
calced :: proc "contextless" (l: ^Layout, box: u32, v: css.Len, size, around, pad: f32) -> f32 {
	if v.calc != .Text {
		return size
	}
	s := style(l, box)
	if s.word[.Box_Sizing] == .Border_Box {
		return max(css.calc_size(l.c, s, v, size, around), pad)
	}
	return css.calc_size(l.c, s, v, max(size - pad, 0), around) + pad
}

// The height of a box that has the one of what is in it, unless it is in a calc-size()
@(private)
height_own :: proc "contextless" (l: ^Layout, box: u32, h, around: f32) -> f32 {
	return calced(l, box, style(l, box).length[.Height], h, around, upright(l.boxes[box].pad))
}

// The same for a width that nobody asked for
@(private)
width_own :: proc "contextless" (l: ^Layout, box: u32, w, around: f32) -> f32 {
	v := style(l, box).length[.Width]
	return calced(l, box, v, w, around, across(l.boxes[box].pad)) if v.kind == .Auto else w
}

// How narrow and how wide a box is by what is in it, with the padding that it has right now
@(private)
content_widths :: proc "contextless" (l: ^Layout, box: u32) -> (least, most: f32) {
	widths_find(l, box)
	b := &l.boxes[box]
	more := across(b.pad) - b.pad_zero
	return b.inner + more, b.widest + more
}

// A width that goes by what is in the box. `around` is -1 if that is not known.
@(private)
content_width :: proc "contextless" (l: ^Layout, box: u32, p: css.Lengths, around: f32) -> (w: f32, ok: bool) {
	b, s := &l.boxes[box], style(l, box)
	v := s.length[p]
	least, most := content_widths(l, box)
	#partial switch v.kind {
	case .Min_Content: w = least
	case .Max_Content: w = most
	case .Fit_Content:
		room := l.room.w if l.room.box == box && l.room.w >= 0 else around
		if room < 0 {
			return
		}
		w = clamp(room - across(b.margin), least, most)
	case .Fit_To:
		if v.part != 0 && around < 0 { // https://www.w3.org/TR/css-sizing-3/#cyclic-percentage-contribution
			return least, p == .Min_Width
		}
		w = clamp(max(share_of(v, around) - across(b.margin), across(b.pad)), least, most) // it is the room for the margin box
	}
	// https://www.w3.org/TR/css-sizing-4/#aspect-ratio-minimum
	if p == .Width && b.inside >= 0 && s.length[.Min_Width].kind == .Auto && !scrolls(s.word[.Overflow_X]) && ratio_of(l, box) > 0 {
		w = max(w, b.packed + across(b.pad) - b.pad_zero)
	}
	return calced(l, box, v, w, around, across(b.pad)), true
}

// The least and the greatest width that a property asks for, whatever is around the box. For widths_find.
@(private)
width_said :: proc "contextless" (l: ^Layout, box: u32, p: css.Lengths) -> (least, most: f32, ok: bool) {
	b := &l.boxes[box]
	v := style(l, box).length[p]
	#partial switch v.kind {
	case .Min_Content: least, most, ok = b.inner, b.inner, true
	case .Max_Content: least, most, ok = b.widest, b.widest, true
	case .Fit_Content: least, most, ok = b.inner, b.widest, true
	case .Auto:
		least, most, ok = b.inner, b.widest, v.calc == .Text
		if p == .Min_Width {
			least, most = across(b.pad), across(b.pad)
		}
	case .Length, .Stretch_To, .Fit_To:
		if v.part != 0 {
			if v.kind != .Fit_To {
				return
			}
			return b.widest if p == .Max_Width else b.inner, b.inner if p == .Min_Width else b.widest, true
		}
		w, _ := width_from(l, box, p, 0)
		return w, w, true
	}
	if ok {
		least, most = calced(l, box, v, least, 0, across(b.pad)), calced(l, box, v, most, 0, across(b.pad))
	}
	return
}

// The margins that are in the room which a box fills upright. Those that could go through the box around it are not.
// https://drafts.csswg.org/css-sizing-4/#stretch-fit-sizing
@(private)
stretch_margins :: proc "contextless" (l: ^Layout, box: u32) -> f32 {
	b := &l.boxes[box]
	above := &l.boxes[b.parent]
	if b.out || b.floats || b.line_wide || b.parent == 0 || above.kind != .Block || above.node != 0 && above.node == l.d.html || is_own_flow(l, b.parent) {
		return upright(b.margin)
	}
	return (b.margin[.Top] if above.pad[.Top] > 0 else 0) + (b.margin[.Bottom] if above.pad[.Bottom] > 0 else 0)
}

// How high the inside of the box is that the percentages of this one are of, or -1 if that is not known
@(private)
inside_around :: proc "contextless" (l: ^Layout, box: u32) -> f32 {
	b := &l.boxes[box]
	if b.out { // its place in the tree says nothing: see placing_try
		return -1
	}
	above := b.parent
	if l.boxes[above].kind == .Lines {
		above = l.boxes[above].parent
	}
	if l.boxes[above].aside && !b.aside { // its lines run down, and are as long as it is high
		return across_inside(&l.boxes[above])
	}
	return l.boxes[above].inside if above != 0 else l.height
}

// The height of a box if that can be said before it is laid out
@(private)
height_known :: proc "contextless" (l: ^Layout, box: u32) -> (h: f32, ok: bool) {
	if l.boxes[box].tall >= 0 && !l.boxes[box].aside {
		return l.boxes[box].tall, true
	}
	#partial switch l.boxes[box].kind {
	case .Block, .Flex:
	case .Grid: // what is in it goes by its rows, but it has a ratio itself
		if ratio_of(l, box) == 0 {
			return
		}
	case: return
	}
	vague := l.vague
	defer l.vague = vague
	around := inside_around(l, box)
	h = height_from(l, box, .Height, around) or_return
	return height_limit(l, box, h, around), true
}

// What the widths of a box depend on: how high it is inside, or what is around it if it has no inside
@(private)
inside_find :: proc "contextless" (l: ^Layout, box: u32) -> f32 {
	b := &l.boxes[box]
	if b.kind == .Lines || b.kind == .Picture || b.kind == .Control || is_crossing(b) {
		return inside_around(l, box)
	}
	if h, ok := height_known(l, box); ok {
		return max(h - upright(b.pad), 0)
	}
	return -1
}

// Limits a width that nobody asked for to what the limits of the height come to by the ratio.
// https://www.w3.org/TR/css-sizing-4/#aspect-ratio-size-transfers
@(private)
ratio_limit :: proc "contextless" (l: ^Layout, box: u32, w, height_around: f32) -> f32 {
	ratio := ratio_of(l, box)
	if ratio == 0 || l.boxes[box].tall >= 0 {
		return w
	}
	#partial switch v := style(l, box).length[.Width]; v.kind {
	case .Length, .Stretch, .Stretch_To: return w
	}
	vague := l.vague
	defer l.vague = vague
	if _, ok := height_from(l, box, .Height, height_around); ok {
		return w
	}
	w := w
	if most, ok := height_from(l, box, .Max_Height, height_around); ok {
		w = min(w, width_by(l, box, ratio, most))
	}
	if least, ok := height_from(l, box, .Min_Height, height_around); ok && least > upright(l.boxes[box].pad) {
		w = max(w, width_by(l, box, ratio, least))
	}
	return w
}
