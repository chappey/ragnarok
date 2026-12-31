#+vet !unused-procedures
package dom

import "lib:checksum"
import "lib:web/css"
import "lib:web/html"
import "lib:web/js"

// Lists of nodes, and what looks for them. https://dom.spec.whatwg.org/#old-style-collections

@(private)
List :: enum i32 {
	Kids, // all that is right in a node
	Children, // the elements among it
	Tag, // the qualified name
	Tag_Space, // the local name, and behind a NUL the namespace. Each can be `*`
	Class,
	Name, // the attribute
	Forms,
	Images,
	Links,
	Scripts,
	Anchors,
	Embeds,
	Controls, // of a form
	Options,
	Rows,
	Bodies,
	Cells,
	Labels, // of a control
	Fields, // the controls in a <fieldset>
	Static, // as it was found once
}

// Of a record. The last four are what was found the last time, which counts as long as Dom.version is the same.
@(private)
L_ROOT, L_KIND, L_WHAT, L_VERSION, L_LENGTH, L_INDEX, L_NODE :: 0, 1, 2, 3, 4, 5, 6

@(private)
LIST_CLASS := js.Host_Class{find = list_find, keys = list_keys, trace = record_trace, names_behind = true}

// Of one that is .Static
@(private)
STATIC_CLASS := js.Host_Class{find = list_find, keys = list_keys, trace = record_trace, names_behind = true, items = static_items}

@(private)
static_items :: proc "contextless" (h: ^js.Host) -> ^js.Array {
	return (^js.Array)(js.as_object(slot(h, L_WHAT)^))
}

// A list that goes with the tree. `what` is a name to look for.
@(private)
list_of :: proc "contextless" (d: ^Dom, root: Value, kind: List, what := js.UNDEFINED) -> (v: Value, ok: bool) {
	of_, _ := js.as_host(root)
	if what == js.UNDEFINED {
		if h := kin_find(d, of_, KIN_LIST + u32(kind)); h != nil {
			return js.object_value(h), true
		}
	}
	is_nodes := kind == .Kids || kind == .Name || kind == .Static || kind == .Labels
	id, _ := node_in(d, root)
	is_options := kind == .Options && doc(d).nodes[id].tag == .Select
	h := record_new(d, .Options_Collection if is_options else .Node_List if is_nodes else .Html_Collection, .List, &OPTIONS_CLASS if is_options else &STATIC_CLASS if kind == .Static else &LIST_CLASS, root, js.int_value(i32(kind)), what, js.UNDEFINED, js.UNDEFINED,
		js.UNDEFINED, js.UNDEFINED) or_return
	if what == js.UNDEFINED {
		kin_note(d, of_, KIN_LIST + u32(kind), h)
	}
	return js.object_value(h), true
}

// What an element has to have to be in a list
@(private)
Wanted :: struct {
	kind:   List,
	root:   Id,
	name:   string,
	folded: string, // in small letters. For .Tag_Space the namespace
	folds:  bool, // for .Tag, if elements of HTML go by that
	buffers: [2][256]u8,
	// For .Controls and .Labels
	top:      Id, // of the tree that the form is in
	is_named: enum u8 {Unknown, No, Yes}, // if form="" with its id means it
	is_open:  bool, // it is empty and the last form so far, as one that was closed before its controls came
}

@(private)
wanted_of :: proc "contextless" (d: ^Dom, h: ^js.Host, w: ^Wanted) -> bool {
	w.kind = List(js.as_int(slot(h, L_KIND)^))
	w.root, _ = node_in(d, slot(h, L_ROOT)^)
	if what := slot(h, L_WHAT)^; w.kind == .Tag_Space {
		text := js.string_text(js.as_string(what), ([^]u8)(&w.buffers)[:size_of(w.buffers)]) // which `node_get_by_tag_ns` has made to fit
		for i in 0 ..< len(text) {
			if text[i] == 0 {
				w.name, w.folded = text[:i], text[i + 1:]
				break
			}
		}
	} else if js.is_string(what) {
		w.name, _ = name_take(js.as_string(what), &w.buffers[0], false)
		w.folded, _ = name_take(js.as_string(what), &w.buffers[1], true)
	}
	if w.kind == .Controls || w.kind == .Labels {
		w.top = top_of(d, w.root)
	}
	w.folds = w.kind == .Tag && (!d.has_documents || is_html_document(d, owner_of(d, w.root)))
	return w.root != 0
}

/*
Whether a control is one of the form's. The same as html.form_of says, which has to go through the page for each control that
is in no form. https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#reset-the-form-owner
*/
@(private)
is_of_form :: proc "contextless" (d: ^Dom, w: ^Wanted, id: Id) -> bool {
	doc := doc(d)
	if w.top == html.ROOT {
		if name, has := attr_of(d, id, "form"); has {
			own, _ := attr_of(d, w.root, "id")
			if name == "" || name != own {
				return false
			}
			if w.is_named == .Unknown {
				spend(d, 2 * doc.node_count)
				w.is_named = .Yes if html.named(doc, name, w.root) == w.root else .No
			}
			return w.is_named == .Yes
		}
	}
	for up := doc.nodes[id].parent; up != 0; up = doc.nodes[up].parent {
		spend(d, 1)
		if doc.nodes[up].tag == .Form {
			return up == w.root
		}
	}
	return w.is_open
}

