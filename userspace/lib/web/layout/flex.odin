package layout

import "lib:web/css"

// Flex containers. https://www.w3.org/TR/css-flexbox-1/#layout-algorithm
// The main axis is the one in which the items stand behind each other, the cross axis the other one.

@(private)
Flex :: struct {
	box:       u32,
	is_row:    bool,
	wraps:     bool,
	backwards: bool, // the first item is at the end of the main axis
	upside:    bool, // the first line is at the end of the cross axis
	known:     bool, // the height is
	main, cross: f32, // the room for the items, or -1 as long as it follows from them
	room:      f32, // the width inside
	inside:    f32, // the height, if it is known before the items are, or -1
	gap:       f32, // between items
}

// In Layout.columns
@(private)
Flex_Line :: struct {
	first:    u32,
	count:    u32,
	size:     f32, // across
	natural:  f32, // the same, whatever height the container has
	up, down: f32, // above and below the baseline that some of its items share
}

@(private)
flex_lay :: proc "contextless" (l: ^Layout, box: u32, h, height_around: f32) {
	b := &l.boxes[box]
	s := style(l, box)
	direction := s.word[.Flex_Direction]
	known, is_known := height_from(l, box, .Height, height_around)
	if h >= 0 {
		known, is_known = h, true
	}
	gives := false
	if ratio := ratio_of(l, box); ratio > 0 && !is_known {
		known, is_known = height_by(l, box, ratio, b.w), true
		gives = height_gives(l, box)
	}
	if is_known && h < 0 {
		known = height_limit(l, box, known, height_around)
	}
	pad := upright(b.pad)
	f := Flex {
		box = box, is_row = direction == .Row || direction == .Row_Reverse, wraps = s.word[.Flex_Wrap] != .Nowrap,
		backwards = direction == .Row_Reverse || direction == .Column_Reverse, upside = s.word[.Flex_Wrap] == .Wrap_Reverse,
		known = is_known, room = b.w - across(b.pad), inside = max(known - pad, 0) if is_known else -1,
	}
	f.main, f.cross = f.room, f.inside
	between_x, between_y := length(s.length[.Column_Gap], f.room), length(s.length[.Row_Gap], max(f.inside, 0))
	gap_cross := between_y
	f.gap = between_x
	if !f.is_row {
		f.main, f.cross, f.gap, gap_cross = f.inside, f.room, between_y, between_x
	}
	is_empty := contains(l, b) == .Both

	// How long each item is to begin with: https://www.w3.org/TR/css-flexbox-1/#algo-main-item
	sum := f32(0)
	for item := item_next(l, b.first); item != 0; item = item_next(l, l.boxes[item].next) {
		if f.is_row {
			flex_begin(l, &f, item)
		} else {
			flex_begin_column(l, &f, item)
		}
		sum += (f.gap if sum > 0 else 0) + fitted(l, &f, item, l.boxes[item].base) + main_margins(&f, &l.boxes[item])
	}
	natural := 0 if is_empty else sum // of the height

	// https://www.w3.org/TR/css-flexbox-1/#algo-line-break
	kept := l.column_count
	defer l.column_count = kept
	is_open := f.main < 0 // it follows from the items
	if is_open || gives && !f.is_row { // https://www.w3.org/TR/css-flexbox-1/#algo-main-container
		f.main = max(height_limit(l, box, natural + pad, height_around) - pad, f.main)
	}
	lines, longest := flex_lines(l, &f)
	if is_open && f.wraps {
		natural = 0 if is_empty else longest
		f.main = max(height_limit(l, box, natural + pad, height_around) - pad, 0)
	}
	natural_cross, total := f32(0), f32(0)
	for &line, i in lines {
		flex_resolve(l, &f, line.first, int(line.count), f.main - f.gap * f32(max(line.count, 1) - 1))
		item := line.first
		for _ in 0 ..< line.count {
			flex_measure(l, &f, &line, item)
			item = item_next(l, l.boxes[item].next)
		}
		line.size = max(line.size, line.up + line.down)
		natural_cross += max(line.natural, line.up + line.down) + (gap_cross if i > 0 else 0)
		if !f.wraps { // https://www.w3.org/TR/css-flexbox-1/#algo-cross-line
			line.size = f.cross if f.cross >= 0 else max(height_limit(l, box, (0 if is_empty else line.size) + pad, height_around) - pad, 0)
		}
		total += line.size + (gap_cross if i > 0 else 0)
	}
	if f.is_row {
		natural = 0 if is_empty else natural_cross
	}
	if f.cross < 0 {
		f.cross = max(height_limit(l, box, (0 if is_empty else total) + pad, height_around) - pad, 0)
	}
	if gives && f.is_row {
		f.cross = max(f.cross, natural)
	}

	// https://www.w3.org/TR/css-flexbox-1/#align-content-property
	at, between := f32(0), f32(0)
	if spare := f.cross - total; f.wraps && len(lines) > 0 {
		word := s.word[.Align_Content]
		if word == .Normal || word == .Stretch {
			for &line in lines {
				line.size += max(spare, 0) / f32(len(lines))
			}
		} else {
			at, between = justify(word, spare, len(lines), f.upside)
		}
	}
	for &line in lines {
		flex_place(l, &f, &line, f.cross - at - line.size if f.upside else at)
		at += line.size + gap_cross + between
	}

	b.h = known if is_known else (f.cross if f.is_row else f.main) + pad
	if gives {
		b.h = max(b.h, natural + pad)
	}
	if h < 0 {
		b.h = height_limit(l, box, b.h, height_around)
	}
	l.content_h = natural + pad
	flex_baseline(l, &f, lines)
	for child := b.first; child != 0; child = l.boxes[child].next {
		if k := &l.boxes[child]; k.out {
			k.x, k.y = b.pad[.Left], b.pad[.Top]
			wait(l, child)
		}
	}
}

