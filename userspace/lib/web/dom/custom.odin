package dom

import "lib:checksum"
import "lib:web/html"
import "lib:web/js"
import "lib:web/page"

/*
Elements that a script has a class for: `customElements`, and what such an element is told of when it is put into the page,
taken out, or gets another attribute. https://html.spec.whatwg.org/multipage/custom-elements.html

Nothing of this runs in the middle of a change. It is noted in Dom.reactions, and the engine calls `reactions_run` after
the native that brought it about, which is what the standard means by [CEReactions].
*/

@(private)
DEFS_MOST :: 4096 // our choice: large sites have more than a thousand

// What Dom.defs has for each
@(private)
Def :: enum {
	Name,
	Maker,
	Connected, // functions, or UNDEFINED
	Disconnected,
	Adopted,
	Changed,
	Observed, // a list of the attributes that Changed is told of, or UNDEFINED
	Form_Told, // functions, or UNDEFINED. Only for a control of forms, as the next two
	Reset_Told,
	Off_Told,
	Is_Field, // TRUE if it is a control of forms, see internals.odin
	No_Internals, // TRUE if its class does not want them,
	No_Shadow, // or no shadow tree
}
@(private)
DEF_VALUES :: len(Def)

// What a node is to its definition. It counts only for the node that had this place then.
@(private)
Custom :: struct {
	def:    u16, // or BROKEN, or 0
	serial: u16,
}
@(private)
BROKEN :: 0xFFFF // its constructor has thrown, or is still at it

// An element that is there already, while its constructor runs
@(private)
Building :: struct {
	before:  ^Building,
	def:     int,
	element: Value,
	is_done: bool, // `html_construct` gave it away
}

@(private)
Reaction :: enum i32 {
	Upgrade,
	Connected,
	Disconnected,
	Adopted, // it belongs to another document now
	Changed,
	Field, // its form, or whether it is disabled, may have changed
	Reset, // its form was
}
@(private)
REACTION_VALUES :: 6 // which, the element, and for Changed the name, the old and the new value, and the namespace, for Adopted the old and the new document

@(private)
CUSTOM_METHODS := [?]js.Method {
	{"define", customs_define, 2}, {"get", customs_get, 1}, {"getName", customs_get_name, 1}, {"upgrade", customs_upgrade, 1},
	{"whenDefined", customs_when_defined, 1},
}

@(private)
customs_open :: proc "contextless" (d: ^Dom) {
	d.def_count, d.building = 0, nil
	d.defs, d.reactions, d.awaited_names = js.UNDEFINED, js.UNDEFINED, js.UNDEFINED
	d.def_places, d.customs = {}, {}
	d.vm.host_due, d.vm.on_host_due = false, reactions_run
	if d.view != nil {
		d.view.is_defined, d.view.has_state, d.view.has_flaw, d.view.defined_user_ptr = is_defined, has_state, has_flaw, d
	}
	d.tracked = js.UNDEFINED
	d.hidden, d.typed, d.player, d.has_fields = js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, false
}

@(private)
customs_mark :: proc "contextless" (d: ^Dom) {
	js.vm_mark(&d.vm, d.defs)
	js.vm_mark(&d.vm, d.reactions)
	js.vm_mark(&d.vm, d.awaited_names)
	js.vm_mark(&d.vm, d.hidden)
	js.vm_mark(&d.vm, d.typed)
	js.vm_mark(&d.vm, d.aimed)
	js.vm_mark(&d.vm, d.player)
	js.vm_mark(&d.vm, d.tracked)
}

// -- Definitions --

// The definition for a name, or 0
@(private)
def_of :: proc "contextless" (d: ^Dom, name: string) -> int {
	if d.def_count == 0 || len(name) > 256 || !has_dash(name) {
		return 0
	}
	hash := checksum.fnv64a(name)
	for at := hash % len(d.def_places); d.def_places[at] != 0; at = (at + 1) % len(d.def_places) {
		def := int(d.def_places[at])
		buffer: [256]u8
		if d.def_hashes[def - 1] == hash && def_name(d, def, buffer[:]) == name {
			return def
		}
	}
	return 0
}

