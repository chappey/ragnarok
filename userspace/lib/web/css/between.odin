#+vet !unused-procedures
package css

import "lib:web/html"

/*
Animations that stand between two of their keyframes: those that are paused there, and those that a sheet starts in their middle.
https://drafts.csswg.org/web-animations-1/#the-effect-value-of-a-keyframe-animation-effect

What is between two values is only known once both are worked out for the element. So its style is made without the animation
first, then with what each of the two keyframes says, and then once more with what mix.odin finds between them. While the
winners are gathered, such animations are only noted, in Sheets.betweens, for `betweens_show`.
*/

BETWEENS_MOST :: 8 // our choice: of one element. Of more, each stands at the nearer keyframe
@(private = "file")
BETWEEN_PROPERTIES_MOST :: 64 // our choice: of one animation. The others stay as they are without it

// What a keyframe does with the value that is there without it. https://drafts.csswg.org/web-animations-1/#animation-composition
Compose :: enum u8 {
	Replace,
	Add,
	Accumulate,
}

// What an animation of a script shows: the declarations of `text`, or something between those of both `ends`, of which an empty
// one stands for what is there without it.
Animated :: struct {
	is_there, is_between: bool,
	text:    string, // if it is between, that of the nearer end
	ends:    [2]string,
	part:    f64, // how far it is from one end to the other, which can be beyond them
	compose: [2]Compose,
}

@(private)
Between :: struct {
	set:     ^Keyframes, // of a sheet, or nil for one of a script
	at:      u32, // in it, as Selector.specificity has it
	easing:  Span, // on the way from each keyframe that says nothing else
	how:     Compose, // the same
	first, count: [2]int, // the declarations of both ends, for one of a script
	part:    f64,
	compose: [2]Compose,
}

@(private = "file")
Ends :: struct {
	decls:   [2]^Decl, // nil: what is there without it
	compose: [2]Compose,
	part:    f64,
}

@(private)
compose_of :: proc "contextless" (name: string) -> (how: Compose, ok: bool) {
	switch {
	case html.same(name, "replace"): return .Replace, true
	case html.same(name, "add"): return .Add, true
	case html.same(name, "accumulate"): return .Accumulate, true
	}
	return
}

// The last declaration of a property among those
@(private = "file")
decl_for :: proc "contextless" (c: ^Sheets, first, count: int, p: Property) -> (found: ^Decl) {
	c.animate_left -= 1 + count
	if c.animate_left < 0 {
		return
	}
	for &d in c.decls[first:][:count] {
		if d.important || d.kind == .Custom {
			continue
		}
		if d.kind == .Raw && d.short != .None {
			found = &d if covers(d.short, turned(p) if d.flows && c.turns else p) else found
		} else if (turned(d.property) if d.flows && c.turns else d.property) == p {
			found = &d
		}
	}
	return
}

// Both keyframes that a property is between
@(private = "file")
ends_find :: proc "contextless" (c: ^Sheets, b: ^Between, p: Property) -> (e: Ends) {
	if b.set == nil {
		for &d, i in e.decls {
			d = decl_for(c, b.first[i], b.count[i], p)
		}
		e.compose, e.part = b.compose, b.part
		return
	}
	numbers: [2]u32
	at := [2]u32{0, WHOLE}
	for number := b.set.first; number != 0; number = c.selectors[number].next {
		s := &c.selectors[number]
		d := decl_for(c, int(s.decl_first), int(s.decl_count), p)
		if d == nil {
			continue
		}
		side := int(s.specificity > b.at || s.specificity == WHOLE)
		if e.decls[side] == nil || (s.specificity >= at[0] if side == 0 else s.specificity <= at[1]) {
			e.decls[side], numbers[side], at[side] = d, number, s.specificity
		}
	}
	easing := b.easing
	for number, i in numbers {
		e.compose[i] = b.how
		if number == 0 {
			continue
		}
		s := &c.selectors[number]
		if d := decl_for(c, int(s.decl_first), int(s.decl_count), of_other(.Animation_Compose)); d != nil && d.kind == .Text && d.word != .All {
			r := Reader{c, int(d.span.at), int(d.span.at + d.span.count)}
			t := next_solid(&r)
			e.compose[i] = compose_of(text_of(c, t.text)) or_else b.how
		}
		if d := decl_for(c, int(s.decl_first), int(s.decl_count), of_other(.Animation_Timing)); i == 0 && d != nil && d.kind == .Text && d.word != .All {
			easing = easing_text(c, d.span, 0)
		}
	}
	e.part = f64(b.at - min(at[0], b.at)) / f64(max(at[1] - at[0], 1))
	e.part = eased(c, text_of(c, easing) if easing.count > 0 else "ease", e.part)
	return
}

