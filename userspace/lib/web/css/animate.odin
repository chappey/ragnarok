#+vet !unused-procedures
package css

import "lib:web/html"

/*
Animations, of which only the end is shown, as pages are told that nothing should move: what the last keyframe says stays
if the animation wants that, and an element is as it is without one if not. One that never ends has no such state, and
leaves the element as it is too. If that is hidden, as each of several words or pictures in turn, it is as in the first
keyframe that shows it, unless it still waits for its turn then. If all of its keyframes say the same, that is how it is
all the time. https://www.w3.org/TR/css-animations-1/

One that is paused stands where it is, and so does one that a sheet starts in its middle, if nothing of it would be left in the end:
that place is what the sheet wants to be seen. See between.odin for what is there between two keyframes.

An animation does not become a part of the style. What it leaves is put between the declarations of the element, above all
that are not !important: https://www.w3.org/TR/css-cascade-5/#cascade-sort
*/

KEYFRAMES_MOST :: 256 // our choice: names, of which GitHub has some 100
@(private)
ANIMATIONS_MOST :: 16 // our choice: of one element

// Our choices, as each element walks through its list and its keyframes. What is above the first two is not valid, and what
// comes behind the last one stays as it is without its animations.
@(private)
ANIMATION_BYTES_MOST :: 1024 // of one list
@(private)
STEPS_OF_ONE_MOST    :: 256 // keyframes of one name
@(private)
ANIMATE_STEPS_MOST   :: 8_000_000 // of all elements together

// The keyframes of one name. Each stands in Sheets.selectors, in no bucket: its `specificity` is where it is, in 1/1000 of
// a percent, and `next` is the one behind it.
@(private)
Keyframes :: struct {
	name:  Span,
	first: u32,
	layer: u16,
}

@(private)
WHOLE :: 100_000 // 100 %

@(private)
Direction :: enum u8 {
	Normal,
	Reverse,
	Alternate,
	Alternate_Reverse,
}

@(private)
Fill :: enum u8 {
	Backwards, // before it begins
	Forwards, // after it has ended
}

// https://www.w3.org/TR/css-animations-1/#animations
@(private)
Animation :: struct {
	name:      Span,
	duration, delay: f32, // in seconds
	count:     f32,
	endless:   bool,
	direction: Direction,
	fill:      bit_set[Fill; u8],
	paused:    bool,
	timing:    Span,
	compose:   Compose,
}

// -- @keyframes: https://www.w3.org/TR/css-animations-1/#keyframes --

@(private)
keyframes_read :: proc "contextless" (c: ^Sheets, name_from, name_to, from, to: int) {
	r := Reader{c, name_from, name_to}
	name := next_solid(&r)
	if name.text.count == 0 || name.kind != .String && (name.kind != .Ident || is_common(c, name.text)) || next_solid(&r).kind != .End {
		return
	}
	if c.keyframes_count == len(c.keyframes) {
		c.cut = true
		return
	}
	set := Keyframes{name = name.text, layer = c.layer}
	last := u32(0)
	count := 0
	r = {c, from, to}
	for {
		begins := r.at
		ends := r.at
		head: for {
			t := next(&r)
			ends = int(t.at)
			#partial switch t.kind {
			case .End:
				c.keyframes[c.keyframes_count] = set
				c.keyframes_count += 1
				return
			case .Function: block_skip(&r)
			case .Open:
				if t.char == '{' {
					break head
				}
				block_skip(&r)
			}
		}
		inside := r.at
		block_skip(&r)
		if !offsets_fit(c, begins, ends) {
			continue
		}
		decl_first := c.decl_count
		inner := Reader{c, inside, max(r.at - 1, inside)}
		declarations_read(&inner)
		for &d in c.decls[decl_first:c.decl_count] {
			c.frames_taint ||= d.kind == .Custom && has_fold(text_of(c, d.more), "attr(")
		}
		// Each place in the list is a keyframe with the same declarations.
		list := Reader{c, begins, ends}
		for {
			t := next_solid(&list)
			if t.kind == .End {
				break
			}
			if t.kind == .Comma {
				continue
			}
			if count == STEPS_OF_ONE_MOST {
				return
			}
			if c.selector_count == len(c.selectors) {
				c.cut = true
				break
			}
			count += 1
			offset, _ := offset_of_token(c, &t)
			c.selectors[c.selector_count] = {
				specificity = offset, decl_first = u32(decl_first), decl_count = u32(c.decl_count - decl_first),
			}
			if last == 0 {
				set.first = u32(c.selector_count)
			} else {
				c.selectors[last].next = u32(c.selector_count)
			}
			last = u32(c.selector_count)
			c.selector_count += 1
		}
	}
}

