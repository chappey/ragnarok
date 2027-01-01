#+vet !unused-procedures
package js

import "lib:fmt"
import "lib:math"

// What a global object has, and the parts of the library that belong to no other file: Object, Function, Symbol,
// Boolean, Error and console. ES2020, 18 and 19

// One of the library or of a Class, which has to stay where it is: an entry points to it
Method :: struct {
	name:   string,
	native: Native_Proc,
	arity:  u8,
}

@(private)
METHOD_DATA_SHIFT :: 16 // above it in the flags of an entry that is Lazy is what the function gets as its data, + 1

@(private)
native_new :: proc "contextless" (vm: ^VM, name: Value, native: Native_Proc, arity: int) -> ^Function {
	f := object_new(vm, Function, .Function, vm.protos[.Function])
	if f != nil {
		f.name, f.native, f.arity = name, native, u16(arity)
	}
	return f
}

// A function without a name. `data` is what it needs besides its arguments, and it finds that in `vm.callee.data`.
native_with :: proc "contextless" (vm: ^VM, native: Native_Proc, arity: int, first := UNDEFINED, second := UNDEFINED) -> (v: Value, ok: bool) {
	f := native_new(vm, vm.names[.Empty], native, arity)
	(f != nil) or_return
	f.data = {first, second}
	return object_value(f), true
}

// `data` is a number that all of them find in `vm.callee.data[0]`, for natives that are more than one function.
@(private)
methods_add :: proc "contextless" (vm: ^VM, on: ^Object, methods: []Method, data := -1, usual := HIDDEN) -> bool {
	mark := vm.temps_count
	flags := transmute(Property_Flags)(transmute(u32)(usual + {.Accessor, .Lazy}) | u32(data + 1) << METHOD_DATA_SHIFT)
	for &m in methods {
		s := string_static(vm, m.name)
		(s != nil) or_return
		atom := string_atom(vm, s)
		(atom != nil) or_return
		(entry_add(vm, on, string_value(atom), Value(uintptr(&m)), flags) != nil) or_return
		vm.temps_count = mark
	}
	return true
}

// The same function under another key
@(private)
method_share :: proc "contextless" (vm: ^VM, on: ^Object, name: string, from: ^Object, key: Value) -> bool {
	mark := vm.temps_count
	defer vm.temps_count = mark
	found, has := find_own(vm, from, key_of(vm, name) or_return)
	return has && entry_add(vm, on, key, found.value, HIDDEN) != nil
}

@(private)
getter_add :: proc "contextless" (vm: ^VM, on: ^Object, name: string, getter: Native_Proc, setter: Native_Proc = nil, data := -1) -> bool {
	mark := vm.temps_count
	defer vm.temps_count = mark
	vm_define_accessor(vm, on, name, getter, setter) or_return
	entry := &on.table.entries[on.table.count - 1]
	entry.flags -= {.Enumerable}
	if data >= 0 {
		a := (^Accessor)(as_pointer(entry.value))
		for f in ([2]Value{a.get, a.set}) {
			if is_object(f) {
				(^Function)(as_object(f)).data[0] = int_value(i32(data))
			}
		}
	}
	return true
}

@(private)
value_add :: proc "contextless" (vm: ^VM, on: ^Object, name: string, value: Value, flags := Property_Flags{}) -> bool {
	mark := vm.temps_count
	defer vm.temps_count = mark
	key := key_of(vm, name) or_return
	return entry_add(vm, on, key, value, flags) != nil
}

// The function that belongs to a prototype. `data` is for it and those of the prototype.
@(private)
class_make :: proc "contextless" (vm: ^VM, name: string, native: Native_Proc, arity: int, proto: Proto, methods: []Method, statics: []Method = nil, data := -1) -> (f: ^Function, ok: bool) {
	mark := vm.temps_count
	defer vm.temps_count = mark
	key := key_of(vm, name) or_return
	f = native_new(vm, key, native, arity)
	(f != nil) or_return
	f.is_maker = true
	if data >= 0 {
		f.data[0] = int_value(i32(data))
	}
	p := vm.protos[proto]
	(entry_add(vm, f, vm.names[.Prototype], object_value(p), {}) != nil) or_return
	(entry_add(vm, p, vm.names[.Constructor], object_value(f), HIDDEN) != nil) or_return
	methods_add(vm, p, methods, data) or_return
	methods_add(vm, f, statics) or_return
	return f, true
}

// The same as a global variable
@(private)
class_add :: proc "contextless" (vm: ^VM, name: string, native: Native_Proc, arity: int, proto: Proto, methods: []Method, statics: []Method = nil, data := -1) -> (f: ^Function, ok: bool) {
	f = class_make(vm, name, native, arity, proto, methods, statics, data) or_return
	return f, value_add(vm, vm.global, name, object_value(f), HIDDEN)
}

@(private)
namespace_add :: proc "contextless" (vm: ^VM, name: string, methods: []Method, tagged := true) -> (o: ^Object, ok: bool) {
	o = object_new(vm, Object, .Object, vm.protos[.Object])
	(o != nil) or_return
	value_add(vm, vm.global, name, object_value(o), HIDDEN) or_return
	if tagged {
		tag_add(vm, o, name) or_return
	}
	return o, methods_add(vm, o, methods)
}

// Makes what a global name stands for, with all that belongs to it, and adds nothing to the global object.
@(private)
Family_Proc :: #type proc "contextless" (vm: ^VM) -> (made: Value, ok: bool)

// A name whose value is made once a script asks for it, for what most scripts do not use
@(private)
family_add :: proc "contextless" (vm: ^VM, name: string, make: Family_Proc) -> bool {
	mark := vm.temps_count
	defer vm.temps_count = mark
	s := string_static(vm, name)
	(s != nil) or_return
	atom := string_atom(vm, s)
	(atom != nil) or_return
	if table_find(&vm.global.table, string_value(atom)) != nil {
		return true
	}
	return entry_add(vm, vm.global, string_value(atom), Value(transmute(uintptr)make), HIDDEN + {.Accessor, .Lazy, .Family}) != nil
}

// What Object.prototype.toString says
@(private)
tag_add :: proc "contextless" (vm: ^VM, on: ^Object, name: string) -> bool {
	mark := vm.temps_count
	defer vm.temps_count = mark
	s := string_static(vm, name)
	(s != nil) or_return
	return entry_add(vm, on, vm.names[.To_String_Tag], string_value(s), {.Configurable}) != nil
}

