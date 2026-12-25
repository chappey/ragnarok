package layout

import "lib:css"

// Flex containers. https://www.w3.org/TR/css-flexbox-1/#layout-algorithm
// Left out: lines in reverse, and align-content other than from the start.

@(private)
flex_lay :: proc "contextless" (l: ^Layout, box: u32, h, height_around: f32) {
	b := &l.boxes[box]
	s := style(l, box)
	is_row := s.word[.Flex_Direction] == .Row || s.word[.Flex_Direction] == .Row_Reverse
	backwards := s.word[.Flex_Direction] == .Row_Reverse || s.word[.Flex_Direction] == .Column_Reverse
	known, is_known := height_from(l, box, .Height, height_around)
	if h >= 0 {
		known, is_known = h, true
	}
	gives := false
	if ratio := ratio_of(l, box); ratio > 0 && !is_known {
		known, is_known = height_by(l, box, ratio, b.w), true
		gives = height_gives(l, box)
	}
	least_known, has_least := height_from(l, box, .Min_Height, height_around)
	room_w := b.w - across(b.pad)
	inside := max(known - upright(b.pad), 0) if is_known else f32(-1)
	bottom: f32
	if is_row {
		bottom = flex_rows(l, box, room_w, inside, backwards)
	} else {
		target := inside
		if !is_known && has_least {
			target = max(least_known - upright(b.pad), 0)
		}
		bottom = flex_column(l, box, room_w, target, is_known, backwards)
	}
	if contains(l, b) == .Both {
		bottom = 0
	}
	b.baseline, b.last_line = -1, -1
	b.h = known if is_known else bottom + upright(b.pad)
	if gives {
		b.h = max(b.h, bottom + upright(b.pad))
	}
	if h < 0 {
		b.h = height_limit(l, box, b.h, height_around)
	}
	for child := b.first; child != 0; child = l.boxes[child].next {
		k := &l.boxes[child]
		if k.out {
			k.x, k.y = b.pad[.Left], b.pad[.Top]
			wait(l, child)
		} else {
			baseline_take(b, k)
		}
	}
	baseline_own(l, b, item_next(l, b.first))
}

@(private)
item_next :: proc "contextless" (l: ^Layout, child: u32) -> u32 {
	at := child
	for at != 0 && (l.boxes[at].out || (l.boxes[at].kind == .Lines && !l.boxes[at].solid)) {
		at = l.boxes[at].next
	}
	return at
}

// The width that an item begins with. https://www.w3.org/TR/css-flexbox-1/#flex-basis-property
@(private)
flex_base :: proc "contextless" (l: ^Layout, box, child: u32, room, inside: f32) -> (base, least: f32) {
	k := &l.boxes[child]
	widths_find(l, child)
	content := k.inner
	most := k.most
	edges_make(l, child, room)
	ks := style(l, child)
	if k.kind == .Lines {
		return most, content
	}
	if v := ks.length[.Flex_Basis]; v.kind == .Length {
		w, _ := width_from(l, child, .Flex_Basis, room)
		base = w
	} else if w, ok := width_from(l, child, .Width, room); ok {
		base = w
	} else if by_height, has := width_ratio(l, child, cross_known(l, box, child, inside), inside, room); has {
		base = by_height
	} else if k.kind == .Picture || k.kind == .Control {
		base, _ = picture_measure(l, child, room, -1)
	} else {
		base = most
	}
	// https://www.w3.org/TR/css-flexbox-1/#min-size-auto
	least = across(k.pad)
	if ks.length[.Min_Width].kind == .Auto && ks.word[.Overflow_X] == .Visible {
		least = content
		if w, ok := width_from(l, child, .Width, room); ok {
			least = min(least, w)
		}
	}
	return
}

// The height that an item is stretched to, if that is known before it is laid out, or -1.
// https://www.w3.org/TR/css-flexbox-1/#definite-sizes
@(private)
cross_known :: proc "contextless" (l: ^Layout, box, item: u32, inside: f32) -> f32 {
	align := align_of(l, box, item)
	if inside < 0 || style(l, box).word[.Flex_Wrap] != .Nowrap || style(l, item).length[.Height].kind != .Auto || align != .Normal && align != .Stretch {
		return -1
	}
	return height_limit(l, item, max(inside - upright(l.boxes[item].margin), 0), inside)
}

