#+vet !unused-procedures
package css

import "lib:checksum"
import "lib:strings"
import "lib:web/html"

// Selectors. https://www.w3.org/TR/selectors-4/

@(private)
Part_Kind :: enum u8 {
	Universal,
	Tag,
	Class,
	Named, // #id
	Attr, // [name], and the rest with a value
	Attr_Is,
	Attr_Word,
	Attr_Dash,
	Attr_Starts,
	Attr_Ends,
	Attr_Has,
	Link,
	Visited,
	Root,
	Empty,
	State,
	Enabled,
	Disabled,
	Nth, // child, by `step` and `offset`
	Nth_Last,
	Nth_Type,
	Nth_Last_Type,
	Lang, // or, if it `folds`, :dir()
	Any_Link,
	Any, // :is(), :where() and &, of the selectors from `list` on
	Not,
	Has, // :has(), of the selectors from `list` on
	Scope, // the element that a question is about: see Question
	Anchor, // the element that a :has() is about, at the left end of each selector in it
	Never, // what there is nothing of here
	Host, // :host, and with a list :host() or, if it `folds`, :host-context(). See shadow.odin
	// What joins two compounds. They are read from right to left, so the next one is the one before.
	Descendant,
	Child,
	Next,
	Later,
	Slotted, // the <slot> that shows it
}

// Which attributes with its name a selector is about. https://www.w3.org/TR/selectors-4/#attrnmsp
@(private)
Among :: enum u8 {
	Bare, // the one without a namespace
	Any,
	Named, // the one with that in `space`
}

Part :: struct {
	kind:   Part_Kind,
	folds:  bool, // the value of an attribute in any case
	folds_html: bool, // the same, but only at an element of HTML, and for an attribute without a namespace
	among:  Among,
	only_html: bool, // an attribute only counts at an element of HTML
	tag:    html.Tag,
	name:   Span,
	value:  Span,
	space:  Span, // of an attribute, for .Named
	step, offset: i16,
	list:   u32, // the first selector of a list in ( )
	state:  State,
}

// What the user brings about. https://www.w3.org/TR/selectors-4/#useraction-pseudos
State :: enum u8 {
	Hover, // also of all that it is in, as the next two
	Active,
	Focus_Within,
	Focus,
	Focus_Visible,
	Checked, // https://www.w3.org/TR/selectors-4/#checked
	Placeholder_Shown,
	Defined, // https://html.spec.whatwg.org/multipage/semantics-other.html#selector-defined
	Valid, // https://www.w3.org/TR/selectors-4/#validity-pseudos
	Invalid,
	Required, // https://www.w3.org/TR/selectors-4/#opt-pseudos
	Optional,
	Read_Write, // https://www.w3.org/TR/selectors-4/#rw-pseudos
	Read_Only,
	Popover_Open, // https://html.spec.whatwg.org/multipage/semantics-other.html#selector-popover-open
	Custom, // :state(), with the name in the value. https://html.spec.whatwg.org/multipage/semantics-other.html#selector-custom
}

@(private)
Pseudo :: enum u8 {
	None,
	Before,
	After,
	First_Letter,
	Marker, // of a list item
	Scroll_Bar, // ::-webkit-scrollbar, only for whether there is one
	Other, // one that is not drawn here
}

// Whether a selector ends in a pseudo-element of a view transition.
// https://drafts.csswg.org/css-view-transitions-1/#pseudo
@(private)
Scene :: enum u8 {
	None,
	Root, // ::view-transition
	Named, // one with the name of a part in ( )
}

Selector :: struct {
	first:       u32, // of its parts, the rightmost compound first
	count:       u16,
	layer:       u16,
	query:       u16, // the @container around it, or 0
	above:       [3]u16, // what some elements around the one that it fits have, or 0: see Above
	specificity: u32,
	decl_first, decl_count: u32,
	next:        u32, // in its bucket, or in the list of :is() or :has()
	pseudo:      Pseudo,
	top:         bool, // it is not in another one
	slotted:     bool, // it has a ::slotted()
	scene:       Scene,
	origin:      Origin,
	local:       u16, // the sheet for shadow trees that it is in, or 0 for the page
}

@(private)
PARTS_MOST :: 48 // our choice: in one selector
@(private)
NEST_MOST  :: 4 // our choice: lists in lists

// A list, for a rule. False if one of them is not valid. https://www.w3.org/TR/selectors-4/#invalid
// `most` is the specificity of all, without those of ::before and its like.
@(private)
selectors_read :: proc "contextless" (c: ^Sheets, from, to: int, most: ^u32) -> bool {
	r := Reader{c, from, to}
	for {
		selector_count, part_count := c.selector_count, c.part_count
		number, end, ok := selector_read(&r, 0)
		if !ok || number == 0 {
			return false
		}
		s := &c.selectors[number]
		s.top = true
		if s.pseudo == .None {
			most^ = max(most^, s.specificity)
		}
		if choices := 0; c.sifts && !can_fit(c, number, true, &choices) {
			c.selector_count, c.part_count = selector_count, part_count
		}
		if end.kind == .End {
			return true
		}
	}
}

