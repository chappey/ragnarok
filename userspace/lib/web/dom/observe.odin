package dom

import "lib:web/html"
import "lib:web/js"

/*
MutationObserver: what changes in the tree, told when the script that did it is through.
https://dom.spec.whatwg.org/#mutation-observers

A watch is an observer and a node that it looks at, and all of them are in one table. A change asks that table before
anything is made for it, so a page without an observer pays for one comparison.
*/

WATCHES_MOST :: 256 // our choice

@(private)
Watch_Flag :: enum u8 {
	Children,
	Attributes,
	Data,
	Below, // `subtree`
	Old_Attributes,
	Old_Data,
}

@(private)
Watch :: struct {
	observer: ^js.Host, // or nil if this place is free
	node:     html.Ref,
	flags:    bit_set[Watch_Flag],
	filter:   Value, // an array of names, or UNDEFINED
}

@(private)
Change :: struct {
	kind:          Watch_Flag, // one of the first three
	target:        Id,
	added, removed: [2]Id, // the first and the last of them, which are beside each other
	taken:         ^js.Array, // from `nodes_listed`, in place of `removed`: those that are not in their place any more
	before, next:  Id,
	name, space:   string, // of the attribute: its local name and its namespace, or ""
	old:           string,
	has_old:       bool,
}

// Slots of an observer
@(private) O_CALLBACK :: 0
@(private) O_RECORDS :: 1
@(private) O_ORDER :: 2

@(private)
observer_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	if !js.is_callable(js.arg(args, 0)) {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a function")
	}
	d.observer_serial += 1
	h := record_on(d, proto, .Observer, &RECORD_CLASS, args[0], js.UNDEFINED, js.int_value(i32(d.observer_serial))) or_return
	return js.object_value(h), true
}

// https://dom.spec.whatwg.org/#dom-mutationobserver-observe
@(private)
observer_observe :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Observer) or_return
	id := arg_node(vm, args, 0) or_return
	options := js.arg(args, 1)
	if !js.is_nullish(options) && !js.is_object(options) {
		return js.UNDEFINED, js.throw_type(vm, "Argument 2 is not an object")
	}
	names := [Watch_Flag]string {
		.Children = "childList", .Attributes = "attributes", .Data = "characterData", .Below = "subtree", .Old_Attributes = "attributeOldValue",
		.Old_Data = "characterDataOldValue",
	}
	flags, given: bit_set[Watch_Flag]
	filter := js.UNDEFINED
	if js.is_object(options) {
		for name, flag in names {
			v := js.get(vm, options, js.key_of(vm, name) or_return) or_return
			given += {flag} if v != js.UNDEFINED else {}
			flags += {flag} if js.to_boolean(v) else {}
		}
		if v := js.get(vm, options, js.key_of(vm, "attributeFilter") or_return) or_return; v != js.UNDEFINED {
			list := js.list_from(vm, v) or_return
			copied := js.array_new(vm)
			(copied != nil) or_return
			for i := u32(0); i < list.count; i += 1 {
				s := js.to_string(vm, list.items[i]) or_return
				js.array_push(vm, copied, js.string_value(s)) or_return
			}
			filter = js.object_value(copied)
		}
	}
	if .Attributes not_in given && (.Old_Attributes in given || filter != js.UNDEFINED) {
		flags += {.Attributes}
	}
	if .Data not_in given && .Old_Data in given {
		flags += {.Data}
	}
	if flags & {.Children, .Attributes, .Data} == {} {
		return js.UNDEFINED, js.throw_type(vm, "An observer has to look at childList, attributes or characterData")
	}
	if .Attributes not_in flags && (.Old_Attributes in flags || filter != js.UNDEFINED) || .Data not_in flags && .Old_Data in flags {
		return js.UNDEFINED, js.throw_type(vm, "The options ask for more of what is not looked at")
	}
	node := html.ref_of(doc(d), id)
	free: ^Watch
	for &w in d.watches {
		if w.observer == h && w.node == node {
			w.flags, w.filter = flags, filter
			return js.UNDEFINED, true
		}
		if free == nil && (w.observer == nil || html.find(doc(d), w.node) == 0) {
			free = &w
		}
	}
	spend(d, WATCHES_MOST / 8)
	if free == nil {
		return js.UNDEFINED, js.throw_range(vm, "The page has too many observers")
	}
	free^ = {h, node, flags, filter}
	d.is_watched = true
	return js.UNDEFINED, true
}

