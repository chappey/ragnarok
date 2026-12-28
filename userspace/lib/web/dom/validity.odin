#+vet !unused-procedures
package dom

import "lib:web/html"
import "lib:web/js"
import "lib:web/page"

/*
What scripts and styles hear about whether a control holds what can be sent. lib:web/html decides it (valid.odin), and here are
the message that a script gives to one, `pattern`, and what an element of a script says about itself.
https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#the-constraint-validation-api
*/

@(private)
FLAWS := [?]string { // as html.Flaw
	"valueMissing", "typeMismatch", "patternMismatch", "tooLong", "tooShort", "rangeUnderflow", "rangeOverflow", "stepMismatch", "badInput",
	"customError",
}
#assert(len(FLAWS) == len(html.Flaw))

@(private)
VALIDITY_ROWS := [?]js.Accessor_Row {
	{"valueMissing", validity_get, nil, 0}, {"typeMismatch", validity_get, nil, 1}, {"patternMismatch", validity_get, nil, 2},
	{"tooLong", validity_get, nil, 3}, {"tooShort", validity_get, nil, 4}, {"rangeUnderflow", validity_get, nil, 5},
	{"rangeOverflow", validity_get, nil, 6}, {"stepMismatch", validity_get, nil, 7}, {"badInput", validity_get, nil, 8},
	{"customError", validity_get, nil, 9}, {"valid", validity_get, nil, -1},
}

// Of all controls
@(private)
CHECK_ROWS := [?]js.Accessor_Row{{"validationMessage", check_get, nil, 0}, {"validity", check_get, nil, 1}, {"willValidate", check_get, nil, 2}}
@(private)
CHECK_METHODS := [?]js.Method{{"checkValidity", control_check_native, 0}, {"reportValidity", control_report_native, 0}, {"setCustomValidity", control_set_custom, 1}}

// What is wrong with a control, whether or not anybody looks at that.
@(private)
flaws_now :: proc "contextless" (d: ^Dom, id: Id) -> (flaws: html.Flaws, ok: bool) {
	vm := &d.vm
	h := record_find(d, id)
	if h != nil {
		flaws = transmute(html.Flaws)u32(js.as_int(slot(h, I_FLAWS)^))
	}
	kind := html.control_of(doc(d), id)
	if kind == .None || kind == .Custom {
		return flaws, true
	}
	spend(d, doc(d).node_count if kind == .Radio else 16)
	held :: proc "contextless" (user_ptr: rawptr, id: Id) -> (value: string, ok: bool) {
		return holds((^Dom)(user_ptr), id)
	}
	found, pattern := html.flaws_of(doc(d), id, held, d)
	flaws += found
	if pattern != "" {
		mark := vm.temps_count
		text, _ := holds(d, id)
		held_text := js.keep(vm, text_value(vm, text) or_return) // before `pattern`, as that stands in the tree, which stays
		wanted := js.keep(vm, text_value(vm, pattern) or_return)
		if !(js.vm_fits(vm, js.as_string(wanted), js.as_string(held_text)) or_return) {
			flaws += {.Pattern}
		}
		vm.temps_count = mark
	}
	return flaws, true
}

@(private)
flaw_message :: proc "contextless" (d: ^Dom, id: Id, flaws: html.Flaws) -> (v: Value, ok: bool) {
	if flaws == {} {
		return d.vm.names[.Empty], true
	}
	if h := record_find(d, id); h != nil && slot(h, I_FLAWS)^ != js.int_value(0) {
		return slot(h, I_MESSAGE)^, true
	}
	return text_value(&d.vm, html.flaw_text(doc(d), id, flaws))
}

// What a script gave to it is another one.
@(private)
flaws_told :: proc "contextless" (d: ^Dom, id: Id) {
	if is_in_page(d, id) {
		work := d.view.c.work
		page.validity_changed(d.view, id)
		spend(d, d.view.c.work - work)
	}
	d.version += 1
}

// For lib:web/page: whether a script says that something is wrong with it
@(private)
has_flaw :: proc "contextless" (user_ptr: rawptr, id: Id) -> bool {
	h := record_find((^Dom)(user_ptr), id)
	return h != nil && slot(h, I_FLAWS)^ != js.int_value(0)
}

@(private)
validity_of :: proc "contextless" (d: ^Dom, id: Id) -> (v: Value, ok: bool) {
	h := record_for(d, id) or_return
	if slot(h, I_VALIDITY)^ == js.UNDEFINED {
		made := record_new(d, .Validity_State, .Validity, &RECORD_CLASS, slot(h, I_ELEMENT)^) or_return
		slot(h, I_VALIDITY)^ = js.object_value(made)
	}
	return slot(h, I_VALIDITY)^, true
}

@(private)
validity_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	which := js.as_int(vm.callee.data[0])
	d, h := this_record(vm, this, .Validity) or_return
	id, _ := node_in(d, slot(h, 0)^)
	flaws := flaws_now(d, id) or_return
	return js.bool_value(flaws == {} if which < 0 else html.Flaw(which) in flaws), true
}