// https://www.w3.org/TR/css-values-4/#common-keywords, and none
@(private)
is_common :: proc "contextless" (c: ^Sheets, name: Span) -> bool {
	#partial switch word_find(text_of(c, name)) {
	case .None, .Inherit, .Initial, .Unset, .Revert, .Revert_Layer: return true
	}
	return false
}

// https://www.w3.org/TR/css-animations-1/#typedef-keyframe-selector
@(private)
offset_of_token :: proc "contextless" (c: ^Sheets, t: ^Token) -> (offset: u32, ok: bool) {
	#partial switch t.kind {
	case .Ident:
		name := text_of(c, t.text)
		return 0 if html.same(name, "from") else WHOLE, html.same(name, "from") || html.same(name, "to")
	case .Percent:
		if t.number >= 0 && t.number <= 100 {
			return u32(t.number * (WHOLE / 100) + 0.5), true
		}
	}
	return
}

@(private)
offsets_fit :: proc "contextless" (c: ^Sheets, from, to: int) -> bool {
	r := Reader{c, from, to}
	for {
		t := next_solid(&r)
		offset_of_token(c, &t) or_return
		t = next_solid(&r)
		if t.kind == .End {
			return true
		}
		if t.kind != .Comma {
			return false
		}
	}
}

/*
A picture must not be asked for with the text of an attribute in its address, or a sheet could tell others what a page has
there. attr() is not worked out here, so none is made of one. But neither is it seen what an animation or a transition goes
through before its end. So if the keyframes of an element or an @starting-style give such a text to a variable, it is as if
that was running: no picture is made of the variable. https://drafts.csswg.org/css-values-5/#attr-security
*/
@(private)
TAINTS_MOST :: 16 // our choice

@(private)
taint_add :: proc "contextless" (c: ^Sheets, name: string) {
	hash := name_hash(name)
	for one in c.taints[:c.taint_count] {
		if one == hash {
			return
		}
	}
	if c.taint_count < len(c.taints) {
		c.taints[c.taint_count] = hash
		c.taint_count += 1
	}
}

@(private)
taint_is :: proc "contextless" (c: ^Sheets, name: string) -> bool {
	if c.taint_count == 0 {
		return false
	}
	hash := name_hash(name)
	for one in c.taints[:c.taint_count] {
		if one == hash {
			return true
		}
	}
	return false
}

// The variables that the rules of an @starting-style give an attr(). Which elements they are for is not looked at.
// https://drafts.csswg.org/css-transitions-2/#defining-before-change-style
@(private)
starting_read :: proc "contextless" (c: ^Sheets, from, to: int) {
	r := Reader{c, from, to}
	name: Span
	for {
		t := next_solid(&r)
		#partial switch t.kind {
		case .End:
			c.starting_taints = c.taint_count
			return
		case .Semicolon, .Close:
			if t.kind == .Semicolon || t.char == '}' {
				name = {}
			}
		case .Ident:
			ahead := r
			if text := text_of(c, t.text); name.count == 0 && len(text) > 2 && text[:2] == "--" && next_solid(&ahead).kind == .Colon {
				name = t.text
			}
		case .Function:
			if name.count > 0 && html.same(text_of(c, t.text), "attr") {
				taint_add(c, text_of(c, name))
			}
		}
	}
}

@(private)
keyframes_taint :: proc "contextless" (c: ^Sheets, set: ^Keyframes) {
	for number := set.first; number != 0; number = c.selectors[number].next {
		s := &c.selectors[number]
		c.animate_left -= 1 + int(s.decl_count)
		if c.animate_left < 0 {
			return
		}
		for &d in c.decls[s.decl_first:][:s.decl_count] {
			if d.kind == .Custom && has_fold(text_of(c, d.more), "attr(") {
				taint_add(c, text_of(c, d.span))
			}
		}
	}
}

