#+vet !unused-procedures
package js

/*
Proxy: an object that asks functions of a script, its traps, for all that others answer themselves.
https://262.ecma-international.org/16.0/#sec-proxy-object-internal-methods-and-internal-slots

object.odin comes here for each object with the flag `Proxy`, which costs others one look at their flags at most, and none where
there is a shortcut. The object itself has no prototype and no properties, but for private ones, so whatever forgets to ask
finds nothing. One that can be called is a Function, as much relies on what can be called being one, and any other is of a
kind of its own. No native takes it for what it stands for: each looks at the kind of its `this`.

What a trap says is compared with the target, and nothing that was read before a trap is used after it. A Proxy can be the
target of another, thousands deep: those that have no trap for something are gone through in a loop, and each trap is a
call, which has a limit.
*/
@(private)
Proxy :: struct {
	using object: Object,
	ends:         [2]Value, // the target and the handler, or null and null once it is revoked. A Function has them in `data`
}

@(private="file")
ends_of :: proc "contextless" (o: ^Object) -> ^[2]Value {
	return &(^Function)(o).data if o.kind == .Function else &(^Proxy)(o).ends
}

// https://262.ecma-international.org/16.0/#sec-proxycreate
@(private="file")
proxy_new :: proc "contextless" (vm: ^VM, target, handler: Value) -> (v: Value, ok: bool) {
	if !is_object(target) || !is_object(handler) {
		return UNDEFINED, throw_type(vm, "Cannot create proxy with a non-object as target or handler")
	}
	o: ^Object
	if is_callable(target) {
		f := native_new(vm, vm.names[.Empty], proxy_call, 0)
		(f != nil) or_return
		f.proto, f.is_maker = nil, (^Function)(as_object(target)).is_maker
		f.flags += {.Has_Fields} // It must not get any.
		o = f
	} else {
		o = object_new(vm, Proxy, .Proxy, nil)
		(o != nil) or_return
	}
	o.flags += {.Proxy}
	ends_of(o)^ = {target, handler}
	return object_value(o), true
}

// Goes through all that leave something to their target, to the first one with a trap for it. `target` is that of this one or,
// if there is none, what is behind the last. Whatever is returned stays until the caller is done.
@(private="file")
trap_find :: proc "contextless" (vm: ^VM, from: ^Object, name: Name) -> (target: ^Object, handler, trap: Value, ok: bool) {
	stack_check(vm) or_return
	mark := vm.temps_count
	target = from
	for (.Proxy in target.flags) {
		vm.temps_count = mark
		burn(vm, 1) or_return
		ends := ends_of(target)^
		buffer: [32]u8
		if ends[0] == NULL {
			throw_type(vm, "Cannot perform '%s' on a proxy that has been revoked", key_text(vm.names[name], buffer[:]))
			return
		}
		handler = keep(vm, ends[1])
		target = as_object(keep(vm, ends[0]))
		trap = get_name(vm, handler, name) or_return
		if !is_nullish(trap) {
			if !is_callable(trap) {
				throw_type(vm, "The trap '%s' of a proxy is not a function", key_text(vm.names[name], buffer[:]))
				return
			}
			return target, handler, trap, true
		}
	}
	return target, UNDEFINED, UNDEFINED, true
}

// A key as a script sees it
@(private="file")
key_value :: proc "contextless" (vm: ^VM, key: Value) -> (v: Value, ok: bool) {
	return number_string(vm, key) or_return if is_int(key) else key, true
}

@(private="file")
break_throw :: #force_no_inline proc "contextless" (vm: ^VM, trap: Name, key: Value, what: string) -> bool {
	buffers: [2][64]u8
	if key == UNDEFINED {
		return throw_type(vm, "'%s' on proxy: %s", key_text(vm.names[trap], buffers[0][:]), what)
	}
	return throw_type(vm, "'%s' on proxy: %s for property '%s'", key_text(vm.names[trap], buffers[0][:]), what, key_text(key, buffers[1][:]))
}

// -- What the objects ask --

