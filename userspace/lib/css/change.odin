#+vet !unused-procedures
package css

import "lib:html"

/*
Styles after a change to the page, without all of them being made again. First each change marks the elements that it
could give another style: `states_changed` and `attr_changed` look for the selectors that name what changed, and follow
their joints from there to what they are about. Then `styles_update` makes the style of those, and of what is in one
whose style came out different, for as long as it does. Marks can be too many, but never too few: the result has to be
what `styles_make` would give.

https://www.w3.org/TR/selectors-4/#match-against-element https://www.w3.org/TR/css-cascade-5/#inheriting
*/

// What came out different
Changed :: enum u8 {
	Nothing,
	Colors, // or lines at texts: all stands where it did
	Places,
}

@(private)
Marks :: struct {
	looks: []u64, // a bit for each node: its style has to be made
	paths: []u64, // and one if that is so for something in it
	any:   bool,
	all:   bool, // make all styles
}

// What a change is about
@(private)
Subject :: struct {
	states: bit_set[State],
	attr:   string, // the name of an attribute, or ""
	before, after: string, // what it was and is
}

@(private)
Reach :: bit_set[enum u8 {
	Inside,
	Beside, // elements behind it, with what is in them if it is Inside too
	Page,
}; u8]

@(private)
FOUND_MOST :: 32 // our choice: selectors that are followed from one element. With more, all in reach is marked

@(private)
Found :: struct {
	count:     int,
	selectors: [FOUND_MOST]u32,
	reach:     [FOUND_MOST]Reach,
	all:       Reach, // that of all together
}

// `memory` has two bits for each node, all zero.
marks_open :: proc "contextless" (c: ^Sheets, memory: []u64) {
	half := len(memory) / 2
	c.marks = {looks = memory[:half], paths = memory[half:]}
}

// Forgets all marks, as all styles are new.
@(private)
marks_clear :: proc "contextless" (c: ^Sheets) {
	if c.marks.any {
		for &word in c.marks.looks {
			word = 0
		}
		for &word in c.marks.paths {
			word = 0
		}
	}
	c.marks.any, c.marks.all = false, false
}

@(private)
marked :: #force_inline proc "contextless" (bits: []u64, id: Id) -> bool {
	return bits[id / 64] >> (id % 64) & 1 != 0
}

@(private)
mark :: proc "contextless" (c: ^Sheets, id: Id) {
	c.marks.any = true
	c.marks.looks[id / 64] |= 1 << (id % 64)
	for up := c.d.nodes[id].parent; up != 0 && !marked(c.marks.paths, up); up = c.d.nodes[up].parent {
		c.marks.paths[up / 64] |= 1 << (up % 64)
	}
}

@(private)
mark_inside :: proc "contextless" (c: ^Sheets, top: Id) {
	for at := html.following(c.d, top, top); at != 0; at = html.following(c.d, at, top) {
		if c.d.nodes[at].kind == .Element {
			mark(c, at)
		}
	}
}

// One of the `states` of each of these elements is another one now. True if `styles_update` has something to do.
states_changed :: proc "contextless" (c: ^Sheets, ids: []Id, states: bit_set[State]) -> bool {
	what := Subject{states = states}
	return elements_changed(c, ids, &what)
}

// An attribute has another value now, or was added or removed. `before` is what it was, or "". Attributes that only the
// layout reads are for the caller.
attr_changed :: proc "contextless" (c: ^Sheets, id: Id, name, before: string) -> bool {
	if !c.is_made {
		return false
	}
	after, _ := html.attr(c.d, id, name)
	what := Subject{attr = name, before = before, after = after}
	n := &c.d.nodes[id]
	mark(c, id) // style="" and all that hints_add reads
	#partial switch n.tag {
	case .Table:
		if name == "cellpadding" || name == "border" {
			mark_inside(c, id)
		}
	case .Body:
		if name == "link" || name == "vlink" {
			mark_inside(c, id)
		}
	}
	ids := [1]Id{id}
	elements_changed(c, ids[:], &what)
	return true
}

@(private)
elements_changed :: proc "contextless" (c: ^Sheets, ids: []Id, what: ^Subject) -> bool {
	if !c.is_made || len(ids) == 0 {
		return false // all styles are still to be made
	}
	c.has_left = HAS_ALL_STEPS_MOST
	for id in ids {
		found: Found
		for number in 1 ..< u32(c.selector_count) {
			s := &c.selectors[number]
			if !s.top || s.pseudo == .Other {
				continue
			}
			reach, reads := selector_reads(c, number, what, id, 0)
			if !reads {
				continue
			}
			if found.count < FOUND_MOST {
				found.selectors[found.count], found.reach[found.count] = number, reach
			}
			found.count += 1
			found.all += reach
		}
		reach_mark(c, &found, what, id)
	}
	return c.marks.any
}