@(private)
def_part :: proc "contextless" (d: ^Dom, def: int, part: Def) -> Value {
	return (^js.Array)(js.as_object(d.defs)).items[(def - 1) * DEF_VALUES + int(part)]
}

@(private)
def_name :: proc "contextless" (d: ^Dom, def: int, buffer: []u8) -> string {
	return js.string_text(js.as_string(def_part(d, def, .Name)), buffer)
}

@(private)
def_by_maker :: proc "contextless" (d: ^Dom, maker: Value) -> int {
	spend(d, d.def_count / 16)
	for def in 1 ..= d.def_count {
		if def_part(d, def, .Maker) == maker {
			return def
		}
	}
	return 0
}

@(private)
has_dash :: proc "contextless" (name: string) -> bool {
	for i in 0 ..< len(name) {
		if name[i] == '-' {
			return true
		}
	}
	return false
}

// https://html.spec.whatwg.org/multipage/custom-elements.html#valid-custom-element-name
@(private)
is_custom_name :: proc "contextless" (name: string) -> bool {
	switch name {
	case "annotation-xml", "color-profile", "font-face", "font-face-src", "font-face-uri", "font-face-format", "font-face-name", "missing-glyph":
		return false
	}
	if name == "" || name[0] < 'a' || name[0] > 'z' || !has_dash(name) || !is_element_name(name) {
		return false
	}
	for c in transmute([]u8)name {
		if c >= 'A' && c <= 'Z' {
			return false
		}
	}
	return true
}

// https://html.spec.whatwg.org/multipage/custom-elements.html#dom-customelementregistry-define
@(private)
customs_define :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d := of(vm)
	s := arg_string(vm, args, 0) or_return
	maker := args[1]
	if !js.is_constructor(maker) {
		return js.UNDEFINED, js.throw_type(vm, "The class of an element has to be a constructor")
	}
	buffer: [256]u8
	name, fits := name_take(s, &buffer, false)
	if !fits || !is_custom_name(name) {
		return js.UNDEFINED, throw_dom(d, .Syntax, "This is no valid name for a custom element")
	}
	parts: [DEF_VALUES]Value = js.UNDEFINED
	parts[Def.Name], parts[Def.Maker] = js.string_value(s), maker
	proto := js.keep(vm, js.get(vm, maker, js.key_of(vm, "prototype") or_return) or_return)
	if !js.is_object(proto) {
		return js.UNDEFINED, js.throw_type(vm, "The prototype of the class has to be an object")
	}
	CALLBACKS :: [4]string{"connectedCallback", "disconnectedCallback", "adoptedCallback", "attributeChangedCallback"}
	for called, i in CALLBACKS {
		f := js.keep(vm, js.get(vm, proto, js.key_of(vm, called) or_return) or_return)
		if f != js.UNDEFINED && !js.is_callable(f) {
			return js.UNDEFINED, js.throw_type(vm, "The callbacks of a custom element have to be functions")
		}
		parts[int(Def.Connected) + i] = f
	}
	if parts[Def.Changed] != js.UNDEFINED {
		if v := js.keep(vm, js.get(vm, maker, js.key_of(vm, "observedAttributes") or_return) or_return); v != js.UNDEFINED {
			from := js.list_from(vm, v) or_return
			js.keep(vm, js.object_value(from))
			names := js.array_new(vm)
			(names != nil) or_return
			parts[Def.Observed] = js.keep(vm, js.object_value(names))
			for i := u32(0); i < from.count; i += 1 {
				js.array_push(vm, names, js.string_value(js.to_string(vm, from.items[i]) or_return)) or_return
			}
		}
	}
	if v := js.keep(vm, js.get(vm, maker, js.key_of(vm, "disabledFeatures") or_return) or_return); v != js.UNDEFINED {
		from := js.list_from(vm, v) or_return
		js.keep(vm, js.object_value(from))
		for i := u32(0); i < from.count; i += 1 {
			feature: [16]u8
			text := js.to_string(vm, from.items[i]) or_return
			if js.string_bytes(text) <= len(feature) {
				switch js.string_text(text, feature[:]) {
				case "internals": parts[Def.No_Internals] = js.TRUE
				case "shadow":    parts[Def.No_Shadow] = js.TRUE
				}
			}
		}
	}
	if js.to_boolean(js.get(vm, maker, js.key_of(vm, "formAssociated") or_return) or_return) {
		parts[Def.Is_Field] = js.TRUE
		for called, i in ([3]string{"formAssociatedCallback", "formResetCallback", "formDisabledCallback"}) {
			f := js.keep(vm, js.get(vm, proto, js.key_of(vm, called) or_return) or_return)
			if f != js.UNDEFINED && !js.is_callable(f) {
				return js.UNDEFINED, js.throw_type(vm, "The callbacks of a custom element have to be functions")
			}
			parts[int(Def.Form_Told) + i] = f
		}
	}
	// Only now, as the getters of the class can define others.
	if def_of(d, name) != 0 {
		return js.UNDEFINED, throw_dom(d, .Not_Supported, "This name has a class already")
	}
	if def_by_maker(d, maker) != 0 {
		return js.UNDEFINED, throw_dom(d, .Not_Supported, "This class has a name already")
	}
	if d.def_count == DEFS_MOST {
		return js.UNDEFINED, throw_dom(d, .Not_Supported, "There are too many custom elements")
	}
	list := list_at(vm, &d.defs)
	(list != nil) or_return
	js.array_push_all(vm, list, ..parts[:]) or_return
	hash := checksum.fnv64a(name)
	d.def_hashes[d.def_count] = hash
	d.def_count += 1
	d.has_fields |= parts[Def.Is_Field] == js.TRUE
	at := hash % len(d.def_places)
	for d.def_places[at] != 0 {
		at = (at + 1) % len(d.def_places)
	}
	d.def_places[at] = u16(d.def_count)
	customs_note(d, html.ROOT, .Upgrade)
	if d.awaited_names == js.UNDEFINED {
		return js.UNDEFINED, true
	}
	waits := (^js.Array)(js.as_object(d.awaited_names))
	for i := 0; i < int(waits.count); i += 2 {
		if js.strict_equal(vm, waits.items[i], parts[Def.Name]) {
			promise := js.keep(vm, waits.items[i + 1])
			copy(waits.items[i:waits.count], waits.items[i + 2:waits.count])
			waits.count -= 2
			waits.length = waits.count
			js.promise_resolve(vm, (^js.Promise)(js.as_object(promise)), maker) or_return
			break
		}
	}
	return js.UNDEFINED, true
}