/*
All that follow give the next object to ask, if none of the proxies had a trap, with `is_done` false.
*/

// https://262.ecma-international.org/16.0/#sec-proxy-object-internal-methods-and-internal-slots-get-p-receiver
@(private)
proxy_get :: proc "contextless" (vm: ^VM, o: ^Object, key, this: Value) -> (target: ^Object, value: Value, is_done: bool, ok: bool) {
	handler, trap: Value
	target, handler, trap = trap_find(vm, o, .Get) or_return
	if trap == UNDEFINED {
		return target, UNDEFINED, false, true
	}
	name := key_value(vm, key) or_return
	value = call(vm, trap, handler, object_value(target), name, this) or_return
	found, has := find_own(vm, target, key)
	(vm.error == .None) or_return
	if has && .Configurable not_in found.flags {
		if .Accessor in found.flags {
			if (^Accessor)(as_pointer(found.value)).get == UNDEFINED && value != UNDEFINED {
				break_throw(vm, .Get, key, "there is no getter, but the trap returned a value") or_return
			}
		} else if .Writable not_in found.flags && !same_value(vm, value, found.value) {
			break_throw(vm, .Get, key, "the trap returned another value than the read-only one") or_return
		}
	}
	return target, value, true, vm.error == .None
}

// https://262.ecma-international.org/16.0/#sec-proxy-object-internal-methods-and-internal-slots-set-p-v-receiver
@(private)
proxy_set :: proc "contextless" (vm: ^VM, o: ^Object, this, key, value: Value, strict: bool) -> (target: ^Object, is_done, done: bool, ok: bool) {
	handler, trap: Value
	target, handler, trap = trap_find(vm, o, .Set) or_return
	if trap == UNDEFINED {
		return target, false, false, true
	}
	name := key_value(vm, key) or_return
	did := call(vm, trap, handler, object_value(target), name, value, this) or_return
	if !to_boolean(did) {
		buffer: [64]u8
		_, ok = refuse(vm, strict, "'set' on proxy: trap returned falsish for property '%s'", key_text(key, buffer[:]))
		return target, true, false, ok
	}
	found, has := find_own(vm, target, key)
	(vm.error == .None) or_return
	if has && .Configurable not_in found.flags {
		if .Accessor in found.flags {
			if (^Accessor)(as_pointer(found.value)).set == UNDEFINED {
				break_throw(vm, .Set, key, "there is no setter, but the trap returned truish") or_return
			}
		} else if .Writable not_in found.flags && !same_value(vm, value, found.value) {
			break_throw(vm, .Set, key, "the trap returned truish for another value than the read-only one") or_return
		}
	}
	return target, true, true, vm.error == .None
}

// Throws if a trap says that something is not there which its target cannot lose.
@(private="file")
absence_check :: proc "contextless" (vm: ^VM, target: ^Object, name: Name, key: Value) -> bool {
	found, has := find_own(vm, target, key)
	(vm.error == .None) or_return
	if !has {
		return true
	}
	if .Configurable not_in found.flags {
		return break_throw(vm, name, key, "the trap hides what is not configurable")
	}
	is := is_extensible(vm, target) or_return
	return is || break_throw(vm, name, key, "the trap hides something, but the target is not extensible")
}

// https://262.ecma-international.org/16.0/#sec-proxy-object-internal-methods-and-internal-slots-hasproperty-p
@(private)
proxy_has :: proc "contextless" (vm: ^VM, o: ^Object, key: Value) -> (target: ^Object, is_done, has: bool, ok: bool) {
	handler, trap: Value
	target, handler, trap = trap_find(vm, o, .Has) or_return
	if trap == UNDEFINED {
		return target, false, false, true
	}
	name := key_value(vm, key) or_return
	did := call(vm, trap, handler, object_value(target), name) or_return
	has = to_boolean(did)
	if !has {
		absence_check(vm, target, .Has, key) or_return
	}
	return target, true, has, true
}