@(private)
check_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := js.as_int(vm.callee.data[0])
	d, id := this_element(vm, this) or_return
	switch what {
	case 0:
		if !html.is_checked_for_flaws(doc(d), id) {
			return vm.names[.Empty], true
		}
		return flaw_message(d, id, flaws_now(d, id) or_return)
	case 1: return validity_of(d, id)
	}
	return js.bool_value(html.is_checked_for_flaws(doc(d), id)), true
}

// https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#check-validity-steps
@(private)
control_check :: proc "contextless" (d: ^Dom, id: Id, says: bool) -> (is_fine, ok: bool) {
	if !html.is_checked_for_flaws(doc(d), id) {
		return true, true
	}
	if (flaws_now(d, id) or_return) == {} {
		return true, true
	}
	is_told := flaw_tell(d, id) or_return
	if is_told && says {
		flaw_report(d, html.ref_of(doc(d), id)) or_return
	}
	return false, true
}

// False if the page says that it will show that itself.
@(private)
flaw_tell :: proc "contextless" (d: ^Dom, id: Id) -> (goes_on, ok: bool) {
	element := js.keep(&d.vm, wrap(d, id) or_return)
	type := js.keep(&d.vm, text_value(&d.vm, "invalid") or_return)
	e := event_make(d, .Event, type, {.Ready, .Trusted, .Cancelable}) or_return
	h, _ := js.as_host(element)
	return dispatch(d, h, e)
}

@(private)
flaw_report :: proc "contextless" (d: ^Dom, ref: html.Ref) -> bool {
	id := html.find(doc(d), ref)
	if id == 0 {
		return true
	}
	flaws := flaws_now(d, id) or_return
	message := js.keep(&d.vm, flaw_message(d, id, flaws) or_return)
	act(d, id, {act = .Report, text = js.string_utf8(&d.vm, js.as_string(message)) or_return})
	return true
}

@(private)
control_check_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	is_fine := control_check(d, id, false) or_return
	return js.bool_value(is_fine), true
}

@(private)
control_report_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	is_fine := control_check(d, id, true) or_return
	return js.bool_value(is_fine), true
}

// https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#dom-cva-setcustomvalidity
@(private)
control_set_custom :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, id := this_element(vm, this) or_return
	s := js.to_string(vm, args[0]) or_return
	js.keep(vm, js.string_value(s))
	h := record_for(d, id) or_return
	slot(h, I_FLAWS)^ = js.int_value(i32(transmute(u32)html.Flaws{.Custom}) if s.length > 0 else 0)
	slot(h, I_MESSAGE)^ = js.string_value(s)
	flaws_told(d, id)
	return js.UNDEFINED, true
}

// https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#statically-validate-the-constraints
@(private)
form_check :: proc "contextless" (d: ^Dom, form: Id, says: bool) -> (is_fine, ok: bool) {
	vm := &d.vm
	list := js.array_new(vm)
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	top := top_of(d, form)
	mark := vm.temps_count
	for at := html.following(doc(d), top, top); at != 0; at = html.following(doc(d), at, top) {
		js.burn(vm, 1) or_return
		if html.control_of(doc(d), at) == .None || !html.is_checked_for_flaws(doc(d), at) {
			continue
		}
		spend(d, doc(d).node_count >> 2)
		if html.form_of(doc(d), at) != form || (flaws_now(d, at) or_return) == {} {
			continue
		}
		js.array_push(vm, list, wrap(d, at) or_return) or_return
		vm.temps_count = mark
	}
	first: html.Ref
	for i in 0 ..< int(list.count) {
		vm.temps_count = mark
		id, _ := node_in(d, list.items[i])
		if (flaw_tell(d, id) or_return) && first == {} {
			first = html.ref_of(doc(d), id)
		}
	}
	if says && first != {} {
		flaw_report(d, first) or_return
	}
	return list.count == 0, true
}

@(private)
form_check_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	is_fine := form_check(d, id, false) or_return
	return js.bool_value(is_fine), true
}

@(private)
form_report_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	is_fine := form_check(d, id, true) or_return
	return js.bool_value(is_fine), true
}

// The user wants to send a form. False if it cannot be sent as it is, which the user has been told by then.
form_ask :: proc "contextless" (d: ^Dom, form: Id) -> (is_fine: bool) {
	Asked :: struct {
		form:    Id,
		is_fine: bool,
	}
	a := Asked{form, true}
	caught, threw, ok := guarded(d, proc "contextless" (d: ^Dom, data: rawptr) -> (ok: bool) {
		a := (^Asked)(data)
		a.is_fine = form_check(d, a.form, true) or_return
		return true
	}, rawptr(&a))
	if ok && threw {
		complain(d, caught)
	}
	return a.is_fine
}