// Whether a value has a picture in it, or something else that has an address
@(private)
has_address :: proc "contextless" (c: ^Sheets, from, to: int) -> bool {
	r := Reader{c, from, to}
	for {
		t := next(&r)
		#partial switch t.kind {
		case .End: return false
		case .Url: return true
		case .Function:
			if name := text_of(c, t.text); picture_is(name) || html.same(name, "src") {
				return true
			}
		}
	}
}

// The last ones of a name count, by layers first. https://www.w3.org/TR/css-animations-1/#keyframes
@(private)
keyframes_find :: proc "contextless" (c: ^Sheets, name: string) -> (set: ^Keyframes) {
	c.animate_left -= c.keyframes_count
	for &one in c.keyframes[:c.keyframes_count] {
		if int(one.name.count) != len(name) {
			continue
		}
		c.animate_left -= len(name) / 16
		if (set == nil || c.layers[one.layer].rank >= c.layers[set.layer].rank) && text_of(c, one.name) == name {
			set = &one
		}
	}
	return
}

// -- The properties --

@(private)
animation_is :: #force_inline proc "contextless" (p: Property) -> bool {
	return p >= of_other(.Animation_Name) && p <= of_other(.Animation_Play)
}

/*
A value is kept as a text, with a comma between animations. What `animation` sets has its whole text, and `.All` as its
word, so that it is taken apart for the one that is asked for. https://www.w3.org/TR/css-animations-1/#animation
*/
@(private)
animation_read :: proc "contextless" (c: ^Sheets, property: Property, short: Short, from, to: int) -> bool {
	if to - from > ANIMATION_BYTES_MOST {
		return false
	}
	r := Reader{c, from, to}
	for _ in 0 ..< ANIMATIONS_MOST {
		one: Animation
		is_last := animation_part(&r, property, short == .Animation, &one) or_return
		if is_last {
			break
		}
	}
	if short != .Animation {
		put(c, property, {kind = .Text, span = span(from, to)})
		return true
	}
	for p in Others.Animation_Name ..= Others.Animation_Play {
		put(c, of_other(p), {kind = .Text, word = .All, span = span(from, to)})
	}
	return true
}

// Reads the next part of a list into the field of a property, or into all of them. `is_last` says that no other one is
// behind it.
@(private)
animation_part :: proc "contextless" (r: ^Reader, property: Property, whole: bool, one: ^Animation) -> (is_last, ok: bool) {
	c := r.c
	times, count := 0, 0
	seen: bit_set[enum u8 {Name, Timing, Count, Direction, Fill, Play}; u8]
	for {
		t := next_solid(r)
		if t.kind == .Comma || t.kind == .End {
			return t.kind == .End, count > 0 && (whole || count == 1)
		}
		count += 1
		word := text_of(c, t.text) if t.kind == .Ident || t.kind == .Function else ""
		// https://www.w3.org/TR/css-values-4/#time
		time, is_time := f32(0), false
		#partial switch t.kind {
		case .Dimension:
			unit := text_of(c, t.text)
			time = t.number * (0.001 if html.same(unit, "ms") else 1)
			is_time = html.same(unit, "s") || html.same(unit, "ms")
		case .Function:
			block_skip(r)
			time, is_time = 1, math_is(word) // how long does not matter much here
		case .Ident: is_time = html.same(word, "auto") && (whole && times == 0 || property == of_other(.Animation_Duration))
		}
		fits :: proc "contextless" (whole: bool, property: Property, p: Others) -> bool {
			return whole || property == of_other(p)
		}
		if is_time {
			switch {
			case whole && times == 0, property == of_other(.Animation_Duration):
				if time < 0 {
					return
				}
				one.duration = time
			case whole && times == 1, property == of_other(.Animation_Delay): one.delay = time
			case property == of_other(.Animation_Count) && t.kind == .Function: one.count = 1
			case: return
			}
			times += 1
			continue
		}
		if fits(whole, property, .Animation_Timing) && .Timing not_in seen && is_timing(word, t.kind == .Function) {
			if !whole { // in the shorthand it does not count how it is said
				inside := Reader{c, int(t.at), r.at}
				first := next_solid(&inside)
				_ = easing_read(&inside, &first, nil) or_return
			}
			one.timing = span(int(t.at), r.at)
			seen += {.Timing}
			continue
		}
		if t.kind == .Function {
			return
		}
		if fits(whole, property, .Animation_Count) && .Count not_in seen && (t.kind == .Number && t.number >= 0 || html.same(word, "infinite")) {
			one.count, one.endless = t.number, t.kind == .Ident
			seen += {.Count}
			continue
		}
		if fits(whole, property, .Animation_Direction) && .Direction not_in seen {
			if direction, is_known := direction_of(word); is_known {
				one.direction = direction
				seen += {.Direction}
				continue
			}
		}
		if fits(whole, property, .Animation_Fill) && .Fill not_in seen {
			if fill, is_known := fill_of(word); is_known {
				one.fill = fill
				seen += {.Fill}
				continue
			}
		}
		if how, is_known := compose_of(word); is_known && property == of_other(.Animation_Compose) && !whole {
			one.compose = how
			continue
		}
		if fits(whole, property, .Animation_Play) && .Play not_in seen && (html.same(word, "running") || html.same(word, "paused")) {
			one.paused = html.same(word, "paused")
			seen += {.Play}
			continue
		}
		if !fits(whole, property, .Animation_Name) || .Name in seen || t.text.count == 0 {
			return
		}
		if t.kind == .String || t.kind == .Ident && !is_common(c, t.text) {
			one.name = t.text
		} else if t.kind != .Ident || word_find(word) != .None {
			return
		}
		seen += {.Name}
	}
}