@(private)
is_wanted :: proc "contextless" (d: ^Dom, w: ^Wanted, id: Id) -> bool {
	doc := doc(d)
	n := &doc.nodes[id]
	if n.kind != .Element {
		return w.kind == .Kids
	}
	is_plain := n.space == .None
	switch w.kind {
	case .Kids, .Children, .Static: return true
	case .Tag:
		if w.name == "*" {
			return true
		}
		return html.element_name(doc, id).qualified == (w.folded if is_plain && w.folds else w.name)
	case .Tag_Space: // https://dom.spec.whatwg.org/#concept-getelementsbytagnamens
		name := html.element_name(doc, id)
		return (w.name == "*" || w.name == name.local) && (w.folded == "*" || w.folded == name.space)
	case .Class:
		value, has := attr_of(d, id, "class")
		if !has {
			return false
		}
		names := w.name
		any_ := false
		for name in word_next(&names) {
			spend(d, len(value) / 4)
			has_word(value, name, doc.quirks) or_return
			any_ = true
		}
		return any_
	case .Name:
		value, has := attr_of(d, id, "name")
		return has && is_plain && value == w.name
	case .Forms:   return is_plain && n.tag == .Form
	case .Images:  return is_plain && n.tag == .Img
	case .Scripts: return is_plain && n.tag == .Script
	case .Embeds:  return is_plain && n.tag == .Embed
	case .Links:
		_, has := attr_of(d, id, "href")
		return is_plain && has && (n.tag == .A || n.tag == .Area)
	case .Anchors:
		_, has := attr_of(d, id, "name")
		return is_plain && has && n.tag == .A
	case .Controls:
		control := html.control_of(doc, id)
		return (control != .None && control != .Image || n.tag == .Fieldset || n.tag == .Output) && is_of_form(d, w, id)
	case .Fields:
		control := html.control_of(doc, id)
		return control != .None && control != .Image || is_plain && (n.tag == .Fieldset || n.tag == .Output)
	case .Labels:
		if !is_plain || n.tag != .Label {
			return false
		}
		if name, has := attr_of(d, id, "for"); has { // most are told apart without a look through the page
			own, _ := attr_of(d, w.root, "id")
			if name == "" || name != own {
				return false
			}
		}
		return labeled(d, id) == w.root
	case .Options: return is_plain && n.tag == .Option
	case .Bodies:  return is_plain && n.tag == .Tbody
	case .Cells:   return is_plain && (n.tag == .Td || n.tag == .Th)
	case .Rows:
		up := &doc.nodes[n.parent]
		return is_plain && n.tag == .Tr && (n.parent == w.root || up.parent == w.root && (up.tag == .Thead || up.tag == .Tbody || up.tag == .Tfoot))
	}
	return false
}

@(private)
word_next :: proc "contextless" (text: ^string) -> (word: string, ok: bool) {
	from := 0
	for from < len(text^) && html.is_space(text[from]) {
		from += 1
	}
	to := from
	for to < len(text^) && !html.is_space(text[to]) {
		to += 1
	}
	word = text[from:to]
	text^ = text[to:]
	return word, word != ""
}

@(private)
has_word :: proc "contextless" (text, word: string, folds := false) -> bool {
	text := text
	for one in word_next(&text) {
		if one == word || folds && html.same(one, word) {
			return true
		}
	}
	return false
}

// The one after `at`, or the first one if that is 0
@(private)
wanted_next :: proc "contextless" (d: ^Dom, w: ^Wanted, at: Id) -> (next: Id, ok: bool) {
	doc := doc(d)
	top := w.top if w.kind == .Controls || w.kind == .Labels else w.root
	is_flat := w.kind == .Kids || w.kind == .Children || w.kind == .Bodies || w.kind == .Cells
	next = at
	for {
		js.burn(&d.vm, 1) or_return
		if is_flat {
			next = doc.nodes[next].next if next != 0 else doc.nodes[top].first
		} else {
			next = html.following(doc, next if next != 0 else top, top)
		}
		if w.kind == .Controls && doc.nodes[next].tag == .Form {
			w.is_open = next == w.root && w.top == html.ROOT && doc.nodes[next].first == 0
		}
		if next == 0 || is_wanted(d, w, next) {
			return next, true
		}
	}
}

@(private)
list_length :: proc "contextless" (d: ^Dom, h: ^js.Host) -> (length: int, ok: bool) {
	if List(js.as_int(slot(h, L_KIND)^)) == .Static {
		return int((^js.Array)(js.as_object(slot(h, L_WHAT)^)).count), true
	}
	version := js.int_value(i32(d.version))
	if slot(h, L_VERSION)^ == version && js.is_int(slot(h, L_LENGTH)^) {
		return int(js.as_int(slot(h, L_LENGTH)^)), true
	}
	w: Wanted
	if !wanted_of(d, h, &w) {
		return 0, true
	}
	for at := wanted_next(d, &w, 0) or_return; at != 0; at = wanted_next(d, &w, at) or_return {
		length += 1
	}
	if slot(h, L_VERSION)^ != version {
		slot(h, L_VERSION)^, slot(h, L_INDEX)^ = version, js.UNDEFINED
	}
	slot(h, L_LENGTH)^ = js.count_value(length)
	return length, true
}

@(private)
list_item :: proc "contextless" (d: ^Dom, h: ^js.Host, index: int) -> (v: Value, has, ok: bool) {
	if index < 0 {
		return js.UNDEFINED, false, true
	}
	if List(js.as_int(slot(h, L_KIND)^)) == .Static {
		list := (^js.Array)(js.as_object(slot(h, L_WHAT)^))
		if index >= int(list.count) {
			return js.UNDEFINED, false, true
		}
		return list.items[index], true, true
	}
	w: Wanted
	if !wanted_of(d, h, &w) {
		return js.UNDEFINED, false, true
	}
	version := js.int_value(i32(d.version))
	at, place := Id(0), -1
	if slot(h, L_VERSION)^ != version {
		slot(h, L_VERSION)^, slot(h, L_LENGTH)^, slot(h, L_INDEX)^ = version, js.UNDEFINED, js.UNDEFINED
	} else if last := slot(h, L_INDEX)^; js.is_int(last) && int(js.as_int(last)) <= index && (w.kind != .Controls || doc(d).nodes[w.root].first != 0) {
		at, place = Id(js.as_int(slot(h, L_NODE)^)), int(js.as_int(last))
	}
	for place < index {
		at = wanted_next(d, &w, at) or_return
		place += 1
		if at == 0 {
			return js.UNDEFINED, false, true
		}
	}
	slot(h, L_INDEX)^, slot(h, L_NODE)^ = js.count_value(place), js.int_value(i32(at))
	v = wrap(d, at) or_return
	return v, true, true
}

// The one with that id or name. https://dom.spec.whatwg.org/#dom-htmlcollection-nameditem-key
@(private)
list_named :: proc "contextless" (d: ^Dom, h: ^js.Host, name: string) -> (id: Id, ok: bool) {
	w: Wanted
	if name == "" || !wanted_of(d, h, &w) || w.kind == .Kids || w.kind == .Name || w.kind == .Static {
		return 0, true
	}
	for at := wanted_next(d, &w, 0) or_return; at != 0; at = wanted_next(d, &w, at) or_return {
		value, _ := attr_of(d, at, "id")
		called := ""
		if doc(d).nodes[at].space == .None {
			called, _ = attr_of(d, at, "name")
		}
		if value == name || called == name {
			return at, true
		}
	}
	return 0, true
}