// One selector, up to a comma, a ) or the end. A relative one can begin with a > + or ~, and is about an Anchor.
// https://www.w3.org/TR/selectors-4/#relative
@(private)
selector_read :: proc "contextless" (r: ^Reader, nest: int, relative := false) -> (number: u32, end: Token, ok: bool) {
	c := r.c
	compounds: [PARTS_MOST]Part = --- // in the order of the text
	count := 0
	s := Selector{origin = c.origin, layer = c.layer, query = c.query, local = c.local}
	starts: [PARTS_MOST]u8 // where each compound begins
	compound_count := 0
	joint := Part_Kind.Universal // Universal: there is none
	fresh := true // no part of this compound yet
	if nest == 0 && c.nest.inside {
		// Without an &, or with a > in front, it is about what is in the rule around.
		// https://www.w3.org/TR/css-nesting-1/#syntax
		ahead := r^
		first := next_solid(&ahead)
		joined := first.kind == .Delim && (first.char == '>' || first.char == '+' || first.char == '~')
		has_nest := false
		depth := 0
		for t := first; t.kind != .End && (t.kind != .Comma || depth > 0); t = next(&ahead) {
			has_nest |= t.kind == .Delim && t.char == '&'
			#partial switch t.kind {
			case .Open, .Function: depth += 1
			case .Close: depth -= 1
			}
		}
		if first.kind != .End && first.kind != .Comma && (joined || !has_nest) {
			compounds[0] = {kind = .Any, list = c.nest.list}
			s.specificity = c.nest.specificity
			count, compound_count, fresh = 1, 1, false
			joint = .Descendant
		}
	}
	if relative {
		compounds[0] = {kind = .Anchor}
		count, compound_count, fresh = 1, 1, false
		joint = .Descendant
	}
	loop: for {
		t := next(r)
		p := Part{}
		#partial switch t.kind {
		case .Ident, .Hash, .Open, .Delim:
			if s.slotted || s.pseudo != .None { // see pseudo_read. https://www.w3.org/TR/selectors-4/#pseudo-element-syntax
				return
			}
		case .Colon:
			if (s.slotted || s.pseudo != .None) && joint != .Universal {
				return
			}
		}
		#partial switch t.kind {
		case .End, .Comma:
			end = t
			break loop
		case .Close:
			end = t
			break loop
		case .Space:
			if !fresh && joint == .Universal {
				joint = .Descendant
			}
			continue
		case .Ident:
			name := text_of(c, t.text)
			p.kind = .Tag
			p.name = t.text
			p.tag = html.tag_find(name)
			if p.tag == .Unknown { // a name in capitals
				folded: [24]u8
				if len(name) <= len(folded) {
					for i in 0 ..< len(name) {
						folded[i] = html.lower(name[i])
					}
					p.tag = html.tag_find(string(folded[:len(name)]))
				}
			}
			s.specificity += 1
			if !fresh && joint == .Universal && !(compounds[count - 1].kind == .Any && compounds[count - 1].folds) {
				return
			}
		case .Hash:
			p.kind, p.name = .Named, t.text
			s.specificity += 1 << 20
		case .Colon:
			part_ok: bool
			p, part_ok = pseudo_read(r, &s, nest)
			if !part_ok {
				return
			}
			if p.kind == .Slotted { // `a::slotted(b)`: a b that is in the slot a
				if fresh || joint != .Universal { // any slot
					if count + 2 >= PARTS_MOST {
						return
					}
					if !fresh {
						compounds[count] = {kind = joint}
						count += 1
					}
					starts[compound_count] = u8(count)
					compounds[count] = {kind = .Universal}
					count += 1
					compound_count += 1
				}
				p.kind, joint, fresh = .Any, .Slotted, false
			}		case .Open:
			if t.char != '[' {
				return
			}
			p = attr_read(r) or_return
			s.specificity += 1 << 10
		case .Delim:
			switch t.char {
			case '*': p.kind = .Universal
			case '&': // https://www.w3.org/TR/css-nesting-1/#nest-selector
				p = {kind = .Any, list = c.nest.list, folds = true} if c.nest.inside else {kind = .Root}
				s.specificity += c.nest.specificity
			case '.':
				t = next(r)
				if t.kind != .Ident {
					return
				}
				p.kind, p.name = .Class, t.text
				s.specificity += 1 << 10
			case '>', '+', '~':
				if fresh || (joint != .Universal && joint != .Descendant) {
					return
				}
				joint = .Child if t.char == '>' else .Next if t.char == '+' else .Later
				continue
			case: return
			}
		case: return
		}
		if fresh || joint != .Universal {
			if count + 1 >= PARTS_MOST {
				return
			}
			if !fresh {
				compounds[count] = {kind = joint}
				count += 1
			}
			starts[compound_count] = u8(count)
			compound_count += 1
			joint, fresh = .Universal, false
		}
		if count == PARTS_MOST {
			return
		}
		compounds[count] = p
		count += 1
	}
	if fresh || (joint != .Universal && joint != .Descendant) || (relative && count == 1) {
		return
	}
	if c.selector_count == len(c.selectors) || c.part_count + count > len(c.parts) {
		c.cut = true
		return
	}
	s.first = u32(c.part_count)
	s.count = u16(count)
	last := count
	for i := compound_count - 1; i >= 0; i -= 1 {
		begin_ := int(starts[i])
		for p in compounds[begin_:last] {
			c.parts[c.part_count] = p
			c.part_count += 1
		}
		if i > 0 { // the joint in front of it
			c.parts[c.part_count] = compounds[begin_ - 1]
			c.part_count += 1
			last = begin_ - 1
		}
	}
	number = u32(c.selector_count)
	c.selectors[number] = s
	c.selector_count += 1
	return number, end, true
}

