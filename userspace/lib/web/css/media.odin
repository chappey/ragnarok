#+vet !unused-procedures
package css

import "lib:math"
import "lib:web/html"

/*
Media queries, and the conditions that those of containers share with them. https://www.w3.org/TR/mediaqueries-4/

What is not known here is neither true nor false, and stays so with a `not`. A query that is not written as it has to be
is `not all`, and the others beside it still count.
*/

// In the order in which `and` is the least of two and `or` the most. https://www.w3.org/TR/mediaqueries-4/#evaluating
@(private)
Truth :: enum u8 {
	No,
	Unknown,
	Yes,
}

@(private = "file")
inverse :: proc "contextless" (t: Truth) -> Truth {
	return Truth(int(Truth.Yes) - int(t))
}

// What a condition is about: the window or a container
@(private)
Around :: struct {
	w, h:         f32,
	sizes:        Sizes,
	is_container: bool,
}

// Whether a list of media queries fits this window. https://www.w3.org/TR/mediaqueries-4/#mq-list
@(private)
media_fits :: proc "contextless" (c: ^Sheets, from, to: int) -> bool {
	if to_is_blank(c, from, to) {
		return true
	}
	list := Reader{c, from, to}
	for more := true; more; {
		one: Reader
		one, more = query_next(&list)
		if truth, ok := query_ask(&one); ok && truth == .Yes {
			return true
		}
	}
	return false
}

// A list of media queries as scripts see it, where `not all` stands for each that is not one. The same text if there is no
// room in `into`. https://drafts.csswg.org/cssom/#serialize-a-media-query-list
media_text :: proc "contextless" (c: ^Sheets, text: string, into: []u8) -> string {
	used := c.used
	defer c.used = used
	kept := keep(c, text)
	from, to := int(kept.at), int(kept.at + kept.count)
	if to_is_blank(c, from, to) {
		return "" if len(text) == int(kept.count) else text
	}
	list := Reader{c, from, to}
	count := 0
	for more := true; more; {
		one: Reader
		one, more = query_next(&list)
		said := text_of(c, trimmed(c, one.at, one.end))
		if _, ok := query_ask(&one); !ok {
			said = "not all"
		}
		if count + len(said) + len(", ") > len(into) {
			return text
		}
		count += copy(into[count:], said)
		count += copy(into[count:], ", ") if more else 0
	}
	return string(into[:count])
}

// The part of a list up to its next comma, and whether there is one.
@(private = "file")
query_next :: proc "contextless" (list: ^Reader) -> (one: Reader, more: bool) {
	one = list^
	for {
		t := next(list)
		#partial switch t.kind {
		case .Open, .Function: block_skip(list)
		case .End: return
		case .Comma:
			one.end = int(t.at)
			return one, true
		}
	}
}

// https://www.w3.org/TR/mediaqueries-4/#typedef-media-query. Not `ok` if it is none.
@(private = "file")
query_ask :: proc "contextless" (r: ^Reader) -> (truth: Truth, ok: bool) {
	c := r.c
	font := 16 * c.zoom
	around := Around{w = c.width, h = c.height, sizes = {font = font, root = font, line = 18 * c.zoom}}
	ahead := r^
	t := next_solid(&ahead)
	if t.kind != .Ident {
		return condition_ask(r, &around)
	}
	word := text_of(c, t.text)
	inverted := html.same(word, "not")
	if inverted || html.same(word, "only") {
		t = next_solid(&ahead)
		if t.kind != .Ident {
			return condition_ask(r, &around) // where there is no `only`
		}
		word = text_of(c, t.text)
	}
	for reserved in ([?]string{"not", "only", "and", "or", "layer"}) {
		if html.same(word, reserved) {
			return
		}
	}
	truth = .Yes if html.same(word, "all") || html.same(word, "screen") else .No
	if t = next_solid(&ahead); t.kind != .End {
		if t.kind != .Ident || !html.same(text_of(c, t.text), "and") {
			return
		}
		truth = min(truth, condition_ask(&ahead, &around, takes_or = false) or_return)
	}
	return inverse(truth) if inverted else truth, true
}

