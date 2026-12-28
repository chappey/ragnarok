#+vet !unused-procedures
package dom

import "lib:web/html"
import "lib:web/js"

// What a script does with the options of a <select>, by itself or by its `options`.
// https://html.spec.whatwg.org/multipage/common-dom-interfaces.html#the-htmloptionscollection-interface

@(private)
OPTIONS_CLASS := js.Host_Class{find = options_find, put = options_put, keys = list_keys, trace = record_trace, names_behind = true}

@(private)
SELECT_METHODS := [?]js.Method {
	{"add", options_add, 1}, {"checkValidity", control_check_native, 0}, {"item", select_item, 1}, {"namedItem", select_named_item, 1},
	{"remove", select_remove, 0}, {"reportValidity", control_report_native, 0}, {"setCustomValidity", control_set_custom, 1},
}
@(private)
OPTIONS_METHODS := [?]js.Method{{"add", options_add, 1}, {"remove", options_remove, 1}}
@(private)
OPTIONS_ROWS := [?]js.Accessor_Row{{"length", list_get_length, options_set_length, 0}, {"selectedIndex", options_get_index, options_set_index, 0}}

// `this` is a <select>, or what its `options` gives.
@(private = "file")
this_select :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, list: Id, ok: bool) {
	d = of(vm)
	is_node: bool
	if list, is_node = node_in(d, this); !is_node {
		h: ^js.Host
		d, h = this_record(vm, this, .List) or_return
		list, _ = node_in(d, slot(h, L_ROOT)^)
	}
	if list == 0 || doc(d).nodes[list].tag != .Select {
		return d, 0, js.throw_type(vm, "Illegal invocation")
	}
	return d, list, true
}

@(private = "file")
option_at :: proc "contextless" (d: ^Dom, list: Id, index: int) -> (at: Id) {
	if index < 0 {
		return
	}
	at = option_next(d, list, 0)
	for i := 0; at != 0 && i < index; i += 1 {
		at = option_next(d, list, at)
	}
	return
}

// https://html.spec.whatwg.org/multipage/common-dom-interfaces.html#dom-htmloptionscollection-add
@(private = "file")
options_add :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, list := this_select(vm, this) or_return
	id := arg_node(vm, args, 0) or_return
	if n := &doc(d).nodes[id]; n.space != .None || n.tag != .Option && n.tag != .Optgroup {
		return js.UNDEFINED, js.throw_type(vm, "Only an <option> or <optgroup> can be added")
	}
	next := Id(0)
	if before := js.arg(args, 1); !js.is_nullish(before) {
		is_node: bool
		if next, is_node = node_in(d, before); is_node {
			at := next
			for at != 0 && at != list {
				at = doc(d).nodes[at].parent
			}
			if at == 0 || next == list {
				return js.UNDEFINED, throw_dom(d, .Not_Found, "What it should stand before is not in this <select>")
			}
		} else {
			next = option_at(d, list, int(js.to_int32(vm, before) or_return))
		}
	}
	if next == id {
		return js.UNDEFINED, true
	}
	return js.UNDEFINED, insert(d, id, doc(d).nodes[next].parent if next != 0 else list, next)
}

@(private = "file")
options_remove :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, list := this_select(vm, this) or_return
	if at := option_at(d, list, int(js.to_int32(vm, args[0]) or_return)); at != 0 {
		take_out(d, at)
	}
	return js.UNDEFINED, true
}

// Without a number it is the <select> itself that goes, as with other elements.
// https://html.spec.whatwg.org/multipage/form-elements.html#dom-select-remove
@(private = "file")
select_remove :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if len(args) == 0 {
		return node_remove(vm, this, args)
	}
	return options_remove(vm, this, args)
}

@(private = "file")
select_item :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_select(vm, this) or_return
	return list_get_item(vm, js.keep(vm, list_of(d, this, .Options) or_return), args)
}

@(private = "file")
select_named_item :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_select(vm, this) or_return
	return list_named_item(vm, js.keep(vm, list_of(d, this, .Options) or_return), args)
}

// (Trade-off: a list as it is now, and not one that goes along with the choice.)
@(private)
select_get_chosen :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, list := this_select(vm, this) or_return
	found := js.array_new(vm)
	(found != nil) or_return
	js.keep(vm, js.object_value(found))
	if chosen := choice_of(d, list); chosen != 0 {
		js.array_push(vm, found, wrap(d, chosen) or_return) or_return
	}
	return list_of(d, this, .Static, js.object_value(found))
}

// Takes some away from the end, or adds empty ones.
// https://html.spec.whatwg.org/multipage/common-dom-interfaces.html#dom-htmloptionscollection-length
@(private)
options_set_length :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, list := this_select(vm, this) or_return
	return js.UNDEFINED, options_count(d, list, arg_count(vm, args, 0) or_return)
}

@(private = "file")
options_count :: proc "contextless" (d: ^Dom, list: Id, wanted: int) -> bool {
	count := 0
	for at := option_next(d, list, 0); at != 0; {
		next := option_next(d, list, at)
		if count >= wanted {
			take_out(d, at)
		}
		count += 1
		at = next
	}
	if wanted > 100_000 { // https://html.spec.whatwg.org/multipage/common-dom-interfaces.html#dom-htmloptionscollection-length
		return true
	}
	for ; count < wanted; count += 1 {
		js.burn(&d.vm, 16) or_return
		insert(d, element_make(d, "option") or_return, list, 0) or_return
	}
	return true
}

@(private = "file")
options_get_index :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, list := this_select(vm, this) or_return
	return js.int_value(i32(option_index(d, list, choice_of(d, list)))), true
}

@(private = "file")
options_set_index :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, list := this_select(vm, this) or_return
	act(d, list, {act = .Choice, other = option_at(d, list, int(js.to_int32(vm, js.arg(args, 0)) or_return))})
	return js.UNDEFINED, true
}

@(private = "file")
options_find :: proc "contextless" (vm: ^VM, h: ^js.Host, key: Value) -> (value: Value, flags: js.Property_Flags, has, ok: bool) {
	value, flags, has, ok = list_find(vm, h, key)
	if js.is_int(key) {
		flags += {.Writable}
	}
	return
}

// https://html.spec.whatwg.org/multipage/common-dom-interfaces.html#dom-htmloptionscollection-setter
@(private = "file")
options_put :: proc "contextless" (vm: ^VM, h: ^js.Host, key, value: Value) -> (taken, ok: bool) {
	if !js.is_int(key) {
		return false, true
	}
	d, list := this_select(vm, js.object_value(h)) or_return
	index := int(js.as_int(key))
	if js.is_nullish(value) {
		if at := option_at(d, list, index); at != 0 {
			take_out(d, at)
		}
		return true, true
	}
	id, is_node := node_in(d, value)
	if !is_node || doc(d).nodes[id].tag != .Option || doc(d).nodes[id].space != html.Space.None {
		return false, js.throw_type(vm, "This is not an <option>")
	}
	if index > 100_000 {
		return true, true
	}
	old := option_at(d, list, index)
	if old == id {
		return true, true
	}
	if old == 0 {
		options_count(d, list, max(index, 0)) or_return
		return true, insert(d, id, list, 0)
	}
	insert(d, id, doc(d).nodes[old].parent, old) or_return
	take_out(d, old)
	return true, true
}
