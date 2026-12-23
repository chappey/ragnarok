package css

import "lib:html"

// From a style sheet to rules. https://www.w3.org/TR/css-syntax-3/#parse-stylesheet

DEPTH_MOST :: 8 // our choice: of @media in @media

@(private)
sheet_read :: proc "contextless" (c: ^Sheets, text: string, number: u32) {
	at := c.used
	if keep(c, text).count == 0 {
		return
	}
	r := Reader{c, at, c.used}
	rules_read(&r, number, 0)
}

// Rules up to the end, or in a block up to its }
@(private)
rules_read :: proc "contextless" (r: ^Reader, number: u32, depth: int) {
	c := r.c
	for {
		from := r.at
		t := next(r)
		#partial switch t.kind {
		case .End: return
		case .Space, .Semicolon: continue
		case .Close:
			if depth > 0 && t.char == '}' {
				return
			}
			continue
		case .At:
			at_rule_read(r, text_of(c, t.text), number, depth)
			continue
		}
		// https://www.w3.org/TR/css-syntax-3/#consume-qualified-rule
		to := int(t.at)
		r.at = from
		for {
			t = next(r)
			if t.kind == .End {
				return
			}
			to = int(t.at)
			if t.kind == .Open && t.char == '{' {
				break
			}
			if t.kind == .Open || t.kind == .Function {
				block_skip(r)
			}
		}
		first := c.selector_count
		part_count := c.part_count
		ok := selectors_read(c, from, to)
		decl_first := c.decl_count
		declarations_read(r)
		if !ok {
			c.selector_count, c.part_count = first, part_count
			c.decl_count = decl_first
			continue
		}
		for i in first ..< c.selector_count {
			s := &c.selectors[i]
			s.decl_first, s.decl_count = u32(decl_first), u32(c.decl_count - decl_first)
			if s.top {
				bucket_add(c, u32(i))
			}
		}
	}
}

@(private)
at_rule_read :: proc "contextless" (r: ^Reader, name: string, number: u32, depth: int) {
	c := r.c
	from := r.at
	url: Span
	fits := true
	first := true
	for {
		t := next(r)
		if t.kind == .Space {
			continue
		}
		if first && (t.kind == .Url || t.kind == .String) {
			url = t.text
			from = r.at
		}
		first = false
		#partial switch t.kind {
		case .End, .Semicolon:
			// https://www.w3.org/TR/css-cascade-4/#at-import
			if html.same(name, "import") && url.count > 0 && media_fits(c, from, int(t.at)) && c.import_count < IMPORTS_MOST {
				c.imports[c.import_count] = {url, number}
				c.import_count += 1
			}
			return
		case .Open:
			if t.char != '{' {
				block_skip(r)
				continue
			}
			if !html.same(name, "media") || depth == DEPTH_MOST {
				fits = false
			} else {
				fits = media_fits(c, from, int(t.at))
			}
			if fits {
				rules_read(r, number, depth + 1)
			} else {
				block_skip(r)
			}
			return
		case .Function: block_skip(r)
		case .Close:
			if t.char == '}' && depth > 0 {
				r.at = int(t.at)
				return
			}
		}
	}
}

// Whether a list of media queries fits this window. https://www.w3.org/TR/mediaqueries-4/#mq-list
media_fits :: proc "contextless" (c: ^Sheets, from, to: int) -> bool {
	r := Reader{c, from, to}
	any, all, empty, inverted, broken := false, true, true, false, false
	either := false // or, where the last one was enough
	for {
		t := next_solid(&r)
		#partial switch t.kind {
		case .End, .Comma:
			if !empty {
				any |= !broken && (all != inverted)
			}
			if t.kind == .End {
				return any || (empty && !any && to_is_blank(c, from, to))
			}
			all, empty, inverted, broken, either = true, true, false, false, false
		case .Ident:
			word := text_of(c, t.text)
			switch {
			case html.same(word, "not"): inverted = true
			case html.same(word, "only"), html.same(word, "and"):
			case html.same(word, "or"): either = true
			case html.same(word, "all"), html.same(word, "screen"): empty = false
			case:
				all = false
				empty = false
			}
		case .Open:
			ok, known := feature_fits(&r)
			broken |= !known
			all = all || ok if either else all && ok
			empty = false
		case:
			broken, empty = true, false
			if t.kind == .Function {
				block_skip(&r)
			}
		}
	}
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

