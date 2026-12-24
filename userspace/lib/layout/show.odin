package layout

import "lib:css"
import "lib:html"

/*
From boxes to the list of what to draw, back to front. https://www.w3.org/TR/CSS22/zindex.html#painting-order

In each stacking context: its own box, what has a negative z-index, all in the flow, floats, and then the positioned
boxes by their z-index. Floats come after all lines and not before them, which looks the same, as they lie beside them.
*/

@(private)
Shower :: struct {
	owner:  u32, // the style whose background is that of the page
	later:  [1024]Late, // our choice: floats and positioned boxes, of all contexts that are not done yet
	count:  int,
	back:   int, // how many were drawn after the box itself of the last context
}

@(private)
Late :: struct {
	box:   u32,
	order: i32, // twice the z-index, or FLOAT
	frame: u16,
	x, y:  f32, // of the parent
}

@(private)
FLOAT :: -1

@(private)
page_show :: proc "contextless" (l: ^Layout, root, owner: u32) {
	sh := Shower{owner = owner}
	context_show(l, &sh, {box = root})
}

// Shows a box and then those in it that had to wait. Those of a box that is no context wait for the one around it.
@(private)
context_show :: #force_no_inline proc "contextless" (l: ^Layout, sh: ^Shower, one: Late) {
	first := sh.count
	box_show(l, sh, one.box, one.x, one.y, one.frame, true)
	back := sh.back
	for done := first; done < sh.count; done += 1 { // more of them can be found on the way
		best := done
		for i in done + 1 ..< sh.count {
			if sh.later[i].order < sh.later[best].order {
				best = i
			}
		}
		next := sh.later[best]
		copy(sh.later[done + 1:best + 1], sh.later[done:best])
		sh.later[done] = next
		start := l.out_count
		if is_context(l, next.box) {
			waits := sh.count
			context_show(l, sh, next)
			sh.count = waits
		} else {
			box_show(l, sh, next.box, next.x, next.y, next.frame, true)
		}
		if next.order < FLOAT && start > back { // behind all others but the box itself
			turn(l.outs[back:start])
			turn(l.outs[start:l.out_count])
			turn(l.outs[back:l.out_count])
			back += l.out_count - start
		}
	}
	sh.count = first
}

@(private)
turn :: proc "contextless" (outs: []Out) {
	for i, j := 0, len(outs) - 1; i < j; i, j = i + 1, j - 1 {
		outs[i], outs[j] = outs[j], outs[i]
	}
}

// https://www.w3.org/TR/CSS22/zindex.html#stacking-defs
@(private)
is_context :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	s := style(l, box)
	return !s.z_auto && is_layered(l, box) || s.word[.Position] == .Fixed || s.word[.Position] == .Sticky || s.opacity < 1 || css.moves(l.c, s)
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

@(private)
out_add :: proc "contextless" (l: ^Layout, out: Out) {
	if l.out_count == len(l.outs) {
		l.cut = true
		return
	}
	l.outs[l.out_count] = out
	l.out_count += 1
	if out.w > 0 {
		extent_note(l, out.frame, {out.x, out.y, out.w, out.h})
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
			right, bottom := min(r.x + r.w, f.x + f.w), min(r.y + r.h, f.y + f.h)
			r.x, r.y = max(r.x, f.x), max(r.y, f.y)
			r.w, r.h = right - r.x, bottom - r.y
			if r.w <= 0 || r.h < 0 {
				return
			}
		case .Scroll:
			f.all_w = max(f.all_w, r.x + r.w - f.x)
			f.all_h = max(f.all_h, r.y + r.h - f.y)
			return
		case .Fixed: return
		case .Sticky:
		case .Moved: r = rect_moved(f.m, r)
		}
		if at == 0 {
			break
		}
		at = f.outer // always one that was there before
	}
	if r.x + r.w > 0 && r.y + r.h > 0 {
		l.page_width = max(l.page_width, r.x + r.w)
		l.page_height = max(l.page_height, r.y + r.h)
	}
}