@(private)
list_find :: proc "contextless" (vm: ^VM, h: ^js.Host, key: Value) -> (value: Value, flags: js.Property_Flags, has, ok: bool) {
	d := of(vm)
	if js.is_int(key) {
		value, has = list_item(d, h, int(js.as_int(key))) or_return
		return value, {.Enumerable, .Configurable}, has, true
	}
	buffer: [256]u8
	name, fits := name_take(js.as_string(key), &buffer, false)
	if !fits {
		return js.UNDEFINED, {}, false, true
	}
	id := list_named(d, h, name) or_return
	if id == 0 {
		return js.UNDEFINED, {}, false, true
	}
	value = wrap(d, id) or_return
	return value, {.Configurable}, true, true
}

@(private)
list_keys :: proc "contextless" (vm: ^VM, h: ^js.Host, list: ^js.Array, all: bool) -> bool {
	for i in 0 ..< (list_length(of(vm), h) or_return) {
		js.array_push(vm, list, js.count_value(i)) or_return
	}
	return true
}

@(private)
list_get_length :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .List) or_return
	return js.count_value(list_length(d, h) or_return), true
}

@(private)
list_get_item :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_record(vm, this, .List) or_return
	index := arg_count(vm, args, 0) or_return
	v, has := list_item(d, h, index) or_return
	return v if has else js.NULL, true
}

@(private)
list_named_item :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_record(vm, this, .List) or_return
	s := arg_string(vm, args, 0) or_return
	buffer: [256]u8
	name, _ := name_take(s, &buffer, false)
	return wrap(d, list_named(d, h, name) or_return)
}

// `getElementsByTagName` and such, as what `vm.callee.data` says is not there for methods
@(private)
node_get_by :: proc "contextless" (vm: ^VM, this: Value, args: []Value, kind: List, index := 0) -> (result: Value, ok: bool) {
	need(vm, args, index + 1) or_return
	d, _ := this_node(vm, this) or_return
	s := arg_string(vm, args, index) or_return
	return list_of(d, this, kind, js.string_value(s))
}

@(private)
node_get_by_tag :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return node_get_by(vm, this, args, .Tag)
}
@(private)
node_get_by_tag_ns :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, _ := this_node(vm, this) or_return
	buffer: Key_Buffer
	space, has_room := arg_space(d, args, 0, &buffer) or_return
	s := arg_string(vm, args, 1) or_return
	short: [256]u8
	local, fits := name_take(s, &short, false)
	key: [size_of(Wanted{}.buffers)]u8
	if !fits || !has_room || len(local) + 1 + len(space) > len(key) {
		return js.UNDEFINED, js.throw_range(vm, "The name is too long")
	}
	count := copy(key[:], local) + 1
	count += copy(key[count:], space)
	what := js.string_new(vm, string(key[:count]))
	(what != nil) or_return
	return list_of(d, this, .Tag_Space, js.string_value(what))
}
@(private)
node_get_by_class :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return node_get_by(vm, this, args, .Class)
}
@(private)
node_get_by_name :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return node_get_by(vm, this, args, .Name)
}

// The lists that a document, a form or a table has as properties
@(private)
node_get_list :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	kind := List(js.as_int(vm.callee.data[0]))
	d, _ := this_node(vm, this) or_return
	return list_of(d, this, kind)
}

@(private)
node_get_by_id :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, top := this_node(vm, this) or_return
	s := arg_string(vm, args, 0) or_return
	taken := 0
	name := text_take(d, s, &taken) or_return
	doc := doc(d)
	found := Id(0)
	for at := html.following(doc, top, top); at != 0 && name != ""; at = html.following(doc, at, top) {
		js.burn(vm, 1) or_return
		if n := &doc.nodes[at]; n.kind == .Element && n.attr_count > 0 {
			if value, has := attr_of(d, at, "id"); has && value == name {
				found = at
				break
			}
		}
	}
	return wrap(d, found)
}

// -- Selectors --

@(private)
Ask :: enum {
	First,
	All,
	Matches,
	Closest,
}

/*
What selectors find. They are read into the tables of the page's sheets, and are gone from there at the end, so nothing in
between may run a script or make a style, or return. `wrap` and js.burn do neither of the first two.
https://dom.spec.whatwg.org/#scope-match-a-selectors-string
*/
@(private)
ask :: proc "contextless" (vm: ^VM, this: Value, args: []Value, how: Ask) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, id := this_node(vm, this) or_return
	s := arg_string(vm, args, 0) or_return
	taken := 0
	text := text_take(d, s, &taken) or_return
	list: ^js.Array
	if how == .All {
		list = js.array_new(vm)
		(list != nil) or_return
	}
	c, doc := &d.view.c, doc(d)
	js.burn(vm, len(text)) or_return
	work := c.work
	q, is_valid := css.question_begin(c, text, id if doc.nodes[id].kind == .Element else doc.html)
	found := Id(0)
	fine := true
	temps := vm.temps_count
	pay :: proc "contextless" (d: ^Dom, work: ^int) -> bool {
		steps := d.view.c.work - work^
		work^ += steps
		return js.burn(&d.vm, 1 + steps)
	}
	switch {
	case !is_valid:
	case how == .Matches, how == .Closest:
		for at := id; at != 0 && doc.nodes[at].kind == .Element && found == 0; at = doc.nodes[at].parent {
			found = at if css.question_fits(c, &q, at) else 0
			fine = pay(d, &work)
			if how == .Matches || !fine {
				break
			}
		}
	case:
		for at := html.following(doc, id, id); at != 0; at = html.following(doc, at, id) {
			does := doc.nodes[at].kind == .Element && css.question_fits(c, &q, at)
			fine = pay(d, &work)
			if !fine {
				break
			}
			if !does {
				continue
			}
			if how == .First {
				found = at
				break
			}
			v: Value
			if v, fine = wrap(d, at); fine {
				fine = js.array_push(vm, list, v)
			}
			if !fine {
				break
			}
			vm.temps_count = temps
		}
	}
	had_room := css.question_end(c, &q)
	fine or_return
	if !is_valid {
		return js.UNDEFINED, js.throw_range(vm, "The page has too many styles for this selector") if !had_room else throw_dom(d, .Syntax, "This is not a valid selector")
	}
	switch how {
	case .First, .Closest: return wrap(d, found)
	case .Matches: return js.bool_value(found != 0), true
	case .All:
	}
	h := record_new(d, .Node_List, .List, &STATIC_CLASS, js.UNDEFINED, js.int_value(i32(List.Static)), js.object_value(list)) or_return
	return js.object_value(h), true
}

