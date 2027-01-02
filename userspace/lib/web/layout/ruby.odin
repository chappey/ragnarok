package layout

import "lib:text/utf8"
import "lib:web/css"
import "lib:web/html"

/*
Annotations over or under a text. https://www.w3.org/TR/css-ruby-1/

ruby_make finds the parts of each <ruby> once its boxes are there: bases, and annotations with the base that each is for. All that is
in a part knows it by Item.part, the number of the item that it begins with. A line is filled as if there were no annotations, but for
the room that one needs if it is wider than its base: when all of it is in the line, note_end puts it to its base. In lines that run
both ways, notes_order does that once more when they are in order.

Our choices: an annotation has one line, nothing is spread out in lines that run both ways, and `ruby-overhang: auto` is as `spaces`.
*/

@(private = "file")
RUBY_DEPTH :: 8 // our choice: elements of rubies in each other. What is deeper is like any other
@(private = "file")
BASES_MOST :: 32 // our choice: beside each other, with annotations of their own
@(private = "file")
PENS_MOST :: 32 // our choice: parts of a line whose places are known. The first ones go
@(private)
NOTES_MOST :: 64 // our choice: in a line that runs both ways or is justified
@(private = "file")
GAPS_MOST :: 64 // our choice: in a base or an annotation that is spread out. One with more stays in the middle

// -- The parts --

@(private = "file")
Around :: struct {
	item:  u32, // the Open, or that around the ruby if it is `bared`
	outer: u32, // Ruby: the part that it is in, or 0
	bared: bool, // Ruby: nobody wrote it, but there are parts of one. It goes on as long as they do
	role:  css.Ruby_Role,
	part:  u32, // that what comes next is in, or 0 if that begins one
	bases: [BASES_MOST]u32, // Ruby: those that the next annotations are for
	base_count: int,
	note_count: int, // for them, since the last <rtc>
	noted: bool, // there are some, so another base begins anew
	bare:  bool, // Notes: all in it is an annotation without an element
}

@(private = "file")
role_of :: #force_inline proc "contextless" (l: ^Layout, item: ^Item) -> css.Ruby_Role {
	return l.c.styles[item.style].ruby if item.kind == .Open else .None
}

// Whether something has to be in a ruby
@(private = "file")
is_ruby_part :: #force_inline proc "contextless" (role: css.Ruby_Role) -> bool {
	return role != .None && role != .Ruby
}

// Finds the parts of the rubies in a Lines. https://www.w3.org/TR/css-ruby-1/#box-fixup https://www.w3.org/TR/css-ruby-1/#pairing
@(private)
ruby_make :: proc "contextless" (l: ^Layout, box: u32) {
	b := &l.boxes[box]
	open: [RUBY_DEPTH]Around
	depth := 0
	above := u32(0)
	for number := b.item; number != 0; number = l.items[number].next {
		item := &l.items[number]
		in_it := &open[depth - 1] if depth > 0 else nil
		if item.kind == .Close {
			item.part = l.items[above].part
			if in_it != nil && in_it.bared && in_it.item == above {
				depth -= 1
				in_it = &open[depth - 1] if depth > 0 else nil
			}
			if in_it != nil && in_it.item == above {
				depth -= 1
				if in_it.role == .Notes && in_it.bare && in_it.note_count == 1 && depth > 0 { // https://www.w3.org/TR/css-ruby-1/#span
					l.items[in_it.part].spans, l.items[in_it.part].base = true, open[depth - 1].bases[0] if open[depth - 1].base_count > 0 else 0
				}
				if depth > 0 && in_it.role != .Ruby && (open[depth - 1].role == .Ruby || open[depth - 1].role == .Notes) {
					open[depth - 1].part = 0
				}
			}
			if in_it != nil && in_it.role == .Ruby && role_of(l, &l.items[above]) == .Bases {
				in_it.noted = true
			}
			above = item.above
			continue
		}
		role := role_of(l, item)
		if in_it != nil && in_it.bared && in_it.item == above && !is_ruby_part(role) && item.kind != .Out && item.kind != .Float &&
		   !(item.kind == .Text && is_blank(item.text) && is_ruby_part(role_of(l, &l.items[item.next]))) {
			depth -= 1
			in_it = &open[depth - 1] if depth > 0 else nil
		}
		if is_ruby_part(role) && depth < len(open) && !(in_it != nil && (in_it.role == .Ruby && (role == .Base || above == in_it.item) || in_it.role == .Notes && role == .Note)) {
			outer := part_of(l, open[:depth], number)
			outer = outer if outer != number else item.outer // it may be in an annotation or a base without an element
			item.base, item.notes, item.outer = 0, false, 0
			open[depth] = {item = above, role = .Ruby, outer = outer, bared = true}
			depth += 1
			in_it = &open[depth - 1]
		}
		made := Around{item = number, role = role, bare = true}
		switch role {
		case .Ruby:
			item.part = part_of(l, open[:depth], number)
			made.outer = item.part
		case .Base:
			if in_it == nil || in_it.role != .Ruby {
				role = .None
				break
			}
			base_add(l, in_it, number)
			made.part = number
		case .Bases:
			if in_it == nil || in_it.role != .Ruby {
				role = .None
				break
			}
			item.part, in_it.part = in_it.outer, 0
			in_it.noted = true // each one begins anew
			above = number
			continue
		case .Notes:
			if in_it == nil || in_it.role != .Ruby {
				role = .None
				break
			}
			item.part, in_it.part = in_it.outer, 0
			in_it.noted, in_it.note_count = true, 0
		case .Note:
			if in_it != nil && in_it.role == .Notes {
				in_it.bare = false
				note_add(l, open[:depth], number)
			} else if in_it != nil && in_it.role == .Ruby {
				note_add(l, open[:depth], number)
			} else {
				role = .None
				break
			}
			made.part = number
			b.noted = true
		case .None:
		}
		if role == .None {
			item.part = part_of(l, open[:depth], number)
			b.noted ||= item.notes
		} else if depth < len(open) {
			open[depth] = made
			depth += 1
		}
		if item.kind == .Open {
			above = number
		}
	}
}

