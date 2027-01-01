package layout

import "lib:text/utf8"
import "lib:web/css"

/*
Lines whose text runs both ways. https://www.w3.org/TR/css-writing-modes-3/#bidi-algorithm

Once the boxes are there, bidi_make finds the level of every text, and splits those in which it changes. The lines are
then filled as if all of it ran from left to right, as where they are broken has nothing to do with that. line_order puts
what is in a line in the order that it is seen in, and draws the inline elements around it anew. Lines in which nothing can
run from right to left are left alone. Left out: the dots of text-overflow at the end of a line that begins at the right.
*/

// -- Which way it runs --

// How many bytes a sign takes that only says which way a text runs, or 0 if there is something else.
// https://www.unicode.org/reports/tr9/tr9-51.html#Directional_Formatting_Characters
@(private)
unseen_at :: proc "contextless" (text: string) -> int {
	if text == "" || text[0] != 0xE2 && text[0] != 0xD8 {
		return 0
	}
	at := 0
	c := char_next(text, &at)
	return at if is_unseen(c) && c != 0x200B else 0
}

// What takes no room and shows nothing: those signs, and U+200B
is_unseen :: #force_inline proc "contextless" (c: rune) -> bool {
	return c >= 0x61C && (c == 0x61C || c == 0x200B || c == 0x200E || c == 0x200F || c >= 0x202A && c <= 0x202E || c >= 0x2066 && c <= 0x2069)
}

@(private)
is_all_unseen :: proc "contextless" (text: string) -> bool {
	for at := 0; at < len(text); {
		if !is_unseen(char_next(text, &at)) {
			return false
		}
	}
	return true
}

// Whether a text can have something in it that runs from right to left, by the blocks of Unicode that have such letters.
@(private = "file")
can_turn :: proc "contextless" (text: string) -> bool {
	for at := 0; at < len(text); {
		if text[at] < 0xD6 { // before U+0580
			at += 1
			continue
		}
		c := char_next(text, &at)
		switch {
		case c >= 0x590 && c <= 0x8FF, c >= 0xFB1D && c <= 0xFDFF, c >= 0xFE70 && c <= 0xFEFE, c >= 0x10800 && c <= 0x10FFF, c >= 0x1E800 && c <= 0x1EFFF:
			#partial switch class_of(c) { // others in there, such as U+1091F, go along with what is around them
			case .R, .AL, .AN: return true
			}
		case is_unseen(c) && c != 0x200B: return true
		}
	}
	return false
}

@(private = "file")
overrides :: proc "contextless" (s: ^css.Style) -> bool {
	return s.word[.Unicode_Bidi] == .Bidi_Override || s.word[.Unicode_Bidi] == .Isolate_Override
}

// The signs that an inline element stands for, at its beginning or its end.
// https://www.w3.org/TR/css-writing-modes-3/#bidi-control-codes-injection-table
@(private = "file")
signs_of :: proc "contextless" (s: ^css.Style, closes: bool) -> (signs: [2]Class, count: int) {
	right := from_right(s)
	#partial switch s.word[.Unicode_Bidi] {
	case .Embed:            return {.PDF if closes else .RLE if right else .LRE, .BN}, 1
	case .Isolate:          return {.PDI if closes else .RLI if right else .LRI, .BN}, 1
	case .Bidi_Override:    return {.PDF if closes else .RLO if right else .LRO, .BN}, 1
	case .Plaintext:        return {.PDI if closes else .FSI, .BN}, 1
	case .Isolate_Override: return {.PDF, .PDI} if closes else {.RLI if right else .LRI, .RLO if right else .LRO}, 2
	}
	return
}

// A place in the items of a Lines
@(private = "file")
Spot :: struct {
	item:  u32, // 0: the end
	at:    int, // in its text
	above: u32, // the inline element that is open there
}