// https://www.w3.org/TR/selectors-4/#attribute-selectors
@(private)
attr_read :: proc "contextless" (r: ^Reader) -> (p: Part, ok: bool) {
	t := next_solid(r)
	// https://www.w3.org/TR/css-namespaces-3/#css-qnames, with no space in it
	if t.kind == .Delim && t.char == '*' {
		if t = next(r); t.kind != .Delim || t.char != '|' {
			return
		}
		p.among = .Any
		t = next(r)
	} else if t.kind == .Delim && t.char == '|' {
		t = next(r)
	} else if t.kind == .Ident && peek(r) == '|' && peek(r, 1) != '=' {
		p.among = .Named
		p.space = namespace_find(r.c, text_of(r.c, t.text)) or_return
		r.at += 1
		t = next(r)
	}
	if t.kind != .Ident {
		return
	}
	p.kind, p.name = .Attr, t.text
	for &c in r.c.bytes[t.text.at:][:t.text.count] {
		c = html.lower(c)
	}
	t = next_solid(r)
	if t.kind == .Close {
		p.only_html = r.c.origin == .Browser // `hidden` and `popover` mean nothing to an <svg>, but <math> has a `dir`
		return p, true
	}
	if t.kind != .Delim {
		return
	}
	sign := t.char
	if sign != '=' {
		t = next(r)
		if t.kind != .Delim || t.char != '=' {
			return
		}
	}
	switch sign {
	case '=': p.kind = .Attr_Is
	case '~': p.kind = .Attr_Word
	case '|': p.kind = .Attr_Dash
	case '^': p.kind = .Attr_Starts
	case '$': p.kind = .Attr_Ends
	case '*': p.kind = .Attr_Has
	case: return
	}
	t = next_solid(r)
	if t.kind != .Ident && t.kind != .String {
		return
	}
	p.value = t.text
	p.folds_html = value_folds(text_of(r.c, p.name))
	t = next_solid(r)
	if t.kind == .Ident {
		how := text_of(r.c, t.text)
		p.folds, p.folds_html = html.same(how, "i"), false
		if !p.folds && !html.same(how, "s") {
			return
		}
		t = next_solid(r)
	}
	return p, t.kind == .Close
}

// Whether the values of an attribute are the same in any case.
// https://html.spec.whatwg.org/multipage/semantics-other.html#case-sensitivity-of-selectors
// (Limit: in a document of XML too.)
@(private)
value_folds :: proc "contextless" (name: string) -> bool {
	switch name {
	case "accept", "accept-charset", "align", "alink", "axis", "bgcolor", "charset", "checked", "clear", "codetype", "color", "compact",
	     "declare", "defer", "dir", "direction", "disabled", "enctype", "face", "frame", "hreflang", "http-equiv", "lang", "language",
	     "link", "media", "method", "multiple", "nohref", "noresize", "noshade", "nowrap", "readonly", "rel", "rev", "rules", "scope",
	     "scrolling", "selected", "shape", "target", "text", "type", "valign", "valuetype", "vlink":
		return true
	}
	return false
}

/*
Selectors that are no rule of a sheet, for querySelector and such: https://dom.spec.whatwg.org/#scope-match-a-selectors-string

They stand behind those of the sheets, and are gone with `question_end`. Nothing may be done to the sheets and the styles
until then.
*/
Question :: struct {
	first, last: u32, // of its selectors
	used, selector_count, part_count: int, // of the tables before
	cut: bool,
}

@(private)
QUESTION_STEPS_MOST :: 1_000_000 // our choice, for all selectors of one question and one element

// `scope` is what :scope means. False if it is not valid, or there is no room for it, which `question_end` returns.
question_begin :: proc "contextless" (c: ^Sheets, text: string, scope: Id) -> (q: Question, ok: bool) {
	q = {used = c.used, selector_count = c.selector_count, part_count = c.part_count, cut = c.cut}
	nest, origin, layer, query := c.nest, c.origin, c.layer, c.query
	c.nest, c.origin, c.layer, c.query, c.in_has, c.scope, c.cut = {}, .Author, 0, 0, false, scope, false
	c.all_steps, c.has_left = 0, HAS_ALL_STEPS_MOST
	kept := keep(c, text)
	if int(kept.count) == len(text) {
		q.first = u32(c.selector_count)
		most: u32
		ok = selectors_read(c, q.used, c.used, &most)
		q.last = u32(c.selector_count)
	} else {
		c.cut = true
	}
	c.nest, c.origin, c.layer, c.query = nest, origin, layer, query
	return
}

question_fits :: proc "contextless" (c: ^Sheets, q: ^Question, id: Id) -> bool {
	work := c.work
	for number in q.first ..< q.last {
		if c.work - work > QUESTION_STEPS_MOST {
			break
		}
		if s := &c.selectors[number]; s.top && s.pseudo == .None {
			c.steps = 0
			if fits(c, number, id) {
				return true
			}
		}
	}
	return false
}

question_end :: proc "contextless" (c: ^Sheets, q: ^Question) -> (had_room: bool) {
	had_room = !c.cut
	c.used, c.selector_count, c.part_count, c.cut, c.scope, c.in_has = q.used, q.selector_count, q.part_count, q.cut, 0, false
	return
}

