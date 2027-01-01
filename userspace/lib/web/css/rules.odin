package css

import "lib:encoding/charset"
import "lib:web/html"

// From a style sheet to rules. https://www.w3.org/TR/css-syntax-3/#parse-stylesheet

DEPTH_MOST :: 8 // our choice: of rules and @media in one another

@(private)
sheet_read :: proc "contextless" (c: ^Sheets, text: string, number: u32, said := charset.Encoding.Utf8) {
	at := c.used
	if kind, skip := encoding_of(c, text, said); kind == .Utf8 {
		skip := skip
		c.sifts = len(c.names) > 0 && c.origin == .Author
		if c.sifts {
			skip += rules_sift(c, text[skip:], number, 0)
			at = c.used
		}
		keep(c, text[skip:])
	} else {
		count, cut := charset.decode(c.bytes[at:], transmute([]u8)text[skip:], kind)
		c.used += count
		c.cut |= cut
	}
	r := Reader{c, at, c.used}
	rules_read(&r, number, 0)
	c.sifts = false
}

// How a sheet is encoded, and how many bytes in front only say that. https://www.w3.org/TR/css-syntax-3/#input-byte-stream
@(private)
encoding_of :: proc "contextless" (c: ^Sheets, text: string, server: charset.Encoding) -> (encoding: charset.Encoding, skip: int) {
	if encoding, skip = charset.bom_read(transmute([]u8)text); skip > 0 {
		return
	}
	if server != .Unknown {
		return server, 0
	}
	RULE :: "@charset \""
	if len(text) > len(RULE) && text[:len(RULE)] == RULE {
		for i in len(RULE) ..< min(len(text), 1024) {
			if text[i] == '"' {
				encoding = charset.encoding_find(text[len(RULE):i])
				break
			}
		}
		#partial switch encoding {
		case .Unknown:
		case .Utf16_Le, .Utf16_Be: return .Utf8, 0 // it could be read as it is
		case: return
		}
	}
	return c.d.charset if c.d.charset != .Unknown else .Utf8, 0
}

// Rules up to the end, or in a block up to its }
@(private)
rules_read :: proc "contextless" (r: ^Reader, number: u32, depth: int) {
	for {
		from := r.at
		t := next(r)
		#partial switch t.kind {
		case .End: return
		case .Space, .Semicolon:
		case .Close:
			if depth > 0 && t.char == '}' {
				return
			}
		case .At: at_rule_read(r, text_of(r.c, t.text), number, depth, nil)
		case:
			r.at = from
			rule_read(r, number, depth, nil)
		}
	}
}

// A rule while it is being read. Rules in it become rules of their own, so what it says itself can come in several parts.
@(private)
Rule :: struct {
	first, last: int, // its selectors, and those in them
	number:      u32, // of the sheet
	depth:       int,
	decl_from:   int, // of the part that is being read
	later:       bool, // something stood in it already
	nest:        Nest, // made for the first rule in it
	most:        u32, // the specificity of all of its selectors, also those that were left out
}

// https://www.w3.org/TR/css-syntax-3/#consume-qualified-rule. In a block a ; or } in front of its { ends it. In another rule:
// https://www.w3.org/TR/css-nesting-1/#syntax. `is_alone`: there is nothing else in the reader, and all that is in the rule
// is about what its own selectors fit.
@(private)
rule_read :: proc "contextless" (r: ^Reader, number: u32, depth: int, around: ^Rule, is_alone := false) {
	c := r.c
	from := r.at
	to := from
	loop: for {
		t := next(r)
		to = int(t.at)
		#partial switch t.kind {
		case .End: return
		case .Semicolon:
			if around != nil || depth > 0 { // it was a declaration that is not valid
				return
			}
		case .Close:
			if (around != nil || depth > 0) && t.char == '}' {
				r.at = to
				return
			}
		case .Open:
			if t.char == '{' {
				break loop
			}
			block_skip(r)
		case .Function: block_skip(r)
		}
	}
	kept := c.nest
	if around != nil {
		c.nest = nest_of(c, around)
	} else {
		c.nest = {}
	}
	rule := Rule{first = c.selector_count, number = number, depth = depth}
	part_count := c.part_count
	ok := depth <= DEPTH_MOST && selectors_read(c, from, to, &rule.most)
	if ok && c.selector_count == rule.first { // no element can have it
		s := Skim{text = string(c.bytes[:r.end]), start = r.at, at = r.at}
		if is_whole := is_alone || skim_to(&s, .Block) && !s.nests; is_whole && !contains_said(s.text[r.at:len(s.text) if is_alone else s.at]) {
			c.nest = kept
			r.at = r.end if is_alone else s.at + 1
			return
		}
		c.sifts = false
		selectors_read(c, from, to, &rule.most)
		c.sifts = true
	}
	c.nest = kept
	if !ok {
		c.selector_count, c.part_count = rule.first, part_count
		block_skip(r)
		return
	}
	rule.last, rule.decl_from = c.selector_count, c.decl_count
	declarations_read(r, &rule)
	part_close(c, &rule)
}