// https://262.ecma-international.org/16.0/#sec-proxy-object-internal-methods-and-internal-slots-delete-p
@(private)
proxy_delete :: proc "contextless" (vm: ^VM, o: ^Object, key: Value, strict: bool) -> (target: ^Object, is_done, deleted: bool, ok: bool) {
	handler, trap: Value
	target, handler, trap = trap_find(vm, o, .Delete_Property) or_return
	if trap == UNDEFINED {
		return target, false, false, true
	}
	name := key_value(vm, key) or_return
	did := call(vm, trap, handler, object_value(target), name) or_return
	if !to_boolean(did) {
		buffer: [64]u8
		_, ok = refuse(vm, strict, "'deleteProperty' on proxy: trap returned falsish for property '%s'", key_text(key, buffer[:]))
		return target, true, false, ok
	}
	absence_check(vm, target, .Delete_Property, key) or_return
	return target, true, true, true
}

// https://262.ecma-international.org/16.0/#sec-proxy-object-internal-methods-and-internal-slots-getownproperty-p
@(private)
proxy_find :: proc "contextless" (vm: ^VM, o: ^Object, key: Value) -> (found: Found, ok: bool) {
	target, handler, trap := trap_find(vm, o, .Get_Own_Property_Descriptor) or_return
	if trap == UNDEFINED {
		found, ok = find_own(vm, target, key)
		found.value, found.entry = keep(vm, found.value), nil // An entry of the target is none of the Proxy.
		return
	}
	name := key_value(vm, key) or_return
	v := call(vm, trap, handler, object_value(target), name) or_return
	if !is_object(v) {
		if v != UNDEFINED {
			break_throw(vm, .Get_Own_Property_Descriptor, key, "the trap returned neither an object nor undefined") or_return
		}
		absence_check(vm, target, .Get_Own_Property_Descriptor, key) or_return
		return {}, false
	}
	current, has := find_own(vm, target, key)
	(vm.error == .None) or_return
	keep(vm, current.value)
	extensible := is_extensible(vm, target) or_return
	d := descriptor_read(vm, v) or_return
	// https://262.ecma-international.org/16.0/#sec-completepropertydescriptor
	d.given += {.Enumerable, .Configurable}
	d.given += {.Get, .Set} if d.given & {.Get, .Set} != {} else {.Value, .Writable}
	is_bad := !descriptor_fits(vm, extensible, d, current, has)
	if .Configurable not_in d.flags {
		is_bad ||= !has || .Configurable in current.flags
		is_bad ||= .Writable in d.given && .Writable not_in d.flags && .Writable in current.flags
	}
	if is_bad {
		break_throw(vm, .Get_Own_Property_Descriptor, key, "the trap returned a descriptor that does not fit the target") or_return
	}
	found = {d.value, d.flags, nil}
	if .Get in d.given {
		accessor := (^Accessor)(block_new(vm, .Accessor, size_of(Accessor)))
		(accessor != nil) or_return
		accessor.get, accessor.set = d.getter, d.setter
		found = {pointer_value(.Internal, accessor), d.flags + {.Accessor}, nil}
	}
	return found, vm.error == .None
}

// https://262.ecma-international.org/16.0/#sec-proxy-object-internal-methods-and-internal-slots-defineownproperty-p-desc
@(private)
proxy_define :: proc "contextless" (vm: ^VM, o: ^Object, key: Value, d: Descriptor, strict: bool) -> (target: ^Object, is_done, done: bool, ok: bool) {
	handler, trap: Value
	target, handler, trap = trap_find(vm, o, .Define_Property) or_return
	if trap == UNDEFINED {
		return target, false, false, true
	}
	name := key_value(vm, key) or_return
	v := descriptor_object(vm, d) or_return
	did := call(vm, trap, handler, object_value(target), name, v) or_return
	if !to_boolean(did) {
		buffer: [64]u8
		_, ok = refuse(vm, strict, "'defineProperty' on proxy: trap returned falsish for property '%s'", key_text(key, buffer[:]))
		return target, true, false, ok
	}
	current, has := find_own(vm, target, key)
	(vm.error == .None) or_return
	keep(vm, current.value)
	extensible := is_extensible(vm, target) or_return
	is_fixed := .Configurable in d.given && .Configurable not_in d.flags
	is_bad := !descriptor_fits(vm, extensible, d, current, has)
	if !has {
		is_bad ||= is_fixed
	} else {
		is_bad ||= is_fixed && .Configurable in current.flags
		is_bad ||= current.flags & {.Accessor, .Configurable, .Writable} == {.Writable} && .Writable in d.given && .Writable not_in d.flags
	}
	if is_bad {
		break_throw(vm, .Define_Property, key, "the trap returned truish for a descriptor that does not fit the target") or_return
	}
	return target, true, true, vm.error == .None
}

