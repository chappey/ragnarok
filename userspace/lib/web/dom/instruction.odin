#+vet !unused-procedures
package dom

import "lib:web/html"
import "lib:web/js"

/*
What looks like attributes in the data of a processing instruction: <?name a="1" b="2"?>
https://dom.spec.whatwg.org/#interface-processinginstruction

The specification keeps a list of them beside the data. As each of the two always follows from the other, there is only the
data here, and it is read whenever a script asks.
*/

@(private = "file")
Pseudos :: struct {
	d:     ^Dom,
	id:    Id,
	count: int,
	all:   [html.ATTRS_EACH_MOST]html.Attr, // places in the data
}

@(private = "file")
data_of :: proc "contextless" (p: ^Pseudos) -> string {
	doc := doc(p.d)
	return html.text_of(doc, doc.nodes[p.id].text)
}

@(private = "file")
this_instruction :: proc "contextless" (vm: ^VM, this: Value, p: ^Pseudos) -> bool {
	p.d, p.id = this_node(vm, this) or_return
	if doc(p.d).nodes[p.id].kind != .Instruction {
		return js.throw_type(vm, "Illegal invocation")
	}
	return true
}

// Only once all arguments were converted, as that can run a script
@(private = "file")
pseudos_find :: proc "contextless" (p: ^Pseudos, name: string) -> (index: int, has: bool) {
	data := data_of(p)
	p.count = html.pseudos_read(data, p.all[:])
	spend(p.d, len(data) / 16 + p.count * p.count / 8)
	for a, i in p.all[:p.count] {
		if html.part_of(data, a.name) == name {
			return i, true
		}
	}
	return -1, false
}

// With half a pair of surrogates as it is, which is in no name and in no value
@(private = "file")
arg_exact :: proc "contextless" (vm: ^VM, args: []Value, index: int) -> (text: string, ok: bool) {
	return js.string_utf8(vm, arg_string(vm, args, index) or_return, true)
}

// Writes the data anew with another value for the attribute at `index`, or with one more if that is -1, or without it if `name` is "".
@(private = "file")
pseudos_put :: proc "contextless" (p: ^Pseudos, index: int, name, value: string) -> bool {
	d, doc := p.d, doc(p.d)
	if index < 0 && p.count == len(p.all) {
		return js.throw_range(&d.vm, "The processing instruction has too many attributes")
	}
	size := html.pseudos_write(nil, data_of(p), p.all[:p.count], index, name, value)
	js.burn(&d.vm, size / 16) or_return
	if doc.used + size > len(doc.bytes) {
		room_make(d)
		if doc.used + size > len(doc.bytes) {
			return no_room(d)
		}
	}
	into := doc.bytes[doc.used:][:size] // nobody has what is there, and `data_set` takes it as it is
	html.pseudos_write(into, data_of(p), p.all[:p.count], index, name, value)
	return data_set(d, p.id, string(into))
}

@(private)
instruction_has_attributes :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p: Pseudos = ---
	this_instruction(vm, this, &p) or_return
	pseudos_find(&p, "")
	return js.bool_value(p.count > 0), true
}

@(private)
instruction_get_names :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p: Pseudos = ---
	this_instruction(vm, this, &p) or_return
	pseudos_find(&p, "")
	list := js.array_new(vm)
	(list != nil) or_return
	temps := vm.temps_count
	for a in p.all[:p.count] {
		name := text_value(vm, html.part_of(data_of(&p), a.name)) or_return
		js.array_push(vm, list, name) or_return
		vm.temps_count = temps
	}
	return js.object_value(list), true
}

@(private)
instruction_has_attribute :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	p: Pseudos = ---
	this_instruction(vm, this, &p) or_return
	_, has := pseudos_find(&p, arg_exact(vm, args, 0) or_return)
	return js.bool_value(has), true
}

@(private)
instruction_get_attribute :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	p: Pseudos = ---
	this_instruction(vm, this, &p) or_return
	index, has := pseudos_find(&p, arg_exact(vm, args, 0) or_return)
	if !has {
		return js.NULL, true
	}
	value := p.all[index].value
	taken := 0
	into := bytes_take(p.d, int(value.count), &taken) or_return // which can move the data
	size, _ := html.xml_decode(html.part_of(data_of(&p), value), into)
	return text_value(vm, string(into[:size]))
}

// https://dom.spec.whatwg.org/#dom-processinginstruction-setattribute
@(private)
instruction_set_attribute :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	p: Pseudos = ---
	this_instruction(vm, this, &p) or_return
	name := arg_exact(vm, args, 0) or_return
	value := arg_exact(vm, args, 1) or_return
	js.burn(vm, (len(name) + len(value)) / 16) or_return
	if !html.is_xml_name(name) || !html.is_xml_text(value) {
		return js.UNDEFINED, throw_dom(p.d, .Invalid_Character, "Invalid attribute name or value")
	}
	index, _ := pseudos_find(&p, name)
	return js.UNDEFINED, pseudos_put(&p, index, name, value)
}

@(private)
instruction_remove_attribute :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	p: Pseudos = ---
	this_instruction(vm, this, &p) or_return
	index, has := pseudos_find(&p, arg_exact(vm, args, 0) or_return)
	return js.UNDEFINED, !has || pseudos_put(&p, index, "", "")
}

// https://dom.spec.whatwg.org/#dom-processinginstruction-toggleattribute
@(private)
instruction_toggle_attribute :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	p: Pseudos = ---
	this_instruction(vm, this, &p) or_return
	name := arg_exact(vm, args, 0) or_return
	js.burn(vm, len(name) / 16) or_return
	if !html.is_xml_name(name) {
		return js.UNDEFINED, throw_dom(p.d, .Invalid_Character, "Invalid attribute name")
	}
	index, has := pseudos_find(&p, name)
	force := js.arg(args, 1)
	wants := !has if force == js.UNDEFINED else js.to_boolean(force)
	if wants != has {
		pseudos_put(&p, index, name if wants else "", "") or_return
	}
	return js.bool_value(wants), true
}