// Gives the declarations so far to the selectors of a rule. Those behind another rule in it count from there.
// https://www.w3.org/TR/css-nesting-1/#nested-declarations
@(private)
part_close :: proc "contextless" (c: ^Sheets, rule: ^Rule) {
	count := c.decl_count - rule.decl_from
	for i in rule.first ..< rule.last {
		if count == 0 {
			break
		}
		if !c.selectors[i].top {
			continue
		}
		at := i
		if rule.later {
			at = selector_copy(c, i)
			if at == 0 {
				break
			}
			c.selectors[at].layer, c.selectors[at].query = c.layer, c.query
		}
		s := &c.selectors[at]
		s.decl_first, s.decl_count = u32(rule.decl_from), u32(count)
		bucket_add(c, u32(at))
	}
	rule.later = true
	rule.decl_from = c.decl_count
}

@(private)
selector_copy :: proc "contextless" (c: ^Sheets, from: int) -> int {
	if c.selector_count == len(c.selectors) {
		c.cut = true
		return 0
	}
	c.selectors[c.selector_count] = c.selectors[from]
	c.selector_count += 1
	return c.selector_count - 1
}

// https://www.w3.org/TR/css-nesting-1/#nest-selector: as :is() with the selectors of the rule, without those of
// ::before and its like
@(private)
nest_of :: proc "contextless" (c: ^Sheets, rule: ^Rule) -> Nest {
	if rule.nest.inside {
		return rule.nest
	}
	rule.nest.inside, rule.nest.specificity = true, rule.most
	for i in rule.first ..< rule.last {
		if !c.selectors[i].top || c.selectors[i].pseudo != .None {
			continue
		}
		at := selector_copy(c, i)
		if at == 0 {
			break
		}
		c.selectors[at].top = false
		c.selectors[at].next = rule.nest.list
		rule.nest.list = u32(at)
	}
	return rule.nest
}

