#+vet !unused-procedures
package js

// Array. Everything works on any object with a length.
// https://262.ecma-international.org/11.0/#sec-array-objects

@(private="file", rodata)
ARRAY_METHODS := [?]Method {
	{"at", array_at, 1}, // 13th edition
	{"concat", array_concat, 1},
	{"copyWithin", array_copy_within, 2},
	{"entries", array_entries, 0},
	{"every", array_every, 1},
	{"fill", array_fill, 1},
	{"filter", array_filter, 1},
	{"find", array_find, 1},
	{"findIndex", array_find_index, 1},
	{"findLast", array_find_last, 1}, // 14th edition, with all below that say so
	{"findLastIndex", array_find_last_index, 1}, // 14th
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
	{"push", array_push_native, 1},
	{"reduce", array_reduce, 1},
	{"reduceRight", array_reduce_right, 1},
	{"reverse", array_reverse, 0},
	{"shift", array_shift_first, 0},
	{"slice", array_slice, 2},
	{"some", array_some, 1},
	{"sort", array_sort, 1},
	{"splice", array_splice, 2},
	{"toLocaleString", array_to_locale_string, 0},
	{"toReversed", array_to_reversed, 0}, // 14th
	{"toSorted", array_to_sorted, 1}, // 14th
	{"toSpliced", array_to_spliced, 2}, // 14th
	{"toString", array_to_string, 0},
	{"unshift", array_unshift, 1},
	{"values", array_values, 0},
	{"with", array_with, 2}, // 14th
}

@(private="file", rodata)
ARRAY_STATICS := [?]Method{{"from", array_from, 1}, {"fromAsync", array_from_async, 1}, {"isArray", array_is, 1}, {"of", array_make_of, 0}}

@(private="file", rodata)
ITERATOR_METHODS := [?]Method{{"next", iterator_next_native, 0}}

@(private)
array_setup :: proc "contextless" (vm: ^VM) -> bool {
	class := class_add(vm, "Array", array_make, 1, .Array, ARRAY_METHODS[:], ARRAY_STATICS[:]) or_return
	vm.names[.Array_Class] = object_value(class)
	species_add(vm, class) or_return
	proto := vm.protos[.Array]
	values := get(vm, object_value(proto), key_of(vm, "values") or_return) or_return
	vm.names[.Array_Values] = values
	(entry_add(vm, proto, vm.names[.Iterator], values, HIDDEN) != nil) or_return

	itself := native_new(vm, vm.names[.Iterator], iterator_itself, 0)
	(itself != nil) or_return
	(entry_add(vm, vm.protos[.Iterator_Base], vm.names[.Iterator], object_value(itself), HIDDEN) != nil) or_return
	NAMES := [?]string{"Array Iterator", "Map Iterator", "Set Iterator", "String Iterator", "RegExp String Iterator"}
	for name, i in NAMES {
		which := Proto(int(Proto.Iterator) + i)
		p := vm.protos[which]
		p.proto = vm.protos[.Iterator_Base]
		methods_add(vm, p, ITERATOR_METHODS[:], int(which)) or_return
		tag_add(vm, p, name) or_return
	}
	// The methods that are not from the start, so that a `with` around an array does not find them
	// https://262.ecma-international.org/14.0/#sec-array.prototype-@@unscopables
	hidden := object_new(vm, Object, .Object, nil)
	(hidden != nil) or_return
	NEW := [?]string{
		"at", "copyWithin", "entries", "fill", "find", "findIndex", "findLast", "findLastIndex", "flat", "flatMap", "includes", "keys",
		"toReversed", "toSorted", "toSpliced", "values",
	}
	for name in NEW {
		value_add(vm, hidden, name, TRUE, PLAIN) or_return
	}
	return entry_add(vm, proto, vm.names[.Unscopables], object_value(hidden), {.Configurable}) != nil
}

/*
Which constructor makes the result of a method: that of the object, or what this says that it wants. This one gives back
the class it was asked on, for all classes that have it.
https://262.ecma-international.org/11.0/#sec-get-array-@@species
*/
@(private)
species_add :: proc "contextless" (vm: ^VM, class: ^Function) -> bool {
	mark := vm.temps_count
	defer vm.temps_count = mark
	f := native_new(vm, vm.names[.Species], iterator_itself, 0)
	(f != nil) or_return
	f.prefix = .Get
	return define_accessor(vm, class, vm.names[.Species], object_value(f), UNDEFINED, {.Configurable})
}