// https://262.ecma-international.org/16.0/#sec-proxy-object-internal-methods-and-internal-slots-getprototypeof
@(private)
proxy_proto :: proc "contextless" (vm: ^VM, o: ^Object) -> (proto: ^Object, ok: bool) {
	target, handler, trap := trap_find(vm, o, .Get_Prototype_Of) or_return
	if trap == UNDEFINED {
		return target.proto, true
	}
	v := call(vm, trap, handler, object_value(target)) or_return
	if !is_object(v) && v != NULL {
		return nil, break_throw(vm, .Get_Prototype_Of, UNDEFINED, "the trap returned neither an object nor null")
	}
	proto = as_object(v) if is_object(v) else nil
	if is_extensible(vm, target) or_return {
		return proto, true
	}
	real := proto_own(vm, target) or_return
	return proto, proto == real || break_throw(vm, .Get_Prototype_Of, UNDEFINED, "the target is not extensible, but the trap returned another prototype")
}

// https://262.ecma-international.org/16.0/#sec-proxy-object-internal-methods-and-internal-slots-setprototypeof-v
@(private)
proxy_proto_set :: proc "contextless" (vm: ^VM, o, proto: ^Object, strict: bool) -> (target: ^Object, is_done, done: bool, ok: bool) {
	handler, trap: Value
	target, handler, trap = trap_find(vm, o, .Set_Prototype_Of) or_return
	if trap == UNDEFINED {
		return target, false, false, true
	}
	did := call(vm, trap, handler, object_value(target), object_value(proto) if proto != nil else NULL) or_return
	if !to_boolean(did) {
		_, ok = refuse(vm, strict, "'setPrototypeOf' on proxy: trap returned falsish")
		return target, true, false, ok
	}
	if is_extensible(vm, target) or_return {
		return target, true, true, true
	}
	real := proto_own(vm, target) or_return
	return target, true, true, proto == real || break_throw(vm, .Set_Prototype_Of, UNDEFINED, "the target is not extensible, but the trap returned truish for another prototype")
}

// https://262.ecma-international.org/16.0/#sec-proxy-object-internal-methods-and-internal-slots-isextensible
@(private)
proxy_is_extensible :: proc "contextless" (vm: ^VM, o: ^Object) -> (is: bool, ok: bool) {
	target, handler, trap := trap_find(vm, o, .Is_Extensible) or_return
	if trap == UNDEFINED {
		return .Closed not_in target.flags, true
	}
	v := call(vm, trap, handler, object_value(target)) or_return
	is = to_boolean(v)
	real := is_extensible(vm, target) or_return
	return is, is == real || break_throw(vm, .Is_Extensible, UNDEFINED, "the trap does not say the same as the target")
}

// https://262.ecma-international.org/16.0/#sec-proxy-object-internal-methods-and-internal-slots-preventextensions
@(private)
proxy_close :: proc "contextless" (vm: ^VM, o: ^Object, strict: bool) -> (target: ^Object, is_done, done: bool, ok: bool) {
	handler, trap: Value
	target, handler, trap = trap_find(vm, o, .Prevent_Extensions) or_return
	if trap == UNDEFINED {
		return target, false, false, true
	}
	did := call(vm, trap, handler, object_value(target)) or_return
	if !to_boolean(did) {
		_, ok = refuse(vm, strict, "'preventExtensions' on proxy: trap returned falsish")
		return target, true, false, ok
	}
	is := is_extensible(vm, target) or_return
	return target, true, true, !is || break_throw(vm, .Prevent_Extensions, UNDEFINED, "the trap returned truish, but the target is extensible")
}

