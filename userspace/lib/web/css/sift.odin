#+vet !unused-procedures
package css

import "lib:checksum"
import "lib:web/html"

/*
Leaves out the rules that no element of the page can have, before anything of them is kept. The sheets of a large site are
for all of its pages: only 1,700 of the 20,700 selectors of a project on GitHub are about something in that page.

`Sheets.names` has a bit for each name, class, id and attribute of the page. A selector that needs one that is not there
is left out, and that one is noted in `missed`. If it comes later, from a script or with more of the page, `lacks_rules`
says that the sheets have to be read again, as `resize` can.

A sheet is not copied as a whole for that. Its text is taken apart by the brackets in it, and what may count is copied,
one rule after the other. Where the brackets do not go together it depends on the declarations how far a rule goes, so
from there on all of the text is copied, and only its rules are left out.
https://www.w3.org/TR/css-syntax-3/#consume-stylesheet-contents
*/

@(private)
NAME_BITS  :: 1 << 19
SIFT_WORDS :: 2 * NAME_BITS / 64 // that sift_open wants

@(private)
VALUE_MOST   :: 64 // our choice: bytes in a value of an attribute that is noted too
@(private)
CHOICES_MOST :: 1000 // our choice: selectors in lists that are looked at for one

// `memory` is all zero, and there for as long as the sheets are.
sift_open :: proc "contextless" (c: ^Sheets, memory: []u64) {
	c.names, c.missed = memory[:SIFT_WORDS / 2], memory[SIFT_WORDS / 2:]
}

@(private)
sift_begin :: proc "contextless" (c: ^Sheets) {
	if len(c.names) == 0 {
		return
	}
	for &word in c.names {
		word = 0
	}
	if c.misses {
		for &word in c.missed {
			word = 0
		}
	}
	c.misses, c.lacks = false, false
	for id := html.ROOT; id != 0; id = html.all_following(c.d, id) {
		names_each(c, id, c.names, true)
	}
}

// Whether a rule was left out that something in the page can have by now. The sheets have to be read again then, from
// `begin` on.
lacks_rules :: proc "contextless" (c: ^Sheets) -> bool {
	return c.lacks
}

// Looks at an element that can be new, or have another attribute.
@(private)
names_note :: proc "contextless" (c: ^Sheets, id: Id) {
	if c.misses && !c.lacks {
		c.lacks = names_each(c, id, c.missed, false)
	}
}

@(private)
Name_Kind :: enum u32 {
	Tag,
	Class,
	Named, // #id
	Attr,
	Attr_Is,
}

// Capitals do not count, so where they do too much is let through, and never too little.
@(private)
name_bit :: proc "contextless" (kind: Name_Kind, tag: html.Tag, text: string, value := "") -> u32 {
	h := checksum.FNV32 ~ u32(kind)
	if tag != .Unknown {
		h = (h ~ u32(tag)) * checksum.FNV32_PRIME
	} else {
		for ch in transmute([]u8)text {
			h = (h ~ u32(html.lower(ch))) * checksum.FNV32_PRIME
		}
	}
	h = (h ~ '=') * checksum.FNV32_PRIME
	for ch in transmute([]u8)value {
		h = (h ~ u32(html.lower(ch))) * checksum.FNV32_PRIME
	}
	return (h ~ h >> 13) % NAME_BITS
}

@(private)
bit_is :: #force_inline proc "contextless" (bits: []u64, bit: u32) -> bool {
	return bits[bit / 64] >> (bit % 64) & 1 != 0
}

// Whether the block of a rule has a property that makes the size of a box another thing than that of what is in it. Such a rule is kept
// for whoever may come: what is remembered of a size goes by when it begins to count, so it cannot wait until all sheets are read again.
// https://www.w3.org/TR/css-sizing-4/#last-remembered
@(private)
contains_said :: proc "contextless" (text: string) -> bool {
	for at := 0; at < len(text); at += 1 {
		if text[at] | 0x20 != 'c' || at > 0 && is_name(text[at - 1]) {
			continue
		}
		end := at
		for end < len(text) && is_name(text[end]) {
			end += 1
		}
		if end - at < len("contain") || !html.same(text[at:][:4], "cont") {
			continue
		}
		property, short, ok := property_find(text[at:end])
		if ok && (short == .Intrinsic_Size || short == .None && property >= of_other(.Contain) && property <= of_other(.Intrinsic_Height)) {
			return true
		}
	}
	return false
}