@(private)
builtins_setup :: proc "contextless" (vm: ^VM) -> bool {
	vm.protos[.Object] = object_new(vm, Object, .Object, nil)
	(vm.protos[.Object] != nil) or_return
	f := native_new(vm, vm.names[.Empty], nothing, 0)
	(f != nil) or_return
	f.proto = vm.protos[.Object]
	vm.protos[.Function] = f
	for &p, which in vm.protos {
		if p == nil && (which < .Buffer || which > .Duration_Format) {
			above := vm.protos[.Error] if which > .Error else vm.protos[.Object]
			#partial switch which { // four are what they are for: an empty array, "", 0 and false
			case .Array: p = object_new(vm, Array, .Array, above)
			case .String, .Number, .Boolean:
				if w := object_new(vm, Wrapper, .Wrapper, above); w != nil {
					w.primitive = vm.names[.Empty] if which == .String else int_value(0) if which == .Number else FALSE
					p = w
				}
			case: p = object_new(vm, Object, .Object, above)
			}
			(p != nil) or_return
		}
	}
	vm.global = object_new(vm, Object, .Object, vm.protos[.Object])
	(vm.global != nil) or_return
	vm.scope = scope_new(vm, vm.global)
	(vm.scope != nil) or_return
	vm.jobs = array_new(vm)
	(vm.jobs != nil) or_return
	vm.rejections = array_new(vm)
	(vm.rejections != nil) or_return

	value_add(vm, vm.global, "globalThis", object_value(vm.global), HIDDEN) or_return
	value_add(vm, vm.global, "undefined", UNDEFINED) or_return
	class_add(vm, "Object", object_make, 1, .Object, OBJECT_METHODS[:], OBJECT_STATICS[:]) or_return
	getter_add(vm, vm.protos[.Object], "__proto__", proto_get, proto_set) or_return
	class_add(vm, "Function", function_make, 1, .Function, FUNCTION_METHODS[:]) or_return
	function_setup(vm) or_return
	class_add(vm, "Boolean", boolean_make, 1, .Boolean, BOOLEAN_METHODS[:]) or_return
	poison_setup(vm) or_return
	errors_setup(vm) or_return
	symbol_setup(vm) or_return
	array_setup(vm) or_return
	string_setup(vm) or_return
	number_setup(vm) or_return
	big_setup(vm) or_return
	map_setup(vm) or_return
	weak_setup(vm) or_return
	iterator_setup(vm) or_return
	generator_setup(vm) or_return
	async_setup(vm) or_return
	promise_setup(vm) or_return
	dispose_setup(vm) or_return
	date_setup(vm) or_return
	json_setup(vm) or_return
	clone_setup(vm) or_return
	encoding_setup(vm) or_return
	buffers_announce(vm) or_return
	family_add(vm, "Atomics", atomics_make) or_return
	family_add(vm, "Temporal", temporal_make) or_return
	family_add(vm, "Intl", intl_make) or_return
	url_setup(vm) or_return
	proxy_setup(vm) or_return
	namespace_add(vm, "console", CONSOLE_METHODS[:]) or_return
	vm.temps_count = 0
	return true
}

@(private)
nothing :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return UNDEFINED, true
}

// An error that a script can catch, taken out of the VM. False if it is of the other sort, or there is none.
exception_take :: proc "contextless" (vm: ^VM) -> (v: Value, ok: bool) {
	if vm.error != .Thrown {
		return
	}
	v = keep(vm, vm.exception)
	vm.error, vm.exception, vm.error_place = .None, UNDEFINED, {}
	return v, true
}

@(private)
callable_check :: proc "contextless" (vm: ^VM, v: Value) -> bool {
	if is_callable(v) {
		return true
	}
	buffer: [64]u8
	return throw_type(vm, "%s is not a function", value_text(v, buffer[:]))
}

// -- Object --
// https://262.ecma-international.org/11.0/#sec-object-objects

@(private="file", rodata)
OBJECT_METHODS := [?]Method {
	{"__defineGetter__", object_define_getter, 2}, // these four: B.2.2
	{"__defineSetter__", object_define_setter, 2},
	{"__lookupGetter__", object_lookup_getter, 1},
	{"__lookupSetter__", object_lookup_setter, 1},
	{"hasOwnProperty", object_has_own_property, 1},
	{"isPrototypeOf", object_is_prototype_of, 1},
	{"propertyIsEnumerable", object_property_is_enumerable, 1},
	{"toLocaleString", object_to_locale_string, 0},
	{"toString", object_to_string, 0},
	{"valueOf", object_value_of, 0},
}

@(private="file", rodata)
OBJECT_STATICS := [?]Method {
	{"assign", object_assign, 2},
	{"create", object_create, 2},
	{"defineProperties", object_define_properties, 2},
	{"defineProperty", object_define_property, 3},
	{"entries", object_entries, 1},
	{"freeze", object_freeze, 1},
	{"fromEntries", object_from_entries, 1},
	{"getOwnPropertyDescriptor", object_descriptor, 2},
	{"getOwnPropertyDescriptors", object_descriptors, 1},
	{"getOwnPropertyNames", object_names, 1},
	{"getOwnPropertySymbols", object_symbols, 1},
	{"getPrototypeOf", object_proto_get, 1},
	{"groupBy", object_group_by, 2}, // 15th edition
	{"hasOwn", object_has_own, 2}, // 13th
	{"is", object_is, 2},
	{"isExtensible", object_is_extensible, 1},
	{"isFrozen", object_is_frozen, 1},
	{"isSealed", object_is_sealed, 1},
	{"keys", object_keys, 1},
	{"preventExtensions", object_prevent_extensions, 1},
	{"seal", object_seal, 1},
	{"setPrototypeOf", object_proto_set, 2},
	{"values", object_values, 1},
}

plain_new :: proc "contextless" (vm: ^VM) -> ^Object {
	return object_new(vm, Object, .Object, vm.protos[.Object])
}

@(private="file")
object_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.new_target != UNDEFINED && vm.new_target != object_value(vm.callee) { // super() in a class
		proto := proto_for(vm, vm.new_target, .Object) or_return
		made := object_new(vm, Object, .Object, proto)
		return object_value(made), made != nil
	}
	if is_nullish(arg(args, 0)) {
		made := plain_new(vm)
		return object_value(made), made != nil
	}
	o := to_object(vm, args[0]) or_return
	return object_value(o), true
}

@(private="file")
own_check :: proc "contextless" (vm: ^VM, v, name: Value, key_first := false) -> (found: Found, has: bool, ok: bool) {
	name := name
	if key_first {
		name = to_key(vm, name) or_return
	}
	o := to_object(vm, v) or_return
	key := to_key(vm, name) or_return
	found, has = find_own(vm, o, key)
	return found, has, vm.error == .None
}

@(private="file")
object_has_own_property :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, has := own_check(vm, this, arg(args, 0), true) or_return
	return bool_value(has), true
}

@(private="file")
object_has_own :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, has := own_check(vm, arg(args, 0), arg(args, 1)) or_return
	return bool_value(has), true
}

@(private="file")
object_property_is_enumerable :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	found, has := own_check(vm, this, arg(args, 0), true) or_return
	return bool_value(has && .Enumerable in found.flags), true
}

// https://262.ecma-international.org/11.0/#sec-object.prototype.__defineGetter__
// https://262.ecma-international.org/11.0/#sec-object.prototype.__defineSetter__
@(private="file")
half_define :: proc "contextless" (vm: ^VM, this: Value, args: []Value, is_getter: bool) -> (result: Value, ok: bool) {
	o := to_object(vm, this) or_return
	f := arg(args, 1)
	callable_check(vm, f) or_return
	key := to_key(vm, arg(args, 0)) or_return
	return UNDEFINED, define_accessor(vm, o, key, f if is_getter else UNDEFINED, UNDEFINED if is_getter else f, HIDDEN + {.Enumerable})
}

@(private="file")
object_define_getter :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return half_define(vm, this, args, true)
}

@(private="file")
object_define_setter :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return half_define(vm, this, args, false)
}

// https://262.ecma-international.org/11.0/#sec-object.prototype.__lookupGetter__
// https://262.ecma-international.org/11.0/#sec-object.prototype.__lookupSetter__
@(private="file")
half_find :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (accessor: Accessor, ok: bool) {
	o := to_object(vm, this) or_return
	key := to_key(vm, arg(args, 0)) or_return
	mark := vm.temps_count
	for o != nil {
		vm.temps_count = mark
		keep_block(vm, o) // One that is a Proxy can take itself out of the chain when it is asked.
		burn(vm, 1) or_return
		found, has := find_own(vm, o, key)
		(vm.error == .None) or_return
		if has {
			if .Accessor in found.flags {
				accessor = (^Accessor)(as_pointer(found.value))^
			}
			break
		}
		o = proto_own(vm, o) or_return
	}
	return accessor, true
}