// Marks what these selectors are about, as seen from the element that changed.
@(private)
reach_mark :: proc "contextless" (c: ^Sheets, found: ^Found, what: ^Subject, id: Id) {
	d := c.d
	if found.count == 0 {
		return
	}
	look :: proc "contextless" (c: ^Sheets, found: ^Found, what: ^Subject, at: Id, by: Reach) {
		if c.d.nodes[at].kind != .Element {
			return
		}
		if found.count > FOUND_MOST {
			mark(c, at)
			return
		}
		for number, i in found.selectors[:found.count] {
			if by <= found.reach[i] || .Page in found.reach[i] {
				s := &c.selectors[number]
				if compound_fits(c, c.parts[s.first:][:s.count], what, at) {
					mark(c, at)
					return
				}
			}
		}
	}
	if .Page in found.all {
		for at := html.ROOT; at != 0; at = html.following(d, at) {
			look(c, found, what, at, {})
		}
		return
	}
	look(c, found, what, id, {})
	if .Inside in found.all {
		for at := html.following(d, id, id); at != 0; at = html.following(d, at, id) {
			look(c, found, what, at, {.Inside})
		}
	}
	if .Beside in found.all {
		for next := element_after(d, id); next != 0; next = element_after(d, next) {
			look(c, found, what, next, {.Beside})
			if .Inside in found.all {
				for at := html.following(d, next, next); at != 0; at = html.following(d, at, next) {
					look(c, found, what, at, {.Inside, .Beside})
				}
			}
		}
	}
}

// Whether the last compound of a selector could fit an element, for all that its parts say about that element alone and
// that has not changed.
@(private)
compound_fits :: proc "contextless" (c: ^Sheets, parts: []Part, what: ^Subject, id: Id) -> bool {
	for &p in parts {
		if p.kind >= .Descendant {
			break
		}
		if can_ask(c, &p, what, 0) {
			c.steps = 0
			if !part_fits(c, &p, id) {
				return false
			}
		}
	}
	return true
}

// Whether what a part says is the same as before, and quick to find out.
@(private)
can_ask :: proc "contextless" (c: ^Sheets, p: ^Part, what: ^Subject, depth: int) -> bool {
	#partial switch p.kind {
	case .Has, .Anchor: return false
	case .Any, .Not:
		if depth > DEPTH_MOST {
			return false
		}
		for number := p.list; number != 0; number = c.selectors[number].next {
			s := &c.selectors[number]
			for &inner in c.parts[s.first:][:s.count] {
				if inner.kind < .Descendant {
					can_ask(c, &inner, what, depth + 1) or_return
				}
			}
		}
		return true
	}
	return !part_reads(c, p, what)
}
// Whether what changed can decide about a part by itself, wherever that stands
@(private)
part_reads :: proc "contextless" (c: ^Sheets, p: ^Part, what: ^Subject) -> bool {
	if p.kind == .State && p.state in what.states {
		return true
	}
	if what.attr == "" {
		return false
	}
	#partial switch p.kind {
	case .Class:
		name := text_of(c, p.name)
		return what.attr == "class" && word_in(what.before, name, c.d.quirks) != word_in(what.after, name, c.d.quirks)
	case .Named: return what.attr == "id" && (text_of(c, p.name) == what.before || text_of(c, p.name) == what.after)
	case .Attr, .Attr_Is, .Attr_Word, .Attr_Dash, .Attr_Starts, .Attr_Ends, .Attr_Has: return what.attr == text_of(c, p.name)
	case .Link, .Visited, .Any_Link: return what.attr == "href"
	case .Enabled, .Disabled: return what.attr == "disabled" || what.attr == "type"
	case .Lang: return what.attr == "lang"
	case .State:
		#partial switch p.state {
		case .Checked: return what.attr == "checked" || what.attr == "selected" || what.attr == "type" || what.attr == "value"
		case .Placeholder_Shown: return what.attr == "placeholder" || what.attr == "value" || what.attr == "type"
		case .Focus_Visible: return what.attr == "type"
		}
	}
	return false
}