// Notes one of a script. False if there is no room.
@(private)
between_note :: proc "contextless" (c: ^Sheets, one: ^Animated) -> bool {
	if c.between_count == len(c.betweens) {
		return false
	}
	b := Between{part = one.part, compose = one.compose}
	for text, i in one.ends {
		b.first[i] = c.decl_count
		at := c.used
		if keep(c, text).count > 0 {
			r := Reader{c, at, c.used}
			declarations_read(&r)
		}
		b.count[i] = c.decl_count - b.first[i]
	}
	near := 1 if one.part >= 0.5 else 0
	for d in c.decls[b.first[near]:][:b.count[near]] { // our choice: variables are not mixed
		if d.kind == .Custom && !d.important {
			custom_add(c, {name = d.span, value = d.more})
		}
	}
	c.betweens[c.between_count] = b
	c.between_count += 1
	return true
}

// Makes a style that was just finished once more, with all that was noted for it. It is the last one, and the counts are those from
// before it was finished.
@(private)
betweens_show :: proc "contextless" (c: ^Sheets, made, above: u32, id: Id, matches: []Match, pseudo: Pseudo, rare_from, transitions_from: int) {
	count := c.between_count
	c.between_count = 0
	for of_script in ([2]bool{false, true}) { // those of a script are above the others
		for &b in c.betweens[:count] {
			if (b.set == nil) == of_script {
				between_show(c, &b, made, above, id, matches, pseudo, rare_from, transitions_from)
			}
		}
	}
}

@(private = "file")
between_show :: #force_no_inline proc "contextless" (c: ^Sheets, b: ^Between, made, above: u32, id: Id, matches: []Match, pseudo: Pseudo, rare_from, transitions_from: int) {
	properties: [BETWEEN_PROPERTIES_MOST]Property
	was: [BETWEEN_PROPERTIES_MOST]^Decl
	count := 0
	for p in 0 ..< Property(PROPERTIES) {
		if count == len(properties) {
			break
		}
		if d := c.winners[p]; animation_is(p) || transition_is(p) || p == of_word(.Direction) || p == of_word(.Unicode_Bidi) || p == of_word(.Writing_Mode) || d != nil && (d.important || is_moving(c, d)) {
			continue
		}
		if e := ends_find(c, b, p); e.decls != {} {
			properties[count], was[count] = p, c.winners[p]
			count += 1
		}
	}
	if count == 0 || int(made) + 3 > len(c.styles) || c.animate_left < 0 {
		return
	}
	used, decls := c.used, c.decl_count
	scope := c.styles[made].scope
	made_new :: proc "contextless" (c: ^Sheets, above, scope: u32, id: Id) -> (number: u32, ok: bool) {
		number = style_add(c, above) or_return
		c.styles[number].scope = scope
		c.expanded = nil // that was with other sizes
		style_finish(c, number, above, id)
		return number, true
	}

	sides := [2]u32{made, made}
	fits := true
	for &side, i in sides {
		has := false
		for p, k in properties[:count] {
			d := ends_find(c, b, p).decls[i]
			c.winners[p] = d if d != nil else was[k]
			has |= d != nil
		}
		if has && fits {
			c.expanded = nil
			reverts_take(c, matches, pseudo)
			side, fits = made_new(c, above, scope, id)
		}
	}
	for p, k in properties[:count] {
		c.winners[p] = was[k]
	}
	if fits {
		mixed: [BETWEEN_PROPERTIES_MOST]Span
		from := c.used
		for p, k in properties[:count] {
			mixed[k] = between_find(c, b, p, made, sides)
		}
		// Only these texts are still needed
		size := c.used - from
		copy(c.bytes[used:], c.bytes[from:][:size])
		c.used, c.decl_count = used + size, decls
		for p, k in properties[:count] {
			if mixed[k].count == 0 { // nobody knows how it is said, so it is at the nearer end
				e := ends_find(c, b, p)
				c.winners[p] = e.decls[int(e.part >= 0.5)]
				c.winners[p] = c.winners[p] if c.winners[p] != nil else was[k]
				continue
			}
			at := c.decl_count
			decl_add(c, {kind = .Raw, property = p, span = span(int(mixed[k].at) - from + used, int(mixed[k].at + mixed[k].count) - from + used)})
			if c.decl_count > at {
				c.winners[p] = &c.decls[at]
			}
		}
	} else {
		c.used, c.decl_count = used, decls
	}
	c.expanded = nil
	reverts_take(c, matches, pseudo)
	c.style_count, c.rare_count, c.transitions_count = int(made), rare_from, transitions_from
	made_new(c, above, scope, id)
}

