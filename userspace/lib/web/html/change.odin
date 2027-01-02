#+vet !unused-procedures
package html

import "base:intrinsics"

/*
Changes to a tree that was read: https://dom.spec.whatwg.org/#mutation-algorithms

Whether a change makes sense is for the caller to say, as lib:web/html only keeps the links right. A node that was taken out
stays as it is, and can be put back, until `tree_free`. Its place is not used again at once, as others may still name
it: what was painted, or what has the pointer. `places_reuse` says that they do not any more.
*/

// A node for whoever keeps it while the tree may change: `find` says whether it is still the same. Those that came with
// a page have the serial 0, so one of them can be found again when the same page is read once more, and no other.
Ref :: struct {
	id:     Id,
	serial: u16,
}

ref_of :: proc "contextless" (d: ^Document, id: Id) -> Ref {
	return {id, d.nodes[id].serial}
}

// Or 0 if it was freed
find :: proc "contextless" (d: ^Document, r: Ref) -> Id {
	if int(r.id) >= d.node_count || r.id == 0 {
		return 0
	}
	n := &d.nodes[r.id]
	return r.id if n.serial == r.serial && n.kind != .Free else 0
}

// A new node that is nowhere yet, or 0 if there is no room. A <template> comes with the Fragment for what is in it.
@(private)
node_new :: proc "contextless" (d: ^Document, n: Node) -> Id {
	holds := n.kind == .Element && n.tag == .Template && n.space == .None
	id := place_take(d)
	content := place_take(d) if holds && id != 0 else 0
	if id == 0 || holds && content == 0 {
		d.cut = true
		if id != 0 {
			d.nodes[id].next, d.free = d.free, id
		}
		return 0
	}
	put :: proc "contextless" (d: ^Document, id: Id, n: Node) {
		serial := d.nodes[id].serial
		d.nodes[id] = n
		d.nodes[id].serial = serial
	}
	put(d, id, n)
	d.has_base |= n.kind == .Element && n.tag == .Base
	if n.kind == .Instruction {
		mark_note(d, id)
	}
	if holds {
		put(d, content, {kind = .Fragment, content = id})
		d.nodes[id].content = content
	}
	return id
}

@(private="file")
place_take :: proc "contextless" (d: ^Document) -> Id {
	if id := d.free; id != 0 {
		d.free = d.nodes[id].next
		return id
	}
	if d.node_count >= len(d.nodes) {
		return 0
	}
	id := Id(d.node_count)
	d.nodes[id] = {kind = .Free, serial = d.serial}
	d.node_count += 1
	return id
}

// `name` in small letters. 0 if there is no room.
element_new :: proc "contextless" (d: ^Document, name: string, space := Space.None) -> Id {
	n := Node{kind = .Element, tag = tag_find(name), space = space}
	if n.tag == .Unknown {
		ok: bool
		n.text, ok = span_new(d, name)
		if !ok {
			return 0
		}
	}
	return node_new(d, n)
}

fragment_new :: proc "contextless" (d: ^Document) -> Id {
	return node_new(d, {kind = .Fragment})
}

// A Text or a Comment
text_new :: proc "contextless" (d: ^Document, text: string, kind := Kind.Text) -> Id {
	s, ok := span_new(d, text)
	return node_new(d, {kind = kind, text = s}) if ok else 0
}

// A Doctype with its name and its two identifiers, or an Instruction with its data and its target
pair_new :: proc "contextless" (d: ^Document, kind: Kind, text, first, second: string) -> Id {
	if d.attr_count == len(d.attrs) {
		return 0
	}
	spans: [3]Span
	for one, i in ([3]string{text, first, second}) {
		ok: bool
		if spans[i], ok = span_new(d, one); !ok {
			return 0
		}
	}
	return node_new(d, {kind = kind, text = spans[0], attrs = pair_add(d, spans[1], spans[2])})
}

text_set :: proc "contextless" (d: ^Document, id: Id, text: string) -> bool {
	d.nodes[id].text = span_new(d, text) or_return
	return true
}