@(private)
flex_rows :: proc "contextless" (l: ^Layout, box: u32, room, inside: f32, backwards: bool) -> f32 {
	b := &l.boxes[box]
	s := style(l, box)
	gap, row_gap := length(s.length[.Column_Gap], room), length(s.length[.Row_Gap], max(inside, 0))
	wraps := s.word[.Flex_Wrap] != .Nowrap
	y := f32(0)
	child := item_next(l, b.first)
	for child != 0 {
		// The items of one line. https://www.w3.org/TR/css-flexbox-1/#flex-lines
		first, count := child, 0
		used: f32
		autos := 0
		for child != 0 {
			base, least := flex_base(l, box, child, room, inside)
			k := &l.boxes[child]
			start := max(base, 0 if wraps else least)
			if k.kind != .Lines {
				start = width_limit(l, child, start, room)
			}
			extra := across(k.margin)
			if wraps && count > 0 && used + start + extra + gap > room + 0.01 {
				break
			}
			used += start + extra + (gap if count > 0 else 0)
			k.base, k.floor = base, least
			if ks := style(l, child); k.kind != .Lines {
				autos += 1 if ks.length[.Margin_Left].kind == .Auto else 0
				autos += 1 if ks.length[.Margin_Right].kind == .Auto else 0
			}
			count += 1
			child = item_next(l, l.boxes[child].next)
		}
		flex_resolve(l, first, count, room - gap * f32(count - 1))
		// Their heights, and the place of each. https://www.w3.org/TR/css-flexbox-1/#main-alignment
		tall, up, down: f32
		used = gap * f32(count - 1)
		item := first
		for _ in 0 ..< count {
			k := &l.boxes[item]
			margins := k.margin
			if k.kind == .Lines {
				flex_text(l, item, k.flexed)
			} else {
				lay_alone(l, item, room, k.flexed, height_around = inside)
				k.w = k.flexed
			}
			k.margin = margins
			tall = max(tall, k.h + upright(k.margin))
			used += k.w + across(k.margin)
			if align_of(l, box, item) == .Baseline && k.baseline >= 0 {
				up = max(up, k.margin[.Top] + k.baseline)
				down = max(down, k.margin[.Bottom] + k.h - k.baseline)
			}
			item = item_next(l, k.next)
		}
		tall = max(tall, up + down)
		if !wraps && inside >= 0 {
			tall = max(inside, 0)
		}
		if least, ok := height_from(l, box, .Min_Height, -1); ok && !wraps {
			tall = max(tall, least - upright(b.pad))
		}
		spare := room - used
		x, between := f32(0), f32(0)
		if autos == 0 || spare <= 0 {
			x, between = justify(s.word[.Justify_Content], spare, count, backwards)
			autos = 0
		}
		item = first
		for _ in 0 ..< count {
			k := &l.boxes[item]
			ks := style(l, item)
			if autos > 0 && k.kind != .Lines && ks.length[.Margin_Left].kind == .Auto {
				x += spare / f32(autos)
			}
			k.x = b.pad[.Left] + x + k.margin[.Left]
			if backwards {
				k.x = b.pad[.Left] + room - x - k.margin[.Right] - k.w
			}
			x += k.w + across(k.margin) + gap + between
			if autos > 0 && k.kind != .Lines && ks.length[.Margin_Right].kind == .Auto {
				x += spare / f32(autos)
			}
			// https://www.w3.org/TR/css-flexbox-1/#cross-alignment
			space := tall - k.h - upright(k.margin)
			offset := f32(0)
			#partial switch aligned(align_of(l, box, item), space) {
			case .Center: offset = space / 2
			case .End, .Flex_End, .Self_End: offset = space
			case .Baseline:
				if k.baseline >= 0 {
					offset = up - k.margin[.Top] - k.baseline
				}
			case .Normal, .Stretch:
				if k.kind != .Lines && k.kind != .Picture && k.kind != .Control && ks.length[.Height].kind == .Auto && space > 0 {
					flex_stretch(l, item, room, k.h + space)
				}
			}
			k.y = b.pad[.Top] + y + k.margin[.Top] + offset
			item = item_next(l, k.next)
		}
		y += tall
		if child != 0 {
			y += row_gap
		}
	}
	return y
}

