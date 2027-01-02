package dom

import "lib:web/html"
import "lib:web/js"

// Markup that a script puts next to or into something, and what is taken out of it before it gets there.
// https://html.spec.whatwg.org/multipage/dynamic-markup-insertion.html#html-parsing-methods

@(private = "file")
Place :: enum {
	All, // in place of all that is in it
	Append,
	Prepend,
	Before,
	After,
	Replace,
}

// `setHTML`, `appendHTML` and all that are like them. Those that are not `safe` are the ones with `Unsafe` in their name.
@(private = "file")
markup_put :: proc "contextless" (vm: ^VM, this: Value, args: []Value, place: Place, safe: bool) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, id := this_node(vm, this) or_return
	doc := doc(d)
	s := arg_string(vm, args, 0) or_return
	js.keep(vm, js.string_value(s))
	rules := Rules{safe = safe}
	rules_read(vm, js.arg(args, 1), &rules) or_return
	runs := !safe && js.is_object(js.arg(args, 1)) && js.to_boolean(option_get(vm, args[1], "runScripts") or_return)

	// No script runs from here on until all is in its place.
	up, next, old, host: Id
	if place <= .Prepend {
		host = html.host_of(doc, id)
		up = id if host != 0 else html.inside(doc, id)
		host = host if host != 0 else id
		next = doc.nodes[up].first if place == .Prepend else 0
		if doc.nodes[host].kind != .Element {
			return js.UNDEFINED, js.throw_type(vm, "Illegal invocation")
		}
	} else {
		n := &doc.nodes[id]
		if n.kind != .Element && !has_data(n) {
			return js.UNDEFINED, js.throw_type(vm, "Illegal invocation")
		}
		up = n.parent
		if up == 0 {
			return js.UNDEFINED, true
		}
		next = id if place == .Before else n.next if place == .After else 0
		old = id if place == .Replace else 0
		host = doc.nodes[up].content if doc.nodes[up].kind == .Fragment else up // of a <template> or a shadow tree
		if host == 0 || doc.nodes[host].kind != .Element || html.inside(doc, up) != up {
			return js.UNDEFINED, throw_dom(d, .Hierarchy_Request, "There is no element around this that could have markup")
		}
	}
	around := &doc.nodes[host]
	if place != .All && around.tag == .Html && around.space == .None {
		return js.UNDEFINED, throw_dom(d, .Hierarchy_Request, "An <html> has only a <head> and a <body>")
	}
	if safe && around.tag == .Script && (around.space == .None || around.space == .Svg) {
		return js.UNDEFINED, true
	}
	rules_check(vm, &rules) or_return

	shadows, marks := true, ~html.Mark_Kinds{}
	if rules.filters {
		fate := element_fate(d, &rules, "template", html.SPACES[.None]) or_return
		shadows = fate == .Stays
		marks = marks_kept(d, &rules) or_return if shadows else {}
	}
	fragment := markup_read(d, host, s, shadows, marks = marks) or_return
	own := Held{fragment, d.held}
	d.held = &own
	defer d.held = own.before
	if rules.filters {
		sanitize(d, fragment, &rules) or_return
	}
	if runs {
		for at := fragment; at != 0; at = html.all_following(doc, at, fragment) {
			js.burn(vm, 1) or_return
			if doc.nodes[at].tag == .Script {
				fresh_set(d, at)
			}
		}
	}
	return js.UNDEFINED, fragment_put(d, fragment, up, next, place == .All, old)
}

@(private)
node_set_html :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return markup_put(vm, this, args, .All, true)
}
@(private)
node_set_html_unsafe :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return markup_put(vm, this, args, .All, false)
}
@(private)
node_append_html :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return markup_put(vm, this, args, .Append, true)
}
@(private)
node_append_html_unsafe :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return markup_put(vm, this, args, .Append, false)
}
@(private)
node_prepend_html :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return markup_put(vm, this, args, .Prepend, true)
}
@(private)
node_prepend_html_unsafe :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return markup_put(vm, this, args, .Prepend, false)
}
@(private)
node_before_html :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return markup_put(vm, this, args, .Before, true)
}
@(private)
node_before_html_unsafe :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return markup_put(vm, this, args, .Before, false)
}
@(private)
node_after_html :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return markup_put(vm, this, args, .After, true)
}
@(private)
node_after_html_unsafe :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return markup_put(vm, this, args, .After, false)
}
@(private)
node_replace_with_html :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return markup_put(vm, this, args, .Replace, true)
}
@(private)
node_replace_with_html_unsafe :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return markup_put(vm, this, args, .Replace, false)
}