/*
Whether a selector can fit something else now that this element is another one, and where that is. The parts beside the
one in question have to fit the element, as each change is looked at by itself, in the order in which they come.
*/
@(private)
selector_reads :: proc "contextless" (c: ^Sheets, number: u32, what: ^Subject, id: Id, depth: int) -> (reach: Reach, reads: bool) {
	if depth > DEPTH_MOST {
		return {.Page}, true
	}
	s := &c.selectors[number]
	all := c.parts[s.first:][:s.count]
	joints: Reach // between this compound and the last one
	for from := 0; from < len(all); {
		to := from
		direct, listed := false, false // the part speaks of the element itself, or of others by its list
		around: Reach
		for ; to < len(all) && all[to].kind < .Descendant; to += 1 {
			p := &all[to]
			if part_reads(c, p, what) {
				if p.kind == .Lang || p.kind == .Enabled || p.kind == .Disabled { // what is in it goes by this as well
					listed = true
					around += {.Inside}
				}
				direct = true
			}
			if p.kind == .Any || p.kind == .Not || p.kind == .Has {
				for other := p.list; other != 0; other = c.selectors[other].next {
					inner, inside := selector_reads(c, other, what, id, depth + 1)
					if !inside {
						continue
					}
					if p.kind == .Has {
						inner = {.Page}
					}
					if inner == {} {
						direct = true
					} else {
						listed = true
						around += inner
					}
				}
			}
		}
		if listed || direct && compound_fits(c, all[from:to], what, id) {
			reads = true
			reach += joints + around
		}
		if to < len(all) {
			// Seen from further left, the joint nearest to there says whether it is in or beside, and any other
			// one can add that it is in something.
			joints = (joints & {.Inside}) + ({.Beside} if all[to].kind == .Next || all[to].kind == .Later else {.Inside})
		}
		from = to + 1
	}
	return
}

// -- Making them --

/*
Makes the styles of what is marked. After Places all has to be laid out, as styles can have other numbers then; after
Colors what was drawn has the new ones.
*/
styles_update :: proc "contextless" (c: ^Sheets) -> (changed: Changed) {
	if !c.is_made || !c.marks.any {
		return .Nothing
	}
	d := c.d
	// What is replaced stays in the tables, so now and then all begins anew.
	is_full :: proc "contextless" (count, most: int) -> bool {
		return count > most - most / 8
	}
	if c.cut || c.marks.all || is_full(c.style_count, len(c.styles)) || is_full(c.rare_count, len(c.rares)) || is_full(c.scope_count, len(c.scopes)) ||
	   is_full(c.custom_count, len(c.customs)) || is_full(c.used, len(c.bytes)) || c.quotes_count > QUOTES_MOST / 2 {
		styles_make(c)
		return .Places
	}
	c.all_steps, c.has_left = 0, HAS_ALL_STEPS_MOST
	c.above = {}
	for &q in c.queries[:c.query_count] {
		q.seen = 0
	}
	for id := html.ROOT; id != 0; {
		n := &d.nodes[id]
		if n.kind == .Element && marked(c.marks.looks, id) {
			changed = max(changed, style_again(c, id))
			if c.cut {
				styles_make(c)
				return .Places
			}
		}
		is_shown := n.kind != .Element || n.user != 0 && c.styles[n.user].word[.Display] != .None
		if n.first != 0 && is_shown && marked(c.marks.paths, id) {
			above_note(c, id, true)
			id = n.first
			continue
		}
		for id != 0 && d.nodes[id].next == 0 {
			id = d.nodes[id].parent
			if id != 0 {
				above_note(c, id, false)
			}
		}
		id = d.nodes[id].next
	}
	marks_clear(c)
	return
}