// The box around a rectangle that was transformed
rect_moved :: proc "contextless" (m: css.Matrix, r: Rect) -> Rect {
	x0, y0, x1, y1 := f32(1e9), f32(1e9), f32(-1e9), f32(-1e9)
	for corner in ([4][2]f32{{r.x, r.y}, {r.x + r.w, r.y}, {r.x, r.y + r.h}, {r.x + r.w, r.y + r.h}}) {
		x, y := m[0] * corner.x + m[2] * corner.y + m[4], m[1] * corner.x + m[3] * corner.y + m[5]
		x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x), max(y1, y)
	}
	return {x0, y0, x1 - x0, y1 - y0}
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
	place := Late{box = box, frame = frame, x = x, y = y}
	own, ok := box_begin(l, sh, &place, now)
	if now {
		sh.back = l.out_count
	}
	if !ok {
		return
	}
	b := &l.boxes[box]
	b.frame = place.frame
	if b.kind == .Lines {
		for i in 0 ..< b.frag_count {
			if inner := frag_show(l, b.frag_first + i, &place); inner != 0 {
				box_show(l, sh, inner, place.x, place.y, place.frame, false)
			}
		}
		for number := b.item; number != 0; number = l.items[number].next {
			if item := &l.items[number]; item.kind == .Float || item.kind == .Out {
				box_show(l, sh, item.box, place.x, place.y, place.frame, false)
			}
		}
		return
	}
	for child := b.first; child != 0; child = l.boxes[child].next {
		box_show(l, sh, child, place.x, place.y, place.frame, false)
	}
	if place.frame != own && l.frames[place.frame].kind == .Scroll {
		bars_show(l, own, place.frame, b.pad[.Bottom])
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
	if frag.box != 0 {
		return frag.box
	}
	if s := &l.c.styles[frag.style]; s.word[.Visibility] == .Visible && s.opacity >= 0.05 {
		out_add(l, {
			kind = frag.kind, ends = frag.ends, frame = place.frame, style = frag.style, node = frag.node,
			x = place.x + frag.x, y = place.y + frag.y, w = frag.w, h = frag.h, baseline = frag.ascent, text = frag.text,
		})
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
	position := s.word[.Position]
	is_cut := s.word[.Clip_Path] == .Hidden || s.word[.Clip] == .Hidden && (position == .Absolute || position == .Fixed)
	if s.opacity < 0.05 || is_cut {
		return
	}
	is_moved := css.moves(l.c, s)
	if !now && sh.count < len(sh.later) && b.kind != .Cell && b.kind != .Row {
		is_late := position != .Static || is_moved || s.opacity < 1 || !s.z_auto && is_layered(l, place.box)
		if is_late || b.floats {
			if position == .Absolute || position == .Fixed { // nothing cuts it off between it and that box
				holder := holder_of(l, place.box)
				place.frame = l.boxes[holder].frame if holder != 0 else 0
			}
			place.order = FLOAT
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
	place.y += b.y
	if position == .Relative { // https://www.w3.org/TR/css-position-3/#relpos-insets
		around := l.boxes[b.parent].w if b.parent != 0 else l.width
		left, right, top, bottom := s.length[.Left], s.length[.Right], s.length[.Top], s.length[.Bottom]
		place.x += length(left, around) if !is_auto(left) else -length(right, around)
		place.y += length(top, 0) if !is_auto(top) else -length(bottom, 0)
	}
	x, y := place.x, place.y
	frame := Frame{outer = place.frame, node = b.node, style = b.style, rect = {x, y, b.w, b.h}}
	if position == .Fixed && place.frame == 0 { // else it is in one that is transformed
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
	if is_moved {
		m := css.moved(l.c, s, b.w, b.h)
		if m != css.MATRIX_ONE {
			frame.kind = .Moved
			frame.m = css.matrix_join(css.matrix_join({1, 0, 0, 1, -x, -y}, m), {1, 0, 0, 1, x, y})
			place.frame = frame_add(l, frame)
			frame.outer = place.frame
		}
	}
	own = place.frame
	if s.word[.Visibility] == .Visible {
		out := Out{kind = .Back, ends = {.Left, .Right}, frame = own, style = b.style, node = b.node, x = x, y = y + b.above, w = b.w, h = b.h - b.above}
		if b.has_legend {
			k := &l.boxes[b.first]
			out.gap_x, out.gap_w = x + k.x, k.w
		}
		if (is_seen(s) || s.shadowed) && b.style != sh.owner || (b.style == sh.owner && border_seen(s)) {
			out_add(l, out)
		} else if b.node == l.d.html || b.node == l.d.body {
			l.page_height = max(l.page_height, min(out.y + out.h, 1e6))
		}
		if b.kind == .Picture || b.kind == .Control {
			out.kind = .Picture if b.kind == .Picture else .Control
			out.x += b.pad[.Left]
			out.y += b.pad[.Top]
			out.w -= across(b.pad)
			out.h -= upright(b.pad)
			out_add(l, out)
			return own, false
		}
		if s.word[.Display] == .List_Item && b.node != 0 && s.word[.List_Style_Type] != .None {
			marker_show(l, place.box, x, y, own)
		}
	}
	// https://www.w3.org/TR/css-overflow-3/#overflow-control. That of the page itself is the one of the window.
	across_, down := s.word[.Overflow_X], s.word[.Overflow_Y]
	if across_ == .Visible && down == .Visible || b.node == l.d.html || b.node == l.d.body {
		return own, true
	}
	wide := s.length[.Border_Left_Width].px
	high := s.length[.Border_Top_Width].px
	frame.kind = .Scroll if across_ == .Auto || across_ == .Scroll || down == .Auto || down == .Scroll else .Cut
	frame.rect = {x + wide, y + high, max(b.w - wide - s.length[.Border_Right_Width].px, 0), max(b.h - high - s.length[.Border_Bottom_Width].px, 0)}
	place.frame = frame_add(l, frame)
	return own, true
}
@(private)
border_seen :: proc "contextless" (s: ^css.Style) -> bool {
	return s.length[.Border_Top_Width].px + s.length[.Border_Right_Width].px + s.length[.Border_Bottom_Width].px + s.length[.Border_Left_Width].px > 0
}

// The number or dot of a list item. https://www.w3.org/TR/css-lists-3/#markers
@(private)
marker_show :: proc "contextless" (l: ^Layout, box: u32, x, y: f32, frame: u16) {
	b := &l.boxes[box]
	s := style(l, box)
	ascent, descent := l.metrics(l.user_ptr, s)
	baseline := b.baseline if b.baseline >= 0 else ascent
	type := s.word[.List_Style_Type]
	out := Out{kind = .Marker, frame = frame, style = b.style, node = b.node, y = y + baseline - ascent, h = ascent + descent, baseline = ascent}
	if type != .Disc && type != .Circle && type != .Square {
		number := item_number(l.d, b.node)
		start := l.text_used
		count := marker_write(type, number, l.texts[start:])
		l.text_used += count
		out.text = string(l.texts[start:][:count])
		out.w = l.measure(l.user_ptr, s, out.text)
		out.x = x - out.w
	} else {
		out.w = s.size * 0.4
		out.x = x - s.size * 0.9
	}
	if s.word[.List_Style_Position] == .Inside {
		out.x = x + b.pad[.Left] - out.w - 4 // the text does not make room for it
	}
	out_add(l, out)
}

// https://html.spec.whatwg.org/multipage/grouping-content.html#ordinal-value
@(private)
item_number :: proc "contextless" (d: ^html.Document, id: Id) -> int {
	number := 1
	back := 0
	for at := id; at != 0; at = d.nodes[at].before {
		if d.nodes[at].tag != .Li || d.nodes[at].kind != .Element {
			continue
		}
		if value, ok := html.attr(d, at, "value"); ok {
			return html_number(value, 1) + back
		}
		back += 1
	}
	if value, ok := html.attr(d, d.nodes[id].parent, "start"); ok {
		number = html_number(value, 1)
	}
	return number + back - 1
}

// https://www.w3.org/TR/css-counter-styles-3/#predefined-counters
@(private)
marker_write :: proc "contextless" (type: css.Word, number: int, into: []u8) -> (count: int) {
	text: [40]u8
	at := len(text)
	push := proc "contextless" (text: []u8, at: ^int, c: u8) {
		if at^ > 0 {
			at^ -= 1
			text[at^] = c
		}
	}
	push(text[:], &at, ' ')
	push(text[:], &at, '.')
	n := max(number, 0)
	#partial switch type {
	case .Lower_Alpha, .Upper_Alpha, .Lower_Latin, .Upper_Latin:
		first := u8('a') if type == .Lower_Alpha || type == .Lower_Latin else 'A'
		for n > 0 {
			n -= 1
			push(text[:], &at, first + u8(n % 26))
			n /= 26
		}
	case .Lower_Roman, .Upper_Roman:
		@(static, rodata) values := [13]int{1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1}
		@(static, rodata) names := [13]string{"m", "cm", "d", "cd", "c", "xc", "l", "xl", "x", "ix", "v", "iv", "i"}
		letters: [32]u8
		used := 0
		n = min(n, 3999)
		for value, i in values {
			for n >= value {
				for c in transmute([]u8)names[i] {
					if used < len(letters) {
						letters[used] = c if type == .Lower_Roman else c - 32
						used += 1
					}
				}
				n -= value
			}
		}
		for i := used - 1; i >= 0; i -= 1 {
			push(text[:], &at, letters[i])
		}
	case:
		start := at
		for {
			push(text[:], &at, '0' + u8(n % 10))
			n /= 10
			if n == 0 {
				break
			}
		}
		if type == .Decimal_Leading_Zero && start - at < 2 {
			push(text[:], &at, '0')
		}
	}
	return copy(into, text[at:])
}
