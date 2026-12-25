#+vet !unused-procedures
package js

import "lib:math"

/*
Iterator: its methods, which work on anything with a `next`, and what the lazy ones of them give.
https://262.ecma-international.org/17.0/#sec-iterator-objects

The specification has a generator for each lazy one. Here it is an Iterator_Helper, plain data that says how far it is, so
there is no stack to be kept. A loop over one goes through `helper_step`, without a call or an object for each value.
*/

@(private)
Helper_Kind :: enum u8 {
	Wrapped, // by Iterator.from: it only passes on
	Map,
	Filter,
	Take,
	Drop,
	Flat_Map,
	Chunks,
	Windows,
	Concat,
	Zip,
}

@(private)
Helper_State :: enum u8 {
	Start,
	Suspended,
	Running,
	Done,
}

@(private)
Zip_Mode :: enum u8 {
	Shortest,
	Longest,
	Strict,
}

Iterator_Helper :: struct {
	using object:     Object,
	iterator, next:   Value, // what it goes through, or UNDEFINED if there is nothing to be closed
	inner:            Value, // of Flat_Map and Concat: what it goes through at the moment, or UNDEFINED
	inner_next:       Value,
	function:         Value,
	items:            ^Array, // of Chunks and Windows: what it has so far. Concat: methods and what they open. Zip: iterators, each with its next
	padding, keys:    ^Array, // of Zip. `keys` is nil if it gives arrays
	count:            int, // of the values that it got, or the next one of `items` for Concat
	left:             int, // values that may still come or have to go, or LIMITLESS. Of Chunks and Windows, how many go together
	what:             Helper_Kind,
	state:            Helper_State,
	mode:             Zip_Mode,
	has_partial:      bool, // Windows: gives what there is if that is less than a window
}

@(private="file")
LIMITLESS :: max(int)

@(private="file", rodata)
ITERATOR_METHODS := [?]Method {
	{"chunks", iterator_chunks, 1},
	{"drop", iterator_drop, 1},
	{"every", iterator_every, 1},
	{"filter", iterator_filter, 1},
	{"find", iterator_find, 1},
	{"flatMap", iterator_flat_map, 1},
	{"forEach", iterator_for_each, 1},
	{"includes", iterator_includes, 1},
	{"join", iterator_join, 1},
	{"map", iterator_map, 1},
	{"reduce", iterator_reduce, 1},
	{"some", iterator_some, 1},
	{"take", iterator_take, 1},
	{"toArray", iterator_to_array, 0},
	{"windows", iterator_windows, 1},
}

@(private="file", rodata)
ITERATOR_STATICS := [?]Method {
	{"concat", iterator_concat, 0},
	{"from", iterator_from, 1},
	{"zip", iterator_zip, 1},
	{"zipKeyed", iterator_zip_keyed, 1},
}

@(private="file", rodata)
HELPER_METHODS := [?]Method{{"next", helper_next, 0}, {"return", helper_return, 0}}

@(private="file", rodata)
WRAP_METHODS := [?]Method{{"next", wrap_next, 0}, {"return", wrap_return, 0}}

@(private)
iterator_setup :: proc "contextless" (vm: ^VM) -> bool {
	base := vm.protos[.Iterator_Base]
	class := native_new(vm, key_of(vm, "Iterator") or_return, iterator_make, 0)
	(class != nil) or_return
	class.is_maker = true
	vm.names[.Iterator_Class] = object_value(class)
	value_add(vm, vm.global, "Iterator", object_value(class), HIDDEN) or_return
	(entry_add(vm, class, vm.names[.Prototype], object_value(base), {}) != nil) or_return
	methods_add(vm, class, ITERATOR_STATICS[:]) or_return
	methods_add(vm, base, ITERATOR_METHODS[:]) or_return
	for name in ([2]Name{.Constructor, .To_String_Tag}) {
		getter, setter := native_new(vm, vm.names[name], iterator_field, 0), native_new(vm, vm.names[name], iterator_field_set, 1)
		(getter != nil && setter != nil) or_return
		getter.prefix, setter.prefix = .Get, .Set
		getter.data[0], setter.data[0] = vm.names[name], vm.names[name]
		define_accessor(vm, base, vm.names[name], object_value(getter), object_value(setter), {.Configurable}) or_return
	}
	for proto in ([2]Proto{.Iterator_Helper, .Iterator_Wrap}) {
		vm.protos[proto].proto = base
	}
	proto := vm.protos[.Iterator_Helper]
	methods_add(vm, proto, HELPER_METHODS[:]) or_return
	vm.names[.Helper_Next] = get_name(vm, object_value(proto), .Next) or_return
	tag_add(vm, proto, "Iterator Helper") or_return
	return methods_add(vm, vm.protos[.Iterator_Wrap], WRAP_METHODS[:])
}