// Behind the name. `around` is the rule that it stands in, if there is one.
// https://www.w3.org/TR/css-nesting-1/#conditionals
@(private)
at_rule_read :: proc "contextless" (r: ^Reader, name: string, number: u32, depth: int, around: ^Rule) {
	c := r.c
	from := r.at
	for {
		t := next(r)
		to := int(t.at)
		#partial switch t.kind {
		case .End, .Semicolon:
			if html.same(name, "import") && around == nil {
				import_read(c, from, to, number)
			} else if html.same(name, "layer") {
				layers_name(c, from, to)
			}
			return
		case .Function: block_skip(r)
		case .Close:
			if t.char == '}' && (depth > 0 || around != nil) {
				r.at = to
				return
			}
		case .Open:
			if t.char != '{' {
				block_skip(r)
				continue
			}
			if html.same(name, "property") {
				at := r.at
				block_skip(r)
				if around == nil {
					property_register(c, from, to, at, max(r.at - 1, at))
				}
				return
			}
			if html.same(name, "font-face") {
				at := r.at
				block_skip(r)
				if around == nil {
					font_face_read(c, at, max(r.at - 1, at))
				}
				return
			}
			// https://compat.spec.whatwg.org/#css-at-rules
			if html.same(name, "keyframes") || html.same(name, "-webkit-keyframes") {
				at := r.at
				block_skip(r)
				if around == nil {
					keyframes_read(c, from, to, at, max(r.at - 1, at))
				}
				return
			}
			kept, kept_query := c.layer, c.query
			enters := false
			switch {
			case depth >= DEPTH_MOST:
			case html.same(name, "media"):    enters = media_asked(c, from, to)
			case html.same(name, "supports"): enters = supports_fits(c, from, to, 0)
			case html.same(name, "container"):
				c.query = query_add(c, from, to)
				enters = c.query != 0
			case html.same(name, "layer"):
				c.layer = layer_of(c, from, to)
				enters = true
			}
			if !enters {
				at := r.at
				block_skip(r)
				if html.same(name, "starting-style") {
					starting_read(c, at, max(r.at - 1, at))
				}
			} else if around != nil {
				around.depth += 1
				declarations_read(r, around)
				part_close(c, around)
				around.depth -= 1
			} else {
				rules_read(r, number, depth + 1)
			}
			c.layer, c.query = kept, kept_query
			return
		}
	}
}

// https://www.w3.org/TR/css-cascade-5/#at-import
@(private)
import_read :: proc "contextless" (c: ^Sheets, from, to: int, number: u32) {
	r := Reader{c, from, to}
	t := next_solid(&r)
	if t.kind != .Url && t.kind != .String || t.text.count == 0 || c.import_count == IMPORTS_MOST {
		return
	}
	one := Import{url = t.text, sheet = number}
	at := r.at
	t = next_solid(&r)
	if (t.kind == .Ident || t.kind == .Function) && html.same(text_of(c, t.text), "layer") {
		one.layered = true
		if t.kind == .Function {
			inside := r.at
			block_skip(&r)
			one.layer = span(inside, max(r.at - 1, inside))
		}
		at = r.at
		t = next_solid(&r)
	}
	if t.kind == .Function && html.same(text_of(c, t.text), "supports") {
		inside := r.at
		block_skip(&r)
		if !supports_inside(c, inside, max(r.at - 1, inside), 0) {
			return
		}
		at = r.at
	}
	if media_asked(c, at, to) {
		if one.layered { // it has its place from here on
			layer_of(c, int(one.layer.at), int(one.layer.at + one.layer.count))
		}
		c.imports[c.import_count] = one
		c.import_count += 1
	}
}

/*
@property: the name of a variable, and then what it is if no element says so. The last rule for a name counts.
https://www.w3.org/TR/css-properties-values-api-1/#at-property-rule

Values are not held against the `syntax`: a wrong one makes the property wrong that it ends up in.
*/
@(private)
property_register :: proc "contextless" (c: ^Sheets, name_from, name_to, from, to: int) {
	r := Reader{c, name_from, name_to}
	name := next_solid(&r)
	if name.kind != .Ident || name.text.count < 3 || text_of(c, name.text)[:2] != "--" || next_solid(&r).kind != .End {
		return
	}
	one := Registered{name = name.text}
	has_syntax, is_any, has_inherits := false, false, false
	r = {c, from, to}
	for {
		d := descriptor_next(&r) or_break
		switch {
		case html.same(d.name, "syntax"):
			if d.first.kind == .String && d.count == 1 {
				has_syntax, is_any = true, text_of(c, d.first.text) == "*"
			}
		case html.same(d.name, "inherits"):
			word := text_of(c, d.first.text) if d.first.kind == .Ident && d.count == 1 else ""
			if html.same(word, "true") || html.same(word, "false") {
				one.inherits, has_inherits = html.same(word, "true"), true
			}
		case html.same(d.name, "initial-value"): one.initial, one.has_initial = d.value, true
		}
	}
	if !has_syntax || !has_inherits || !is_any && one.initial.count == 0 {
		return
	}
	if old := registered_find(c, text_of(c, one.name)); old != nil {
		old^ = one
	} else if c.registered_count < len(c.registered) {
		c.registered[c.registered_count] = one
		c.registered_count += 1
	} else {
		c.cut = true
	}
}