@(private)
span_new :: proc "contextless" (d: ^Document, text: string) -> (s: Span, ok: bool) {
	if d.used + len(text) > len(d.bytes) {
		return
	}
	s = {u32(d.used), u32(len(text))}
	d.used += copy(d.bytes[d.used:], text)
	return s, true
}

// Gives an element the attributes of another one, in place of its own.
attrs_share :: proc "contextless" (d: ^Document, from, to: Id) {
	a, b := &d.nodes[from], &d.nodes[to]
	b.attrs, b.attr_count = a.attrs, a.attr_count
	if a.attr_count > 0 {
		a.marks += {.Shares}
		b.marks += {.Shares}
	}
}

// Another node like that one, with all that is in it if `deep`. Attributes are copied when one of the two changes. A shadow
// tree that is `Clonable` always comes along, with all that is in it.
// https://dom.spec.whatwg.org/#concept-node-clone
clone :: proc "contextless" (d: ^Document, id: Id, deep := false) -> Id {
	one :: proc "contextless" (d: ^Document, id: Id) -> Id {
		n := &d.nodes[id]
		if n.attr_count > 0 {
			n.marks += {.Shares}
		}
		made := node_new(d, {kind = n.kind, tag = n.tag, space = n.space, text = n.text if has_text(n) else {},
			attrs = n.attrs, attr_count = n.attr_count, marks = n.marks & {.Shares, .Named, .Prefixed, .Cdata}})
		if made == 0 || n.shadow == 0 {
			return made
		}
		flags := shadow_flags(d, n.shadow)^ & {.Closed, .Delegates, .Clonable, .Serializable, .Declared}
		if .Clonable in flags && shadow_attach(d, made, flags) == 0 {
			tree_free(d, made)
			return 0
		}
		return made
	}
	// What is in a node and in its copy apart from their children. A shadow tree that is not copied does not count.
	parts :: proc "contextless" (d: ^Document, from, to: Id) -> (source, into: Id) {
		if d.nodes[to].shadow != 0 {
			return d.nodes[from].shadow, d.nodes[to].shadow
		}
		return inside(d, from), inside(d, to)
	}
	made := one(d, id)
	if made == 0 || !deep && d.nodes[made].shadow == 0 {
		return made
	}
	from, to := id, made
	is_through := false // with what is in the content of `from`
	for {
		source, up := parts(d, from, to)
		next := d.nodes[source].first
		if source != from && (next == 0 || is_through) { // a <template> can have children of its own as well, and a host mostly has
			next, up = d.nodes[from].first if deep || from != id else 0, to
		}
		is_through = false
		for next == 0 {
			if from == id {
				return made
			}
			if next, up = d.nodes[from].next, d.nodes[to].parent; next == 0 {
				above := d.nodes[from].parent
				from, to = around_in(d, from, id), around_in(d, to, made)
				if from != above && d.nodes[from].first != 0 {
					is_through = true
					break
				}
			}
		}
		if is_through {
			continue
		}
		copied := one(d, next)
		if copied == 0 {
			tree_free(d, made)
			return 0
		}
		link(d, copied, up, 0)
		from, to = next, copied
	}
}

// Where a node is in, and for one right in a <template> that is the <template>. In a shadow tree it is the host.
around :: proc "contextless" (d: ^Document, id: Id) -> Id {
	up := d.nodes[id].parent
	return d.nodes[up].content if up != 0 && d.nodes[up].kind == .Fragment && d.nodes[up].content != 0 else up
}

// The same on the way up to `top`, which can be the Fragment of a <template> itself.
@(private)
around_in :: proc "contextless" (d: ^Document, id, top: Id) -> Id {
	return top if d.nodes[id].parent == top else around(d, id)
}

// Whether a node is `top` or somewhere in it, also in a <template> or a shadow tree there: then `top` cannot go into that node.
is_within :: proc "contextless" (d: ^Document, id, top: Id) -> bool {
	for at := id; at != 0; {
		if at == top {
			return true
		}
		n := &d.nodes[at]
		at = n.content if n.kind == .Fragment else n.parent
	}
	return false
}