// -- What a script allows -- https://wicg.github.io/sanitizer-api/#dictdef-sanitizerconfig

@(private = "file")
List_Of :: enum {
	Elements,
	Lost_Elements,
	Replaced,
	Attributes,
	Lost_Attributes,
	Instructions,
	Lost_Instructions,
}

@(private = "file", rodata)
LIST_NAMES := [List_Of]string {
	.Elements = "elements", .Lost_Elements = "removeElements", .Replaced = "replaceWithChildrenElements", .Attributes = "attributes",
	.Lost_Attributes = "removeAttributes", .Instructions = "processingInstructions", .Lost_Instructions = "removeProcessingInstructions",
}

// An entry of a list is so many items of an Array that no script sees: the name and the namespace as keys, and for `elements`
// the lists of the attributes that the element can have and cannot have, or UNDEFINED.
@(private = "file")
ENTRY :: 4

@(private = "file")
Rules :: struct {
	lists:   [List_Of]^js.Array, // nil if it is not there
	filters: bool, // or else all stays
	usual:   bool, // those of USUAL_ELEMENTS and USUAL_ATTRIBUTES, and no lists
	safe:    bool, // nothing stays that could run a script
	comments, data, has_data: bool,
}

// https://wicg.github.io/sanitizer-api/#sanitizerconfig-get-a-sanitizer-instance-from-options
@(private = "file")
rules_read :: proc "contextless" (vm: ^VM, options: Value, r: ^Rules) -> bool {
	from := js.UNDEFINED
	if !js.is_nullish(options) {
		if !js.is_object(options) {
			return js.throw_type(vm, "Argument 2 is not an object")
		}
		from = js.keep(vm, option_get(vm, options, "sanitizer") or_return)
	}
	if from == js.UNDEFINED {
		r.filters, r.usual = r.safe, r.safe
		return true
	}
	r.filters, r.comments, r.data = true, !r.safe, !r.safe
	if from == js.NULL {
		return true
	}
	if !js.is_object(from) {
		buffer: [256]u8
		word, _ := name_take(js.to_string(vm, from) or_return, &buffer, false)
		r.usual, r.comments, r.data = true, false, false
		return word == "default" || js.throw_type(vm, "This is not a value that `sanitizer` can have")
	}
	for name, which in LIST_NAMES {
		r.lists[which] = list_read(vm, from, name, which) or_return
	}
	if v := option_get(vm, from, "comments") or_return; v != js.UNDEFINED {
		r.comments = js.to_boolean(v)
	}
	if v := option_get(vm, from, "dataAttributes") or_return; v != js.UNDEFINED {
		r.data, r.has_data = js.to_boolean(v), true
	}
	return true
}