@(private = "file")
base_add :: proc "contextless" (l: ^Layout, ruby: ^Around, number: u32) {
	if ruby.noted {
		ruby.noted, ruby.base_count, ruby.note_count = false, 0, 0
	}
	if ruby.base_count < len(ruby.bases) {
		ruby.bases[ruby.base_count] = number
		ruby.base_count += 1
	}
	item := &l.items[number]
	item.part, item.outer, item.base = number, ruby.outer, ruby.bases[0]
	ruby.part = number
}

@(private = "file")
note_add :: proc "contextless" (l: ^Layout, open: []Around, number: u32) {
	notes := &open[len(open) - 1]
	ruby := &open[len(open) - 2] if notes.role == .Notes && len(open) > 1 else notes
	item := &l.items[number]
	item.part, item.outer, item.notes = number, ruby.outer, true
	item.base = ruby.bases[notes.note_count] if notes.note_count < ruby.base_count else 0
	notes.note_count += 1
	notes.part = number if notes.role == .Notes else 0
	ruby.noted = true
}

// The part that an item is in that has no role itself. It can begin one without an element of its own.
@(private = "file")
part_of :: proc "contextless" (l: ^Layout, open: []Around, number: u32) -> u32 {
	if len(open) == 0 {
		return 0
	}
	in_it := &open[len(open) - 1]
	item := &l.items[number]
	if in_it.part != 0 {
		return in_it.part
	}
	outer := in_it.outer if in_it.role == .Ruby else l.items[in_it.item].part
	#partial switch item.kind {
	case .Float, .Out, .Chance: return outer
	}
	if in_it.role == .Notes {
		note_add(l, open, number)
		return number
	}
	next := &l.items[item.next]
	if item.kind == .Text && is_blank(item.text) && (item.next == 0 || next.kind == .Close || is_ruby_part(role_of(l, next))) { // https://www.w3.org/TR/css-ruby-1/#white-space: no annotation is for it
		item.outer = outer
		return number
	}
	base_add(l, in_it, number)
	return number
}

@(private = "file")
is_blank :: proc "contextless" (text: string) -> bool {
	for c in transmute([]u8)text {
		if !html.is_space(c) {
			return false
		}
	}
	return true
}

@(private = "file")
role_at :: proc "contextless" (l: ^Layout, id: Id) -> css.Ruby_Role {
	user := l.d.nodes[id].user
	return l.c.styles[user].ruby if user != 0 else .None
}

// What stands beside a node, without what shows nothing
@(private = "file")
node_beside :: proc "contextless" (l: ^Layout, id: Id, back: bool) -> (at: Id) {
	at = l.d.nodes[id].before if back else l.d.nodes[id].next
	for steps := 0; at != 0 && steps < 8; steps += 1 {
		n := &l.d.nodes[at]
		#partial switch n.kind {
		case .Element:
			if n.user != 0 && l.c.styles[n.user].word[.Display] != .None {
				return
			}
		case .Text:
			if !is_blank(html.text_of(l.d, n.text)) {
				return
			}
		}
		at = n.before if back else n.next
	}
	return
}

// Whether a blank text stands between parts of a ruby, so that it is in one even if nobody wrote that
@(private)
is_between_parts :: proc "contextless" (l: ^Layout, id: Id) -> bool {
	if l.d.nodes[id].kind != .Text || !is_blank(html.text_of(l.d, l.d.nodes[id].text)) { // generated content has the node of its element
		return false
	}
	return is_ruby_part(role_at(l, node_beside(l, id, true))) && is_ruby_part(role_at(l, node_beside(l, id, false)))
}

// Whether a text in a ruby is only there to make the page easier to read: at its ends, and beside annotations.
// https://www.w3.org/TR/css-ruby-1/#white-space
@(private)
is_ruby_blank :: proc "contextless" (l: ^Layout, id: Id, s: ^css.Style) -> bool {
	n := &l.d.nodes[id]
	parent := role_at(l, n.parent)
	if parent != .Ruby && parent != .Notes && !l.has_notes || n.before == 0 && n.next == 0 {
		return false
	}
	if white := s.word[.White_Space]; white != .Normal && white != .Nowrap {
		return false
	}
	before, after := node_beside(l, id, true), node_beside(l, id, false)
	if before != 0 && after != 0 {
		first, second := role_at(l, before), role_at(l, after)
		if parent != .Ruby && parent != .Notes && !(is_ruby_part(first) && is_ruby_part(second)) {
			return false
		}
		if second != .Note && second != .Notes && (parent != .Notes || first != .Note) { // between bases, or behind the annotations of some
			return false
		}
	} else if parent != .Ruby && parent != .Notes {
		return false
	}
	return is_blank(html.text_of(l.d, n.text))
}