// Takes a node out of where it is, with all that is in it.
unlink :: proc "contextless" (d: ^Document, id: Id) {
	n := &d.nodes[id]
	if n.parent == 0 {
		return
	}
	if n.slot != 0 {
		slot_leave(d, id)
	}
	if n.before != 0 {
		d.nodes[n.before].next = n.next
	} else {
		d.nodes[n.parent].first = n.next
	}
	if n.next != 0 {
		d.nodes[n.next].before = n.before
	} else {
		d.nodes[n.parent].last = n.before
	}
	n.parent, n.before, n.next = 0, 0, 0
}

// Puts a node in front of another, or behind all others if that is 0. `parent` is not in `id`, and `next` is in `parent`
// and not `id`.
link :: proc "contextless" (d: ^Document, id, parent, next: Id) {
	unlink(d, id)
	n := &d.nodes[id]
	n.parent, n.next = parent, next
	n.before = d.nodes[next].before if next != 0 else d.nodes[parent].last
	if n.before != 0 {
		d.nodes[n.before].next = id
	} else {
		d.nodes[parent].first = id
	}
	if next != 0 {
		d.nodes[next].before = id
	} else {
		d.nodes[parent].last = id
	}
	if d.nodes[parent].shadow != 0 {
		slot_join(d, id, parent)
	}
}

// Finds the elements anew that all pages have, after a change to the Document or its <html>. Returns how many it looked at.
// https://html.spec.whatwg.org/multipage/dom.html#dom-document-body
roots_find :: proc "contextless" (d: ^Document) -> (steps: int) {
	d.html, d.head, d.body = 0, 0, 0
	for at := d.nodes[ROOT].first; at != 0 && d.html == 0; at = d.nodes[at].next {
		steps += 1
		d.html = at if d.nodes[at].kind == .Element else 0
	}
	for at := d.nodes[d.html].first; at != 0 && (d.head == 0 || d.body == 0); at = d.nodes[at].next {
		steps += 1
		n := &d.nodes[at]
		switch {
		case n.kind != .Element || n.space != .None:
		case n.tag == .Head && d.head == 0: d.head = at
		case (n.tag == .Body || n.tag == .Frameset) && d.body == 0: d.body = at
		}
	}
	return
}

// Frees a node and all in it. Nobody can find it any more, not even by what has its number later.
tree_free :: proc "contextless" (d: ^Document, top: Id) {
	unlink(d, top)
	for at := top; at != 0; {
		if first := d.nodes[at].first; first != 0 {
			at = first
			continue
		}
		if holder := inner(d, at); holder != at { // of a <template> or a host, which can have both
			if first := d.nodes[holder].first; first != 0 {
				at = first
				continue
			}
			place_free(d, holder)
		}
		up := around_in(d, at, top) if at != top else 0
		unlink(d, at)
		place_free(d, at)
		at = up
	}
}

@(private="file")
place_free :: proc "contextless" (d: ^Document, id: Id) {
	for own in ([3]^Id{&d.html, &d.head, &d.body}) {
		if own^ == id {
			own^ = 0
		}
	}
	n := &d.nodes[id]
	if is_slot(n) {
		slot_empty(d, id)
	}
	n^ = {kind = .Free, serial = n.serial + 1}
	if n.serial != 0 { // or one from the start could be taken for it, so the place stays empty
		n.next, d.dead = d.dead, id
	}
}

// The places of what was freed until now can be used again.
places_reuse :: proc "contextless" (d: ^Document) {
	for d.dead != 0 {
		id := d.dead
		n := &d.nodes[id]
		d.dead = n.next
		n.next, d.free = d.free, id
	}
}

// -- Attributes --

ATTRS_EACH_MOST :: 256 // our choice: nobody means more

