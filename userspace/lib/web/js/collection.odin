#+vet !unused-procedures
package js

// Map and Set, and those that do not keep their keys. What the collector does with these is in heap.odin.
// https://262.ecma-international.org/11.0/#sec-map-objects
// https://262.ecma-international.org/11.0/#sec-set-objects
// https://262.ecma-international.org/11.0/#sec-weakmap-objects
// https://262.ecma-international.org/11.0/#sec-weakset-objects

@(private="file", rodata)
MAP_METHODS := [?]Method {
	{"clear", map_clear, 0},
	{"delete", map_delete, 1},
	{"entries", map_entries, 0},
	{"forEach", map_for_each, 1},
	{"get", map_get, 1},
	{"getOrInsert", map_get_or_insert, 2}, // 17th edition
	{"getOrInsertComputed", map_get_or_compute, 2},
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

@(private="file", rodata)
MAP_STATICS := [?]Method{{"groupBy", map_group_by, 2}} // 15th edition

@(private="file", rodata)
WEAK_MAP_METHODS := [?]Method {
	{"delete", map_delete, 1},
	{"get", map_get, 1},
	{"getOrInsert", map_get_or_insert, 2},
	{"getOrInsertComputed", map_get_or_compute, 2},
	{"has", map_has, 1},
	{"set", map_set, 2},
}

@(private="file", rodata)
WEAK_SET_METHODS := [?]Method{{"add", set_add, 1}, {"delete", map_delete, 1}, {"has", map_has, 1}}

@(private)
map_setup :: proc "contextless" (vm: ^VM) -> bool {
	map_class := class_add(vm, "Map", map_make, 0, .Map, MAP_METHODS[:], data = int(Kind.Map)) or_return
	set_class := class_add(vm, "Set", map_make, 0, .Set, SET_METHODS[:], data = int(Kind.Set)) or_return
	methods_add(vm, map_class, MAP_STATICS[:]) or_return
	species_add(vm, map_class) or_return
	species_add(vm, set_class) or_return
	relations_setup(vm) or_return
	class_add(vm, "WeakMap", map_make, 0, .Weak_Map, WEAK_MAP_METHODS[:], data = int(Kind.Weak_Map)) or_return
	class_add(vm, "WeakSet", map_make, 0, .Weak_Set, WEAK_SET_METHODS[:], data = int(Kind.Weak_Set)) or_return
	for proto in ([2]Proto{.Map, .Set}) {
		o := vm.protos[proto]
		getter_add(vm, o, "size", map_size, data = int(Kind.Map if proto == .Map else Kind.Set)) or_return
		method_share(vm, o, "entries" if proto == .Map else "values", o, vm.names[.Iterator]) or_return
		if proto == .Set { // the same function: https://262.ecma-international.org/11.0/#sec-set.prototype.keys
			method_share(vm, o, "values", o, key_of(vm, "keys") or_return) or_return
		}
	}
	tag_add(vm, vm.protos[.Map], "Map") or_return
	tag_add(vm, vm.protos[.Set], "Set") or_return
	tag_add(vm, vm.protos[.Weak_Map], "WeakMap") or_return
	return tag_add(vm, vm.protos[.Weak_Set], "WeakSet")
}

// The entries of what a method was called on. Its data say for which kind of object it is, as Map and Set share procedures
// but do not take each other.
@(private)
this_map :: proc "contextless" (vm: ^VM, this: Value) -> (content: ^Table, ok: bool) {
	if is_object(this) && as_object(this).kind == Kind(as_int(vm.callee.data[0])) {
		return content_of(as_object(this)), true
	}
	return nil, throw_type(vm, "Method called on incompatible receiver")
}

@(private="file")
content_of :: proc "contextless" (o: ^Object) -> ^Table {
	return &(^Weak_Map)(o).content if o.kind == .Weak_Map || o.kind == .Weak_Set else &(^Map)(o).content
}

// In the one form in which two are the same if their bits are. For a BigInt that depends on the table that is asked, which may
// have an equal one, and is good until that changes.
// https://262.ecma-international.org/11.0/#sec-samevaluezero
@(private)
map_key :: proc "contextless" (vm: ^VM, content: ^Table, v: Value) -> (key: Value, ok: bool) {
	if is_string(v) {
		atom := string_atom(vm, as_string(v))
		return string_value(atom), atom != nil
	}
	if is_big(v) {
		return table_big(vm, content, v)
	}
	if is_number(v) && !is_int(v) {
		return number_value(as_number(v) + 0), true // -0 + 0 is 0
	}
	return v, true
}

@(private)
map_put :: proc "contextless" (vm: ^VM, o: ^Object, v, value: Value) -> bool {
	if (o.kind == .Weak_Map || o.kind == .Weak_Set) && !can_be_weak(v) {
		return throw_type(vm, "Invalid value used as weak key")
	}
	content := content_of(o)
	key := map_key(vm, content, v) or_return
	if entry := table_find(content, key); entry != nil {
		entry.value = value
		return true
	}
	keep(vm, key)
	if o.kind == .Weak_Map || o.kind == .Weak_Set {
		header_value(key).flags += {.Held_Weakly}
	}
	entry := table_add(vm, content, key, value)
	(entry != nil) or_return
	content.order += 1
	entry.order = content.order
	return true
}

// https://262.ecma-international.org/11.0/#sec-map-iterable
// https://262.ecma-international.org/11.0/#sec-set-iterable
// https://262.ecma-international.org/11.0/#sec-weakmap-iterable
// https://262.ecma-international.org/11.0/#sec-weakset-iterable
@(private="file")
map_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	kind := Kind(as_int(vm.callee.data[0]))
	if vm.new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor requires 'new'")
	}
	is_map := kind == .Map || kind == .Weak_Map
	usual: Proto
	#partial switch kind {
	case .Map:      usual = .Map
	case .Set:      usual = .Set
	case .Weak_Map: usual = .Weak_Map
	case:           usual = .Weak_Set
	}
	proto := proto_for(vm, vm.new_target, usual) or_return
	m: ^Object
	if kind == .Map || kind == .Set {
		m = object_new(vm, Map, kind, proto)
	} else {
		m = object_new(vm, Weak_Map, kind, proto)
	}
	(m != nil) or_return
	from := arg(args, 0)
	if is_nullish(from) {
		return object_value(m), true
	}
	adder := get_name(vm, object_value(m), .Set if is_map else .Add) or_return
	callable_check(vm, adder) or_return
	f := (^Function)(as_object(adder))
	is_own := f.native == (map_set if is_map else set_add) && f.data[0] == int_value(i32(kind))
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
entry_take :: proc "contextless" (vm: ^VM, m: ^Object, adder: Value, is_own: bool, v: Value) -> bool {
	if m.kind == .Set || m.kind == .Weak_Set {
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
	content := this_map(vm, this) or_return
	key := map_key(vm, content, arg(args, 0)) or_return
	entry := table_find(content, key)
	return entry.value if entry != nil else UNDEFINED, true
}

@(private="file")
map_has :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	content := this_map(vm, this) or_return
	key := map_key(vm, content, arg(args, 0)) or_return
	return bool_value(table_find(content, key) != nil), true
}