@(private)
customs_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d := of(vm)
	buffer: [256]u8
	name, fits := name_take(arg_string(vm, args, 0) or_return, &buffer, false)
	def := def_of(d, name) if fits else 0
	return def_part(d, def, .Maker) if def != 0 else js.UNDEFINED, true
}

@(private)
customs_get_name :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	def := def_by_maker(of(vm), args[0])
	return def_part(of(vm), def, .Name) if def != 0 else js.NULL, true
}

// https://html.spec.whatwg.org/multipage/custom-elements.html#dom-customelementregistry-whendefined
@(private)
customs_when_defined :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	need(vm, args, 1) or_return
	s := arg_string(vm, args, 0) or_return
	buffer: [256]u8
	name, fits := name_take(s, &buffer, false)
	if !fits || !is_custom_name(name) {
		return promised(vm, js.UNDEFINED, throw_dom(d, .Syntax, "This is no valid name for a custom element"))
	}
	if def := def_of(d, name); def != 0 {
		return promised(vm, def_part(d, def, .Maker), true)
	}
	list := list_at(vm, &d.awaited_names)
	(list != nil) or_return
	spend(d, int(list.count) / 8)
	for i := 0; i < int(list.count); i += 2 {
		if js.strict_equal(vm, list.items[i], js.string_value(s)) {
			return list.items[i + 1], true
		}
	}
	p := js.promise_pending(vm)
	(p != nil) or_return
	js.keep(vm, js.object_value(p))
	js.array_push_all(vm, list, js.string_value(s), js.object_value(p)) or_return
	return js.object_value(p), true
}

@(private)
customs_upgrade :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	customs_note(of(vm), arg_node(vm, args, 0) or_return, .Upgrade)
	return js.UNDEFINED, true
}

// -- Elements --

