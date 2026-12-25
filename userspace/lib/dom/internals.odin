#+vet !unused-procedures
package dom

import "lib:html"
import "lib:js"
import "lib:page"

/*
What the class of an element has for itself: `ElementInternals`. With it, an element of a script can be a control of a form,
and have states that styles ask for with `:state()`. https://html.spec.whatwg.org/multipage/custom-elements.html#element-internals

All of it is one record, which the object of the element holds where no script sees it, so both go together.

A control hears of its form and of `disabled` when the native that changed them is over, and once if they changed several
times in it.

Left out: files in what an element holds, what the browser would bring back later (`formStateRestoreCallback`), and what
`setValidity` says about `:valid`. The ARIA properties can be set, and nothing reads them.
*/

// Of the record of an element
@(private)
I_ELEMENT, I_GIVEN, I_HOLDS, I_FLAWS, I_MESSAGE, I_VALIDITY, I_STATES, I_FORM, I_OFF :: 0, 1, 2, 3, 4, 5, 6, 7, 8

@(private)
FLAWS := [?]string {
	"valueMissing", "typeMismatch", "patternMismatch", "tooLong", "tooShort", "rangeUnderflow", "rangeOverflow", "stepMismatch", "badInput",
	"customError",
}

@(private)
Internals_Get :: enum i32 {
	Root, Form, Labels, States, Validity, Message, Will,
}

@(private)
INTERNALS_METHODS := [?]js.Method {
	{"checkValidity", internals_check, 0}, {"reportValidity", internals_report, 0}, {"setFormValue", internals_set_value, 1},
	{"setValidity", internals_set_validity, 0},
}
@(private)
INTERNALS_ROWS := [?]js.Accessor_Row {
	{"form", internals_get, nil, i32(Internals_Get.Form)}, {"labels", internals_get, nil, i32(Internals_Get.Labels)},
	{"shadowRoot", internals_get, nil, i32(Internals_Get.Root)}, {"states", internals_get, nil, i32(Internals_Get.States)},
	{"validationMessage", internals_get, nil, i32(Internals_Get.Message)}, {"validity", internals_get, nil, i32(Internals_Get.Validity)},
	{"willValidate", internals_get, nil, i32(Internals_Get.Will)},
}
@(private)
VALIDITY_ROWS := [?]js.Accessor_Row {
	{"valueMissing", validity_get, nil, 0}, {"typeMismatch", validity_get, nil, 1}, {"patternMismatch", validity_get, nil, 2},
	{"tooLong", validity_get, nil, 3}, {"tooShort", validity_get, nil, 4}, {"rangeUnderflow", validity_get, nil, 5},
	{"rangeOverflow", validity_get, nil, 6}, {"stepMismatch", validity_get, nil, 7}, {"badInput", validity_get, nil, 8},
	{"customError", validity_get, nil, 9}, {"valid", validity_get, nil, -1},
}
@(private)
STATES_METHODS := [?]js.Method {
	{"add", states_add, 1}, {"clear", states_clear, 0}, {"delete", states_delete, 1}, {"entries", states_entries, 0}, {"forEach", states_each, 1},
	{"has", states_has, 1}, {"keys", states_values, 0}, {"values", states_values, 0},
}
@(private)
STATES_ROWS := [?]js.Accessor_Row{{"size", states_size, nil, 0}}

// The definition of an element whose constructor has made it, or is about to
@(private = "file")
def_now :: proc "contextless" (d: ^Dom, id: Id) -> int {
	if def := custom_of(d, id); def != 0 {
		return def
	}
	for b := d.building; b != nil; b = b.before {
		if one, is_node := node_in(d, b.element); is_node && one == id && b.is_done {
			return b.def
		}
	}
	return 0
}

@(private = "file")
record_find :: proc "contextless" (d: ^Dom, id: Id) -> ^js.Host {
	h := d.wrappers[id]
	if h == nil || d.hidden == js.UNDEFINED {
		return nil
	}
	v := js.hidden_get(h, d.hidden)
	record, _ := js.as_host(v)
	return record
}

