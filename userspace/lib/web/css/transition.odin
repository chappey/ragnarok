#+vet !unused-procedures
package css

import "lib:strings"
import "lib:web/html"

/*
Transitions: a property that gets another value goes there bit by bit. https://drafts.csswg.org/css-transitions-2/

This part reads what the sheets say, and finds out what has changed. Whoever has a clock runs them, which is lib:web/dom, and says
through Sheets.transitioned what each property has just now. That is above all that the sheets say.

What is about to start is in Sheets.starts, until `starts_clear`. Styles are made in two rounds then: first as if nothing was to move, so
that an element which inherits something is compared with what it will have in the end, and then with all that starts where it was
before. The second round compares nothing, and neither do those after it that only move something on: what an element inherits
from another one that moves is no change of its own. https://drafts.csswg.org/css-transitions-2/#after-change-style
*/

TRANSITIONS_MOST :: 256 // our choice: lists that differ. Elements with others change at once
@(private)
LISTED_MOST      :: 16 // our choice: in one list
STARTS_MOST      :: 1024 // our choice: from one look to the next. All others change at once
STARTS_BYTES     :: 64 << 10
@(private)
LIST_PARTS       :: 5 // property, duration, delay, timing function and behavior, as in Others

// What `transition` says for one property
Transition_Rule :: struct {
	kind: enum u8 {
		Unknown,
		All,
		One,
		Custom, // a variable, or something else that is not known here
	},
	name:     Span, // of that
	property: Property,
	short:    Short,
	discrete: bool,
	duration, delay: f32, // in milliseconds
	easing:   Span,
}

Transitions :: struct {
	texts: [LIST_PARTS]Span, // as they are written, or empty for what everybody has
	rules: [LISTED_MOST]Transition_Rule,
	count: int,
}

// A property that is about to go from one value to another
Start :: struct {
	id:       Id,
	pseudo:   u8, // 0, or 1 for ::before and 2 for ::after
	ends:     bool, // it does not, but what goes on there has to stop
	name:     string,
	property: Property, // or CUSTOM
	duration, delay: f32, // in milliseconds
	from, to, easing: Span, // for start_text
}

// Stands for a variable, which only its name says
CUSTOM :: Property(max(u16))
#assert(PROPERTIES < int(max(u16)))

// What goes on at an element, one property at a time, and "" after the last: its name, what it has just now, and where it goes
Transitioned :: #type proc "contextless" (user_ptr: rawptr, id: Id, pseudo, index: int) -> (name, value, end: string)

@(private)
transition_is :: #force_inline proc "contextless" (p: Property) -> bool {
	return p >= of_other(.Transition_Property) && p <= of_other(.Transition_Behavior)
}

@(private, rodata)
LIST_INITIAL := [LIST_PARTS]string{"all", "0s", "0s", "ease", "normal"}

// -- Reading --

@(private = "file")
Time :: struct {
	number: f32,
	is_ms:  bool,
}

@(private = "file")
Item :: struct {
	name:     Span, // of a property, or empty for all of them
	is_none:  bool,
	times:    [2]Time, // duration and delay
	easing:   Easing,
	discrete: bool,
}

@(private = "file")
time_in :: proc "contextless" (r: ^Reader, t: ^Token, sizes: ^Sizes) -> (time: Time, is_time, is_worked_out: bool) {
	name := text_of(r.c, t.text)
	#partial switch t.kind {
	case .Dimension: return {t.number, html.same(name, "ms")}, html.same(name, "ms") || html.same(name, "s"), false
	case .Function:
		if math_is(name) {
			around := sizes^ if sizes != nil else Sizes{font = 16, root = 16, line = 18}
			around.bare = true
			sum := function_read(r, &around, name, 0)
			return {sum.px, false}, sum.ok && sum.type == .Time, true
		}
	}
	return
}