@(private = "file")
units_put :: proc "contextless" (units: []Unit, count: ^int, s: ^css.Style, closes: bool) {
	signs, n := signs_of(s, closes)
	for sign in signs[:n] {
		if count^ < len(units) {
			units[count^] = {was = sign}
			count^ += 1
		}
	}
}

// Finds the level of all that is in a Lines, and splits its texts where that changes.
@(private)
bidi_make :: proc "contextless" (l: ^Layout, box: u32) {
	b, own := &l.boxes[box], style(l, box)
	turned := from_right(own) || overrides(own)
	for number := b.item; number != 0 && !turned; number = l.items[number].next {
		#partial switch item := &l.items[number]; item.kind {
		case .Text: turned = can_turn(item.text)
		case .Open: turned = from_right(&l.c.styles[item.style]) || overrides(&l.c.styles[item.style])
		}
	}
	if !turned {
		return
	}
	b.turned, b.from_right = true, from_right(own)
	// Nothing is shown yet, so there is room in what will be the list of that. A paragraph that is longer is cut in pieces.
	units := ([^]Unit)(raw_data(l.outs))[:len(l.outs) * size_of(Out) / size_of(Unit)]
	if len(units) < 64 {
		return
	}
	for from := (Spot{item = b.item}); from.item != 0; {
		count, first := 0, 0
		to := units_read(l, box, from, units, &count, &first)
		base := bidi_resolve(units[:count], -1 if own.word[.Unicode_Bidi] == .Plaintext else 1 if from_right(own) else 0)
		if from.item == b.item && from.at == 0 { // our choice: the first paragraph speaks for all
			b.from_right = base == 1
		}
		levels_write(l, units[first:count], from, &to, base)
		from = to
	}
}

// Writes a short text that is no part of a Lines in the order that it is seen in from left to right, and with the signs that
// it has in that one. One of more than ORDER_MOST letters stays as it is.
@(private)
text_order :: proc "contextless" (text: string, turned: bool, into: []u8) -> (count: int) {
	ORDER_MOST :: 128 // our choice
	units: [ORDER_MOST]Unit
	starts: [ORDER_MOST + 1]u8
	#assert(css.MARKER_MOST <= 256)
	n := 0
	for at := 0; at < len(text); n += 1 {
		if n == ORDER_MOST || len(text) > css.MARKER_MOST {
			return copy(into, text)
		}
		starts[n] = u8(at)
		units[n] = unit_of(char_next(text, &at))
	}
	if !turned && !can_turn(text) {
		return copy(into, text)
	}
	bidi_resolve(units[:n], 1 if turned else 0)
	order: [ORDER_MOST]u8
	high := u8(0)
	for i in 0 ..< n {
		order[i] = u8(i)
		high = max(high, units[i].level)
	}
	for level := high; level > 0; level -= 1 { // L2
		for from := 0; from < n; from += 1 {
			to := from
			for to < n && units[order[to]].level >= level {
				to += 1
			}
			for i, j := from, to - 1; i < j; i, j = i + 1, j - 1 {
				order[i], order[j] = order[j], order[i]
			}
			from = max(from, to)
		}
	}
	put :: proc "contextless" (text: string, at: int, turned: bool, into: []u8, count: ^int) {
		at := at
		c := char_next(text, &at)
		bytes, size := utf8.encode_rune(mirrored(c) if turned else c)
		if count^ + size <= len(into) {
			count^ += copy(into[count^:], bytes[:size])
		}
	}
	for i := 0; i < n; i += 1 {
		at := order[i]
		is_turned := units[at].level % 2 == 1
		last := i
		for is_turned && last + 1 < n && hangs_at(text, int(starts[order[last]])) && units[order[last + 1]].level == units[at].level {
			last += 1
		}
		for j := last; j >= i; j -= 1 { // what stands on a letter is behind it also there (L3)
			put(text, int(starts[order[j]]), is_turned, into, &count)
		}
		i = last
	}
	return
}