@(private="file")
object_lookup_getter :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	accessor := half_find(vm, this, args) or_return
	return accessor.get, true
}

@(private="file")
object_lookup_setter :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	accessor := half_find(vm, this, args) or_return
	return accessor.set, true
}

@(private="file")
object_is_prototype_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(arg(args, 0)) {
		return FALSE, true
	}
	o := to_object(vm, this) or_return
	mark := vm.temps_count
	p := as_object(args[0])
	for {
		vm.temps_count = mark
		burn(vm, 1) or_return
		p = proto_own(vm, p) or_return
		if p == nil || p == o {
			return bool_value(p != nil), true
		}
	}
}

@(private="file")
object_to_locale_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	method := get_name(vm, this, .To_String) or_return
	return call(vm, method, this)
}

// https://262.ecma-international.org/11.0/#sec-object.prototype.tostring
@(private)
object_to_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	name: string
	switch this {
	case UNDEFINED: name = "Undefined"
	case NULL:      name = "Null"
	case:
		o := to_object(vm, this) or_return
		is_array := is_list(vm, object_value(o)) or_return
		tag := get(vm, object_value(o), vm.names[.To_String_Tag]) or_return
		if is_string(tag) {
			b := builder(vm)
			put_text(&b, "[object ")
			put_string(&b, as_string(tag))
			put_unit(&b, ']')
			return builder_done(&b)
		}
		#partial switch o.kind if !is_array else .Array {
		case .Array:     name = "Array"
		case .Arguments: name = "Arguments"
		case .Function:  name = "Function"
		case .Error:     name = "Error"
		case .Regexp:    name = "RegExp"
		case .Date:      name = "Date"
		case .Wrapper:
			w := (^Wrapper)(o).primitive
			name = "String" if is_string(w) else "Boolean" if is_bool(w) else "Number" if is_number(w) else "Object"
		case: name = "Object"
		}
	}
	buffer: [32]u8
	s := string_new(vm, fmt.bprintf(buffer[:], "[object %s]", name))
	return string_value(s), s != nil
}

@(private="file")
object_value_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o := to_object(vm, this) or_return
	return object_value(o), true
}

@(private="file")
proto_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o := to_object(vm, this) or_return
	proto := proto_own(vm, o) or_return
	return object_value(proto) if proto != nil else NULL, true
}

@(private="file")
proto_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	to := arg(args, 0)
	if is_nullish(this) {
		return UNDEFINED, throw_type(vm, "Object.prototype.__proto__ called on null or undefined")
	}
	if !is_object(this) || !is_object(to) && to != NULL {
		return UNDEFINED, true
	}
	return UNDEFINED, set_proto(vm, as_object(this), as_object(to) if is_object(to) else nil)
}

@(private="file")
object_proto_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return proto_get(vm, arg(args, 0), nil)
}

@(private="file")
object_proto_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	from, to := arg(args, 0), arg(args, 1)
	if is_nullish(from) || !is_object(to) && to != NULL {
		return UNDEFINED, throw_type(vm, "Object prototype may only be an Object or null")
	}
	if is_object(from) {
		set_proto(vm, as_object(from), as_object(to) if is_object(to) else nil) or_return
	}
	return from, true
}

@(private="file")
object_create :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := arg(args, 0)
	if !is_object(proto) && proto != NULL {
		return UNDEFINED, throw_type(vm, "Object prototype may only be an Object or null")
	}
	o := object_new(vm, Object, .Object, as_object(proto) if is_object(proto) else nil)
	(o != nil) or_return
	if arg(args, 1) != UNDEFINED {
		properties_define(vm, o, args[1]) or_return
	}
	return object_value(o), true
}

@(private="file")
object_assign :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	into := to_object(vm, arg(args, 0)) or_return
	for from in args[1:] {
		copy_properties(vm, into, from, nil, true) or_return
	}
	return object_value(into), true
}

@(private="file")
keys_of :: proc "contextless" (vm: ^VM, args: []Value, what: Own, as_keys := false) -> (o: ^Object, list: ^Array, ok: bool) {
	o = to_object(vm, arg(args, 0)) or_return
	list = own_keys(vm, o, what, as_keys) or_return
	return o, list, true
}

@(private="file")
object_keys :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, list := keys_of(vm, args, .Strings) or_return
	return object_value(list), true
}

@(private="file")
object_names :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, list := keys_of(vm, args, .All_Strings) or_return
	return object_value(list), true
}

@(private="file")
object_symbols :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, list := keys_of(vm, args, .Symbols) or_return
	return object_value(list), true
}

@(private="file")
object_values :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return own_values(vm, args, false)
}

@(private="file")
object_entries :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return own_values(vm, args, true)
}

@(private="file")
own_values :: proc "contextless" (vm: ^VM, args: []Value, with_keys: bool) -> (result: Value, ok: bool) {
	o, keys := keys_of(vm, args, .Everything, true) or_return
	list := array_new(vm)
	(list != nil) or_return
	mark := vm.temps_count
	for i in 0 ..< keys.count {
		vm.temps_count = mark
		key := keys.items[i]
		if is_symbol(key) {
			continue
		}
		if found, has := find_own(vm, o, key); !has || .Enumerable not_in found.flags { // a getter before changed it
			(vm.error == .None) or_return
			continue
		}
		v := get(vm, object_value(o), key) or_return
		if with_keys {
			name := number_string(vm, key) or_return if is_int(key) else key
			pair := array_of(vm, name, v)
			(pair != nil) or_return
			v = object_value(pair)
		}
		array_push(vm, list, v) or_return
	}
	return object_value(list), burn(vm, int(keys.count))
}

@(private="file")
object_from_entries :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o := plain_new(vm)
	(o != nil) or_return
	iterator, next := iterator_open(vm, arg(args, 0)) or_return
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		pair, done := iterator_next(vm, iterator, next) or_return
		if done {
			return object_value(o), true
		}
		if !entry_put(vm, o, pair) {
			iterator_close(vm, iterator, true)
			return
		}
	}
}

/*
Calls a function for each item of something, and gives each to `put` with the key that the function returned.
https://262.ecma-international.org/15.0/#sec-groupby
*/
@(private)
group :: proc "contextless" (vm: ^VM, args: []Value, into: ^Object, put: proc "contextless" (vm: ^VM, into: ^Object, key, v: Value) -> bool) -> bool {
	from, f := arg(args, 0), arg(args, 1)
	if is_nullish(from) {
		return throw_type(vm, "%s is not iterable", "null" if from == NULL else "undefined")
	}
	callable_check(vm, f) or_return
	iterator, next := iterator_open(vm, from) or_return
	mark := vm.temps_count
	for i := 0;; i += 1 {
		vm.temps_count = mark
		v, done := iterator_next(vm, iterator, next) or_return
		if done {
			return true
		}
		key, called := call(vm, f, UNDEFINED, v, count_value(i))
		if !called || !put(vm, into, key, v) {
			iterator_close(vm, iterator, true)
			return false
		}
	}
}

// https://262.ecma-international.org/15.0/#sec-object.groupby
@(private="file")
object_group_by :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o := object_new(vm, Object, .Object, nil)
	(o != nil) or_return
	return object_value(o), group(vm, args, o, proc "contextless" (vm: ^VM, into: ^Object, key, v: Value) -> bool {
		name := to_key(vm, key) or_return
		if entry := table_find(&into.table, name); entry != nil {
			return array_push(vm, (^Array)(as_object(entry.value)), v)
		}
		list := array_of(vm, v)
		return list != nil && entry_add(vm, into, name, object_value(list), PLAIN) != nil
	})
}