// Those that are wanted of what `keys_all` gives. Whether one is enumerable is asked of the Proxy, one after the other.
// https://262.ecma-international.org/16.0/#sec-enumerableownproperties
@(private)
proxy_keys :: proc "contextless" (vm: ^VM, o: ^Object, what: Own, as_keys: bool) -> (list: ^Array, ok: bool) {
	list = keys_all(vm, o) or_return
	mark := vm.temps_count
	count := u32(0)
	for i in 0 ..< list.count {
		vm.temps_count = mark
		burn(vm, 1) or_return
		key := list.items[i]
		if is_symbol(key) && (what == .Strings || what == .All_Strings) || !is_symbol(key) && what == .Symbols {
			continue
		}
		if what == .Strings {
			found, has := find_own(vm, o, key)
			(vm.error == .None) or_return
			if !has || .Enumerable not_in found.flags {
				continue
			}
		}
		list.items[count] = key if as_keys else key_value(vm, key) or_return
		count += 1
	}
	list.count, list.length = count, count
	return list, true
}

// https://262.ecma-international.org/16.0/#sec-proxy-object-internal-methods-and-internal-slots-ownpropertykeys
@(private="file")
keys_all :: proc "contextless" (vm: ^VM, o: ^Object) -> (list: ^Array, ok: bool) {
	target, handler, trap := trap_find(vm, o, .Own_Keys) or_return
	if trap == UNDEFINED {
		return own_keys(vm, target, .All, true)
	}
	from := call(vm, trap, handler, object_value(target)) or_return
	if !is_object(from) {
		return nil, break_throw(vm, .Own_Keys, UNDEFINED, "the trap returned no object")
	}
	list = array_new(vm)
	(list != nil) or_return
	seen := object_new(vm, Object, .Object, nil) // the same keys, to find one
	(seen != nil) or_return
	length := length_of(vm, from) or_return
	mark := vm.temps_count
	for i in 0 ..< length {
		vm.temps_count = mark
		burn(vm, 1) or_return
		v := get_index(vm, from, i) or_return
		if !is_string(v) && !is_symbol(v) {
			return nil, break_throw(vm, .Own_Keys, UNDEFINED, "the trap returned something that is neither a string nor a symbol")
		}
		key := to_key(vm, v) or_return
		if table_find(&seen.table, key) != nil {
			return nil, break_throw(vm, .Own_Keys, key, "the trap returned the same key twice")
		}
		(table_add(vm, &seen.table, key, UNDEFINED) != nil) or_return
		array_push(vm, list, key) or_return
	}
	vm.temps_count = mark
	extensible := is_extensible(vm, target) or_return
	keys := own_keys(vm, target, .All, true) or_return
	mark = vm.temps_count
	for i in 0 ..< keys.count {
		vm.temps_count = mark
		burn(vm, 1) or_return
		found, has := find_own(vm, target, keys.items[i])
		(vm.error == .None) or_return
		if extensible && (!has || .Configurable in found.flags) {
			keys.items[i] = HOLE // The trap may leave it out.
		}
	}
	for key in keys.items[:keys.count] {
		if key != HOLE && table_find(&seen.table, key) == nil {
			return nil, break_throw(vm, .Own_Keys, key, "the trap left out what has to be there")
		}
	}
	if !extensible && list.count != keys.count { // All of the target are there and none twice, so there are others.
		return nil, break_throw(vm, .Own_Keys, UNDEFINED, "the trap returned keys that the target does not have, but that is not extensible")
	}
	return list, true
}

