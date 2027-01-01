#+vet !unused-procedures
package css

// The lines in the gaps between columns and rows, and where they begin and end. https://drafts.csswg.org/css-gaps-1/
// Where they are is for lib:web/layout/gaps.odin.

import "lib:web/html"

RULES_MOST :: 64 // our choice: the values of one list that count

// The values of one property for all lines of an axis, in turn
Rule_List :: struct {
	values: [RULES_MOST]u32, // a word, a color, or the bits of a width
	lead, auto, trail: int, // those before, in and behind repeat(auto). Without one, all are in it
}

// Styles, widths and colors
Rule_Lists :: [3]Rule_List

// The three properties of a line, for the columns
@(private = "file", rodata)
PARTS := [3]Others{.Rule_Style, .Rule_Width, .Rule_Color}

// Which of the two axes a property is for, and the how manieth of that it is. `first` is the first one for columns, and
// there are `count` for each.
@(private)
gap_part :: #force_inline proc "contextless" (p, first: Others, count: int) -> (axis, part: int) {
	at := int(p) - int(first)
	return at / count, at % count
}

@(private)
is_rule_inset :: proc "contextless" (p: Property) -> bool {
	return p >= of_other(.Column_Inset_Cap_Start) && p <= of_other(.Row_Inset_Junction_End)
}

// Whether a property is one that a list of lines can be the value of
@(private)
rule_is :: proc "contextless" (property: Property, short: Short) -> bool {
	#partial switch short {
	case .None: return property >= of_other(.Rule_Style) && property <= of_other(.Row_Rule_Color)
	case .Column_Rule, .Row_Rule, .Both_Rules, .Both_Styles, .Both_Widths, .Both_Colors: return true
	}
	return false
}

@(private)
gaps_cover :: proc "contextless" (short: Short, p: Property) -> bool {
	#partial switch short {
	case .Both_Breaks: return p == of_word(.Column_Rule_Break) || p == of_word(.Row_Rule_Break)
	case .Both_Seen:   return p == of_word(.Column_Rule_Seen) || p == of_word(.Row_Rule_Seen)
	}
	if short < .Column_Insets {
		if !rule_is(p, .None) {
			return false
		}
		axis, part := gap_part(Others(int(p) - P_OTHERS), .Rule_Style, 3)
		#partial switch short {
		case .Column_Rule: return axis == 0
		case .Row_Rule:    return axis == 1
		case .Both_Rules:  return true
		}
		return part == int(short) - int(Short.Both_Styles)
	}
	if !is_rule_inset(p) {
		return false
	}
	Ends :: bit_set[0 ..< 4; u8]
	ENDS := [9]Ends{{0, 1, 2, 3}, {0, 2}, {1, 3}, {0, 1}, {2, 3}, {0}, {1}, {2}, {3}} // all, start, end, cap, junction and each alone
	axis, part := gap_part(Others(int(p) - P_OTHERS), .Column_Inset_Cap_Start, 4)
	at := int(short) - int(Short.Column_Insets)
	of := min(at / 5, 2)
	return (of == 2 || of == axis) && part in ENDS[at - of * 5]
}

@(private)
rule_fits :: proc "contextless" (p: Others, d: ^Decl) -> bool {
	#partial switch p {
	case .Rule_Style, .Row_Rule_Style: return d.kind == .Word && word_fits(.Border_Top_Style, d.word)
	case .Rule_Width, .Row_Rule_Width: return length_fits(.Border_Top_Width, d)
	}
	return d.kind == .Color || d.kind == .Current
}

// https://drafts.csswg.org/css-gaps-1/#inset
@(private)
inset_fits :: proc "contextless" (d: ^Decl) -> bool {
	return d.word == .Overlap_Join if d.kind == .Word else length_fits(.Top, d)
}