// https://www.w3.org/TR/css-easing-1/#easing-functions, which does not matter for the end
@(private)
is_timing :: proc "contextless" (name: string, is_function: bool) -> bool {
	if is_function {
		return html.same(name, "cubic-bezier") || html.same(name, "steps") || html.same(name, "linear")
	}
	for one in ([?]string{"ease", "linear", "ease-in", "ease-out", "ease-in-out", "step-start", "step-end"}) {
		if html.same(name, one) {
			return true
		}
	}
	return false
}

@(private)
direction_of :: proc "contextless" (name: string) -> (Direction, bool) {
	switch {
	case html.same(name, "normal"): return .Normal, true
	case html.same(name, "reverse"): return .Reverse, true
	case html.same(name, "alternate"): return .Alternate, true
	case html.same(name, "alternate-reverse"): return .Alternate_Reverse, true
	}
	return .Normal, false
}

@(private)
fill_of :: proc "contextless" (name: string) -> (bit_set[Fill; u8], bool) {
	switch {
	case html.same(name, "none"): return {}, true
	case html.same(name, "forwards"): return {.Forwards}, true
	case html.same(name, "backwards"): return {.Backwards}, true
	case html.same(name, "both"): return {.Forwards, .Backwards}, true
	}
	return {}, false
}

// -- What is left of them --

// Where an animation stays, from 0 to 1, or that nothing of it does.
// https://www.w3.org/TR/web-animations-1/#calculating-the-active-time and the sections behind it
@(private)
animation_rest :: proc "contextless" (one: ^Animation) -> (at: f32, stays, is_between: bool) {
	overall := one.count
	ended := true
	if one.paused || one.delay < 0 && !one.endless && .Forwards not_in one.fill { // it stands where it begins
		if one.delay > 0 {
			overall, ended = 0, false
			stays = .Backwards in one.fill
		} else if one.duration > 0 && (one.endless || -one.delay < one.duration * one.count) {
			overall, ended = -one.delay / one.duration, false
			stays, is_between = true, true
		}
	} else if one.endless && one.duration > 0 {
		return
	}
	if ended {
		stays = .Forwards in one.fill
	}
	overall = min(overall, 1e6) // our choice
	whole := int(overall)
	at = overall - f32(whole)
	if ended && (one.endless || at == 0 && whole > 0) {
		at, whole = 1, 0 if one.endless else whole - 1
	}
	is_back := one.direction == .Reverse
	#partial switch one.direction {
	case .Alternate: is_back = whole % 2 == 1
	case .Alternate_Reverse: is_back = whole % 2 == 0 && !(ended && one.endless)
	}
	return 1 - at if is_back else at, stays, is_between
}