@(private = "file")
list_read :: proc "contextless" (vm: ^VM, from: Value, name: string, which: List_Of) -> (list: ^js.Array, ok: bool) {
	given := js.keep(vm, option_get(vm, from, name) or_return)
	if given == js.UNDEFINED {
		return nil, true
	}
	if !js.is_object(given) {
		return nil, js.throw_type(vm, "`%s` is not a list", name)
	}
	all := js.list_iterate(vm, given) or_return
	js.keep(vm, js.object_value(all))
	list = js.array_new(vm)
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	is_element := which <= .Replaced
	is_instruction := which >= .Instructions
	temps := vm.temps_count
	for i in 0 ..< int(all.count) {
		js.burn(vm, 1) or_return
		v := all.items[i]
		entry := [ENTRY]Value{v, js.NULL, js.UNDEFINED, js.UNDEFINED}
		if is_element {
			entry[1] = js.keep(vm, js.key_of(vm, html.SPACES[.None]) or_return)
		}
		if js.is_object(v) {
			entry[0] = js.keep(vm, option_get(vm, v, "target" if is_instruction else "name") or_return)
			if entry[0] == js.UNDEFINED {
				return nil, js.throw_type(vm, "Something in `%s` has no name", name)
			}
			space := js.UNDEFINED if is_instruction else js.keep(vm, option_get(vm, v, "namespace") or_return)
			if space == js.NULL {
				entry[1] = js.NULL
			} else if space != js.UNDEFINED {
				text := js.to_string(vm, space) or_return
				entry[1] = js.NULL if text.length == 0 else js.keep(vm, js.to_key(vm, js.string_value(text)) or_return)
			}
			if which == .Elements {
				for own, k in ([2]List_Of{.Attributes, .Lost_Attributes}) {
					if inner := list_read(vm, v, LIST_NAMES[own], own) or_return; inner != nil {
						entry[2 + k] = js.object_value(inner)
					}
				}
			}
		}
		text := js.to_string(vm, entry[0]) or_return
		entry[0] = js.keep(vm, js.to_key(vm, js.string_value(text)) or_return)
		for one in entry {
			js.array_push(vm, list, one) or_return
		}
		vm.temps_count = temps
	}
	return list, true
}

// https://wicg.github.io/sanitizer-api/#sanitizerconfig-valid
@(private = "file")
rules_check :: proc "contextless" (vm: ^VM, r: ^Rules) -> bool {
	// Whether no entry of `a` is in `b`, or with the same list twice, in that again
	apart :: proc "contextless" (vm: ^VM, a, b: ^js.Array) -> bool {
		if a == nil || b == nil {
			return true
		}
		for i := 0; i < int(a.count); i += ENTRY {
			js.burn(vm, 1 + int(b.count) / 16) or_return
			at := entry_find(b, a.items[i], a.items[i + 1])
			if at >= 0 && (a != b || at != i) {
				return js.throw_type(vm, "The sanitizer names something twice")
			}
		}
		return true
	}
	l := &r.lists
	for pair in ([3][2]List_Of{{.Elements, .Lost_Elements}, {.Attributes, .Lost_Attributes}, {.Instructions, .Lost_Instructions}}) {
		if l[pair[0]] != nil && l[pair[1]] != nil {
			return js.throw_type(vm, "The sanitizer has both `%s` and `%s`", LIST_NAMES[pair[0]], LIST_NAMES[pair[1]])
		}
	}
	if r.has_data && l[.Attributes] == nil {
		return js.throw_type(vm, "`dataAttributes` is only for a sanitizer with `attributes`")
	}
	for list in l {
		apart(vm, list, list) or_return
	}
	apart(vm, l[.Replaced], l[.Elements]) or_return
	apart(vm, l[.Replaced], l[.Lost_Elements]) or_return
	if l[.Elements] != nil {
		for i := 0; i < int(l[.Elements].count); i += ENTRY {
			own := list_in(l[.Elements].items[i + 2])
			lost := list_in(l[.Elements].items[i + 3])
			apart(vm, own, own) or_return
			apart(vm, lost, lost) or_return
			apart(vm, own, lost) or_return
		}
	}
	return true
}

@(private = "file")
list_in :: proc "contextless" (v: Value) -> ^js.Array {
	return (^js.Array)(js.as_object(v)) if js.is_array(v) else nil
}

// Where the entry is in a list, or -1
@(private = "file")
entry_find :: proc "contextless" (list: ^js.Array, name, space: Value) -> int {
	if list != nil {
		for i := 0; i < int(list.count); i += ENTRY {
			if list.items[i] == name && list.items[i + 1] == space {
				return i
			}
		}
	}
	return -1
}

// -- Taking it out -- https://wicg.github.io/sanitizer-api/#sanitize

@(private = "file")
Fate :: enum {
	Stays,
	Goes,
	Opens, // what is in it stays
}