// https://www.w3.org/TR/css-flexbox-1/#flex-baselines
@(private)
flex_baseline :: proc "contextless" (l: ^Layout, f: ^Flex, lines: []Flex_Line) {
	b := &l.boxes[f.box]
	b.baseline, b.last_line = -1, -1
	if len(lines) == 0 {
		return
	}
	first := lines[0].first
	item := first
	for _ in 0 ..< lines[0].count {
		if f.is_row && align_of(l, f.box, item) == .Baseline {
			first = item
			break
		}
		item = item_next(l, l.boxes[item].next)
	}
	if k := &l.boxes[first]; k.baseline >= 0 {
		b.baseline = k.y + k.baseline
	}
	for item = lines[0].first; item != 0; item = item_next(l, l.boxes[item].next) {
		if k := &l.boxes[item]; k.baseline >= 0 {
			b.last_line = k.y + k.last_line
		}
	}
	baseline_own(l, b, first)
}
@(private)
item_next :: proc "contextless" (l: ^Layout, child: u32) -> u32 {
	at := child
	for at != 0 && (l.boxes[at].out || (l.boxes[at].kind == .Lines && !l.boxes[at].solid)) {
		at = l.boxes[at].next
	}
	return at
}

@(private)
main_margins :: #force_inline proc "contextless" (f: ^Flex, k: ^Box) -> f32 {
	return across(k.margin) if f.is_row else upright(k.margin)
}

@(private)
cross_margins :: #force_inline proc "contextless" (f: ^Flex, k: ^Box) -> f32 {
	return upright(k.margin) if f.is_row else across(k.margin)
}

// Whether its margins on either side of an axis take what room is left. https://www.w3.org/TR/css-flexbox-1/#auto-margins
@(private)
auto_margins :: proc "contextless" (l: ^Layout, item: u32, upright: bool) -> (before, after: bool) {
	if l.boxes[item].kind == .Lines {
		return
	}
	s := style(l, item)
	if upright {
		return s.length[.Margin_Top].kind == .Auto, s.length[.Margin_Bottom].kind == .Auto
	}
	return s.length[.Margin_Left].kind == .Auto, s.length[.Margin_Right].kind == .Auto
}

// Whether an item takes all the room across. https://www.w3.org/TR/css-flexbox-1/#algo-stretch
@(private)
stretches :: proc "contextless" (l: ^Layout, f: ^Flex, item: u32) -> bool {
	if align := align_of(l, f.box, item); align != .Normal && align != .Stretch {
		return false
	}
	if l.boxes[item].kind == .Lines {
		return true
	}
	before, after := auto_margins(l, item, f.is_row)
	return !before && !after && style(l, item).length[.Height if f.is_row else .Width].kind == .Auto
}

// How wide a picture is for its height, without borders, or 0 if there is no such rule
@(private)
picture_ratio :: proc "contextless" (l: ^Layout, box: u32) -> f32 {
	if l.boxes[box].kind != .Picture {
		return 0
	}
	rare := css.rare_of(l.c, style(l, box))
	w, h, _, ok := l.picture_size(l.user_ptr, l.boxes[box].node)
	if own := ok && w > 0 && h > 0; own && (rare.ratio == 0 || rare.ratio_auto) {
		return w / h
	}
	return rare.ratio
}