@(private)
node_query :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return ask(vm, this, args, .First)
}
@(private)
node_query_all :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return ask(vm, this, args, .All)
}
@(private)
element_matches :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	this_element(vm, this) or_return
	return ask(vm, this, args, .Matches)
}
@(private)
element_closest :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	this_element(vm, this) or_return
	return ask(vm, this, args, .Closest)
}

// -- Words of an attribute, as `classList` -- https://dom.spec.whatwg.org/#interface-domtokenlist

@(private)
TOKENS_CLASS := js.Host_Class{find = tokens_find, keys = tokens_keys, trace = record_trace}

@(private)
TOKEN_ATTRS := [?]string{"class", "rel", "sizes", "sandbox", "for"}

@(private)
element_get_tokens :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	which := js.as_int(vm.callee.data[0])
	d, _ := this_element(vm, this) or_return
	of_, _ := js.as_host(this)
	h := kin_find(d, of_, KIN_TOKENS + u32(which))
	if h == nil {
		h = record_new(d, .Dom_Token_List, .Tokens, &TOKENS_CLASS, this, js.int_value(which)) or_return
		kin_note(d, of_, KIN_TOKENS + u32(which), h)
	}
	return js.object_value(h), true
}

@(private)
element_set_tokens :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	which := js.as_int(vm.callee.data[0])
	d, id := this_element(vm, this) or_return
	return js.UNDEFINED, attr_from(d, id, TOKEN_ATTRS[which], js.arg(args, 0))
}

@(private)
tokens_of :: proc "contextless" (d: ^Dom, h: ^js.Host) -> (id: Id, attr, value: string) {
	id, _ = node_in(d, slot(h, 0)^)
	attr = TOKEN_ATTRS[js.as_int(slot(h, 1)^)]
	value, _ = attr_of(d, id, attr)
	return
}

// The words of a text, each of them once
@(private)
Words :: struct {
	text: string,
	at:   int,
}

@(private)
unique_next :: proc "contextless" (d: ^Dom, w: ^Words) -> (word: string, more, ok: bool) {
	for {
		rest := w.text[w.at:]
		word, more = word_next(&rest)
		before := w.text[:w.at]
		w.at = len(w.text) - len(rest)
		js.burn(&d.vm, 1 + w.at / 16) or_return
		if !more {
			return "", false, true
		}
		if !has_word(before, word) {
			return word, true, true
		}
	}
}

@(private)
tokens_count :: proc "contextless" (d: ^Dom, h: ^js.Host) -> (count: int, ok: bool) {
	_, _, value := tokens_of(d, h)
	w := Words{text = value}
	for {
		_, more := unique_next(d, &w) or_return
		if !more {
			return count, true
		}
		count += 1
	}
}

@(private)
tokens_at :: proc "contextless" (d: ^Dom, h: ^js.Host, index: int) -> (word: string, has, ok: bool) {
	_, _, value := tokens_of(d, h)
	w := Words{text = value}
	for i := 0; index >= 0; i += 1 {
		word, has = unique_next(d, &w) or_return
		if !has || i == index {
			return word, has, true
		}
	}
	return "", false, true
}

@(private)
tokens_find :: proc "contextless" (vm: ^VM, h: ^js.Host, key: Value) -> (value: Value, flags: js.Property_Flags, has, ok: bool) {
	if !js.is_int(key) {
		return js.UNDEFINED, {}, false, true
	}
	word: string
	word, has = tokens_at(of(vm), h, int(js.as_int(key))) or_return
	if has {
		value = text_value(vm, word) or_return
	}
	return value, {.Enumerable, .Configurable}, has, true
}

@(private)
tokens_keys :: proc "contextless" (vm: ^VM, h: ^js.Host, list: ^js.Array, all: bool) -> bool {
	for i in 0 ..< (tokens_count(of(vm), h) or_return) {
		js.array_push(vm, list, js.count_value(i)) or_return
	}
	return true
}

@(private)
tokens_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := js.as_int(vm.callee.data[0])
	d, h := this_record(vm, this, .Tokens) or_return
	if what == 0 {
		return js.count_value(tokens_count(d, h) or_return), true
	}
	_, _, value := tokens_of(d, h)
	return text_value(vm, value)
}

@(private)
tokens_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Tokens) or_return
	id, attr, _ := tokens_of(d, h)
	return js.UNDEFINED, attr_from(d, id, attr, js.arg(args, 0))
}

@(private)
tokens_to_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Tokens) or_return
	_, _, value := tokens_of(d, h)
	return text_value(vm, value)
}

@(private)
tokens_item :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_record(vm, this, .Tokens) or_return
	word, has := tokens_at(d, h, arg_count(vm, args, 0) or_return) or_return
	if !has {
		return js.NULL, true
	}
	return text_value(vm, word)
}

@(private)
tokens_contains :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_record(vm, this, .Tokens) or_return
	s := arg_string(vm, args, 0) or_return
	taken := 0
	word := text_take(d, s, &taken) or_return
	_, _, value := tokens_of(d, h)
	spend(d, len(value) / 4)
	return js.bool_value(word != "" && has_word(value, word)), true
}