// Reads one of the lists, or `transition` itself if `part` is below 0. https://drafts.csswg.org/css-transitions-2/#transition-shorthand-property
@(private = "file")
items_read :: proc "contextless" (c: ^Sheets, from, to, part: int, sizes: ^Sizes, items: ^[LISTED_MOST]Item) -> (count: int, ok: bool) {
	r := Reader{c, from, to}
	has_none := false
	for {
		if count == len(items) {
			return
		}
		one := &items[count]
		one^ = {}
		count += 1
		seen: bit_set[enum u8 {Name, Easing, Behavior}]
		times, parts := 0, 0
		t := next_solid(&r)
		for ; t.kind != .Comma && t.kind != .End; t = next_solid(&r) {
			parts += 1
			if part >= 0 && parts > 1 {
				return
			}
			if part < 0 || part == 1 || part == 2 {
				at := r.at
				if time, is_time, is_worked_out := time_in(&r, &t, sizes); is_time {
					place := times if part < 0 else part - 1
					if times == 2 || place == 0 && time.number < 0 && !is_worked_out {
						return
					}
					time.number = max(time.number, 0) if place == 0 else time.number
					one.times[place] = time
					times += 1
					continue
				}
				r.at = at
			}
			if (part < 0 && .Easing not_in seen) || part == 3 {
				if easing, is_easing := easing_read(&r, &t, sizes); is_easing {
					one.easing = easing
					seen += {.Easing}
					continue
				}
			}
			if t.kind != .Ident {
				return
			}
			word := text_of(c, t.text)
			if (part < 0 && .Behavior not_in seen) || part == 4 {
				if is_discrete := html.same(word, "allow-discrete"); is_discrete || html.same(word, "normal") {
					one.discrete = is_discrete
					seen += {.Behavior}
					continue
				}
			}
			if part > 0 || .Name in seen || word_find(word) != .None && is_common(c, t.text) || html.same(word, "default") {
				return
			}
			seen += {.Name}
			one.is_none = html.same(word, "none")
			has_none |= one.is_none
			one.name = {} if html.same(word, "all") else t.text
		}
		if parts == 0 {
			return
		}
		if t.kind == .End {
			return count, !has_none || count == 1
		}
	}
}

@(private = "file")
part_put :: proc "contextless" (c: ^Sheets, w: ^Writer, one: ^Item, part: int, computed: bool) {
	switch part {
	case 0: write(w, "none" if one.is_none else text_of(c, one.name) if one.name.count > 0 else "all")
	case 1, 2:
		time := one.times[part - 1]
		in_ms := time.is_ms && !computed
		write_number(w, f64(time.number) / (1000 if time.is_ms && computed else 1))
		write(w, "ms" if in_ms else "s")
	case 3: easing_put(c, w, &one.easing)
	case 4: write(w, "allow-discrete" if one.discrete else "normal")
	}
}

// Keeps each list that a declaration sets in the one form that all of them are written in.
@(private)
transition_read :: proc "contextless" (c: ^Sheets, property: Property, short: Short, from, to: int, sizes: ^Sizes) -> bool {
	items: [LISTED_MOST]Item
	first := of_other(.Transition_Property)
	part := -1 if short == .Transition else int(property - first)
	count := items_read(c, from, to, part, sizes, &items) or_return
	for i in 0 ..< LIST_PARTS {
		if part >= 0 && i != part {
			continue
		}
		w := Writer{into = c.bytes[c.used:]}
		for &one, j in items[:count] {
			write(&w, ", " if j > 0 else "")
			part_put(c, &w, &one, i, computed = false)
		}
		if w.full {
			c.cut = true
			return false
		}
		put(c, first + Property(i), {kind = .Text, span = span(c.used, c.used + w.count)})
		c.used += w.count
	}
	return true
}

