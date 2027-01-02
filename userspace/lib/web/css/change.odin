#+vet !unused-procedures
package css

import "base:intrinsics"
import "lib:web/html"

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
	kids:  []u64, // and one if something was put into it or taken out
	any:   bool,
	moved: bool, // one of `kids` is set
	all:   bool, // make all styles
}

// What a change is about
@(private)
Subject :: struct {
	states: bit_set[State],
	attr:   string, // the name of an attribute, or ""
	before, after: string, // what it was and is
	order:  bool, // where it stands among those beside it
	filled: bool, // what is in it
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
WORDS_MOST :: 4096 // our choice: bytes of a class="" in which names are looked for after a change

@(private)
Found :: struct {
	count:     int,
	selectors: [FOUND_MOST]u32,
	reach:     [FOUND_MOST]Reach,
	all:       Reach, // that of all together
}

// `memory` has three bits for each node, all zero.
marks_open :: proc "contextless" (c: ^Sheets, memory: []u64) {
	third := len(memory) / 3
	c.marks = {looks = memory[:third], paths = memory[third:][:third], kids = memory[2 * third:]}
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
	if c.marks.moved {
		for &word in c.marks.kids {
			word = 0
		}
	}
	c.marks.any, c.marks.moved, c.marks.all = false, false, false
}

@(private)
marked :: #force_inline proc "contextless" (bits: []u64, id: Id) -> bool {
	return bits[id / 64] >> (id % 64) & 1 != 0
}

@(private)
mark :: proc "contextless" (c: ^Sheets, id: Id) {
	c.marks.any = true
	c.marks.looks[id / 64] |= 1 << (id % 64)
	for up := html.flat_parent(c.d, id); up != 0 && !marked(c.marks.paths, up); up = html.flat_parent(c.d, up) {
		c.marks.paths[up / 64] |= 1 << (up % 64)
	}
}

@(private)
mark_inside :: proc "contextless" (c: ^Sheets, top: Id) {
	for at := html.flat_following(c.d, top, top); at != 0; at = html.flat_following(c.d, at, top) {
		c.work += 1
		if c.d.nodes[at].kind == .Element {
			mark(c, at)
		}
	}
}

/*
A node was put into the page, with all that is in it, or taken out of what is `up`. It has no style until then, and none
again after that. What this says about the elements around is only found out in `styles_update`, once for all such changes.
*/
node_added :: proc "contextless" (c: ^Sheets, id: Id) {
	up := c.d.nodes[id].parent if c.is_made else 0
	if up == 0 {
		return
	}
	if around := html.flat_parent(c.d, id); c.d.nodes[id].kind == .Element && around != 0 && c.d.nodes[around].user != 0 {
		mark(c, id)
	}
	kids_changed(c, up)
}

node_removed :: proc "contextless" (c: ^Sheets, id, up: Id) {
	if c.is_made {
		c.d.nodes[id].user = 0
		starts_forget(c, id)
		styles_drop(c, id)
		kids_changed(c, up)
	}
}

// Also for a text that is empty now, or was
kids_changed :: proc "contextless" (c: ^Sheets, up: Id) {
	if c.is_made {
		c.marks.any, c.marks.moved = true, true
		c.marks.all |= up == html.ROOT
		c.marks.kids[up / 64] |= 1 << (up % 64)
	}
}

@(private="file")
Reads :: bit_set[enum u8 {
	Order,
	Filled,
	Has,
}; u8]

// What a selector says about other elements than those above the one that it is about
@(private="file")
kids_read :: proc "contextless" (c: ^Sheets, number: u32, depth: int) -> (reads: Reads) {
	if depth > DEPTH_MOST {
		return ~{}
	}
	s := &c.selectors[number]
	for &p in c.parts[s.first:][:s.count] {
		#partial switch p.kind {
		case .Nth, .Nth_Last, .Nth_Type, .Nth_Last_Type, .Next, .Later: reads += {.Order}
		case .Empty: reads += {.Filled}
		case .Has:   reads += {.Has}
		case .Any, .Not, .Host:
			for other := p.list; other != 0; other = c.selectors[other].next {
				reads += kids_read(c, other, depth + 1)
			}
		}
	}
	return
}