@(private = "file")
record_for :: proc "contextless" (d: ^Dom, id: Id) -> (h: ^js.Host, ok: bool) {
	if h = record_find(d, id); h != nil {
		return h, true
	}
	vm := &d.vm
	if d.hidden == js.UNDEFINED {
		d.hidden = js.hidden_name(vm) or_return
	}
	element := js.keep(vm, wrap(d, id) or_return)
	h = record_new(d, .Element_Internals, .Internals, &RECORD_CLASS, element, js.FALSE, js.UNDEFINED, js.int_value(0), vm.names[.Empty], js.UNDEFINED,
		js.UNDEFINED, js.NULL, js.FALSE) or_return
	js.keep(vm, js.object_value(h))
	holder, _ := js.as_host(element)
	return h, js.hidden_set(vm, holder, d.hidden, js.object_value(h))
}

// https://html.spec.whatwg.org/multipage/custom-elements.html#dom-attachinternals
@(private)
element_attach_internals :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	def := def_now(d, id)
	if def == 0 {
		return js.UNDEFINED, throw_dom(d, .Not_Supported, "Only an element that a script has a class for has internals")
	}
	if def_part(d, def, .No_Internals) == js.TRUE {
		return js.UNDEFINED, throw_dom(d, .Not_Supported, "The class of this element does not want internals")
	}
	h := record_for(d, id) or_return
	if slot(h, I_GIVEN)^ == js.TRUE {
		return js.UNDEFINED, throw_dom(d, .Not_Supported, "The internals of this element were given away already")
	}
	slot(h, I_GIVEN)^ = js.TRUE
	return js.object_value(h), true
}

@(private = "file")
this_internals :: proc "contextless" (vm: ^VM, this: Value, is_field: bool) -> (d: ^Dom, h: ^js.Host, id: Id, ok: bool) {
	d, h = this_record(vm, this, .Internals) or_return
	id, _ = node_in(d, slot(h, I_ELEMENT)^)
	if is_field {
		if def := def_now(d, id); def == 0 || def_part(d, def, .Is_Field) != js.TRUE {
			return d, h, id, throw_dom(d, .Not_Supported, "This element is no control of a form")
		}
	}
	return d, h, id, true
}

@(private)
internals_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Internals_Get(js.as_int(vm.callee.data[0]))
	d, h, id := this_internals(vm, this, what != .Root && what != .States) or_return
	switch what {
	case .Root: return wrap(d, doc(d).nodes[id].shadow)
	case .Form:
		spend(d, doc(d).node_count)
		return wrap(d, html.form_of(doc(d), id))
	case .Labels:  return list_of(d, slot(h, I_ELEMENT)^, .Labels)
	case .Message: return slot(h, I_MESSAGE)^, true
	case .Will:    return js.bool_value(will_validate(d, id)), true
	case .Validity:
		if slot(h, I_VALIDITY)^ == js.UNDEFINED {
			made := record_new(d, .Validity_State, .Validity, &RECORD_CLASS, js.object_value(h)) or_return
			slot(h, I_VALIDITY)^ = js.object_value(made)
		}
		return slot(h, I_VALIDITY)^, true
	case .States:
		if slot(h, I_STATES)^ == js.UNDEFINED {
			proto := proto_of(d, .Custom_State_Set) or_return
			set := js.own_set_new(vm, proto)
			(set != nil) or_return
			js.keep(vm, js.object_value(set))
			js.hidden_set(vm, set, d.hidden, slot(h, I_ELEMENT)^) or_return
			slot(h, I_STATES)^ = js.object_value(set)
		}
		return slot(h, I_STATES)^, true
	}
	return
}

// -- What it holds --