// Writes all lists as `transition` would say them, as short as that can be. False if it cannot.
// https://drafts.csswg.org/css-transitions-2/#transition-shorthand-property
@(private)
transition_join :: proc "contextless" (c: ^Sheets, w: ^Writer, texts: ^[LIST_PARTS]Span, computed: bool) -> bool {
	all: [LIST_PARTS][LISTED_MOST]Item
	count := 0
	for text, i in texts {
		if text.count == 0 { // what everybody has
			all[i][0] = {}
			if count > 1 {
				return false
			}
			count = 1
			continue
		}
		own := items_read(c, int(text.at), int(text.at + text.count), i, nil, &all[i]) or_return
		if i > 0 && own != count {
			return false
		}
		count = own
	}
	for j in 0 ..< count {
		one := all[0][j]
		one.times = {all[1][j].times[0], all[2][j].times[1]}
		one.easing, one.discrete = all[3][j].easing, all[4][j].discrete
		write(w, ", " if j > 0 else "")
		from := w.count
		has_delay := one.times[1].number != 0
		wanted := [LIST_PARTS]bool{one.name.count > 0, has_delay || one.times[0].number != 0, has_delay, one.easing != {}, one.discrete}
		for part in ([LIST_PARTS]int{0, 1, 3, 2, 4}) {
			if wanted[part] {
				write(w, " " if w.count > from else "")
				part_put(c, w, &one, part, computed)
			}
		}
		write(w, "all" if w.count == from else "")
	}
	return true
}

// -- What an element has --

// Finds the place of what the winners say about transitions in Sheets.transitions.
@(private)
transitions_take :: proc "contextless" (c: ^Sheets, s, from: ^Style, sizes: ^Sizes) {
	texts: [LIST_PARTS]Span
	has_some := false
	for i in 0 ..< LIST_PARTS {
		p := of_other(.Transition_Property) + Property(i)
		d := c.winners[p]
		if d != nil && d.kind == .Raw {
			d = expand(c, d, p, sizes)
		}
		if d == nil {
			continue
		}
		#partial switch d.kind {
		case .Text:    texts[i] = d.span
		case .Inherit: texts[i] = c.transitions[from.transitions].texts[i] if from.transitions != 0 else {}
		}
		if text_of(c, texts[i]) == LIST_INITIAL[i] {
			texts[i] = {}
		}
		has_some |= texts[i].count > 0
	}
	if !has_some || len(c.transitions) == 0 {
		return
	}
	find: for i in 1 ..< c.transitions_count {
		for text, j in c.transitions[i].texts {
			if text != texts[j] && text_of(c, text) != text_of(c, texts[j]) {
				continue find
			}
		}
		s.transitions = u16(i)
		return
	}
	if c.transitions_count == len(c.transitions) {
		return
	}
	one := &c.transitions[c.transitions_count]
	one^ = {texts = texts}
	all: [LIST_PARTS][LISTED_MOST]Item
	counts: [LIST_PARTS]int
	for text, i in texts {
		counts[i] = 1
		if text.count > 0 {
			counts[i] = items_read(c, int(text.at), int(text.at + text.count), i, nil, &all[i]) or_else 0
			if counts[i] == 0 {
				return
			}
		}
	}
	one.count = counts[0]
	for &rule, j in one.rules[:one.count] { // a list that is shorter begins again
		item := &all[0][j]
		if item.name.count == 0 {
			rule.kind = .All
		} else if p, short, ok := property_find(text_of(c, item.name)); ok && !item.is_none {
			rule.kind, rule.property, rule.short = .One, p, short
		} else if !item.is_none {
			rule.kind, rule.name = .Custom, item.name
		}
		times := [2]^f32{&rule.duration, &rule.delay}
		for time, i in times {
			said := all[1 + i][j % counts[1 + i]].times[i]
			time^ = said.number * (1 if said.is_ms else 1000)
		}
		if texts[3].count > 0 {
			rule.easing = easing_text(c, texts[3], j % counts[3])
		}
		rule.discrete = all[4][j % counts[4]].discrete
	}
	s.transitions = u16(c.transitions_count)
	c.transitions_count += 1
}