// A condition, up to the end. https://www.w3.org/TR/mediaqueries-4/#typedef-media-condition
@(private)
condition_ask :: proc "contextless" (r: ^Reader, around: ^Around, depth := 0, takes_or := true) -> (truth: Truth, ok: bool) {
	c := r.c
	t := next_solid(r)
	if t.kind == .Ident && html.same(text_of(c, t.text), "not") {
		truth = brackets_ask(r, next_solid(r), around, depth) or_return
		return inverse(truth), next_solid(r).kind == .End
	}
	truth = brackets_ask(r, t, around, depth) or_return
	either := false
	for count := 0; ; count += 1 {
		t = next_solid(r)
		if t.kind == .End {
			return truth, true
		}
		word := text_of(c, t.text) if t.kind == .Ident else ""
		is_or := html.same(word, "or")
		if !is_or && !html.same(word, "and") || is_or && !takes_or || count > 0 && is_or != either {
			return .No, false
		}
		either = is_or
		one := brackets_ask(r, next_solid(r), around, depth) or_return
		truth = max(truth, one) if either else min(truth, one)
	}
}

// One pair of ( ), with what has to be known or asked for in it. https://www.w3.org/TR/mediaqueries-4/#typedef-media-in-parens
@(private = "file")
brackets_ask :: proc "contextless" (r: ^Reader, t: Token, around: ^Around, depth: int) -> (truth: Truth, ok: bool) {
	if t.kind == .Function {
		block_skip(r)
		return .Unknown, true
	}
	if t.kind != .Open || t.char != '(' {
		return
	}
	inside := Reader{r.c, r.at, r.at}
	block_skip(r)
	inside.end = r.at
	if r.at > inside.at && r.c.bytes[r.at - 1] == ')' { // or the end has closed it
		inside.end -= 1
	}
	if depth == DEPTH_MOST {
		return .Unknown, true
	}
	whole := inside
	if truth, ok = condition_ask(&whole, around, depth + 1); ok {
		return
	}
	return feature_ask(inside, around), true
}

@(private)
to_is_blank :: proc "contextless" (c: ^Sheets, from, to: int) -> bool {
	for ch in c.bytes[from:to] {
		if !html.is_space(ch) {
			return false
		}
	}
	return true
}

// -- Features -- https://www.w3.org/TR/mediaqueries-4/#mq-features

// What the values of a feature are
@(private = "file")
Measure :: enum u8 {
	Length,
	Ratio,
	Resolution,
	Integer,
	Number,
	Flag, // 0 or 1
}

// One that has words, and which of those it is here. "" is none of them
@(private = "file")
Choice :: struct {
	name, now: string,
	words:     [5]string,
}

@(private = "file", rodata)
CHOICES := [?]Choice {
	{"scan", "", {0 = "interlace", 1 = "progressive"}},
	{"update", "fast", {0 = "none", 1 = "slow", 2 = "fast"}},
	{"overflow-block", "scroll", {0 = "none", 1 = "scroll", 2 = "paged"}},
	{"overflow-inline", "scroll", {0 = "none", 1 = "scroll"}},
	{"hover", "hover", {0 = "none", 1 = "hover"}},
	{"any-hover", "hover", {0 = "none", 1 = "hover"}},
	{"pointer", "fine", {0 = "none", 1 = "coarse", 2 = "fine"}},
	{"any-pointer", "fine", {0 = "none", 1 = "coarse", 2 = "fine"}},
	{"scripting", "none", {0 = "none", 1 = "initial-only", 2 = "enabled"}},
	{"color-gamut", "srgb", {0 = "srgb", 1 = "p3", 2 = "rec2020"}},
	{"dynamic-range", "standard", {0 = "standard", 1 = "high"}},
	{"video-dynamic-range", "standard", {0 = "standard", 1 = "high"}},
	{"inverted-colors", "none", {0 = "none", 1 = "inverted"}},
	{"forced-colors", "none", {0 = "none", 1 = "active"}},
	{"prefers-color-scheme", "light", {0 = "light", 1 = "dark"}},
	{"prefers-reduced-motion", "reduce", {0 = "no-preference", 1 = "reduce"}},
	{"prefers-reduced-transparency", "no-preference", {0 = "no-preference", 1 = "reduce"}},
	{"prefers-reduced-data", "no-preference", {0 = "no-preference", 1 = "reduce"}},
	{"prefers-contrast", "no-preference", {0 = "no-preference", 1 = "less", 2 = "more", 3 = "custom"}},
	{"display-mode", "browser", {0 = "browser", 1 = "fullscreen", 2 = "standalone", 3 = "minimal-ui", 4 = "picture-in-picture"}},
}