// For a media query in an attribute
media_is :: proc "contextless" (c: ^Sheets, text: string) -> bool {
	used := c.used
	s := keep(c, text)
	defer c.used = used
	return text == "" || media_fits(c, int(s.at), int(s.at + s.count))
}

// What is in one pair of ( ), as in (max-width: 640px) or (400px <= width).
// https://www.w3.org/TR/mediaqueries-4/#mq-features
@(private)
feature_fits :: proc "contextless" (r: ^Reader) -> (fits, known: bool) {
	c := r.c
	tokens: [16]Token
	count := 0
	from := r.at
	for {
		t := next_solid(r)
		if t.kind == .Close && t.char == ')' {
			break
		}
		if t.kind == .End {
			return
		}
		if t.kind == .Open && count == 0 { // conditions in one another
			r.at = from
			end := Reader{c, from, r.end}
			block_skip(&end)
			inner := media_fits(c, from, max(end.at - 1, from))
			r.at = end.at
			return inner, true
		}
		if count < len(tokens) {
			tokens[count] = t
			count += 1
		}
		if t.kind == .Function {
			if !math_is(text_of(c, t.text)) || count == len(tokens) {
				block_skip(r)
				return
			}
			context_ := Sizes{font = 16 * c.zoom, root = 16 * c.zoom, line = 18 * c.zoom}
			value, percent, good := math_read(r, &context_, text_of(c, t.text))
			if !good || percent != 0 {
				return
			}
			tokens[count - 1] = {kind = .Dimension, number = value, text = {}}
		}
	}
	if count == 0 {
		return
	}
	at := -1 // of the name
	for t, i in tokens[:count] {
		if t.kind == .Ident && at < 0 {
			at = i
		}
	}
	if at < 0 {
		return
	}
	name := text_of(c, tokens[at].text)
	low, high := false, false
	if len(name) > 4 && (html.same(name[:4], "min-") || html.same(name[:4], "max-")) {
		low, high = html.lower(name[1]) == 'i', html.lower(name[1]) == 'a'
		name = name[4:]
	}
	have := f32(0)
	switch {
	case html.same(name, "width"), html.same(name, "device-width"): have = c.width
	case html.same(name, "height"), html.same(name, "device-height"): have = c.height
	case html.same(name, "resolution"), html.same(name, "device-pixel-ratio"): have = 1
	case html.same(name, "color"): have = 8
	case:
		word := text_of(c, tokens[count - 1].text) if count > at + 1 && tokens[count - 1].kind == .Ident else ""
		switch {
		case html.same(name, "orientation"): return html.same(word, "landscape" if c.width >= c.height else "portrait"), true
		case html.same(name, "prefers-color-scheme"): return html.same(word, "light"), true
		case html.same(name, "prefers-reduced-motion"): return word == "" || html.same(word, "reduce"), true
		case html.same(name, "hover"), html.same(name, "any-hover"): return word == "" || html.same(word, "hover"), true
		case html.same(name, "pointer"), html.same(name, "any-pointer"): return word == "" || html.same(word, "fine"), true
		case html.same(name, "scripting"): return html.same(word, "none"), true
		}
		return false, false
	}
	if count == 1 {
		return have != 0, true
	}
	if at == 0 && tokens[1].kind == .Colon && count == 3 {
		value := media_length(c, &tokens[2]) or_return
		return have >= value if low else have <= value if high else have == value, true
	}
	// https://www.w3.org/TR/mediaqueries-4/#mq-range-context
	fits, known = true, true
	for i := 0; i < count; i += 1 {
		if tokens[i].kind == .Ident || tokens[i].kind == .Delim {
			continue
		}
		value := media_length(c, &tokens[i]) or_return
		sign, equal := u8(0), false
		if i < at { // the sign is behind it
			sign = tokens[i + 1].char if i + 1 < count else 0
			equal = i + 2 < count && tokens[i + 2].char == '='
			sign = '>' if sign == '<' else '<' if sign == '>' else sign
		} else {
			equal = tokens[i - 1].char == '='
			sign = tokens[i - 2].char if equal && i >= 2 && tokens[i - 2].kind == .Delim else tokens[i - 1].char
		}
		switch sign {
		case '<': fits &= have < value || (equal && have == value)
		case '>': fits &= have > value || (equal && have == value)
		case '=': fits &= have == value
		case: return false, false
		}
	}
	return
}