// Behind a colon
@(private)
pseudo_read :: proc "contextless" (r: ^Reader, s: ^Selector, nest: int) -> (p: Part, ok: bool) {
	c := r.c
	t := next(r)
	element := false
	if t.kind == .Colon {
		element = true
		t = next(r)
	}
	name := text_of(c, t.text)
	if s.scene != .None && (element || s.scene == .Root || t.kind != .Ident || !html.same(name, "only-child")) {
		return
	}
	is_before, is_after := html.same(name, "before"), html.same(name, "after")
	if element || (t.kind == .Ident && (is_before || is_after || html.same(name, "first-line") || html.same(name, "first-letter"))) {
		if t.kind == .Function {
			if element && nest == 0 && s.pseudo == .None && html.same(name, "slotted") { // https://drafts.csswg.org/css-scoping-1/#slotted-pseudo
				most: u32
				p.kind = .Slotted
				p.list, most = list_read(r, nest, false, false) or_return
				s.specificity += 1 + most
				s.slotted = true
				return p, true
			}
			if is_scene_part(name) {
				if s.pseudo != .None || !scene_name_read(r) {
					return
				}
				s.scene = .Named
			} else if html.same(name, "view-transition") {
				return
			} else {
				block_skip(r)
			}
		} else if t.kind != .Ident || is_scene_part(name) {
			return
		} else if html.same(name, "view-transition") {
			if s.pseudo != .None {
				return
			}
			s.scene = .Root
		}
		s.specificity += 1
		if html.same(name, "marker") {
			s.pseudo = .Marker if s.pseudo == .None else .Other // our choice: the marker of a ::before is not known here
			return {}, true
		}
		s.pseudo = .Before if is_before else .After if is_after else .First_Letter if html.same(name, "first-letter") else .Scroll_Bar if html.same(name, "-webkit-scrollbar") else .Other
		return {}, true
	}
	// Only a pseudo-element can follow, or a choice between selectors. https://drafts.csswg.org/css-scoping-1/#slotted-pseudo
	if s.slotted && (t.kind != .Function || !html.same(name, "is") && !html.same(name, "where") && !html.same(name, "not") && !html.same(name, "matches")) {
		return
	}
	if t.kind == .Ident {
		s.specificity += 1 << 10
		switch {
		// Where the user was is only for our own sheet, or a page could ask for it with a picture.
		// https://www.w3.org/TR/selectors-4/#link
		case html.same(name, "link"):        p.kind = .Link if c.origin == .Browser else .Any_Link
		case html.same(name, "any-link"):    p.kind = .Any_Link
		case html.same(name, "visited"):     p.kind = .Visited if c.origin == .Browser else .Never
		case html.same(name, "root"):        p.kind = .Root
		case html.same(name, "empty"):       p.kind = .Empty
		case html.same(name, "hover"):       p.kind, p.state = .State, .Hover
		case html.same(name, "active"):      p.kind, p.state = .State, .Active
		case html.same(name, "focus"):       p.kind, p.state = .State, .Focus
		case html.same(name, "focus-visible"): p.kind, p.state = .State, .Focus_Visible
		case html.same(name, "focus-within"):  p.kind, p.state = .State, .Focus_Within
		case html.same(name, "checked"):     p.kind, p.state = .State, .Checked
		case html.same(name, "placeholder-shown"): p.kind, p.state = .State, .Placeholder_Shown
		case html.same(name, "defined"):     p.kind, p.state = .State, .Defined
		case html.same(name, "enabled"):     p.kind = .Enabled
		case html.same(name, "disabled"):    p.kind = .Disabled
		case html.same(name, "first-child"): p.kind, p.offset = .Nth, 1
		case html.same(name, "last-child"):  p.kind, p.offset = .Nth_Last, 1
		case html.same(name, "first-of-type"): p.kind, p.offset = .Nth_Type, 1
		case html.same(name, "last-of-type"):  p.kind, p.offset = .Nth_Last_Type, 1
		case html.same(name, "only-child"):  p.kind, p.value = .Nth, {1, 1} // see part_fits
			p.offset = 1
		case html.same(name, "only-of-type"): p.kind, p.value = .Nth_Type, {1, 1}
			p.offset = 1
		case html.same(name, "target"),
		     html.same(name, "indeterminate"), html.same(name, "autofill"),
		     html.same(name, "fullscreen"), html.same(name, "modal"): p.kind = .Never
		case html.same(name, "popover-open"): p.kind, p.state = .State, .Popover_Open
		case html.same(name, "scope"): p.kind = .Scope if c.scope != 0 else .Root
		case html.same(name, "valid"):      p.kind, p.state = .State, .Valid
		case html.same(name, "invalid"):    p.kind, p.state = .State, .Invalid
		case html.same(name, "required"):   p.kind, p.state = .State, .Required
		case html.same(name, "optional"):   p.kind, p.state = .State, .Optional
		case html.same(name, "read-write"): p.kind, p.state = .State, .Read_Write
		case html.same(name, "read-only"):  p.kind, p.state = .State, .Read_Only
		case html.same(name, "default"): p.kind = .Never
		case html.same(name, "host"): p.kind = .Host
		case: return
		}
		return p, true
	}
	if t.kind != .Function {
		return
	}
	nth := html.same(name, "nth-child") ? Part_Kind.Nth : html.same(name, "nth-last-child") ? .Nth_Last : .Universal
	nth = html.same(name, "nth-of-type") ? .Nth_Type : html.same(name, "nth-last-of-type") ? .Nth_Last_Type : nth
	if nth != .Universal {
		s.specificity += 1 << 10
		from := r.at
		block_skip(r)
		p.kind = nth
		p.step, p.offset, ok = nth_read(string(c.bytes[from:max(r.at - 1, from)]))
		return p, ok
	}
	if html.same(name, "lang") {
		s.specificity += 1 << 10
		t = next_solid(r)
		p.kind, p.value = .Lang, t.text
		block_skip(r)
		return p, t.kind == .Ident || t.kind == .String
	}
	if html.same(name, "dir") { // https://www.w3.org/TR/selectors-4/#the-dir-pseudo
		s.specificity += 1 << 10
		t = next_solid(r)
		p.kind, p.value, p.folds = .Lang, t.text, true
		end := next_solid(r)
		return p, t.kind == .Ident && end.kind == .Close
	}
	if html.same(name, "state") {
		s.specificity += 1 << 10
		t = next_solid(r)
		p.kind, p.state, p.value = .State, .Custom, t.text
		end := next_solid(r)
		return p, t.kind == .Ident && end.kind == .Close
	}
	if is_context := html.same(name, "host-context"); (is_context || html.same(name, "host")) && nest < NEST_MOST {
		most: u32
		p.kind, p.folds = .Host, is_context
		p.list, most = list_read(r, nest, false, false) or_return
		s.specificity += 1 << 10 + most
		c.has_context |= is_context
		return p, true
	}
	is_not, is_where, is_has := html.same(name, "not"), html.same(name, "where"), html.same(name, "has")
	if !is_not && !is_where && !is_has && !html.same(name, "is") && !html.same(name, "matches") || nest == NEST_MOST {
		return
	}
	p.kind = .Not if is_not else .Has if is_has else .Any
	if is_has { // https://www.w3.org/TR/selectors-4/#relational: there is none in another one
		if c.in_has {
			return
		}
		c.in_has = true
	}
	defer if is_has {
		c.in_has = false
	}
	most: u32
	p.list, most = list_read(r, nest, !is_not && !is_has, is_has) or_return
	if !is_where {
		s.specificity += most
	}
	return p, true
}