/*
Writes the words of a list anew: those that are there, without the ones in `drop`, and then those in `add`. A `replace` has
one word in each, and the new one takes the place of the old one.
*/
@(private)
tokens_write :: proc "contextless" (d: ^Dom, h: ^js.Host, drop, add: []Value, replaces := false) -> (found: bool, ok: bool) {
	vm := &d.vm
	texts := js.array_new(vm)
	(texts != nil) or_return
	temps := vm.temps_count
	size := 0
	for list in ([2][]Value{drop, add}) { // all of them first, as this can run a script
		for v in list {
			s := js.to_string(vm, v) or_return
			js.array_push(vm, texts, js.string_value(s)) or_return
			size += max(js.string_bytes(s), int(s.length)) + 1
			vm.temps_count = temps
		}
	}
	for i in 0 ..< int(texts.count) {
		if js.as_string(texts.items[i]).length == 0 {
			return false, throw_dom(d, .Syntax, "A token cannot be empty")
		}
	}
	taken := 0
	for i in 0 ..< int(texts.count) {
		text := text_take(d, js.as_string(texts.items[i]), &taken) or_return
		for c in transmute([]u8)text {
			if html.is_space(c) {
				return false, throw_dom(d, .Invalid_Character, "A token cannot have white space")
			}
		}
		taken = 0
	}
	word_at :: proc "contextless" (d: ^Dom, texts: ^js.Array, index: int, taken: int) -> string {
		// Room for it was there a moment ago, behind what is taken.
		s := js.as_string(texts.items[index])
		doc := doc(d)
		end := len(doc.bytes) - taken
		return js.string_text(s, doc.bytes[max(end - js.string_bytes(s), doc.used):end])
	}
	_, attr, _ := tokens_of(d, h)
	old_size := len(attr_text(d, h))
	into := bytes_take(d, old_size + size + 1, &taken) or_return
	longest := 0
	for i in 0 ..< int(texts.count) {
		longest = max(longest, js.string_bytes(js.as_string(texts.items[i])))
	}
	spare := taken
	bytes_take(d, longest, &spare) or_return
	id, _, value := tokens_of(d, h) // only now, as making room moves it
	js.burn(vm, len(value) / 16) or_return
	count := 0
	put :: proc "contextless" (d: ^Dom, into: []u8, count: ^int, word: string) -> bool {
		js.burn(&d.vm, 1 + (count^ + len(word)) / 16) or_return
		if !has_word(string(into[:count^]), word) {
			if count^ > 0 {
				into[count^] = ' '
				count^ += 1
			}
			count^ += copy(into[count^:], word)
		}
		return true
	}
	for word in word_next(&value) {
		is_dropped := false
		for i in 0 ..< len(drop) {
			if word_at(d, texts, i, taken) == word {
				is_dropped = true
				break
			}
		}
		js.burn(vm, 1 + len(drop) + (size / 16 if len(drop) > 0 else 0)) or_return // the words of `drop` are copied each time
		found |= is_dropped
		if !is_dropped {
			put(d, into, &count, word) or_return
		} else if replaces {
			put(d, into, &count, word_at(d, texts, 1, taken)) or_return
		}
	}
	if replaces && !found {
		return false, true
	}
	for i in 0 ..< (0 if replaces else len(add)) {
		put(d, into, &count, word_at(d, texts, len(drop) + i, taken)) or_return
	}
	_, has := attr_of(d, id, attr)
	if count == 0 && !has {
		return found, true
	}
	return found, attr_put(d, id, attr, string(into[:count]), taken)
}

@(private)
attr_text :: proc "contextless" (d: ^Dom, h: ^js.Host) -> string {
	_, _, value := tokens_of(d, h)
	return value
}

@(private)
tokens_add :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Tokens) or_return
	_ = tokens_write(d, h, nil, args) or_return
	return js.UNDEFINED, true
}

@(private)
tokens_remove :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Tokens) or_return
	_ = tokens_write(d, h, args, nil) or_return
	return js.UNDEFINED, true
}

@(private)
tokens_replace :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, h := this_record(vm, this, .Tokens) or_return
	return js.bool_value(tokens_write(d, h, args[:1], args[1:2], true) or_return), true
}

@(private)
tokens_toggle :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_record(vm, this, .Tokens) or_return
	s := arg_string(vm, args, 0) or_return
	taken := 0
	text := text_take(d, s, &taken) or_return // first, as it can move the other one
	before := attr_text(d, h)
	spend(d, len(before) / 4)
	has := has_word(before, text)
	force := js.arg(args, 1)
	wants := !has if force == js.UNDEFINED else js.to_boolean(force)
	word := [1]Value{js.string_value(s)}
	if wants != has || s.length == 0 {
		_ = tokens_write(d, h, word[:] if !wants else nil, word[:] if wants else nil) or_return
	} else {
		for c in transmute([]u8)text {
			if html.is_space(c) {
				return js.UNDEFINED, throw_dom(d, .Invalid_Character, "A token cannot have white space")
			}
		}
	}
	return js.bool_value(wants), true
}

@(private)
tokens_supports :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_record(vm, this, .Tokens) or_return
	_, attr, _ := tokens_of(d, h)
	if attr != "rel" {
		return js.UNDEFINED, js.throw_type(vm, "Nothing says which tokens there are")
	}
	s := arg_string(vm, args, 0) or_return
	buffer: [256]u8
	name, _ := name_take(s, &buffer, true)
	return js.bool_value(name == "stylesheet" || name == "icon" || name == "noreferrer" || name == "noopener"), true
}

// -- `dataset` -- https://html.spec.whatwg.org/multipage/dom.html#dom-dataset

@(private)
DATASET_CLASS := js.Host_Class{find = dataset_find, put = dataset_put, remove = dataset_remove, keys = dataset_keys, trace = record_trace}

@(private)
element_get_dataset :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_element(vm, this) or_return
	of_, _ := js.as_host(this)
	h := kin_find(d, of_, KIN_DATASET)
	if h == nil {
		h = record_new(d, .Dom_String_Map, .Dataset, &DATASET_CLASS, this) or_return
		kin_note(d, of_, KIN_DATASET, h)
	}
	return js.object_value(h), true
}

// `fooBar` as `data-foo-bar`. False if there is a hyphen in front of a small letter, which no attribute can be.
@(private)
dataset_name :: proc "contextless" (key: Value, buffer: ^[256]u8) -> (name: string, fits, ok: bool) {
	called: [256]u8
	text: string
	if js.is_int(key) {
		text = js.number_text(called[:], f64(js.as_int(key)))
	} else {
		text = name_take(js.as_string(key), &called, false) or_return
	}
	count := copy(buffer[:], "data-")
	for c, i in transmute([]u8)text {
		if count + 2 > len(buffer) {
			return "", false, false
		}
		if c == '-' && i + 1 < len(text) && text[i + 1] >= 'a' && text[i + 1] <= 'z' {
			return "", false, true
		}
		if c >= 'A' && c <= 'Z' {
			buffer[count] = '-'
			count += 1
		}
		buffer[count] = html.lower(c)
		count += 1
	}
	return string(buffer[:count]), true, true
}