@(private = "file")
hangs_at :: proc "contextless" (text: string, at: int) -> bool {
	at := at
	return hangs(char_next(text, &at))
}

// Reads the next paragraph, which ends at a forced break. `first` is where its own units begin: before them are the signs
// of the elements that are open already. https://www.w3.org/TR/css-writing-modes-3/#bidi-para
@(private = "file")
units_read :: proc "contextless" (l: ^Layout, box: u32, from: Spot, units: []Unit, count, first: ^int) -> (to: Spot) {
	if own := style(l, box); overrides(own) {
		units[0] = {was = .RLO if from_right(own) else .LRO}
		count^ = 1
	}
	chain: [32]u32
	depth := 0
	for at := from.above; at != 0 && depth < len(chain); at = l.items[at].above {
		chain[depth] = at
		depth += 1
	}
	for i := depth - 1; i >= 0; i -= 1 {
		if count^ < len(units) / 2 {
			units_put(units, count, &l.c.styles[l.items[chain[i]].style], false)
		}
	}
	first^ = count^
	for to = from; to.item != 0; to.item, to.at = l.items[to.item].next, 0 {
		if count^ + 2 > len(units) {
			return
		}
		item := &l.items[to.item]
		#partial switch item.kind {
		case .Text:
			for to.at < len(item.text) {
				if count^ == len(units) {
					return
				}
				units[count^] = unit_of(char_next(item.text, &to.at))
				count^ += 1
				if units[count^ - 1].was == .B {
					if to.at == len(item.text) {
						to.item, to.at = item.next, 0
					}
					return
				}
			}
		case .Open:
			units_put(units, count, &l.c.styles[item.style], false)
			to.above = to.item
		case .Close:
			units_put(units, count, &l.c.styles[item.style], true)
			to.above = item.above
		case .Atom: // https://www.w3.org/TR/css-writing-modes-3/#bidi-atomic-inlines
			units[count^] = {was = .ON}
			count^ += 1
		case .Break:
			to.item = item.next
			return
		}
	}
	return
}

// Goes over the same items again. Where the paragraph ends moves along if it is in a text that is split.
@(private = "file")
levels_write :: proc "contextless" (l: ^Layout, units: []Unit, from: Spot, to: ^Spot, base: u8) {
	at := 0
	level := base // of what came last
	gap := u8(255) // the lowest of the signs since the last text: they keep what is around them apart, though they are not in the line
	next_level :: proc "contextless" (units: []Unit, at: ^int, level: ^u8) -> (seen: bool) {
		if at^ >= len(units) {
			return
		}
		u := &units[at^]
		at^ += 1
		if u.class == .BN {
			return
		}
		level^ = u.level
		return true
	}
	number, start := from.item, from.at
	for number != 0 && (number != to.item || to.at > 0) {
		item := &l.items[number]
		#partial switch item.kind {
		case .Text:
			if start > 0 { // the paragraph before ended in it
				number = item_split(l, number, start, to)
				if number == 0 {
					return
				}
				item = &l.items[number]
				start = 0
			}
			item.gap, gap = gap, 255
			end := to.at if number == to.item else len(item.text)
			has_some := false
			for place := 0; place < end; {
				before, last := place, level
				char_next(item.text, &place)
				if !next_level(units, &at, &level) {
					continue
				}
				if has_some && level != last {
					item.level = last
					number = item_split(l, number, before, to)
					if number == 0 {
						return
					}
					item = &l.items[number]
					place -= before
					end -= before
				}
				has_some = true
			}
			item.level = level
		case .Open, .Close:
			_, count := signs_of(&l.c.styles[item.style], item.kind == .Close)
			for _ in 0 ..< count {
				if next_level(units, &at, &level) {
					gap = min(gap, level)
				}
			}
			item.level = level
		case .Atom:
			next_level(units, &at, &level)
			item.level = level
			item.gap, gap = gap, 255
		}
		if number == to.item { // the rest is for the next paragraph
			return
		}
		number = l.items[number].next
	}
}