// -- Where they are in a line --

// A line as far as there are parts in it, while it is filled or its width is found. There is only one, in Layout, as it would take much
// of the stack: the boxes in a line are done before it begins.
@(private)
Pens :: struct {
	parts: [PENS_MOST]Pen,
	count: int,
	notes: [RUBY_DEPTH / 2]Note, // that are not at their end
	depth: int,
	noted: f32, // where the last annotation that is at its place ends
	blank: Pen, // the spaces at the end of the last text, in the part `head`
	bare:  bool, // there is only an annotation without a base in the line: as it stands over nothing, the line still begins behind it
	spreads: [PENS_MOST]Spread,
	spread_count: int,
	owes:  bool, // the line could be broken behind the base, so it can be broken behind the annotation
}

@(private = "file")
Pen :: struct {
	head: u32,
	from, to: f32,
	room: f32, // how wide the spaces are right before it, outside of its ruby
}

// A base or an annotation that has more room than it needs, and stands in the middle of that until the line is done
@(private = "file")
Spread :: struct {
	note:  u32,
	based: bool, // it is the base of that
	spare: f32,
	before: f32, // how much of that is in front of it
}

@(private = "file")
Note :: struct {
	head: u32,
	x, word: f32, // where the pen was, and lines_widths.word
	first: bool, // nothing is before it in the line
}

// How an annotation stands with its base
@(private)
Fit :: struct {
	from, to: f32, // the base as it was
	before, after: f32, // the room that is made at its ends
	start: f32, // of the annotation
	wide:  f32,
}

@(private)
pens_clear :: #force_inline proc "contextless" (p: ^Pens) {
	p.count, p.depth, p.noted, p.blank, p.bare, p.owes, p.spread_count = 0, 0, 0, {}, false, false, 0
}

// Whether a part is another one or is in that
@(private)
is_part_in :: proc "contextless" (l: ^Layout, part, outer: u32) -> bool {
	at := part
	for steps := 0; at != 0 && steps < RUBY_DEPTH * 2; steps += 1 {
		if at == outer {
			return true
		}
		at = l.items[at].outer
	}
	return false
}

// The outermost annotation that a part is in and that is not in `within`, or 0
@(private)
note_of :: proc "contextless" (l: ^Layout, part: u32, within := u32(0)) -> (note: u32) {
	at := part
	for steps := 0; at != 0 && at != within && steps < RUBY_DEPTH * 2; steps += 1 {
		note = at if l.items[at].notes else note
		at = l.items[at].outer
	}
	return
}

// Whether something is in what an annotation is for. `noted`: or in another annotation of that
@(private = "file")
is_under :: proc "contextless" (l: ^Layout, part, note: u32, noted: bool) -> bool {
	n := &l.items[note]
	if n.base == 0 || part == 0 {
		return false
	}
	first := l.items[n.base].base // of those that are beside each other
	at := part
	for steps := 0; at != 0 && at != note && steps < RUBY_DEPTH * 2; steps += 1 {
		p := &l.items[at]
		switch {
		case !p.notes: if at == n.base || n.spans && p.base == first {
				return true
			}
		case noted && p.base != 0: if p.base == n.base || (n.spans || p.spans) && l.items[p.base].base == first {
				return true
			}
		}
		at = p.outer
	}
	return false
}

// Whether something is in a base beside that of an annotation
@(private = "file")
is_beside :: proc "contextless" (l: ^Layout, part, note: u32) -> bool {
	base := l.items[note].base
	if base == 0 {
		return false
	}
	at := part
	for steps := 0; at != 0 && !l.items[at].notes && steps < RUBY_DEPTH * 2; steps += 1 {
		if l.items[at].base == l.items[base].base {
			return true
		}
		at = l.items[at].outer
	}
	return false
}

// Whether an annotation says the same as its base, so that there is no need to see it.
// https://www.w3.org/TR/css-ruby-1/#autohide
@(private = "file")
is_same_as_base :: proc "contextless" (l: ^Layout, note: u32) -> bool {
	// The next text of a part from an item on
	next_text :: proc "contextless" (l: ^Layout, number, part: u32) -> u32 {
		for at := number; at != 0 && is_part_in(l, l.items[at].part, part); at = l.items[at].next {
			if l.items[at].kind == .Atom {
				return 0
			}
			if l.items[at].kind == .Text && l.items[at].text != "" {
				return at
			}
		}
		return 0
	}
	n := &l.items[note]
	if n.base == 0 || n.spans || l.c.styles[n.style].ruby != .Note {
		return false
	}
	one, other := next_text(l, note, note), next_text(l, n.base, n.base)
	if one == 0 || other == 0 || l.items[one].text != l.items[other].text {
		return false
	}
	return next_text(l, l.items[one].next, note) == 0 && next_text(l, l.items[other].next, n.base) == 0
}