@(private)
dataset_find :: proc "contextless" (vm: ^VM, h: ^js.Host, key: Value) -> (value: Value, flags: js.Property_Flags, has, ok: bool) {
	d := of(vm)
	buffer: [256]u8
	name, fits, _ := dataset_name(key, &buffer)
	id, _ := node_in(d, slot(h, 0)^)
	text: string
	if fits {
		text, has = attr_of(d, id, name)
	}
	if has {
		value = text_value(vm, text) or_return
	}
	return value, js.PLAIN, has, true
}

@(private)
dataset_put :: proc "contextless" (vm: ^VM, h: ^js.Host, key, value: Value) -> (taken, ok: bool) {
	d := of(vm)
	s := js.to_string(vm, value) or_return
	buffer: [256]u8
	name, fits, is_short := dataset_name(key, &buffer)
	if !fits && is_short {
		return false, throw_dom(d, .Syntax, "A hyphen cannot be in front of a small letter")
	}
	if !fits || !is_attr_name(name) {
		return false, throw_dom(d, .Invalid_Character, "Invalid attribute name")
	}
	id, _ := node_in(d, slot(h, 0)^)
	return true, attr_from(d, id, name, js.string_value(s))
}

@(private)
dataset_remove :: proc "contextless" (vm: ^VM, h: ^js.Host, key: Value) -> (taken, deleted, ok: bool) {
	d := of(vm)
	buffer: [256]u8
	name, fits, _ := dataset_name(key, &buffer)
	id, _ := node_in(d, slot(h, 0)^)
	if !fits {
		return false, false, true
	}
	if _, has := attr_of(d, id, name); !has {
		return false, false, true
	}
	return true, true, attr_drop(d, id, name)
}

@(private)
dataset_keys :: proc "contextless" (vm: ^VM, h: ^js.Host, list: ^js.Array, all: bool) -> bool {
	d := of(vm)
	id, _ := node_in(d, slot(h, 0)^)
	temps := vm.temps_count
	outer: for i in 0 ..< u32(doc(d).nodes[id].attr_count) {
		name := html.text_of(doc(d), doc(d).attrs[doc(d).nodes[id].attrs + i].name)
		if len(name) < 5 || name[:5] != "data-" || len(name) > 256 {
			continue
		}
		buffer: [256]u8
		count := 0
		for at := 5; at < len(name); at += 1 {
			c := name[at]
			if c >= 'A' && c <= 'Z' {
				continue outer
			}
			if c == '-' && at + 1 < len(name) && name[at + 1] >= 'a' && name[at + 1] <= 'z' {
				at += 1
				c = name[at] - 32
			}
			buffer[count] = c
			count += 1
		}
		v := text_value(vm, string(buffer[:count])) or_return
		js.array_push(vm, list, v) or_return
		vm.temps_count = temps
	}
	return true
}

// -- `attributes`, and attributes as nodes -- https://dom.spec.whatwg.org/#interface-namednodemap

@(private)
ATTRS_CLASS := js.Host_Class{find = attrs_find, keys = attrs_keys, trace = record_trace, names_behind = true}

@(private)
element_get_attributes :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_element(vm, this) or_return
	of_, _ := js.as_host(this)
	h := kin_find(d, of_, KIN_ATTRS)
	if h == nil {
		h = record_new(d, .Named_Node_Map, .Attrs, &ATTRS_CLASS, this) or_return
		kin_note(d, of_, KIN_ATTRS, h)
	}
	return js.object_value(h), true
}

// An Attr is a record: the element that has it or NULL, its name as `key_whole` has it, and if no element has it its value and
// its document.
@(private = "file")
A_ELEMENT, A_KEY, A_VALUE, A_DOCUMENT :: 0, 1, 2, 3

@(private)
attr_make :: proc "contextless" (d: ^Dom, element: Value, name: html.Name, document := js.UNDEFINED) -> (v: Value, ok: bool) {
	vm := &d.vm
	buffer: Key_Buffer
	key := key_whole(name, &buffer)
	s := js.string_new(vm, key)
	(s != nil) or_return
	js.keep(vm, js.string_value(s))
	of_, has := js.as_host(element)
	if has {
		if h := kin_find(d, of_, attr_hash(key)); h != nil && slot(h, A_ELEMENT)^ == element && js.string_equal(vm, js.as_string(slot(h, A_KEY)^), s) {
			return js.object_value(h), true
		}
	}
	h := record_new(d, .Attr, .Attr, &RECORD_CLASS, element, js.string_value(s), js.UNDEFINED, document) or_return
	if has {
		kin_note(d, of_, attr_hash(key), h)
	}
	return js.object_value(h), true
}

// Which kin of its element an Attr is. No other kind has the highest bit.
@(private = "file")
attr_hash :: proc "contextless" (key: string) -> u32 {
	return checksum.fnv32a(key) | 1 << 31
}

@(private)
attrs_at :: proc "contextless" (d: ^Dom, element: Value, index: int) -> (v: Value, has, ok: bool) {
	id, _ := node_in(d, element)
	if index < 0 || index >= int(doc(d).nodes[id].attr_count) {
		return js.NULL, false, true
	}
	v = attr_make(d, element, html.attr_name(doc(d), id, index)) or_return
	return v, true, true
}

@(private)
attrs_find :: proc "contextless" (vm: ^VM, h: ^js.Host, key: Value) -> (value: Value, flags: js.Property_Flags, has, ok: bool) {
	d := of(vm)
	if js.is_int(key) {
		value, has = attrs_at(d, slot(h, 0)^, int(js.as_int(key))) or_return
		return value, {.Enumerable, .Configurable}, has, true
	}
	buffer: [256]u8
	name, fits := name_take(js.as_string(key), &buffer, false)
	id, _ := node_in(d, slot(h, 0)^)
	if fits && !(has_capital(name) && is_html_element(d, id)) {
		spend(d, doc(d).nodes[id].attr_count >> 2)
		value, has = attrs_at(d, slot(h, 0)^, html.attr_find(doc(d), id, name)) or_return
	}
	return value, {.Configurable}, has, true
}