// -- Iterators of our own --
// https://262.ecma-international.org/11.0/#sec-array-iterator-objects
// https://262.ecma-international.org/11.0/#sec-string-iterator-objects
// https://262.ecma-international.org/11.0/#sec-map-iterator-objects
// https://262.ecma-international.org/11.0/#sec-set-iterator-objects

@(private)
iterator_new :: proc "contextless" (vm: ^VM, target: Value, what: Iterator_Kind) -> (v: Value, ok: bool) {
	source := Proto.Iterator
	if is_string(target) {
		source = .String_Iterator
	} else if kind := as_object(target).kind; kind == .Map || kind == .Set {
		source = .Map_Iterator if kind == .Map else .Set_Iterator
	}
	it := object_new(vm, Iterator, .Iterator, vm.protos[source])
	(it != nil) or_return
	it.target, it.what, it.source = target, what, source
	return object_value(it), true
}

// Whether `next` is what does iterator_step
@(private)
iterator_is_own :: proc "contextless" (iterator, next: Value) -> bool {
	if as_object(iterator).kind != .Iterator || !is_callable(next) {
		return false
	}
	f := (^Function)(as_object(next))
	return f.native == iterator_next_native && f.data[0] == int_value(i32((^Iterator)(as_object(iterator)).source))
}

@(private)
iterator_itself :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return this, true
}

@(private="file")
iterator_next_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(this) || !iterator_is_own(this, object_value(vm.callee)) {
		return UNDEFINED, throw_type(vm, "next method called on incompatible receiver")
	}
	value, done := iterator_step(vm, (^Iterator)(as_object(this))) or_return
	return iterator_result(vm, value, done)
}

// https://262.ecma-international.org/11.0/#sec-createiterresultobject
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
	if it.source == .Regexp_Iterator {
		return regexp_iterator_step(vm, it)
	}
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
	index := int(it.index)
	length: int
	if as_object(target).kind == .View { // https://262.ecma-international.org/16.0/#sec-createarrayiterator
		_, length = view_check(vm, target) or_return
	} else {
		length = length_of(vm, target) or_return // which may have called `next` too
	}
	if index >= length {
		it.target = UNDEFINED
		return UNDEFINED, true, true
	}
	it.index = u32(index) + 1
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
	o: ^Object
	if vm.callee.data[0] == int_value(TYPED) {
		o, _ = view_check(vm, this) or_return
	} else {
		o = to_object(vm, this) or_return
	}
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
	is := is_list(vm, arg(args, 0)) or_return
	return bool_value(is), true
}

// What a method makes as its result, whose length is not set yet if it is a plain array. In any other one a script can have
// changed everything whenever it runs, and it may be no array at all, so items are put there with `item_define`.
@(private)
Made :: struct {
	using o:  ^Object,
	is_plain: bool,
}

// Made by that constructor, with those arguments, or a plain array if it is undefined or Array itself.
@(private)
array_by :: proc "contextless" (vm: ^VM, class: Value, args: []Value, length: int) -> (made: Made, ok: bool) {
	if class == UNDEFINED || class == vm.names[.Array_Class] {
		if length > LENGTH_MOST {
			return made, throw_range(vm, "Invalid array length")
		}
		a := array_new(vm, min(length, 1024))
		return {a, true}, a != nil
	}
	v := construct(vm, class, args, class) or_return
	return {as_object(v), false}, true
}

// https://262.ecma-international.org/11.0/#sec-arrayspeciescreate
@(private="file")
array_species :: proc "contextless" (vm: ^VM, o: ^Object, length: int) -> (made: Made, ok: bool) {
	class := UNDEFINED
	if is_list(vm, object_value(o)) or_return {
		class = get_name(vm, object_value(o), .Constructor) or_return
		if is_object(class) {
			class = get_name(vm, class, .Species) or_return
			class = class if class != NULL else UNDEFINED
		}
	}
	return array_by(vm, class, {count_value(length)}, length)
}