// An item is in the line, from one place to another.
@(private)
pens_grow :: proc "contextless" (l: ^Layout, p: ^Pens, item: ^Item, from, to: f32) {
	blank := p.blank
	defer p.blank = blank
	if p.depth == 0 && item.kind == .Text {
		s := &l.c.styles[item.style]
		at, part := len(item.text), f32(0)
		for at > 0 && part == 0 {
			c, last := char_last(item.text[:at])
			wide, is_whole := empty_part(l, s, c, true)
			if !is_whole {
				part = wide
				break
			}
			at = last
		}
		wide := part
		for i := at; i < len(item.text); {
			next := i
			if char_next(item.text, &next) == '\t' { // the line says how wide it is
				wide = to - from - l.measure(l.user_ptr, s, item.text[:at]) + part
				break
			}
			wide += l.measure(l.user_ptr, s, item.text[i:next])
			i = next
		}
		blank = {item.part, max(to - wide, from), to, 0}
	}
	at := item.part
	for steps := 0; at != 0 && steps < RUBY_DEPTH * 2; steps += 1 {
		if l.items[at].notes {
			return // it takes no room where it stands
		}
		known := false
		for &pen in p.parts[:p.count] {
			if pen.head == at {
				pen.to, known = max(pen.to, to), true
				break
			}
		}
		if !known {
			if p.count == len(p.parts) {
				copy(p.parts[:], p.parts[1:])
				p.count -= 1
			}
			has_room := p.blank.head == l.items[at].outer && abs(p.blank.to - from) < 0.01
			p.parts[p.count] = {at, from, to, clamp(from - max(p.blank.from, p.noted), 0, from) if has_room else 0}
			p.count += 1
		}
		at = l.items[at].outer
	}
}

// Where the base of an annotation is, or `x` if it is empty or in another line
@(private)
base_place :: proc "contextless" (l: ^Layout, p: ^Pens, note: u32, x: f32) -> (from, to, room: f32, ok: bool) {
	n := &l.items[note]
	from, to = x, x
	if n.base == 0 {
		return
	}
	for pen in p.parts[:p.count] {
		if !l.items[pen.head].notes && (pen.head == n.base || n.spans && l.items[pen.head].base == l.items[n.base].base) {
			if !ok || pen.from < from {
				from, room = pen.from, pen.room
			}
			to = max(to, pen.to) if ok else pen.to
			ok = true
		}
	}
	return
}

// Where an annotation begins that is not in the line yet. The space at the end of its base is gone.
@(private)
note_begin :: proc "contextless" (p: ^Pens, note: u32, x, word: f32, first: bool) {
	if p.depth < len(p.notes) {
		p.notes[p.depth] = {note, x, word, first}
		p.depth += 1
	}
	for &pen in p.parts[:p.count] {
		pen.to = max(min(pen.to, x), pen.from)
	}
}

// How much of a sign is empty at the side of a ruby that it stands before or behind, and whether all of it is.
// https://www.w3.org/TR/css-ruby-1/#ruby-overhang https://www.w3.org/TR/css-text-4/#text-spacing-classes
@(private = "file")
empty_part :: proc "contextless" (l: ^Layout, s: ^css.Style, c: rune, before: bool) -> (wide: f32, is_whole: bool) {
	switch c {
	case '\t': return tab_wide(l, s, s, 0), true // our choice: as if it began where a tab ends
	case '\n', 0x3000: is_whole = true
	case 0x30FB, 0xB7: return s.size / 4, false
	case 0x3001, 0x3002, 0xFF0C, 0xFF0E: return s.size / 2 if before else 0, false
	case 0x3008 ..= 0x3011, 0x3014 ..= 0x301B, 0x301D ..= 0x301F, 0xFF08, 0xFF09, 0xFF3B, 0xFF3D, 0xFF5B, 0xFF5D, 0xFF5F, 0xFF60:
		return s.size / 2 if is_opening(c) != before else 0, false
	case: is_whole = is_space(c)
	}
	if is_whole && c != '\n' {
		text, size := utf8.encode_rune(c)
		wide = l.measure(l.user_ptr, s, string(text[:size]))
	}
	return
}

// How wide the spaces are that a line goes on with behind an annotation, right behind its ruby
@(private = "file")
blank_behind :: proc "contextless" (l: ^Layout, note, next: u32) -> (wide: f32) {
	for number := next; number != 0; number = l.items[number].next {
		item := &l.items[number]
		#partial switch item.kind {
		case .Open, .Close:
			if edge, margin := item_edges(l, item, 0); edge != 0 || margin != 0 {
				return 0
			}
		case .Text:
			if item.text == "" {
				continue
			}
			if item.part != l.items[note].outer {
				return 0
			}
			for at := 0; at < len(item.text); {
				more, is_whole := empty_part(l, &l.c.styles[item.style], char_next(item.text, &at), false)
				wide += more
				if !is_whole {
					return
				}
			}
			for after := item.next; l.items[after].kind == .Close || after == 0; after = l.items[after].next {
				if after == 0 { // these are gone at the end of the line
					return wide if wrap_of(&l.c.styles[item.style]).keeps else 0
				}
			}
			return
		case: return 0
		}
	}
	return 0
}