// The definition of an element that its constructor has made. 0 for all others
@(private)
custom_of :: proc "contextless" (d: ^Dom, id: Id) -> int {
	c := d.customs[id]
	return int(c.def) if c.def != BROKEN && c.serial == doc(d).nodes[id].serial else 0
}

@(private)
custom_set :: proc "contextless" (d: ^Dom, id: Id, def: int) {
	d.customs[id] = {u16(def), doc(d).nodes[id].serial}
	if def != BROKEN && def_part(d, def, .Is_Field) == js.TRUE {
		doc(d).nodes[id].marks += {.Field}
		d.version += 1 // it is in lists of controls now
	}
	if def != BROKEN && is_in_page(d, id) {
		page.defined_changed(d.view, id)
	}
}

// The definition that an element still has to get, or 0
@(private)
def_for :: proc "contextless" (d: ^Dom, id: Id) -> int {
	n := &doc(d).nodes[id]
	if n.kind != .Element || n.tag != .Unknown || n.space != .None {
		return 0
	}
	if c := d.customs[id]; c.def != 0 && c.serial == n.serial {
		return 0
	}
	return def_of(d, html.name_of(doc(d), id))
}

// For lib:web/page
@(private)
is_defined :: proc "contextless" (user_ptr: rawptr, id: Id) -> bool {
	d := (^Dom)(user_ptr)
	n := &doc(d).nodes[id]
	return n.tag != .Unknown || n.space != .None || custom_of(d, id) != 0 || !is_custom_name(html.name_of(doc(d), id))
}

// Notes for all elements in `top` what happened to it. Those that have a definition by now get it with .Upgrade and
// .Connected, but not if `upgrades` is false, as in a document that is not that of the page. No script runs in here.
@(private)
customs_note :: proc "contextless" (d: ^Dom, top: Id, what: Reaction, upgrades := true, from := js.UNDEFINED, to := js.UNDEFINED) {
	if d.def_count == 0 || d.ended != .None {
		return
	}
	was := d.is_changing
	d.is_changing = true
	defer d.is_changing = was
	doc := doc(d)
	for at := top; at != 0; at = html.all_following(doc, at, top) {
		spend(d, 1)
		if doc.nodes[at].tag != .Unknown {
			continue
		}
		if custom_of(d, at) != 0 {
			if what != .Upgrade && what != .Field {
				reaction_note(d, what, at, from, to)
			}
			if what != .Upgrade && .Field in doc.nodes[at].marks {
				reaction_note(d, .Field, at)
			}
		} else if upgrades && what != .Disconnected && what != .Field && def_for(d, at) != 0 {
			reaction_note(d, .Upgrade, at)
		}
	}
}

// Whether there can be elements with a class in another document than that of the page, so that somebody has to look
@(private)
customs_roam :: #force_inline proc "contextless" (d: ^Dom) -> bool {
	return d.has_documents && d.def_count > 0
}

// Notes that all in `top` belonged to the document `from`, and now to `to`. https://dom.spec.whatwg.org/#concept-node-adopt
@(private)
customs_adopted :: proc "contextless" (d: ^Dom, top, from, to: Id) {
	if from == to || d.ended != .None {
		return
	}
	was := d.is_changing
	d.is_changing = true
	defer d.is_changing = was
	vm := &d.vm
	mark := vm.temps_count
	defer vm.temps_count = mark
	old, new: Value
	ok: bool
	if old, ok = wrap(d, from); !ok {
		return
	}
	js.keep(vm, old)
	if new, ok = wrap(d, to); !ok {
		return
	}
	js.keep(vm, new)
	customs_note(d, top, .Adopted, false, old, new)
}

@(private)
reaction_note :: proc "contextless" (d: ^Dom, what: Reaction, id: Id, name := js.UNDEFINED, old := js.UNDEFINED, new := js.UNDEFINED, space := js.NULL) {
	vm := &d.vm
	mark := vm.temps_count
	defer vm.temps_count = mark
	list := list_at(vm, &d.reactions)
	if list == nil {
		return
	}
	if v, ok := wrap(d, id); ok && js.array_push_all(vm, list, js.int_value(i32(what)), v, name, old, new, space) {
		vm.host_due = true
	}
}