// Gives an attribute another value, or one that was not there. `name` is its key, see namespace.odin. False if there is no room.
attr_set :: proc "contextless" (d: ^Document, id: Id, name, value: string) -> bool {
	n := &d.nodes[id]
	old, has := attr(d, id, name)
	if has && old == value {
		return true
	}
	if !has && n.attr_count >= ATTRS_EACH_MOST {
		return false
	}
	attrs_own(d, id, !has) or_return
	used := d.used
	if used + len(name) + len(value) > len(d.bytes) {
		return false // before anything is written, as `value` may stand where the name would come
	}
	called := span_new(d, name) or_return if !has else Span{}
	s, ok := span_new(d, value)
	if !ok {
		d.used = used
		return false
	}
	own := d.attrs[n.attrs:]
	if !has {
		own[n.attr_count] = {called, s}
		n.attr_count += 1
		d.attr_count = max(d.attr_count, int(n.attrs) + int(n.attr_count))
		return true
	}
	for &a in own[:n.attr_count] {
		if text_of(d, a.name) == name {
			a.value = s
		}
	}
	return true
}

// The others stay in their order. False if there is no room.
attr_remove :: proc "contextless" (d: ^Document, id: Id, name: string) -> bool {
	if _, has := attr(d, id, name); !has {
		return true
	}
	attrs_own(d, id, false) or_return
	n := &d.nodes[id]
	own := d.attrs[n.attrs:][:n.attr_count]
	for &a, i in own {
		if text_of(d, a.name) == name {
			copy(own[i:], own[i + 1:])
			n.attr_count -= 1
			break
		}
	}
	return true
}

// Sets an attribute without a value, or takes it away: `open` of <details>. False if there is no room.
attr_flip :: proc "contextless" (d: ^Document, id: Id, name: string) -> bool {
	if _, has := attr(d, id, name); has {
		return attr_remove(d, id, name)
	}
	return attr_set(d, id, name, "")
}

// Makes sure that no other node has the same attributes, and that there is room for one `more`.
@(private)
attrs_own :: proc "contextless" (d: ^Document, id: Id, more: bool) -> bool {
	n := &d.nodes[id]
	count := int(n.attr_count)
	is_last := int(n.attrs) + count == d.attr_count
	if .Shares not_in n.marks && (!more || is_last && d.attr_count < len(d.attrs)) {
		return true
	}
	if d.attr_count + count + int(more) > len(d.attrs) {
		return false
	}
	copy(d.attrs[d.attr_count:], d.attrs[n.attrs:][:count])
	n.attrs = u32(d.attr_count)
	n.marks -= {.Shares}
	d.attr_count += count
	return true
}

// -- Room --

// Whether `compact` is worth its time: more than half of what is there may be of no use any more.
is_loose :: proc "contextless" (d: ^Document) -> bool {
	return d.used - d.packed_used > max(d.packed_used, len(d.bytes) / 16) ||
	       d.attr_count - d.packed_attrs > max(d.packed_attrs, len(d.attrs) / 16)
}

// How much memory `compact` needs for a while
compact_bytes :: proc "contextless" (d: ^Document) -> int {
	return 16 + (slide_words(len(d.bytes) / PIECE + 1) + slide_words(len(d.attrs))) * (size_of(u64) + size_of(u32))
}

/*
Moves text and attributes together, so that what no node has any more leaves room at the end. No string of the page is
where it was after this, so whoever has one gets it anew. `p` is the parser if it has not read all yet.

Which pieces are in use is noted in one bit for each, and the number of those before a piece says where it goes.
*/
compact :: proc "contextless" (d: ^Document, memory: []u8, p: ^Parser = nil) {
	if len(memory) < compact_bytes(d) {
		return
	}
	texts, attrs: Slide
	rest := slide_begin(&texts, memory[int(-uintptr(raw_data(memory)) & 7):], len(d.bytes) / PIECE + 1)
	slide_begin(&attrs, rest, len(d.attrs))
	for &n in d.nodes[1:d.node_count] {
		#partial switch n.kind {
		case .Element, .Document: slide_mark(&attrs, n.attrs, u32(n.attr_count))
		case .Doctype, .Instruction: slide_mark(&attrs, n.attrs, 1)
		}
		if has_text(&n) {
			text_mark(&texts, n.text)
		}
	}
	if p != nil {
		text_mark(&texts, span(p.at, p.end))
	}
	slide_count(&attrs)
	d.attr_count = 0
	for from, count in slide_next(&attrs) {
		for a in d.attrs[from:][:count] {
			text_mark(&texts, a.name)
			text_mark(&texts, a.value)
		}
		copy(d.attrs[d.attr_count:], d.attrs[from:][:count])
		d.attr_count += count
	}
	slide_count(&texts)
	d.used = 0
	for from, count in slide_next(&texts) {
		d.used += copy(d.bytes[d.used:], d.bytes[from * PIECE:min((from + count) * PIECE, len(d.bytes))])
	}
	for &a in d.attrs[:d.attr_count] {
		text_move(&texts, &a.name)
		text_move(&texts, &a.value)
	}
	for &n in d.nodes[1:d.node_count] {
		if n.attr_count > 0 || n.kind == .Doctype || n.kind == .Instruction {
			n.attrs = slide_to(&attrs, n.attrs)
		}
		if has_text(&n) {
			text_move(&texts, &n.text)
		}
	}
	if p != nil {
		s := span(p.at, p.end)
		text_move(&texts, &s)
		p.at, p.end = int(s.at), int(s.at + s.count)
	}
	d.packed_used, d.packed_attrs = d.used, d.attr_count
}