// https://262.ecma-international.org/17.0/#sec-iterator
@(private="file")
iterator_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.new_target == UNDEFINED || vm.new_target == object_value(vm.callee) {
		return UNDEFINED, throw_type(vm, "Abstract class Iterator not directly constructable")
	}
	o := object_new(vm, Object, .Object, proto_for(vm, vm.new_target, .Iterator_Base) or_return)
	return object_value(o), o != nil
}

// https://262.ecma-international.org/17.0/#sec-get-iterator.prototype.constructor
// https://262.ecma-international.org/17.0/#sec-get-iterator.prototype-%25symbol.tostringtag%25
@(private="file")
iterator_field :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.callee.data[0] == vm.names[.Constructor] {
		return vm.names[.Iterator_Class], true
	}
	s := string_static(vm, "Iterator")
	return string_value(s), s != nil
}

// As if they were properties that cannot be written, but only of the prototype itself: libraries write to what inherits them.
// https://262.ecma-international.org/17.0/#sec-SetterThatIgnoresPrototypeProperties
@(private="file")
iterator_field_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	key := vm.callee.data[0]
	if !is_object(this) || this == object_value(vm.protos[.Iterator_Base]) {
		buffer: [64]u8
		return UNDEFINED, throw_type(vm, "Cannot assign to read only property '%s' of object", key_text(key, buffer[:]))
	}
	_, has := find_own(vm, as_object(this), key)
	(vm.error == .None) or_return
	if has {
		return UNDEFINED, set(vm, this, key, arg(args, 0))
	}
	return UNDEFINED, define(vm, as_object(this), key, arg(args, 0))
}

// -- Steps that several of them take --

// `next` of something that is an iterator already, as `iterator_open` gives it
// https://262.ecma-international.org/17.0/#sec-getiteratordirect
@(private)
iterator_direct :: proc "contextless" (vm: ^VM, iterator: Value) -> (next: Value, ok: bool) {
	next = get_name(vm, iterator, .Next) or_return
	if iterator_is_own(iterator, next) {
		return UNDEFINED, true
	}
	return next if next != UNDEFINED else NULL, true // a mistake only when it is called
}

// A method that may be missing, which is undefined then
// https://262.ecma-international.org/17.0/#sec-getmethod
@(private)
method_of :: proc "contextless" (vm: ^VM, from, key: Value) -> (method: Value, ok: bool) {
	method = get(vm, from, key) or_return
	if is_nullish(method) {
		return UNDEFINED, true
	}
	return method, callable_check(vm, method)
}

// Goes on without a look at the value, which a script could notice.
// https://262.ecma-international.org/17.0/#sec-iteratorstep
@(private="file")
iterator_skip :: proc "contextless" (vm: ^VM, iterator, next: Value) -> (done: bool, ok: bool) {
	if next == UNDEFINED || next == vm.names[.Generator_Next] || next == vm.names[.Helper_Next] {
		_, done = iterator_next(vm, iterator, next) or_return
		return done, true
	}
	result := call(vm, next, iterator) or_return
	if !is_object(result) {
		return false, throw_type(vm, "Iterator result is not an object")
	}
	return to_boolean(get_name(vm, result, .Done) or_return), true
}

// https://262.ecma-international.org/17.0/#sec-getiteratorflattenable
@(private="file")
iterator_flatten :: proc "contextless" (vm: ^VM, from: Value, takes_strings: bool) -> (iterator: Value, ok: bool) {
	if !is_object(from) && !(takes_strings && is_string(from)) {
		buffer: [64]u8
		return UNDEFINED, throw_type(vm, "%s is not an object", value_text(from, buffer[:]))
	}
	method := method_of(vm, from, vm.names[.Iterator]) or_return
	iterator = from
	if method != UNDEFINED {
		iterator = call(vm, method, from) or_return
	}
	if !is_object(iterator) {
		return UNDEFINED, throw_type(vm, "Result of the Symbol.iterator method is not an object")
	}
	return iterator, true
}

@(private="file")
iterator_check :: proc "contextless" (vm: ^VM, this: Value) -> bool {
	return is_object(this) || throw_type(vm, "Iterator.prototype method called on non-object")
}

// Something was thrown, and the iterator is told that nobody wants more. It is always false.
@(private="file")
fail :: proc "contextless" (vm: ^VM, iterator: Value) -> bool {
	iterator_close(vm, iterator, true)
	return false
}