// One line of a rule that is no style, such as @property or @font-face
@(private)
Descriptor :: struct {
	name:  string, // "" if it is none
	value: Span,
	first: Token, // of it
	count: int, // of its parts
}

@(private)
descriptor_next :: proc "contextless" (r: ^Reader) -> (d: Descriptor, ok: bool) {
	c := r.c
	for {
		t := next_solid(r)
		if t.kind == .End {
			return
		}
		colon := next_solid(r) if t.kind == .Ident else t
		if colon.kind == .Semicolon {
			continue
		}
		if t.kind == .Ident && colon.kind == .Colon {
			d.name = text_of(c, t.text)
		}
		for r.at < r.end && html.is_space(c.bytes[r.at]) {
			r.at += 1
		}
		at := r.at
		d.value = span(at, at)
		for {
			v := next(r)
			#partial switch v.kind {
			case .End, .Semicolon: return d, true
			case .Space: continue
			case .Open, .Function: block_skip(r)
			}
			d.first = v if d.count == 0 else d.first
			d.count += 1
			d.value = span(at, r.at)
		}
	}
}

@(private)
registered_find :: proc "contextless" (c: ^Sheets, name: string) -> ^Registered {
	for &one in c.registered[:c.registered_count] {
		if text_of(c, one.name) == name {
			return &one
		}
	}
	return nil
}

// -- Layers: https://www.w3.org/TR/css-cascade-5/#layering --

// @layer a, b.c; only says in which order they are.
@(private)
layers_name :: proc "contextless" (c: ^Sheets, from, to: int) {
	r := Reader{c, from, to}
	begin_ := from
	for {
		t := next(&r)
		if t.kind == .Comma || t.kind == .End {
			if !to_is_blank(c, begin_, int(t.at)) {
				layer_of(c, begin_, int(t.at))
			}
			begin_ = r.at
		}
		if t.kind == .End {
			return
		}
	}
}

// The layer of a name such as a.b in the one that is open, which is made if there is none yet. Each one without a
// name is another. https://www.w3.org/TR/css-cascade-5/#layer-names
@(private)
layer_of :: proc "contextless" (c: ^Sheets, from, to: int) -> u16 {
	r := Reader{c, from, to}
	at := c.layer
	named := false
	for {
		t := next_solid(&r)
		if t.kind == .Ident {
			at = layer_find(c, at, t.text)
			named = true
		} else if t.kind == .End {
			return at if named else layer_find(c, at, {})
		}
	}
}

@(private)
layer_find :: proc "contextless" (c: ^Sheets, parent: u16, name: Span) -> u16 {
	if name.count > 0 {
		for i in 1 ..< c.layer_count {
			if l := c.layers[i]; l.parent == parent && text_of(c, l.name) == text_of(c, name) {
				return u16(i)
			}
		}
	}
	if c.layer_count == LAYERS_MOST {
		c.cut = true
		return parent
	}
	c.layers[c.layer_count] = {name = name, parent = parent}
	c.layer_count += 1
	return u16(c.layer_count - 1)
}

// In the order in which they first came, with what is in a layer before the rest of it, and what is in none last.
// https://www.w3.org/TR/css-cascade-5/#layer-ordering
@(private)
layers_rank :: proc "contextless" (c: ^Sheets) {
	size, free: [LAYERS_MOST]u16
	for i := c.layer_count - 1; i >= 0; i -= 1 { // a layer has a higher number than the one around it
		size[i] += 1
		if i > 0 {
			size[c.layers[i].parent] += size[i]
		}
	}
	c.layers[0].rank = size[0] - 1
	for i in 1 ..< c.layer_count {
		l := &c.layers[i]
		free[i] = free[l.parent]
		free[l.parent] += size[i]
		l.rank = free[i] + size[i] - 1
	}
}

// -- @supports: https://www.w3.org/TR/css-conditional-3/#at-supports --