// The width that an item begins with, and the least one: https://www.w3.org/TR/css-flexbox-1/#flex-basis-property
@(private)
flex_begin :: proc "contextless" (l: ^Layout, f: ^Flex, item: u32) {
	k := &l.boxes[item]
	widths_find(l, item)
	content := k.inner
	most := k.most
	edges_make(l, item, f.room)
	if k.kind == .Lines {
		k.base, k.floor = most, content
		return
	}
	s := style(l, item)
	specified, is_specified := width_from(l, item, .Width, f.room)
	by_height, has_ratio := width_ratio(l, item, cross_known(l, f, item), f.inside, f.room)
	if ratio := picture_ratio(l, item); ratio > 0 {
		if h := cross_known(l, f, item); h >= 0 {
			by_height, has_ratio = max(h - upright(k.pad), 0) * ratio + across(k.pad), true
		}
	}
	if v := s.length[.Flex_Basis]; v.kind == .Length {
		k.base, _ = width_from(l, item, .Flex_Basis, f.room)
	} else if is_specified && v.kind == .Auto {
		k.base = specified
	} else if has_ratio {
		k.base = by_height
	} else if k.kind == .Picture || k.kind == .Control {
		k.base, _ = picture_measure(l, item, f.room, f.inside, true)
	} else {
		k.base = most
	}
	if k.kind == .Picture {
		content = by_height
		if !has_ratio {
			content, _ = picture_measure(l, item, f.room, f.inside, true)
		}
	}
	// https://www.w3.org/TR/css-flexbox-1/#min-size-auto
	k.floor = across(k.pad)
	if s.length[.Min_Width].kind == .Auto && !scrolls(s.word[.Overflow_X]) {
		k.floor = content
		if is_specified && k.kind != .Table {
			k.floor = min(k.floor, specified)
		}
	}
}

// What an item adds to the least and the greatest width of a row. One that does not grow or shrink has its flex-basis.
// https://www.w3.org/TR/css-flexbox-1/#intrinsic-item-contributions
@(private)
flex_widths :: proc "contextless" (l: ^Layout, item: u32) -> (least, most: f32) {
	k := &l.boxes[item]
	least, most = k.least, k.most
	if k.kind == .Lines {
		return
	}
	s := style(l, item)
	v := s.length[.Flex_Basis]
	if v.kind != .Length || v.part != 0 {
		return
	}
	base, _ := width_from(l, item, .Flex_Basis, 0)
	if s.grow == 0 {
		least, most = min(least, base), min(most, base)
	}
	if s.shrink == 0 {
		least, most = max(least, base), max(most, base)
	}
	if s.length[.Min_Width].kind == .Auto && !scrolls(s.word[.Overflow_X]) {
		least, most = max(least, k.least), max(most, k.least)
	}
	limit := s.length[.Max_Width]
	if limit.kind == .Length && limit.part == 0 {
		w, _ := width_from(l, item, .Max_Width, 0)
		least, most = min(least, w), min(most, w)
	}
	limit = s.length[.Min_Width]
	if limit.kind == .Length && limit.part == 0 {
		w, _ := width_from(l, item, .Min_Width, 0)
		least, most = max(least, w), max(most, w)
	}
	return
}

