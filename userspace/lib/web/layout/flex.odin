package layout

import "lib:web/css"

// Flex containers. https://www.w3.org/TR/css-flexbox-1/#layout-algorithm
// The main axis is the one in which the items stand behind each other, the cross axis the other one. All is counted from
// the left and the top, and if the container begins at its right or its bottom, the items are turned over at the very end: see turn_over.

@(private)
Flex :: struct {
	box:       u32,
	turned:    bool, // its rows run down: see flex_turns
	back:      bool, // the container begins at its right
	below:     bool, // it begins at its bottom
	is_row:    bool,
	wraps:     bool,
	balances:  bool, // and its lines are to be about as long as each other
	backwards: bool, // the first item is at the end of the main axis
	upside:    bool, // the first line is at the end of the cross axis
	known:     bool, // the height is
	main, cross: f32, // the room for the items, or -1 as long as it follows from them
	room:      f32, // the width inside
	inside:    f32, // the height, if it is known before the items are, or -1
	gap:       f32, // between items
	lines:     int, // the least number of them, if it wraps: flex-line-count
	share:     f32, // the width that there is for an item in a column, without the other lines
}

// What the style says of a container
// https://www.w3.org/TR/css-flexbox-1/#flex-direction-property
@(private)
flex_new :: proc "contextless" (l: ^Layout, box: u32) -> Flex {
	s := style(l, box)
	direction := s.word[.Flex_Direction]
	turned := flex_turns(l, box)
	l.boxes[box].turned = turned
	return {
		box = box, turned = turned, is_row = (direction == .Row || direction == .Row_Reverse) != turned,
		back = begins_behind(s, true) if turned else from_right(s), below = turned && begins_behind(s, false),
		wraps = s.word[.Flex_Wrap] != .Nowrap, balances = balances(s), lines = lines_asked(l, s),
		backwards = direction == .Row_Reverse || direction == .Column_Reverse, upside = is_upside(s), inside = -1,
	}
}

// Whether the rows of a container run down, as its lines would. https://www.w3.org/TR/css-flexbox-1/#flex-direction-property
// Our choice, as text never runs down here: only if none stands in it by itself, and if what is around it runs across. A page that is
// vertical as a whole is laid out as if it was not, with all that it says of blocks and lines.
@(private)
flex_turns :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	if !is_upright(style(l, box)) || is_upright(style(l, l.boxes[box].parent)) {
		return false
	}
	for child := l.boxes[box].first; child != 0; child = l.boxes[child].next {
		if k := &l.boxes[child]; k.kind == .Lines && k.solid {
			return false
		}
	}
	return true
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
LINE_WORDS :: size_of(Flex_Line) / size_of(f32)
@(private = "file")
NO_BASELINE :: f32(-1e9)

@(private)
flex_lay :: proc "contextless" (l: ^Layout, box: u32, h, height_around: f32) {
	some := false
	for child := l.boxes[box].first; child != 0; child = l.boxes[child].next {
		l.boxes[child].collapsed = false
		some |= collapses(l, child)
	}
	flex_once(l, box, h, height_around, some)
	if some && may_repeat(l) {
		flex_once(l, box, h, height_around, false)
	}
}

// Whether an item leaves its line as high as it would be with it, but is not there itself.
// https://www.w3.org/TR/css-flexbox-1/#visibility-collapse
@(private)
collapses :: proc "contextless" (l: ^Layout, item: u32) -> bool {
	k := &l.boxes[item]
	return !k.out && k.kind != .Lines && style(l, item).word[.Visibility] == .Collapse
}

// How much room the collapsed items in a line, or in all of them, need across
@(private)
collapsed_size :: proc "contextless" (l: ^Layout, box: u32, lines: []Flex_Line, number: int) -> (size: f32) {
	item := l.boxes[box].first if number == 0 else lines[number].first
	end := lines[number + 1].first if number + 1 < len(lines) else 0
	for ; item != 0 && item != end; item = l.boxes[item].next {
		if k := &l.boxes[item]; k.collapsed {
			size = max(size, k.flexed)
		}
	}
	return
}