// Finds the place of an annotation that began at `x`. It can be over the spaces beside its ruby, but not over another one.
// https://www.w3.org/TR/css-ruby-1/#ruby-layout https://www.w3.org/TR/css-ruby-1/#ruby-overhang
@(private)
note_fit :: proc "contextless" (l: ^Layout, p: ^Pens, note, next: u32, x, wide: f32, turned: bool) -> (fit: Fit) {
	left, right: f32
	fit.from, fit.to, left, _ = base_place(l, p, note, x)
	if turned { // our choice: nor over spaces there
		left = 0
	} else if wide > fit.to - fit.from && abs(fit.to - x) < 0.01 {
		right = blank_behind(l, note, next)
	}
	fit_find(align_of(l, note, wide > fit.to - fit.from), &fit, wide, left, right, false)
	return
}

@(private = "file")
align_of :: proc "contextless" (l: ^Layout, note: u32, based: bool) -> css.Word {
	n := &l.items[note]
	return l.c.styles[l.items[n.base].style if based && n.base != 0 else n.style].word[.Ruby_Align]
}

@(private = "file")
fit_find :: proc "contextless" (align: css.Word, fit: ^Fit, wide, left, right: f32, back: bool) {
	fit.wide = wide
	more := wide - (fit.to - fit.from)
	before := more / 2 // or how far in it begins, if it is less than 0
	if align == .Start {
		before = more if back else 0
	}
	if more <= 0 {
		fit.start = fit.from - before
		return
	}
	over := min(before, left)
	fit.before = before - over
	fit.after = max(more - before - right, 0)
	fit.start = fit.from - over
}

// Goes on behind the annotation that was the last one of `notes`. Its room is that of the base now.
@(private)
note_leave :: proc "contextless" (p: ^Pens, fit: Fit) {
	more := fit.before + fit.after
	p.bare = p.notes[p.depth].first && fit.from == fit.to
	for &pen in p.parts[:p.count] {
		if pen.from >= fit.to - 0.01 && pen.to > fit.to + 0.01 {
			pen.from += more
			pen.to += more
		} else if pen.to >= fit.to - 0.01 {
			pen.to += more
		}
	}
	p.noted = max(p.noted, fit.start + fit.wide)
}

// Whether an annotation follows that is not in `own`, before anything else
@(private)
is_noted_next :: proc "contextless" (l: ^Layout, first, own: u32) -> bool {
	for number := first; number != 0; number = l.items[number].next {
		next := &l.items[number]
		if note := note_of(l, next.part); note != 0 && note != own {
			return true
		}
		if next.kind == .Open && role_of(l, next) == .Notes {
			continue
		}
		if next.kind != .Close {
			return false
		}
	}
	return false
}

// Moves what is in a line, so that an annotation gets its place. `x`: where it begins until now
@(private = "file")
note_shift :: proc "contextless" (l: ^Layout, line: ^Line, note: u32, fit: Fit, x: f32) {
	more := fit.before + fit.after
	above := l.items[note].above
	for &frag in l.frags[line.first:l.frag_count] {
		is_open := frag.kind == .Back && frag.w < 0
		switch {
		case is_part_in(l, frag.part, note): frag.x += fit.start - x
		case is_open || more == 0:
		case is_under(l, frag.part, note, true): frag.x += fit.before
		case frag.x + frag.w / 2 >= fit.to: frag.x += more
		case frag.kind == .Back && frag.x + frag.w >= fit.to - 0.01: frag.w += more // it is around the base
		}
	}
	if above != 0 && role_of(l, &l.items[above]) == .Notes { // the box of that goes around its annotations
		for &frag in l.frags[line.first:l.frag_count] {
			if frag.kind == .Back && frag.above == above {
				from, to := fit.start, fit.start + fit.wide
				if frag.w >= 0 {
					from, to = min(from, frag.x), max(to, frag.x + frag.w)
				}
				frag.x, frag.w = from, to - from
			}
		}
	}
}