// The same for the height. What is in the item says how high it is, so it is laid out for that.
@(private)
flex_begin_column :: proc "contextless" (l: ^Layout, f: ^Flex, item: u32) {
	k := &l.boxes[item]
	if k.kind == .Lines {
		w := f.room
		if !stretches(l, f, item) {
			widths_find(l, item)
			w = min(k.most, f.room)
		}
		flex_text(l, item, w)
		k.base, k.floor = k.h, k.h
		return
	}
	s := style(l, item)
	edges_make(l, item, f.room)
	w, sized := width_from(l, item, .Width, f.room)
	if !sized {
		if !f.wraps && stretches(l, f, item) {
			w = f.room - across(k.margin)
		} else if k.kind == .Picture || k.kind == .Control {
			w, _ = picture_measure(l, item, f.room, f.inside)
		} else {
			w = shrink(l, item, f.room - across(k.margin))
			edges_make(l, item, f.room)
		}
	}
	w = width_limit(l, item, w, f.room)
	specified, is_specified := height_from(l, item, .Height, f.inside)
	base, is_known := specified, is_specified
	if v := s.length[.Flex_Basis]; v.kind != .Auto {
		base, is_known = height_from(l, item, .Flex_Basis, f.inside)
	}
	by_width := f32(-1)
	if ratio := ratio_of(l, item); ratio > 0 {
		by_width = height_by(l, item, ratio, w)
	} else if ratio = picture_ratio(l, item); ratio > 0 {
		by_width = max(w - across(k.pad), 0) / ratio + upright(k.pad)
	}

	if !is_known && by_width >= 0 {
		base, is_known = by_width, true
	}
	vague := l.vague
	h := height_limit(l, item, base, f.inside) if is_known else -1
	if k.kind == .Table && s.length[.Flex_Basis].kind == .Auto {
		h = -1 // its own height is without the captions
	}
	lay_alone(l, item, f.room, w, h, f.inside)
	k.vague, k.definite = l.vague != vague, h >= 0
	if k.vague && k.definite && s.length[.Min_Height].kind != .Length && may_repeat(l) { // what is in it has no part of that height
		lay_alone(l, item, f.room, w, -1, -1)
		k.definite = false
	}
	content := l.content_h
	if k.kind == .Picture || k.kind == .Control {
		content = by_width if by_width >= 0 else k.h
	}
	k.base = base if is_known else content
	k.floor = upright(k.pad)
	if k.kind == .Table { // it is never smaller than its cells
		k.base = max(k.base, content) if h >= 0 else k.h
		k.floor = content
		return
	}
	k.w = w
	if least := s.length[.Min_Height].kind; least == .Auto && !scrolls(s.word[.Overflow_Y]) {
		k.floor = min(content, specified) if is_specified else content
	} else if least != .Auto && least != .Length {
		k.floor = content
	}
}

// The height that an item in a row is stretched to, if that is known before it is laid out, or -1.
// https://www.w3.org/TR/css-flexbox-1/#definite-sizes
@(private)
cross_known :: proc "contextless" (l: ^Layout, f: ^Flex, item: u32) -> f32 {
	if f.inside < 0 || f.wraps || l.boxes[item].kind == .Lines || !stretches(l, f, item) {
		return -1
	}
	return height_limit(l, item, max(f.inside - upright(l.boxes[item].margin), 0), f.inside)
}

@(private)
flex_lines :: proc "contextless" (l: ^Layout, f: ^Flex) -> (lines: []Flex_Line, longest: f32) {
	WORDS :: size_of(Flex_Line) / size_of(f32)
	from := l.column_count
	count := 0
	used := f32(0)
	line: ^Flex_Line
	for item := item_next(l, l.boxes[f.box].first); item != 0; item = item_next(l, l.boxes[item].next) {
		size := fitted(l, f, item, l.boxes[item].base) + main_margins(f, &l.boxes[item])
		if line == nil || f.wraps && used + f.gap + size > f.main + 0.01 {
			if l.column_count + WORDS > len(l.columns) {
				l.cut = true
				if line == nil {
					return
				}
			} else {
				line = (^Flex_Line)(&l.columns[l.column_count])
				line^ = {first = item}
				l.column_count += WORDS
				count += 1
				used = -f.gap
			}
		}
		line.count += 1
		used += f.gap + size
		longest = max(longest, used)
	}
	if count > 0 {
		lines = ([^]Flex_Line)(&l.columns[from])[:count]
	}
	return
}