@(private = "file")
keys_of :: proc "contextless" (d: ^Dom, name, space: string) -> (name_key, space_key: Value, ok: bool) {
	name_key = js.keep(&d.vm, js.key_of(&d.vm, name) or_return)
	space_key = js.NULL if space == "" else js.keep(&d.vm, js.key_of(&d.vm, space) or_return)
	return name_key, space_key, true
}

@(private = "file")
element_fate :: proc "contextless" (d: ^Dom, r: ^Rules, name, space: string) -> (fate: Fate, ok: bool) {
	if r.safe && runs_scripts(name, space) {
		return .Goes, true
	}
	if r.usual {
		_, has := usual_find(name, space)
		return .Stays if has else .Goes, true
	}
	l := &r.lists
	name_key, space_key := keys_of(d, name, space) or_return
	for which in List_Of.Elements ..= List_Of.Replaced {
		spend(d, l[which].count / 16 if l[which] != nil else 0)
	}
	if entry_find(l[.Replaced], name_key, space_key) >= 0 {
		return .Opens, true
	}
	if l[.Elements] != nil {
		return .Stays if entry_find(l[.Elements], name_key, space_key) >= 0 else .Goes, true
	}
	return .Goes if entry_find(l[.Lost_Elements], name_key, space_key) >= 0 else .Stays, true
}

// https://wicg.github.io/sanitizer-api/#built-in-safe-baseline-configuration
@(private = "file")
runs_scripts :: proc "contextless" (name, space: string) -> bool {
	switch space {
	case html.SPACES[.None]:
		switch name {
		case "embed", "frame", "iframe", "object", "script": return true
		}
	case html.SPACES[.Svg]: return name == "script" || name == "use"
	}
	return false
}

@(private = "file")
instruction_stays :: proc "contextless" (d: ^Dom, r: ^Rules, target: string) -> (stays, ok: bool) {
	name := js.keep(&d.vm, js.key_of(&d.vm, target) or_return)
	stays = !r.safe
	if list := r.lists[.Instructions]; list != nil {
		stays = entry_find(list, name, js.NULL) >= 0
	} else if list = r.lists[.Lost_Instructions]; list != nil {
		stays = entry_find(list, name, js.NULL) < 0
	}
	return stays && !r.usual, true
}

// What a <template for> can be for. It is the parser that puts its content there, and for that the rules have to keep all it needs.
@(private = "file")
marks_kept :: proc "contextless" (d: ^Dom, r: ^Rules) -> (marks: html.Mark_Kinds, ok: bool) {
	template := html.Name{local = "template", space = html.SPACES[.None]}
	own := own_of(d, r, template) or_return
	if !(attribute_stays(d, r, &own, {local = "for"}) or_return) {
		return {}, true
	}
	@(static, rodata) names := [html.Mark_Kind]string{.Marker = "marker", .Start = "start", .End = "end"}
	for name, kind in names {
		if instruction_stays(d, r, name) or_return {
			marks += {kind}
		}
	}
	return marks, true
}

// What a parser just made, so nobody has seen any of it, and nobody is told.
@(private = "file")
sanitize :: proc "contextless" (d: ^Dom, top: Id, r: ^Rules) -> bool {
	vm, doc := &d.vm, doc(d)
	temps := vm.temps_count
	for at := following_deep(doc, top, top); at != 0; {
		js.burn(vm, 1) or_return
		vm.temps_count = temps
		n := &doc.nodes[at]
		fate := Fate.Stays
		#partial switch n.kind {
		case .Comment: fate = .Stays if r.comments else .Goes
		case .Instruction:
			target, _ := html.pair_of(doc, at)
			fate = .Stays if instruction_stays(d, r, target) or_return else .Goes
		case .Element:
			name := html.element_name(doc, at)
			fate = element_fate(d, r, name.local, name.space) or_return
			if fate == .Stays {
				attributes_sanitize(d, at, name, r) or_return
			}
		}
		if fate == .Stays {
			at = following_deep(doc, at, top)
			continue
		}
		first := n.first
		for n.first != 0 {
			js.burn(vm, 1) or_return
			if fate == .Opens {
				html.link(doc, n.first, n.parent, at)
			} else {
				html.unlink(doc, n.first)
			}
		}
		next := first if fate == .Opens && first != 0 else following_deep(doc, at, top, past_inner = true)
		html.unlink(doc, at)
		at = next
	}
	return true
}