// The pseudo-elements of a view transition that are one for each name
@(private)
is_scene_part :: proc "contextless" (name: string) -> bool {
	for one in ([?]string{"view-transition-group", "view-transition-group-children", "view-transition-image-pair", "view-transition-old", "view-transition-new"}) {
		if html.same(name, one) {
			return true
		}
	}
	return false
}

// A name or a *, and classes, up to the end of the function.
// https://drafts.csswg.org/css-view-transitions-2/#typedef-pt-name-and-class-selector
@(private)
scene_name_read :: proc "contextless" (r: ^Reader) -> bool {
	t := next_solid(r)
	if t.kind == .Ident && !is_reserved(text_of(r.c, t.text)) || t.kind == .Delim && t.char == '*' {
		t = next(r)
	} else if t.kind != .Delim || t.char != '.' {
		return false
	}
	for t.kind == .Delim && t.char == '.' {
		if next(r).kind != .Ident {
			return false
		}
		t = next(r)
	}
	if t.kind == .Space {
		t = next_solid(r)
	}
	return t.kind == .End || t.kind == .Close && t.char == ')'
}

// Whether no name that a page makes up can be that. https://www.w3.org/TR/css-values-4/#custom-idents
@(private)
is_reserved :: proc "contextless" (name: string) -> bool {
	for one in ([?]string{"inherit", "initial", "unset", "revert", "revert-layer", "revert-rule", "default"}) {
		if html.same(name, one) {
			return true
		}
	}
	return false
}

// The selectors in the ( ) of a function, up to its end, and the highest specificity of them
@(private)
list_read :: proc "contextless" (r: ^Reader, nest: int, forgives, relative: bool) -> (list, most: u32, ok: bool) {
	c := r.c
	last := u32(0)
	for {
		start := r.at
		number, end, fine := selector_read(r, nest + 1, relative)
		if !fine || c.selectors[number].pseudo != .None { // https://www.w3.org/TR/selectors-4/#matches: no pseudo-elements
			if !forgives || c.strict {
				return
			}
			// One that is not valid does not spoil the others.
			// https://www.w3.org/TR/selectors-4/#typedef-forgiving-selector-list
			r.at = start
			depth := 0
			for {
				end = next(r)
				if end.kind == .End || (depth == 0 && (end.kind == .Comma || end.kind == .Close)) {
					break
				}
				#partial switch end.kind {
				case .Open, .Function: depth += 1
				case .Close: depth -= 1
				}
			}
			if end.kind == .Comma {
				continue
			}
			break
		}
		if last == 0 {
			list = number
		} else {
			c.selectors[last].next = number
		}
		last = number
		most = max(most, c.selectors[number].specificity)
		if end.kind == .Close {
			break
		}
		if end.kind != .Comma {
			return
		}
	}
	return list, most, true
}

// https://www.w3.org/TR/css-syntax-3/#anb-syntax
@(private)
nth_read :: proc "contextless" (text: string) -> (step, offset: i16, ok: bool) {
	small: [24]u8
	n := 0
	for i in 0 ..< len(text) {
		if html.is_space(text[i]) {
			continue
		}
		if n == len(small) {
			return
		}
		small[n] = html.lower(text[i])
		n += 1
	}
	s := string(small[:n])
	switch s {
	case "odd":  return 2, 1, true
	case "even": return 2, 0, true
	}
	at := 0
	number :: proc "contextless" (s: string, at: ^int) -> (value: int, digits: int) {
		sign := 1
		if at^ < len(s) && (s[at^] == '-' || s[at^] == '+') {
			sign = -1 if s[at^] == '-' else 1
			at^ += 1
		}
		for at^ < len(s) && strings.is_digit(s[at^]) {
			value = min(value * 10 + int(s[at^] - '0'), 30000)
			digits += 1
			at^ += 1
		}
		value *= sign
		if digits == 0 {
			value = sign
		}
		return
	}
	a, digits := number(s, &at)
	if at < len(s) && s[at] == 'n' {
		at += 1
		step = i16(a)
		if at == len(s) {
			return step, 0, true
		}
		b, more := number(s, &at)
		return step, i16(b), more > 0 && at == len(s)
	}
	return 0, i16(a), digits > 0 && at == len(s)
}

// -- Finding the rules of an element --

@(private)
hash :: proc "contextless" (kind: Part_Kind, text: string) -> u32 {
	return checksum.fnv32a(text, checksum.FNV32 ~ u32(kind))
}