// Lays out an item with its length in the main axis, and notes how much room it takes across.
// https://www.w3.org/TR/css-flexbox-1/#algo-cross-item
@(private)
flex_measure :: proc "contextless" (l: ^Layout, f: ^Flex, line: ^Flex_Line, item: u32) {
	k := &l.boxes[item]
	if !f.is_row {
		if k.kind == .Lines {
			line.size = max(line.size, k.w)
			return
		}
		// What is in the item has parts of its height only if that is known: https://www.w3.org/TR/css-flexbox-1/#definite-sizes
		s := style(l, item)
		basis := s.length[.Flex_Basis]
		if basis.kind == .Auto {
			basis = s.length[.Height]
		}
		is_fixed := f.known || basis.kind == .Length && basis.part == 0
		if !is_fixed && (k.kind == .Block || k.kind == .Picture || k.kind == .Control) {
			k.h = k.flexed
		} else if abs(k.flexed - k.h) > 0.01 || is_fixed && k.vague && !k.definite {
			flex_size(l, f, item, k.w, k.flexed)
		}
		line.size = max(line.size, k.w + across(k.margin))
		return
	}
	natural := f32(0)
	if k.kind == .Lines {
		flex_text(l, item, k.flexed)
		natural = k.h
	} else {
		margins := k.margin
		h := cross_known(l, f, item)
		if ratio := picture_ratio(l, item); ratio > 0 && h < 0 && style(l, item).length[.Height].kind == .Auto {
			h = height_limit(l, item, max(k.flexed - across(k.pad), 0) / ratio + upright(k.pad), f.inside)
		}
		vague := l.vague
		lay_alone(l, item, f.room, k.flexed, h, f.inside)
		k.vague, k.definite = l.vague != vague, h >= 0
		natural = height_limit(l, item, l.content_h, f.inside) if h >= 0 && k.kind != .Picture && k.kind != .Control else k.h
		k.w, k.margin = max(k.flexed, k.w if k.kind == .Table else 0), margins
	}
	line.size = max(line.size, k.h + upright(k.margin))
	line.natural = max(line.natural, natural + upright(k.margin))
	if align_of(l, f.box, item) == .Baseline && k.baseline >= 0 {
		line.up = max(line.up, k.margin[.Top] + k.baseline)
		line.down = max(line.down, k.margin[.Bottom] + k.h - k.baseline)
	}
}

// Gives an item that is laid out another size. Only some see a difference in what is in them.
@(private)
flex_size :: proc "contextless" (l: ^Layout, f: ^Flex, item: u32, w, h: f32) {
	k := &l.boxes[item]
	if (w != k.w || k.vague || k.kind == .Flex || k.kind == .Grid || k.kind == .Table) && may_repeat(l) {
		margins := k.margin
		lay_alone(l, item, f.room, w, h, f.inside)
		k.margin = margins
		k.definite = true
	}
	if k.kind == .Table {
		k.w, k.h = max(k.w, w), max(k.h, h)
	} else {
		k.w, k.h = w, h
	}
}

// Puts the items of a line in their places, with its upper or left side at `at`.
// https://www.w3.org/TR/css-flexbox-1/#main-alignment https://www.w3.org/TR/css-flexbox-1/#cross-alignment
@(private)
flex_place :: proc "contextless" (l: ^Layout, f: ^Flex, line: ^Flex_Line, at: f32) {
	b := &l.boxes[f.box]
	s := style(l, f.box)
	left := f.main - f.gap * f32(line.count - 1)
	autos := 0
	item := line.first
	for _ in 0 ..< line.count {
		k := &l.boxes[item]
		left -= (k.w if f.is_row else k.h) + main_margins(f, k)
		before, after := auto_margins(l, item, !f.is_row)
		autos += int(before) + int(after)
		item = item_next(l, k.next)
	}
	x, between := f32(0), f32(0)
	if autos == 0 || left <= 0 {
		word := s.word[.Justify_Content]
		if !f.is_row && (word == .Left || word == .Right) {
			word = .Start
		}
		x, between = justify(word, left, int(line.count), f.backwards)
	}
	share := max(left, 0) / f32(max(autos, 1))
	item = line.first
	for _ in 0 ..< line.count {
		k := &l.boxes[item]
		before, after := auto_margins(l, item, !f.is_row)
		x += share if before != after && before != f.backwards || before && after else 0
		offset := flex_across(l, f, line, item)
		if f.is_row {
			k.x = b.pad[.Left] + (f.main - x - k.margin[.Right] - k.w if f.backwards else x + k.margin[.Left])
			k.y = b.pad[.Top] + at + offset + k.margin[.Top]
			x += k.w
		} else {
			k.x = b.pad[.Left] + at + offset + k.margin[.Left]
			k.y = b.pad[.Top] + (f.main - x - k.margin[.Bottom] - k.h if f.backwards else x + k.margin[.Top])
			x += k.h
		}
		x += main_margins(f, k) + f.gap + between
		x += share if before != after && after != f.backwards || before && after else 0
		item = item_next(l, k.next)
	}
}

