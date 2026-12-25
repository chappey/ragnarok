#+vet !unused-procedures
package js

// Map and Set
// https://262.ecma-international.org/11.0/#sec-map-objects
// https://262.ecma-international.org/11.0/#sec-set-objects

@(private="file", rodata)
MAP_METHODS := [?]Method {
	{"clear", map_clear, 0},
	{"delete", map_delete, 1},
	{"entries", map_entries, 0},
	{"forEach", map_for_each, 1},
	{"get", map_get, 1},
	{"has", map_has, 1},
	{"keys", map_keys, 0},
	{"set", map_set, 2},
	{"values", map_values, 0},
}

@(private="file", rodata)
SET_METHODS := [?]Method {
	{"add", set_add, 1},
	{"clear", map_clear, 0},
	{"delete", map_delete, 1},
	{"entries", map_entries, 0},
	{"forEach", map_for_each, 1},
	{"has", map_has, 1},
	{"values", map_values, 0},
}

@(private)
map_setup :: proc "contextless" (vm: ^VM) -> bool {
	f := class_add(vm, "Map", map_make, 0, .Map, MAP_METHODS[:]) or_return
	f.data[0] = TRUE
	class_add(vm, "Set", map_make, 0, .Set, SET_METHODS[:]) or_return
	for proto in ([2]Proto{.Map, .Set}) {
		o := vm.protos[proto]
		getter_add(vm, o, "size", map_size) or_return
		tag_add(vm, o, "Map" if proto == .Map else "Set") or_return
		key := key_of(vm, "entries" if proto == .Map else "values") or_return
		all := table_find(&o.table, key).value
		(entry_add(vm, o, vm.names[.Iterator], all, HIDDEN) != nil) or_return
		if proto == .Set { // the same function: https://262.ecma-international.org/11.0/#sec-set.prototype.keys
			value_add(vm, o, "keys", all, HIDDEN) or_return
		}
	}
	return true
}

@(private="file")
this_map :: proc "contextless" (vm: ^VM, this: Value) -> (m: ^Map, ok: bool) {
	if is_object(this) && (as_object(this).kind == .Map || as_object(this).kind == .Set) {
		return (^Map)(as_object(this)), true
	}
	return nil, throw_type(vm, "Method called on incompatible receiver, which is no Map or Set")
}

// In the one form in which two are the same if their bits are
// https://262.ecma-international.org/11.0/#sec-samevaluezero
@(private="file")
map_key :: proc "contextless" (vm: ^VM, v: Value) -> (key: Value, ok: bool) {
	if is_string(v) {
		atom := string_atom(vm, as_string(v))
		return string_value(atom), atom != nil
	}
	if is_number(v) && !is_int(v) {
		return number_value(as_number(v) + 0), true // -0 + 0 is 0
	}
	return v, true
}

@(private="file")
map_put :: proc "contextless" (vm: ^VM, m: ^Map, v, value: Value) -> bool {
	key := map_key(vm, v) or_return
	if entry := table_find(&m.content, key); entry != nil {
		entry.value = value
		return true
	}
	keep(vm, key)
	entry := table_add(vm, &m.content, key, value)
	(entry != nil) or_return
	m.content.order += 1
	entry.order = m.content.order
	return true
}

// https://262.ecma-international.org/11.0/#sec-map-iterable
// https://262.ecma-international.org/11.0/#sec-set-iterable
@(private="file")
map_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	kind := Kind.Map if vm.callee.data[0] == TRUE else .Set
	if vm.new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor requires 'new'")
	}
	proto := proto_for(vm, vm.new_target, .Map if kind == .Map else .Set) or_return
	m := object_new(vm, Map, kind, proto)
	(m != nil) or_return
	from := arg(args, 0)
	if is_nullish(from) {
		return object_value(m), true
	}
	adder := get_name(vm, object_value(m), .Set if kind == .Map else .Add) or_return
	callable_check(vm, adder) or_return
	is_own := (^Function)(as_object(adder)).native == (map_set if kind == .Map else set_add)
	iterator, next := iterator_open(vm, from) or_return
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		v, done := iterator_next(vm, iterator, next) or_return
		if done {
			return object_value(m), true
		}
		if !entry_take(vm, m, adder, is_own, v) {
			iterator_close(vm, iterator, true)
			return
		}
	}
}

@(private="file")
entry_take :: proc "contextless" (vm: ^VM, m: ^Map, adder: Value, is_own: bool, v: Value) -> bool {
	if m.kind == .Set {
		if is_own {
			return map_put(vm, m, v, UNDEFINED)
		}
		call(vm, adder, object_value(m), v) or_return
		return true
	}
	if !is_object(v) {
		return throw_type(vm, "Iterator value is not an entry object")
	}
	key := get_index(vm, v, 0) or_return
	value := get_index(vm, v, 1) or_return
	if is_own {
		return map_put(vm, m, key, value)
	}
	call(vm, adder, object_value(m), key, value) or_return
	return true
}

@(private="file")
map_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	m := this_map(vm, this) or_return
	key := map_key(vm, arg(args, 0)) or_return
	entry := table_find(&m.content, key)
	return entry.value if entry != nil else UNDEFINED, true
}

@(private="file")
map_has :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	m := this_map(vm, this) or_return
	key := map_key(vm, arg(args, 0)) or_return
	return bool_value(table_find(&m.content, key) != nil), true
}

@(private="file")
map_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	m := this_map(vm, this) or_return
	return this, map_put(vm, m, arg(args, 0), arg(args, 1))
}

@(private="file")
set_add :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	m := this_map(vm, this) or_return
	return this, map_put(vm, m, arg(args, 0), UNDEFINED)
}

@(private="file")
map_delete :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	m := this_map(vm, this) or_return
	key := map_key(vm, arg(args, 0)) or_return
	entry := table_find(&m.content, key)
	if entry == nil {
		return FALSE, true
	}
	table_remove(&m.content, entry)
	return TRUE, true
}

@(private="file")
map_clear :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	m := this_map(vm, this) or_return
	raw_free(vm, m.content.entries)
	m.content = {order = m.content.order} // iterators that are open go by the order, which only grows
	return UNDEFINED, true
}

@(private="file")
map_size :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	m := this_map(vm, this) or_return
	return int_value(i32(m.content.live)), true
}

@(private="file")
map_for_each :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	m := this_map(vm, this) or_return
	callable_check(vm, arg(args, 0)) or_return
	index, order: u32
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		burn(vm, 1) or_return
		entry := table_next(vm, &m.content, &index, &order)
		if entry == nil {
			return UNDEFINED, true
		}
		call(vm, args[0], arg(args, 1), entry.key if m.kind == .Set else entry.value, entry.key, this) or_return
	}
}

@(private="file")
map_iterator :: proc "contextless" (vm: ^VM, this: Value, what: Iterator_Kind) -> (result: Value, ok: bool) {
	this_map(vm, this) or_return
	return iterator_new(vm, this, what)
}

@(private="file")
map_keys :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return map_iterator(vm, this, .Keys)
}

@(private="file")
map_values :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return map_iterator(vm, this, .Values)
}

@(private="file")
map_entries :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return map_iterator(vm, this, .Entries)
}