// What a method with a function as its argument goes through
@(private="file")
iterated_with :: proc "contextless" (vm: ^VM, this, f: Value) -> (next: Value, ok: bool) {
	iterator_check(vm, this) or_return
	if !callable_check(vm, f) {
		return UNDEFINED, fail(vm, this)
	}
	return iterator_direct(vm, this)
}

@(private="file")
helper_new :: proc "contextless" (vm: ^VM, what: Helper_Kind, iterator := UNDEFINED, next := UNDEFINED) -> (h: ^Iterator_Helper, ok: bool) {
	h = object_new(vm, Iterator_Helper, .Iterator_Helper, vm.protos[.Iterator_Wrap if what == .Wrapped else .Iterator_Helper])
	(h != nil) or_return
	h.what, h.iterator, h.next = what, iterator, next
	return h, true
}

// -- Lazy ones --

@(private="file")
helper_by_function :: proc "contextless" (vm: ^VM, this: Value, args: []Value, what: Helper_Kind) -> (result: Value, ok: bool) {
	next := iterated_with(vm, this, arg(args, 0)) or_return
	h := helper_new(vm, what, this, next) or_return
	h.function = args[0]
	return object_value(h), true
}

// https://262.ecma-international.org/17.0/#sec-iterator.prototype.map
@(private="file")
iterator_map :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return helper_by_function(vm, this, args, .Map)
}

// https://262.ecma-international.org/17.0/#sec-iterator.prototype.filter
@(private="file")
iterator_filter :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return helper_by_function(vm, this, args, .Filter)
}

// https://262.ecma-international.org/17.0/#sec-iterator.prototype.flatmap
@(private="file")
iterator_flat_map :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return helper_by_function(vm, this, args, .Flat_Map)
}

@(private="file")
helper_by_limit :: proc "contextless" (vm: ^VM, this: Value, args: []Value, what: Helper_Kind) -> (result: Value, ok: bool) {
	iterator_check(vm, this) or_return
	limit, is_number := to_number(vm, arg(args, 0))
	if !is_number {
		return UNDEFINED, fail(vm, this)
	}
	if limit != limit || limit <= -1 || limit > 1 << 53 - 1 && limit != math.INF {
		throw_range(vm, "The limit must be from 0 to 9007199254740991")
		return UNDEFINED, fail(vm, this)
	}
	next := iterator_direct(vm, this) or_return
	h := helper_new(vm, what, this, next) or_return
	h.left = int(limit) if limit != math.INF else LIMITLESS
	return object_value(h), true
}

// https://tc39.es/ecma262/#sec-iterator.prototype.take
@(private="file")
iterator_take :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return helper_by_limit(vm, this, args, .Take)
}

// https://tc39.es/ecma262/#sec-iterator.prototype.drop
@(private="file")
iterator_drop :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return helper_by_limit(vm, this, args, .Drop)
}

@(private="file")
is_whole :: proc "contextless" (v: Value) -> bool {
	return is_int(v) || is_number(v) && abs(as_number(v)) < math.INF && math.trunc(as_number(v)) == as_number(v)
}

// How many values go together
@(private="file")
size_check :: proc "contextless" (vm: ^VM, v: Value) -> (size: int, ok: bool) {
	if !is_whole(v) {
		return 0, throw_type(vm, "The size must be a whole number")
	}
	if as_number(v) < 1 || as_number(v) > 1 << 32 - 1 {
		return 0, throw_range(vm, "The size must be from 1 to 4294967295")
	}
	return int(as_number(v)), true
}

// https://tc39.es/proposal-iterator-chunking/#sec-iterator.prototype.chunks
@(private="file")
iterator_chunks :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	iterator_check(vm, this) or_return
	size, is_size := size_check(vm, arg(args, 0))
	if !is_size {
		return UNDEFINED, fail(vm, this)
	}
	next := iterator_direct(vm, this) or_return
	h := helper_new(vm, .Chunks, this, next) or_return
	h.left = size
	return object_value(h), true
}

// https://tc39.es/proposal-iterator-chunking/#sec-iterator.prototype.windows
@(private="file")
iterator_windows :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	iterator_check(vm, this) or_return
	size, is_size := size_check(vm, arg(args, 0))
	if !is_size {
		return UNDEFINED, fail(vm, this)
	}
	NAMES := [?]string{"only-full", "allow-partial"}
	which := 0
	if arg(args, 1) != UNDEFINED {
		which = text_index(args[1], NAMES[:])
		if which < 0 {
			throw_type(vm, "The second argument must be 'only-full' or 'allow-partial'")
			return UNDEFINED, fail(vm, this)
		}
	}
	next := iterator_direct(vm, this) or_return
	h := helper_new(vm, .Windows, this, next) or_return
	h.left, h.has_partial = size, which == 1
	return object_value(h), true
}