// Whether the definition wants to hear of an attribute
@(private)
is_observed :: proc "contextless" (d: ^Dom, def: int, name: string) -> bool {
	list := def_part(d, def, .Observed)
	if list == js.UNDEFINED {
		return false
	}
	names := (^js.Array)(js.as_object(list))
	spend(d, int(names.count) / 8)
	for v in names.items[:names.count] {
		buffer: [256]u8
		if s := js.as_string(v); js.string_bytes(s) <= len(buffer) && js.string_text(s, buffer[:]) == name {
			return true
		}
	}
	return false
}

// `name` is the key of the attribute, and `called` what that means.
@(private)
custom_attr_note :: proc "contextless" (d: ^Dom, id: Id, name: string, called: html.Name, before: string, had: bool) {
	if d.def_count == 0 || d.ended != .None {
		return
	}
	if d.has_fields && (name == "disabled" || name == "form") {
		customs_note(d, id, .Field)
	}
	def := custom_of(d, id)
	if def == 0 || !is_observed(d, def, called.local) {
		return
	}
	was := d.is_changing
	d.is_changing = true
	defer d.is_changing = was
	vm := &d.vm
	mark := vm.temps_count
	defer vm.temps_count = mark
	old, new := js.NULL, js.NULL
	if had {
		old = js.keep(vm, text_value(vm, before) or_else js.NULL)
	}
	if after, has := attr_of(d, id, name); has {
		new = js.keep(vm, text_value(vm, after) or_else js.NULL)
	}
	space := js.keep(vm, text_value(vm, called.space) or_else js.NULL) if called.space != "" else js.NULL
	if v, ok := text_value(vm, called.local); ok {
		reaction_note(d, .Changed, id, js.keep(vm, v), old, new, space)
	}
}

// VM.on_host_due. https://html.spec.whatwg.org/multipage/custom-elements.html#invoke-custom-element-reactions
@(private)
reactions_run :: proc "contextless" (vm: ^VM, user_ptr: rawptr) -> bool {
	d := (^Dom)(user_ptr)
	popovers_settle(d) or_return
	if d.reactions == js.UNDEFINED {
		return true
	}
	outer := vm.temps_count
	defer vm.temps_count = outer
	list := (^js.Array)(js.as_object(js.keep(vm, d.reactions)))
	d.reactions = js.UNDEFINED // what comes from here on is for the natives that the callbacks call
	mark := vm.temps_count
	for i := 0; i + REACTION_VALUES <= int(list.count); i += REACTION_VALUES {
		one := list.items[i:][:REACTION_VALUES]
		if what := Reaction(js.as_int(one[0])); what == .Upgrade {
			element_upgrade(d, one[1]) or_return
		} else {
			react(d, what, one[1], one[2:]) or_return
		}
		vm.temps_count = mark
	}
	return true
}

// Tells an element of one thing. False if the script has to end.
@(private)
react :: proc "contextless" (d: ^Dom, what: Reaction, element: Value, more: []Value) -> bool {
	id, _ := node_in(d, element)
	def := custom_of(d, id) if id != 0 else 0
	if def == 0 {
		return true
	}
	#partial switch what {
	case .Field: return field_react(d, id, element)
	case .Reset: return field_call(d, def, .Reset_Told, element)
	}
	part := Def.Changed
	#partial switch what {
	case .Connected:    part = .Connected
	case .Disconnected: part = .Disconnected
	case .Adopted:      part = .Adopted
	}
	f := def_part(d, def, part)
	if f == js.UNDEFINED {
		return true
	}
	caught: js.Caught
	threw: bool
	if what == .Changed {
		_, caught, threw = js.vm_call_guarded(&d.vm, f, element, more[0], more[1], more[2], more[3]) or_return
	} else if what == .Adopted {
		_, caught, threw = js.vm_call_guarded(&d.vm, f, element, more[0], more[1]) or_return
	} else {
		_, caught, threw = js.vm_call_guarded(&d.vm, f, element) or_return
	}
	return !threw || complain(d, caught)
}