// Makes an item of its own from the end of a text, or 0 if there is no room: `to` is the end of all then.
@(private = "file")
item_split :: proc "contextless" (l: ^Layout, number: u32, at: int, to: ^Spot) -> u32 {
	if l.item_count == len(l.items) {
		l.cut = true
		to^ = {}
		return 0
	}
	made := u32(l.item_count)
	l.item_count += 1
	item := &l.items[number]
	l.items[made] = item^
	l.items[made].text, l.items[made].gap = item.text[at:], 255
	item.text, item.next = item.text[:at], made
	if to.item == number && to.at > at {
		to.item, to.at = made, to.at - at
	}
	return made
}

// -- Lines in the order that they are seen in --

@(private = "file")
CHAIN_MOST :: 64 // our choice: elements in each other that still get a box

// The inline element that a frag is of, or 0. The box of an element is of that itself.
@(private = "file")
owner_of :: #force_inline proc "contextless" (l: ^Layout, frag: ^Frag) -> u32 {
	return l.boxes[frag.box].item if frag.box != 0 else frag.above
}

@(private = "file")
is_within :: proc "contextless" (l: ^Layout, item, outer: u32) -> bool {
	at := item
	for steps := 0; at != 0 && steps < CHAIN_MOST; steps += 1 {
		if at == outer {
			return true
		}
		at = l.items[at].above
	}
	return false
}

// What draws an inline element in this line, or nil
@(private = "file")
back_of :: proc "contextless" (l: ^Layout, number: u32, first, end: int) -> ^Frag {
	at := int(l.items[number].frag)
	if at < first || at >= end || l.frags[at].kind != .Back || l.frags[at].above != number {
		return nil
	}
	return &l.frags[at]
}

// A part of an inline element that is being put into the line
@(private = "file")
Opened :: struct {
	item:   u32,
	frag:   u32, // what draws it, or 0
	edge, margin: f32, // at its right
}