// The native of each Proxy that can be called
// https://262.ecma-international.org/16.0/#sec-proxy-object-internal-methods-and-internal-slots-call-thisargument-argumentslist
// https://262.ecma-international.org/16.0/#sec-proxy-object-internal-methods-and-internal-slots-construct-argumentslist-newtarget
@(private="file")
proxy_call :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	new_target := vm.new_target
	constructs := new_target != UNDEFINED
	target, handler, trap := trap_find(vm, vm.callee, .Construct if constructs else .Apply) or_return
	if trap == UNDEFINED {
		if constructs {
			return construct(vm, object_value(target), args, new_target)
		}
		return call(vm, object_value(target), this, ..args)
	}
	list := array_of(vm, ..args)
	(list != nil) or_return
	if !constructs {
		return call(vm, trap, handler, object_value(target), this, object_value(list))
	}
	result = call(vm, trap, handler, object_value(target), object_value(list), new_target) or_return
	return result, is_object(result) || break_throw(vm, .Construct, UNDEFINED, "the trap returned no object")
}

// What is behind all proxies
@(private)
proxy_end :: proc "contextless" (vm: ^VM, from: ^Object, doing: string) -> (o: ^Object, ok: bool) {
	o = from
	for (.Proxy in o.flags) {
		burn(vm, 1) or_return
		target := ends_of(o)[0]
		if target == NULL {
			return nil, throw_type(vm, "Cannot perform '%s' on a proxy that has been revoked", doing)
		}
		o = as_object(target)
	}
	return o, true
}

// Whether it is an array, or a Proxy of one. `is_array` says whether it has `items`.
// https://262.ecma-international.org/16.0/#sec-isarray
@(private)
is_list :: proc "contextless" (vm: ^VM, v: Value) -> (is: bool, ok: bool) {
	if !is_object(v) {
		return false, true
	}
	o := proxy_end(vm, as_object(v), "IsArray") or_return
	return o.kind == .Array, true
}

// -- Proxy --
// https://262.ecma-international.org/16.0/#sec-proxy-objects

@(private="file", rodata)
PROXY_STATICS := [?]Method{{"revocable", proxy_revocable, 2}}

@(private)
proxy_setup :: proc "contextless" (vm: ^VM) -> bool {
	f := native_new(vm, key_of(vm, "Proxy") or_return, proxy_make, 2)
	(f != nil) or_return
	f.is_maker = true // and it has no prototype
	value_add(vm, vm.global, "Proxy", object_value(f), HIDDEN) or_return
	methods_add(vm, f, PROXY_STATICS[:]) or_return
	namespace_add(vm, "Reflect", REFLECT_METHODS[:]) or_return
	return true
}

@(private="file")
proxy_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor Proxy requires 'new'")
	}
	return proxy_new(vm, arg(args, 0), arg(args, 1))
}

// https://262.ecma-international.org/16.0/#sec-proxy.revocable
@(private="file")
proxy_revocable :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := proxy_new(vm, arg(args, 0), arg(args, 1)) or_return
	revoke := native_with(vm, proxy_revoke, 0, v) or_return
	o := plain_new(vm)
	(o != nil) or_return
	(entry_add(vm, o, key_of(vm, "proxy") or_return, v, PLAIN) != nil) or_return
	return object_value(o), entry_add(vm, o, key_of(vm, "revoke") or_return, revoke, PLAIN) != nil
}

@(private="file")
proxy_revoke :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if v := vm.callee.data[0]; is_object(v) {
		vm.callee.data[0] = NULL
		ends_of(as_object(v))^ = {NULL, NULL}
	}
	return UNDEFINED, true
}

// -- Reflect --
// https://262.ecma-international.org/16.0/#sec-reflect-object