// Runs the constructor for an element that is there already.
// https://html.spec.whatwg.org/multipage/custom-elements.html#upgrades
@(private)
element_upgrade :: proc "contextless" (d: ^Dom, element: Value) -> bool {
	vm := &d.vm
	id, _ := node_in(d, element)
	def := def_for(d, id) if id != 0 else 0
	if def == 0 {
		return true
	}
	custom_set(d, id, BROKEN)
	// It hears of what it has now, whatever its constructor does.
	news := js.array_new(vm)
	(news != nil) or_return
	js.keep(vm, js.object_value(news))
	mark := vm.temps_count
	for i := 0; i < int(doc(d).nodes[id].attr_count); i += 1 {
		if name := html.attr_name(doc(d), id, i); is_observed(d, def, name.local) {
			called := js.keep(vm, text_value(vm, name.local) or_return)
			space := js.keep(vm, text_value(vm, name.space) or_return) if name.space != "" else js.NULL
			value := js.keep(vm, attr_value_at(d, id, i) or_return)
			js.array_push_all(vm, news, called, js.NULL, value, space) or_return
			vm.temps_count = mark
		}
	}
	was_there := is_in_page(d, id)
	b := Building{d.building, def, element, false}
	d.building = &b
	caught, threw, fine := guarded(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		b := (^Building)(data)
		maker := def_part(d, b.def, .Maker)
		made := js.construct(&d.vm, maker, nil, maker) or_return
		return made == b.element || js.throw_type(&d.vm, "The constructor of a custom element has to return the element")
	}, rawptr(&b))
	d.building = b.before
	fine or_return
	if threw {
		return complain(d, caught)
	}
	custom_set(d, id, def)
	for i := 0; i < int(news.count); i += 4 {
		react(d, .Changed, element, news.items[i:][:4]) or_return
	}
	if was_there {
		react(d, .Connected, element, nil) or_return
	}
	return react(d, .Field, element, nil) if def_part(d, def, .Is_Field) == js.TRUE else true
}

// https://dom.spec.whatwg.org/#concept-create-element, for one that has a class
@(private)
custom_make :: proc "contextless" (d: ^Dom, def: int) -> (result: Value, ok: bool) {
	Making :: struct {
		def:  int,
		made: ^js.Array, // of one, so that the collector sees it
	}
	vm := &d.vm
	m := Making{def, js.array_of(vm, js.UNDEFINED)}
	(m.made != nil) or_return
	js.keep(vm, js.object_value(m.made))
	caught, threw := guarded(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		m := (^Making)(data)
		maker := def_part(d, m.def, .Maker)
		made := js.construct(&d.vm, maker, nil, maker) or_return
		m.made.items[0] = made
		id, is_node := node_in(d, made)
		if !is_node || custom_of(d, id) != m.def {
			return js.throw_type(&d.vm, "The constructor of a custom element has to return the element")
		}
		if n := &doc(d).nodes[id]; n.attr_count > 0 || n.first != 0 || n.parent != 0 {
			return throw_dom(d, .Not_Supported, "A new element must have no attributes, no children and no parent")
		}
		return true
	}, rawptr(&m)) or_return
	if !threw {
		return js.keep(vm, m.made.items[0]), true
	}
	complain(d, caught) or_return
	buffer: [256]u8
	id := element_make(d, def_name(d, def, buffer[:])) or_return
	custom_set(d, id, BROKEN)
	return wrap(d, id)
}

// `super()` in the class of an element. https://html.spec.whatwg.org/multipage/dom.html#html-element-constructors
@(private)
html_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	def := def_by_maker(d, vm.new_target)
	if def == 0 {
		return js.UNDEFINED, js.throw_type(vm, "Illegal constructor")
	}
	for b := d.building; b != nil; b = b.before {
		if b.def != def {
			continue
		}
		if b.is_done {
			return js.UNDEFINED, js.throw_type(vm, "This instance is already constructed")
		}
		b.is_done = true
		js.set_proto(vm, js.as_object(b.element), proto) or_return
		return b.element, true
	}
	buffer: [256]u8
	id := element_make(d, def_name(d, def, buffer[:])) or_return
	result = wrap(d, id) or_return
	js.set_proto(vm, js.as_object(result), proto) or_return
	custom_set(d, id, def)
	return result, true
}