// Where the rules with that hash are. Each sheet for shadow trees has its own, so that no element looks at those of others.
@(private)
bucket_of :: #force_inline proc "contextless" (hash: u32, local: u16) -> u32 {
	h := (hash ~ u32(local) * 0x9E37_79B1) * checksum.FNV32_PRIME if local != 0 else hash
	return (h ~ h >> 15) % BUCKETS
}

@(private)
rarest :: proc "contextless" (c: ^Sheets, s: ^Selector, best: ^Part, depth: int) {
	for p in c.parts[s.first:][:s.count] {
		if p.kind >= .Descendant {
			break
		}
		if p.kind == .Host {
			best^ = p
			return
		}
		if p.kind == .Named || (p.kind == .Class && best.kind != .Named) || (p.kind == .Tag && best.kind == .Universal) {
			best^ = p
		}
		// A list of one, as & often is, says as much as that one.
		if p.kind == .Any && p.list != 0 && c.selectors[p.list].next == 0 && depth < DEPTH_MOST {
			rarest(c, &c.selectors[p.list], best, depth + 1)
		}
	}
}

// By what is rarest in its last compound: an id, a class, or the name of the element
@(private)
bucket_add :: proc "contextless" (c: ^Sheets, number: u32) {
	s := &c.selectors[number]
	best := Part{}
	rarest(c, s, &best, 0)
	at := hash(.Universal, "")
	#partial switch best.kind {
	case .Host: at = hash(.Host, "")
	case .Named, .Class: at = hash(best.kind, text_of(c, best.name))
	case .Tag: at = hash(.Tag, html.tag_names[best.tag]) if best.tag != .Unknown else at
	}
	above_find(c, s)
	bucket := bucket_of(at, s.local)
	s.next = c.buckets[bucket]
	c.buckets[bucket] = number
}

/*
How often each name, id and class is found in what is around the element that gets its style, by a hash of them. Most
rules such as `.menu a` are for another part of the page, and this says so without a walk up the tree: a Bloom filter
that can forget. https://en.wikipedia.org/wiki/Counting_Bloom_filter
*/
Above :: [4096]u16

@(private)
above_hash :: proc "contextless" (kind: Part_Kind, tag: html.Tag, text: string) -> u16 {
	h := checksum.FNV32 ~ u32(kind)
	if tag != .Unknown {
		h = (h ~ u32(tag)) * checksum.FNV32_PRIME
	} else {
		for c in transmute([]u8)text {
			h = (h ~ u32(html.lower(c))) * checksum.FNV32_PRIME // Where capitals count, others can be found too, which does no harm.
		}
	}
	return u16(max((h ~ h >> 13) % len(Above), 1))
}

// Notes what an element has when the styles of what is in it are next, and takes it back after them.
@(private)
above_note :: proc "contextless" (c: ^Sheets, id: Id, enters: bool) {
	add :: proc "contextless" (c: ^Sheets, at: u16, enters: bool) {
		if n := &c.above[at]; n^ < max(u16) { // or it would have forgotten how often, so it stays
			n^ += 1 if enters else max(u16)
		}
	}
	d := c.d
	n := &d.nodes[id]
	if n.kind != .Element {
		return
	}
	add(c, above_hash(.Tag, n.tag, html.name_of(d, id)), enters)
	for a in d.attrs[n.attrs:][:n.attr_count] {
		value := html.text_of(d, a.value)
		switch html.text_of(d, a.name) {
		case "id": add(c, above_hash(.Named, .Unknown, value), enters)
		case "class":
			for at := 0; at < len(value); at += 1 {
				from := at
				for at < len(value) && !html.is_space(value[at]) {
					at += 1
				}
				if at > from {
					add(c, above_hash(.Class, .Unknown, value[from:at]), enters)
				}
			}
		}
	}
}

// What of a selector `above_note` can say something about: the names, ids and classes behind a space or a `>`. What is
// before a `+` or `~` stands beside, and what is around that is around both.
@(private)
above_find :: proc "contextless" (c: ^Sheets, s: ^Selector) {
	count := 0
	is_above := false
	for &p in c.parts[s.first:][:s.count] {
		#partial switch p.kind {
		case .Descendant, .Child, .Slotted: is_above = true
		case .Next, .Later: is_above = false
		case .Tag, .Named, .Class:
			if is_above && count < len(s.above) {
				s.above[count] = above_hash(p.kind, p.tag if p.kind == .Tag else .Unknown, text_of(c, p.name))
				count += 1
			}
		}
	}
}

// Our choices, so that no sheet can hold up everything: how often parts of selectors are held against one element, and
// against all of them, after which each only gets a few. The front page of a project on GitHub has 8,000 and 4 million.
@(private)
STEPS_MOST     :: 50_000
@(private)
ALL_STEPS_MOST :: 30_000_000
@(private)
STEPS_LEAST    :: 1000
// The same for what :has() looks at. It has a count of its own, so that a long search does not cost an element the rules
// that are easy to find: for one :has() of one element, and for all of them.
@(private)
HAS_STEPS_MOST     :: 50_000
@(private)
HAS_ALL_STEPS_MOST :: 10_000_000

@(private)
element_before :: proc "contextless" (c: ^Sheets, id: Id) -> Id {
	at := c.d.nodes[id].before
	for at != 0 && c.d.nodes[at].kind != .Element {
		at = c.d.nodes[at].before
		c.work += 1
	}
	return at
}

@(private)
element_after :: proc "contextless" (c: ^Sheets, id: Id) -> Id {
	at := c.d.nodes[id].next
	for at != 0 && c.d.nodes[at].kind != .Element {
		at = c.d.nodes[at].next
		c.work += 1
	}
	return at
}