@(private="file")
map_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	this_map(vm, this) or_return
	return this, map_put(vm, as_object(this), arg(args, 0), arg(args, 1))
}

// https://262.ecma-international.org/17.0/#sec-map.prototype.getorinsert
// https://262.ecma-international.org/17.0/#sec-weakmap.prototype.getorinsert
@(private="file")
map_get_or_insert :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	entry := entry_or_check(vm, this, arg(args, 0)) or_return
	if entry != nil {
		return entry.value, true
	}
	return arg(args, 1), map_put(vm, as_object(this), arg(args, 0), arg(args, 1))
}

// What the function did to the map in the meantime counts less than what it returned.
// https://262.ecma-international.org/17.0/#sec-map.prototype.getorinsertcomputed
// https://262.ecma-international.org/17.0/#sec-weakmap.prototype.getorinsertcomputed
@(private="file")
map_get_or_compute :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	entry := entry_or_check(vm, this, arg(args, 0)) or_return
	if !is_callable(arg(args, 1)) {
		return UNDEFINED, throw_type(vm, "The second argument is not a function")
	}
	if entry != nil {
		return entry.value, true
	}
	key := arg(args, 0)
	if is_number(key) {
		key = number_value(as_number(key) + 0) // -0 + 0 is 0
	}
	value := call(vm, args[1], UNDEFINED, key) or_return
	keep(vm, value)
	return value, map_put(vm, as_object(this), key, value)
}