// What stands on one side of a sign: a name or a value
@(private = "file")
Side :: struct {
	first:    Token,
	sum:      Sum, // of a calculation, if it is one
	under:    f32, // what is behind a /
	has_under: bool,
}

// What is in one pair of ( ), as in (max-width: 640px) or (400px <= width).
@(private = "file")
feature_ask :: proc "contextless" (inside: Reader, around: ^Around) -> Truth {
	r := inside
	c := r.c
	around.sizes.bare = true // a percentage is of nothing here, also inside of a sign()
	sides: [3]Side
	signs: [2]u8
	equal: [2]bool
	count := 0
	for {
		if count == len(sides) || !side_read(&r, &sides[count], &around.sizes) {
			return .Unknown
		}
		count += 1
		t := next_solid(&r)
		if t.kind == .End {
			break
		}
		if count == len(sides) || t.kind != .Colon && (t.kind != .Delim || t.char != '<' && t.char != '>' && t.char != '=') {
			return .Unknown
		}
		signs[count - 1] = t.char // also of a colon
		if t.kind == .Delim && t.char != '=' && peek(&r) == '=' {
			equal[count - 1] = true
			r.at += 1
		}
	}
	at := 0 // of the name
	if sides[0].first.kind != .Ident {
		at = 1
	}
	if at >= count || sides[at].first.kind != .Ident {
		return .Unknown
	}
	name := text_of(c, sides[at].first.text)
	plain := count == 2 && signs[0] == ':' // (name: value)
	if count == 2 && plain && at != 0 || count == 3 && (at != 1 || signs[0] != signs[1] || signs[0] != '<' && signs[0] != '>') {
		return .Unknown
	}
	if html.same(name, "orientation") {
		words := [5]string{0 = "portrait", 1 = "landscape"}
		return choice_ask(c, &sides[1], words, words[1 if around.w > around.h else 0], count, plain)
	}
	if !around.is_container {
		for &one in CHOICES {
			if html.same(name, one.name) {
				return choice_ask(c, &sides[1], one.words, one.now, count, plain)
			}
		}
	}

	is_webkit := len(name) > 8 && html.same(name[:8], "-webkit-") // https://compat.spec.whatwg.org/#css-media-queries-webkit-device-pixel-ratio
	if is_webkit {
		name = name[8:]
	}
	limit := u8(0)
	if len(name) > 4 && (html.same(name[:4], "min-") || html.same(name[:4], "max-")) {
		if !plain {
			return .Unknown
		}
		limit = '>' if html.lower(name[1]) == 'i' else '<'
		name = name[4:]
	}
	have, measure, known := feature_find(c, around, name, is_webkit)
	if !known || limit != 0 && measure == .Flag {
		return .Unknown
	}
	if count == 1 {
		return .Yes if have != 0 else .No
	}
	fits := true
	for &side, i in sides[:count] {
		if i == at {
			continue
		}
		value, ok := side_value(c, &side, measure, &around.sizes)
		if !ok || measure == .Flag && !plain {
			return .Unknown
		}
		sign, or_same := signs[max(i - 1, 0)], equal[max(i - 1, 0)]
		switch {
		case limit != 0: sign, or_same = limit, true
		case i < at && sign != '=': sign = '<' if sign == '>' else '>' // the value is in front of it
		}
		switch sign {
		case '<': fits &&= have < value || or_same && have == value
		case '>': fits &&= have > value || or_same && have == value
		case:     fits &&= have == value
		}
	}
	return .Yes if fits else .No
}

@(private = "file")
choice_ask :: proc "contextless" (c: ^Sheets, side: ^Side, words: [5]string, now: string, count: int, plain: bool) -> Truth {
	if count == 1 { // https://www.w3.org/TR/mediaqueries-4/#mq-boolean-context
		return .No if now == "" || now == "none" || now == "no-preference" else .Yes
	}
	if !plain || side.first.kind != .Ident {
		return .Unknown
	}
	said := text_of(c, side.first.text)
	for word in words {
		if word != "" && html.same(said, word) {
			return .Yes if word == now else .No
		}
	}
	return .Unknown
}