// Reads a shorthand for lines that says the same for all gaps.
@(private)
gaps_read :: proc "contextless" (c: ^Sheets, short: Short, pieces: []Piece) -> bool {
	n := len(pieces)
	#partial switch short {
	case .Both_Breaks: return longhand_read(c, of_word(.Column_Rule_Break), pieces) && longhand_read(c, of_word(.Row_Rule_Break), pieces)
	case .Both_Seen:   return longhand_read(c, of_word(.Column_Rule_Seen), pieces) && longhand_read(c, of_word(.Row_Rule_Seen), pieces)
	case .Both_Styles, .Both_Widths, .Both_Colors:
		p := of_other(PARTS[int(short) - int(Short.Both_Styles)])
		return longhand_read(c, p, pieces) && longhand_read(c, p + 3, pieces)
	case .Column_Rule, .Row_Rule, .Both_Rules:
		values := RULE_PLAIN
		has: bit_set[0 ..< 3; u8]
		for piece in pieces {
			part := -1
			for p, i in PARTS {
				if d := piece.d; rule_fits(p, &d) {
					part, values[i] = i, d
					break
				}
			}
			if part < 0 || part in has || piece.comma || piece.slash { // each of them once
				return false
			}
			has += {part}
		}
		for d, i in values {
			if short != .Row_Rule {
				put(c, of_other(PARTS[i]), d)
			}
			if short != .Column_Rule {
				put(c, of_other(PARTS[i]) + 3, d)
			}
		}
		return true
	}
	// https://drafts.csswg.org/css-gaps-1/#inset-shorthands
	ends: [4]Decl
	slash := n
	for &piece, i in pieces {
		inset_fits(&piece.d) or_return
		if piece.comma || piece.slash && slash < n {
			return false
		}
		slash = i if piece.slash else slash
	}
	at := int(short) - int(Short.Column_Insets)
	switch at - min(at / 5, 2) * 5 {
	case 0:
		if slash == 0 || slash > 2 || n - slash > 2 {
			return false
		}
		ends[0], ends[1] = pieces[0].d, pieces[slash - 1].d
		ends[2], ends[3] = ends[0], ends[1]
		if slash < n {
			ends[2], ends[3] = pieces[slash].d, pieces[n - 1].d
		}
	case 3, 4: // both ends of one kind
		if n > 2 || slash < n {
			return false
		}
		ends = {pieces[0].d, pieces[n - 1].d, pieces[0].d, pieces[n - 1].d}
	case:
		if n > 1 || slash < n {
			return false
		}
		ends = pieces[0].d
	}
	for i in 0 ..< 8 {
		if p := of_other(.Column_Inset_Cap_Start) + Property(i); gaps_cover(short, p) {
			put(c, p, ends[i % 4])
		}
	}
	return true
}

// -- Lists: https://drafts.csswg.org/css-gaps-1/#lists-repeat --

// What a line is where a shorthand does not say it
@(private = "file")
RULE_PLAIN :: [3]Decl{{kind = .Word, word = .None}, {kind = .Length, number = 3}, {kind = .Current}}

@(private = "file")
Step_Kind :: enum u8 {
	Bad,
	Item,
	Repeat, // the ones up to Close come `count` times, or as often as there is room if that is 0
	Close,
	End,
}

@(private = "file")
Step :: struct {
	kind:     Step_Kind,
	count:    int,
	from, to: int, // of an item
}

@(private = "file")
Walk :: struct {
	r:        Reader,
	inside:   bool, // a repeat()
	has_auto: bool,
	behind:   bool, // an item, so a comma or an end comes next
}

@(private = "file")
step_next :: proc "contextless" (w: ^Walk) -> Step {
	r := &w.r
	if w.behind {
		#partial switch next_solid(r).kind {
		case .Comma: w.behind = false
		case .End:   return {kind = .Bad if w.inside else .End}
		case .Close:
			if !w.inside {
				return {}
			}
			w.inside = false
			return {kind = .Close}
		case: return {}
		}
	}
	before := r.at
	if t := next_solid(r); t.kind == .Function && html.same(text_of(r.c, t.text), "repeat") {
		if w.inside {
			return {}
		}
		count := 0
		n := next_solid(r)
		#partial switch n.kind {
		case .Ident:
			if w.has_auto || !html.same(text_of(r.c, n.text), "auto") {
				return {}
			}
			w.has_auto = true
		case .Number:
			if !n.whole || n.number < 1 {
				return {}
			}
			count = int(min(n.number, 1e6))
		case: return {}
		}
		if next_solid(r).kind != .Comma {
			return {}
		}
		w.inside = true
		return {kind = .Repeat, count = count}
	}
	r.at = before
	step := Step{kind = .Item, from = -1}
	for {
		at := r.at
		t := next_solid(r)
		if t.kind == .End || t.kind == .Comma || t.kind == .Close {
			r.at = at
			break
		}
		step.from = int(t.at) if step.from < 0 else step.from
		if t.kind == .Function || t.kind == .Open {
			block_skip(r)
		}
		step.to = r.at
	}
	w.behind = true
	return step if step.from >= 0 else {}
}

// Whether a value is more than one line
@(private)
rule_is_list :: proc "contextless" (c: ^Sheets, from, to: int) -> bool {
	r := Reader{c, from, to}
	for {
		t := next_solid(&r)
		#partial switch t.kind {
		case .End: return false
		case .Comma: return true
		case .Open: block_skip(&r)
		case .Function:
			if html.same(text_of(c, t.text), "repeat") {
				return true
			}
			block_skip(&r)
		}
	}
}