@(private)
observer_disconnect :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Observer) or_return
	d.is_watched = false
	for &w in d.watches {
		if w.observer == h {
			w = {}
		}
		d.is_watched ||= w.observer != nil
	}
	slot(h, O_RECORDS)^ = js.UNDEFINED
	return js.UNDEFINED, true
}

@(private)
observer_take :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Observer) or_return
	return records_take(vm, h)
}

@(private)
records_take :: proc "contextless" (vm: ^VM, h: ^js.Host) -> (records: Value, ok: bool) {
	records = slot(h, O_RECORDS)^
	slot(h, O_RECORDS)^ = js.UNDEFINED
	if records == js.UNDEFINED {
		list := js.array_new(vm)
		return js.object_value(list), list != nil
	}
	return js.keep(vm, records), true
}

// Which slot of a record each has
@(private)
RECORD_ROWS := [?]js.Accessor_Row {
	{"type", mutation_get, nil, 0}, {"target", mutation_get, nil, 1}, {"addedNodes", mutation_get, nil, 2}, {"removedNodes", mutation_get, nil, 3},
	{"previousSibling", mutation_get, nil, 4}, {"nextSibling", mutation_get, nil, 5}, {"attributeName", mutation_get, nil, 6},
	{"attributeNamespace", mutation_get, nil, 7}, {"oldValue", mutation_get, nil, 8},
}

@(private)
mutation_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := js.as_int(vm.callee.data[0])
	_, h := this_record(vm, this, .Mutation) or_return
	return slot(h, int(what))^, true
}

/*
Notes a change for all who look at it. Nodes that are taken out are still in their place, or in `taken`, and those that were
put in are there already. This runs in the middle of a change to the tree, where some nodes hang on nothing yet: `is_changing` keeps
the VM from freeing them. No script runs in here.
https://dom.spec.whatwg.org/#queue-a-mutation-record
*/
@(private)
change_note :: proc "contextless" (d: ^Dom, c: Change) {
	if !d.is_watched || d.ended != .None {
		return
	}
	was := d.is_changing
	d.is_changing = true
	defer d.is_changing = was
	vm := &d.vm
	mark := vm.temps_count
	defer vm.temps_count = mark
	for i in 0 ..< WATCHES_MOST {
		w := &d.watches[i]
		if w.observer == nil || c.kind not_in w.flags || !is_seen(d, w, c) {
			continue
		}
		h := w.observer
		wants_old := c.has_old && (c.kind == .Attributes && .Old_Attributes in w.flags || c.kind == .Data && .Old_Data in w.flags)
		// One observer can look from several places, and gets one record: the first that wants the old value decides.
		is_known := false
		for &other, j in d.watches {
			if j != i && other.observer == h && c.kind in other.flags && is_seen(d, &other, c) {
				other_wants := c.has_old && (.Old_Attributes if c.kind == .Attributes else Watch_Flag.Old_Data) in other.flags
				is_known ||= j < i && other_wants == wants_old || other_wants && !wants_old
			}
		}
		if is_known {
			continue
		}
		record_add(d, h, c, wants_old) or_break // a VM without memory ends with the script that did this
		vm.temps_count = mark
	}
}

@(private)
is_seen :: proc "contextless" (d: ^Dom, w: ^Watch, c: Change) -> bool {
	doc := doc(d)
	node := html.find(doc, w.node)
	if node == 0 {
		w^ = {}
		return false
	}
	if node != c.target {
		if .Below not_in w.flags {
			return false
		}
		at := c.target
		for at != 0 && at != node {
			at = doc.nodes[at].parent
			spend(d, 1)
		}
		if at == 0 {
			return false
		}
	}
	if c.kind == .Attributes && w.filter != js.UNDEFINED {
		list := (^js.Array)(js.as_object(w.filter))
		for v in list.items[:list.count] {
			buffer: [64]u8
			s := js.as_string(v)
			if js.string_bytes(s) <= len(buffer) && js.string_text(s, buffer[:]) == c.name {
				return true
			}
		}
		return false
	}
	return true
}