// https://www.w3.org/TR/selectors-4/#match-against-element
@(private)
fits :: proc "contextless" (c: ^Sheets, number: u32, id: Id) -> bool {
	s := &c.selectors[number]
	return parts_fit(c, c.parts[s.first:][:s.count], id)
}

@(private)
parts_fit :: proc "contextless" (c: ^Sheets, parts: []Part, id: Id) -> bool {
	c.steps += 1
	c.all_steps += 1
	c.work += 1
	if c.steps > (STEPS_MOST if c.all_steps < ALL_STEPS_MOST else STEPS_LEAST) {
		return false
	}
	for &p, i in parts {
		if p.kind < .Descendant {
			part_fits(c, &p, id) or_return
			continue
		}
		rest := parts[i + 1:]
		#partial switch p.kind {
		case .Child:
			up := element_above(c, id, rest)
			return up != 0 && parts_fit(c, rest, up)
		case .Next:
			before := element_before(c, id)
			return before != 0 && parts_fit(c, rest, before)
		case .Later:
			for at := element_before(c, id); at != 0; at = element_before(c, at) {
				if parts_fit(c, rest, at) {
					return true
				}
			}
			return false
		case .Slotted:
			slot := slot_in(c, id)
			return slot != 0 && parts_fit(c, rest, slot)
		}
		for up := element_above(c, id, rest); up != 0; up = element_above(c, up, rest) {
			if parts_fit(c, rest, up) {
				return true
			}
		}
		return false
	}
	return true
}

/*
Whether there is something in the page that one of the selectors of a :has() fits, seen from this element. The joint next
to the Anchor says where that can be: in the element, or beside it and in what stands there.
https://www.w3.org/TR/selectors-4/#relational
*/
@(private)
has_fits :: proc "contextless" (c: ^Sheets, list: u32, id: Id) -> (found: bool) {
	d := c.d
	kept, all := c.steps, c.all_steps
	from := max(STEPS_MOST - HAS_STEPS_MOST, STEPS_MOST - c.has_left)
	c.steps, c.all_steps = from, 0
	anchor := c.anchor
	c.anchor = id
	search: for number := list; number != 0; number = c.selectors[number].next {
		s := &c.selectors[number]
		joint := c.parts[s.first + u32(s.count) - 2].kind
		inside := joint == .Descendant || joint == .Child
		deep := joint == .Descendant // what it looks for can stand in one of the first elements
		beside := joint != .Next // or in more than the first one
		for p in c.parts[s.first:][:s.count - 2] {
			deep |= p.kind == .Descendant || p.kind == .Child
			beside |= p.kind == .Next || p.kind == .Later
		}
		first := element_after(c, id)
		if inside {
			first = d.nodes[id].first
			if first != 0 && d.nodes[first].kind != .Element {
				first = element_after(c, first)
			}
		}
		for one := first; one != 0; one = element_after(c, one) {
			for at := one; at != 0; at = html.following(d, at, one, skip = !deep) {
				if c.steps >= STEPS_MOST {
					break search
				}
				c.steps += 1
				c.work += 1
				if d.nodes[at].kind == .Element && fits(c, number, at) {
					found = true
					break search
				}
			}
			if !beside {
				break
			}
		}
	}
	c.has_left = max(c.has_left - (c.steps - from), 0)
	c.anchor, c.steps, c.all_steps = anchor, kept, all
	return
}

// What takes longer than most parts counts as more of them.
@(private)
steps_add :: proc "contextless" (c: ^Sheets, count: int) {
	c.steps += count
	c.all_steps += count
	c.work += count
}