// How far from the upper or left side of its line an item is, after it has got its size there
@(private)
flex_across :: proc "contextless" (l: ^Layout, f: ^Flex, line: ^Flex_Line, item: u32) -> f32 {
	k := &l.boxes[item]
	spare := line.size - (k.h if f.is_row else k.w) - cross_margins(f, k)
	before, after := auto_margins(l, item, f.is_row)
	if before || after {
		return max(spare, 0) / (2 if after else 1) if before else 0
	}
	align := align_of(l, f.box, item)
	if (align == .Normal || align == .Stretch) && k.kind != .Lines && stretches(l, f, item) {
		if f.is_row {
			h := height_limit(l, item, k.h + spare, f.inside)
			if abs(h - k.h) > 0.01 || k.vague && !k.definite {
				flex_size(l, f, item, k.w, h)
			}
			spare = line.size - k.h - upright(k.margin)
		} else if spare > 0 {
			flex_size(l, f, item, width_limit(l, item, k.w + spare, f.room), k.h)
			spare = line.size - k.w - across(k.margin)
		}
	}
	#partial switch aligned(align, spare) {
	case .Center: return spare / 2
	case .End, .Self_End: return spare
	case .Flex_End: return 0 if f.upside else spare
	case .Baseline:
		if f.is_row && k.baseline >= 0 {
			up := line.up if !f.upside else line.size - line.down
			return up - k.margin[.Top] - k.baseline
		}
	case .Start, .Self_Start: return 0
	}
	return spare if f.upside else 0
}

// Makes an item of a grid higher. What is in one that is a container itself moves with it, for which it is laid out
// again. As each level doubles that, there is a limit.
@(private)
flex_stretch :: proc "contextless" (l: ^Layout, item: u32, room, h: f32, vague := false) {
	k := &l.boxes[item]
	if (vague || k.kind == .Flex || k.kind == .Grid) && may_repeat(l) {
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
	case .Safe_Flex_Start: return .Flex_Start if spare >= 0 else .Start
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
flex_resolve :: proc "contextless" (l: ^Layout, f: ^Flex, first: u32, count: int, room: f32) {
	total := f32(0)
	item := first
	for _ in 0 ..< count {
		total += fitted(l, f, item, l.boxes[item].base) + main_margins(f, &l.boxes[item])
		item = item_next(l, l.boxes[item].next)
	}
	growing := total < room
	// What an item gives way by goes by what is in it, without the borders.
	weight_of :: proc "contextless" (l: ^Layout, f: ^Flex, item: u32, growing: bool) -> f32 {
		k := &l.boxes[item]
		by := factor(l, item, growing)
		return by if growing else by * max(k.base - (across(k.pad) if f.is_row else upright(k.pad)), 0)
	}
	item = first
	free_first := room
	for _ in 0 ..< count {
		k := &l.boxes[item]
		fit := fitted(l, f, item, k.base)
		k.flexed = fit
		k.fixed = factor(l, item, growing) == 0 || (growing && k.base > fit) || (!growing && k.base < fit)
		free_first -= main_margins(f, k) + (k.flexed if k.fixed else k.base)
		item = item_next(l, k.next)
	}
	for _ in 0 ..< min(count, 32) + 1 { // our choice: rounds
		free := room
		sum, weight := f32(0), f32(0)
		item = first
		for _ in 0 ..< count {
			k := &l.boxes[item]
			free -= main_margins(f, k) + (k.flexed if k.fixed else k.base)
			if !k.fixed {
				sum += factor(l, item, growing)
				weight += weight_of(l, f, item, growing)
			}
			item = item_next(l, k.next)
		}
		if weight == 0 {
			break
		}
		if sum < 1 && abs(free_first * sum) < abs(free) {
			free = free_first * sum
		}
		if growing != (free > 0) {
			free = 0
		}
		broken := f32(0)
		item = first
		for _ in 0 ..< count {
			if k := &l.boxes[item]; !k.fixed {
				k.flexed = k.base + free * weight_of(l, f, item, growing) / weight
				broken += fitted(l, f, item, k.flexed) - k.flexed
			}
			item = item_next(l, l.boxes[item].next)
		}
		left := false
		item = first
		for _ in 0 ..< count {
			if k := &l.boxes[item]; !k.fixed {
				fit := fitted(l, f, item, k.flexed)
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

// A length in the main axis within the limits of an item
@(private)
fitted :: proc "contextless" (l: ^Layout, f: ^Flex, item: u32, wanted: f32) -> f32 {
	k := &l.boxes[item]
	size := max(wanted, k.floor)
	if k.kind == .Lines {
		return size
	}
	size = width_limit(l, item, size, f.room) if f.is_row else height_limit(l, item, size, f.inside)
	// A least height such as min-content is that of what is in the item, and more than the greatest one.
	// https://www.w3.org/TR/css-sizing-3/#valdef-width-min-content
	least := style(l, item).length[.Min_Height].kind
	is_least := k.kind == .Table || !f.is_row && least != .Auto && least != .Length
	return max(size, k.floor) if is_least else size
}