@(private = "file")
has_capital :: proc "contextless" (name: string) -> bool {
	for c in transmute([]u8)name {
		if c >= 'A' && c <= 'Z' {
			return true
		}
	}
	return false
}

@(private)
attrs_keys :: proc "contextless" (vm: ^VM, h: ^js.Host, list: ^js.Array, all: bool) -> bool {
	d := of(vm)
	id, _ := node_in(d, slot(h, 0)^)
	count := u32(doc(d).nodes[id].attr_count)
	for i in 0 ..< count {
		js.array_push(vm, list, js.count_value(int(i))) or_return
	}
	temps := vm.temps_count
	folds := is_html_element(d, id)
	for i in 0 ..< (int(count) if all else 0) {
		name := html.attr_name(doc(d), id, i).qualified
		js.burn(vm, 1 + i / 8) or_return
		if folds && has_capital(name) || html.attr_find(doc(d), id, name) != i { // each name once
			continue
		}
		v := text_value(vm, name) or_return
		js.array_push(vm, list, v) or_return
		vm.temps_count = temps
	}
	return true
}

@(private)
attrs_get_length :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Attrs) or_return
	id, _ := node_in(d, slot(h, 0)^)
	return js.int_value(i32(doc(d).nodes[id].attr_count)), true
}

@(private)
attrs_item :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_record(vm, this, .Attrs) or_return
	v, _ := attrs_at(d, slot(h, 0)^, arg_count(vm, args, 0) or_return) or_return
	return v, true
}

@(private)
attr_named :: proc "contextless" (d: ^Dom, element: Value, args: []Value, index: int) -> (v: Value, ok: bool) {
	buffer: [256]u8
	id, _ := node_in(d, element)
	name, _ := arg_attr_name(d, args, index, &buffer, is_html_element(d, id)) or_return
	spend(d, doc(d).nodes[id].attr_count >> 2)
	v, _ = attrs_at(d, element, html.attr_find(doc(d), id, name)) or_return
	return v, true
}

// The same with a namespace and a local name
@(private)
attr_named_in :: proc "contextless" (d: ^Dom, element: Value, args: []Value) -> (v: Value, ok: bool) {
	id, _ := node_in(d, element)
	v, _ = attrs_at(d, element, attr_asked(d, id, args) or_return) or_return
	return v, true
}

@(private)
attrs_get_named :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_record(vm, this, .Attrs) or_return
	return attr_named(d, slot(h, 0)^, args, 0)
}

@(private)
attrs_get_named_ns :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, h := this_record(vm, this, .Attrs) or_return
	return attr_named_in(d, slot(h, 0)^, args)
}

@(private)
attrs_set_named :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_record(vm, this, .Attrs) or_return
	return attr_attach(d, slot(h, 0)^, args[0])
}

@(private)
attrs_remove_named :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_record(vm, this, .Attrs) or_return
	return attrs_remove(d, attr_named(d, slot(h, 0)^, args, 0) or_return)
}

@(private)
attrs_remove_named_ns :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, h := this_record(vm, this, .Attrs) or_return
	return attrs_remove(d, attr_named_in(d, slot(h, 0)^, args) or_return)
}

@(private = "file")
attrs_remove :: proc "contextless" (d: ^Dom, v: Value) -> (result: Value, ok: bool) {
	if v == js.NULL {
		return v, throw_dom(d, .Not_Found, "There is no such attribute")
	}
	return v, attr_detach(d, v)
}

@(private)
element_get_attribute_node :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, _ := this_element(vm, this) or_return
	return attr_named(d, this, args, 0)
}

@(private)
element_get_attribute_node_ns :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, _ := this_element(vm, this) or_return
	return attr_named_in(d, this, args)
}

@(private)
element_set_attribute_node :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, _ := this_element(vm, this) or_return
	return attr_attach(d, this, args[0])
}

@(private)
element_remove_attribute_node :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, _ := this_element(vm, this) or_return
	h, is_host := js.as_host(args[0])
	if !is_host || what_of(h) != .Attr {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not an Attr")
	}
	if slot(h, 0)^ != this {
		return js.UNDEFINED, throw_dom(d, .Not_Found, "This element does not have the attribute")
	}
	return args[0], attr_detach(d, args[0])
}

// The element that has an Attr, or 0 if that has lost it, and the key that it has there
@(private)
attr_owner :: proc "contextless" (d: ^Dom, h: ^js.Host, buffer: ^Key_Buffer) -> (id: Id, key: string) {
	id, _ = node_in(d, slot(h, A_ELEMENT)^)
	if id == 0 {
		return
	}
	room: Key_Buffer
	name := attr_name_of(h, &room)
	spend(d, doc(d).nodes[id].attr_count >> 1)
	at := html.attr_find_in(doc(d), id, name.space, name.local)
	if at < 0 || html.attr_name(doc(d), id, at).qualified != name.qualified {
		return 0, ""
	}
	return id, key_copied(d, id, at, buffer)
}

@(private = "file")
attr_name_of :: proc "contextless" (h: ^js.Host, buffer: ^Key_Buffer) -> html.Name {
	return html.key_name(.Other, js.string_text(js.as_string(slot(h, A_KEY)^), buffer[:]))
}

// The document of an Attr. https://dom.spec.whatwg.org/#concept-node-document
@(private)
attr_document :: proc "contextless" (d: ^Dom, h: ^js.Host) -> Id {
	buffer: Key_Buffer
	if id, _ := attr_owner(d, h, &buffer); id != 0 {
		return owner_of(d, id)
	}
	root, has := node_in(d, slot(h, A_DOCUMENT)^)
	return root if has else html.ROOT
}

// What an Attr has to know itself once its element does not have it any more
@(private = "file")
attr_part :: proc "contextless" (d: ^Dom, h: ^js.Host, id: Id, value: string) -> bool {
	slot(h, A_VALUE)^ = text_value(&d.vm, value) or_return
	if d.has_documents {
		slot(h, A_DOCUMENT)^ = wrap(d, owner_of(d, id)) or_return
	}
	slot(h, A_ELEMENT)^ = js.NULL
	return true
}