@(private="file")
entry_put :: proc "contextless" (vm: ^VM, o: ^Object, pair: Value) -> bool {
	if !is_object(pair) {
		return throw_type(vm, "Iterator value is not an entry object")
	}
	name := get_index(vm, pair, 0) or_return
	value := get_index(vm, pair, 1) or_return
	key := to_key(vm, name) or_return
	return define(vm, o, key, value)
}

@(private="file")
object_is :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return bool_value(same_value(vm, arg(args, 0), arg(args, 1))), true
}

@(private="file")
object_prevent_extensions :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := arg(args, 0)
	if is_object(v) {
		_ = extensions_prevent(vm, as_object(v), true) or_return
	}
	return v, true
}

@(private="file")
object_is_extensible :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(arg(args, 0)) {
		return FALSE, true
	}
	is := is_extensible(vm, as_object(args[0])) or_return
	return bool_value(is), true
}

// https://262.ecma-international.org/11.0/#sec-setintegritylevel
@(private="file")
close_object :: proc "contextless" (vm: ^VM, v: Value, frozen: bool) -> bool {
	if !is_object(v) {
		return true
	}
	o := as_object(v)
	if .Proxy in o.flags || o.kind == .Module {
		_ = extensions_prevent(vm, o, true) or_return
		keys := own_keys(vm, o, .All, true) or_return
		mark := vm.temps_count
		for i in 0 ..< keys.count {
			vm.temps_count = mark
			d := Descriptor{given = {.Configurable}}
			if frozen {
				found, has := find_own(vm, o, keys.items[i])
				(vm.error == .None) or_return
				if !has {
					continue
				}
				d.given += {.Writable} if .Accessor not_in found.flags else {}
			}
			_ = descriptor_apply(vm, o, keys.items[i], d, true) or_return
		}
		return true
	}
	// The items of a typed array can always be written: https://262.ecma-international.org/16.0/#sec-typedarray-defineownproperty
	// Those of an immutable buffer never can, so they are frozen from the start.
	count := 0
	if o.kind == .View && !(^View)(o).buffer.is_immutable {
		count, _ = view_count((^View)(o))
	}
	if host_changes(o) || view_changes(o) || count > 0 {
		if count > 0 && !view_changes(o) {
			o.flags += {.Closed} // It fails at the first item, after this.
		}
		return throw_type(vm, "Cannot freeze or seal this object")
	}
	if o.kind == .Function {
		function_fields(vm, (^Function)(o)) or_return
	}
	if o.kind == .Arguments {
		arguments_spill(vm, (^Arguments)(o)) or_return
	}
	o.flags += {.Closed}
	if o.kind == .Array {
		o.flags += {.Sealed, .Frozen, .Fixed_Length} if frozen else {.Sealed}
	}
	for i in 0 ..< o.table.count {
		entry := &o.table.entries[i]
		if is_private(entry.key) {
			continue
		}
		entry.flags -= {.Configurable}
		if frozen {
			if cell := argument_cell(o, entry.key); cell != nil {
				entry.value = cell.at^
				argument_untie(o, entry.key)
			}
			entry.flags -= {.Writable}
		}
	}
	return true
}

@(private="file")
object_freeze :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return arg(args, 0), close_object(vm, arg(args, 0), true)
}

@(private="file")
object_seal :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return arg(args, 0), close_object(vm, arg(args, 0), false)
}

// https://262.ecma-international.org/11.0/#sec-testintegritylevel
@(private="file")
is_closed :: proc "contextless" (vm: ^VM, v: Value, frozen: bool) -> (is: bool, ok: bool) {
	if !is_object(v) {
		return true, true
	}
	o := as_object(v)
	if .Proxy not_in o.flags && o.kind != .Module {
		return is_closed_ordinary(o, frozen), true
	}
	if is_extensible(vm, o) or_return {
		return false, true
	}
	keys := own_keys(vm, o, .All, true) or_return
	mark := vm.temps_count
	for i in 0 ..< keys.count {
		vm.temps_count = mark
		found, has := find_own(vm, o, keys.items[i])
		(vm.error == .None) or_return
		if has && (.Configurable in found.flags || frozen && .Writable in found.flags) {
			return false, true
		}
	}
	return true, true
}

@(private="file")
is_closed_ordinary :: proc "contextless" (o: ^Object, frozen: bool) -> bool {
	if .Closed not_in o.flags {
		return false
	}
	if o.kind == .Arguments && (^Array)(o).count > 0 {
		return false
	}
	if o.kind == .View && !(^View)(o).buffer.is_immutable {
		if count, _ := view_count((^View)(o)); count > 0 {
			return false
		}
	}
	if o.kind == .Array {
		a := (^Array)(o)
		if frozen && .Fixed_Length not_in a.flags {
			return false
		}
		if .Sealed not_in a.flags || frozen && .Frozen not_in a.flags {
			for item in a.items[:a.count] {
				if item != HOLE {
					return false
				}
			}
		}
	}
	for i in 0 ..< o.table.count {
		entry := &o.table.entries[i]
		if entry.key != HOLE && !is_private(entry.key) && (.Configurable in entry.flags || frozen && .Writable in entry.flags) {
			return false
		}
	}
	return true
}

@(private="file")
object_is_frozen :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	is := is_closed(vm, arg(args, 0), true) or_return
	return bool_value(is), true
}

@(private="file")
object_is_sealed :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	is := is_closed(vm, arg(args, 0), false) or_return
	return bool_value(is), true
}

@(private="file")
object_descriptor :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	found, has := own_check(vm, arg(args, 0), arg(args, 1)) or_return
	if !has {
		return UNDEFINED, true
	}
	return found_object(vm, found)
}

@(private="file")
object_descriptors :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, keys := keys_of(vm, args, .All, true) or_return
	all := plain_new(vm)
	(all != nil) or_return
	mark := vm.temps_count
	for i in 0 ..< keys.count {
		vm.temps_count = mark
		if found, has := find_own(vm, o, keys.items[i]); has {
			d := found_object(vm, found) or_return
			define(vm, all, keys.items[i], d) or_return
		}
		(vm.error == .None) or_return
	}
	return object_value(all), burn(vm, int(keys.count))
}
@(private="file")
object_define_property :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(arg(args, 0)) {
		return UNDEFINED, throw_type(vm, "Object.defineProperty called on non-object")
	}
	key := to_key(vm, arg(args, 1)) or_return
	d := descriptor_read(vm, arg(args, 2)) or_return
	_ = descriptor_apply(vm, as_object(args[0]), key, d, true) or_return
	return args[0], true
}

@(private="file")
object_define_properties :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(arg(args, 0)) {
		return UNDEFINED, throw_type(vm, "Object.defineProperties called on non-object")
	}
	properties_define(vm, as_object(args[0]), arg(args, 1)) or_return
	return args[0], true
}