// Which of these texts a value is, or -1. All of them are in ASCII.
@(private)
text_index :: proc "contextless" (v: Value, texts: []string) -> int {
	if is_string(v) && .Wide not_in as_string(v).flags {
		s := as_string(v)
		for text, i in texts {
			if string(narrow(s)[:s.length]) == text {
				return i
			}
		}
	}
	return -1
}

// https://262.ecma-international.org/17.0/#sec-iterator.concat
@(private="file")
iterator_concat :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	h := helper_new(vm, .Concat) or_return
	h.items = array_new(vm, len(args) * 2)
	(h.items != nil) or_return
	mark := vm.temps_count
	for v in args {
		vm.temps_count = mark
		if !is_object(v) {
			return UNDEFINED, throw_type(vm, "Iterator.concat called with something that is not an object")
		}
		method := get(vm, v, vm.names[.Iterator]) or_return
		callable_check(vm, method) or_return
		array_push_all(vm, h.items, method, v) or_return
	}
	return object_value(h), true
}

// https://262.ecma-international.org/17.0/#sec-iterator.from
@(private="file")
iterator_from :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	iterator := iterator_flatten(vm, arg(args, 0), true) or_return
	next := get_name(vm, iterator, .Next) or_return // called as it is, so not that of iterator_direct
	if has_instance(vm, vm.names[.Iterator_Class], iterator) or_return {
		return iterator, true
	}
	h := helper_new(vm, .Wrapped, iterator, next) or_return
	return object_value(h), true
}

// -- Several at once --

@(private="file")
zip_options :: proc "contextless" (vm: ^VM, args: []Value) -> (mode: Zip_Mode, padding: Value, ok: bool) {
	if !is_object(arg(args, 0)) {
		throw_type(vm, "Iterator.zip called on non-object")
		return
	}
	options := arg(args, 1)
	if options == UNDEFINED {
		return .Shortest, UNDEFINED, true
	}
	if !is_object(options) {
		throw_type(vm, "The options are not an object")
		return
	}
	v := get(vm, options, key_of(vm, "mode") or_return) or_return
	if v != UNDEFINED {
		NAMES := [?]string{"shortest", "longest", "strict"}
		which := text_index(v, NAMES[:])
		if which < 0 {
			throw_type(vm, "The mode must be 'shortest', 'longest' or 'strict'")
			return
		}
		mode = Zip_Mode(which)
	}
	if mode == .Longest {
		padding = get(vm, options, key_of(vm, "padding") or_return) or_return
		if padding != UNDEFINED && !is_object(padding) {
			throw_type(vm, "The padding is not an object")
			return
		}
	}
	return mode, padding, true
}

// Closes all that are still open, the last one first. What is thrown first counts, also if that was before.
// https://262.ecma-international.org/17.0/#sec-iteratorcloseall
@(private="file")
close_all :: proc "contextless" (vm: ^VM, items: ^Array) -> bool {
	mark := vm.temps_count
	for i := int(items.count) - 2; i >= 0; i -= 2 {
		vm.temps_count = mark
		if iterator := items.items[i]; iterator != UNDEFINED {
			items.items[i] = UNDEFINED
			keep(vm, iterator)
			iterator_close(vm, iterator)
		}
	}
	return vm.error == .None
}

// Puts one more iterator into the list.
@(private="file")
zip_add :: proc "contextless" (vm: ^VM, items: ^Array, from: Value) -> bool {
	iterator := iterator_flatten(vm, from, false) or_return
	next := iterator_direct(vm, iterator) or_return
	return array_push_all(vm, items, iterator, next)
}

// https://tc39.es/ecma262/#sec-iterator.zip
@(private="file")
iterator_zip :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	mode, padding := zip_options(vm, args) or_return
	h := helper_new(vm, .Zip) or_return
	h.mode, h.items = mode, array_new(vm)
	(h.items != nil) or_return
	input, input_next := iterator_open(vm, args[0]) or_return
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		v, done, stepped := iterator_next(vm, input, input_next)
		if !stepped {
			return UNDEFINED, close_all(vm, h.items)
		}
		if done {
			break
		}
		if !zip_add(vm, h.items, v) {
			close_all(vm, h.items)
			return UNDEFINED, fail(vm, input)
		}
	}
	if mode != .Longest {
		return object_value(h), true
	}
	h.padding = array_new(vm)
	(h.padding != nil) or_return
	if !padding_read(vm, h, padding) {
		return UNDEFINED, close_all(vm, h.items)
	}
	return object_value(h), true
}