/*
Variables that are named in `transition-property`. Our choices: `all` stands for none of them, and all of them change in the middle,
as if they had no type. What they are is kept with the style, as nothing else of a variable is there any more once the sheets were
read again: name, 1, value, 2, and so on. https://drafts.csswg.org/css-transitions-2/#transitions-on-custom-properties
*/
@(private)
custom_note :: proc "contextless" (c: ^Sheets, s: ^Style) {
	if s.transitions == 0 || c.transitioned == nil {
		return
	}
	list := &c.transitions[s.transitions]
	has_some := false
	for &one in list.rules[:list.count] {
		has_some |= one.kind == .Custom
	}
	if !has_some {
		return
	}
	at := c.used
	for &one in list.rules[:list.count] {
		name := text_of(c, one.name)
		if one.kind != .Custom || len(name) < 3 || name[:2] != "--" {
			continue
		}
		value, scope, has := custom_find(c, name, s.scope, s.scope == c.own_scope)
		if !has {
			continue
		}
		keep(c, name)
		keep(c, "\x01")
		from := c.used
		c.replaced, c.has_taint = 0, false
		if !replaced(c, value, scope, true, 1, from + TEXT_MOST) {
			c.used = from
		}
		if c.has_taint { // no picture is made of that, whatever it is on its way
			c.used = from
			keep(c, "attr()")
		}
		keep(c, "\x02")
	}
	c.expanded = nil
	if r, ok := rare_make(c, s); ok && !c.cut {
		r.moving = span(at, c.used)
	}
}

@(private = "file")
custom_moving :: proc "contextless" (c: ^Sheets, s: ^Style, name: string) -> (value: string, ok: bool) {
	text := text_of(c, rare_of(c, s).moving)
	for at := 0; at < len(text); {
		middle := at
		for middle < len(text) && text[middle] != 1 {
			middle += 1
		}
		end := middle
		for end < len(text) && text[end] != 2 {
			end += 1
		}
		if text[at:middle] == name {
			return strings.trim(text[min(middle + 1, end):end]), true
		}
		at = end + 1
	}
	return
}

@(private = "file")
customs_note :: proc "contextless" (c: ^Sheets, id: Id, pseudo: int, before, after: ^Style, list: ^Transitions, names, ends: []string) {
	rules: for &rule, i in list.rules[:list.count] {
		name := text_of(c, rule.name)
		if rule.kind != .Custom || len(name) < 3 || name[:2] != "--" {
			continue
		}
		for &later in list.rules[i + 1:list.count] {
			if later.kind == .Custom && text_of(c, later.name) == name {
				continue rules
			}
		}
		end := ""
		runs := false
		for one, k in names {
			if one == name {
				end, runs = ends[k], true
			}
		}
		to, has_to := custom_moving(c, after, name)
		if runs && has_to && to == end {
			continue
		}
		bytes, rares := c.bytes, c.rares
		if c.before.is_there { // as in property_note
			c.bytes, c.rares = c.before.bytes, c.before.rares
		}
		from, has_from := custom_moving(c, before, name)
		c.bytes, c.rares = bytes, rares
		starts := has_from && has_to && from != to && rule.discrete && max(rule.duration, 0) + rule.delay > 0
		if starts || runs {
			start_add(c, {id = id, pseudo = u8(pseudo), ends = !starts, name = name, property = CUSTOM}, &rule, from, to)
		}
	}
}

// Adds one that starts, or that has to stop.
@(private = "file")
start_add :: proc "contextless" (c: ^Sheets, new: Start, rule: ^Transition_Rule, from, to: string) {
	if c.starts_count == len(c.starts) {
		return
	}
	one := new
	texts := [4]string{from, to, text_of(c, rule.easing) if rule != nil && rule.easing.count > 0 else LIST_INITIAL[3], one.name if one.property == CUSTOM else ""}
	if one.ends {
		texts[0], texts[1], texts[2] = "", "", ""
	} else {
		one.duration, one.delay = rule.duration, rule.delay
	}
	size := 0
	for text in texts {
		size += len(text)
	}
	if c.starts_used + size > len(c.starts_bytes) {
		return
	}
	for text, i in texts {
		place := span(c.starts_used, c.starts_used + copy(c.starts_bytes[c.starts_used:], text))
		c.starts_used += len(text)
		switch i {
		case 0: one.from = place
		case 1: one.to = place
		case 2: one.easing = place
		case 3: one.name = start_text(c, place) if one.property == CUSTOM else one.name
		}
	}
	c.starts[c.starts_count] = one
	c.starts_count += 1
}