// The text of what a property has there, or nothing
@(private = "file")
between_find :: #force_no_inline proc "contextless" (c: ^Sheets, b: ^Between, p: Property, made: u32, sides: [2]u32) -> Span {
	if move_name(p) == "" {
		return {}
	}
	e := ends_find(c, b, p)
	under_room, into: [VALUE_BYTES]u8
	under := value_text(c, &c.styles[made], p, under_room[:])
	if int(p) < P_WORDS && c.styles[made].word[.Interpolate_Size] == .Allow_Keywords {
		lengths: [3]Len
		for number, i in ([3]u32{made, sides[0], sides[1]}) {
			lengths[i] = c.styles[number].length[Lengths(p)]
		}
		if what := size_between(&e, Lengths(p), lengths); what != .Mixed {
			return keep(c, under if what == .Under else value_text(c, &c.styles[sides[int(what == .To)]], p, into[:]))
		}
	}
	rooms, blended: [2][VALUE_BYTES]u8
	texts := [2]string{under, under}
	for d, i in e.decls {
		if d == nil {
			continue
		}
		texts[i] = value_text(c, &c.styles[sides[i]], p, rooms[i][:])
		if texts[i] == "" {
			return {}
		}
		if under != "" {
			texts[i] = value_blend(c, p, under, texts[i], e.compose[i], blended[i][:])
		}
	}
	if texts[0] == "" || texts[1] == "" {
		return {}
	}
	return keep(c, value_between(c, p, texts[0], texts[1], e.part, into[:]))
}

@(private = "file")
Size_Between :: enum u8 {
	Mixed, // as all other values
	Under, // what is there without the animation
	From, To, // one of its ends
}

/*
Where a sheet wants a size to go on evenly between a length and what the box needs for what is in it, all that is not just one of
them is a calc-size(). That is left out, so our choice is that the size stays as it is without the animation then. `all` has what is
there without it, and both ends. https://drafts.csswg.org/css-values-5/#interpolate-size
*/
@(private = "file")
size_between :: proc "contextless" (e: ^Ends, p: Lengths, all: [3]Len) -> Size_Between {
	#partial switch p {
	case .Width, .Height, .Min_Width, .Min_Height, .Max_Width, .Max_Height:
	case: return .Mixed
	}
	is_known := true
	for l in all {
		#partial switch l.kind {
		case .Length, .Auto, .Min_Content, .Max_Content, .Fit_Content, .Stretch:
		case: is_known = false
		}
	}
	if !is_known || all[1].kind == .Length && all[2].kind == .Length && (all[0].kind == .Length || e.compose == {}) {
		return .Mixed
	}
	under := all[0].kind
	kinds := [2]type_of(under){all[1].kind, all[2].kind}
	is_sum: [2]bool // of a length and a keyword
	for &kind, i in kinds {
		if e.decls[i] != nil && e.compose[i] != .Replace && (kind == .Length) != (under == .Length) {
			is_sum[i] = true
			kind = under if kind == .Length else kind
		}
	}
	near := int(e.part >= 0.5)
	if kinds[0] != kinds[1] && kinds[0] != .Length && kinds[1] != .Length { // there is no way between two keywords
	} else if kinds[0] == kinds[1] && is_sum == {} || e.part == 0 || e.part == 1 {
	} else {
		return .Under
	}
	return .Under if is_sum[near] else .To if near == 1 else .From
}

// Whether that is what a transition has put there, which is above all animations
@(private = "file")
is_moving :: #force_inline proc "contextless" (c: ^Sheets, d: ^Decl) -> bool {
	for &one in c.decls[c.moving_from:c.moving_to] {
		if d == &one {
			return true
		}
	}
	return false
}
