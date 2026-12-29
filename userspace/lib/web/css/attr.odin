#+vet !unused-procedures
package css

import "lib:strings"
import "lib:web/html"

/*
attr(), which stands for what an attribute of the element says. https://drafts.csswg.org/css-values-5/#attr-notation

It is put in its place like a variable, once the element is known. Our choices: only where it stands in the property itself, not in
a variable, whose text can be read by elements that do not have the attribute, and @supports says that there is none. In `content`
it is read when the text is made: see content_read. No address comes out of one, for which see taint_add.
*/

@(private = "file")
Attr :: struct {
	name, type, unit: Span, // `type` is what stands in type()
	kind: enum u8 {
		Text,
		Number,
		Percent,
		Unit,
		Type,
	},
	has_other: bool, // there is a fallback
	other: Span,
}

@(private)
attr_is :: #force_inline proc "contextless" (name: string) -> bool {
	return html.same(name, "attr")
}

// Behind the ( of attr(), up to and with its ). Not ok if it is not written as one.
@(private = "file")
attr_read :: proc "contextless" (r: ^Reader) -> (a: Attr, ok: bool) {
	c := r.c
	from := r.at
	block_skip(r)
	to := r.at - 1 if r.at > from && c.bytes[r.at - 1] == ')' else r.at // it can end with the sheet
	inner := Reader{c, from, max(to, from)}
	t := next_solid(&inner)
	if t.kind != .Ident {
		return
	}
	a.name = t.text
	t = next_solid(&inner)
	#partial switch t.kind {
	case .Function:
		html.same(text_of(c, t.text), "type") or_return
		a.kind = .Type
		begins := inner.at
		block_skip(&inner)
		a.type = span(begins, max(inner.at - 1 if c.bytes[inner.at - 1] == ')' else inner.at, begins))
		t = next_solid(&inner)
	case .Ident:
		word := text_of(c, t.text)
		a.kind, a.unit = .Text if html.same(word, "raw-string") else .Number if html.same(word, "number") else .Unit, t.text
		t = next_solid(&inner)
	case .Delim:
		(t.char == '%') or_return
		a.kind = .Percent
		t = next_solid(&inner)
	}
	if t.kind == .Comma {
		a.has_other, a.other = true, span(inner.at, inner.end)
		begins := next_solid(&inner)
		if begins.kind == .Open && begins.char == '{' { // then it is all in there. https://drafts.csswg.org/css-values-5/#component-function-commas
			first := inner.at
			block_skip(&inner)
			a.other = span(first, max(inner.at - 1, first))
			return a, next_solid(&inner).kind == .End
		}
		return a, true
	}
	return a, t.kind == .End
}

// Whether each attr() in a value is written as one. If there is a variable in it, nobody knows yet.
@(private)
attrs_fit :: proc "contextless" (c: ^Sheets, from, to: int) -> bool {
	r := Reader{c, from, to}
	for {
		t := next(&r)
		if t.kind == .End {
			return true
		}
		if t.kind == .Function && attr_is(text_of(c, t.text)) {
			_ = attr_read(&r) or_return
		}
	}
}

// Behind the ( of an attr() of the element whose style is made: adds what it stands for.
@(private)
attr_add :: proc "contextless" (r: ^Reader, scope: u32, is_own: bool, depth, most: int) -> bool {
	c := r.c
	a := attr_read(r) or_return
	c.has_taint = true
	before := c.used
	folded: [64]u8
	name := text_of(c, a.name)
	value := ""
	has := false
	if len(name) <= len(folded) {
		for i in 0 ..< len(name) {
			folded[i] = html.lower(name[i])
		}
		value, has = html.attr(c.d, c.made_for, string(folded[:len(name)]))
	}
	if has && len(value) < TEXT_MOST && value_add(c, &a, value, scope, is_own, depth, most) {
		return true
	}
	c.used = before
	if a.has_other {
		return replaced(c, a.other, scope, is_own, depth + 1, most)
	}
	return a.kind == .Text && text_add(c, "\"\"", most)
}

@(private = "file")
text_add :: proc "contextless" (c: ^Sheets, text: string, most: int) -> bool {
	if c.used + len(text) + 1 > min(most, len(c.bytes)) {
		return false
	}
	c.used += copy(c.bytes[c.used:], text)
	return true
}