@(private="file")
padding_read :: proc "contextless" (vm: ^VM, h: ^Iterator_Helper, padding: Value) -> bool {
	iterator, next: Value
	is_open := padding != UNDEFINED
	if is_open {
		iterator, next = iterator_open(vm, padding) or_return
	}
	mark := vm.temps_count
	for _ in 0 ..< h.items.count / 2 {
		vm.temps_count = mark
		burn(vm, 1) or_return
		v := UNDEFINED
		if is_open {
			done: bool
			v, done = iterator_next(vm, iterator, next) or_return
			is_open = !done
		}
		array_push(vm, h.padding, v) or_return
	}
	return !is_open || iterator_close(vm, iterator)
}

// https://tc39.es/ecma262/#sec-iterator.zipkeyed
@(private="file")
iterator_zip_keyed :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	mode, padding := zip_options(vm, args) or_return
	h := helper_new(vm, .Zip) or_return
	h.mode, h.items = mode, array_new(vm)
	(h.items != nil) or_return
	h.keys = array_new(vm)
	(h.keys != nil) or_return
	from := as_object(args[0])
	lists: [2]^Array
	lists[0] = own_keys(vm, from, .All_Strings, true) or_return
	lists[1] = own_keys(vm, from, .Symbols) or_return
	mark := vm.temps_count
	for list in lists {
		for i in 0 ..< list.count {
			vm.temps_count = mark
			if !zip_add_key(vm, h, from, list.items[i]) {
				return UNDEFINED, close_all(vm, h.items)
			}
		}
	}
	if mode != .Longest {
		return object_value(h), true
	}
	h.padding = array_new(vm)
	(h.padding != nil) or_return
	for i in 0 ..< h.keys.count {
		vm.temps_count = mark
		v, has := UNDEFINED, true
		if padding != UNDEFINED {
			v, has = get(vm, padding, h.keys.items[i])
		}
		if !has || !array_push(vm, h.padding, v) {
			return UNDEFINED, close_all(vm, h.items)
		}
	}
	return object_value(h), true
}

@(private="file")
zip_add_key :: proc "contextless" (vm: ^VM, h: ^Iterator_Helper, from: ^Object, key: Value) -> bool {
	burn(vm, 1) or_return
	found, has := find_own(vm, from, key) // a getter before may have changed it
	if !has || .Enumerable not_in found.flags {
		return vm.error == .None
	}
	v := get(vm, object_value(from), key) or_return
	if v == UNDEFINED {
		return true
	}
	zip_add(vm, h.items, v) or_return
	return array_push(vm, h.keys, key)
}

// -- Going on with a lazy one --

@(private="file")
this_helper :: proc "contextless" (vm: ^VM, this: Value, is_wrapped: bool) -> (h: ^Iterator_Helper, ok: bool) {
	if is_object(this) && as_object(this).kind == .Iterator_Helper {
		h = (^Iterator_Helper)(as_object(this))
		if (h.what == .Wrapped) == is_wrapped {
			return h, true
		}
	}
	return nil, throw_type(vm, "Method called on incompatible receiver, which is no iterator helper")
}

// https://262.ecma-international.org/17.0/#sec-%25iteratorhelperprototype%25.next
@(private="file")
helper_next :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	h := this_helper(vm, this, false) or_return
	value, done := helper_step(vm, h) or_return
	return iterator_result(vm, value, done)
}

@(private="file")
running_check :: proc "contextless" (vm: ^VM, h: ^Iterator_Helper) -> bool {
	return h.state != .Running || throw_type(vm, "The iterator helper is already running")
}

@(private="file")
helper_end :: proc "contextless" (h: ^Iterator_Helper) {
	h.state = .Done
	h.iterator, h.next, h.inner, h.inner_next, h.function = UNDEFINED, UNDEFINED, UNDEFINED, UNDEFINED, UNDEFINED
	h.items, h.padding, h.keys = nil, nil, nil
}

// The next value, for `next` and for all that goes through one. The helper has to be kept by something.
@(private)
helper_step :: proc "contextless" (vm: ^VM, h: ^Iterator_Helper) -> (value: Value, done: bool, ok: bool) {
	running_check(vm, h) or_return
	if h.state == .Done {
		return UNDEFINED, true, burn(vm, 1)
	}
	stack_check(vm) or_return // One can go through another, and that again.
	h.state = .Running
	value, done, ok = helper_run(vm, h)
	if !ok || done {
		helper_end(h)
		return UNDEFINED, done, ok
	}
	h.state = .Suspended
	return
}