@(private)
record_add :: proc "contextless" (d: ^Dom, h: ^js.Host, c: Change, wants_old: bool) -> bool {
	vm := &d.vm
	js.keep(vm, js.object_value(h))
	types := [Watch_Flag]string{.Children = "childList", .Attributes = "attributes", .Data = "characterData", .Below = "", .Old_Attributes = "", .Old_Data = ""}
	type := text_value(vm, types[c.kind]) or_return
	target := wrap(d, c.target) or_return
	added := nodes_static(d, c.added) or_return
	taken := c.taken
	if taken == nil {
		taken = nodes_listed(d, c.removed) or_return
	}
	removed := list_static(d, taken) or_return
	before := wrap(d, c.before) or_return
	next := wrap(d, c.next) or_return
	name, space, old := js.NULL, js.NULL, js.NULL
	if c.kind == .Attributes {
		name = text_value(vm, c.name) or_return
		space = text_value(vm, c.space) or_return if c.space != "" else js.NULL
	}
	if wants_old {
		old = text_value(vm, c.old) or_return
	}
	record := record_new(d, .Mutation_Record, .Mutation, &RECORD_CLASS, type, target, added, removed, before, next, name, space, old) or_return
	if slot(h, O_RECORDS)^ == js.UNDEFINED {
		list := js.array_new(vm)
		(list != nil) or_return
		slot(h, O_RECORDS)^ = js.object_value(list)
	}
	js.array_push(vm, (^js.Array)(js.as_object(slot(h, O_RECORDS)^)), js.object_value(record)) or_return
	if d.observers_due == js.UNDEFINED {
		list := js.array_new(vm)
		(list != nil) or_return
		d.observers_due = js.object_value(list)
		if d.observers_run == js.UNDEFINED {
			d.observers_run = native_make(d, observers_tell) or_return
		}
		js.vm_queue_microtask(vm, d.observers_run) or_return
	}
	due := (^js.Array)(js.as_object(d.observers_due))
	for v in due.items[:due.count] {
		if v == js.object_value(h) {
			return true
		}
	}
	return js.array_push(vm, due, js.object_value(h))
}

// Nodes that are beside each other, from the first to the last
@(private)
nodes_listed :: proc "contextless" (d: ^Dom, ends: [2]Id) -> (list: ^js.Array, ok: bool) {
	vm := &d.vm
	list = js.array_new(vm)
	(list != nil) or_return
	for at := ends[0]; at != 0; at = doc(d).nodes[at].next {
		mark := vm.temps_count
		node := wrap(d, at) or_return
		js.array_push(vm, list, node) or_return
		vm.temps_count = mark
		spend(d, 2)
		if at == ends[1] {
			break
		}
	}
	return list, true
}

@(private)
nodes_static :: proc "contextless" (d: ^Dom, ends: [2]Id) -> (v: Value, ok: bool) {
	return list_static(d, nodes_listed(d, ends) or_return)
}

// A NodeList that stays as it is
@(private)
list_static :: proc "contextless" (d: ^Dom, list: ^js.Array) -> (v: Value, ok: bool) {
	h := record_new(d, .Node_List, .List, &STATIC_CLASS, js.UNDEFINED, js.int_value(i32(List.Static)), js.object_value(list)) or_return
	return js.object_value(h), true
}

// Gives each observer what it has, in the order in which they were made. https://dom.spec.whatwg.org/#notify-mutation-observers
@(private)
observers_tell :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	if d.observers_due == js.UNDEFINED { // slots_tell had them told already.
		return js.UNDEFINED, true
	}
	due := (^js.Array)(js.as_object(js.keep(vm, d.observers_due)))
	d.observers_due = js.UNDEFINED // what changes from here on is for the next time
	mark := vm.temps_count
	for _ in 0 ..< due.count {
		first: ^js.Host
		at := 0
		for v, i in due.items[:due.count] {
			h := js.as_host(v) or_continue
			if first == nil || js.as_int(slot(h, O_ORDER)^) < js.as_int(slot(first, O_ORDER)^) {
				first, at = h, i
			}
		}
		if first == nil {
			break
		}
		me := js.keep(vm, js.object_value(first))
		due.items[at] = js.NULL
		if slot(first, O_RECORDS)^ != js.UNDEFINED {
			records := records_take(vm, first) or_return
			_, caught, threw := js.vm_call_guarded(vm, slot(first, O_CALLBACK)^, me, records, me) or_return
			if threw {
				complain(d, caught) or_return
			}
		}
		vm.temps_count = mark
	}
	return js.UNDEFINED, true
}