// Puts the frags of a line in the order that they are seen in, and says where the last one is now, for the dots.
// https://www.unicode.org/reports/tr9/tr9-51.html#Reordering_Resolved_Levels
@(private)
line_order :: proc "contextless" (l: ^Layout, box: u32, line: ^Line, dots: int) -> int {
	first, kept := line.first, l.frag_count
	end := kept - 1 if dots != 0 else kept
	if line.gone > 0 {
		blanks_leave(l, line, end, line.gone_at, false)
	}
	// All but the elements that have something in them, which are put around that again
	for i in first ..< end {
		frag, rest := l.frags[i], Frag{}
		if frag.kind == .Back && i + 1 < end && is_within(l, owner_of(l, &l.frags[i + 1]), frag.above) {
			continue
		}
		if line.spaces > line.gone && frag.kind == .Text && frag.x + frag.w > line.gap { // the spaces at the end run as the line does (L1)
			if at := blanks_begin(frag.text, true); frag.x < line.gap && at < len(frag.text) {
				rest = frag
				rest.text, rest.x, rest.w, rest.gap = frag.text[at:], line.gap, frag.x + frag.w - line.gap, 255
				frag.text, frag.w = frag.text[:at], line.gap - frag.x
				rest.level = 1 if l.boxes[box].from_right else 0
			} else if at == 0 {
				frag.level = 1 if l.boxes[box].from_right else 0
			}
		}
		if frag_add(l, frag) == 0 || rest.text != "" && frag_add(l, rest) == 0 {
			l.frag_count = kept
			return dots
		}
	}
	leaves := l.frags[kept:l.frag_count]
	high, low := u8(0), u8(255)
	for leaf in leaves {
		high = max(high, leaf.level)
		low = min(low, leaf.level | 1)
	}
	for level := int(high); level >= int(low); level -= 1 { // L2
		for from := 0; from < len(leaves); {
			to := from
			for to < len(leaves) && int(leaves[to].level) >= level && (to == from || int(leaves[to].gap) >= level) {
				to += 1
			}
			if to == from {
				from += 1
				continue
			}
			before := leaves[from].gap
			for i, j := from, to - 1; i < j; i, j = i + 1, j - 1 {
				leaves[i], leaves[j] = leaves[j], leaves[i]
			}
			for i := to - 1; i > from; i -= 1 { // what was before a leaf is behind it now
				leaves[i].gap = leaves[i - 1].gap
			}
			leaves[from].gap = before
			from = to
		}
	}
	// In how many parts each element is now
	before := u32(0)
	for &leaf in leaves {
		own := owner_of(l, &leaf)
		for at, steps := own, 0; at != 0 && steps < CHAIN_MOST && !is_within(l, before, at); at, steps = l.items[at].above, steps + 1 {
			if back := back_of(l, at, first, end); back != nil {
				back.parts += 1
			}
		}
		before = own
	}
	// Now the line anew, behind them
	made := l.frag_count
	open: [CHAIN_MOST]Opened
	depth := 0
	from_right := l.boxes[box].from_right
	x := f32(0) if from_right else line.indent
	for &leaf in leaves {
		own := owner_of(l, &leaf)
		for depth > 0 && !is_within(l, own, open[depth - 1].item) {
			depth -= 1
			part_close(l, open[depth], &x)
		}
		chain: [CHAIN_MOST]u32
		count := 0
		for at := own; at != 0 && count < len(chain) && (depth == 0 || at != open[depth - 1].item); at = l.items[at].above {
			chain[count] = at
			count += 1
		}
		for n := count - 1; n >= 0 && depth < len(open); n -= 1 {
			open[depth] = part_open(l, box, chain[n], back_of(l, chain[n], first, end), &x)
			depth += 1
		}
		if leaf.kind != .Back {
			leaf.x = x
			x += leaf.w
			frag_add(l, leaf)
		}
	}
	for depth > 0 {
		depth -= 1
		part_close(l, open[depth], &x)
	}
	last := l.frags[kept - 1]
	count := copy(l.frags[first:], l.frags[made:l.frag_count])
	l.frag_count = first + count
	line.x, line.blanks = x + (line.indent if from_right else 0), {}
	return int(frag_add(l, last)) if dots != 0 else 0
}

// Begins a part of the box of an element. Only the first of its parts has its left side, and only the last one its right side,
// as they are seen, and those only in the line in which it begins and in the one in which it ends.
// https://www.w3.org/TR/css-writing-modes-3/#bidi-box-model
@(private = "file")
part_open :: proc "contextless" (l: ^Layout, box, number: u32, whole: ^Frag, x: ^f32) -> (made: Opened) {
	made.item = number
	if whole == nil {
		return
	}
	s := &l.c.styles[l.items[number].style]
	at_left, at_right := End.Left, End.Right // the sides of where it begins and ends
	if from_right(s) {
		at_left, at_right = .Right, .Left
	}
	begins := at_left in whole.ends
	whole.ends -= {at_left}
	whole.parts = max(whole.parts, 1) - 1
	ends := whole.parts == 0 && at_right in whole.ends
	back := whole^
	left, right, margin_left, margin_right := inline_edges(s, l.boxes[box].w)
	x^ += margin_left if begins else 0
	if is_drawn(l, s) {
		back.x, back.w, back.ends = x^, 0, {}
		back.ends += {.Left} if begins else {}
		back.ends += {.Right} if ends else {}
		made.frag = frag_add(l, back)
	}
	x^ += left if begins else 0
	made.edge, made.margin = right if ends else 0, margin_right if ends else 0
	return
}

@(private = "file")
part_close :: proc "contextless" (l: ^Layout, part: Opened, x: ^f32) {
	x^ += part.edge
	if part.frag != 0 {
		frag := &l.frags[part.frag]
		frag.w = max(x^ - frag.x, 0)
	}
	x^ += part.margin
}