// https://262.ecma-international.org/17.0/#sec-%25iteratorhelperprototype%25.return
@(private="file")
helper_return :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	h := this_helper(vm, this, false) or_return
	running_check(vm, h) or_return
	if h.state != .Done {
		h.state = .Done if h.state == .Start else .Running
		if h.what == .Zip {
			close_all(vm, h.items)
		} else {
			if h.inner != UNDEFINED {
				iterator_close(vm, h.inner)
			}
			if h.iterator != UNDEFINED {
				iterator_close(vm, h.iterator)
			}
		}
		helper_end(h)
		(vm.error == .None) or_return
	}
	return iterator_result(vm, UNDEFINED, true)
}

@(private="file")
helper_run :: proc "contextless" (vm: ^VM, h: ^Iterator_Helper) -> (value: Value, done: bool, ok: bool) {
	mark := vm.temps_count
	switch h.what {
	case .Wrapped: // has other methods
	case .Map:
		value, done = iterator_next(vm, h.iterator, h.next) or_return
		if done {
			return UNDEFINED, true, true
		}
		value = helper_call(vm, h, value) or_return
		return value, false, true

	case .Filter:
		for {
			vm.temps_count = mark
			value, done = iterator_next(vm, h.iterator, h.next) or_return
			if done {
				return UNDEFINED, true, true
			}
			if to_boolean(helper_call(vm, h, value) or_return) {
				return value, false, true
			}
		}

	case .Take:
		if h.left == 0 {
			return UNDEFINED, true, iterator_close(vm, h.iterator)
		}
		h.left -= 1 if h.left != LIMITLESS else 0
		return iterator_next(vm, h.iterator, h.next)

	case .Drop:
		for h.left > 0 {
			vm.temps_count = mark
			h.left -= 1 if h.left != LIMITLESS else 0
			if iterator_skip(vm, h.iterator, h.next) or_return {
				return UNDEFINED, true, true
			}
		}
		return iterator_next(vm, h.iterator, h.next)

	case .Flat_Map:
		for {
			vm.temps_count = mark
			if h.inner != UNDEFINED {
				inner_ok: bool
				value, done, inner_ok = iterator_next(vm, h.inner, h.inner_next)
				if !inner_ok {
					return UNDEFINED, false, fail(vm, h.iterator)
				}
				if !done {
					return value, false, true
				}
				h.inner = UNDEFINED
			}
			value, done = iterator_next(vm, h.iterator, h.next) or_return
			if done {
				return UNDEFINED, true, true
			}
			value = helper_call(vm, h, value) or_return
			if !inner_open(vm, h, value) {
				return UNDEFINED, false, fail(vm, h.iterator)
			}
		}

	case .Concat:
		for {
			vm.temps_count = mark
			if h.inner != UNDEFINED {
				value, done = iterator_next(vm, h.inner, h.inner_next) or_return
				if !done {
					return value, false, true
				}
				h.inner = UNDEFINED
			}
			if h.count == int(h.items.count) {
				return UNDEFINED, true, true
			}
			method, from := h.items.items[h.count], h.items.items[h.count + 1]
			h.count += 2
			h.inner, h.inner_next = iterator_open(vm, from, method) or_return
		}

	case .Chunks, .Windows: return group_step(vm, h)
	case .Zip:              return zip_step(vm, h)
	}
	return UNDEFINED, true, true
}

// Calls the function with a value and its number. The iterator is closed if it throws.
@(private="file")
helper_call :: proc "contextless" (vm: ^VM, h: ^Iterator_Helper, value: Value) -> (result: Value, ok: bool) {
	index := count_value(h.count)
	h.count += 1
	result, ok = call(vm, h.function, UNDEFINED, value, index)
	return result, ok || fail(vm, h.iterator)
}

@(private="file")
inner_open :: proc "contextless" (vm: ^VM, h: ^Iterator_Helper, from: Value) -> bool {
	iterator := iterator_flatten(vm, from, false) or_return
	h.inner_next = iterator_direct(vm, iterator) or_return
	h.inner = iterator
	return true
}