// An annotation is in the line as a whole. https://www.w3.org/TR/css-ruby-1/#ruby-layout
@(private)
note_end :: proc "contextless" (l: ^Layout, box: u32, line: ^Line, fit: Fit, x: f32, next: u32) {
	note := line.notes[line.depth - 1].head
	line.depth -= 1
	n := &l.items[note]
	// How high it stands: right over its base with all annotations that has so far, or right under them
	outer := n.above
	side := l.c.styles[l.items[outer].style].word[.Ruby_Position] if outer != 0 else style(l, box).word[.Ruby_Position]
	is_box := outer != 0 && role_of(l, &l.items[outer]) == .Notes
	outer = l.items[outer].above if is_box else outer
	up, apart := raised(l, line, box, outer)
	top, bottom := letters_reach(l, line, &l.c.styles[l.items[outer].style] if outer != 0 else style(l, box))
	top, bottom = up + top, up - bottom
	own_top, own_bottom := f32(-1e9), f32(1e9)
	has_text, has_box := false, false
	frags := l.frags[line.first:l.frag_count]
	for &frag in frags {
		if frag.kind == .Back || frag.apart != apart {
			continue
		}
		if is_part_in(l, frag.part, note) {
			has_line := frag.box == 0 || l.boxes[frag.box].last_line >= 0
			has_text ||= has_line
			has_box ||= !has_line
			over, below := marked_reach(l, &frag)
			own_top, own_bottom = max(own_top, over), min(own_bottom, below)
		} else if is_under(l, frag.part, note, false) { // the marks at it stand on the other side of the annotation
			top, bottom = max(top, frag.y), min(bottom, frag.y - frag.h)
		} else if is_beside(l, frag.part, note) { // those of one level are as high as each other
			top, bottom = max(top, frag.y), min(bottom, frag.y - frag.h)
		} else if is_under(l, frag.part, note, true) {
			over, below := marked_reach(l, &frag)
			top, bottom = max(top, over), min(bottom, below)
		}
	}
	if own_top >= own_bottom {
		if n.kind == .Open && (has_text || !has_box) { // its line is at least as high as its letters would be. Our choice: not if there are only boxes without a line in it
			raise, _ := raised(l, line, box, note)
			over, below := letters_reach(l, line, &l.c.styles[n.style])
			own_top, own_bottom = max(own_top, raise + over), min(own_bottom, raise - below)
		}
		by := bottom - own_top if side == .Under else top - own_bottom
		for &frag in frags {
			if is_part_in(l, frag.part, note) {
				frag.y += by
			} else if is_box && frag.kind == .Back && frag.above == n.above {
				frag.y = own_top + by if frag.w < 0 else max(frag.y, own_top + by)
				frag.h = max(frag.h, own_top - own_bottom)
			}
		}
		for number := note; number != 0 && number != next; number = l.items[number].next { // the lines at its texts go with it
			if s := &l.c.styles[l.items[number].style]; l.items[number].kind == .Open && (s.look.lines != {} || s.lined != 0) {
				s.risen += by
			}
		}
		reach_grow(line, apart, own_top + by, -own_bottom - by)
		for &frag in frags { // https://www.w3.org/TR/css-text-decor-4/#text-emphasis-position-property: marks go around annotations
			if frag.kind != .Text || frag.apart != apart || !is_under(l, frag.part, note, false) {
				continue
			}
			s := &l.c.styles[frag.style]
			if s.emphasis.shape == .None || css.emphasis_is_under(s) != (side == .Under) {
				continue
			}
			frag.marked = max(frag.marked, frag.y - frag.h - own_bottom - by if side == .Under else own_top + by - frag.y)
			marks_grow(l, line, s, frag.text, frag.y + frag.marked, frag.y - frag.h - frag.marked, apart)
		}
	}
	if is_same_as_base(l, note) {
		for &frag in frags {
			if frag.kind == .Text && is_part_in(l, frag.part, note) {
				frag.text = ""
			}
		}
	}
	note_shift(l, line, note, fit, x)
	spread_note(l, line.pens, note, fit)
	note_leave(line.pens, fit)
	line.x, line.blanks = x + fit.before + fit.after, {}
}

// Remembers that a base or an annotation has room to be spread out in.
@(private = "file")
spread_note :: proc "contextless" (l: ^Layout, p: ^Pens, note: u32, fit: Fit) {
	more := fit.wide - (fit.to - fit.from)
	based := more > 0
	spare := fit.before + fit.after if based else -more
	if align := align_of(l, note, based); spare < 0.01 || align != .Space_Around && align != .Space_Between || based && l.items[note].base == 0 {
		return
	}
	if based {
		for &one in p.spreads[:p.spread_count] {
			if one.based && l.items[one.note].base == l.items[note].base && l.items[one.note].spans == l.items[note].spans {
				one.spare += spare
				one.before += fit.before
				return
			}
		}
	}
	if p.spread_count < len(p.spreads) {
		p.spreads[p.spread_count] = {note, based, spare, fit.before if based else spare / 2}
		p.spread_count += 1
	}
}