// Reads one item of a list: a value for the part `only`, or for each of the three once if that is -1. `texts` is where they stand,
// or empty for those that are not there.
@(private = "file")
item_read :: proc "contextless" (c: ^Sheets, step: Step, s: ^Sizes, only: int) -> (values: [3]Decl, texts: [3]Span, ok: bool) {
	values = RULE_PLAIN
	r := Reader{c, step.from, step.to}
	pieces: [PIECES_MOST]Piece
	for {
		t := next_solid(&r)
		if t.kind == .End {
			return values, texts, only < 0 || texts[only].count > 0
		}
		if t.kind == .Function {
			block_skip(&r)
		}
		if count := pieces_read(c, int(t.at), r.at, s, &pieces) or_return; count != 1 {
			return
		}
		part := -1
		for p, i in PARTS {
			if d := pieces[0].d; (only < 0 || i == only) && texts[i].count == 0 && rule_fits(p, &d) {
				part, values[i], texts[i] = i, d, span(int(t.at), r.at)
				break
			}
		}
		if part < 0 {
			return
		}
	}
}

// Reads a list, and adds one for each property that is set. Each has all repeats in it.
@(private)
rule_list_read :: proc "contextless" (c: ^Sheets, property: Property, short: Short, from, to: int, s: ^Sizes) -> bool {
	only := -1
	#partial switch short {
	case .None: _, only = gap_part(Others(int(property) - P_OTHERS), .Rule_Style, 3)
	case .Both_Styles, .Both_Widths, .Both_Colors: only = int(short) - int(Short.Both_Styles)
	}
	check := Walk{r = {c, from, to}}
	loop: for {
		step := step_next(&check)
		#partial switch step.kind {
		case .Bad: return false
		case .Item: _, _ = item_read(c, step, s, only) or_return
		case .End: break loop
		}
	}
	lists: [3]Span
	for &list, part in lists {
		if only >= 0 {
			list = span(from, to) if part == only else {}
			continue
		}
		at := c.used
		w := Walk{r = {c, from, to}}
		opened := true
		make: for {
			step := step_next(&w)
			if step.kind == .Item || step.kind == .Repeat {
				keep(c, "" if opened else ", ")
				opened = step.kind == .Repeat
			}
			#partial switch step.kind {
			case .Item:
				_, texts := item_read(c, step, s, only) or_return
				anyway := [3]string{"none", "medium", "currentcolor"}
				keep(c, text_of(c, texts[part]) if texts[part].count > 0 else anyway[part])
			case .Repeat:
				keep(c, "repeat(")
				if step.count == 0 {
					keep(c, "auto")
				} else {
					number_keep(c, step.count)
				}
				keep(c, ", ")
			case .Close: keep(c, ")")
			case: break make
			}
		}
		list = span(at, c.used)
	}
	for list, part in lists {
		for axis in 0 ..< 2 {
			p := of_other(PARTS[part]) + Property(axis * 3)
			if list.count > 0 && (p == property if short == .None else gaps_cover(short, p)) {
				put(c, p, {kind = .Text, span = list})
			}
		}
	}
	return true
}

@(private = "file")
number_keep :: proc "contextless" (c: ^Sheets, value: int) {
	digits: [20]u8
	at := len(digits)
	for left := value; at > 0; {
		at -= 1
		digits[at] = '0' + u8(left % 10)
		left /= 10
		if left == 0 {
			break
		}
	}
	keep(c, string(digits[at:]))
}

// -- In a style --

// Only what can be seen is kept: as long as there is no style, nothing is.
@(private)
gap_put :: proc "contextless" (c: ^Sheets, s: ^Style, p: Others, d: ^Decl, sizes: ^Sizes) {
	if is_rule_inset(of_other(p)) {
		inset_put(c, s, p, {kind = .Auto} if d.kind == .Word else length_make(c, d, sizes))
		return
	}
	axis, part := gap_part(p, .Rule_Style, 3)
	if s.rare == 0 && (part != 0 || d.kind == .Word && d.word == .None) {
		return
	}
	r, ok := rare_make(c, s)
	if !ok {
		return
	}
	rule := &r.rules[axis]
	if part == 0 {
		rule^ = {width = 3 * c.zoom * s.zoom, color = s.color[.Color], style = .None}
		r.rule_lists[axis] = {}
	}
	r.rule_lists[axis][part] = d.span if d.kind == .Text else {}
	if d.kind == .Text {
		return
	}
	switch part {
	case 0: rule.style = d.word
	case 1: rule.width = line_width(max(in_pixels(c, d.number, d.unit, sizes), 0))
	case 2: rule.color = d.color if d.kind == .Color else s.color[.Color]
	}
}

@(private = "file")
inset_put :: proc "contextless" (c: ^Sheets, s: ^Style, p: Others, inset: Len) {
	if inset == {} && s.rare == 0 {
		return
	}
	if r, ok := rare_make(c, s); ok {
		axis, part := gap_part(p, .Column_Inset_Cap_Start, 4)
		r.rule_insets[axis][part] = inset
	}
}