// Sets the bits of all that a selector can ask of an element, or says whether one of them is set.
@(private)
names_each :: proc "contextless" (c: ^Sheets, id: Id, bits: []u64, sets: bool) -> (found: bool) {
	one :: proc "contextless" (bits: []u64, bit: u32, sets: bool) -> bool {
		if sets {
			bits[bit / 64] |= 1 << (bit % 64)
			return false
		}
		return bit_is(bits, bit)
	}
	d := c.d
	n := &d.nodes[id]
	if n.kind != .Element {
		return
	}
	found = one(bits, name_bit(.Tag, n.tag, html.name_of(d, id)), sets)
	for a in d.attrs[n.attrs:][:n.attr_count] {
		name, value := html.text_of(d, a.name), html.text_of(d, a.value)
		found |= one(bits, name_bit(.Attr, .Unknown, name), sets)
		if local := html.key_local(name); len(local) < len(name) { // for a selector with a namespace
			found |= one(bits, name_bit(.Attr, .Unknown, local), sets)
		}
		if len(value) <= VALUE_MOST {
			found |= one(bits, name_bit(.Attr_Is, .Unknown, name, value), sets)
		}
		switch name {
		case "id": found |= one(bits, name_bit(.Named, .Unknown, value), sets)
		case "class":
			for at := 0; at < len(value); at += 1 {
				from := at
				for at < len(value) && !html.is_space(value[at]) {
					at += 1
				}
				if at > from {
					found |= one(bits, name_bit(.Class, .Unknown, value[from:at]), sets)
				}
			}
		}
	}
	return
}

// Whether some element could have a selector, by the names in it. With `notes` it takes note of what is not there.
@(private)
can_fit :: proc "contextless" (c: ^Sheets, number: u32, notes: bool, choices: ^int) -> bool {
	s := &c.selectors[number]
	choices^ += 1
	if s.pseudo == .Other {
		return false
	}
	for &p in c.parts[s.first:][:s.count] {
		if choices^ > CHOICES_MOST {
			return true
		}
		bit: u32
		#partial switch p.kind {
		case .Never: return false
		case .Tag:   bit = name_bit(.Tag, p.tag, text_of(c, p.name))
		case .Class: bit = name_bit(.Class, .Unknown, text_of(c, p.name))
		case .Named: bit = name_bit(.Named, .Unknown, text_of(c, p.name))
		case .Attr_Is, .Attr, .Attr_Word, .Attr_Dash, .Attr_Starts, .Attr_Ends, .Attr_Has:
			if p.kind == .Attr_Is && p.among == .Bare && p.value.count <= VALUE_MOST {
				bit = name_bit(.Attr_Is, .Unknown, text_of(c, p.name), text_of(c, p.value))
			} else {
				bit = name_bit(.Attr, .Unknown, text_of(c, p.name))
			}
		case .Any:
			some := false
			for other := p.list; other != 0 && !some; other = c.selectors[other].next {
				some = can_fit(c, other, false, choices)
			}
			if some {
				continue
			}
			for other := p.list; notes && other != 0; other = c.selectors[other].next { // each of them could come
				can_fit(c, other, true, choices)
			}
			return choices^ > CHOICES_MOST
		case: continue // :not() is for what is not there, and :has() sees what is not shown, whose names nobody looks at
		}
		if !bit_is(c.names, bit) {
			if notes {
				c.missed[bit / 64] |= 1 << (bit % 64)
				c.misses = true
			}
			return false
		}
	}
	return true
}

// -- The text of a sheet by its brackets --

@(private)
Skim :: struct {
	text:   string,
	start:  int, // of what it is about
	at:     int,
	is_odd: bool, // its brackets do not go together, or only the tokens can tell
	nests:  bool, // it has an & in ( ), which can be about more than the rule around, or a @layer
}

@(private)
SKIM_DEPTH_MOST :: 64 // our choice

@(private)
skim_peek :: #force_inline proc "contextless" (s: ^Skim, ahead := 0) -> u8 {
	return s.text[s.at + ahead] if s.at + ahead < len(s.text) else 0
}

// Passes over a comment, or one of the marks that hid a sheet from old browsers, as `next` does.
@(private)
skim_gap :: proc "contextless" (s: ^Skim) -> bool {
	rest := s.text[s.at:]
	switch {
	case len(rest) >= 2 && rest[:2] == "/*":
		s.at += 2
		for s.at < len(s.text) && !(s.text[s.at] == '*' && skim_peek(s, 1) == '/') {
			s.at += 1
		}
		s.at = min(s.at + 2, len(s.text))
	case len(rest) >= 4 && rest[:4] == "<!--": s.at += 4
	case len(rest) >= 3 && rest[:3] == "-->": s.at += 3
	case: return false
	}
	return true
}