// One of a list of timing functions
@(private)
easing_text :: proc "contextless" (c: ^Sheets, list: Span, index: int) -> Span {
	r := Reader{c, int(list.at), int(list.at + list.count)}
	for i := 0;; i += 1 {
		t := next_solid(&r)
		if t.kind == .Function {
			block_skip(&r)
		}
		if i == index || t.kind == .End {
			return span(int(t.at), r.at)
		}
		next_solid(&r) // the comma
	}
}

// What the property at that place of the five has, for `computed`. All five together if it is below 0, or nothing if there is no such text.
@(private)
transition_text :: proc "contextless" (c: ^Sheets, s: ^Style, part: int, into: []u8) -> string {
	w := Writer{into = into}
	texts := c.transitions[s.transitions].texts if s.transitions != 0 else {}
	if part < 0 {
		if !transition_join(c, &w, &texts, computed = true) {
			w.count = 0
		}
		return written(&w)
	}
	items: [LISTED_MOST]Item
	if texts[part].count == 0 {
		write(&w, LIST_INITIAL[part])
		return written(&w)
	}
	count := items_read(c, int(texts[part].at), int(texts[part].at + texts[part].count), part, nil, &items) or_else 0
	for &one, i in items[:count] {
		write(&w, ", " if i > 0 else "")
		part_put(c, &w, &one, part, computed = true)
	}
	return written(&w)
}

// -- What was there before --

/*
When all styles are made again, the ones from before are still needed, for what they are compared with. So they are moved to the
other end of the memory first, with their texts. If there is no room, nothing starts this time.
*/
@(private)
Before :: struct {
	is_there: bool,
	bytes:    []u8,
	used:     int,
	styles:   []Style,
	rares:    []Rare,
}

@(private)
before_keep :: proc "contextless" (c: ^Sheets) {
	c.before = {}
	if !c.is_styled || c.transitioned == nil || c.quiet || c.query_count > 1 { // containers have no size at first
		return
	}
	ROOM :: 16 << 10 // of texts that are only there for a moment
	bytes, styles, rares := c.used, c.style_count, c.rare_count
	if 3 * bytes + 4 * ROOM > len(c.bytes) || 2 * styles + 64 > len(c.styles) || 2 * rares + 64 > len(c.rares) {
		return
	}
	b := &c.before
	b.bytes = c.bytes[len(c.bytes) - bytes - ROOM:]
	b.styles, b.rares = c.styles[len(c.styles) - styles:], c.rares[len(c.rares) - rares:]
	copy(b.bytes, c.bytes[:bytes])
	copy(b.styles, c.styles[:styles])
	copy(b.rares, c.rares[:rares])
	b.used, b.is_there = bytes, true
}

// Whether nothing was written over it yet
@(private)
before_holds :: proc "contextless" (c: ^Sheets) -> bool {
	b := &c.before
	ROOM :: 8 << 10
	b.is_there &&= c.used + ROOM + len(b.bytes) <= len(c.bytes) && c.style_count + 8 + len(b.styles) <= len(c.styles) && c.rare_count + 8 + len(b.rares) <= len(c.rares)
	return b.is_there
}

// -- What has changed --

// Makes the style of an element that had one, and notes what is to start for it.
@(private)
style_noted :: proc "contextless" (c: ^Sheets, id: Id, old: u32) -> (made: u32) {
	is_moved := c.before.is_there
	if old == 0 || c.quiet || c.transitioned == nil || is_moved && int(old) >= len(c.before.styles) {
		return style_make(c, id)
	}
	runs := false
	for pseudo in 0 ..< 3 {
		name, _, _ := c.transitioned(c.transitioned_user_ptr, id, pseudo, 0)
		runs |= name != ""
	}
	style_from, rare_from, scope_from, custom_from, used_from := c.style_count, c.rare_count, c.scope_count, c.custom_count, c.used
	transitions_from := c.transitions_count
	c.bare = runs
	made = style_make(c, id)
	c.bare = false
	if made == 0 {
		return
	}
	before := &c.before.styles[old] if is_moved else &c.styles[old]
	after := &c.styles[made]
	changes_note(c, id, 0, before, after)
	if before.before != 0 && after.before != 0 && after.word[.Display] != .None {
		changes_note(c, id, 1, &c.before.styles[before.before] if is_moved else &c.styles[before.before], &c.styles[after.before])
	}
	if before.after != 0 && after.after != 0 && after.word[.Display] != .None {
		changes_note(c, id, 2, &c.before.styles[before.after] if is_moved else &c.styles[before.after], &c.styles[after.after])
	}
	if runs { // and now with all that goes on
		c.style_count, c.rare_count, c.scope_count, c.custom_count, c.used = style_from, rare_from, scope_from, custom_from, used_from
		c.transitions_count = transitions_from
		made = style_make(c, id)
	}
	return
}