// Makes the style of one element. If it is another one, those in it are next.
@(private)
style_again :: proc "contextless" (c: ^Sheets, id: Id) -> (changed: Changed) {
	n := &c.d.nodes[id]
	old := n.user
	if id == c.d.html {
		c.root_size = 16 * c.zoom
	}
	style_from, rare_from, scope_from, custom_from, used_from := c.style_count, c.rare_count, c.scope_count, c.custom_count, c.used
	made := style_make(c, id)
	if made == 0 {
		return .Places // there is no room, and c.cut says so
	}
	if id == c.d.html && c.styles[made].size != c.root_size {
		c.root_size = c.styles[made].size
	}
	count := c.style_count - style_from
	from, to := &c.styles[old], &c.styles[made]
	was_shown := old != 0 && from.word[.Display] != .None
	is_shown := to.word[.Display] != .None
	size, contains := from.size, rare_of(c, from).contains // copies, as that place gets the new one
	has_same_parts := old != 0 && (from.before != 0) == (to.before != 0) && (from.after != 0) == (to.after != 0) && (from.letter != 0) == (to.letter != 0)
	if has_same_parts {
		pairs := [4][2]u32 {
			{old, made}, {from.before, to.before}, {from.after, to.after},
			{old + u32(from.letter), made + u32(to.letter)} if to.letter != 0 else {},
		}
		for pair in pairs {
			if pair[1] != 0 {
				changed = max(changed, style_compare(c, pair[0], pair[1]))
			}
		}
		if changed == .Nothing {
			c.rare_count, c.scope_count, c.custom_count, c.used = rare_from, scope_from, custom_from, used_from
		} else { // where the old ones are, as what was drawn has their numbers
			for pair in pairs {
				if pair[1] != 0 {
					other := &c.styles[pair[0]]
					before, after, letter := other.before, other.after, other.letter
					other^ = c.styles[pair[1]]
					other.before, other.after, other.letter = before, after, letter
				}
			}
			if changed == .Colors && c.has_letters { // those that lib:layout makes have to be made again
				changed = .Places
			}
		}
		c.style_count = style_from
		n.user = old
	} else {
		changed = .Places
		// All is laid out again, so the styles that lib:layout has added are of no use any more.
		shift := u32(style_from - c.made_count)
		for i in 0 ..< count {
			c.styles[c.made_count + i] = c.styles[style_from + i]
		}
		made -= shift
		to = &c.styles[made]
		to.before -= shift if to.before != 0 else 0
		to.after -= shift if to.after != 0 else 0
		n.user = made
		c.made_count += count
		c.style_count = max(c.made_count, style_from)
	}
	if changed == .Nothing {
		return
	}
	now := &c.styles[n.user]
	is_container := contains != .None || rare_of(c, now).contains != .None
	switch {
	case !is_shown:
		if was_shown || old == 0 {
			styles_drop(c, id)
		}
	case id == c.d.html && size != now.size, is_container && (changed == .Places || size != now.size):
		mark_inside(c, id)
	case:
		for at := n.first; at != 0; at = c.d.nodes[at].next {
			if c.d.nodes[at].kind == .Element {
				mark(c, at)
			}
		}
	}
	return
}

// What is in something that is not shown has no style.
@(private)
styles_drop :: proc "contextless" (c: ^Sheets, top: Id) {
	for at := html.following(c.d, top, top); at != 0; at = html.following(c.d, at, top) {
		c.d.nodes[at].user = 0
	}
}

// How a style differs from another one. Places in the tables of a sheet count by what is there.
@(private)
style_compare :: proc "contextless" (c: ^Sheets, old, new: u32) -> Changed {
	a, b := c.styles[old], c.styles[new]
	same :: proc "contextless" (c: ^Sheets, a, b: ^Span) {
		if a^ != b^ && text_of(c, a^) == text_of(c, b^) {
			b^ = a^
		}
	}
	same(c, &a.picture, &b.picture)
	same(c, &a.content, &b.content)
	if a.quotes != b.quotes && min(a.quotes, b.quotes) > 1 && text_of(c, c.quotes[a.quotes]) == text_of(c, c.quotes[b.quotes]) {
		b.quotes = a.quotes
	}
	is_same := scopes_same(c, a.scope, b.scope)
	a.before, a.after, a.letter, a.scope = b.before, b.after, b.letter, b.scope
	if a.rare != 0 && b.rare != 0 {
		r, s := c.rares[a.rare], c.rares[b.rare]
		#assert(offset_of(Rare, ratio) % size_of(Span) == 0) // all in front of it are places in a sheet
		x, y := ([^]Span)(&r), ([^]Span)(&s)
		for i in 0 ..< int(offset_of(Rare, ratio)) / size_of(Span) {
			same(c, &x[i], &y[i])
		}
		same(c, &r.container_name, &s.container_name)
		if r == s {
			b.rare = a.rare
		}
	}
	if a.rare != b.rare {
		return .Places
	}
	if a == b {
		return .Nothing if is_same else .Colors // it is for those in it to say what other variables do
	}
	for color, p in b.color {
		if (a.color[p] >> 24 != 0) != (color >> 24 != 0) { // what cannot be seen at all is not laid out
			return .Places
		}
	}
	a.color, a.decoration = b.color, b.decoration // only painting reads these
	return .Colors if a == b else .Places
}

// Whether two elements have the same variables.
@(private)
scopes_same :: proc "contextless" (c: ^Sheets, old, new: u32) -> bool {
	if old == new {
		return true
	}
	a, b := c.scopes[old], c.scopes[new]
	if old == 0 || new == 0 || a.parent != b.parent || a.count != b.count {
		return false
	}
	for i in 0 ..< a.count {
		one, other := c.customs[a.first + i], c.customs[b.first + i]
		if text_of(c, one.name) != text_of(c, other.name) || text_of(c, one.value) != text_of(c, other.value) {
			return false
		}
	}
	return true
}
