package layout

import "lib:css"
import "lib:html"

// From boxes to the list of what to draw, back to front. https://www.w3.org/TR/CSS22/zindex.html#painting-order
// Of the layers there, this keeps two: positioned boxes come after all others, by their z-index.

@(private)
Shower :: struct {
	owner:  u32, // the style whose background is that of the page
	later:  [256]Late, // our choice: positioned boxes
	count:  int,
}

@(private)
Late :: struct {
	box:  u32,
	z:    i16,
	clip: u16,
	x, y: f32, // of the parent
}

@(private)
page_show :: proc "contextless" (l: ^Layout, root, owner: u32) {
	sh := Shower{owner = owner}
	box_show(l, &sh, root, 0, 0, 0, true)
	for done := 0; done < sh.count; done += 1 { // more of them can be found on the way
		best := done
		for i in done + 1 ..< sh.count {
			if sh.later[i].z < sh.later[best].z {
				best = i
			}
		}
		one := sh.later[best]
		copy(sh.later[done + 1:best + 1], sh.later[done:best])
		sh.later[done] = one
		box_show(l, &sh, one.box, one.x, one.y, one.clip, true)
	}
}

@(private)
out_add :: proc "contextless" (l: ^Layout, out: Out) {
	if l.out_count == len(l.outs) {
		l.cut = true
		return
	}
	l.outs[l.out_count] = out
	l.out_count += 1
	clip := l.clips[out.clip]
	right, bottom := min(out.x + out.w, clip.x + clip.w), min(out.y + out.h, clip.y + clip.h)
	if out.w > 0 && right > 0 && bottom > 0 {
		l.page_width = max(l.page_width, right)
		l.page_height = max(l.page_height, bottom)
	}
}

// Shows a box and what is in it. This calls itself for each level of the page, so all that takes room is in others.
@(private)
box_show :: #force_no_inline proc "contextless" (l: ^Layout, sh: ^Shower, box: u32, x, y: f32, clip: u16, now: bool) {
	place := Late{box, 0, clip, x, y}
	if !box_begin(l, sh, &place, now) {
		return
	}
	b := &l.boxes[box]
	if b.kind == .Lines {
		for i in 0 ..< b.frag_count {
			if inner := frag_show(l, b.frag_first + i, &place); inner != 0 {
				box_show(l, sh, inner, place.x, place.y, place.clip, false)
			}
		}
		for number := b.item; number != 0; number = l.items[number].next {
			if item := &l.items[number]; item.kind == .Float || item.kind == .Out {
				box_show(l, sh, item.box, place.x, place.y, place.clip, false)
			}
		}
		return
	}
	for child := b.first; child != 0; child = l.boxes[child].next {
		box_show(l, sh, child, place.x, place.y, place.clip, false)
	}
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
			kind = frag.kind, ends = frag.ends, clip = place.clip, style = frag.style, node = frag.node,
			x = place.x + frag.x, y = place.y + frag.y, w = frag.w, h = frag.h, baseline = frag.ascent, text = frag.text,
		})
	}
	return 0
}

// Shows the box itself. `place` is that of its parent, and becomes its own. False if there is no more to show.
@(private)
box_begin :: #force_no_inline proc "contextless" (l: ^Layout, sh: ^Shower, place: ^Late, now: bool) -> bool {
	b := &l.boxes[place.box]
	s := style(l, place.box)
	if b.kind == .Column {
		return false
	}
	if b.kind == .Lines {
		place.x += b.x
		place.y += b.y
		return true
	}
	if s.opacity < 0.05 && b.node != 0 {
		return false
	}
	if position := s.word[.Position]; !now && position != .Static && position != .Sticky && sh.count < len(sh.later) && b.kind != .Cell && b.kind != .Row {
		sh.later[sh.count] = {place.box, s.z, place.clip, place.x, place.y}
		sh.count += 1
		return false
	}
	place.x += b.x
	place.y += b.y
	if s.word[.Position] == .Relative { // https://www.w3.org/TR/css-position-3/#relpos-insets
		around := l.boxes[b.parent].w if b.parent != 0 else l.width
		left, right, top, bottom := s.length[.Left], s.length[.Right], s.length[.Top], s.length[.Bottom]
		place.x += length(left, around) if !is_auto(left) else -length(right, around)
		place.y += length(top, 0) if !is_auto(top) else -length(bottom, 0)
	}
	x, y := place.x, place.y
	if s.word[.Visibility] == .Visible {
		out := Out{kind = .Back, ends = {.Left, .Right}, clip = place.clip, style = b.style, node = b.node, x = x, y = y + b.above, w = b.w, h = b.h - b.above}
		if b.has_legend {
			k := &l.boxes[b.first]
			out.gap_x, out.gap_w = x + k.x, k.w
		}
		if is_seen(s) && b.style != sh.owner || (b.style == sh.owner && border_seen(s)) {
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
			return false
		}
		if s.word[.Display] == .List_Item && b.node != 0 && s.word[.List_Style_Type] != .None {
			marker_show(l, place.box, x, y, place.clip)
		}
	}
	hides := s.word[.Overflow_X] == .Hidden || s.word[.Overflow_X] == .Clip || s.word[.Overflow_Y] == .Hidden
	if hides && b.node != l.d.html && b.node != l.d.body && l.clip_count < min(len(l.clips), 65535) {
		outer := l.clips[place.clip] // https://www.w3.org/TR/CSS22/visufx.html#overflow
		x0, y0 := max(x, outer.x), max(y, outer.y)
		x1, y1 := min(x + b.w, outer.x + outer.w), min(y + b.h, outer.y + outer.h)
		l.clips[l.clip_count] = {x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
		place.clip = u16(l.clip_count)
		l.clip_count += 1
	}
	return true
}
@(private)
border_seen :: proc "contextless" (s: ^css.Style) -> bool {
	return s.length[.Border_Top_Width].px + s.length[.Border_Right_Width].px + s.length[.Border_Bottom_Width].px + s.length[.Border_Left_Width].px > 0
}

// The number or dot of a list item. https://www.w3.org/TR/css-lists-3/#markers
@(private)
marker_show :: proc "contextless" (l: ^Layout, box: u32, x, y: f32, clip: u16) {
	b := &l.boxes[box]
	s := style(l, box)
	ascent, descent := l.metrics(l.user_ptr, s)
	baseline := b.baseline if b.baseline >= 0 else ascent
	type := s.word[.List_Style_Type]
	out := Out{kind = .Marker, clip = clip, style = b.style, node = b.node, y = y + baseline - ascent, h = ascent + descent, baseline = ascent}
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