// What a feature with numbers is here
@(private = "file")
feature_find :: proc "contextless" (c: ^Sheets, around: ^Around, name: string, is_webkit: bool) -> (have: f32, measure: Measure, known: bool) {
	if is_webkit {
		return 1, .Number, html.same(name, "device-pixel-ratio") && !around.is_container
	}
	switch {
	case html.same(name, "width"):  return around.w, .Length, true
	case html.same(name, "height"): return around.h, .Length, true
	case html.same(name, "aspect-ratio"): return ratio(around.w, around.h), .Ratio, true
	case around.is_container: // https://www.w3.org/TR/css-contain-3/#size-container
		switch {
		case html.same(name, "inline-size"): return around.w, .Length, true
		case html.same(name, "block-size"):  return around.h, .Length, true
		}
		return
	}
	w, h := c.screen.x, c.screen.y
	if c.screen == {} {
		w, h = c.width, c.height
	}
	switch {
	case html.same(name, "device-width"):  return w, .Length, true
	case html.same(name, "device-height"): return h, .Length, true
	case html.same(name, "device-aspect-ratio"): return ratio(w, h), .Ratio, true
	case html.same(name, "resolution"):  return 1, .Resolution, true
	case html.same(name, "color"):       return 8, .Integer, true
	case html.same(name, "color-index"): return 0, .Integer, true
	case html.same(name, "monochrome"):  return 0, .Integer, true
	case html.same(name, "grid"):        return 0, .Flag, true
	}
	return
}

@(private = "file")
ratio :: proc "contextless" (w, h: f32) -> f32 {
	return w / h if h > 0 else f32(math.INF)
}

@(private = "file")
side_read :: proc "contextless" (r: ^Reader, side: ^Side, sizes: ^Sizes) -> bool {
	one :: proc "contextless" (r: ^Reader, sizes: ^Sizes) -> (t: Token, sum: Sum, ok: bool) {
		t = next_solid(r)
		#partial switch t.kind {
		case .Ident, .Number, .Dimension: return t, {}, true
		case .Function:
			name := text_of(r.c, t.text)
			if math_is(name) {
				sum = function_read(r, sizes, name, 0)
				return t, sum, sum.ok
			}
		}
		return
	}
	side.first, side.sum = one(r, sizes) or_return
	ahead := r^
	if t := next_solid(&ahead); t.kind != .Delim || t.char != '/' {
		return true
	}
	under, sum := one(&ahead, sizes) or_return
	r^ = ahead
	side.under, side.has_under = number_of(under, sum) or_return, true
	return true
}

// A number that is not below 0, where one from a calculation is brought to that
@(private = "file")
number_of :: proc "contextless" (t: Token, sum: Sum) -> (value: f32, ok: bool) {
	if t.kind == .Function {
		return max(sum.px, 0), sum.type == .Number
	}
	return t.number, t.kind == .Number && t.number >= 0
}

@(private = "file")
side_value :: proc "contextless" (c: ^Sheets, side: ^Side, measure: Measure, sizes: ^Sizes) -> (value: f32, ok: bool) {
	t, sum := side.first, side.sum
	if side.has_under && measure != .Ratio {
		return
	}
	is_sum := t.kind == .Function
	switch measure {
	case .Length:
		if is_sum {
			return sum.px, sum.type == .Length
		}
		if t.kind == .Number {
			return 0, t.number == 0
		}
		if t.kind == .Dimension {
			unit := unit_find(text_of(c, t.text)) or_return
			return in_pixels(c, t.number, unit, sizes), true
		}
	case .Ratio: // https://www.w3.org/TR/css-values-4/#ratios
		value = number_of(t, sum) or_return
		return ratio(value, side.under) if side.has_under else value, true
	case .Resolution:
		if is_sum {
			return max(sum.px, 0), sum.type == .Resolution
		}
		if t.kind == .Dimension {
			dots := dots_unit(text_of(c, t.text))
			return t.number * dots, dots > 0 && t.number >= 0
		}
	case .Number, .Integer, .Flag:
		if is_sum {
			value, ok = sum.px, sum.type == .Number
			value = math.round(value) if measure != .Number else value
		} else {
			value, ok = t.number, t.kind == .Number && (t.whole || measure == .Number)
		}
		return value, ok && (measure != .Flag || value == 0 || value == 1)
	}
	return
}