// Shares the room of bases and annotations among their letters, once all of the line is in its place: at spaces, and beside letters that
// stand alone. https://www.w3.org/TR/css-ruby-1/#ruby-align-property
@(private)
spreads_put :: proc "contextless" (l: ^Layout, line: ^Line) {
	NEAR :: 0.01
	is_alone :: proc "contextless" (c: rune) -> bool {
		return is_space(c) || c == 0x3000 || is_east(c)
	}
	is_in :: proc "contextless" (l: ^Layout, one: Spread, part: u32) -> bool {
		return is_under(l, part, one.note, false) if one.based else is_part_in(l, part, one.note)
	}
	for one in line.spreads[:line.spread_count] {
		if one.note == 0 || one.spare < NEAR {
			continue
		}
		within := l.items[one.note].outer if one.based else one.note
		gaps: [GAPS_MOST]f32 // where they are
		count := 0
		last := rune(0) // the letter before
		is_full := false
		for &frag in l.frags[line.first:l.frag_count] {
			if frag.kind == .Back || !is_in(l, one, frag.part) || note_of(l, frag.part, within) != 0 {
				continue
			}
			if frag.kind != .Text || frag.text == "\t" {
				last = 0
				continue
			}
			for at := 0; at < len(frag.text); {
				from := at
				c := char_next(frag.text, &at)
				if hangs(c) || is_unseen(c) {
					continue
				}
				if last != 0 && (is_alone(c) || is_alone(last)) {
					if count == len(gaps) {
						is_full = true
						break
					}
					gaps[count] = frag.x + (l.measure(l.user_ptr, &l.c.styles[frag.style], frag.text[:from]) if from > 0 else 0)
					count += 1
				}
				last = c
			}
		}
		if count == 0 || is_full || l.frag_count + count > len(l.frags) {
			continue
		}
		align := align_of(l, one.note, one.based)
		each := one.spare / f32(count + 1 if align == .Space_Around else count)
		start := (each if align == .Space_Around else 0) / 2 - one.before
		before :: proc "contextless" (gaps: []f32, x: f32) -> (count: int) {
			for gap in gaps {
				count += int(gap <= x)
			}
			return
		}
		own := l.items[one.note].base if one.based else one.note
		for &frag in l.frags[line.first:l.frag_count] { // other annotations stay at the middle of their bases
			note := note_of(l, frag.part, within)
			if note == 0 || is_part_in(l, frag.part, one.note) && one.based || frag.kind == .Back && frag.w < 0 || !(is_under(l, frag.part, one.note, true) if one.based else is_part_in(l, frag.part, one.note)) {
				continue
			}
			from, to := f32(1e9), f32(-1e9)
			for other in l.frags[line.first:l.frag_count] {
				if other.kind != .Back && is_under(l, other.part, note, false) {
					from, to = min(from, other.x), max(to, other.x + other.w)
				}
			}
			if from <= to {
				by := start + each * f32(before(gaps[:count], from + NEAR) + before(gaps[:count], to - NEAR)) / 2
				frag.x += by
				if frag.box != 0 {
					l.boxes[frag.box].x += by
				}
			}
		}
		for i := line.first; i < l.frag_count; i += 1 {
			frag := &l.frags[i]
			if !is_in(l, one, frag.part) || note_of(l, frag.part, within) != 0 || frag.kind == .Back && (frag.above == own || frag.w < 0) {
				continue
			}
			x, right := frag.x, frag.x + frag.w
			left := before(gaps[:count], x + NEAR)
			frag.x = x + start + each * f32(left)
			if frag.kind == .Back {
				frag.w = right + start + each * f32(before(gaps[:count], right - NEAR)) - frag.x
				continue
			}
			if frag.box != 0 {
				l.boxes[frag.box].x += frag.x - x
				continue
			}
			if left == count || gaps[left] >= right - NEAR || frag.text == "" {
				continue
			}
			// What is behind the first gap in it is a frag of its own, which is next
			cut := 0
			s := &l.c.styles[frag.style]
			for cut < len(frag.text) && x + (l.measure(l.user_ptr, s, frag.text[:cut]) if cut > 0 else 0) < gaps[left] - NEAR {
				char_next(frag.text, &cut)
			}
			if cut == 0 || cut >= len(frag.text) {
				continue
			}
			rest := frag^
			rest.text, rest.x, rest.w, rest.gap = frag.text[cut:], gaps[left], right - gaps[left], 255
			frag.text, frag.w = frag.text[:cut], gaps[left] - x
			l.frag_count += 1
			copy(l.frags[i + 2:l.frag_count], l.frags[i + 1:l.frag_count - 1])
			l.frags[i + 1] = rest
		}
	}
}

// An annotation in a line whose spaces get wider, and where its base was
@(private)
Follower :: struct {
	note:     u32,
	from, to: f32,
}

@(private = "file")
base_reach :: proc "contextless" (l: ^Layout, line: ^Line, note: u32) -> (from, to: f32) {
	from, to = 1e9, -1e9
	for &frag in l.frags[line.first:l.frag_count] {
		if frag.kind != .Back && is_under(l, frag.part, note, false) {
			from, to = min(from, frag.x), max(to, frag.x + frag.w)
		}
	}
	return
}

// Whether a base begins with a frag right behind the one beside it, so that a justified line can get wider there, as at a space. `last`: the
// part of the frag before, without annotations. Our choice: not between bases that have annotations between them in the page
@(private)
is_base_next :: proc "contextless" (l: ^Layout, last: u32, frag: ^Frag) -> bool {
	if last == 0 || frag.part == 0 || last == frag.part || frag.kind != .Picture && l.c.styles[frag.style].word[.Text_Justify] == .None {
		return false
	}
	one, other := &l.items[last], &l.items[frag.part]
	return one.base != 0 && one.base == other.base && !one.notes && !other.notes
}