// https://262.ecma-international.org/11.0/#sec-createdatapropertyorthrow
@(private)
item_define :: proc "contextless" (vm: ^VM, made: Made, index: int, v: Value) -> bool {
	if made.is_plain && index == int((^Array)(made.o).length) {
		return array_push(vm, (^Array)(made.o), v)
	}
	key := index_key(vm, index) or_return
	return define(vm, made.o, key, v)
}

// https://262.ecma-international.org/11.0/#sec-array.of
@(private="file")
array_make_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	made := array_by(vm, this if is_constructor(this) else UNDEFINED, {count_value(len(args))}, len(args)) or_return
	for v, i in args {
		item_define(vm, made, i, v) or_return
	}
	return object_value(made.o), length_set(vm, made.o, len(args))
}

// https://262.ecma-international.org/11.0/#sec-array.from
@(private="file")
array_from :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	from, f, this_arg := arg(args, 0), arg(args, 1), arg(args, 2)
	if f != UNDEFINED {
		callable_check(vm, f) or_return
	}
	class := this if is_constructor(this) else UNDEFINED
	method := get(vm, from, vm.names[.Iterator]) or_return
	if is_nullish(method) {
		source := to_object(vm, from) or_return
		length := length_of(vm, object_value(source)) or_return
		made := array_by(vm, class, {count_value(length)}, length) or_return
		mark := vm.temps_count
		for i in 0 ..< length {
			vm.temps_count = mark
			burn(vm, 1) or_return
			v := get_index(vm, object_value(source), i) or_return
			if f != UNDEFINED {
				v = call(vm, f, this_arg, v, count_value(i)) or_return
			}
			item_define(vm, made, i, v) or_return
		}
		return object_value(made.o), length_set(vm, made.o, length)
	}
	callable_check(vm, method) or_return
	made := array_by(vm, class, nil, 0) or_return
	iterator, next := iterator_open(vm, from, method) or_return
	mark := vm.temps_count
	for i := 0;; i += 1 {
		vm.temps_count = mark
		v, done := iterator_next(vm, iterator, next) or_return
		if done {
			return object_value(made.o), length_set(vm, made.o, i)
		}
		is_put := true
		if f != UNDEFINED {
			v, is_put = call(vm, f, this_arg, v, count_value(i))
		}
		if !is_put || !item_define(vm, made, i, v) {
			iterator_close(vm, iterator, true)
			return
		}
	}
}

// -- Those that typed arrays have too --

/*
The same procedures, but the function has TYPED as its data. Then `this` has to be a typed array, and it says itself how long it
is, whatever a script put there as its length. All of them look at each item when they come to it.
https://262.ecma-international.org/16.0/#sec-properties-of-the-%typedarrayprototype%-object
*/
@(private="file", rodata)
SHARED_METHODS := [?]Method {
	{"at", array_at, 1},
	{"entries", array_entries, 0},
	{"every", array_every, 1},
	{"find", array_find, 1},
	{"findIndex", array_find_index, 1},
	{"findLast", array_find_last, 1},
	{"findLastIndex", array_find_last_index, 1},
	{"forEach", array_for_each, 1},
	{"includes", array_includes, 1},
	{"indexOf", array_index_of, 1},
	{"join", array_join, 1},
	{"keys", array_keys, 0},
	{"lastIndexOf", array_last_index_of, 1},
	{"reduce", array_reduce, 1},
	{"reduceRight", array_reduce_right, 1},
	{"reverse", array_reverse, 0},
	{"some", array_some, 1},
	{"toLocaleString", array_to_locale_string, 0},
	{"values", array_values, 0},
}

@(private="file")
TYPED :: 1

@(private)
typed_share :: proc "contextless" (vm: ^VM, proto: ^Object) -> bool {
	methods_add(vm, proto, SHARED_METHODS[:], TYPED) or_return
	return method_share(vm, proto, "toString", vm.protos[.Array], vm.names[.To_String])
}

// What a method is called on, and how many items that has
@(private="file")
span_of :: proc "contextless" (vm: ^VM, this: Value, is_written := false) -> (o: ^Object, length: int, ok: bool) {
	if vm.callee.data[0] == int_value(TYPED) {
		return view_check(vm, this, is_written)
	}
	o = to_object(vm, this) or_return
	length = length_of(vm, object_value(o)) or_return
	return o, length, true
}