// Makes an item higher. What is in one that is a container itself moves with it, for which it is laid out again. As
// each level doubles that, it ends once the page has been laid out some times over.
@(private)
flex_stretch :: proc "contextless" (l: ^Layout, item: u32, room, h: f32) {
	k := &l.boxes[item]
	if (k.kind == .Flex || k.kind == .Grid) && l.laid < 8 * l.box_count { // our choice
		x, margins := k.x, k.margin
		lay_alone(l, item, room, k.w, h)
		k.x, k.margin = x, margins
	} else {
		k.h = h
	}
}
// Text right in a container
@(private)
flex_text :: proc "contextless" (l: ^Layout, box: u32, w: f32) {
	f := Flow{floats = l.float_count, width = w}
	l.boxes[box].frag_count = 0
	lines_lay(l, box, &f, 0, w + 0.02, -1)
	l.boxes[box].w = w
	l.float_count = f.floats
}

// What a word comes to: with `safe`, nothing goes beyond the start. https://www.w3.org/TR/css-align-3/#overflow-values
@(private)
aligned :: proc "contextless" (word: css.Word, spare: f32) -> css.Word {
	#partial switch word {
	case .Safe_Center: return .Center if spare >= 0 else .Start
	case .Safe_End:    return .End if spare >= 0 else .Start
	}
	return word
}

@(private)
align_of :: proc "contextless" (l: ^Layout, box, item: u32) -> css.Word {
	k := &l.boxes[item]
	if k.kind != .Lines {
		if own := l.c.styles[k.style].word[.Align_Self]; own != .Auto {
			return own
		}
	}
	return style(l, box).word[.Align_Items]
}

// Where the first item begins, and what is added between two. Backwards, it is counted from the right.
// https://www.w3.org/TR/css-align-3/#distribution-values
@(private)
justify :: proc "contextless" (word: css.Word, spare: f32, count: int, backwards: bool) -> (start, between: f32) {
	room := max(spare, 0)
	n := f32(count)
	#partial switch aligned(word, spare) {
	case .Center: return spare / 2, 0
	case .End, .Right: return 0 if backwards else spare, 0
	case .Start, .Left: return spare if backwards else 0, 0
	case .Flex_End: return spare, 0
	case .Space_Between: return 0, room / (n - 1) if count > 1 else 0
	case .Space_Around: return room / n / 2, room / n
	case .Space_Evenly: return room / (n + 1), room / (n + 1)
	}
	return 0, 0
}

// https://www.w3.org/TR/css-flexbox-1/#resolve-flexible-lengths, for `count` items from `first`
@(private)
flex_resolve :: proc "contextless" (l: ^Layout, first: u32, count: int, room: f32) {
	total := f32(0)
	item := first
	for _ in 0 ..< count {
		total += fitted(l, item, l.boxes[item].base, room) + across(l.boxes[item].margin)
		item = item_next(l, l.boxes[item].next)
	}
	growing := total < room
	item = first
	for _ in 0 ..< count {
		k := &l.boxes[item]
		fit := fitted(l, item, k.base, room)
		k.flexed = fit
		k.fixed = factor(l, item, growing) == 0 || (growing && k.base > fit) || (!growing && k.base < fit)
		item = item_next(l, k.next)
	}
	for _ in 0 ..< min(count, 32) + 1 { // our choice: rounds
		free := room
		sum, weight := f32(0), f32(0)
		item = first
		for _ in 0 ..< count {
			k := &l.boxes[item]
			free -= across(k.margin) + (k.flexed if k.fixed else k.base)
			if !k.fixed {
				f := factor(l, item, growing)
				sum += f
				weight += f if growing else f * k.base
			}
			item = item_next(l, k.next)
		}
		if weight == 0 {
			break
		}
		if sum < 1 && growing {
			free *= sum
		}
		if growing != (free > 0) {
			free = 0
		}
		broken := f32(0)
		item = first
		for _ in 0 ..< count {
			if k := &l.boxes[item]; !k.fixed {
				f := factor(l, item, growing)
				k.flexed = k.base + free * (f if growing else f * k.base) / weight
				broken += fitted(l, item, k.flexed, room) - k.flexed
			}
			item = item_next(l, l.boxes[item].next)
		}
		left := false
		item = first
		for _ in 0 ..< count {
			if k := &l.boxes[item]; !k.fixed {
				fit := fitted(l, item, k.flexed, room)
				if abs(broken) < 0.01 || (broken > 0 && fit > k.flexed) || (broken < 0 && fit < k.flexed) {
					k.fixed, k.flexed = true, fit
				} else {
					left = true
				}
			}
			item = item_next(l, l.boxes[item].next)
		}
		if !left {
			break
		}
	}
}
@(private)
factor :: proc "contextless" (l: ^Layout, item: u32, growing: bool) -> f32 {
	if l.boxes[item].kind == .Lines {
		return 0 if growing else 1
	}
	s := style(l, item)
	return s.grow if growing else s.shrink
}