// All descriptors are read before the first is used.
// https://262.ecma-international.org/11.0/#sec-objectdefineproperties
@(private="file")
properties_define :: proc "contextless" (vm: ^VM, o: ^Object, from: Value) -> bool {
	PARTS :: 5 // of each: its key, `given` and `flags`, and three values
	source := to_object(vm, from) or_return
	keys := own_keys(vm, source, .Everything, true) or_return
	list := array_new(vm, int(keys.count) * PARTS)
	(list != nil) or_return
	mark := vm.temps_count
	for i in 0 ..< keys.count {
		vm.temps_count = mark
		if found, has := find_own(vm, source, keys.items[i]); !has || .Enumerable not_in found.flags {
			(vm.error == .None) or_return
			continue
		}
		v := get(vm, object_value(source), keys.items[i]) or_return
		d := descriptor_read(vm, v) or_return
		how := int_value(i32(transmute(u8)d.given) << 8 | i32(transmute(u32)d.flags))
		array_push_all(vm, list, keys.items[i], how, d.value, d.getter, d.setter) or_return
	}
	for i := 0; i < int(list.count); i += PARTS {
		vm.temps_count = mark
		parts := list.items[i:i + PARTS]
		how := as_int(parts[1])
		d := Descriptor{transmute(bit_set[Field; u8])u8(how >> 8), transmute(Property_Flags)u32(how & 0xFF), parts[2], parts[3], parts[4]}
		_ = descriptor_apply(vm, o, parts[0], d, true) or_return
	}
	return burn(vm, int(keys.count))
}

@(private="file")
Field :: enum u8 { // the first three as Property_Flag
	Writable,
	Enumerable,
	Configurable,
	Value,
	Get,
	Set,
}

// What is to become of a property, with only some of it said
// https://262.ecma-international.org/11.0/#sec-property-descriptor-specification-type
@(private)
Descriptor :: struct {
	given:                 bit_set[Field; u8],
	flags:                 Property_Flags, // those that are true
	value, getter, setter: Value,
}

// https://262.ecma-international.org/11.0/#sec-topropertydescriptor
@(private)
descriptor_read :: proc "contextless" (vm: ^VM, v: Value) -> (d: Descriptor, ok: bool) {
	if !is_object(v) {
		return d, throw_type(vm, "Property description must be an object")
	}
	field :: proc "contextless" (vm: ^VM, v: Value, name: Name, d: ^Descriptor, which: Field) -> (value: Value, ok: bool) {
		if !has_key(vm, as_object(v), vm.names[name]) {
			return UNDEFINED, vm.error == .None
		}
		d.given += {which}
		return get_name(vm, v, name)
	}
	for name, i in ([3]Name{.Enumerable, .Configurable, .Value}) {
		value := field(vm, v, name, &d, Field(i + 1)) or_return
		if name == .Value {
			d.value = value
		} else if to_boolean(value) {
			d.flags += {Property_Flag(i + 1)}
		}
	}
	if to_boolean(field(vm, v, .Writable, &d, .Writable) or_return) {
		d.flags += {.Writable}
	}
	d.getter = field(vm, v, .Get, &d, .Get) or_return
	if d.getter != UNDEFINED && !is_callable(d.getter) {
		return d, throw_type(vm, "Getter must be a function")
	}
	d.setter = field(vm, v, .Set, &d, .Set) or_return
	if d.setter != UNDEFINED && !is_callable(d.setter) {
		return d, throw_type(vm, "Setter must be a function")
	}
	if d.given & {.Get, .Set} != {} && d.given & {.Value, .Writable} != {} {
		return d, throw_type(vm, "Invalid property descriptor. Cannot both specify accessors and a value or writable attribute")
	}
	return d, true
}

// https://262.ecma-international.org/11.0/#sec-frompropertydescriptor
@(private)
descriptor_object :: proc "contextless" (vm: ^VM, d: Descriptor) -> (v: Value, ok: bool) {
	o := plain_new(vm)
	(o != nil) or_return
	for which in ([6]Field{.Value, .Writable, .Get, .Set, .Enumerable, .Configurable}) {
		if which not_in d.given {
			continue
		}
		name: Name
		value: Value
		switch which {
		case .Value:        name, value = .Value, d.value
		case .Writable:     name, value = .Writable, bool_value(.Writable in d.flags)
		case .Get:          name, value = .Get, d.getter
		case .Set:          name, value = .Set, d.setter
		case .Enumerable:   name, value = .Enumerable, bool_value(.Enumerable in d.flags)
		case .Configurable: name, value = .Configurable, bool_value(.Configurable in d.flags)
		}
		(entry_add(vm, o, vm.names[name], value, PLAIN) != nil) or_return
	}
	return object_value(o), true
}

// The same of a property that is there
@(private)
found_object :: proc "contextless" (vm: ^VM, found: Found) -> (v: Value, ok: bool) {
	d := Descriptor{given = {.Value, .Writable, .Enumerable, .Configurable}, flags = found.flags, value = found.value}
	if .Accessor in found.flags {
		a := (^Accessor)(as_pointer(found.value))
		d.given = {.Get, .Set, .Enumerable, .Configurable}
		d.getter, d.setter = a.get, a.set
	}
	return descriptor_object(vm, d)
}

// Whether that could be done to a property, or to none if not `has`
// https://262.ecma-international.org/16.0/#sec-iscompatiblepropertydescriptor
@(private)
descriptor_fits :: proc "contextless" (vm: ^VM, extensible: bool, d: Descriptor, current: Found, has: bool) -> bool {
	if !has {
		return extensible
	}
	if .Configurable in current.flags {
		return true
	}
	is_accessor := d.given & {.Get, .Set} != {}
	switch {
	case .Configurable in d.flags, .Enumerable in d.given && (.Enumerable in d.flags) != (.Enumerable in current.flags):
		return false
	case d.given & {.Get, .Set, .Value, .Writable} == {}:
		return true
	case is_accessor != (.Accessor in current.flags):
		return false
	case is_accessor:
		a := (^Accessor)(as_pointer(current.value))
		return (.Get not_in d.given || d.getter == a.get) && (.Set not_in d.given || d.setter == a.set)
	case .Writable not_in current.flags:
		return .Writable not_in d.flags && (.Value not_in d.given || same_value(vm, d.value, current.value))
	}
	return true
}

// https://262.ecma-international.org/11.0/#sec-validateandapplypropertydescriptor
@(private)
descriptor_apply :: proc "contextless" (vm: ^VM, to: ^Object, key: Value, d: Descriptor, strict: bool) -> (done: bool, ok: bool) {
	o := to
	if .Proxy in o.flags {
		is_done: bool
		o, is_done, done = proxy_define(vm, o, key, d, strict) or_return
		if is_done {
			return done, true
		}
	}
	d := d
	if .Value in d.given && key == vm.names[.Length] && o.kind == .Array { // converted before anything is looked at
		length := to_array_length(vm, d.value) or_return
		d.value = count_value(int(length))
	}
	is_accessor := d.given & {.Get, .Set} != {}
	found, has := find_own(vm, o, key)
	(vm.error == .None) or_return
	if has { // what is not said stays as it is
		given := transmute(Property_Flags)u32(transmute(u8)(d.given & {.Writable, .Enumerable, .Configurable}))
		is_data := d.given & {.Value, .Writable} != {}
		d.flags += found.flags & (PLAIN - given)
		if .Accessor in found.flags && is_data && .Writable not_in d.given {
			d.flags -= {.Writable}
		}
		if .Accessor in found.flags && !is_data {
			is_accessor = true
		}
		if .Value not_in d.given && .Accessor not_in found.flags {
			d.value = found.value
		}
	}
	if is_accessor {
		if has && .Accessor in found.flags {
			old := (^Accessor)(as_pointer(found.value))
			getter := d.getter if .Get in d.given else old.get
			setter := d.setter if .Set in d.given else old.set
			if .Configurable not_in found.flags && getter == old.get && setter == old.set && d.flags - {.Writable} == found.flags & {.Enumerable, .Configurable} {
				return true, true
			}
			d.getter, d.setter = getter, setter
		}
		// A new one, as nobody else may see the change.
		accessor := (^Accessor)(block_new(vm, .Accessor, size_of(Accessor)))
		(accessor != nil) or_return
		accessor.get, accessor.set = d.getter, d.setter
		return define_own(vm, o, key, pointer_value(.Internal, accessor), d.flags - {.Writable} + {.Accessor}, strict)
	}
	if has && .Configurable not_in found.flags && .Writable not_in found.flags && .Accessor not_in found.flags {
		if same_value(vm, d.value, found.value) && d.flags == found.flags {
			return true, true
		}
	}
	return define_own(vm, o, key, d.value, d.flags, strict)
}
// -- Function --
// https://262.ecma-international.org/11.0/#sec-function-objects