// -- Going through one --

// What is at an index, if there is anything: there may be in a prototype too.
@(private)
item_at :: proc "contextless" (vm: ^VM, o: ^Object, index: int) -> (v: Value, has: bool, ok: bool) {
	if o.kind == .Array {
		if a := (^Array)(o); index < int(a.count) && a.items[index] != HOLE {
			return keep(vm, a.items[index]), true, true
		}
	} else if o.kind == .Host {
		if item := host_item(o, index); item != HOLE {
			return keep(vm, item), true, true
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
	w.o, w.length = span_of(vm, this) or_return
	w.f, w.this_arg = arg(args, 0), arg(args, 1)
	w.is_holey = w.o.kind == .View && vm.callee.data[0] == int_value(TYPED) // one that is gone meanwhile is undefined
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
		if w.is_holey {
			w.value = get_index(vm, object_value(w.o), w.index) or_return
		} else {
			has: bool
			w.value, has = item_at(vm, w.o, w.index) or_return
			has or_continue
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
	made := array_species(vm, w.o, w.length) or_return
	w.mark = vm.temps_count
	for {
		v, more := walk_next(vm, &w) or_return
		if !more {
			return object_value(made.o), !made.is_plain || length_set(vm, made.o, w.length) // it may end with holes
		}
		item_define(vm, made, w.index, v) or_return
	}
}

@(private="file")
array_filter :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	w := walk_begin(vm, this, args) or_return
	made := array_species(vm, w.o, 0) or_return
	w.mark = vm.temps_count
	count := 0
	for {
		v, more := walk_next(vm, &w) or_return
		if !more {
			return object_value(made.o), true
		}
		if to_boolean(v) {
			item_define(vm, made, count, w.value) or_return
			count += 1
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

// From the end on. The same with findLastIndex: https://262.ecma-international.org/14.0/#sec-array.prototype.findlast
@(private="file")
find_last :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (index: int, v: Value, ok: bool) {
	w := walk_begin(vm, this, args) or_return
	for i := w.length - 1; i >= 0; i -= 1 {
		vm.temps_count = w.mark
		burn(vm, 1) or_return
		v = get_index(vm, object_value(w.o), i) or_return
		is_it := call(vm, w.f, w.this_arg, v, count_value(i), object_value(w.o)) or_return
		if to_boolean(is_it) {
			return i, v, true
		}
	}
	return -1, UNDEFINED, true
}

@(private="file")
array_find_last :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, v := find_last(vm, this, args) or_return
	return v, true
}

@(private="file")
array_find_last_index :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	index, _ := find_last(vm, this, args) or_return
	return count_value(index), true
}

// https://262.ecma-international.org/11.0/#sec-array.prototype.flatmap
@(private="file")
array_flat_map :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	w := walk_begin(vm, this, args) or_return
	made := array_species(vm, w.o, 0) or_return
	w.mark = vm.temps_count
	count := 0
	for {
		v, more := walk_next(vm, &w) or_return
		if !more {
			return object_value(made.o), true
		}
		if is_list(vm, v) or_return {
			count = items_append(vm, made, count, v, false) or_return
		} else {
			item_define(vm, made, count, v) or_return
			count += 1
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
		if !has && !w.is_holey {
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
	if length == 0 { // before the other argument is converted
		return FALSE, true
	}
	from := to_place(vm, arg(args, 1), length, 0) or_return
	mark := vm.temps_count
	for i in from ..< length {
		vm.temps_count = mark
		burn(vm, 1) or_return
		v := get_index(vm, object_value(o), i) or_return
		if same_value_zero(vm, v, arg(args, 0)) {
			return TRUE, true
		}
	}
	return FALSE, true
}

@(private="file")
array_index_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	if length == 0 {
		return int_value(-1), true
	}
	from := to_place(vm, arg(args, 1), length, 0) or_return
	mark := vm.temps_count
	for i in from ..< length {
		vm.temps_count = mark
		burn(vm, 1) or_return
		v, has := item_at(vm, o, i) or_return
		if has && strict_equal(vm, v, arg(args, 0)) {
			return count_value(i), true
		}
	}
	return int_value(-1), true
}

@(private="file")
array_last_index_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	if length == 0 {
		return int_value(-1), true
	}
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
		if has && strict_equal(vm, v, arg(args, 0)) {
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
// https://402.ecma-international.org/12.0/#sup-array.prototype.tolocalestring
@(private="file")
array_to_locale_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return joined(vm, this, args, true)
}

@(private="file")
joined :: proc "contextless" (vm: ^VM, this: Value, args: []Value, is_locale: bool) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	separator := vm.characters[',']
	if !is_locale && arg(args, 0) != UNDEFINED {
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
		if is_int(v) && !is_locale { // without a string for each, of which a long array of numbers would make as many
			buffer: [NUMBER_TEXT]u8
			put_narrow(&b, integer_text(buffer[:], i64(as_int(v))))
		} else if !is_nullish(v) {
			if is_locale {
				key := key_of(vm, "toLocaleString") or_return
				method := get(vm, v, key) or_return
				v = call(vm, method, v, arg(args, 0), arg(args, 1)) or_return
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

// If all items are there and can change, so that they can be moved at once, and new ones meet no setter in a prototype.
// `length` is what it was before anything of a script could run, such as the valueOf of an argument or a getter, which can
// make an array shorter.
@(private="file")
is_simple :: proc "contextless" (o: ^Object, length: int) -> bool {
	if o.kind != .Array || o.flags & {.Closed, .Fixed_Length, .Sparse} != {} {
		return false
	}
	steps := 0
	for p := o.proto; p != nil; p = p.proto {
		steps += 1
		if steps > 8 { // The slow way pays for each.
			return false
		}
		if p.flags & {.Sparse, .Proxy} != {} || p.kind != .Object && (p.kind != .Array || (^Array)(p).count > 0) {
			return false
		}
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

@(private)
length_set :: proc "contextless" (vm: ^VM, o: ^Object, length: int) -> bool {
	return set_name(vm, object_value(o), .Length, count_value(length))
}

// Most numbers above that are no whole ones, and no length: https://262.ecma-international.org/11.0/#sec-tolength
@(private="file")
length_check :: proc "contextless" (vm: ^VM, length: int) -> bool {
	return length < 1 << 53 || throw_type(vm, "The array would be too long")
}

@(private="file")
array_push_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	length_check(vm, length + len(args)) or_return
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
	length_check(vm, length + len(args)) or_return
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

// Copies a part, with its holes.
@(private="file")
slice_of :: proc "contextless" (vm: ^VM, o: ^Object, from, to: int) -> (v: Value, ok: bool) {
	count := max(to - from, 0)
	made := array_species(vm, o, count) or_return
	start := from
	if made.is_plain && is_array(object_value(o)) { // those that are there cannot have getters
		a, into := (^Array)(o), (^Array)(made.o)
		array_room(vm, into, clamp(int(a.count) - from, 0, count)) or_return
		for start < min(to, int(a.count)) && a.items[start] != HOLE {
			into.items[start - from] = a.items[start]
			start += 1
		}
		into.count = u32(start - from)
		into.length = into.count
		burn(vm, int(into.count) >> 3) or_return
	}
	mark := vm.temps_count
	for i in start ..< to {
		vm.temps_count = mark
		burn(vm, 1) or_return
		item, has := item_at(vm, o, i) or_return
		if has {
			item_define(vm, made, i - from, item) or_return
		}
	}
	return object_value(made.o), length_set(vm, made.o, count)
}

@(private="file")
array_slice :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	from := to_place(vm, arg(args, 0), length, 0) or_return
	to := to_place(vm, arg(args, 1), length, length) or_return
	return slice_of(vm, o, from, to)
}

// Where a splice begins, and how many items go
@(private="file")
splice_span :: proc "contextless" (vm: ^VM, args: []Value, length: int) -> (from, remove: int, ok: bool) {
	from = to_place(vm, arg(args, 0), length, 0) or_return
	if len(args) == 1 {
		remove = length - from
	} else if len(args) > 1 {
		remove = to_index(vm, args[1], 0, length - from) or_return
	}
	return from, remove, true
}

@(private="file")
array_splice :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	from, remove := splice_span(vm, args, length) or_return
	items := args[min(2, len(args)):]
	length_check(vm, length - remove + len(items)) or_return
	result = slice_of(vm, o, from, from + remove) or_return
	return result, places_make(vm, o, length, from, remove, items)
}

// Puts all items of something behind the ones that are there, and says how many there are then. Holes stay holes, or are left
// out.
@(private="file")
items_append :: proc "contextless" (vm: ^VM, made: Made, start: int, from: Value, holes: bool) -> (count: int, ok: bool) {
	count = start
	length := length_of(vm, from) or_return
	length_check(vm, start + length) or_return
	mark := vm.temps_count
	for i in 0 ..< length {
		vm.temps_count = mark
		burn(vm, 1) or_return
		v, has := item_at(vm, as_object(from), i) or_return
		if has {
			item_define(vm, made, start + i if holes else count, v) or_return
			count += 1
		}
	}
	return start + length if holes else count, true
}

// https://262.ecma-international.org/11.0/#sec-isconcatspreadable
@(private="file")
is_spreadable :: proc "contextless" (vm: ^VM, v: Value) -> (spreadable: bool, ok: bool) {
	if !is_object(v) {
		return false, true
	}
	how := get_name(vm, v, .Is_Concat_Spreadable) or_return
	if how != UNDEFINED {
		return to_boolean(how), true
	}
	return is_list(vm, v)
}

@(private="file")
array_concat :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o := to_object(vm, this) or_return
	made := array_species(vm, o, 0) or_return
	count := 0
	for i in -1 ..< len(args) {
		v := object_value(o) if i < 0 else args[i]
		spreadable := is_spreadable(vm, v) or_return
		if spreadable {
			count = items_append(vm, made, count, v, true) or_return
		} else {
			length_check(vm, count + 1) or_return
			item_define(vm, made, count, v) or_return
			count += 1
		}
	}
	return object_value(made.o), length_set(vm, made.o, count)
}

// The arrays that it is in are a list and not on the stack, as they can be as deep as they want.
// https://262.ecma-international.org/11.0/#sec-array.prototype.flat
@(private="file")
array_flat :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	Level :: struct {
		from, index, length: Value,
	}
	o, length := span_of(vm, this) or_return
	deepest := to_index(vm, arg(args, 0), 0, 1 << 30, 1) or_return
	made := array_species(vm, o, 0) or_return
	open := array_of(vm, object_value(o), int_value(0), count_value(length))
	(open != nil) or_return
	count := 0
	mark := vm.temps_count
	for open.count > 0 {
		vm.temps_count = mark
		burn(vm, 1) or_return
		level := (^Level)(&open.items[open.count - 3])
		from, index := level.from, int(as_number(level.index))
		if index >= int(as_number(level.length)) {
			open.count -= 3
			open.length = open.count
			continue
		}
		level.index = count_value(index + 1)
		v, has := item_at(vm, as_object(from), index) or_return
		if !has {
			continue
		}
		if int(open.count) / 3 <= deepest && (is_list(vm, v) or_return) {
			inner := length_of(vm, v) or_return
			array_push_all(vm, open, v, int_value(0), count_value(inner)) or_return
		} else {
			item_define(vm, made, count, v) or_return
			count += 1
		}
	}
	return object_value(made.o), true
}

// https://262.ecma-international.org/11.0/#sec-array.prototype.copywithin
@(private="file")
array_copy_within :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	to := to_place(vm, arg(args, 0), length, 0) or_return
	from := to_place(vm, arg(args, 1), length, 0) or_return
	end := to_place(vm, arg(args, 2), length, length) or_return
	count := min(end - from, length - to)
	for i in 0 ..< count {
		at := count - 1 - i if from < to && to < from + count else i
		item_move(vm, o, from + at, to + at) or_return
	}
	return object_value(o), true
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
	o, length := span_of(vm, this, is_written = true) or_return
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
22.1.3.27, which keeps the order of equal ones. It works on a copy, so whatever the function does to the array while it runs
does no harm. Without a function each item has its text in front of it. Holes are left out, or count as undefined, which comes
last and is not in the list either.
*/
@(private)
sorted :: proc "contextless" (vm: ^VM, o: ^Object, length: int, f: Value, skip_holes: bool) -> (list: ^Array, width, count, undefined: int, ok: bool) {
	width = 2 if f == UNDEFINED else 1
	list = array_new(vm, min(length, 1024) * width)
	(list != nil) or_return
	mark := vm.temps_count
	for i in 0 ..< length {
		vm.temps_count = mark
		burn(vm, 1) or_return
		v: Value
		if skip_holes {
			has: bool
			v, has = item_at(vm, o, i) or_return
			has or_continue
		} else {
			v = get_index(vm, object_value(o), i) or_return // A Proxy is not asked whether it has it.
		}
		if v == UNDEFINED {
			undefined += 1
			continue
		}
		array_push(vm, list, v) or_return
		if width == 2 {
			array_push(vm, list, UNDEFINED) or_return
		}
	}
	count = int(list.count) / width
	if width == 2 {
		for i in 0 ..< count {
			vm.temps_count = mark
			burn(vm, 1) or_return
			v := list.items[i * 2]
			s := to_string(vm, v) or_return
			list.items[i * 2], list.items[i * 2 + 1] = string_value(s), v
		}
	}
	runs_sort(vm, f, list, width, count) or_return
	return list, width, count, undefined, true
}

// Whether `later` has to come before `earlier`. This is the order in which all browsers give the two to the function, and
// those of many sites are no real order, so that it shows.
@(private="file")
is_before :: #force_inline proc "contextless" (vm: ^VM, f, later, earlier: Value) -> (before: bool, ok: bool) {
	burn(vm, 1) or_return
	if f == UNDEFINED {
		return string_compare(vm, as_string(later), as_string(earlier)) < 0, true
	}
	mark := vm.temps_count
	v := call(vm, f, UNDEFINED, later, earlier) or_return
	order := to_number(vm, v) or_return
	vm.temps_count = mark
	return order < 0, true
}

/*
Sorts runs that are there already, or short ones that are made by insertion, and merges two as soon as the left one is less
than twice as long. So those on `runs` halve in length, which are 32 at most, and n items need about n log n steps. What is
in order already needs n. The function never sees the list, so nothing moves while it runs.
*/
@(private="file")
runs_sort :: proc "contextless" (vm: ^VM, f: Value, list: ^Array, width, count: int) -> bool {
	SHORT :: 32 // our choice
	TINY  :: 16 // with less there is only insertion, with the same steps as in V8
	items := list.items
	into: [^]Value // room for the left one of two runs
	runs: [64]int // where they begin
	depth := 0
	for start := 0; start < count; {
		most := min(start + SHORT, count)
		end := start + 1
		if count >= TINY && end < count { // a run that is there
			falls := is_before(vm, f, items[end * width], items[start * width]) or_return
			for end += 1; end < count; end += 1 {
				before := is_before(vm, f, items[end * width], items[(end - 1) * width]) or_return
				if before != falls {
					break
				}
			}
			if falls {
				for i, j := start, end - 1; i < j; i, j = i + 1, j - 1 {
					item_swap(items, width, i, j)
				}
				burn(vm, (end - start) >> 3) or_return
			}
		}
		for ; end < most; end += 1 {
			low, high := start, end
			for low < high {
				middle := (low + high) >> 1
				if is_before(vm, f, items[end * width], items[middle * width]) or_return {
					high = middle
				} else {
					low = middle + 1
				}
			}
			for i := end; i > low; i -= 1 {
				item_swap(items, width, i, i - 1)
			}
		}
		runs[depth] = start
		depth += 1
		start = end
		for depth > 1 && (start == count || runs[depth - 1] - runs[depth - 2] < 2 * (start - runs[depth - 1])) {
			if into == nil {
				room := array_of(vm, ..items[:count * width])
				(room != nil) or_return
				into = room.items
			}
			runs_merge(vm, f, items, into, width, runs[depth - 2], runs[depth - 1], start) or_return
			depth -= 1
		}
	}
	return true
}

@(private="file")
item_swap :: #force_inline proc "contextless" (items: [^]Value, width, a, b: int) {
	for k in 0 ..< width {
		items[a * width + k], items[b * width + k] = items[b * width + k], items[a * width + k]
	}
}

// Two runs, one behind the other, become one. All values are in one of the two rooms the whole time, which keeps them.
@(private="file")
runs_merge :: proc "contextless" (vm: ^VM, f: Value, items, into: [^]Value, width, start, middle, end: int) -> bool {
	if !(is_before(vm, f, items[middle * width], items[(middle - 1) * width]) or_return) {
		return true // They are in order.
	}
	burn(vm, (middle - start) >> 2) or_return
	copy(into[start * width:middle * width], items[start * width:middle * width])
	i, j := start, middle
	for at := start; i < middle; at += 1 {
		from, which := into, i
		if j < end && (is_before(vm, f, items[j * width], into[i * width]) or_return) {
			from, which = items, j
			j += 1
		} else {
			i += 1
		}
		for k in 0 ..< width {
			items[at * width + k] = from[which * width + k]
		}
	}
	return true
}

@(private)
order_check :: proc "contextless" (vm: ^VM, f: Value) -> bool {
	return f == UNDEFINED || callable_check(vm, f)
}

@(private="file")
array_sort :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	order_check(vm, arg(args, 0)) or_return
	o, length := span_of(vm, this) or_return
	if length <= 1 {
		return object_value(o), true
	}
	list, width, count, undefined := sorted(vm, o, length, arg(args, 0), true) or_return
	mark := vm.temps_count
	for i in 0 ..< length {
		vm.temps_count = mark
		burn(vm, 1) or_return
		if i < count + undefined {
			set_index(vm, object_value(o), i, list.items[i * width + width - 1] if i < count else UNDEFINED) or_return
		} else {
			item_delete(vm, o, i) or_return
		}
	}
	return object_value(o), true
}

// -- Changing a copy, from the 14th edition on --

// A plain array cannot be longer.
@(private="file")
copy_check :: proc "contextless" (vm: ^VM, length: int) -> bool {
	return length <= LENGTH_MOST || throw_range(vm, "Invalid array length")
}

// https://262.ecma-international.org/14.0/#sec-array.prototype.tosorted
@(private="file")
array_to_sorted :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	order_check(vm, arg(args, 0)) or_return
	o, length := span_of(vm, this) or_return
	copy_check(vm, length) or_return
	list, width, count, undefined := sorted(vm, o, length, arg(args, 0), false) or_return
	a := array_new(vm, count + undefined)
	(a != nil) or_return
	for i in 0 ..< count + undefined {
		array_push(vm, a, list.items[i * width + width - 1] if i < count else UNDEFINED) or_return
	}
	return object_value(a), true
}

// Behind what is in `a` already
@(private="file")
copy_items :: proc "contextless" (vm: ^VM, a: ^Array, o: ^Object, from, to: int, backward := false) -> bool {
	mark := vm.temps_count
	for i in from ..< to {
		vm.temps_count = mark
		burn(vm, 1) or_return
		v := get_index(vm, object_value(o), from + to - 1 - i if backward else i) or_return
		array_push(vm, a, v) or_return
	}
	return true
}

// https://262.ecma-international.org/14.0/#sec-array.prototype.toreversed
@(private="file")
array_to_reversed :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	copy_check(vm, length) or_return
	a := array_new(vm, min(length, 1024))
	(a != nil) or_return
	return object_value(a), copy_items(vm, a, o, 0, length, true)
}

// https://262.ecma-international.org/14.0/#sec-array.prototype.tospliced
@(private="file")
array_to_spliced :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	from, remove := splice_span(vm, args, length) or_return
	items := args[min(2, len(args)):]
	length_check(vm, length - remove + len(items)) or_return
	copy_check(vm, length - remove + len(items)) or_return
	a := array_new(vm, min(length - remove + len(items), 1024))
	(a != nil) or_return
	copy_items(vm, a, o, 0, from) or_return
	for v in items {
		array_push(vm, a, v) or_return
	}
	return object_value(a), copy_items(vm, a, o, from + remove, length)
}

// https://262.ecma-international.org/14.0/#sec-array.prototype.with
@(private="file")
array_with :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, length := span_of(vm, this) or_return
	at := to_index(vm, arg(args, 0), -length - 1, length) or_return
	at += length if at < 0 else 0
	if at < 0 || at >= length {
		return UNDEFINED, throw_range(vm, "Invalid index")
	}
	copy_check(vm, length) or_return
	a := array_new(vm, min(length, 1024))
	(a != nil) or_return
	copy_items(vm, a, o, 0, at) or_return
	array_push(vm, a, arg(args, 1)) or_return
	return object_value(a), copy_items(vm, a, o, at + 1, length)
}