// Or a name
@(private="file")
has_text :: proc "contextless" (n: ^Node) -> bool {
	return n.kind == .Text || n.kind == .Comment || n.kind == .Instruction || n.kind == .Doctype ||
	       n.kind == .Element && (n.tag == .Unknown || .Named in n.marks)
}

@(private="file")
PIECE :: 8 // our choice: bytes that move together

@(private="file")
Slide :: struct {
	bits:   []u64,
	before: []u32, // how many are set in front of each word
	at:     int, // of slide_next
}

@(private="file")
slide_words :: proc "contextless" (count: int) -> int {
	return (count + 63) / 64
}

@(private="file")
slide_begin :: proc "contextless" (s: ^Slide, memory: []u8, count: int) -> (rest: []u8) {
	words := slide_words(count)
	s.bits = ([^]u64)(raw_data(memory))[:words]
	s.before = ([^]u32)(raw_data(memory[words * size_of(u64):]))[:words]
	for &word in s.bits {
		word = 0
	}
	return memory[(words * (size_of(u64) + size_of(u32)) + 7) &~ 7:]
}

@(private="file")
slide_mark :: proc "contextless" (s: ^Slide, from, count: u32) {
	for at := from; at < from + count; {
		in_word := min(64 - at % 64, from + count - at)
		s.bits[at / 64] |= (max(u64) if in_word == 64 else 1 << in_word - 1) << (at % 64)
		at += in_word
	}
}

@(private="file")
slide_count :: proc "contextless" (s: ^Slide) {
	count := u32(0)
	for word, i in s.bits {
		s.before[i] = count
		count += u32(intrinsics.count_ones(word))
	}
}

@(private="file")
slide_to :: proc "contextless" (s: ^Slide, at: u32) -> u32 {
	return s.before[at / 64] + u32(intrinsics.count_ones(s.bits[at / 64] & (1 << (at % 64) - 1)))
}

// The next run of what is in use
@(private="file")
slide_next :: proc "contextless" (s: ^Slide) -> (from, count: int, ok: bool) {
	total := len(s.bits) * 64
	for s.at < total {
		left := s.bits[s.at / 64] >> uint(s.at % 64)
		if left == 0 {
			s.at = (s.at / 64 + 1) * 64
			continue
		}
		s.at += int(intrinsics.count_trailing_zeros(left))
		break
	}
	from = s.at
	for s.at < total {
		here := s.bits[s.at / 64] >> uint(s.at % 64)
		run := int(intrinsics.count_trailing_zeros(~here))
		in_word := 64 - s.at % 64
		s.at += min(run, in_word)
		if run < in_word {
			break
		}
	}
	return from, s.at - from, s.at > from
}

@(private="file")
text_mark :: proc "contextless" (s: ^Slide, text: Span) {
	if text.count > 0 {
		first := text.at / PIECE
		slide_mark(s, first, (text.at + text.count - 1) / PIECE - first + 1)
	}
}

@(private="file")
text_move :: proc "contextless" (s: ^Slide, text: ^Span) {
	text.at = 0 if text.count == 0 else slide_to(s, text.at / PIECE) * PIECE + text.at % PIECE
}