// Before the spaces of a line get wider: finds its annotations, and takes back the room that was made for them at bases with spaces, as
// those get wide enough without it. Returns how much that is. Our choice: not `ok` if they do not, or if an annotation has no base here.
// https://www.w3.org/TR/css-ruby-1/#ruby-align-property
@(private)
notes_loosen :: proc "contextless" (l: ^Layout, line: ^Line, solid, spare: f32, notes: []Follower) -> (count: int, room: f32, ok: bool) {
	NEAR :: 0.01
	spaces: [PENS_MOST]int // in the base of each of line.spreads
	all := 0
	last := u32(0)
	for &frag in l.frags[line.first:l.frag_count] {
		if frag.kind == .Back && role_of(l, &l.items[frag.above]) == .Notes {
			return
		}
		if note := note_of(l, frag.part); note != 0 {
			known := false
			for one in notes[:count] {
				known ||= one.note == note
			}
			if known {
				continue
			}
			from, to := base_reach(l, line, note)
			if from > to || count == len(notes) {
				return
			}
			notes[count] = {note, from, to}
			count += 1
			continue
		}
		if is_base_next(l, last, &frag) {
			all += 1
			for one, i in line.spreads[:line.spread_count] {
				spaces[i] += int(one.based && is_under(l, last, one.note, false) && is_under(l, frag.part, one.note, false))
			}
		}
		last = frag.part
		if frag.kind != .Text || l.c.styles[frag.style].word[.Text_Justify] == .None {
			continue
		}
		if frag.text == "\t" {
			return
		}
		x := frag.x
		for at := 0; at < len(frag.text); {
			to, has_space := space_next(frag.text, at)
			x += l.measure(l.user_ptr, &l.c.styles[frag.style], frag.text[at:to])
			if !has_space || x > solid - NEAR {
				break
			}
			at = to
			all += 1
			for one, i in line.spreads[:line.spread_count] {
				spaces[i] += int(one.based && is_under(l, frag.part, one.note, false))
			}
		}
	}
	if all == 0 {
		return
	}
	for one, i in line.spreads[:line.spread_count] {
		room += one.spare if spaces[i] > 0 else 0
	}
	each := (spare + room) / f32(all)
	for one, i in line.spreads[:line.spread_count] {
		if spaces[i] > 0 && each * f32(spaces[i]) < one.spare - NEAR {
			return
		}
	}
	for &one, i in line.spreads[:line.spread_count] {
		if spaces[i] == 0 {
			continue
		}
		from, to := base_reach(l, line, one.note)
		for &frag in l.frags[line.first:l.frag_count] {
			switch {
			case note_of(l, frag.part) != 0: // see notes_follow
			case frag.kind == .Back && frag.w < 0:
				frag.x -= one.spare if frag.x >= to - NEAR else 0
			case is_under(l, frag.part, one.note, false): frag.x -= one.before
			case frag.x >= to - NEAR: frag.x -= one.spare
			case frag.kind == .Back && frag.x <= from + NEAR && frag.x + frag.w >= to - NEAR: frag.w -= one.spare
			}
		}
		// Now it is the annotation that has room
		one.based, one.spare, one.before = false, -one.spare, -one.spare / 2
		if align := align_of(l, one.note, false); align != .Space_Around && align != .Space_Between {
			one.note = 0
		}
	}
	return count, room, true
}

// Puts annotations to their bases again, once the spaces of their line are wider.
@(private)
notes_follow :: proc "contextless" (l: ^Layout, line: ^Line, notes: []Follower) {
	for one in notes {
		from, to := base_reach(l, line, one.note)
		more := (to - from) - (one.to - one.from)
		by := from - one.from
		if align_of(l, one.note, false) != .Start {
			by += more / 2
		}
		for &frag in l.frags[line.first:l.frag_count] {
			if is_part_in(l, frag.part, one.note) {
				frag.x += by
			}
		}
		for &spread in line.spreads[:line.spread_count] {
			if spread.note == one.note && !spread.based {
				spread.spare += more
				spread.before += more / 2
			}
		}
	}
}

// Puts the annotations of a line that runs both ways to their bases, once all in it is in order.
@(private)
notes_order :: proc "contextless" (l: ^Layout, box: u32, line: ^Line) {
	notes: [NOTES_MOST]u32
	count := 0
	frags := l.frags[line.first:l.frag_count]
	for &frag in frags {
		if frag.kind == .Back && role_of(l, &l.items[frag.above]) == .Notes {
			frag.w = -1
		}
		at := frag.part
		for steps := 0; at != 0 && steps < RUBY_DEPTH * 2; steps += 1 {
			if l.items[at].notes && count < len(notes) {
				place := 0 // as they are in the page
				for place < count && notes[place] < at {
					place += 1
				}
				if place == count || notes[place] != at {
					copy(notes[place + 1:count + 1], notes[place:count])
					notes[place] = at
					count += 1
				}
			}
			at = l.items[at].outer
		}
	}
	for note in notes[:count] {
		from, to := f32(1e9), f32(-1e9)
		for frag in frags {
			if is_part_in(l, frag.part, note) {
				from, to = min(from, frag.x), max(to, frag.x + frag.w)
			}
		}
		wide := to - from
		fit := Fit{from = 1e9, to = -1e9}
		for &frag in frags { // it takes no room there
			if is_part_in(l, frag.part, note) || frag.kind == .Back && frag.w < 0 {
				continue
			}
			if frag.x >= to - 0.01 {
				frag.x -= wide
			} else if frag.x + frag.w >= to - 0.01 {
				frag.w -= wide
			}
			if is_under(l, frag.part, note, false) {
				fit.from, fit.to = min(fit.from, frag.x), max(fit.to, frag.x + frag.w)
			}
		}
		if fit.from > fit.to {
			fit.from, fit.to = from, from
		}
		s := &l.c.styles[l.items[note].style]
		fit_find(align_of(l, note, wide > fit.to - fit.from), &fit, wide, 0, 0, from_right(s))
		note_shift(l, line, note, fit, from)
		line.x += fit.before + fit.after - wide
	}
}