@(private="file", rodata)
FUNCTION_METHODS := [?]Method {
	{"apply", function_apply, 2},
	{"bind", function_bind, 1},
	{"call", function_call, 1},
	{"toString", function_to_string, 0},
}

@(private="file")
function_setup :: proc "contextless" (vm: ^VM) -> bool {
	proto := vm.protos[.Function]
	is := native_new(vm, vm.names[.Has_Instance], function_has_instance, 1)
	(is != nil) or_return
	(entry_add(vm, proto, vm.names[.Has_Instance], object_value(is), {}) != nil) or_return
	return true
}

// https://262.ecma-international.org/11.0/#sec-function.prototype-@@hasinstance
@(private)
function_has_instance :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	is := has_instance(vm, this, arg(args, 0)) or_return
	return bool_value(is), true
}

// Its source is put together and compiled as any other script.
// https://262.ecma-international.org/11.0/#sec-function-p1-p2-pn-body
@(private)
function_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	may_evaluate(vm) or_return
	traits: bit_set[Code_Flag; u16] // of those that only have a constructor of their own
	if data := vm.callee.data[0]; data != UNDEFINED {
		traits = transmute(bit_set[Code_Flag; u16])u16(as_int(data))
	}
	b := builder(vm)
	body := as_string(vm.names[.Empty])
	for a, i in args {
		s := to_string(vm, a) or_return
		if i == len(args) - 1 {
			body = s
			break
		}
		if i > 0 {
			put_unit(&b, ',')
		}
		put_string(&b, s)
	}
	params := builder_done(&b) or_return
	result = function_from_text(vm, traits, "anonymous", as_string(params), body, "", 1, scope_running(vm), UNDEFINED) or_return
	if vm.new_target != UNDEFINED && vm.new_target != object_value(vm.callee) { // super() in a class
		usual := Proto.Function
		if traits != {} {
			usual = .Async_Function if .Generator not_in traits else .Async_Generator_Function if .Async in traits else .Generator_Function
		}
		as_object(result).proto = proto_for(vm, vm.new_target, usual) or_return
	}
	return result, true
}

// A page is safer when what it got from others cannot become a script, so the host decides. Browsers have such an error for
// pages with a policy, and libraries are ready for it: https://www.w3.org/TR/CSP3/#can-compile-strings
@(private="file")
may_evaluate :: proc "contextless" (vm: ^VM) -> bool {
	return vm.can_evaluate || throw_error(vm, .Eval_Error, "Evaluating a string as JavaScript is not allowed here")
}

// `line` is that of the function itself, whose body begins two lines after it.
// https://262.ecma-international.org/11.0/#sec-createdynamicfunction
@(private)
function_from_text :: proc "contextless" (vm: ^VM, traits: bit_set[Code_Flag; u16], name: string, params, body: ^String, source_name: string, line: u32, scope: ^Scope, base: Value, scopes: ..Value) -> (result: Value, ok: bool) {
	b := builder(vm)
	put_text(&b, "(async function" if .Async in traits else "(function")
	put_text(&b, "* " if .Generator in traits else " ")
	put_text(&b, name)
	put_unit(&b, '(')
	put_string(&b, params)
	put_text(&b, "\n) {\n")
	put_string(&b, body)
	END :: "\n})"
	put_text(&b, END)
	source := builder_done(&b) or_return
	text := string_utf8(vm, as_string(source), true) or_return
	size := string_bytes(body) if .Wide in body.flags else int(body.length)
	f := function_from_source(vm, text, source_name, line, .Function, len(text) - len(END) - size - len("{\n"), len(scopes), scope = scope, base = base)
	(f != nil) or_return
	return call(vm, object_value(f), object_value(scope.global), ..scopes)
}

// What it runs only sees the global variables, those of the scope that it was made for. A call by the name `eval` runs
// `direct_eval` instead.
// https://262.ecma-international.org/11.0/#sec-eval-x
@(private)
global_eval :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_string(arg(args, 0)) {
		return arg(args, 0), true
	}
	scope := (^Scope)(as_pointer(vm.callee.data[0])) if vm.callee.data[0] != UNDEFINED else vm.scope
	may_evaluate(vm) or_return
	text := string_utf8(vm, as_string(args[0]), true) or_return
	f := function_from_source(vm, text, "", 1, .Eval, scope = scope)
	(f != nil) or_return
	return call(vm, object_value(f), object_value(scope.global))
}

// For a call by the name `eval`, once its arguments are there: what is called in its place, which is the same if it is another
// `eval` or there is no text. `scope` is what `eval_scope_emit` has made.
// https://262.ecma-international.org/11.0/#sec-function-calls-runtime-semantics-evaluation
@(private)
direct_eval :: proc "contextless" (vm: ^VM, called, text: Value, scope: ^Function) -> (f: Value, ok: bool) {
	if !is_callable(called) || !is_string(text) {
		return called, true
	}
	if o := as_object(called); o.kind != .Function || (^Function)(o).code != nil || (^Function)(o).native != global_eval {
		return called, true
	}
	may_evaluate(vm) or_return
	made := function_from_source(vm, string_utf8(vm, as_string(text), true) or_return, "", 1, .Eval, around = scope)
	return object_value(made), made != nil
}

@(private="file")
function_call :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return call(vm, this, arg(args, 0), ..args[min(len(args), 1):])
}

@(private="file")
function_apply :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	callable_check(vm, this) or_return
	if is_nullish(arg(args, 1)) {
		return call(vm, this, arg(args, 0))
	}
	list := list_from(vm, args[1]) or_return
	return call(vm, this, args[0], ..list.items[:list.count])
}

// The items of anything with a length, as an array without holes
// https://262.ecma-international.org/11.0/#sec-createlistfromarraylike
list_from :: proc "contextless" (vm: ^VM, v: Value) -> (list: ^Array, ok: bool) {
	if !is_object(v) {
		return nil, throw_type(vm, "CreateListFromArrayLike called on non-object")
	}
	length := length_of(vm, v) or_return
	list = array_new(vm, min(length, 1024))
	(list != nil) or_return
	mark := vm.temps_count
	for i in 0 ..< length {
		vm.temps_count = mark
		item := get_index(vm, v, i) or_return
		array_push(vm, list, item) or_return
	}
	return list, burn(vm, length)
}

// https://262.ecma-international.org/11.0/#sec-lengthofarraylike
@(private)
length_of :: proc "contextless" (vm: ^VM, v: Value) -> (length: int, ok: bool) {
	if is_array(v) {
		return int((^Array)(as_object(v)).length), true
	}
	n := get_name(vm, v, .Length) or_return
	return to_index(vm, n, 0, 1 << 53 - 1)
}

