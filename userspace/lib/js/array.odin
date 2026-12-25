#+vet !unused-procedures
package js

// Array. Everything works on any object with a length. What is made is always a plain Array: there is no
// @@species.
// https://262.ecma-international.org/11.0/#sec-array-objects
// https://262.ecma-international.org/11.0/#sec-arrayspeciescreate

@(private="file", rodata)
ARRAY_METHODS := [?]Method {
	{"at", array_at, 1}, // of a later edition
	{"concat", array_concat, 1},
	{"entries", array_entries, 0},
	{"every", array_every, 1},
	{"fill", array_fill, 1},
	{"filter", array_filter, 1},
	{"find", array_find, 1},
	{"findIndex", array_find_index, 1},
	{"flat", array_flat, 0},
	{"flatMap", array_flat_map, 1},
	{"forEach", array_for_each, 1},
	{"includes", array_includes, 1},
	{"indexOf", array_index_of, 1},
	{"join", array_join, 1},
	{"keys", array_keys, 0},
	{"lastIndexOf", array_last_index_of, 1},
	{"map", array_map, 1},
	{"pop", array_pop, 0},
	{"push", array_push_all, 1},
	{"reduce", array_reduce, 1},
	{"reduceRight", array_reduce_right, 1},
	{"reverse", array_reverse, 0},
	{"shift", array_shift_first, 0},
	{"slice", array_slice, 2},
	{"some", array_some, 1},
	{"sort", array_sort, 1},
	{"splice", array_splice, 2},
	{"toLocaleString", array_to_locale_string, 0},
	{"toString", array_to_string, 0},
	{"unshift", array_unshift, 1},
	{"values", array_values, 0},
}

@(private="file", rodata)
ARRAY_STATICS := [?]Method{{"from", array_from, 1}, {"isArray", array_is, 1}, {"of", array_make_of, 0}}

@(private="file", rodata)
ITERATOR_METHODS := [?]Method{{"next", iterator_next_native, 0}}

@(private)
array_setup :: proc "contextless" (vm: ^VM) -> bool {
	class_add(vm, "Array", array_make, 1, .Array, ARRAY_METHODS[:], ARRAY_STATICS[:]) or_return
	proto := vm.protos[.Array]
	values := get(vm, object_value(proto), key_of(vm, "values") or_return) or_return
	vm.names[.Array_Values] = values
	(entry_add(vm, proto, vm.names[.Iterator], values, HIDDEN) != nil) or_return
	methods_add(vm, vm.protos[.Iterator], ITERATOR_METHODS[:]) or_return
	vm.names[.Iterator_Next] = get_name(vm, object_value(vm.protos[.Iterator]), .Next) or_return
	itself := native_new(vm, vm.names[.Iterator], iterator_itself, 0)
	(itself != nil) or_return
	(entry_add(vm, vm.protos[.Iterator_Base], vm.names[.Iterator], object_value(itself), HIDDEN) != nil) or_return
	vm.protos[.Iterator].proto = vm.protos[.Iterator_Base]
	return tag_add(vm, vm.protos[.Iterator], "Iterator")
}

// -- Iterators of our own --
// https://262.ecma-international.org/11.0/#sec-array-iterator-objects
// https://262.ecma-international.org/11.0/#sec-string-iterator-objects
// https://262.ecma-international.org/11.0/#sec-map-iterator-objects
// https://262.ecma-international.org/11.0/#sec-set-iterator-objects

@(private)
iterator_new :: proc "contextless" (vm: ^VM, target: Value, what: Iterator_Kind) -> (v: Value, ok: bool) {
	it := object_new(vm, Iterator, .Iterator, vm.protos[.Iterator])
	(it != nil) or_return
	it.target, it.what = target, what
	return object_value(it), true
}

@(private)
iterator_itself :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return this, true
}

@(private="file")
iterator_next_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(this) || as_object(this).kind != .Iterator {
		return UNDEFINED, throw_type(vm, "next method called on incompatible receiver")
	}
	value, done := iterator_step(vm, (^Iterator)(as_object(this))) or_return
	return iterator_result(vm, value, done)
}