// The animations of the element whose winners these are, the later ones above the earlier ones.
// https://www.w3.org/TR/css-animations-1/#animation-name. Variables from `important` on are !important.
@(private)
animations_apply :: proc "contextless" (c: ^Sheets, made: u32, important: int) {
	if c.winners[of_other(.Animation_Name)] == nil {
		return
	}
	parts: [int(Others.Animation_Play) - int(Others.Animation_Name) + 1][ANIMATIONS_MOST]Animation
	counts: [len(parts)]int
	for i in 0 ..< len(parts) {
		p := of_other(.Animation_Name) + Property(i)
		d := c.winners[p]
		if d != nil && d.kind == .Raw {
			d = expand(c, d, p, nil)
		}
		if d == nil || d.kind != .Text {
			continue
		}
		c.animate_left -= 1 + int(d.span.count) / 16
		r := Reader{c, int(d.span.at), int(d.span.at + d.span.count)}
		for is_last := false; !is_last && counts[i] < ANIMATIONS_MOST; counts[i] += 1 {
			parts[i][counts[i]].count = 1
			is_last, _ = animation_part(&r, p, d.word == .All, &parts[i][counts[i]])
		}
	}
	if c.animate_left < 0 {
		return
	}
	custom_from := c.custom_count
	endless: [ANIMATIONS_MOST]^Keyframes
	endless_count := 0
	for number in 0 ..< counts[0] {
		one := Animation{count = 1}
		for i in 0 ..< len(parts) {
			if counts[i] == 0 {
				continue
			}
			// A list that is shorter begins again. https://www.w3.org/TR/css-animations-1/#animation-name
			read := &parts[i][number % counts[i]]
			#partial switch Others(int(Others.Animation_Name) + i) {
			case .Animation_Name:      one.name = read.name
			case .Animation_Duration:  one.duration = read.duration
			case .Animation_Delay:     one.delay = read.delay
			case .Animation_Count:     one.count, one.endless = read.count, read.endless
			case .Animation_Direction: one.direction = read.direction
			case .Animation_Fill:      one.fill = read.fill
			case .Animation_Timing:    one.timing = read.timing
			case .Animation_Compose:   one.compose = read.compose
			case .Animation_Play:      one.paused = read.paused
			}
		}
		at, stays, is_between := animation_rest(&one)
		if c.frames_taint && !stays && one.duration > 0 && one.name.count > 0 {
			if set := keyframes_find(c, text_of(c, one.name)); set != nil {
				keyframes_taint(c, set)
			}
		}
		if stays && one.name.count > 0 {
			if set := keyframes_find(c, text_of(c, one.name)); set != nil {
				place := u32(at * WHOLE + 0.5)
				is_between &&= c.between_count < len(c.betweens)
				if is_between {
					c.betweens[c.between_count] = {set = set, at = place, easing = one.timing, how = one.compose}
					c.between_count += 1
				}
				keyframe_take(c, set, place, important, custom_from, only_customs = is_between)
			}
		} else if one.endless && !one.paused && one.duration > 0 && one.delay <= 0 && one.name.count > 0 {
			if set := keyframes_find(c, text_of(c, one.name)); set != nil {
				if keyframes_rest(c, set) {
					keyframe_take(c, set, 0, important, custom_from)
				} else {
					endless[endless_count] = set
					endless_count += 1
				}
			}
		}
	}
	for p in ([2]Property{of_other(.Opacity), of_word(.Visibility)}) {
		if endless_count == 0 || !hides(c, p, c.winners[p]) {
			continue
		}
		for set in endless[:endless_count] {
			if at, ok := keyframe_seen(c, set, p); ok {
				keyframe_take(c, set, at, important, custom_from)
				break
			}
		}
	}
	if count := c.custom_count - custom_from; count > 0 {
		scope_add(c, made, custom_from, count)
	}
}