// The attribute `key` was taken from an element. If a script has the Attr of it, that goes on with the value it had.
@(private)
attr_left :: proc "contextless" (d: ^Dom, id: Id, key, value: string) -> bool {
	element := d.wrappers[id]
	if element == nil {
		return true
	}
	buffer: Key_Buffer
	name := html.key_name(doc(d).nodes[id].space, key)
	whole := key_whole(name, &buffer)
	h := kin_find(d, element, attr_hash(whole))
	if h == nil || slot(h, A_ELEMENT)^ != js.object_value(element) {
		return true
	}
	room: Key_Buffer
	if js.string_text(js.as_string(slot(h, A_KEY)^), room[:]) != whole {
		return true
	}
	return attr_part(d, h, id, value)
}

@(private)
attr_detach :: proc "contextless" (d: ^Dom, v: Value) -> bool {
	h, _ := js.as_host(v)
	buffer: Key_Buffer
	id, key := attr_owner(d, h, &buffer)
	if id == 0 {
		slot(h, A_ELEMENT)^ = js.NULL
		return true
	}
	value, _ := attr_of(d, id, key)
	attr_part(d, h, id, value) or_return
	return attr_drop(d, id, key)
}

// https://dom.spec.whatwg.org/#concept-element-attributes-set. The new one takes the place of an old one with the same name.
@(private)
attr_attach :: proc "contextless" (d: ^Dom, element, v: Value) -> (old: Value, ok: bool) {
	vm := &d.vm
	h, is_host := js.as_host(v)
	if !is_host || what_of(h) != .Attr {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not an Attr")
	}
	id, _ := node_in(d, element)
	buffer, room: Key_Buffer
	owner, _ := attr_owner(d, h, &buffer)
	if owner == id {
		return v, true
	}
	if owner != 0 {
		return js.UNDEFINED, throw_dom(d, .In_Use_Attribute, "Another element has this attribute")
	}
	name := attr_name_of(h, &room)
	key := html.key_of(doc(d).nodes[id].space, name, buffer[:])
	old = js.NULL
	if at := html.attr_find_in(doc(d), id, name.space, name.local); at >= 0 {
		old = attr_make(d, element, html.attr_name(doc(d), id, at)) or_return
		before, _ := js.as_host(old)
		attr_part(d, before, id, html.text_of(doc(d), doc(d).attrs[int(doc(d).nodes[id].attrs) + at].value)) or_return
		if html.attr_key(doc(d), id, at) != key && !html.attr_rename(doc(d), id, at, key) {
			room_make(d)
			if !html.attr_rename(doc(d), id, at, key) {
				return js.UNDEFINED, no_room(d)
			}
		}
	}
	attr_from(d, id, key, slot(h, A_VALUE)^ if slot(h, A_VALUE)^ != js.UNDEFINED else vm.names[.Empty]) or_return
	slot(h, A_ELEMENT)^ = element
	of_, _ := js.as_host(element)
	kin_note(d, of_, attr_hash(js.string_text(js.as_string(slot(h, A_KEY)^), buffer[:])), h)
	return old, true
}

@(private)
Attr_Get :: enum i32 {
	Name, Value, Element, Specified, Type, Prefix, Local, Space,
}

@(private)
attr_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Attr_Get(js.as_int(vm.callee.data[0]))
	d, h := this_record(vm, this, .Attr) or_return
	buffer: Key_Buffer
	switch what {
	case .Specified: return js.TRUE, true
	case .Type:      return js.int_value(2), true
	case .Value, .Element:
		if what == .Value {
			return attr_value_of(d, h)
		}
		id, _ := attr_owner(d, h, &buffer)
		return slot(h, A_ELEMENT)^ if id != 0 else js.NULL, true
	case .Name, .Prefix, .Local, .Space:
	}
	name := attr_name_of(h, &buffer)
	#partial switch what {
	case .Name:  return text_value(vm, name.qualified)
	case .Local: return text_value(vm, name.local)
	case .Space: return text_or_null(vm, name.space, name.space != "")
	}
	prefix, has := html.prefix_of(name)
	return text_or_null(vm, prefix, has)
}

@(private)
attr_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Attr) or_return
	s := arg_string(vm, args, 0) or_return
	buffer: Key_Buffer
	if id, key := attr_owner(d, h, &buffer); id != 0 {
		return js.UNDEFINED, attr_from(d, id, key, js.string_value(s))
	}
	slot(h, A_VALUE)^ = js.string_value(s)
	return js.UNDEFINED, true
}

@(private = "file")
attr_value_of :: proc "contextless" (d: ^Dom, h: ^js.Host) -> (v: Value, ok: bool) {
	buffer: Key_Buffer
	if id, key := attr_owner(d, h, &buffer); id != 0 {
		return attr_value(d, id, key)
	}
	return slot(h, A_VALUE)^ if slot(h, A_VALUE)^ != js.UNDEFINED else d.vm.names[.Empty], true
}

// The Attr that a value stands for, if it does. It is a Node for a script, but not one of the tree.
@(private)
attr_in :: proc "contextless" (v: Value) -> (h: ^js.Host, ok: bool) {
	h = js.as_host(v) or_return
	return h, what_of(h) == .Attr
}

// Another Attr like this one, which no element has
@(private)
attr_clone :: proc "contextless" (d: ^Dom, h: ^js.Host, document: Id) -> (v: Value, ok: bool) {
	buffer: Key_Buffer
	v = attr_make(d, js.NULL, attr_name_of(h, &buffer), wrap(d, document) or_return) or_return
	made, _ := js.as_host(v)
	slot(made, A_VALUE)^ = attr_value_of(d, h) or_return
	return v, true
}

// https://dom.spec.whatwg.org/#concept-node-adopt. One that an element has belongs where that is.
@(private)
attr_adopt :: proc "contextless" (d: ^Dom, h: ^js.Host, document: Value) {
	slot(h, A_DOCUMENT)^ = document
}

// https://dom.spec.whatwg.org/#concept-node-equals
@(private)
attr_is_equal :: proc "contextless" (d: ^Dom, a, b: ^js.Host) -> (is_equal, ok: bool) {
	buffer, room: Key_Buffer
	one, two := attr_name_of(a, &buffer), attr_name_of(b, &room)
	if one.space != two.space || one.local != two.local {
		return false, true
	}
	first := js.keep(&d.vm, attr_value_of(d, a) or_return)
	second := attr_value_of(d, b) or_return
	return js.string_equal(&d.vm, js.as_string(first), js.as_string(second)), true
}