// What the rules say of the attributes of one element
@(private = "file")
Own :: struct {
	usual:      string,
	list, lost: ^js.Array,
}

@(private = "file")
own_of :: proc "contextless" (d: ^Dom, r: ^Rules, element: html.Name) -> (own: Own, ok: bool) {
	if r.usual {
		own.usual, _ = usual_find(element.local, element.space)
	} else if list := r.lists[.Elements]; list != nil {
		name, space := keys_of(d, element.local, element.space) or_return
		if i := entry_find(list, name, space); i >= 0 {
			own.list, own.lost = list_in(list.items[i + 2]), list_in(list.items[i + 3])
		}
	}
	return own, true
}

@(private = "file")
attribute_stays :: proc "contextless" (d: ^Dom, r: ^Rules, own: ^Own, a: html.Name) -> (stays, ok: bool) {
	if r.usual {
		return a.space == "" && (has_word(own.usual, a.local) || has_word(USUAL_ATTRIBUTES, a.local)), true
	}
	has :: proc "contextless" (d: ^Dom, list: ^js.Array, name, space: Value) -> bool {
		spend(d, list.count / 16 if list != nil else 0)
		return entry_find(list, name, space) >= 0
	}
	name, space := keys_of(d, a.local, a.space) or_return
	switch {
	case has(d, own.lost, name, space): stays = false
	case r.lists[.Attributes] != nil:
		is_data := a.space == "" && len(a.local) >= 5 && a.local[:5] == "data-"
		stays = r.data && is_data || has(d, r.lists[.Attributes], name, space) || has(d, own.list, name, space)
	case: stays = (own.list == nil || has(d, own.list, name, space)) && !has(d, r.lists[.Lost_Attributes], name, space)
	}
	return stays, true
}

@(private = "file")
attributes_sanitize :: proc "contextless" (d: ^Dom, id: Id, element: html.Name, r: ^Rules) -> bool {
	doc := doc(d)
	if doc.nodes[id].attr_count == 0 {
		return true
	}
	own := own_of(d, r, element) or_return
	temps := d.vm.temps_count
	for i := int(doc.nodes[id].attr_count) - 1; i >= 0; i -= 1 {
		js.burn(&d.vm, 1) or_return
		d.vm.temps_count = temps
		a := html.attr_name(doc, id, i)
		key := html.attr_key(doc, id, i)
		stays := !r.safe || !attribute_runs(d, id, element, a, key)
		if stays {
			stays = attribute_stays(d, r, &own, a) or_return
		}
		if !stays && !html.attr_remove(doc, id, key) {
			return no_room(d)
		}
	}
	return true
}

// A handler, or an address that is a script, or what would make one of another attribute
// https://wicg.github.io/sanitizer-api/#sanitize-core
@(private = "file")
attribute_runs :: proc "contextless" (d: ^Dom, id: Id, element, a: html.Name, key: string) -> bool {
	if a.space == "" && len(a.local) > 2 && a.local[:2] == "on" {
		for one in HANDLERS {
			if one == a.local {
				return true
			}
		}
		return false
	}
	is_link := a.local == "href" && (a.space == "" || a.space == html.XLINK_SPACE)
	is_address := false
	switch element.space {
	case html.SPACES[.None]:
		if a.space != "" {
			return false
		}
		switch element.local {
		case "a", "area", "base": is_address = a.local == "href"
		case "button", "input":   is_address = a.local == "formaction"
		case "form":              is_address = a.local == "action"
		}
	case html.SPACES[.Math]: is_address = is_link
	case html.SPACES[.Svg]:
		switch element.local {
		case "a": is_address = is_link
		case "animate", "animateTransform", "set":
			if a.space == "" && a.local == "attributeName" {
				value, _ := attr_of(d, id, key)
				return value == "href" || value == "xlink:href"
			}
		}
	}
	if !is_address {
		return false
	}
	value, _ := attr_of(d, id, key)
	return is_script_address(value)
}