// Marks what goes by the order of elements that stand together, by what is in one, or by a :has().
@(private="file")
kids_mark :: proc "contextless" (c: ^Sheets) {
	d := c.d
	LISTED_MOST :: 256 // our choice: with more, all in reach is marked
	listed: [LISTED_MOST]u32
	reads: [LISTED_MOST]Reads
	count := 0
	what := Subject{order = true, filled = true}
	having: Found
	for number in 1 ..< u32(c.selector_count) {
		s := &c.selectors[number]
		if !s.top || s.pseudo == .Other {
			continue
		}
		read := kids_read(c, number, 0)
		if .Has in read {
			if having.count < FOUND_MOST {
				having.selectors[having.count], having.reach[having.count] = number, {.Page}
			}
			having.count += 1
			having.all = {.Page}
		}
		if read & {.Order, .Filled} != {} {
			if count < LISTED_MOST {
				listed[count], reads[count] = number, read
			}
			count += 1
		}
	}
	c.has_left = HAS_ALL_STEPS_MOST
	reach_mark(c, &having, &what, html.ROOT)

	one :: proc "contextless" (c: ^Sheets, listed: []u32, reads: []Reads, id: Id, what: ^Subject, is: Reads) {
		found: Found
		who := speaks_find(c, id)
		for number, i in listed {
			if reads[i] & is == {} || !speaks(c, &who, &c.selectors[number]) {
				continue
			}
			reach, fits_it := selector_reads(c, number, what, id, 0)
			if !fits_it {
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
	order, filled := Subject{order = true}, Subject{filled = true}
	for word, i in c.marks.kids {
		for left := word; left != 0; left &= left - 1 {
			up := Id(i * 64) + Id(intrinsics.count_trailing_zeros(left))
			host := html.host_of(d, up) // what is in the root of a shadow tree has an order too
			if host == 0 && d.nodes[up].kind != .Element || d.nodes[host if host != 0 else up].user == 0 {
				continue
			}
			if count > LISTED_MOST {
				if host != 0 {
					mark_inside(c, host)
					continue
				}
				mark(c, up)
				if after := element_after(c, up); after != 0 {
					mark_inside(c, d.nodes[up].parent) // :empty + p
				}
				mark_inside(c, up)
				continue
			}
			if host == 0 {
				one(c, listed[:count], reads[:count], up, &filled, {.Filled})
			}
			for at := d.nodes[up].first; at != 0; at = d.nodes[at].next {
				if d.nodes[at].kind == .Element {
					if c.has_places {
						mark(c, at)
					}
					one(c, listed[:count], reads[:count], at, &order, {.Order})
				}
			}
		}
	}
	for &word in c.marks.kids {
		word = 0
	}
	c.marks.moved = false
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
	if n.user != 0 {
		names_note(c, id)
	}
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
	sign := subject_sign(c, what)
	if sign == 0 {
		return c.marks.any
	}
	for id in ids {
		found: Found
		who := speaks_find(c, id)
		c.work += c.selector_count >> 6
		for number in 1 ..< u32(c.selector_count) {
			if c.signs[number] & sign == 0 {
				continue
			}
			s := &c.selectors[number]
			if !s.top || s.pseudo == .Other || !speaks(c, &who, s) {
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
		c.work += 1 + min(found.count, FOUND_MOST)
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
		for at := html.ROOT; at != 0; at = html.flat_following(d, at) {
			look(c, found, what, at, {})
		}
		return
	}
	look(c, found, what, id, {})
	if .Inside in found.all {
		for at := html.flat_following(d, id, id); at != 0; at = html.flat_following(d, at, id) {
			look(c, found, what, at, {.Inside})
		}
	}
	if .Beside in found.all {
		for next := element_after(c, id); next != 0; next = element_after(c, next) {
			look(c, found, what, next, {.Beside})
			if .Inside in found.all {
				for at := html.flat_following(d, next, next); at != 0; at = html.flat_following(d, at, next) {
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
	case .Has, .Anchor, .Host: return false
	case .Any, .Not:
		if depth > DEPTH_MOST {
			return false
		}
		for number := p.list; number != 0; number = c.selectors[number].next {
			s := &c.selectors[number]
			for &inner in c.parts[s.first:][:s.count] {
				if inner.kind < .Descendant {
					can_ask(c, &inner, what, depth + 1) or_return
				} else if what.order && (inner.kind == .Next || inner.kind == .Later) { // The one in front can be gone.
					return false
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
	#partial switch p.kind {
	case .State:
		if p.state in what.states {
			return true
		}
	case .Nth, .Nth_Last, .Nth_Type, .Nth_Last_Type: return what.order
	case .Empty: return what.filled
	}
	if what.attr == "" {
		return false
	}
	#partial switch p.kind {
	case .Class:
		name := text_of(c, p.name)
		if what.attr == "class" && len(what.before) + len(what.after) > WORDS_MOST {
			return true // to look for each name in that would take longer than to look at the elements
		}
		return what.attr == "class" && word_in(what.before, name, c.d.quirks) != word_in(what.after, name, c.d.quirks)
	case .Named: return what.attr == "id" && (text_of(c, p.name) == what.before || text_of(c, p.name) == what.after)
	case .Attr, .Attr_Is, .Attr_Word, .Attr_Dash, .Attr_Starts, .Attr_Ends, .Attr_Has:
		name := text_of(c, p.name)
		return what.attr == name || p.among != .Bare && html.key_local(what.attr) == name
	case .Link, .Visited, .Any_Link: return what.attr == "href"
	case .Enabled, .Disabled: return what.attr == "disabled" || what.attr == "type"
	case .Lang: return what.attr == ("dir" if p.folds else "lang")
	case .State:
		#partial switch p.state {
		case .Checked: return what.attr == "checked" || what.attr == "selected" || what.attr == "type" || what.attr == "value"
		case .Placeholder_Shown: return what.attr == "placeholder" || what.attr == "value" || what.attr == "type"
		case .Focus_Visible: return what.attr == "type"
		case .Valid, .Invalid:
			switch what.attr {
			case "value", "type", "required", "disabled", "readonly", "min", "max", "step", "checked", "name", "form": return true
			}
		case .Required, .Optional: return what.attr == "required" || what.attr == "type"
		case .Read_Write, .Read_Only: return what.attr == "readonly" || what.attr == "disabled" || what.attr == "type" || what.attr == "contenteditable"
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
	c.work += int(s.count)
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
			if p.kind == .Any || p.kind == .Not || p.kind == .Has || p.kind == .Host {
				for other := p.list; other != 0; other = c.selectors[other].next {
					inner, inside := selector_reads(c, other, what, id, depth + 1)
					if !inside {
						continue
					}
					if p.kind == .Has {
						inner = {.Page}
					}
					if p.kind == .Host && p.folds { // the hosts in it
						inner += {.Inside}
						direct = true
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
		if what.order && to < len(all) && (all[to].kind == .Next || all[to].kind == .Later) { // another one is in front of it
			direct = true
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
	first_start := c.starts_count
	if c.marks.moved && !c.marks.all {
		kids_mark(c)
	}
	// What is replaced stays in the tables, so now and then all begins anew.
	is_full :: proc "contextless" (count, most: int) -> bool {
		return count > most - most / 8
	}
	if c.cut || c.marks.all || is_full(c.style_count, len(c.styles)) || is_full(c.rare_count, len(c.rares)) || is_full(c.scope_count, len(c.scopes)) ||
	   is_full(c.custom_count, len(c.customs)) || is_full(c.used, len(c.bytes)) ||
	   is_full(c.calcs_count, len(c.calcs)) || is_full(c.calcs_used, len(c.calcs_bytes)) || c.quotes_count > QUOTES_MOST / 2 {
		styles_make(c)
		return .Places
	}
	c.all_steps, c.has_left, c.animate_left, c.find_left = 0, HAS_ALL_STEPS_MOST, ANIMATE_STEPS_MOST, FIND_STEPS_MOST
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
		if first := html.flat_first(d, id); first != 0 && is_shown && marked(c.marks.paths, id) {
			above_note(c, id, true)
			id = first
			continue
		}
		id = after(c, id)
	}
	marks_clear(c)
	return max(changed, starts_settle(c, first_start))
}

// Makes the style of one element. If it is another one, those in it are next.
@(private)
style_again :: proc "contextless" (c: ^Sheets, id: Id) -> (changed: Changed) {
	n := &c.d.nodes[id]
	old := n.user
	root_font := c.root_font
	if id == c.d.html {
		c.root_font = root_font_first(c)
	}
	style_from, rare_from, scope_from, custom_from, used_from := c.style_count, c.rare_count, c.scope_count, c.custom_count, c.used
	made := style_noted(c, id, old)
	if made == 0 {
		return .Places // there is no room, and c.cut says so
	}
	if id == c.d.html {
		c.root_font = root_font_of(&c.styles[made])
	}
	count := c.style_count - style_from
	from, to := &c.styles[old], &c.styles[made]
	was_shown := old != 0 && from.word[.Display] != .None
	is_shown := to.word[.Display] != .None
	size, contains := from.size, rare_of(c, from).contains // copies, as that place gets the new one
	has_same_parts := old != 0 && (from.before != 0) == (to.before != 0) && (from.after != 0) == (to.after != 0) && (from.letter != 0) == (to.letter != 0) && (from.marker != 0) == (to.marker != 0)
	if has_same_parts {
		pairs := [5][2]u32 {
			{old, made}, {from.before, to.before}, {from.after, to.after},
			{old + u32(from.letter), made + u32(to.letter)} if to.letter != 0 else {},
			{old + u32(from.marker), made + u32(to.marker)} if to.marker != 0 else {},
		}
		for pair in pairs {
			if pair[1] != 0 {
				if s := &c.styles[pair[1]]; s.lined == made { // which will be where the old one is
					s.lined = old
				}
				changed = max(changed, style_compare(c, pair[0], pair[1]))
			}
		}
		if changed == .Nothing {
			c.rare_count, c.scope_count, c.custom_count, c.used = rare_from, scope_from, custom_from, used_from
		} else { // where the old ones are, as what was drawn has their numbers
			for pair in pairs {
				if pair[1] != 0 {
					other := &c.styles[pair[0]]
					before, after, letter, marker := other.before, other.after, other.letter, other.marker
					other^ = c.styles[pair[1]]
					other.before, other.after, other.letter, other.marker = before, after, letter, marker
				}
			}
			if changed == .Colors && c.has_letters { // those that lib:web/layout makes have to be made again
				changed = .Places
			}
		}
		c.style_count = style_from
		n.user = old
	} else {
		changed = .Places
		// All is laid out again, so the styles that lib:web/layout has added are of no use any more.
		shift := u32(style_from - c.made_count)
		for i in 0 ..< count {
			c.styles[c.made_count + i] = c.styles[style_from + i]
			if s := &c.styles[c.made_count + i]; s.lined >= u32(style_from) {
				s.lined -= shift
			}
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
	case id == c.d.html && root_font != c.root_font, is_container && (changed == .Places || size != now.size):
		mark_inside(c, id)
	case:
		for at := html.flat_first(c.d, id); at != 0; at = html.flat_next(c.d, at) {
			if c.d.nodes[at].kind == .Element {
				mark(c, at)
			}
		}
	}
	return
}

// What is in something that is not shown has no style, and neither has what a slot in there shows, which is in another tree.
@(private)
styles_drop :: proc "contextless" (c: ^Sheets, top: Id) {
	d := c.d
	for at := top; at != 0; at = html.all_following(d, at, top) {
		c.work += 1
		n := &d.nodes[at]
		if at != top && n.kind != .Fragment { // that has the sheets of its tree
			n.user = 0
		}
		if !html.is_slot(n) {
			continue
		}
		for shown := n.content; shown != 0; shown = html.flat_next(d, shown) {
			if d.nodes[shown].user != 0 { // or hosts in hosts would be gone through twice as often with each
				d.nodes[shown].user = 0
				styles_drop(c, shown)
			}
		}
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
	same(c, &a.text_shadow, &b.text_shadow)
	same(c, &a.emphasis.text, &b.emphasis.text)
	if a.quotes != b.quotes && min(a.quotes, b.quotes) > 1 && text_of(c, c.quotes[a.quotes]) == text_of(c, c.quotes[b.quotes]) {
		b.quotes = a.quotes
	}
	is_same := scopes_same(c, a.scope, b.scope)
	a.before, a.after, a.letter, a.marker, a.scope = b.before, b.after, b.letter, b.marker, b.scope
	if a.rare != 0 && b.rare != 0 {
		r, s := c.rares[a.rare], c.rares[b.rare]
		#assert(offset_of(Rare, ratio) % size_of(Span) == 0) // all in front of it are places in a sheet
		x, y := ([^]Span)(&r), ([^]Span)(&s)
		for i in 0 ..< int(offset_of(Rare, ratio)) / size_of(Span) {
			same(c, &x[i], &y[i])
		}
		same(c, &r.container_name, &s.container_name)
		is_out :: proc "contextless" (s: ^Style) -> bool {
			return s.word[.Position] == .Absolute || s.word[.Position] == .Fixed
		}
		if is_out(&a) && is_out(&b) { // the layout has worked these out, and does it again if it has to
			for text, i in s.anchored {
				if text.count > 0 && text == r.anchored[i] {
					b.length[Lengths(i)] = a.length[Lengths(i)]
					c.styles[new].length[Lengths(i)] = a.length[Lengths(i)]
				}
			}
		}
		if r == s {
			b.rare = a.rare
		}
	}
	if a.rare != b.rare {
		return .Places
	}
	if (a.look.lines != {}) != (b.look.lines != {}) && rare_of(c, &b).line_inset != {} { // the layout says where these end
		return .Places
	}
	a.risen, a.apart = b.risen, b.apart // which are from the last layout, and stay as long as there is no other one
	c.styles[new].risen, c.styles[new].apart = c.styles[old].risen, c.styles[old].apart
	if a == b {
		return .Nothing if is_same else .Colors // it is for those in it to say what other variables do
	}
	for color, p in b.color {
		if (a.color[p] >> 24 != 0) != (color >> 24 != 0) { // what cannot be seen at all is not laid out
			return .Places
		}
	}
	a.color, a.tint, a.decoration, a.look, a.under, a.lined = b.color, b.tint, b.decoration, b.look, b.under, b.lined // only painting reads these, and the pointer the next one
	a.text_shadow, a.transitions = b.text_shadow, b.transitions
	a.emphasis.color, a.emphasis.has_color = b.emphasis.color, b.emphasis.has_color
	a.word[.Pointer_Events], a.word[.Scrollbar_Width] = b.word[.Pointer_Events], b.word[.Scrollbar_Width]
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
		if one == other {
			continue
		}
		if one.count > 0 || other.count > 0 || text_of(c, one.name) != text_of(c, other.name) || text_of(c, one.value) != text_of(c, other.value) {
			return false
		}
	}
	return true
}