@(private = "file")
value_add :: proc "contextless" (c: ^Sheets, a: ^Attr, value: string, scope: u32, is_own: bool, depth, most: int) -> bool {
	at := c.used
	if a.kind == .Text {
		text_add(c, "\"", most) or_return
		for i in 0 ..< len(value) {
			switch value[i] {
			case '"', '\\': text_add(c, "\\", most) or_return
			case '\n':
				text_add(c, "\\a ", most) or_return
				continue
			}
			text_add(c, value[i:][:1], most) or_return
		}
		return text_add(c, "\"", most)
	}
	text_add(c, strings.trim(value), most) or_return
	text := span(at, c.used)
	r := Reader{c, at, c.used}
	if a.kind != .Type {
		(next(&r).kind == .Number && next(&r).kind == .End) or_return
		if a.kind == .Percent {
			return text_add(c, "%", most)
		}
		if a.kind == .Unit {
			unit := text_of(c, a.unit)
			_, known := unit_find(unit)
			(known || angle_unit(unit) != 0 || html.same(unit, "s") || html.same(unit, "ms")) or_return
			return text_add(c, unit, most)
		}
		return true
	}
	from := c.used
	replaced(c, text, scope, is_own, depth + 1, most) or_return // it can have variables in it
	to := c.used
	type_has(c, a.type, from, to) or_return
	c.used = at + copy(c.bytes[at:], c.bytes[from:to])
	return true
}

// Whether a value is of one of the types in type(). https://drafts.csswg.org/css-values-5/#css-syntax
@(private = "file")
type_has :: proc "contextless" (c: ^Sheets, type: Span, from, to: int) -> bool {
	r := Reader{c, int(type.at), int(type.at + type.count)}
	has := false
	for count := 0; ; count += 1 {
		t := next_solid(&r)
		if t.kind == .Delim && t.char == '*' {
			return count == 0 && next_solid(&r).kind == .End && to > from
		}
		if t.kind == .Delim && t.char == '<' {
			name := next(&r)
			(name.kind == .Ident) or_return
			end := next(&r)
			(end.kind == .Delim && end.char == '>') or_return
			known, fits := one_has(c, text_of(c, name.text), from, to)
			known or_return
			has |= fits
		} else {
			(t.kind == .Ident) or_return
			has |= string(c.bytes[from:to]) == text_of(c, t.text)
		}
		t = next_solid(&r)
		if t.kind == .End {
			return has
		}
		(t.kind == .Delim && t.char == '|') or_return // our choice: no lists
	}
}

@(private = "file")
one_has :: proc "contextless" (c: ^Sheets, type: string, from, to: int) -> (known, fits: bool) {
	r := Reader{c, from, to}
	t := next_solid(&r)
	other := Sizes{font = 16, root = 16, line = 18}
	sum := Sum{}
	name := text_of(c, t.text)
	#partial switch t.kind {
	case .Number:    sum = {px = t.number, type = .Number, ok = true}
	case .Percent:   sum = {percent = 1, type = .Length, ok = true}
	case .Dimension:
		if _, is_length := unit_find(name); is_length {
			sum = {type = .Length, ok = true}
		} else if angle_unit(name) != 0 {
			sum = {type = .Angle, ok = true}
		} else if html.same(name, "s") || html.same(name, "ms") {
			sum = {type = .Time, ok = true}
		}
	case .Function:
		if math_is(name) {
			sum = function_read(&r, &other, name, 0)
		}
	}
	is_zero := t.kind == .Number && t.number == 0
	switch type {
	case "number":            fits = sum.ok && sum.type == .Number
	case "integer":           fits = sum.ok && sum.type == .Number && (t.whole || t.kind == .Function)
	case "percentage":        fits = sum.ok && sum.type == .Length && sum.percent != 0 && sum.px == 0
	case "length":            fits = sum.ok && sum.type == .Length && sum.percent == 0 || is_zero
	case "length-percentage": fits = sum.ok && sum.type == .Length || is_zero
	case "angle":             fits = sum.ok && sum.type == .Angle
	case "time":              fits = sum.ok && sum.type == .Time
	case "string":            fits = t.kind == .String
	case "custom-ident":      fits = t.kind == .Ident && !is_common_name(name)
	case "color":
		if t.kind == .Function {
			_, fits = tint_function(&r, name, &other)
		} else {
			_, fits = tint_read(&r, &t, &other)
		}
	case: return
	}
	return true, fits && next_solid(&r).kind == .End
}

// https://www.w3.org/TR/css-values-4/#identifier-value
@(private = "file")
is_common_name :: proc "contextless" (name: string) -> bool {
	#partial switch word_find(name) {
	case .Inherit, .Initial, .Unset, .Revert, .Revert_Layer: return true
	}
	return html.same(name, "default")
}