// https://262.ecma-international.org/11.0/#sec-createiterresultobject
@(private)
iterator_result :: proc "contextless" (vm: ^VM, value: Value, done: bool) -> (result: Value, ok: bool) {
	o := plain_new(vm)
	(o != nil) or_return
	(entry_add(vm, o, vm.names[.Value], value, PLAIN) != nil) or_return
	(entry_add(vm, o, vm.names[.Done], bool_value(done), PLAIN) != nil) or_return
	return object_value(o), true
}

// The next entry of a Map or Set behind the one with that order. Others may have been deleted or moved since.
@(private)
table_next :: proc "contextless" (vm: ^VM, t: ^Table, index, order: ^u32) -> ^Entry {
	if index^ > 0 && (index^ > t.count || t.entries[index^ - 1].order != order^) {
		low, high := u32(0), t.count // they are sorted by it
		for low < high {
			middle := (low + high) / 2
			if t.entries[middle].order > order^ {
				high = middle
			} else {
				low = middle + 1
			}
		}
		index^ = low
	}
	for index^ < t.count {
		entry := &t.entries[index^]
		index^ += 1
		order^ = entry.order
		if entry.key != HOLE {
			return entry
		}
		vm.fuel -= 1
	}
	return nil
}

@(private)
iterator_step :: proc "contextless" (vm: ^VM, it: ^Iterator) -> (value: Value, done: bool, ok: bool) {
	burn(vm, 1) or_return
	target := it.target
	if target == UNDEFINED {
		return UNDEFINED, true, true
	}
	if is_string(target) {
		s := as_string(target)
		if it.index >= s.length {
			it.target = UNDEFINED
			return UNDEFINED, true, true
		}
		_, units := rune_at(s, int(it.index))
		part := string_slice(vm, s, int(it.index), int(it.index) + units)
		it.index += u32(units)
		return string_value(part), false, part != nil
	}
	if kind := as_object(target).kind; kind == .Map || kind == .Set {
		entry := table_next(vm, &(^Map)(as_object(target)).content, &it.index, &it.order)
		if entry == nil {
			it.target = UNDEFINED
			return UNDEFINED, true, true
		}
		switch it.what {
		case .Keys:   return keep(vm, entry.key), false, true
		case .Values: return keep(vm, entry.key if kind == .Set else entry.value), false, true
		case .Entries:
		}
		pair := array_of(vm, entry.key, entry.key if kind == .Set else entry.value)
		return object_value(pair), false, pair != nil
	}
	length := length_of(vm, target) or_return
	if int(it.index) >= length {
		it.target = UNDEFINED
		return UNDEFINED, true, true
	}
	index := int(it.index)
	it.index += 1
	if it.what == .Keys {
		return count_value(index), false, true
	}
	value = get_index(vm, target, index) or_return
	if it.what == .Entries {
		pair := array_of(vm, count_value(index), value)
		return object_value(pair), false, pair != nil
	}
	return value, false, true
}

@(private="file")
array_iterator :: proc "contextless" (vm: ^VM, this: Value, what: Iterator_Kind) -> (result: Value, ok: bool) {
	o := to_object(vm, this) or_return
	return iterator_new(vm, object_value(o), what)
}

@(private="file")
array_values :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return array_iterator(vm, this, .Values)
}

@(private="file")
array_keys :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return array_iterator(vm, this, .Keys)
}

@(private="file")
array_entries :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return array_iterator(vm, this, .Entries)
}

// -- Making one --

@(private="file")
array_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := proto_for(vm, vm.new_target, .Array) or_return
	a := array_new(vm)
	(a != nil) or_return
	a.proto = proto
	if len(args) == 1 && is_number(args[0]) {
		return object_value(a), set_name(vm, object_value(a), .Length, args[0])
	}
	for v in args {
		array_push(vm, a, v) or_return
	}
	return object_value(a), true
}

@(private="file")
array_is :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return bool_value(is_array(arg(args, 0))), true
}

@(private="file")
array_make_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	a := array_of(vm, ..args)
	return object_value(a), a != nil
}