// https://html.spec.whatwg.org/multipage/custom-elements.html#dom-elementinternals-setformvalue
@(private)
internals_set_value :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h, _ := this_internals(vm, this, true) or_return
	if js.is_nullish(args[0]) {
		slot(h, I_HOLDS)^ = js.UNDEFINED
		return js.UNDEFINED, true
	}
	given, is_host := js.as_host(args[0])
	if is_host && what_of(given) == .Blob {
		return js.UNDEFINED, throw_dom(d, .Not_Supported, "An element cannot hold a file here")
	}
	if !is_host || what_of(given) != .Form {
		s := js.to_string(vm, args[0]) or_return
		js.keep(vm, js.string_value(s))
		text := js.string_utf8(vm, s) or_return
		b := js.vm_new_buffer(vm, len(text) + 1) or_return
		b.bytes[0] = '='
		copy(b.bytes[1:len(text) + 1], text)
		slot(h, I_HOLDS)^ = js.object_value(b)
		return js.UNDEFINED, true
	}
	// The pairs as html.field_encode reads them. They are gone through twice, the first time to know how long they are.
	list := list_in(given)
	mark := vm.temps_count
	b: ^js.Buffer
	for again in 0 ..< 2 {
		count := 1
		for i := 0; i + 1 < int(list.count); i += 2 {
			vm.temps_count = mark + again // `b` is one of them
			if !js.is_string(list.items[i + 1]) {
				continue
			}
			for part in 0 ..< 2 {
				text := js.string_utf8(vm, js.as_string(list.items[i + part])) or_return
				if again == 1 {
					for shift in 0 ..< 4 {
						b.bytes[count + 4 * part + shift] = u8(len(text) >> uint(8 * shift))
					}
				}
			}
			sizes := count
			count += 8
			for part in 0 ..< 2 {
				text := js.string_utf8(vm, js.as_string(list.items[i + part])) or_return
				if again == 1 {
					copy(b.bytes[count:][:len(text)], text)
				}
				count += len(text)
			}
			js.burn(vm, (count - sizes) >> 3) or_return
		}
		vm.temps_count = mark + again
		if again == 0 {
			b = js.vm_new_buffer(vm, count) or_return
			js.keep(vm, js.object_value(b))
			b.bytes[0] = '&'
		}
	}
	slot(h, I_HOLDS)^ = js.object_value(b)
	return js.UNDEFINED, true
}

// What it holds, for html.form_encode. It counts until a script runs.
field_sends :: proc "contextless" (d: ^Dom, id: Id) -> (value: string, ok: bool) {
	h := record_find(d, id)
	if h == nil || slot(h, I_HOLDS)^ == js.UNDEFINED {
		return
	}
	b := (^js.Buffer)(js.as_object(slot(h, I_HOLDS)^))
	return string(b.bytes[:b.length]), true
}

// -- Whether that is right --

// https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#candidate-for-constraint-validation
@(private)
will_validate :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	for up := doc(d).nodes[id].parent; up != 0; up = doc(d).nodes[up].parent {
		if doc(d).nodes[up].tag == .Datalist {
			return false
		}
	}
	return !html.is_disabled(doc(d), id) && !has_attr(d, id, "readonly")
}

@(private)
validity_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	which := js.as_int(vm.callee.data[0])
	_, v := this_record(vm, this, .Validity) or_return
	h, _ := js.as_host(slot(v, 0)^)
	flaws := u32(js.as_int(slot(h, I_FLAWS)^))
	return js.bool_value(flaws == 0 if which < 0 else flaws >> u32(which) & 1 == 1), true
}