@(private="file")
function_bind :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	callable_check(vm, this) or_return
	target := (^Function)(as_object(this))
	proto := proto_own(vm, target) or_return
	length := f64(0)
	if _, has := find_own(vm, target, vm.names[.Length]); has {
		if v := get_name(vm, this, .Length) or_return; is_number(v) && as_number(v) == as_number(v) {
			length = max(math.trunc(as_number(v)) - f64(max(len(args) - 1, 0)), 0)
		}
	}
	(vm.error == .None) or_return
	given := array_of(vm, arg(args, 0))
	(given != nil) or_return
	for a in args[min(len(args), 1):] {
		array_push(vm, given, a) or_return
	}
	name := get_name(vm, this, .Name) or_return
	b := builder(vm)
	put_text(&b, "bound ")
	if is_string(name) {
		put_string(&b, as_string(name))
	}
	name = builder_done(&b) or_return
	f := native_new(vm, name, bound_call, int(min(length, f64(max(u16)))))
	(f != nil) or_return
	f.data = {this, object_value(given)}
	f.is_maker = target.is_maker
	f.proto = proto
	if length > f64(max(u16)) { // where only a test gets to
		return object_value(f), define(vm, f, vm.names[.Length], number_value(length), {.Configurable})
	}
	return object_value(f), true
}

// https://262.ecma-international.org/11.0/#sec-bound-function-exotic-objects-call-thisargument-argumentslist
// https://262.ecma-international.org/11.0/#sec-bound-function-exotic-objects-construct-argumentslist-newtarget
@(private)
bound_call :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	f, new_target := vm.callee, vm.new_target
	given := (^Array)(as_object(f.data[1]))
	list := array_new(vm, int(given.count) + len(args))
	(list != nil) or_return
	for v in given.items[1:given.count] {
		array_push(vm, list, v) or_return
	}
	for v in args {
		array_push(vm, list, v) or_return
	}
	if new_target == UNDEFINED {
		return call(vm, f.data[0], given.items[0], ..list.items[:list.count])
	}
	return construct(vm, f.data[0], list.items[:list.count], f.data[0] if new_target == object_value(f) else new_target)
}

// https://262.ecma-international.org/11.0/#sec-function.prototype.tostring
@(private="file")
function_to_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	callable_check(vm, this) or_return
	f := (^Function)(as_object(this))
	if f.code != nil && f.code.to != 0 {
		s := string_new(vm, source_text(f.code.source)[f.code.from:f.code.to], true)
		return string_value(s) if s != nil else UNDEFINED, s != nil
	}
	b := builder(vm)
	put_text(&b, "function ")
	if name := f.name; f.native != bound_call && (is_string(name) || is_symbol(name)) {
		text := as_string(function_name(vm, f) or_return)
		if !is_sign_in(text) {
			put_string(&b, text)
		}
	}
	put_text(&b, "() { [native code] }")
	return builder_done(&b)
}

// Whether it is such as "get $&" of RegExp, which cannot stand there as the name of a function.
@(private="file")
is_sign_in :: proc "contextless" (name: ^String) -> bool {
	for at in 0 ..< int(name.length) {
		switch c, _ := rune_at(name, at); c {
		case '&', '+', '`', '\'': return true
		}
	}
	return false
}

// -- Boolean --
// https://262.ecma-international.org/11.0/#sec-boolean-objects

@(private="file", rodata)
BOOLEAN_METHODS := [?]Method{{"toString", boolean_to_string, 0}, {"valueOf", boolean_value_of, 0}}

// The object that `new` makes of a primitive value
@(private)
wrapper_new :: proc "contextless" (vm: ^VM, v: Value, usual: Proto) -> (result: Value, ok: bool) {
	proto := proto_for(vm, vm.new_target, usual) or_return
	w := object_new(vm, Wrapper, .Wrapper, proto)
	(w != nil) or_return
	w.primitive = v
	return object_value(w), true
}

// The primitive value in a wrapper, or the value itself
@(private)
unwrap :: proc "contextless" (v: Value) -> Value {
	return (^Wrapper)(as_object(v)).primitive if is_object(v) && as_object(v).kind == .Wrapper else v
}

@(private="file")
boolean_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := bool_value(to_boolean(arg(args, 0)))
	if vm.new_target == UNDEFINED {
		return v, true
	}
	return wrapper_new(vm, v, .Boolean)
}

@(private="file")
boolean_value_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := unwrap(this)
	return v, is_bool(v) || throw_type(vm, "Boolean.prototype.valueOf requires that 'this' be a Boolean")
}

@(private="file")
boolean_to_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := boolean_value_of(vm, this, nil) or_return
	return vm.names[.True if v == TRUE else .False], true
}

// -- Symbol --
// https://262.ecma-international.org/11.0/#sec-symbol-objects

@(private="file", rodata)
SYMBOL_METHODS := [?]Method{{"toString", symbol_to_string, 0}, {"valueOf", symbol_value_of, 0}}

@(private="file", rodata)
SYMBOL_STATICS := [?]Method{{"for", symbol_for, 1}, {"keyFor", symbol_key_for, 1}}

@(private="file")
symbol_setup :: proc "contextless" (vm: ^VM) -> bool {
	f := class_add(vm, "Symbol", symbol_make, 0, .Symbol, SYMBOL_METHODS[:], SYMBOL_STATICS[:]) or_return
	registry := object_new(vm, Object, .Object, nil)
	(registry != nil) or_return
	f.data[0] = object_value(registry)
	getter_add(vm, vm.protos[.Symbol], "description", symbol_description) or_return
	tag_add(vm, vm.protos[.Symbol], "Symbol") or_return
	// https://262.ecma-international.org/11.0/#sec-symbol.prototype-@@toprimitive
	itself := native_new(vm, vm.names[.To_Primitive], symbol_value_of, 1)
	(itself != nil) or_return
	(entry_add(vm, vm.protos[.Symbol], vm.names[.To_Primitive], object_value(itself), {.Configurable}) != nil) or_return
	names := [?]struct {
		text: string,
		name: Name,
	}{{"iterator", .Iterator}, {"asyncIterator", .Async_Iterator}, {"toPrimitive", .To_Primitive}, {"hasInstance", .Has_Instance}, {"toStringTag", .To_String_Tag},
		{"species", .Species}, {"isConcatSpreadable", .Is_Concat_Spreadable}, {"match", .Match}, {"matchAll", .Match_All}, {"replace", .Replace},
		{"search", .Search}, {"split", .Split}, {"dispose", .Dispose}, {"asyncDispose", .Async_Dispose}, {"unscopables", .Unscopables}}
	for n in names {
		value_add(vm, f, n.text, vm.names[n.name]) or_return
	}
	for text in ([2]string{"for", "keyFor"}) {
		found, has := find_own(vm, f, key_of(vm, text) or_return)
		has or_return
		(^Function)(as_object(found.value)).data[0] = f.data[0]
	}
	return true
}

@(private)
symbol_new :: proc "contextless" (vm: ^VM, description: Value) -> (v: Value, ok: bool) {
	s := (^Symbol)(block_new(vm, .Symbol, size_of(Symbol)))
	(s != nil) or_return
	s.description = description
	return pointer_value(.Symbol, s), true
}

@(private="file")
symbol_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.new_target != UNDEFINED {
		return UNDEFINED, throw_type(vm, "Symbol is not a constructor")
	}
	description := UNDEFINED
	if arg(args, 0) != UNDEFINED {
		s := to_string(vm, args[0]) or_return
		description = string_value(s)
	}
	return symbol_new(vm, description)
}

@(private="file")
symbol_for :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := to_string(vm, arg(args, 0)) or_return
	atom := string_atom(vm, s)
	(atom != nil) or_return
	registry := as_object(vm.callee.data[0])
	if entry := table_find(&registry.table, string_value(atom)); entry != nil {
		return entry.value, true
	}
	v := symbol_new(vm, string_value(atom)) or_return
	header_value(v).flags += {.Registered}
	return v, entry_add(vm, registry, string_value(atom), v, PLAIN) != nil
}