@(private)
Skim_End :: enum u8 {
	Head, // of a rule: its {
	Head_Or_End, // of an at-rule, or in a block: its { or ;
	Block, // the } for a { that was passed
}

// The characters that skim_to has to look at. All others only make names, numbers and signs.
@(private, rodata)
SKIM_STOPS := #partial [256]bool {
	'"' = true, '\'' = true, '(' = true, ')' = true, '[' = true, ']' = true, '{' = true, '}' = true,
	';' = true, '&' = true, '@' = true, '\\' = true, '/' = true, '<' = true,
}

// Goes on to that end, but not over it. If there is none, it is at the end of the text.
@(private)
skim_to :: proc "contextless" (s: ^Skim, end: Skim_End) -> (found: bool) {
	open: [SKIM_DEPTH_MOST]u8
	depth := 0
	escaped := -1 // where the last escape ended
	text := s.text
	at := s.at
	defer s.at = min(at, len(text))
	for {
		for at < len(text) && !SKIM_STOPS[text[at]] {
			at += 1
		}
		if at >= len(text) {
			break
		}
		ch := text[at]
		switch ch {
		case '/':
			if at + 1 < len(text) && text[at + 1] == '*' {
				s.at = at
				skim_gap(s)
				at = s.at
				continue
			}
		case '<':
			if len(text) - at >= 4 && text[at:][:4] == "<!--" {
				s.is_odd = true
				return
			}
		case '"', '\'':
			s.at = at
			skim_string(s, ch)
			at = s.at
			if at == len(text) || text[at] != ch { // it ends with its line, and what is behind it is no text any more
				s.is_odd = true
				return
			}
		case '(', '[', '{':
			if depth == 0 && end != .Block && ch == '{' {
				return true
			}
			if ch == '(' {
				from := at
				for from > s.start && is_name(text[from - 1]) {
					from -= 1
				}
				if from <= escaped { // the name can be any one
					s.is_odd = true
					return
				}
				if at - from == 3 && html.same(text[from:at], "url") && (from == s.start || text[from - 1] != '#' && text[from - 1] != '@') {
					s.at = at
					skim_url(s)
					at = s.at
					continue
				}
			}
			if depth == len(open) {
				s.is_odd = true
				return
			}
			open[depth] = ch
			depth += 1
		case ')', ']', '}':
			if depth == 0 && end == .Block && ch == '}' {
				return true
			}
			if depth == 0 || open[depth - 1] != ('(' if ch == ')' else ch - 2) {
				s.is_odd = true
				return
			}
			depth -= 1
		case ';':
			if depth == 0 && end == .Head_Or_End {
				return true
			}
		case '&': s.nests |= depth > 0 && open[depth - 1] == '('
		case '@':
			end := at + 1
			for end < len(text) && is_name(text[end]) {
				end += 1
			}
			s.nests |= html.same(text[at + 1:end], "layer") || end < len(text) && text[end] == '\\' // that can be any name
		case '\\':
			at += 1
			if at < len(text) && text[at] != '\n' {
				at += 1
				escaped = at
			}
			continue
		}
		at += 1
	}
	s.is_odd |= depth > 0 || end == .Block
	return
}

// As string_take, but without its end
@(private)
skim_string :: proc "contextless" (s: ^Skim, quote: u8) {
	for s.at += 1; s.at < len(s.text) && s.text[s.at] != quote && s.text[s.at] != '\n'; s.at += 1 {
		if s.text[s.at] == '\\' {
			s.at += 1
		}
	}
	s.at = min(s.at, len(s.text))
}

// As url_take
@(private)
skim_url :: proc "contextless" (s: ^Skim) {
	s.at += 1
	for html.is_space(skim_peek(s)) {
		s.at += 1
	}
	if quote := skim_peek(s); quote == '"' || quote == '\'' {
		skim_string(s, quote)
	} else {
		for s.at < len(s.text) && s.text[s.at] != ')' && !html.is_space(s.text[s.at]) {
			s.at += 2 if s.text[s.at] == '\\' else 1
		}
	}
	for s.at < len(s.text) && s.text[s.at] != ')' {
		s.at += 1
	}
	s.at = min(s.at + 1, len(s.text))
}