// https://html.spec.whatwg.org/multipage/custom-elements.html#dom-elementinternals-setvalidity
@(private)
internals_set_validity :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h, id := this_internals(vm, this, true) or_return
	flaws := u32(0)
	if given := js.arg(args, 0); js.is_object(given) {
		for name, i in FLAWS {
			if js.to_boolean(option_get(vm, given, name) or_return) {
				flaws |= 1 << u32(i)
			}
		}
	} else if !js.is_nullish(given) {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not an object")
	}
	message := js.as_string(vm.names[.Empty])
	if v := js.arg(args, 1); v != js.UNDEFINED {
		message = js.to_string(vm, v) or_return
		js.keep(vm, js.string_value(message))
	}
	if flaws != 0 && message.length == 0 {
		return js.UNDEFINED, js.throw_type(vm, "What is wrong has to have a message")
	}
	if v := js.arg(args, 2); v != js.UNDEFINED {
		anchor, is_node := node_in(d, v)
		if !is_node || doc(d).nodes[anchor].kind != .Element {
			return js.UNDEFINED, js.throw_type(vm, "Argument 3 is not an element")
		}
		at := anchor
		for at != 0 && at != id {
			up := above(doc(d), at)
			spend(d, 1)
			at = up
		}
		if at == 0 {
			return js.UNDEFINED, throw_dom(d, .Not_Found, "Argument 3 is not in this element")
		}
	}
	slot(h, I_FLAWS)^ = js.int_value(i32(flaws))
	slot(h, I_MESSAGE)^ = js.string_value(message) if flaws != 0 else vm.names[.Empty]
	return js.UNDEFINED, true
}

// https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#check-validity-steps
@(private = "file")
is_right :: proc "contextless" (vm: ^VM, this: Value, says: bool) -> (result: Value, ok: bool) {
	d, h, id := this_internals(vm, this, true) or_return
	if js.as_int(slot(h, I_FLAWS)^) == 0 || !will_validate(d, id) {
		return js.TRUE, true
	}
	type := text_value(vm, "invalid") or_return
	js.keep(vm, type)
	e := event_make(d, .Event, type, {.Ready, .Trusted, .Cancelable}) or_return
	element, _ := js.as_host(slot(h, I_ELEMENT)^)
	is_fine := dispatch(d, element, e) or_return
	if is_fine && says {
		id, _ = node_in(d, slot(h, I_ELEMENT)^)
		act(d, id, {act = .Report, text = js.string_utf8(vm, js.as_string(slot(h, I_MESSAGE)^)) or_return})
	}
	return js.FALSE, true
}

@(private)
internals_check :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return is_right(vm, this, false)
}

@(private)
internals_report :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return is_right(vm, this, true)
}

// -- What a control is told --

// Its form or whether it is disabled may be another than when it was told last.
@(private)
field_react :: proc "contextless" (d: ^Dom, id: Id, element: Value) -> bool {
	vm := &d.vm
	def := custom_of(d, id)
	h := record_for(d, id) or_return
	js.keep(vm, js.object_value(h))
	spend(d, doc(d).node_count)
	form := js.keep(vm, wrap(d, html.form_of(doc(d), id)) or_return)
	is_off := js.bool_value(html.is_disabled(doc(d), id))
	was_form, was_off := slot(h, I_FORM)^, slot(h, I_OFF)^
	slot(h, I_FORM)^, slot(h, I_OFF)^ = form, is_off
	if form != was_form {
		field_call(d, def, .Form_Told, element, form) or_return
	}
	if is_off != was_off {
		field_call(d, def, .Off_Told, element, is_off) or_return
	}
	return true
}

@(private)
field_call :: proc "contextless" (d: ^Dom, def: int, part: Def, element: Value, more: ..Value) -> bool {
	f := def_part(d, def, part)
	if f == js.UNDEFINED {
		return true
	}
	_, caught, threw := js.vm_call_guarded(&d.vm, f, element, ..more) or_return
	return !threw || complain(d, caught)
}

// A form was reset, so its controls of scripts have to do that too.
@(private)
fields_reset :: proc "contextless" (d: ^Dom, form: Id) {
	if !d.has_fields {
		return
	}
	spend(d, doc(d).node_count)
	for at := html.ROOT; at != 0; at = html.all_following(doc(d), at) {
		if .Field in doc(d).nodes[at].marks {
			spend(d, doc(d).node_count)
			if html.form_of(doc(d), at) == form {
				reaction_note(d, .Reset, at)
			}
		}
	}
}