// Whether a property can be somewhere between two values at all. https://drafts.csswg.org/css-transitions-2/#transitionable
@(private = "file")
can_move :: proc "contextless" (p: Property) -> bool {
	if p == of_word(.Direction) || p == of_word(.Unicode_Bidi) || p == of_word(.Writing_Mode) || animation_is(p) || transition_is(p) {
		return false
	}
	return p != of_other(.Container_Type) && p != of_other(.Container_Name) && p != of_other(.Contain) && p != of_other(.Quotes)
}

@(private = "file")
changes_note :: proc "contextless" (c: ^Sheets, id: Id, pseudo: int, before, after: ^Style) {
	list := &c.transitions[after.transitions]
	running, _, _ := c.transitioned(c.transitioned_user_ptr, id, pseudo, 0)
	if after.transitions == 0 && running == "" || before.word[.Display] == .None {
		return
	}
	names: [16]string
	ends: [16]string
	count := 0
	for ; running != "" && count < len(names); count += 1 {
		names[count] = running
		_, _, ends[count] = c.transitioned(c.transitioned_user_ptr, id, pseudo, count)
		running, _, _ = c.transitioned(c.transitioned_user_ptr, id, pseudo, count + 1)
	}
	logged := false // something of it has just begun already
	for &one in c.starts[:c.starts_count] {
		logged |= one.id == id && int(one.pseudo) == pseudo
	}
	first := c.starts_count
	if after.word[.Display] == .None { // nothing goes on where nothing is seen, unless that itself comes later
		property_note(c, id, pseudo, before, after, list, of_word(.Display), names[:count], ends[:count], logged)
		if c.starts_count == first || c.starts[first].ends {
			return
		}
	}
	for p in 0 ..< Property(PROPERTIES) {
		if can_move(p) && (p != of_word(.Display) || after.word[.Display] != .None) {
			property_note(c, id, pseudo, before, after, list, p, names[:count], ends[:count], logged)
		}
	}
	customs_note(c, id, pseudo, before, after, list, names[:count], ends[:count])
}