// The entry for a key, or nil if there is none but could be
@(private="file")
entry_or_check :: proc "contextless" (vm: ^VM, this, v: Value) -> (entry: ^Entry, ok: bool) {
	content := this_map(vm, this) or_return
	if as_object(this).kind == .Weak_Map && !can_be_weak(v) {
		return nil, throw_type(vm, "Invalid value used as weak key")
	}
	key := map_key(vm, content, v) or_return
	return table_find(content, key), true
}

@(private="file")
set_add :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	this_map(vm, this) or_return
	return this, map_put(vm, as_object(this), arg(args, 0), UNDEFINED)
}

@(private="file")
map_delete :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	content := this_map(vm, this) or_return
	key := map_key(vm, content, arg(args, 0)) or_return
	entry := table_find(content, key)
	if entry == nil {
		return FALSE, true
	}
	table_remove(content, entry)
	return TRUE, true
}

@(private="file")
map_clear :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	content := this_map(vm, this) or_return
	raw_free(vm, content.entries)
	content^ = {order = content.order} // iterators that are open go by the order, which only grows
	return UNDEFINED, true
}

@(private="file")
map_size :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	content := this_map(vm, this) or_return
	return int_value(i32(content.live)), true
}

@(private="file")
map_for_each :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	content := this_map(vm, this) or_return
	callable_check(vm, arg(args, 0)) or_return
	index, order: u32
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		burn(vm, 1) or_return
		entry := table_next(vm, content, &index, &order)
		if entry == nil {
			return UNDEFINED, true
		}
		call(vm, args[0], arg(args, 1), entry.key if as_object(this).kind == .Set else entry.value, entry.key, this) or_return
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

// https://262.ecma-international.org/15.0/#sec-map.groupby
@(private="file")
map_group_by :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	m := object_new(vm, Map, .Map, vm.protos[.Map])
	(m != nil) or_return
	return object_value(m), group(vm, args, m, proc "contextless" (vm: ^VM, into: ^Object, key, v: Value) -> bool {
		if entry := table_find(content_of(into), map_key(vm, content_of(into), key) or_return); entry != nil {
			return array_push(vm, (^Array)(as_object(entry.value)), v)
		}
		list := array_of(vm, v)
		return list != nil && map_put(vm, into, key, object_value(list))
	})
}

// -- For the program around: a Set of a class of its own --

own_set_new :: proc "contextless" (vm: ^VM, proto: ^Object) -> ^Object {
	return object_new(vm, Map, .Set, proto)
}

own_set_in :: proc "contextless" (v: Value) -> (o: ^Object, ok: bool) {
	return as_object(v) if is_object(v) else nil, is_object(v) && as_object(v).kind == .Set
}

own_set_add :: proc "contextless" (vm: ^VM, o: ^Object, v: Value) -> bool {
	return map_put(vm, o, v, UNDEFINED)
}

own_set_has :: proc "contextless" (vm: ^VM, o: ^Object, v: Value) -> (has: bool, ok: bool) {
	return table_find(content_of(o), map_key(vm, content_of(o), v) or_return) != nil, true
}

own_set_remove :: proc "contextless" (vm: ^VM, o: ^Object, v: Value) -> (had: bool, ok: bool) {
	entry := table_find(content_of(o), map_key(vm, content_of(o), v) or_return)
	if entry != nil {
		table_remove(content_of(o), entry)
	}
	return entry != nil, true
}

own_set_clear :: proc "contextless" (vm: ^VM, o: ^Object) {
	content := content_of(o)
	raw_free(vm, content.entries)
	content^ = {order = content.order}
}

own_set_count :: proc "contextless" (o: ^Object) -> int {
	return int(content_of(o).live)
}

// The next one, from `index` and `order`, which begin at 0. It may change in between.
own_set_next :: proc "contextless" (vm: ^VM, o: ^Object, index, order: ^u32) -> (v: Value, ok: bool) {
	entry := table_next(vm, content_of(o), index, order)
	return entry.key if entry != nil else UNDEFINED, entry != nil
}

own_set_iterate :: proc "contextless" (vm: ^VM, o: ^Object, pairs: bool) -> (result: Value, ok: bool) {
	return iterator_new(vm, object_value(o), .Entries if pairs else .Values)
}