@(private)
part_fits :: proc "contextless" (c: ^Sheets, p: ^Part, id: Id) -> bool {
	d := c.d
	n := &d.nodes[id]
	is_link :: proc "contextless" (d: ^html.Document, id: Id) -> bool {
		if t := d.nodes[id].tag; t != .A && t != .Area {
			return false
		}
		_, ok := html.attr(d, id, "href")
		return ok
	}
	// Many elements can share a very long list of attributes.
	attr_of :: proc "contextless" (c: ^Sheets, id: Id, name: string) -> (value: string, ok: bool) {
		c.work += int(c.d.nodes[id].attr_count >> 3)
		return html.attr(c.d, id, name)
	}
	switch p.kind {
	case .Universal: return true
	case .Tag:
		if n.space == .Other && n.tag == .Unknown { // where capitals count
			return text_of(c, p.name) == html.name_of(d, id)
		}
		return n.tag == p.tag if p.tag != .Unknown else n.tag == .Unknown && html.same(text_of(c, p.name), html.name_of(d, id))
	case .Class:
		value, _ := attr_of(c, id, "class")
		c.work += len(value) / 5
		return word_in(value, text_of(c, p.name), d.quirks)
	case .Named:
		value, ok := attr_of(c, id, "id")
		return ok && value == text_of(c, p.name)
	case .Attr, .Attr_Is, .Attr_Word, .Attr_Dash, .Attr_Starts, .Attr_Ends, .Attr_Has:
		if p.only_html && n.space != .None {
			return false
		}
		want := text_of(c, p.name)
		folds := p.folds || p.folds_html && n.space == .None
		if p.among == .Bare {
			have, ok := attr_of(c, id, want)
			return ok && value_fits(c, p, have, folds)
		}
		steps_add(c, int(n.attr_count >> 3))
		for a, i in d.attrs[n.attrs:][:n.attr_count] {
			key := html.text_of(d, a.name)
			if key != want && html.key_local(key) != want {
				continue
			}
			name := html.attr_name(d, id, i)
			if (name.local if name.space != "" else key) != want || p.among == .Named && name.space != text_of(c, p.space) {
				continue
			}
			if value_fits(c, p, html.text_of(d, a.value), folds if name.space == "" else p.folds) {
				return true
			}
		}
		return false
	case .Link:    return is_link(d, id) && (c.is_visited == nil || !c.is_visited(c.user_ptr, id))
	case .Visited: return is_link(d, id) && c.is_visited != nil && c.is_visited(c.user_ptr, id)
	case .Root:    return id == d.html
	case .Scope:   return id == c.scope
	case .Empty:
		for at := n.first; at != 0; at = d.nodes[at].next {
			if kind := d.nodes[at].kind; kind == .Element || kind == .Text && d.nodes[at].text.count > 0 {
				return false
			}
		}
		return true
	case .State:
		if p.state == .Custom {
			return c.has_state != nil && c.has_state(c.user_ptr, id, text_of(c, p.value))
		}
		if c.is_state != nil {
			return c.is_state(c.user_ptr, id, p.state)
		}
		_, checked := html.attr(d, id, "checked")
		return p.state == .Checked && checked && n.tag == .Input
	case .Enabled, .Disabled:
		if html.control_of(d, id) == .None && n.tag != .Option && n.tag != .Fieldset {
			return false
		}
		return html.is_disabled(d, id) == (p.kind == .Disabled)
	case .Nth, .Nth_Last, .Nth_Type, .Nth_Last_Type:
		of_type := p.kind == .Nth_Type || p.kind == .Nth_Last_Type
		backwards := p.kind == .Nth_Last || p.kind == .Nth_Last_Type
		step := element_after if backwards else element_before
		if p.step == 0 && p.offset == 1 { // the first or the last, without counting
			for at := step(c, id); at != 0; at = step(c, at) {
				if !of_type || d.nodes[at].tag == n.tag {
					return false
				}
			}
			if p.value.count == 1 { // the only one
				for at := element_after(c, id); at != 0; at = element_after(c, at) {
					if !of_type || d.nodes[at].tag == n.tag {
						return false
					}
				}
			}
			return true
		}
		place, passed := 1, 0
		for at := step(c, id); at != 0; at = step(c, at) {
			passed += 1
			if !of_type || d.nodes[at].tag == n.tag {
				place += 1
			}
		}
		steps_add(c, passed / 16)
		more := place - int(p.offset)
		return more == 0 if p.step == 0 else more % int(p.step) == 0 && more / int(p.step) >= 0
	case .Lang:
		want := text_of(c, p.value)
		if p.folds {
			return html.same(want, "rtl" if runs_from_right(d, id) else "ltr")
		}
		for at := id; at != 0; at = d.nodes[at].parent {
			if d.nodes[at].kind != .Element {
				break
			}
			if have, ok := html.attr(d, at, "lang"); ok {
				return len(have) >= len(want) && html.same(have[:len(want)], want) && (len(have) == len(want) || have[len(want)] == '-')
			}
		}
		return false
	case .Any_Link: return is_link(d, id)
	case .Any, .Not:
		for number := p.list; number != 0; number = c.selectors[number].next {
			if fits(c, number, id) {
				return p.kind == .Any
			}
		}
		return p.kind == .Not
	case .Host:   return host_fits(c, p, id)
	case .Has:    return has_fits(c, p.list, id)
	case .Anchor: return id == c.anchor
	case .Never, .Descendant, .Child, .Next, .Later, .Slotted:
	}
	return false
}

// By its attributes, as styles say nothing about that. What says `auto` counts as if it runs from the left, whatever text is in it.
// https://html.spec.whatwg.org/multipage/dom.html#the-directionality
@(private = "file")
runs_from_right :: proc "contextless" (d: ^html.Document, id: Id) -> bool {
	for at := id; at != 0 && d.nodes[at].kind == .Element; at = d.nodes[at].parent {
		if dir, ok := html.attr(d, at, "dir"); ok {
			if html.same(dir, "rtl") {
				return true
			}
			if html.same(dir, "ltr") || html.same(dir, "auto") {
				return false
			}
		}
	}
	return false
}

// Whether the value of an attribute is what a selector wants of it
@(private)
value_fits :: proc "contextless" (c: ^Sheets, p: ^Part, have: string, folds: bool) -> bool {
	want := text_of(c, p.value)
	c.work += len(have) / 8
	#partial switch p.kind {
	case .Attr_Is:     return part_same(have, want, folds)
	case .Attr_Word:   return word_in(have, want, folds)
	case .Attr_Dash:   return part_same(have, want, folds) || len(have) > len(want) && part_same(have[:len(want)], want, folds) && have[len(want)] == '-'
	case .Attr_Starts: return want != "" && len(have) >= len(want) && part_same(have[:len(want)], want, folds)
	case .Attr_Ends:   return want != "" && len(have) >= len(want) && part_same(have[len(have) - len(want):], want, folds)
	case .Attr_Has:
		steps_add(c, len(have) / 16)
		for i := 0; want != "" && i + len(want) <= len(have); i += 1 {
			if part_same(have[i:][:len(want)], want, folds) {
				return true
			}
		}
		return false
	}
	return true
}

@(private)
part_same :: proc "contextless" (a, b: string, folds: bool) -> bool {
	return a == b || (folds && html.same(a, b))
}

// Whether a word is in a list with spaces between
@(private)
word_in :: proc "contextless" (list, word: string, folds: bool) -> bool {
	for at := 0; at < len(list); {
		for at < len(list) && html.is_space(list[at]) {
			at += 1
		}
		from := at
		for at < len(list) && !html.is_space(list[at]) {
			at += 1
		}
		if at > from && part_same(list[from:at], word, folds) {
			return true
		}
	}
	return false
}