@(private="file", rodata)
REFLECT_METHODS := [?]Method {
	{"apply", reflect_apply, 3},
	{"construct", reflect_construct, 2},
	{"defineProperty", reflect_define_property, 3},
	{"deleteProperty", reflect_delete_property, 2},
	{"get", reflect_get, 2},
	{"getOwnPropertyDescriptor", reflect_descriptor, 2},
	{"getPrototypeOf", reflect_proto, 1},
	{"has", reflect_has, 2},
	{"isExtensible", reflect_is_extensible, 1},
	{"ownKeys", reflect_own_keys, 1},
	{"preventExtensions", reflect_prevent_extensions, 1},
	{"set", reflect_set, 3},
	{"setPrototypeOf", reflect_proto_set, 2},
}

@(private="file")
target_of :: proc "contextless" (vm: ^VM, args: []Value) -> (o: ^Object, ok: bool) {
	v := arg(args, 0)
	if !is_object(v) {
		return nil, throw_type(vm, "The target of a method of Reflect is not an object")
	}
	return as_object(v), true
}

// That and the key which comes next
@(private="file")
target_key_of :: proc "contextless" (vm: ^VM, args: []Value) -> (o: ^Object, key: Value, ok: bool) {
	o = target_of(vm, args) or_return
	key = to_key(vm, arg(args, 1)) or_return
	return o, key, true
}

@(private="file")
reflect_apply :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	callable_check(vm, arg(args, 0)) or_return
	list := list_from(vm, arg(args, 2)) or_return
	return call(vm, args[0], arg(args, 1), ..list.items[:list.count])
}

@(private="file")
reflect_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	new_target := args[2] if len(args) > 2 else arg(args, 0)
	for v in ([2]Value{arg(args, 0), new_target}) {
		if !is_constructor(v) {
			buffer: [64]u8
			return UNDEFINED, throw_type(vm, "%s is not a constructor", value_text(v, buffer[:]))
		}
	}
	list := list_from(vm, arg(args, 1)) or_return
	return construct(vm, args[0], list.items[:list.count], new_target)
}

@(private="file")
reflect_define_property :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, key := target_key_of(vm, args) or_return
	d := descriptor_read(vm, arg(args, 2)) or_return
	done := descriptor_apply(vm, o, key, d, false) or_return
	return bool_value(done), true
}

@(private="file")
reflect_delete_property :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, key := target_key_of(vm, args) or_return
	deleted := delete_key(vm, o, key, false) or_return
	return bool_value(deleted), true
}

@(private="file")
reflect_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, key := target_key_of(vm, args) or_return
	return get_from(vm, o, key, args[2] if len(args) > 2 else args[0])
}

@(private="file")
reflect_descriptor :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, key := target_key_of(vm, args) or_return
	found, has := find_own(vm, o, key)
	(vm.error == .None) or_return
	if !has {
		return UNDEFINED, true
	}
	return found_object(vm, found)
}

@(private="file")
reflect_proto :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o := target_of(vm, args) or_return
	proto := proto_own(vm, o) or_return
	return object_value(proto) if proto != nil else NULL, true
}

@(private="file")
reflect_has :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, key := target_key_of(vm, args) or_return
	has := has_key(vm, o, key)
	return bool_value(has), vm.error == .None
}

@(private="file")
reflect_is_extensible :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o := target_of(vm, args) or_return
	is := is_extensible(vm, o) or_return
	return bool_value(is), true
}

@(private="file")
reflect_own_keys :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o := target_of(vm, args) or_return
	list := own_keys(vm, o, .All) or_return
	return object_value(list), true
}

@(private="file")
reflect_prevent_extensions :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o := target_of(vm, args) or_return
	done := extensions_prevent(vm, o, false) or_return
	return bool_value(done), true
}

@(private="file")
reflect_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o, key := target_key_of(vm, args) or_return
	done := set_from(vm, o, args[3] if len(args) > 3 else args[0], key, arg(args, 2), false) or_return
	return bool_value(done), true
}

@(private="file")
reflect_proto_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	o := target_of(vm, args) or_return
	to := arg(args, 1)
	if !is_object(to) && to != NULL {
		return UNDEFINED, throw_type(vm, "Object prototype may only be an Object or null")
	}
	done := proto_set_own(vm, o, as_object(to) if is_object(to) else nil, false) or_return
	return bool_value(done), true
}