// The next chunk or window
@(private="file")
group_step :: proc "contextless" (vm: ^VM, h: ^Iterator_Helper) -> (value: Value, done: bool, ok: bool) {
	if h.iterator == UNDEFINED { // The one before was the last, and not a full one.
		return UNDEFINED, true, true
	}
	if h.items == nil {
		h.items = array_new(vm)
		(h.items != nil) or_return
	}
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		value, done = iterator_next(vm, h.iterator, h.next) or_return
		count := int(h.items.count)
		if done {
			if count == 0 || h.what == .Windows && (!h.has_partial || count == h.left) {
				return UNDEFINED, true, true
			}
			h.iterator = UNDEFINED
			return object_value(h.items), false, true
		}
		if count == h.left { // a window, which loses its first one
			array_shift(vm, h.items, 0, 1, 0) or_return
		}
		array_push(vm, h.items, value) or_return
		if int(h.items.count) < h.left {
			continue
		}
		if h.what == .Chunks {
			value = keep(vm, object_value(h.items))
			h.items = nil
			return value, false, true
		}
		burn(vm, h.left >> 3) or_return
		window := array_of(vm, ..h.items.items[:h.items.count])
		return object_value(window), false, window != nil
	}
}

// https://tc39.es/ecma262/#sec-iteratorzip
@(private="file")
zip_step :: proc "contextless" (vm: ^VM, h: ^Iterator_Helper) -> (value: Value, done: bool, ok: bool) {
	count := int(h.items.count) / 2
	if count == 0 {
		return UNDEFINED, true, true
	}
	list: ^Array
	object: ^Object
	if h.keys == nil {
		list = array_new(vm, count)
		(list != nil) or_return
	} else {
		object = object_new(vm, Object, .Object, nil)
		(object != nil) or_return
	}
	open := 0
	mark := vm.temps_count
	for i in 0 ..< count {
		vm.temps_count = mark
		burn(vm, 1) or_return
		iterator, next := h.items.items[i * 2], h.items.items[i * 2 + 1]
		if iterator == UNDEFINED {
			value = h.padding.items[i]
		} else {
			stepped: bool
			keep(vm, iterator)
			value, done, stepped = iterator_next(vm, iterator, next)
			if !stepped {
				h.items.items[i * 2] = UNDEFINED
				return UNDEFINED, false, close_all(vm, h.items)
			}
			if !done {
				open += 1
			} else {
				h.items.items[i * 2] = UNDEFINED
				switch h.mode {
				case .Shortest: return UNDEFINED, true, close_all(vm, h.items)
				case .Strict:   return UNDEFINED, true, i == 0 && strict_end(vm, h) || strict_fail(vm, h)
				case .Longest:  value = h.padding.items[i]
				}
			}
		}
		if list != nil {
			array_push(vm, list, value) or_return
		} else {
			(entry_add(vm, object, h.keys.items[i], value, PLAIN) != nil) or_return
		}
	}
	if open == 0 { // Only the longest get here, once the last one is done.
		return UNDEFINED, true, true
	}
	return object_value(list) if list != nil else object_value(object), false, true
}

// The first one is done, so all others have to be.
@(private="file")
strict_end :: proc "contextless" (vm: ^VM, h: ^Iterator_Helper) -> bool {
	mark := vm.temps_count
	for i := 2; i < int(h.items.count); i += 2 {
		vm.temps_count = mark
		burn(vm, 1) or_return
		done, ok := iterator_skip(vm, h.items.items[i], h.items.items[i + 1])
		if ok && !done {
			return false
		}
		h.items.items[i] = UNDEFINED
		if !ok {
			return false
		}
	}
	return true
}

@(private="file")
strict_fail :: proc "contextless" (vm: ^VM, h: ^Iterator_Helper) -> bool {
	throw_type(vm, "The iterators do not have the same length") // unless something was thrown already
	return close_all(vm, h.items)
}

// -- What Iterator.from puts around an iterator that does not inherit these methods --

// https://262.ecma-international.org/17.0/#sec-%25wrapforvaliditeratorprototype%25.next
@(private="file")
wrap_next :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	h := this_helper(vm, this, true) or_return
	return call(vm, h.next, h.iterator)
}

// https://262.ecma-international.org/17.0/#sec-%25wrapforvaliditeratorprototype%25.return
@(private="file")
wrap_return :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	h := this_helper(vm, this, true) or_return
	method := method_of(vm, h.iterator, vm.names[.Return]) or_return
	if method == UNDEFINED {
		return iterator_result(vm, UNDEFINED, true)
	}
	return call(vm, method, h.iterator)
}

// -- Those that go through all of it at once --

@(private="file")
Search :: enum u8 {
	Every,
	Find,
	For_Each,
	Some,
}