// https://drafts.csswg.org/css-transitions-2/#starting
@(private = "file")
property_note :: proc "contextless" (c: ^Sheets, id: Id, pseudo: int, before, after: ^Style, list: ^Transitions, p: Property, names, ends: []string, logged: bool) {
	rule: ^Transition_Rule
	is_named := after.transitions == 0 // the initial value names all of them
	#reverse for &one in list.rules[:list.count] { // the last one that speaks of it counts
		if one.kind == .All || one.kind == .One && (one.short == .None && one.property == p || covers(one.short, p)) {
			rule, is_named = &one, true
			break
		}
	}
	if rule != nil && max(rule.duration, 0) + rule.delay <= 0 {
		rule = nil
	}
	if rule == nil && len(names) == 0 && !logged {
		return
	}
	at := int(p)
	if len(names) == 0 && !logged && after.zoom == before.zoom {
		switch {
		case at < P_WORDS:  if before.length[Lengths(at)] == after.length[Lengths(at)] && p != of_length(.Vertical_Shift) && p != of_length(.Spacing_X) {return}
		case at < P_COLORS: if before.word[Words(at - P_WORDS)] == after.word[Words(at - P_WORDS)] {return}
		case at < P_OTHERS:
			color := Colors(at - P_COLORS)
			if before.color[color] == after.color[color] && before.tint[color] == after.tint[color] {
				return
			}
		}
	}
	name := move_name(p)
	if name == "" {
		return
	}
	end := ""
	runs := false
	for one, i in names {
		if one == name {
			end, runs = ends[i], true
		}
	}
	had: ^Start
	if logged {
		for &one in c.starts[:c.starts_count] {
			if one.id == id && int(one.pseudo) == pseudo && one.property == p && !one.ends {
				had = &one
				end, runs = start_text(c, one.to), true
			}
		}
	}
	if rule == nil && !runs {
		return
	}
	from_room, to_room, between: [VALUE_BYTES]u8
	to := value_text(c, after, p, to_room[:])
	word: [64]u8
	if runs && is_named && (to == end || end != "" && size_word_open(p, to, "0px", word[:]) == end) { // it goes on as it is
		return
	}
	from: string
	if c.before.is_there { // it is as if that was the memory of the sheets
		bytes, rares, used, cut := c.bytes, c.rares, c.used, c.cut
		c.bytes, c.rares, c.used = c.before.bytes, c.before.rares, c.before.used
		from = value_text(c, before, p, from_room[:])
		c.bytes, c.rares, c.used, c.cut = bytes, rares, used, cut
	} else {
		from = value_text(c, before, p, from_room[:])
	}
	starts := rule != nil && from != to && from != "" && to != "" && !follows(c, before, after, p)
	words: [2][64]u8
	if starts && after.word[.Interpolate_Size] == .Allow_Keywords {
		from, to = size_word_open(p, from, to, words[0][:]), size_word_open(p, to, from, words[1][:])
	}
	if starts && !rule.discrete {
		_, starts = values_mix(c, p, from, to, 0.5, between[:])
	}
	if !starts && !runs || c.starts_count == len(c.starts) {
		return
	}
	if had != nil {
		had.id = 0
	}
	start_add(c, {id = id, pseudo = u8(pseudo), ends = !starts, name = name, property = p}, rule, from, to)
}

// Whether a color is just that of the text both times. Then it is the text that goes from one to the other, and not this.
@(private = "file")
follows :: proc "contextless" (c: ^Sheets, before, after: ^Style, p: Property) -> bool {
	color :: proc "contextless" (c: ^Sheets, s: ^Style, p: Property) -> (color: u32, ok: bool) {
		if p >= of_color(.Border_Top_Color) && p <= of_color(.Background_Color) {
			return s.color[Colors(int(p) - P_COLORS)], true
		}
		#partial switch Others(max(int(p) - P_OTHERS, 0)) {
		case .Decoration_Color: return s.look.color if s.look.has_color else s.color[.Color], int(p) >= P_OTHERS
		case .Emphasis_Color: return emphasis_color(s), true
		case .Outline_Color:
			o := &rare_of(c, s).outline
			return s.color[.Color] if o.style == .None || o.style == .None_Such else o.color, true
		case .Rule_Color, .Row_Rule_Color:
			rule := &rare_of(c, s).rules[int(p == of_other(.Row_Rule_Color))]
			return s.color[.Color] if rule.style == .None_Such else rule.color, true
		}
		return
	}
	to, ok := color(c, after, p)
	if !ok || to != after.color[.Color] {
		return false
	}
	rares := c.rares
	c.rares = c.before.rares if c.before.is_there else rares
	from, _ := color(c, before, p)
	c.rares = rares
	return from == before.color[.Color]
}