// https://262.ecma-international.org/11.0/#sec-array.from
@(private="file")
array_from :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	from, f, this_arg := arg(args, 0), arg(args, 1), arg(args, 2)
	if f != UNDEFINED {
		callable_check(vm, f) or_return
	}
	a := array_new(vm)
	(a != nil) or_return
	mark := vm.temps_count
	method := get(vm, from, vm.names[.Iterator]) or_return
	if is_nullish(method) {
		length := length_of(vm, from) or_return
		for i in 0 ..< length {
			vm.temps_count = mark
			burn(vm, 1) or_return
			v := get_index(vm, from, i) or_return
			if f != UNDEFINED {
				v = call(vm, f, this_arg, v, count_value(i)) or_return
			}
			array_push(vm, a, v) or_return
		}
		return object_value(a), true
	}
	iterator, next := iterator_open(vm, from) or_return
	mark = vm.temps_count
	for i := 0;; i += 1 {
		vm.temps_count = mark
		v, done := iterator_next(vm, iterator, next) or_return
		if done {
			return object_value(a), true
		}
		if f != UNDEFINED {
			called: bool
			v, called = call(vm, f, this_arg, v, count_value(i))
			if !called {
				iterator_close(vm, iterator, true)
				return
			}
		}
		array_push(vm, a, v) or_return
	}
}

// -- Going through one --

// What is at an index, if there is anything: there may be in a prototype too.
@(private)
item_at :: proc "contextless" (vm: ^VM, o: ^Object, index: int) -> (v: Value, has: bool, ok: bool) {
	if o.kind == .Array {
		if a := (^Array)(o); index < int(a.count) && a.items[index] != HOLE {
			return keep(vm, a.items[index]), true, true
		}
	}
	key := index_key(vm, index) or_return
	if !has_key(vm, o, key) {
		return UNDEFINED, false, vm.error == .None
	}
	v = get(vm, object_value(o), key) or_return
	return v, true, true
}

// For the methods that call a function for each item
@(private="file")
Walk :: struct {
	o:           ^Object,
	length:      int,
	at:          int, // the next one
	index:       int, // the one that `walk_next` came to
	mark:        int,
	f, this_arg: Value,
	value:       Value,
	is_holey:    bool, // holes count as undefined
}

@(private="file")
walk_begin :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (w: Walk, ok: bool) {
	w.o = to_object(vm, this) or_return
	w.length = length_of(vm, object_value(w.o)) or_return
	w.f, w.this_arg = arg(args, 0), arg(args, 1)
	callable_check(vm, w.f) or_return
	w.mark = vm.temps_count
	return w, true
}

// Finds the next item and calls the function for it. What was noted for the one before is not needed any more.
@(private="file")
walk_next :: proc "contextless" (vm: ^VM, w: ^Walk) -> (result: Value, more: bool, ok: bool) {
	for w.at < w.length {
		vm.temps_count = w.mark
		burn(vm, 1) or_return
		w.index = w.at
		w.at += 1
		has: bool
		w.value, has = item_at(vm, w.o, w.index) or_return
		if !has && !w.is_holey {
			continue
		}
		result = call(vm, w.f, w.this_arg, w.value, count_value(w.index), object_value(w.o)) or_return
		return result, true, true
	}
	return UNDEFINED, false, true
}

@(private="file")
array_for_each :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	w := walk_begin(vm, this, args) or_return
	for {
		_, more := walk_next(vm, &w) or_return
		if !more {
			return UNDEFINED, true
		}
	}
}

@(private="file")
array_map :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	w := walk_begin(vm, this, args) or_return
	a := array_new(vm, min(w.length, 1024))
	(a != nil) or_return
	w.mark = vm.temps_count
	for {
		v, more := walk_next(vm, &w) or_return
		if !more {
			if w.length > int(a.length) { // it ends with holes
				set_name(vm, object_value(a), .Length, count_value(w.length)) or_return
			}
			return object_value(a), true
		}
		array_put(vm, a, w.index, v) or_return
	}
}

@(private="file")
array_filter :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	w := walk_begin(vm, this, args) or_return
	a := array_new(vm)
	(a != nil) or_return
	w.mark = vm.temps_count
	for {
		v, more := walk_next(vm, &w) or_return
		if !more {
			return object_value(a), true
		}
		if to_boolean(v) {
			array_push(vm, a, w.value) or_return
		}
	}
}

@(private="file")
array_some :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	w := walk_begin(vm, this, args) or_return
	for {
		v, more := walk_next(vm, &w) or_return
		if !more || to_boolean(v) {
			return bool_value(more), true
		}
	}
}