// https://www.w3.org/TR/css-conditional-3/#typedef-supports-condition. What is not known does not fit.
@(private)
supports_fits :: proc "contextless" (c: ^Sheets, from, to, depth: int) -> (all: bool) {
	r := Reader{c, from, to}
	inverted, either := false, false
	for count := 0; depth <= DEPTH_MOST; {
		t := next_solid(&r)
		one := false
		#partial switch t.kind {
		case .End: return
		case .Ident:
			word := text_of(c, t.text)
			switch {
			case html.same(word, "not"): inverted = true
			case html.same(word, "and"): either = false
			case html.same(word, "or"):  either = true
			case: return false
			}
			continue
		case .Function:
			inside := r.at
			block_skip(&r)
			one = html.same(text_of(c, t.text), "selector") && selector_known(c, inside, max(r.at - 1, inside))
		case .Open:
			inside := r.at
			block_skip(&r)
			one = supports_inside(c, inside, max(r.at - 1, inside), depth + 1)
		case: return false
		}
		one = one != inverted
		inverted = false
		all = one if count == 0 else all || one if either else all && one
		count += 1
	}
	return false
}

// https://www.w3.org/TR/css-conditional-4/#support-definition-ext
@(private)
selector_known :: proc "contextless" (c: ^Sheets, from, to: int) -> bool {
	r := Reader{c, from, to}
	selector_count, part_count, used, cut := c.selector_count, c.part_count, c.used, c.cut
	number, end, ok := selector_read(&r, 1)
	ok &&= end.kind == .End && c.selectors[number].pseudo != .Other
	c.selector_count, c.part_count, c.used, c.cut = selector_count, part_count, used, cut
	return ok
}

// What is in one pair of ( ): another condition, or a declaration, which fits if its property and value are known here.
// https://www.w3.org/TR/css-conditional-3/#support-definition
@(private)
supports_inside :: proc "contextless" (c: ^Sheets, from, to, depth: int) -> (ok: bool) {
	r := Reader{c, from, to}
	name := next_solid(&r)
	if name.kind != .Ident || next_solid(&r).kind != .Colon {
		return supports_fits(c, from, to, depth)
	}
	if n := text_of(c, name.text); len(n) > 2 && n[:2] == "--" {
		return true
	}
	property, short := property_find(text_of(c, name.text)) or_return
	first, last := r.at, r.at
	for {
		t := next(&r)
		if t.kind == .End || (t.kind == .Delim && t.char == '!') {
			break
		}
		if t.kind == .Function && is_replaced(text_of(c, t.text)) {
			return true
		}
		if t.kind != .Space {
			last = r.at
		}
	}
	for first < last && html.is_space(c.bytes[first]) {
		first += 1
	}
	if first == last || (short == .None && property == of_other(.Mask)) {
		return
	}
	sizes := Sizes{font = 16 * c.zoom, root = 16 * c.zoom, line = 18 * c.zoom}
	decl_count, used := c.decl_count, c.used
	c.passed_over = false
	ok = value_read(c, property, short, first, last, &sizes) && !c.passed_over
	c.decl_count, c.used = decl_count, used
	return
}

// The same for a sheet that is being read, which leaves out what does not fit. So it takes note of the answer, for `resize`.
@(private)
media_asked :: proc "contextless" (c: ^Sheets, from, to: int) -> bool {
	for one in c.asked[:min(c.asked_count, len(c.asked))] {
		if int(one.media.count) == to - from && text_of(c, one.media) == string(c.bytes[from:to]) {
			return one.fits
		}
	}
	fits := media_fits(c, from, to)
	if c.asked_count < len(c.asked) {
		c.asked[c.asked_count] = {span(from, to), fits}
	}
	c.asked_count += 1 // even if it was not noted
	return fits
}