// The name that a property has in an event, or "" if there is none. It is that of a longhand, and speaks of no start or end.
move_name :: proc "contextless" (p: Property) -> string {
	@(static) names: [PROPERTIES]string
	@(static) is_filled: bool
	if !is_filled {
		for one in KNOWN {
			is_other := one.name[0] == '-' || is_flow_name(one.name) || has_fold(one.name, "block-") || has_fold(one.name, "-block") || has_fold(one.name, "border-start-") || one.name == "font-stretch" || has_fold(one.name, "grid-column-gap") || has_fold(one.name, "grid-row-gap")
			if one.short == .None && (!is_other || one.property == of_other(.Block_Ellipsis)) && names[one.property] == "" {
				names[one.property] = one.name
			}
		}
		// These two are said together with others here.
		names[of_length(.Vertical_Shift)], names[of_word(.Vertical_Align)] = "baseline-shift", ""
		names[of_length(.Spacing_X)], names[of_other(.Line_Inset_Start)] = "border-spacing", "text-decoration-inset"
		is_filled = true
	}
	return names[p]
}

start_text :: #force_inline proc "contextless" (c: ^Sheets, s: Span) -> string {
	return string(c.starts_bytes[s.at:][:s.count])
}

// They run now, or never will.
starts_clear :: proc "contextless" (c: ^Sheets) {
	c.starts_count, c.starts_used = 0, 0
}

@(private)
starts_forget :: proc "contextless" (c: ^Sheets, id: Id) {
	for &one in c.starts[:c.starts_count] {
		if one.id == id {
			one.id = 0
		}
	}
}

// Something about how that element moves is another thing now, so its style has to be made again.
moves_on :: proc "contextless" (c: ^Sheets, id: Id) {
	if c.is_made && c.d.nodes[id].user != 0 {
		mark(c, id)
	}
}

// Puts what goes on, and what has just started, over all winners.
@(private)
moves_take :: proc "contextless" (c: ^Sheets, made: u32, id: Id, pseudo: Pseudo) {
	if c.transitioned == nil || c.bare || pseudo > .After {
		return
	}
	which := int(pseudo)
	customs := c.custom_count
	defer if count := c.custom_count - customs; count > 0 {
		scope_add(c, made, customs, count)
	}
	for i := 0;; i += 1 {
		name, value, _ := c.transitioned(c.transitioned_user_ptr, id, which, i)
		if name == "" {
			break
		}
		if value != "" {
			move_put(c, name, value)
		}
	}
	if c.quiet {
		for &one in c.starts[:c.starts_count] {
			if one.id == id && int(one.pseudo) == which && !one.ends {
				move_put(c, one.name, start_text(c, one.from))
			}
		}
	}
}

@(private = "file")
move_put :: proc "contextless" (c: ^Sheets, name, value: string) {
	if len(name) > 2 && name[:2] == "--" {
		custom_add(c, {name = keep(c, name), value = keep(c, value)})
		return
	}
	property, short, ok := property_find(name)
	at := c.decl_count
	kept := keep(c, value)
	if !ok || kept.count == 0 {
		return
	}
	decl_add(c, {kind = .Raw, property = property, short = short, span = kept})
	if c.decl_count == at {
		return
	}
	for p in 0 ..< Property(PROPERTIES) {
		if short == .None && p == property || covers(short, p) {
			c.winners[p] = &c.decls[at]
		}
	}
}

// The second round: what has started is where it was.
@(private)
starts_settle :: proc "contextless" (c: ^Sheets, first: int) -> (changed: Changed) {
	if c.starts_count == first || c.quiet {
		return .Nothing
	}
	for one in c.starts[first:c.starts_count] {
		if one.id != 0 {
			moves_on(c, one.id)
		}
	}
	return styles_move(c)
}

// Brings on what moves, without a look at what that changes.
styles_move :: proc "contextless" (c: ^Sheets) -> (changed: Changed) {
	was := c.quiet
	c.quiet = true
	changed = styles_update(c)
	c.quiet = was
	return
}

// Whether declarations say something about a property, for those of an animation that is above all transitions
declares :: proc "contextless" (c: ^Sheets, text: string, p: Property) -> (does: bool) {
	first, used, cut := c.decl_count, c.used, c.cut
	kept := keep(c, text)
	r := Reader{c, int(kept.at), int(kept.at + kept.count)}
	declarations_read(&r)
	for &d in c.decls[first:c.decl_count] {
		does |= d.kind != .Custom && (d.short == .None && d.property == p || covers(d.short, p))
	}
	c.decl_count, c.used, c.cut = first, used, cut
	return
}