// Calls the function for one value after the other, until it says what the method wants to know.
@(private="file")
search :: proc "contextless" (vm: ^VM, this: Value, args: []Value, what: Search) -> (result: Value, ok: bool) {
	next := iterated_with(vm, this, arg(args, 0)) or_return
	mark := vm.temps_count
	for i := 0;; i += 1 {
		vm.temps_count = mark
		v, done := iterator_next(vm, this, next) or_return
		if done {
			return bool_value(what == .Every) if what == .Every || what == .Some else UNDEFINED, true
		}
		said, called := call(vm, args[0], UNDEFINED, v, count_value(i))
		if !called {
			return UNDEFINED, fail(vm, this)
		}
		if what != .For_Each && to_boolean(said) != (what == .Every) {
			return v if what == .Find else bool_value(what == .Some), iterator_close(vm, this)
		}
	}
}

// https://262.ecma-international.org/17.0/#sec-iterator.prototype.every
@(private="file")
iterator_every :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return search(vm, this, args, .Every)
}

// https://262.ecma-international.org/17.0/#sec-iterator.prototype.find
@(private="file")
iterator_find :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return search(vm, this, args, .Find)
}

// https://262.ecma-international.org/17.0/#sec-iterator.prototype.foreach
@(private="file")
iterator_for_each :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return search(vm, this, args, .For_Each)
}

// https://262.ecma-international.org/17.0/#sec-iterator.prototype.some
@(private="file")
iterator_some :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return search(vm, this, args, .Some)
}

// https://262.ecma-international.org/17.0/#sec-iterator.prototype.reduce
@(private="file")
iterator_reduce :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	next := iterated_with(vm, this, arg(args, 0)) or_return
	result = arg(args, 1)
	has_result := len(args) > 1
	mark := vm.temps_count
	for i := 0;; i += 1 {
		vm.temps_count = mark
		keep(vm, result)
		v, done := iterator_next(vm, this, next) or_return
		if done {
			return result, has_result || throw_type(vm, "Reduce of an iterator without values, and with no initial value")
		}
		if !has_result {
			result, has_result = v, true
			continue
		}
		called: bool
		result, called = call(vm, args[0], UNDEFINED, result, v, count_value(i))
		if !called {
			return UNDEFINED, fail(vm, this)
		}
	}
}

// https://262.ecma-international.org/17.0/#sec-iterator.prototype.toarray
@(private="file")
iterator_to_array :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	iterator_check(vm, this) or_return
	next := iterator_direct(vm, this) or_return
	list := array_new(vm)
	(list != nil) or_return
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		v, done := iterator_next(vm, this, next) or_return
		if done {
			return object_value(list), true
		}
		array_push(vm, list, v) or_return
	}
}

// https://tc39.es/proposal-iterator-includes/#sec-iterator.prototype.includes
@(private="file")
iterator_includes :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	iterator_check(vm, this) or_return
	skip := f64(0)
	if v := arg(args, 1); v != UNDEFINED {
		if !is_whole(v) && !(is_number(v) && abs(as_number(v)) == math.INF) {
			throw_type(vm, "The number of values to skip must be a whole number")
			return UNDEFINED, fail(vm, this)
		}
		skip = as_number(v)
		if skip < 0 || skip > 1 << 53 - 1 && skip != math.INF {
			throw_range(vm, "The number of values to skip must be from 0 to 9007199254740991")
			return UNDEFINED, fail(vm, this)
		}
	}
	next := iterator_direct(vm, this) or_return
	mark := vm.temps_count
	for i := f64(0);; i += 1 {
		vm.temps_count = mark
		v, done := iterator_next(vm, this, next) or_return
		if done {
			return FALSE, true
		}
		if i >= skip && same_value_zero(vm, v, arg(args, 0)) {
			return TRUE, iterator_close(vm, this)
		}
	}
}

// https://tc39.es/proposal-iterator-join/#sec-iterator.prototype.join
@(private="file")
iterator_join :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	iterator_check(vm, this) or_return
	separator := vm.characters[',']
	if arg(args, 0) != UNDEFINED {
		is_text: bool
		separator, is_text = to_string(vm, args[0])
		if !is_text {
			return UNDEFINED, fail(vm, this)
		}
	}
	next := iterator_direct(vm, this) or_return
	b := builder(vm)
	mark := vm.temps_count
	for i := 0;; i += 1 {
		vm.temps_count = mark
		v, done := iterator_next(vm, this, next) or_return
		if done {
			return builder_done(&b)
		}
		if i > 0 {
			put_string(&b, separator)
		}
		if !is_nullish(v) {
			s, is_text := to_string(vm, v)
			if !is_text {
				return UNDEFINED, fail(vm, this)
			}
			put_string(&b, s)
		}
		(!b.failed) or_return
	}
}