@(private="file")
array_every :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	w := walk_begin(vm, this, args) or_return
	for {
		v, more := walk_next(vm, &w) or_return
		if !more || !to_boolean(v) {
			return bool_value(!more), true
		}
	}
}

@(private="file")
array_find :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	w := walk_begin(vm, this, args) or_return
	w.is_holey = true
	for {
		v, more := walk_next(vm, &w) or_return
		if !more || to_boolean(v) {
			return w.value if more else UNDEFINED, true
		}
	}
}

@(private="file")
array_find_index :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	w := walk_begin(vm, this, args) or_return
	w.is_holey = true
	for {
		v, more := walk_next(vm, &w) or_return
		if !more || to_boolean(v) {
			return count_value(w.index if more else -1), true
		}
	}
}

@(private="file")
array_flat_map :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	w := walk_begin(vm, this, args) or_return
	a := array_new(vm)
	(a != nil) or_return
	w.mark = vm.temps_count
	for {
		v, more := walk_next(vm, &w) or_return
		if !more {
			return object_value(a), true
		}
		if is_array(v) {
			items_append(vm, a, as_object(v), false) or_return
		} else {
			array_push(vm, a, v) or_return
		}
	}
}

// https://262.ecma-international.org/11.0/#sec-array.prototype.reduce
// https://262.ecma-international.org/11.0/#sec-array.prototype.reduceright
@(private="file")
fold :: proc "contextless" (vm: ^VM, this: Value, args: []Value, backward: bool) -> (result: Value, ok: bool) {
	w := walk_begin(vm, this, args) or_return
	result = arg(args, 1)
	has_result := len(args) > 1
	// It changes with every round, so it is kept in an array.
	box := array_of(vm, result)
	(box != nil) or_return
	mark := vm.temps_count
	for i in 0 ..< w.length {
		vm.temps_count = mark
		burn(vm, 1) or_return
		index := w.length - 1 - i if backward else i
		v, has := item_at(vm, w.o, index) or_return
		if !has {
			continue
		}
		if has_result {
			result = call(vm, w.f, UNDEFINED, result, v, count_value(index), object_value(w.o)) or_return
		} else {
			result, has_result = v, true
		}
		box.items[0] = result
	}
	if !has_result {
		return UNDEFINED, throw_type(vm, "Reduce of empty array with no initial value")
	}
	return result, true
}

@(private="file")
array_reduce :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return fold(vm, this, args, false)
}

@(private="file")
array_reduce_right :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return fold(vm, this, args, true)
}

// -- Looking for something --

@(private="file")
span_of :: proc "contextless" (vm: ^VM, this: Value) -> (o: ^Object, length: int, ok: bool) {
	o = to_object(vm, this) or_return
	length = length_of(vm, object_value(o)) or_return
	return o, length, true
}

@(private="file")
array_at :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	at := to_index(vm, arg(args, 0), -length - 1, length) or_return
	at += length if at < 0 else 0
	if at < 0 || at >= length {
		return UNDEFINED, true
	}
	return get_index(vm, object_value(o), at)
}

@(private="file")
array_includes :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	from := to_place(vm, arg(args, 1), length, 0) or_return
	mark := vm.temps_count
	for i in from ..< length {
		vm.temps_count = mark
		burn(vm, 1) or_return
		v := get_index(vm, object_value(o), i) or_return
		if same_value_zero(v, arg(args, 0)) {
			return TRUE, true
		}
	}
	return FALSE, true
}

@(private="file")
array_index_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	from := to_place(vm, arg(args, 1), length, 0) or_return
	mark := vm.temps_count
	for i in from ..< length {
		vm.temps_count = mark
		burn(vm, 1) or_return
		v, has := item_at(vm, o, i) or_return
		if has && strict_equal(v, arg(args, 0)) {
			return count_value(i), true
		}
	}
	return int_value(-1), true
}

@(private="file")
array_last_index_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	from := length - 1
	if len(args) > 1 {
		from = to_index(vm, args[1], -length - 1, length - 1) or_return
		from += length if from < 0 else 0
	}
	mark := vm.temps_count
	for i := from; i >= 0; i -= 1 {
		vm.temps_count = mark
		burn(vm, 1) or_return
		v, has := item_at(vm, o, i) or_return
		if has && strict_equal(v, arg(args, 0)) {
			return count_value(i), true
		}
	}
	return int_value(-1), true
}