@(private="file")
symbol_key_for :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_symbol(arg(args, 0)) {
		return UNDEFINED, throw_type(vm, "Symbol.keyFor called on something that is not a symbol")
	}
	registry := as_object(vm.callee.data[0])
	description := (^Symbol)(as_pointer(args[0])).description
	if is_string(description) {
		if entry := table_find(&registry.table, description); entry != nil && entry.value == args[0] {
			return description, true
		}
	}
	return UNDEFINED, true
}

@(private="file")
symbol_value_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := unwrap(this)
	return v, is_symbol(v) || throw_type(vm, "Symbol.prototype.valueOf requires that 'this' be a Symbol")
}

@(private="file")
symbol_description :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := symbol_value_of(vm, this, nil) or_return
	return (^Symbol)(as_pointer(v)).description, true
}

@(private="file")
symbol_to_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := symbol_value_of(vm, this, nil) or_return
	return symbol_text(vm, v)
}

@(private)
symbol_text :: proc "contextless" (vm: ^VM, v: Value) -> (result: Value, ok: bool) {
	b := builder(vm)
	put_text(&b, "Symbol(")
	if description := (^Symbol)(as_pointer(v)).description; is_string(description) {
		put_string(&b, as_string(description))
	}
	put_unit(&b, ')')
	return builder_done(&b)
}

// -- Error --
// https://262.ecma-international.org/11.0/#sec-error-objects

@(private="file", rodata)
ERROR_METHODS := [?]Method{{"toString", error_to_string, 0}}

@(private="file", rodata)
ERROR_STATICS := [?]Method{{"isError", error_is_error, 1}, {"captureStackTrace", error_capture_stack_trace, 2}}

@(private="file")
errors_setup :: proc "contextless" (vm: ^VM) -> bool {
	NAMES := [?]struct {
		name:  string,
		proto: Proto,
	} {
		{"Error", .Error}, {"TypeError", .Type_Error}, {"RangeError", .Range_Error}, {"ReferenceError", .Reference_Error},
		{"SyntaxError", .Syntax_Error}, {"URIError", .Uri_Error}, {"EvalError", .Eval_Error}, {"AggregateError", .Aggregate_Error}, // 12th edition
		{"SuppressedError", .Suppressed_Error}, // https://tc39.es/ecma262/#sec-suppressederror-objects
	}
	base: ^Function
	for n in NAMES {
		f := class_add(vm, n.name, error_make, 3 if n.proto == .Suppressed_Error else 2 if n.proto == .Aggregate_Error else 1, n.proto, ERROR_METHODS[:] if n.proto == .Error else nil, ERROR_STATICS[:] if n.proto == .Error else nil) or_return
		f.data[0] = int_value(i32(n.proto))
		if base == nil {
			base = f
		} else {
			f.proto = base
		}
		(entry_add(vm, vm.protos[n.proto], vm.names[.Name], f.name, HIDDEN) != nil) or_return
		(entry_add(vm, vm.protos[n.proto], vm.names[.Message], vm.names[.Empty], HIDDEN) != nil) or_return
	}
	vm.names[.Error_Class] = object_value(base)
	(entry_add(vm, base, vm.names[.Stack_Trace_Limit], int_value(TRACE_USUAL), PLAIN) != nil) or_return
	return getter_add(vm, vm.protos[.Error], "stack", error_stack, error_stack_set)
}

// https://262.ecma-international.org/17.0/#sec-error.iserror
@(private="file")
error_is_error :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := arg(args, 0)
	return bool_value(is_object(v) && as_object(v).kind == .Error), true
}

@(private="file")
error_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	new_target := vm.new_target
	usual := Proto(as_int(vm.callee.data[0]))
	proto := proto_for(vm, new_target, usual) or_return
	e := error_object_new(vm, proto)
	(e != nil) or_return
	trace_take(vm, e) or_return
	at := 2 if usual == .Suppressed_Error else 1 if usual == .Aggregate_Error else 0
	if message := arg(args, at); message != UNDEFINED {
		s := to_string(vm, message) or_return
		(entry_add(vm, e, vm.names[.Message], string_value(s), HIDDEN) != nil) or_return
	}
	if usual == .Suppressed_Error { // It has no options.
		return object_value(e), suppressed_fill(vm, e, arg(args, 0), arg(args, 1))
	}
	// https://262.ecma-international.org/13.0/#sec-installerrorcause
	if options := arg(args, at + 1); is_object(options) {
		key := key_of(vm, "cause") or_return
		if has_key(vm, as_object(options), key) {
			cause := get(vm, options, key) or_return
			(entry_add(vm, e, key, cause, HIDDEN) != nil) or_return
		}
		(vm.error == .None) or_return
	}
	if usual == .Aggregate_Error { // https://262.ecma-international.org/12.0/#sec-aggregate-error
		errors := list_iterate(vm, arg(args, 0)) or_return
		(entry_add(vm, e, key_of(vm, "errors") or_return, object_value(errors), HIDDEN) != nil) or_return
	}
	return object_value(e), true
}

// All that something iterable gives
list_iterate :: proc "contextless" (vm: ^VM, from: Value) -> (list: ^Array, ok: bool) {
	iterator, next := iterator_open(vm, from) or_return
	list = array_new(vm)
	(list != nil) or_return
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		v, done := iterator_next(vm, iterator, next) or_return
		if done {
			return list, true
		}
		array_push(vm, list, v) or_return
	}
}

// https://262.ecma-international.org/11.0/#sec-error.prototype.tostring
@(private)
error_to_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(this) {
		return UNDEFINED, throw_type(vm, "Error.prototype.toString called on non-object")
	}
	name := get_name(vm, this, .Name) or_return
	message := get_name(vm, this, .Message) or_return
	a: ^String
	if name == UNDEFINED {
		a = string_new(vm, "Error")
		(a != nil) or_return
	} else {
		a = to_string(vm, name) or_return
	}
	b := as_string(vm.names[.Empty])
	if message != UNDEFINED {
		b = to_string(vm, message) or_return
	}
	if a.length == 0 || b.length == 0 {
		return string_value(b if a.length == 0 else a), true
	}
	text := builder(vm)
	put_string(&text, a)
	put_text(&text, ": ")
	put_string(&text, b)
	return builder_done(&text)
}

// -- console: https://console.spec.whatwg.org/#logging --

@(private="file", rodata)
CONSOLE_METHODS := [?]Method {
	{"log", console_write, 0},
	{"info", console_write, 0},
	{"debug", console_write, 0},
	{"warn", console_write, 0},
	{"error", console_write, 0},
}

// All arguments with a space between them. Objects are only what their toString says.
@(private="file")
console_write :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.console == nil {
		return UNDEFINED, true
	}
	level := Console_Level.Log
	switch name := string_text(as_string(vm.callee.name), nil); name {
	case "info":  level = .Info
	case "debug": level = .Debug
	case "warn":  level = .Warn
	case "error": level = .Error
	}
	b := builder(vm)
	for v, i in args {
		if i > 0 {
			put_unit(&b, ' ')
		}
		if is_symbol(v) {
			text := symbol_text(vm, v) or_return
			put_string(&b, as_string(text))
			continue
		}
		s := to_string(vm, v) or_return
		put_string(&b, s)
	}
	line := builder_done(&b) or_return
	text := string_utf8(vm, as_string(line)) or_return
	vm.console(vm.console_user_ptr, level, text)
	return UNDEFINED, burn(vm, len(text) >> 4)
}