// With `collapse`, it finds out how much room the lines have across, and the items that collapse are gone the next time.
@(private)
flex_once :: proc "contextless" (l: ^Layout, box: u32, h, height_around: f32, collapse: bool) {
	b := &l.boxes[box]
	s := style(l, box)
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
	f := flex_new(l, box)
	f.known, f.room, f.inside = is_known, b.w - across(b.pad), max(known - pad, 0) if is_known else -1
	f.main, f.cross = f.room, f.inside
	b.inside, b.natural = f.inside, -1
	between_x, between_y := length(axis_gap(l, box, 0), f.room), length(axis_gap(l, box, 1), max(f.inside, 0))
	gap_cross := between_y
	f.gap = between_x
	f.share = max(f.room - between_x * f32(f.lines - 1), 0) / f32(f.lines)
	if !f.is_row {
		f.main, f.cross, f.gap, gap_cross = f.inside, f.room, between_y, between_x
	}
	is_empty := contains(l, b) == .Both
	bare, _ := inner_size(l, b, 1) // what counts instead of the height of the items

	// How long each item is to begin with: https://www.w3.org/TR/css-flexbox-1/#algo-main-item
	sum := f32(0)
	first := item_next(l, b.first)
	for item := first; item != 0; item = item_next(l, l.boxes[item].next) {
		if f.is_row {
			flex_begin(l, &f, item)
		} else {
			flex_begin_column(l, &f, item)
		}
		sum += (f.gap if item != first else 0) + fitted(l, &f, item, l.boxes[item].base) + main_margins(&f, &l.boxes[item])
	}
	natural := bare if is_empty else sum // of the height

	// https://www.w3.org/TR/css-flexbox-1/#algo-line-break
	kept := l.column_count
	defer l.column_count = kept
	is_open := f.main < 0 // it follows from the items
	if is_open && f.balances && f.lines > 1 && !is_empty {
		if sizes, ok := flex_sizes(l, &f); ok {
			natural = balance_room(sizes, f.gap, f.lines)
		}
		l.column_count = kept
	}
	if is_open || gives && !f.is_row { // https://www.w3.org/TR/css-flexbox-1/#algo-main-container
		f.main = max(height_limit(l, box, natural + pad, height_around) - pad, f.main)
	}
	lines, longest := flex_lines(l, &f)
	if is_open && f.wraps {
		natural = bare if is_empty else longest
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
		collapsed := collapsed_size(l, box, lines, i)
		line.size, line.natural = max(line.size, line.up + line.down, collapsed), max(line.natural, collapsed)
		natural_cross += max(line.natural, line.up + line.down) + (gap_cross if i > 0 else 0)
		if !f.wraps { // https://www.w3.org/TR/css-flexbox-1/#algo-cross-line
			line.size = f.cross if f.cross >= 0 else max(height_limit(l, box, (bare if is_empty else line.size) + pad, height_around) - pad, 0)
		}
		total += line.size + (gap_cross if i > 0 else 0)
	}
	if len(lines) == 0 {
		natural_cross = collapsed_size(l, box, lines, 0)
		total = natural_cross
	}
	if f.is_row {
		natural = bare if is_empty else natural_cross
	}
	if f.cross < 0 {
		f.cross = max(height_limit(l, box, (bare if is_empty else total) + pad, height_around) - pad, 0)
	}
	if gives && f.is_row {
		f.cross = max(f.cross, natural)
	}

	// https://www.w3.org/TR/css-flexbox-1/#align-content-property
	at, between := f32(0), f32(0)
	if spare := f.cross - total; f.wraps && len(lines) > 0 {
		word := flow_word(l, box, 1, s.word[.Align_Content])
		if word == .Normal || word == .Stretch {
			for &line in lines {
				line.size += max(spare, 0) / f32(len(lines))
			}
		} else {
			at, between = justify(word, spare, len(lines), f.upside)
		}
	}
	b.stands = !f.is_row && len(lines) > 1
	spots := flex_keep(l, &f, len(lines))
	for &line, i in lines {
		item := line.first
		for _ in 0 ..< line.count {
			l.boxes[item].column = u16(min(i, 65535))
			item = item_next(l, l.boxes[item].next)
		}
		side := f.cross - at - line.size if f.upside else at
		flex_place(l, &f, &line, side)
		if len(spots) > 0 {
			mirrored := f.below if f.is_row else f.back
			spots[i] = {b.pad[.Top if f.is_row else .Left] + (f.cross - side - line.size if mirrored else side), line.size}
		}
		at += line.size + gap_cross + between
	}
	for item := item_next(l, b.first); item != 0 && f.back; item = item_next(l, l.boxes[item].next) { // from here on x is from the left
		turn_over(&l.boxes[item], b.pad[.Left], f.room)
	}
	for item := item_next(l, b.first); item != 0 && f.below; item = item_next(l, l.boxes[item].next) { // and y from the top
		turn_under(&l.boxes[item], b.pad[.Top], f.cross if f.is_row else f.main)
	}

	b.h = known if is_known else height_own(l, box, (f.cross if f.is_row else f.main) + pad, height_around)
	if gives {
		b.h = max(b.h, natural + pad)
	}
	b.natural = natural + pad
	if h < 0 {
		b.h = height_limit(l, box, b.h, height_around)
	}
	l.content_h = natural + pad
	l.content_w = (0 if is_empty else total if !f.is_row else f.room) + across(b.pad)
	flex_baseline(l, &f, lines)
	if collapse {
		for &line in lines {
			item := line.first
			for _ in 0 ..< line.count {
				k := &l.boxes[item]
				next := item_next(l, k.next)
				if collapses(l, item) {
					k.collapsed, k.flexed = true, line.size
				}
				item = next
			}
		}
	}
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
	for at != 0 && (l.boxes[at].out || l.boxes[at].collapsed || (l.boxes[at].kind == .Lines && !l.boxes[at].solid)) {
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
auto_margins :: proc "contextless" (l: ^Layout, f: ^Flex, item: u32, upright: bool) -> (before, after: bool) {
	if l.boxes[item].kind == .Lines {
		return
	}
	s := style(l, item)
	before = s.length[.Margin_Top if upright else .Margin_Left].kind == .Auto
	after = s.length[.Margin_Bottom if upright else .Margin_Right].kind == .Auto
	if f.below if upright else f.back {
		return after, before
	}
	return
}

// The margin of an item on the side where the lines of a column begin
@(private = "file")
margin_beside :: proc "contextless" (f: ^Flex, k: ^Box) -> f32 {
	return k.margin[.Right if f.back else .Left]
}

// Whether an item asks with `height: stretch` for the height of its line, as the container has none of its own. Its margins and how it
// is aligned do not matter then. https://drafts.csswg.org/css-sizing-4/#stretch-fit-sizing
@(private)
fills_line :: #force_inline proc "contextless" (l: ^Layout, f: ^Flex, item: u32) -> bool {
	return f.is_row && f.inside < 0 && l.boxes[item].kind != .Lines && style(l, item).length[.Height].kind == .Stretch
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
	before, after := auto_margins(l, f, item, f.is_row)
	v := style(l, item).length[.Height if f.is_row else .Width]
	return !before && !after && v.kind == .Auto && v.calc == .No // our choice: one in a calc-size() is not stretched
}

// How wide a picture is for its height, without borders, or 0 if there is no such rule
@(private)
picture_ratio :: proc "contextless" (l: ^Layout, box: u32) -> f32 {
	if l.boxes[box].kind != .Picture {
		return 0
	}
	rare := css.rare_of(l.c, style(l, box))
	if _, _, by, _ := picture_own(l, box); by > 0 && (rare.ratio == 0 || rare.ratio_auto) {
		return by
	}
	return rare.ratio
}

// The width that an item begins with, and the least one: https://www.w3.org/TR/css-flexbox-1/#flex-basis-property
@(private)
flex_begin :: proc "contextless" (l: ^Layout, f: ^Flex, item: u32) {
	k := &l.boxes[item]
	edges_make(l, item, f.room)
	k.tall = cross_known(l, f, item)
	content, most := content_widths(l, item)
	if k.kind == .Lines {
		k.base, k.floor = k.most, content
		return
	}
	s := style(l, item)
	packed := k.packed + across(k.pad) - k.pad_zero
	if ratio := ratio_of(l, item); ratio > 0 { // https://www.w3.org/TR/css-flexbox-1/#content-size-suggestion
		if tall, ok := height_from(l, item, .Max_Height, f.inside); ok {
			packed = min(packed, width_by(l, item, ratio, tall))
		}
	}
	content = max(content, packed)
	specified, is_specified := width_from(l, item, .Width, f.room)
	by_height, has_ratio := width_ratio(l, item, cross_known(l, f, item), f.inside, f.room)
	if ratio := picture_ratio(l, item); ratio > 0 {
		if h := cross_known(l, f, item); h >= 0 {
			by_height, has_ratio = max(h - upright(k.pad), 0) * ratio + across(k.pad), true
		}
	}
	if v := s.length[.Flex_Basis]; v.kind != .Auto && v.kind != .Max_Content {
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
	if v := s.length[.Flex_Basis]; v.kind == .Auto || v.kind == .Max_Content {
		k.base = width_own(l, item, k.base, f.room) if v.kind == .Auto && !is_specified else k.base
		k.base = calced(l, item, v, k.base, f.room, across(k.pad))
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
		k.floor = calced(l, item, s.length[.Min_Width], k.floor, f.room, across(k.pad))
	}
}

// What an item adds to the least and the greatest width of a row. One that does not grow or shrink has its flex-basis.
// https://www.w3.org/TR/css-flexbox-1/#intrinsic-item-contributions
@(private)
flex_widths :: proc "contextless" (l: ^Layout, f: ^Flex, item: u32) -> (least, most: f32) {
	k := &l.boxes[item]
	least, most = k.least, k.most
	if k.kind == .Lines {
		return
	}
	s := style(l, item)
	v := s.length[.Flex_Basis]
	// The width that follows from the height it is stretched to: https://www.w3.org/TR/css-flexbox-1/#definite-sizes
	if h := cross_known(l, f, item); h >= 0 && s.length[.Width].kind == .Auto {
		if ratio := picture_ratio(l, item); ratio > 0 {
			w := width_limit(l, item, max(h - upright(k.pad), 0) * ratio + across(k.pad), 0)
			least, most = w, w
		} else if w, ok := width_ratio(l, item, h, f.inside, 0); ok {
			w = width_limit(l, item, w, 0)
			least, most = w, w
		}
	}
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
	if lo, hi, ok := width_said(l, item, .Max_Width); ok {
		least, most = min(least, lo), min(most, hi)
	}
	if lo, hi, ok := width_said(l, item, .Min_Width); ok {
		least, most = max(least, lo), max(most, hi)
	}
	return
}

// The greatest width of a row whose items are shared out to so many lines
@(private)
flex_widest :: proc "contextless" (l: ^Layout, f: ^Flex, gap: f32, lines: int, most: f32) -> f32 {
	from := l.column_count
	defer l.column_count = from
	for child := l.boxes[f.box].first; child != 0; child = l.boxes[child].next {
		if k := &l.boxes[child]; !k.out && !collapses(l, child) {
			_, hi := flex_widths(l, f, child)
			if !size_add(l, hi + across(k.margin)) {
				return most
			}
		}
	}
	return balance_room(l.columns[from:l.column_count], gap, lines)
}

// The greatest width of a column that can have several lines: that of all of them, if each item has as much room as the
// widest one wants. How many there are is only known once it is laid out.
// https://drafts.csswg.org/css-flexbox-2/#intrinsic-cross-sizes
@(private)
columns_widest :: proc "contextless" (l: ^Layout, box: u32, gap: f32, lines: int, most: f32) -> f32 {
	b := &l.boxes[box]
	vague := l.vague
	defer l.vague = vague
	_, known := height_from(l, box, .Height, -1)
	_, limited := height_from(l, box, .Max_Height, -1)
	if !known && !limited && (lines == 1 || !balances(style(l, box))) || !may_repeat(l) {
		return most
	}
	frags, content_h := l.frag_count, l.content_h
	room := most * f32(lines) + gap * f32(lines - 1)
	lay_alone(l, box, room, room + across(b.pad))
	l.frag_count, l.content_h = frags, content_h // it is laid out again
	edges_make(l, box, 0)
	return max(most, l.content_w - across(b.pad))
}

// The same for the height. What is in the item says how high it is, so it is laid out for that.
@(private)
flex_begin_column :: proc "contextless" (l: ^Layout, f: ^Flex, item: u32) {
	k := &l.boxes[item]
	if k.kind == .Lines {
		w := f.room
		if f.wraps || !stretches(l, f, item) {
			widths_find(l, item)
			w = min(k.most, f.share)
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
			w = shrink(l, item, f.share - across(k.margin))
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
	content, own := l.content_h, l.free_h
	if k.kind == .Picture || k.kind == .Control {
		content = by_width if by_width >= 0 else k.h
		k.natural = content if k.kind == .Picture else k.natural // for its limits, now that its width is known
	} else if by_width >= 0 { // https://www.w3.org/TR/css-flexbox-1/#content-size-suggestion
		content = max(content, by_width)
		if most, ok := width_from(l, item, .Max_Width, f.room); ok {
			content = min(content, height_by(l, item, ratio_of(l, item), most))
		}
	}
	k.base = base if is_known else content
	if v := s.length[.Flex_Basis]; k.kind != .Table && v.kind != .Length && v.kind != .Stretch && v.kind != .Stretch_To {
		k.base = height_own(l, item, k.base, f.inside) if v.kind == .Auto && !is_known else k.base
		k.base = calced(l, item, v, k.base, f.inside, upright(k.pad))
	}
	k.floor = upright(k.pad)
	if k.kind == .Table { // it is never smaller than its cells
		k.base = max(k.base, content) if h >= 0 else own
		k.floor = content
		return
	}
	k.w = w
	if least := s.length[.Min_Height].kind; least == .Auto && !scrolls(s.word[.Overflow_Y]) {
		k.floor = calced(l, item, s.length[.Min_Height], min(content, specified) if is_specified else content, f.inside, upright(k.pad))
	} else if is_of_content(least) {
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
	if f.balances {
		from := l.column_count
		ok: bool
		if lines, longest, ok = balanced_lines(l, f); ok {
			return
		}
		l.column_count = from
	}
	from := l.column_count
	count := 0
	used := f32(0)
	line: ^Flex_Line
	for item := item_next(l, l.boxes[f.box].first); item != 0; item = item_next(l, l.boxes[item].next) {
		size := fitted(l, f, item, l.boxes[item].base) + main_margins(f, &l.boxes[item])
		if line == nil || f.wraps && used + f.gap + size > f.main + 0.01 {
			if l.column_count + LINE_WORDS > len(l.columns) {
				l.cut = true
				if line == nil {
					return
				}
			} else {
				line = (^Flex_Line)(&l.columns[l.column_count])
				line^ = {first = item, up = NO_BASELINE, down = NO_BASELINE}
				l.column_count += LINE_WORDS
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

// -- Lines of about the same length: https://drafts.csswg.org/css-flexbox-2/#algo-balance --

@(private)
balances :: proc "contextless" (s: ^css.Style) -> bool {
	return s.word[.Flex_Wrap] == .Balance || s.word[.Flex_Wrap] == .Wrap_Reverse_Balance
}

@(private)
is_upside :: proc "contextless" (s: ^css.Style) -> bool {
	return s.word[.Flex_Wrap] == .Wrap_Reverse || s.word[.Flex_Wrap] == .Wrap_Reverse_Balance
}

// https://drafts.csswg.org/css-flexbox-2/#flex-line-count-property
@(private)
lines_asked :: proc "contextless" (l: ^Layout, s: ^css.Style) -> int {
	return max(int(css.rare_of(l.c, s).flex_lines), 1) if s.word[.Flex_Wrap] != .Nowrap else 1
}

// How long the items are to begin with, with their margins, at the end of Layout.columns
@(private)
flex_sizes :: proc "contextless" (l: ^Layout, f: ^Flex) -> (sizes: []f32, ok: bool) {
	from := l.column_count
	for item := item_next(l, l.boxes[f.box].first); item != 0; item = item_next(l, l.boxes[item].next) {
		size_add(l, fitted(l, f, item, l.boxes[item].base) + main_margins(f, &l.boxes[item])) or_return
	}
	return l.columns[from:l.column_count], true
}

@(private)
size_add :: proc "contextless" (l: ^Layout, size: f32) -> bool {
	if l.column_count == len(l.columns) {
		l.cut = true
		return false
	}
	l.columns[l.column_count] = max(size, 0)
	l.column_count += 1
	return true
}

// How many lines it takes if each one has as many items as fit
@(private)
lines_needed :: proc "contextless" (sizes: []f32, gap, room: f32) -> (count: int, longest: f32) {
	used := f32(0)
	for size, i in sizes {
		if i == 0 || used + gap + size > room + 0.01 {
			count += 1
			used = size
		} else {
			used += gap + size
		}
		longest = max(longest, used)
	}
	return
}

// The least room in which the items take no more than so many lines
@(private)
balance_room :: proc "contextless" (sizes: []f32, gap: f32, lines: int) -> f32 {
	low, high := f32(0), -gap
	for size in sizes {
		low = max(low, size)
		high += gap + size
	}
	if count, _ := lines_needed(sizes, gap, low); count <= lines {
		return low
	}
	for _ in 0 ..< 32 {
		if high - low < 0.01 {
			break
		}
		middle := (low + high) / 2
		if count, longest := lines_needed(sizes, gap, middle); count <= lines {
			high = min(longest, middle)
		} else {
			low = middle
		}
	}
	return high
}

BALANCE_STEPS_MOST :: 1 << 24 // our choice. What takes more is not balanced

@(private = "file")
NO_WAY :: f32(1e30)

// Shares the items out to as many lines as they need, or as were asked for, so that the squares of what is left over in
// each of them come to the least. If there are several ways, the first lines get more.
@(private)
balanced_lines :: proc "contextless" (l: ^Layout, f: ^Flex) -> (lines: []Flex_Line, longest: f32, ok: bool) {
	sizes := flex_sizes(l, f) or_return
	n := len(sizes)
	if n == 0 {
		return nil, 0, true
	}
	needed, _ := lines_needed(sizes, f.gap, f.main)
	count := max(needed, min(f.lines, n))
	// Behind the lines: what it costs at least to put all items from one on into the last lines, for each number of those
	wide := n + 1
	costs_from := l.column_count + count * LINE_WORDS
	if count * n * n > BALANCE_STEPS_MOST || costs_from + (count - 1) * wide > len(l.columns) {
		return
	}
	lines = ([^]Flex_Line)(raw_data(l.columns[l.column_count:]))[:count]
	costs := l.columns[costs_from:][:(count - 1) * wide]
	for left in 1 ..< count {
		for i in 0 ..< wide {
			costs[(left - 1) * wide + i] = NO_WAY
			if i + left <= n {
				costs[(left - 1) * wide + i], _, _ = balance_step(sizes, costs, left, i, f.gap, f.main)
			}
		}
	}
	item := item_next(l, l.boxes[f.box].first)
	from := 0
	for &line, i in lines {
		_, end, size := balance_step(sizes, costs, count - i, from, f.gap, f.main)
		line = {first = item, count = u32(end - from), up = NO_BASELINE, down = NO_BASELINE}
		longest = max(longest, size)
		for ; from < end; from += 1 {
			item = item_next(l, l.boxes[item].next)
		}
	}
	l.column_count = costs_from
	return lines, longest, true
}

// Where a line that begins at an item ends best if the last `left` lines are still to come, with this one
@(private = "file")
balance_step :: proc "contextless" (sizes, costs: []f32, left, from: int, gap, room: f32) -> (cost: f32, end: int, size: f32) {
	cost, end = NO_WAY, from + 1
	used := -gap
	for i in from ..= len(sizes) - left { // each line gets one
		used += gap + sizes[i]
		if i > from && used > room + 0.01 {
			break
		}
		behind := f32(0)
		if left > 1 {
			behind = costs[(left - 2) * (len(sizes) + 1) + i + 1]
		} else if i + 1 < len(sizes) {
			continue
		}
		if behind >= NO_WAY {
			continue
		}
		sum := (room - used) * (room - used) + behind
		if cost == NO_WAY || sum <= cost + cost * 2e-6 + 1e-3 { // as good as another one
			cost, end, size = min(cost, sum), i + 1, used
		}
	}
	return
}

// Lays out an item with its length in the main axis, and notes how much room it takes across.
// https://www.w3.org/TR/css-flexbox-1/#algo-cross-item
@(private)
flex_measure :: proc "contextless" (l: ^Layout, f: ^Flex, line: ^Flex_Line, item: u32) {
	k := &l.boxes[item]
	if !f.is_row {
		if align_of(l, f.box, item) == .Baseline { // that of text which runs across the lines is at the side where they begin
			line.up = max(line.up, margin_beside(f, k))
			line.down = max(line.down, k.w + across(k.margin) - margin_beside(f, k))
		}
		if k.kind == .Lines {
			line.size = max(line.size, k.w)
			return
		}
		// What is in the item has parts of its height only if that is known: https://www.w3.org/TR/css-flexbox-1/#definite-sizes
		// Where rows run down, it always is, as how long a line of text can be.
		s := style(l, item)
		basis := s.length[.Flex_Basis]
		if basis.kind == .Auto {
			basis = s.length[.Height]
		}
		is_fixed := f.known || f.turned || basis.kind == .Length && basis.part == 0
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
	if align_of(l, f.box, item) == .Baseline {
		up := baseline_in(l, f, item)
		line.up = max(line.up, k.margin[.Top] + up)
		line.down = max(line.down, k.margin[.Bottom] + k.h - up)
	}
}

// Where an item has its baseline. Without text that is its lower side, or its middle if its lines and those of the container run down.
// https://www.w3.org/TR/css-align-3/#synthesize-baseline
@(private)
baseline_in :: proc "contextless" (l: ^Layout, f: ^Flex, item: u32) -> f32 {
	k := &l.boxes[item]
	if k.baseline >= 0 {
		return k.baseline
	}
	if mode := style(l, item).word[.Writing_Mode]; f.turned && (mode == .Vertical_Rl || mode == .Vertical_Lr) {
		return k.h / 2
	}
	return k.h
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
		before, after := auto_margins(l, f, item, !f.is_row)
		autos += int(before) + int(after)
		item = item_next(l, k.next)
	}
	x, between := f32(0), f32(0)
	if autos == 0 || left <= 0 {
		word := flow_word(l, f.box, 0, s.word[.Justify_Content])
		word = flex_side(l, f, word)
		x, between = justify(word, left, int(line.count), f.backwards)
	}
	share := max(left, 0) / f32(max(autos, 1))
	item = line.first
	for _ in 0 ..< line.count {
		k := &l.boxes[item]
		before, after := auto_margins(l, f, item, !f.is_row)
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

// Fits an item that is not stretched into its line, which another one can have made wider than the container. It stays as high as it is.
// https://www.w3.org/TR/css-flexbox-1/#algo-stretch
@(private)
flex_widen :: proc "contextless" (l: ^Layout, f: ^Flex, line: ^Flex_Line, item: u32) {
	k := &l.boxes[item]
	if k.kind != .Block && k.kind != .Flex && k.kind != .Grid || !is_auto(style(l, item).length[.Width]) || ratio_of(l, item) > 0 || stretches(l, f, item) {
		return
	}
	room := line.size - across(k.margin)
	if room <= k.w + 0.01 {
		return
	}
	w := shrink(l, item, room)
	edges_make(l, item, f.room)
	if w = width_limit(l, item, w, f.room); w > k.w + 0.01 {
		flex_size(l, f, item, w, k.h)
	}
}

// What is said of the left and the right along the main axis. Where rows run down, these are where a line of text begins and ends.
// https://www.w3.org/TR/css-align-3/#positional-values
@(private)
flex_side :: proc "contextless" (l: ^Layout, f: ^Flex, word: css.Word) -> css.Word {
	if word != .Left && word != .Right {
		return word
	}
	if f.is_row {
		return side_word(word, f.back)
	}
	return side_word(word, from_right(style(l, f.box))) if f.turned else .Start
}

// How far from the upper or left side of its line an item is, after it has got its size there
@(private)
flex_across :: proc "contextless" (l: ^Layout, f: ^Flex, line: ^Flex_Line, item: u32) -> f32 {
	k := &l.boxes[item]
	if !f.is_row && f.wraps && line.count > 1 {
		flex_widen(l, f, line, item)
	}
	spare := line.size - (k.h if f.is_row else k.w) - cross_margins(f, k)
	before, after := auto_margins(l, f, item, f.is_row)
	fills := fills_line(l, f, item)
	if (before || after) && !fills {
		return max(spare, 0) / (2 if after else 1) if before else 0
	}
	align := align_of(l, f.box, item)
	if fills || k.kind != .Lines && stretches(l, f, item) {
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
		up := line.up if !f.upside else line.size - line.down
		return up - (k.margin[.Top] + baseline_in(l, f, item) if f.is_row else margin_beside(f, k))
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
	case .Flow_Start: return .Start // unless the lanes are backwards: see flow_word
	case .Flow_End:   return .End
	case .Unsafe_Center: return .Center
	case .Unsafe_End:    return .End
	}
	return word
}

@(private)
align_of :: proc "contextless" (l: ^Layout, box, item: u32) -> css.Word {
	return flow_word(l, box, 1, self_word(l, box, item, 1, item_word(l, box, item, 1 if l.boxes[box].kind == .Flex else axis_name(l, box, 1))))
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
	is_least := k.kind == .Table || !f.is_row && is_of_content(least)
	return max(size, k.floor) if is_least else size
}