// -- As text --

// Arrays that are being joined. One in itself is empty text there, as in other engines.
@(private)
Join :: struct {
	o:      ^Object,
	before: ^Join,
}

@(private="file")
array_join :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return joined(vm, this, args, false)
}

// https://262.ecma-international.org/11.0/#sec-array.prototype.sort
@(private="file")
array_to_locale_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return joined(vm, this, nil, true)
}

@(private="file")
joined :: proc "contextless" (vm: ^VM, this: Value, args: []Value, is_locale: bool) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	separator := vm.characters[',']
	if arg(args, 0) != UNDEFINED {
		separator = to_string(vm, args[0]) or_return
	}
	for j := vm.joins; j != nil; j = j.before {
		if j.o == o {
			return vm.names[.Empty], true
		}
	}
	join := Join{o, vm.joins}
	vm.joins = &join
	defer vm.joins = join.before
	b := builder(vm)
	mark := vm.temps_count
	for i in 0 ..< length {
		vm.temps_count = mark
		burn(vm, 1) or_return
		if i > 0 {
			put_string(&b, separator)
		}
		v := get_index(vm, object_value(o), i) or_return
		if !is_nullish(v) {
			if is_locale {
				key := key_of(vm, "toLocaleString") or_return
				method := get(vm, v, key) or_return
				v = call(vm, method, v) or_return
			}
			s := to_string(vm, v) or_return
			put_string(&b, s)
		}
		if b.failed {
			return
		}
	}
	return builder_done(&b)
}

@(private="file")
array_to_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o := to_object(vm, this) or_return
	join := get_name(vm, object_value(o), .Join) or_return
	if !is_callable(join) {
		return object_to_string(vm, object_value(o), nil)
	}
	return call(vm, join, object_value(o))
}

// -- Changing one --

// If all items are there and can change, so that they can be moved at once. `length` is what it was before anything of a
// script could run, such as the valueOf of an argument or a getter, which can make an array shorter.
@(private="file")
is_simple :: proc "contextless" (o: ^Object, length: int) -> bool {
	if o.kind != .Array || o.flags & {.Closed, .Fixed_Length, .Sparse} != {} {
		return false
	}
	return (^Array)(o).count == (^Array)(o).length && int((^Array)(o).count) == length
}

// Moves an item from one index to another, or the hole that is there.
@(private="file")
item_move :: proc "contextless" (vm: ^VM, o: ^Object, from, to: int) -> bool {
	mark := vm.temps_count
	defer vm.temps_count = mark
	burn(vm, 1) or_return
	v, has := item_at(vm, o, from) or_return
	if has {
		return set_index(vm, object_value(o), to, v)
	}
	return item_delete(vm, o, to)
}

@(private="file")
item_delete :: proc "contextless" (vm: ^VM, o: ^Object, index: int) -> bool {
	key := index_key(vm, index) or_return
	delete_key(vm, o, key, true) or_return
	return true
}

@(private="file")
length_set :: proc "contextless" (vm: ^VM, o: ^Object, length: int) -> bool {
	return set_name(vm, object_value(o), .Length, count_value(length))
}

@(private="file")
array_push_all :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	if is_simple(o, length) {
		for v in args {
			array_push(vm, (^Array)(o), v) or_return
		}
		return count_value(length + len(args)), true
	}
	for v, i in args {
		set_index(vm, object_value(o), length + i, v) or_return
	}
	return count_value(length + len(args)), length_set(vm, o, length + len(args))
}

@(private="file")
array_pop :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	if length == 0 {
		return UNDEFINED, length_set(vm, o, 0)
	}
	result = get_index(vm, object_value(o), length - 1) or_return
	if is_simple(o, length) {
		a := (^Array)(o)
		a.count -= 1
		a.length -= 1
		return result, true
	}
	item_delete(vm, o, length - 1) or_return
	return result, length_set(vm, o, length - 1)
}