// -- What of it is kept --

// Rules that are in a text that is somewhere else. Returns how much of it was read: it stops where only the tokens
// can tell, and whoever asked has to read the rest with them.
@(private)
rules_sift :: proc "contextless" (c: ^Sheets, text: string, number: u32, depth: int) -> (done: int) {
	s := Skim{text = text}
	for s.at < len(text) {
		ch := text[s.at]
		if html.is_space(ch) || ch == ';' || ch == '}' && depth == 0 {
			s.at += 1
			continue
		}
		if skim_gap(&s) {
			continue
		}
		from := s.at
		s.start = from
		// https://www.w3.org/TR/css-syntax-3/#would-start-an-identifier
		sign := skim_peek(&s, 1)
		first := skim_peek(&s, 2) if sign == '-' else sign
		is_at := ch == '@' && (is_name_start(first) || first == '\\' || first == '-' && sign == '-')
		s.nests = false
		found := skim_to(&s, .Head_Or_End if is_at || depth > 0 else .Head)
		if s.is_odd {
			return from
		}
		head := s.at
		has_block := found && text[head] == '{'
		if has_block {
			s.at += 1
			s.start = s.at
			skim_to(&s, .Block)
			if s.is_odd {
				return from
			}
		}
		s.at = min(s.at + 1, len(text))
		if is_at {
			c.namespaces_end |= has_block && depth == 0
			if !at_rule_sift(c, text[from:s.at], head - from, has_block, number, depth) {
				return from
			}
		} else if has_block && (!c.repeats || s.nests) {
			at, selector_count := c.used, c.selector_count
			if keep(c, text[from:s.at]).count == 0 {
				return len(text)
			}
			r := Reader{c, at, c.used}
			rule_read(&r, number, depth, nil, !s.nests)
			if c.selector_count == selector_count {
				c.used = at
			}
		}
	}
	return len(text)
}

// `head` is where its { or ; is. False if its name can only be read as tokens.
@(private)
at_rule_sift :: proc "contextless" (c: ^Sheets, text: string, head: int, has_block: bool, number: u32, depth: int) -> bool {
	name_end := 1
	for name_end < len(text) && is_name(text[name_end]) {
		name_end += 1
	}
	if name_end < len(text) && text[name_end] == '\\' {
		return false
	}
	name := text[1:name_end]
	is_layer := html.same(name, "layer")
	from := c.used
	if !has_block || html.same(name, "property") || html.same(name, "keyframes") || html.same(name, "-webkit-keyframes") {
		if (has_block && !c.repeats || is_layer || html.same(name, "import") || html.same(name, "namespace")) && keep(c, text).count > 0 {
			r := Reader{c, from, c.used}
			rules_read(&r, number, depth)
		}
		return true
	}
	if html.same(name, "font-face") {
		if inside := text[head + 1:max(len(text) - 1, head + 1)]; !c.repeats && len(inside) <= len(c.bytes) - c.used { // it can have a whole font in it
			font_face_read(c, from, from + int(keep(c, inside).count))
			c.used = from
		}
		return true
	}
	if html.same(name, "starting-style") {
		if has_fold(text, "attr(") {
			block := int(keep(c, text[head:]).count)
			starting_read(c, from, from + block)
			c.used = from
		}
		return true
	}
	if depth >= DEPTH_MOST {
		return true
	}
	to := from + int(keep(c, text[name_end:head]).count)
	kept, kept_query := c.layer, c.query
	enters, is_kept := false, false
	switch {
	case html.same(name, "media"):
		count := c.asked_count
		enters = media_asked(c, from, to)
		is_kept = count != c.asked_count
	case html.same(name, "supports"): enters = supports_fits(c, from, to, 0)
	case html.same(name, "container"):
		c.query = query_add(c, from, to)
		enters = c.query != 0
		is_kept = enters
	case is_layer:
		count := c.layer_count
		c.layer = layer_of(c, from, to)
		enters, is_kept = true, count != c.layer_count
	}
	if !is_kept {
		c.used = from
	}
	if enters {
		inside := text[head + 1:len(text) - 1]
		if done := rules_sift(c, inside, number, depth + 1); done < len(inside) { // the rest as tokens, as sheet_read does
			at := c.used
			keep(c, inside[done:])
			r := Reader{c, at, c.used}
			rules_read(&r, number, depth + 1)
		}
	}
	c.layer, c.query = kept, kept_query
	return true
}