@(private)
fitted :: proc "contextless" (l: ^Layout, item: u32, w, room: f32) -> f32 {
	k := &l.boxes[item]
	if k.kind == .Lines {
		return max(w, k.floor)
	}
	return width_limit(l, item, max(w, k.floor), room)
}

@(private)
flex_column :: proc "contextless" (l: ^Layout, box: u32, room, inside: f32, is_known, backwards: bool) -> f32 {
	b := &l.boxes[box]
	s := style(l, box)
	gap := length(s.length[.Row_Gap], max(inside, 0))
	used, grows: f32
	count := 0
	for child := item_next(l, b.first); child != 0; child = item_next(l, l.boxes[child].next) {
		k := &l.boxes[child]
		ks := style(l, child)
		if k.kind == .Lines {
			flex_text(l, child, room)
			k.x = b.pad[.Left]
		} else {
			edges_make(l, child, room)
			align := align_of(l, box, child)
			autos := ks.length[.Margin_Left].kind == .Auto || ks.length[.Margin_Right].kind == .Auto
			w, ok := width_from(l, child, .Width, room)
			if !ok {
				if (align == .Normal || align == .Stretch) && !autos && k.kind != .Picture && k.kind != .Control {
					w = room - across(k.margin)
				} else {
					w = shrink(l, child, room - across(k.margin))
					edges_make(l, child, room)
				}
			}
			w = width_limit(l, child, w, room)
			basis := f32(-1)
			if v, has := height_of(ks.length[.Flex_Basis], inside if is_known else -1); has && ks.length[.Flex_Basis].kind == .Length && (v > 0 || is_known) && ks.grow == 0 {
				basis = v
			}
			lay_alone(l, child, room, w, basis, inside if is_known else -1)
			spare := room - k.w - across(k.margin)
			left, right := ks.length[.Margin_Left].kind == .Auto, ks.length[.Margin_Right].kind == .Auto
			offset := f32(0)
			if left || right {
				offset = max(spare, 0) / 2 if left && right else max(spare, 0) if left else 0
			} else {
				#partial switch aligned(align, spare) {
				case .Center: offset = spare / 2
				case .End, .Flex_End, .Self_End: offset = spare
				}
			}
			k.x = b.pad[.Left] + k.margin[.Left] + offset
			grows += ks.grow
		}
		used += k.h + upright(k.margin) + (gap if count > 0 else 0)
		count += 1
	}
	spare := inside - used if inside >= 0 else 0
	y, between := f32(0), f32(0)
	if spare > 0 && grows == 0 {
		y, between = justify(s.word[.Justify_Content], spare, count, backwards)
	}
	place :: proc "contextless" (l: ^Layout, b: ^Box, child: u32, y: ^f32, gap, spare, grows, room: f32) {
		k := &l.boxes[child]
		if k.kind != .Lines && grows > 0 && spare > 0 {
			if ks := style(l, child); ks.grow > 0 {
				h := k.h + spare * ks.grow / max(grows, 1)
				flex_stretch(l, child, room, h)
			}
		}
		k.y = b.pad[.Top] + y^ + k.margin[.Top]
		y^ += k.h + upright(k.margin) + gap
	}
	if backwards {
		// From the last to the first
		last := u32(0)
		for {
			at, before := item_next(l, b.first), u32(0)
			for at != 0 && at != last {
				before = at
				at = item_next(l, l.boxes[at].next)
			}
			if before == 0 {
				break
			}
			place(l, b, before, &y, gap + between, spare, grows, room)
			last = before
		}
	} else {
		for child := item_next(l, b.first); child != 0; child = item_next(l, l.boxes[child].next) {
			place(l, b, child, &y, gap + between, spare, grows, room)
		}
	}
	return max(used, y - gap - between if count > 0 else 0)
}