// Whether a list of media queries fits this window. https://www.w3.org/TR/mediaqueries-4/#mq-list
media_fits :: proc "contextless" (c: ^Sheets, from, to: int, depth := 0) -> bool {
	if depth > DEPTH_MOST {
		return false
	}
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
			ok, known := feature_fits(&r, depth)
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

// What a condition is about, if that is not the window
@(private)
Around :: struct {
	w, h:         f32,
	sizes:        Sizes,
	is_container: bool,
}

// What is in one pair of ( ), as in (max-width: 640px) or (400px <= width).
// https://www.w3.org/TR/mediaqueries-4/#mq-features
@(private)
feature_fits :: proc "contextless" (r: ^Reader, depth: int, given: ^Around = nil) -> (fits, known: bool) {
	c := r.c
	around := given^ if given != nil else Around{c.width, c.height, {font = 16 * c.zoom, root = 16 * c.zoom, line = 18 * c.zoom}, false}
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
			inner := media_fits(c, from, max(end.at - 1, from), depth + 1)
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
			sum := function_read(r, &around.sizes, text_of(c, t.text), 0)
			if !sum.ok || sum.type > .Number || sum.percent != 0 {
				return
			}
			tokens[count - 1] = {kind = .Dimension, number = sum.px, text = {}}
		}
	}
	if count == 0 {
		return
	}
	for i := 0; i + 2 < count; i += 1 { // https://www.w3.org/TR/mediaqueries-4/#aspect-ratio
		if tokens[i].kind == .Number && tokens[i + 1].kind == .Delim && tokens[i + 1].char == '/' && tokens[i + 2].kind == .Number {
			tokens[i].number /= tokens[i + 2].number if tokens[i + 2].number > 0 else 1e-9
			copy(tokens[i + 1:count - 2], tokens[i + 3:count])
			count -= 2
		}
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
	case html.same(name, "width"): have = around.w
	case html.same(name, "height"): have = around.h
	case html.same(name, "aspect-ratio"): have = around.w / around.h if around.h > 0 else 1e9
	case html.same(name, "orientation"):
		word := text_of(c, tokens[count - 1].text) if count > at + 1 && tokens[count - 1].kind == .Ident else ""
		return html.same(word, "landscape" if around.w > around.h else "portrait"), true
	// https://www.w3.org/TR/css-contain-3/#size-container
	case around.is_container:
		switch {
		case html.same(name, "inline-size"): have = around.w
		case html.same(name, "block-size"):  have = around.h
		case: return false, false
		}
	case html.same(name, "device-width"): have = c.width
	case html.same(name, "device-height"): have = c.height
	case html.same(name, "resolution"), html.same(name, "device-pixel-ratio"): have = 1
	case html.same(name, "color"): have = 8
	case:
		word := text_of(c, tokens[count - 1].text) if count > at + 1 && tokens[count - 1].kind == .Ident else ""
		switch {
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
		value := media_length(c, &tokens[2], &around.sizes) or_return
		return have >= value if low else have <= value if high else have == value, true
	}
	// https://www.w3.org/TR/mediaqueries-4/#mq-range-context
	fits, known = true, true
	for i := 0; i < count; i += 1 {
		if tokens[i].kind == .Ident || tokens[i].kind == .Delim {
			continue
		}
		value := media_length(c, &tokens[i], &around.sizes) or_return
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
media_length :: proc "contextless" (c: ^Sheets, t: ^Token, sizes: ^Sizes) -> (value: f32, ok: bool) {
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
	return in_pixels(c, t.number, unit, sizes), true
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
	Calc_Size, // one whose text is `span`. See calc_size.odin
	Anchored, // a function with anchor() or anchor-size() in it, whose text is `span`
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
	computed:  bool, // from a calculation, so that it is cut to what the property can have
	flows:     bool, // the property goes by which way the element runs, see sides.odin
	number:    f32,
	color:     u32, // or the name_hash of a custom property
	span:      Span,
	more:      Span,
}

// https://www.w3.org/TR/css-syntax-3/#consume-declaration, up to the } of a rule or the end. What is no declaration can
// be a rule in `rule`; the attribute of an element has none.
@(private)
declarations_read :: proc "contextless" (r: ^Reader, rule: ^Rule = nil) {
	c := r.c
	for {
		t := next_solid(r)
		start := int(t.at)
		if rule != nil && t.kind == .At {
			part_close(c, rule)
			at_rule_read(r, text_of(c, t.text), rule.number, rule.depth, rule)
			rule.decl_from = c.decl_count
			continue
		}
		#partial switch t.kind {
		case .End: return
		case .Semicolon: continue
		case .Close:
			if t.char == '}' {
				return
			}
			continue
		case .Open, .Function:
			if rule == nil || t.char != '[' {
				block_skip(r)
				continue
			}
		}
		name := t.text
		is_name := t.kind == .Ident
		is_custom := is_name && name.count > 2 && c.bytes[name.at] == '-' && c.bytes[name.at + 1] == '-'
		colon := Token{}
		if is_name {
			colon = next_solid(r)
		}
		if rule != nil && colon.kind != .Colon {
			r.at = start
			nested_read(r, rule)
			continue
		}
		from := r.at
		if colon.kind != .Colon {
			is_name = false
			r.at = int(colon.at) if t.kind == .Ident else r.at
		}
		// The value goes to the next ; or }
		to := from
		raw, computed, important, bang, nested, has_attrs := false, false, false, false, false, false
		side: Span // the word in front, if it is one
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
				raw |= is_replaced(text_of(c, t.text))
				has_attrs |= attr_is(text_of(c, t.text))
				computed |= math_is(text_of(c, t.text))
				is_picture := picture_is(text_of(c, t.text)) // which is read with its element anyway
				depth := 1
				for depth > 0 {
					inner := next(r)
					#partial switch inner.kind {
					case .Function:
						raw |= is_replaced(text_of(c, inner.text))
						has_attrs |= attr_is(text_of(c, inner.text))
						computed |= math_is(text_of(c, inner.text))
						depth += 1
					case .Ident: computed |= !is_picture && html.same(text_of(c, inner.text), "currentcolor")
					case .Open: depth += 1
					case .Close: depth -= 1
					case .End: depth = 0
					}
				}
			case .Space: continue
			case .Number, .Percent, .Dimension:
				if side.count == 5 || side.count == 6 { // from an end that is somewhere else for each element: see position_take
					computed |= html.same(text_of(c, side), "right") || html.same(text_of(c, side), "bottom")
				}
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
			side = t.text if t.kind == .Ident else {}
			to = r.at
		}
		if rule != nil && nested && !is_custom { // a:hover { }
			r.at = start
			nested_read(r, rule)
			continue
		}
		if !is_name || (nested && !is_custom) {
			continue
		}
		for from < to && html.is_space(c.bytes[from]) {
			from += 1
		}
		first := c.decl_count
		flows := !is_custom && is_flow_name(text_of(c, name))
		if is_custom {
			decl_add(c, {kind = .Custom, span = name, more = span(from, to), color = name_hash(text_of(c, name))})
		} else {
			property, short, known := property_find(text_of(c, name))
			if !known || from >= to {
				continue
			}
			raw |= has_attrs && (short != .None || property != of_other(.Content)) && attrs_fit(c, from, to)
			if computed && !raw { // whether it is valid is known now, and what it comes to only with the element
				sizes := Sizes{font = 16 * c.zoom, root = 16 * c.zoom, line = 18 * c.zoom}
				raw = value_read(c, property, short, from, to, &sizes)
				c.decl_count = first
				if !raw {
					continue
				}
			}
			if raw {
				decl_add(c, {kind = .Raw, property = property, short = short, span = span(from, to)})
			} else if !value_read(c, property, short, from, to, nil) {
				c.decl_count = first
			}
		}
		for &d in c.decls[first:c.decl_count] {
			d.important, d.flows = important, flows
		}
	}
}

@(private)
nested_read :: proc "contextless" (r: ^Reader, rule: ^Rule) {
	part_close(r.c, rule)
	rule_read(r, rule.number, rule.depth + 1, rule)
	rule.decl_from = r.c.decl_count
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

// Whether a function stands for a text that is put in its place
@(private)
is_replaced :: proc "contextless" (name: string) -> bool {
	return html.same(name, "var") || html.same(name, "env") || html.same(name, "sibling-index") || html.same(name, "sibling-count")
}