@(private="file")
array_shift_first :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	if length == 0 {
		return UNDEFINED, length_set(vm, o, 0)
	}
	result = get_index(vm, object_value(o), 0) or_return
	if is_simple(o, length) {
		return result, array_shift(vm, (^Array)(o), 0, 1, 0)
	}
	for i in 1 ..< length {
		item_move(vm, o, i, i - 1) or_return
	}
	item_delete(vm, o, length - 1) or_return
	return result, length_set(vm, o, length - 1)
}

@(private="file")
array_unshift :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	if len(args) == 0 {
		return count_value(length), length_set(vm, o, length)
	}
	places_make(vm, o, length, 0, 0, args) or_return
	return count_value(length + len(args)), true
}

// Takes `remove` items out at `from` and puts others there.
@(private="file")
places_make :: proc "contextless" (vm: ^VM, o: ^Object, length, from, remove: int, items: []Value) -> bool {
	if is_simple(o, length) {
		a := (^Array)(o)
		array_shift(vm, a, from, remove, len(items)) or_return
		copy(a.items[from:from + len(items)], items)
		return true
	}
	if by := len(items) - remove; by < 0 {
		for i in from + remove ..< length {
			item_move(vm, o, i, i + by) or_return
		}
		for i := length; i > length + by; i -= 1 {
			item_delete(vm, o, i - 1) or_return
		}
	} else if by > 0 {
		for i := length; i > from + remove; i -= 1 {
			item_move(vm, o, i - 1, i - 1 + by) or_return
		}
	}
	for v, i in items {
		set_index(vm, object_value(o), from + i, v) or_return
	}
	return length_set(vm, o, length - remove + len(items))
}

@(private="file")
slice_of :: proc "contextless" (vm: ^VM, o: ^Object, from, to: int) -> (a: ^Array, ok: bool) {
	a = array_new(vm, clamp(to - from, 0, 1024))
	(a != nil) or_return
	mark := vm.temps_count
	for i in from ..< to {
		vm.temps_count = mark
		burn(vm, 1) or_return
		v, has := item_at(vm, o, i) or_return
		if has {
			array_put(vm, a, i - from, v) or_return
		}
	}
	a.length = u32(clamp(to - from, int(a.length), LENGTH_MOST))
	return a, true
}

@(private="file")
array_slice :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	from := to_place(vm, arg(args, 0), length, 0) or_return
	to := to_place(vm, arg(args, 1), length, length) or_return
	a := slice_of(vm, o, from, to) or_return
	return object_value(a), true
}

@(private="file")
array_splice :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	from := to_place(vm, arg(args, 0), length, 0) or_return
	remove := 0
	if len(args) == 1 {
		remove = length - from
	} else if len(args) > 1 {
		remove = to_index(vm, args[1], 0, length - from) or_return
	}
	removed := slice_of(vm, o, from, from + remove) or_return
	places_make(vm, o, length, from, remove, args[min(2, len(args)):]) or_return
	return object_value(removed), true
}

@(private="file")
items_append :: proc "contextless" (vm: ^VM, a: ^Array, from: ^Object, holes: bool) -> bool {
	start := int(a.length)
	length := length_of(vm, object_value(from)) or_return
	mark := vm.temps_count
	for i in 0 ..< length {
		vm.temps_count = mark
		burn(vm, 1) or_return
		v, has := item_at(vm, from, i) or_return
		if holes && has {
			array_put(vm, a, start + i, v) or_return
		} else if has {
			array_push(vm, a, v) or_return
		}
	}
	return !holes || length_set(vm, a, start + length)
}

@(private="file")
array_concat :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o := to_object(vm, this) or_return
	a := array_new(vm)
	(a != nil) or_return
	for i in -1 ..< len(args) {
		v := object_value(o) if i < 0 else args[i]
		if is_array(v) {
			items_append(vm, a, as_object(v), true) or_return
		} else {
			array_push(vm, a, v) or_return
		}
	}
	return object_value(a), true
}