@(private)
media_length :: proc "contextless" (c: ^Sheets, t: ^Token) -> (value: f32, ok: bool) {
	if t.kind == .Number {
		return t.number, true
	}
	if t.kind != .Dimension {
		return
	}
	if t.text.count == 0 {
		return t.number, true
	}
	unit := unit_find(text_of(c, t.text)) or_return
	sizes := Sizes{font = 16 * c.zoom, root = 16 * c.zoom, line = 18 * c.zoom}
	return in_pixels(c, t.number, unit, &sizes), true
}

// -- Declarations --

@(private)
Value_Kind :: enum u8 {
	Raw, // text with a variable or a calculation in it, to be read once the element is known
	Custom, // a custom property: `span` is its name and `more` its text
	Inherit,
	Initial,
	Unset,
	Word,
	Length,
	Percent,
	Number,
	Color,
	Current, // the color of the text
	Text, // a URL, or what `content` has
	Nothing,
}

Decl :: struct {
	property:  Property, // or a Short, if it is Raw
	kind:      Value_Kind,
	unit:      Unit,
	word:      Word,
	short:     Short,
	important: bool,
	number:    f32,
	color:     u32,
	span:      Span,
	more:      Span,
}

// https://www.w3.org/TR/css-syntax-3/#consume-declaration, up to the } of a rule or the end
@(private)
declarations_read :: proc "contextless" (r: ^Reader) {
	c := r.c
	for {
		t := next_solid(r)
		#partial switch t.kind {
		case .End: return
		case .Semicolon: continue
		case .Close:
			if t.char == '}' {
				return
			}
			continue
		case .Open, .Function:
			block_skip(r)
			continue
		}
		name := t.text
		is_name := t.kind == .Ident
		is_custom := is_name && name.count > 2 && c.bytes[name.at] == '-' && c.bytes[name.at + 1] == '-'
		colon := Token{}
		if is_name {
			colon = next_solid(r)
		}
		from := r.at
		if colon.kind != .Colon {
			is_name = false
			r.at = int(colon.at) if t.kind == .Ident else r.at
		}
		// The value goes to the next ; or }
		to := from
		raw, important, bang, nested := false, false, false, false
		loop: for {
			t = next(r)
			#partial switch t.kind {
			case .End, .Semicolon: break loop
			case .Close:
				if t.char == '}' {
					r.at = int(t.at)
					break loop
				}
			case .Open:
				nested |= t.char == '{'
				block_skip(r)
			case .Function:
				raw |= is_late(text_of(c, t.text))
				depth := 1
				for depth > 0 {
					inner := next(r)
					#partial switch inner.kind {
					case .Function:
						raw |= is_late(text_of(c, inner.text))
						depth += 1
					case .Open: depth += 1
					case .Close: depth -= 1
					case .End: depth = 0
					}
				}
			case .Space: continue
			case .Delim:
				if t.char == '!' {
					bang = true
					continue
				}
			case .Ident:
				if bang && html.same(text_of(c, t.text), "important") {
					important = true
					continue
				}
			}
			bang = false
			to = r.at
		}
		if !is_name || (nested && !is_custom) {
			continue
		}
		for from < to && html.is_space(c.bytes[from]) {
			from += 1
		}
		first := c.decl_count
		if is_custom {
			decl_add(c, {kind = .Custom, span = name, more = span(from, to)})
		} else {
			property, short, known := property_find(text_of(c, name))
			if !known || from >= to {
				continue
			}
			if raw {
				decl_add(c, {kind = .Raw, property = property, short = short, span = span(from, to)})
			} else if !value_read(c, property, short, from, to, nil) {
				c.decl_count = first
			}
		}
		for &d in c.decls[first:c.decl_count] {
			d.important = important
		}
	}
}

@(private)
decl_add :: proc "contextless" (c: ^Sheets, d: Decl) {
	if c.decl_count == len(c.decls) {
		c.cut = true
		return
	}
	c.decls[c.decl_count] = d
	c.decl_count += 1
}

// Whether a function needs to know the element, or is easier to read then
@(private)
is_late :: proc "contextless" (name: string) -> bool {
	return html.same(name, "var") || html.same(name, "env") || math_is(name)
}