// Whether nothing changes from the first keyframe to the last one
@(private)
keyframes_rest :: proc "contextless" (c: ^Sheets, set: ^Keyframes) -> bool {
	from := &c.selectors[set.first]
	begins, ends := false, false
	for number := set.first; number != 0; number = c.selectors[number].next {
		s := &c.selectors[number]
		c.animate_left -= 1 + int(s.decl_count)
		if c.animate_left < 0 || s.decl_count != from.decl_count {
			return false
		}
		begins, ends = begins || s.specificity == 0, ends || s.specificity == WHOLE
		for &d, i in c.decls[s.decl_first:][:s.decl_count] {
			a, b := c.decls[from.decl_first + type_of(from.decl_first)(i)], d
			c.animate_left -= int(a.span.count + a.more.count) / 16
			if text_of(c, a.span) != text_of(c, b.span) || text_of(c, a.more) != text_of(c, b.more) {
				return false
			}
			a.span, a.more, b.span, b.more = {}, {}, {}, {}
			if a != b {
				return false
			}
		}
	}
	return begins && ends
}

// Whether what an element says of its opacity or visibility hides it all
@(private)
hides :: proc "contextless" (c: ^Sheets, p: Property, d: ^Decl) -> bool {
	d := d
	if d != nil && d.kind == .Raw {
		d = expand(c, d, p, nil)
	}
	if d == nil {
		return false
	}
	return d.kind == .Number && d.number <= 0 || d.kind == .Word && d.word == .Hidden
}

// The first keyframe that says that the element is seen
@(private)
keyframe_seen :: proc "contextless" (c: ^Sheets, set: ^Keyframes, p: Property) -> (at: u32, ok: bool) {
	for number := set.first; number != 0; number = c.selectors[number].next {
		s := &c.selectors[number]
		c.animate_left -= 1 + int(s.decl_count)
		if c.animate_left < 0 {
			break
		}
		if ok && s.specificity >= at {
			continue
		}
		for &d in c.decls[s.decl_first:][:s.decl_count] {
			if d.property == p && d.short == .None && d.kind != .Custom && !hides(c, p, &d) {
				at, ok = s.specificity, true
			}
		}
	}
	return
}

// What the keyframe there says, or the nearest one. What is between two is only worked out for properties, and not for variables.
@(private)
keyframe_take :: proc "contextless" (c: ^Sheets, set: ^Keyframes, at: u32, important, important_end: int, only_customs := false) {
	away :: proc "contextless" (a, b: u32) -> u32 {
		return max(a, b) - min(a, b)
	}
	nearest := u32(at)
	if at != 0 && at != WHOLE {
		nearest = WHOLE if away(at, WHOLE) < at else 0
		for number := set.first; number != 0; number = c.selectors[number].next {
			c.animate_left -= 1
			if offset := c.selectors[number].specificity; away(offset, at) < away(nearest, at) {
				nearest = offset
			}
		}
	}
	for number := set.first; number != 0; number = c.selectors[number].next {
		s := &c.selectors[number]
		c.animate_left -= 1
		if s.specificity != nearest {
			continue
		}
		c.animate_left -= int(s.decl_count)
		if c.animate_left < 0 {
			break
		}
		decls: for &d in c.decls[s.decl_first:][:s.decl_count] {
			if d.important {
				continue
			}
			if d.kind == .Custom {
				for &one in c.customs[important:important_end] {
					c.animate_left -= 1 + int(one.count)
					if text_of(c, one.name) == text_of(c, d.span) {
						continue decls
					}
					if _, found := run_find(c, &one, text_of(c, d.span), d.color); found {
						continue decls
					}
				}
				winners_take(c, ([^]Decl)(&d)[:1], false)
				continue
			}
			if only_customs {
				continue
			}
			is_short := d.kind == .Raw && d.short != .None
			c.animate_left -= PROPERTIES / 8 if is_short else 0
			for p in (Property(0) if is_short else d.property) ..< (Property(PROPERTIES) if is_short else d.property + 1) {
				to := turned(p) if d.flows && c.turns else p
				if (!is_short || covers(d.short, p)) && !animation_is(p) && !transition_is(p) && p != of_other(.Contain) && (c.winners[to] == nil || !c.winners[to].important) {
					c.winners[to] = &d
				}
			}
		}
	}
}