// Tells a page that a form is about to be reset. False if the page does not want that. Then `reset_over` is for after it.
reset_send :: proc "contextless" (d: ^Dom, form: Id) -> (is_fine: bool) {
	return event_send(d, form, "reset", {.Bubbles, .Cancelable})
}

reset_over :: proc "contextless" (d: ^Dom, form: Id) {
	if !d.has_fields || form == 0 {
		return
	}
	form := form
	caught, threw, ok := guarded(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		fields_reset(d, (^Id)(data)^)
		return true
	}, rawptr(&form))
	if ok && threw {
		complain(d, caught)
	}
}

// -- States --

@(private = "file")
this_states :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, set: ^js.Object, id: Id, ok: bool) {
	d = of(vm)
	is_set: bool
	set, is_set = js.own_set_in(this)
	if is_set && d.hidden != js.UNDEFINED {
		id, ok = node_in(d, js.hidden_get(set, d.hidden))
	}
	return d, set, id, ok || js.throw_type(vm, "Illegal invocation")
}

@(private = "file")
states_told :: proc "contextless" (d: ^Dom, id: Id) {
	if is_in_page(d, id) {
		work := d.view.c.work
		page.custom_state_changed(d.view, id)
		spend(d, d.view.c.work - work)
	}
	d.version += 1
}

@(private = "file")
state_arg :: proc "contextless" (vm: ^VM, args: []Value) -> (v: Value, ok: bool) {
	need(vm, args, 1) or_return
	s := js.to_string(vm, args[0]) or_return
	return js.keep(vm, js.string_value(s)), true
}

@(private)
states_add :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, set, id := this_states(vm, this) or_return
	name := state_arg(vm, args) or_return
	if !(js.own_set_has(vm, set, name) or_return) {
		js.own_set_add(vm, set, name) or_return
		states_told(d, id)
	}
	return this, true
}

@(private)
states_delete :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, set, id := this_states(vm, this) or_return
	had := js.own_set_remove(vm, set, state_arg(vm, args) or_return) or_return
	if had {
		states_told(d, id)
	}
	return js.bool_value(had), true
}

@(private)
states_clear :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, set, id := this_states(vm, this) or_return
	if js.own_set_count(set) > 0 {
		js.own_set_clear(vm, set)
		states_told(d, id)
	}
	return js.UNDEFINED, true
}

@(private)
states_has :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, set, _ := this_states(vm, this) or_return
	has := js.own_set_has(vm, set, state_arg(vm, args) or_return) or_return
	return js.bool_value(has), true
}

@(private)
states_size :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, set, _ := this_states(vm, this) or_return
	return js.int_value(i32(js.own_set_count(set))), true
}

@(private)
states_values :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, set, _ := this_states(vm, this) or_return
	return js.own_set_iterate(vm, set, false)
}

@(private)
states_entries :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, set, _ := this_states(vm, this) or_return
	return js.own_set_iterate(vm, set, true)
}

@(private)
states_each :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, set, _ := this_states(vm, this) or_return
	f := js.arg(args, 0)
	if !js.is_callable(f) {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a function")
	}
	index, order: u32
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		js.burn(vm, 1) or_return
		v := js.own_set_next(vm, set, &index, &order) or_break
		js.call(vm, f, js.arg(args, 1), v, v, this) or_return
	}
	return js.UNDEFINED, true
}

// For lib:page, while it goes through the styles
@(private)
has_state :: proc "contextless" (user_ptr: rawptr, id: Id, name: string) -> bool {
	d := (^Dom)(user_ptr)
	h := record_find(d, id)
	if h == nil || slot(h, I_STATES)^ == js.UNDEFINED {
		return false
	}
	set := js.as_object(slot(h, I_STATES)^)
	index, order: u32
	for {
		v := js.own_set_next(&d.vm, set, &index, &order) or_break
		buffer: [256]u8
		if s := js.as_string(v); js.string_bytes(s) <= len(buffer) && js.string_text(s, buffer[:]) == name {
			return true
		}
	}
	return false
}