// The arrays that it is in are a list and not on the stack, as they can be as deep as they want.
// https://262.ecma-international.org/11.0/#sec-array.prototype.flat
@(private="file")
array_flat :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o := to_object(vm, this) or_return
	deepest := to_index(vm, arg(args, 0), 0, 1 << 30, 1) or_return
	a := array_new(vm)
	(a != nil) or_return
	open := array_of(vm, object_value(o), int_value(0)) // each with the index that comes next
	(open != nil) or_return
	mark := vm.temps_count
	for open.count > 0 {
		vm.temps_count = mark
		burn(vm, 1) or_return
		from, index := as_object(open.items[open.count - 2]), int(as_int(open.items[open.count - 1]))
		length := length_of(vm, object_value(from)) or_return
		if index >= length {
			open.count -= 2
			open.length = open.count
			continue
		}
		open.items[open.count - 1] = int_value(i32(index + 1))
		v, has := item_at(vm, from, index) or_return
		if !has {
			continue
		}
		if is_array(v) && int(open.count) / 2 <= deepest {
			array_push(vm, open, v) or_return
			array_push(vm, open, int_value(0)) or_return
		} else {
			array_push(vm, a, v) or_return
		}
	}
	return object_value(a), true
}

@(private="file")
array_fill :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	from := to_place(vm, arg(args, 1), length, 0) or_return
	to := to_place(vm, arg(args, 2), length, length) or_return
	mark := vm.temps_count
	for i in from ..< to {
		vm.temps_count = mark
		burn(vm, 1) or_return
		set_index(vm, object_value(o), i, arg(args, 0)) or_return
	}
	return object_value(o), true
}

@(private="file")
array_reverse :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	mark := vm.temps_count
	for i in 0 ..< length / 2 {
		vm.temps_count = mark
		burn(vm, 1) or_return
		other := length - 1 - i
		a, has_a := item_at(vm, o, i) or_return
		b, has_b := item_at(vm, o, other) or_return
		if has_b {
			set_index(vm, object_value(o), i, b) or_return
		} else if has_a {
			item_delete(vm, o, i) or_return
		}
		if has_a {
			set_index(vm, object_value(o), other, a) or_return
		} else if has_b {
			item_delete(vm, o, other) or_return
		}
	}
	return object_value(o), true
}

/*
22.1.3.27, as a merge sort from the bottom up, which keeps the order of equal ones. It works on a copy, so whatever the
function does to the array while it runs does no harm. Without a function each item has its text in front of it.
*/
@(private="file")
array_sort :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	f := arg(args, 0)
	if f != UNDEFINED {
		callable_check(vm, f) or_return
	}
	o, length := span_of(vm, this) or_return
	width := 2 if f == UNDEFINED else 1
	from := array_new(vm, min(length, 1024) * width)
	(from != nil) or_return
	undefined := 0
	mark := vm.temps_count
	for i in 0 ..< length {
		vm.temps_count = mark
		burn(vm, 1) or_return
		v, has := item_at(vm, o, i) or_return
		if !has {
			continue
		}
		if v == UNDEFINED {
			undefined += 1
			continue
		}
		if width == 2 {
			s := to_string(vm, v) or_return
			array_push(vm, from, string_value(s)) or_return
		}
		array_push(vm, from, v) or_return
	}
	count := int(from.count) / width
	into := array_of(vm, ..from.items[:from.count])
	(into != nil) or_return
	mark = vm.temps_count
	for run_length := 1; run_length < count; run_length *= 2 {
		for start := 0; start < count; start += run_length * 2 {
			i, j := start, min(start + run_length, count)
			i_end, j_end := j, min(start + run_length * 2, count)
			for at in start ..< j_end {
				vm.temps_count = mark
				burn(vm, 1) or_return
				first := j >= j_end
				if i < i_end && j < j_end {
					x, y := from.items[i * width], from.items[j * width]
					if width == 2 {
						first = string_compare(as_string(x), as_string(y)) <= 0
					} else {
						v := call(vm, f, UNDEFINED, x, y) or_return
						order := to_number(vm, v) or_return
						first = !(order > 0)
					}
				}
				which := i if first else j
				copy(into.items[at * width:(at + 1) * width], from.items[which * width:(which + 1) * width])
				if first {
					i += 1
				} else {
					j += 1
				}
			}
		}
		from, into = into, from
	}
	vm.temps_count = mark
	for i in 0 ..< count {
		set_index(vm, object_value(o), i, from.items[i * width + width - 1]) or_return
	}
	for i in count ..< count + undefined {
		set_index(vm, object_value(o), i, UNDEFINED) or_return
	}
	for i in count + undefined ..< length {
		item_delete(vm, o, i) or_return
	}
	return object_value(o), burn(vm, length)
}