@(private)
gap_copy :: proc "contextless" (c: ^Sheets, s, from: ^Style, p: Others, by: f32) {
	have := rare_of(c, from)
	if is_rule_inset(of_other(p)) {
		axis, part := gap_part(p, .Column_Inset_Cap_Start, 4)
		inset_put(c, s, p, len_grown(have.rule_insets[axis][part], by))
		return
	}
	axis, part := gap_part(p, .Rule_Style, 3)
	o := have.rules[axis] if from.rare != 0 else {width = 3 * c.zoom * from.zoom, color = s.color[.Color]}
	list := have.rule_lists[axis][part]
	if s.rare == 0 && (part != 0 || list.count == 0 && (o.style == .None || o.style == .None_Such)) {
		return
	}
	r, ok := rare_make(c, s)
	if !ok {
		return
	}
	rule := &r.rules[axis]
	switch part {
	case 0:
		rule^ = {3 * c.zoom * s.zoom, 0, s.color[.Color], o.style}
		r.rule_lists[axis] = {}
	case 1: rule.width = o.width * by
	case 2: rule.color = o.color
	}
	r.rule_lists[axis][part] = list
}

// Whether there are lines between columns, or between rows if `axis` is 1
rule_shows :: proc "contextless" (r: ^Rare, axis: int) -> bool {
	style := r.rules[axis].style
	return r.rule_lists[axis][0].count > 0 || style != .None && style != .None_Such && style != .Hidden
}

// Reads all lines of an axis, for rule_at. Returns false if there are none.
rules_open :: proc "contextless" (c: ^Sheets, s: ^Style, axis: int, into: ^Rule_Lists) -> bool {
	r := rare_of(c, s)
	if s.rare == 0 || !rule_shows(r, axis) {
		return false
	}
	rule := &r.rules[axis]
	for &list, part in into {
		list.lead, list.auto, list.trail = 0, 1, 0
		list.values[0] = u32(rule.style) if part == 0 else transmute(u32)rule.width if part == 1 else rule.color
		if text := r.rule_lists[axis][part]; text.count > 0 {
			sizes := sizes_of(c, s)
			list_open(c, s, text, part, &sizes, &list)
		}
	}
	return true
}

@(private = "file")
list_open :: proc "contextless" (c: ^Sheets, s: ^Style, text: Span, part: int, sizes: ^Sizes, list: ^Rule_List) {
	w := Walk{r = {c, int(text.at), int(text.at + text.count)}}
	count, opened, times := 0, 0, 1
	auto_from, auto_to := -1, -1
	loop: for {
		step := step_next(&w)
		#partial switch step.kind {
		case .Item:
			values, _, ok := item_read(c, step, sizes, part)
			if !ok || count == RULES_MOST {
				break
			}
			d := &values[part]
			switch part {
			case 0: list.values[count] = u32(d.word)
			case 1: list.values[count] = transmute(u32)line_width(max(in_pixels(c, d.number, d.unit, sizes), 0))
			case 2: list.values[count] = d.color if d.kind == .Color else s.color[.Color]
			}
			count += 1
		case .Repeat:
			opened, times = count, step.count
		case .Close:
			if times == 0 {
				auto_from, auto_to = opened, count
				break
			}
			for size := count - opened; times > 1 && count + size <= RULES_MOST && size > 0; times -= 1 {
				copy(list.values[count:], list.values[opened:][:size])
				count += size
			}
		case: break loop
		}
	}
	if count == 0 {
		return
	}
	if auto_to > auto_from {
		list.lead, list.auto, list.trail = auto_from, auto_to - auto_from, count - auto_to
	} else {
		list.auto = count
	}
}

// The line of one of `count` gaps. https://drafts.csswg.org/css-gaps-1/#assign-gap-decoration-values
rule_at :: proc "contextless" (lists: ^Rule_Lists, index, count: int) -> Outline {
	one :: proc "contextless" (l: ^Rule_List, index, count: int) -> u32 {
		switch {
		case index < l.lead: return l.values[index]
		case index >= count - l.trail: return l.values[l.lead + l.auto + index - max(count - l.trail, l.lead)] // the first ones, if there are too many
		}
		return l.values[l.lead + (index - l.lead) % l.auto]
	}
	return {
		style = Word(one(&lists[0], index, count)),
		width = transmute(f32)one(&lists[1], index, count),
		color = one(&lists[2], index, count),
	}
}

// Whether a line of these can be seen
rule_is_seen :: proc "contextless" (rule: ^Outline) -> bool {
	return rule.width > 0 && rule.color >> 24 != 0 && rule.style != .None && rule.style != .None_Such && rule.style != .Hidden
}