// As the parser of addresses would find it: it skips what is in front, and some of what is in between.
// https://url.spec.whatwg.org/#concept-basic-url-parser
@(private = "file")
is_script_address :: proc "contextless" (address: string) -> bool {
	scheme := "javascript:"
	count := 0
	for c in transmute([]u8)address {
		if c == '\t' || c == '\n' || c == '\r' || count == 0 && c <= ' ' {
			continue
		}
		if html.lower(c) != scheme[count] {
			return false
		}
		count += 1
		if count == len(scheme) {
			return true
		}
	}
	return false
}

// The attributes of its own that an element can have, if it can be there
@(private = "file")
usual_find :: proc "contextless" (name, space: string) -> (attributes: string, ok: bool) {
	for list, which in USUAL_ELEMENTS {
		if which == .Other || html.SPACES[which] != space {
			continue
		}
		for one in list {
			rest := one
			if first, _ := word_next(&rest); first == name {
				return rest, true
			}
		}
	}
	return
}

// Elements with attributes of their own. https://wicg.github.io/sanitizer-api/#built-in-safe-default-configuration
@(private = "file")
USUAL_ELEMENTS := [html.Space][]string {
	.None = {
		"a href hreflang type", "abbr", "address", "article", "aside", "b", "bdi", "bdo", "blockquote cite", "body", "br", "caption", "cite",
		"code", "col span", "colgroup span", "data value", "dd", "del cite datetime", "dfn", "div", "dl", "dt", "em", "figcaption", "figure",
		"footer", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hgroup", "hr", "html", "i", "ins cite datetime", "kbd", "li value",
		"main", "mark", "menu", "nav", "ol reversed start type", "p", "pre", "q", "rp", "rt", "ruby", "s", "samp", "search", "section",
		"small", "span", "strong", "sub", "sup", "table", "tbody", "td colspan headers rowspan", "tfoot",
		"th abbr colspan headers rowspan scope", "thead", "time datetime", "title", "tr", "u", "ul", "var", "wbr",
	},
	.Svg = {
		"a href hreflang type", "circle cx cy pathLength r", "defs", "desc", "ellipse cx cy pathLength rx ry", "foreignObject height width x y",
		"g", "line pathLength x1 x2 y1 y2", "marker markerHeight markerUnits markerWidth orient preserveAspectRatio refX refY viewBox",
		"metadata", "path d pathLength", "polygon pathLength points", "polyline pathLength points", "rect height pathLength rx ry width x y",
		"svg height preserveAspectRatio viewBox width x y", "text dx dy lengthAdjust rotate textLength x y",
		"textPath lengthAdjust method path side spacing startOffset textLength", "title", "tspan dx dy lengthAdjust rotate textLength x y",
	},
	.Math = {
		"a href hreflang type", "math", "merror", "mfrac", "mi", "mmultiscripts", "mn",
		"mo fence form largeop lspace maxsize minsize movablelimits rspace separator stretchy symmetric", "mover accent",
		"mpadded depth height lspace voffset width", "mphantom", "mprescripts", "mroot", "mrow", "ms", "mspace depth height width", "msqrt",
		"mstyle", "msub", "msubsup", "msup", "mtable", "mtd columnspan rowspan", "mtext", "mtr", "munder accentunder",
		"munderover accent accentunder", "semantics",
	},
	.Other = {},
}

// Those that each of them can have
@(private = "file")
USUAL_ATTRIBUTES :: "alignment-baseline baseline-shift clip-path clip-rule color color-interpolation cursor dir direction display " +
	"displaystyle dominant-baseline fill fill-opacity fill-rule font-family font-size font-size-adjust font-stretch font-style font-variant " +
	"font-weight lang letter-spacing marker-end marker-mid marker-start mathbackground mathcolor mathsize opacity paint-order " +
	"pointer-events scriptlevel shape-rendering stop-color stop-opacity stroke stroke-dasharray stroke-dashoffset stroke-linecap " +
	"stroke-linejoin stroke-miterlimit stroke-opacity stroke-width text-anchor text-decoration text-overflow text-rendering title " +
	"transform transform-origin unicode-bidi vector-effect visibility white-space word-spacing writing-mode"
