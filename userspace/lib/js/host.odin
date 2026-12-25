package js

/*
What a program that has scripts gives them, beyond single functions: classes, calls that go
on after a listener threw, and jobs. A page needs all of it: https://webidl.spec.whatwg.org/#javascript-binding

A script is hostile, and most of what is here can run one: a setter that the host calls can run listeners. So no pointer
into data of the host or of the VM may be held over a call that can.
*/

// -- Classes --

Accessor_Row :: struct {
	name:           string,
	getter, setter: Native_Proc, // Without a setter it cannot be written.
	data:           i32, // which both find in `vm.callee.data[0]`, for one procedure that does several
}

Constant :: struct {
	name:  string,
	value: i32,
}

/*
A class as Web IDL wants it: https://webidl.spec.whatwg.org/#interface-object. It is static, with all that it refers to.
Of one that no script asked for there is only the name in the VM, and then each member is made when it is asked for.
*/
Class :: struct {
	name:             string,
	parent:           ^Class, // or nil
	above:            Proto, // without a parent, what its prototype has above it
	make:             Native_Proc, // begins with `vm_proto_for_new`. Nil if a script cannot make one
	arity:            u8,
	methods, statics: []Method,
	accessors:        []Accessor_Row,
	constants:        []Constant, // of the constructor and the prototype
	lists:            enum u8 {
		None,
		Items, // for-of goes through it as through an array
		All, // and it has entries, forEach, keys and values
	},
}

// A class as a global variable, until a script puts something else there
vm_define_class :: proc "contextless" (vm: ^VM, class: ^Class) -> bool {
	mark := vm.temps_count
	defer vm.temps_count = mark
	s := string_static(vm, class.name)
	(s != nil) or_return
	name := string_atom(vm, s)
	(name != nil) or_return
	if table_find(&vm.global.table, string_value(name)) != nil {
		f, _ := vm_class(vm, class) or_return
		return define(vm, vm.global, string_value(name), object_value(f), HIDDEN)
	}
	return entry_add(vm, vm.global, string_value(name), Value(uintptr(class)), HIDDEN + {.Accessor, .Lazy, .Class}) != nil
}

// Both are there for as long as the VM is. They are made if they are not there yet.
vm_class :: proc "contextless" (vm: ^VM, class: ^Class) -> (constructor: ^Function, proto: ^Object, ok: bool) {
	key := Value(uintptr(class)) // no script has it, and to the collector it is nothing
	if vm.classes == nil {
		vm.classes = plain_new(vm)
		(vm.classes != nil) or_return
	}
	if entry := table_find(&vm.classes.table, key); entry != nil {
		constructor = (^Function)(as_object(entry.value))
		return constructor, as_object(table_find(&constructor.table, vm.names[.Prototype]).value), true
	}
	mark := vm.temps_count
	defer vm.temps_count = mark
	above, from := vm.protos[class.above], vm.protos[.Function]
	if class.parent != nil {
		from, above = vm_class(vm, class.parent) or_return
	}
	proto = object_new(vm, Object, .Object, above)
	(proto != nil) or_return
	constructor = native_new(vm, key_of(vm, class.name) or_return, class.make if class.make != nil else class_refuse, int(class.arity))
	(constructor != nil) or_return
	constructor.proto, constructor.is_maker, constructor.user_ptr = from, true, class
	(entry_add(vm, constructor, vm.names[.Prototype], object_value(proto), {}) != nil) or_return
	(entry_add(vm, proto, vm.names[.Constructor], object_value(constructor), HIDDEN) != nil) or_return
	methods_add(vm, proto, class.methods, usual = PLAIN) or_return
	methods_add(vm, constructor, class.statics, usual = PLAIN) or_return
	each := vm.temps_count
	for &row in class.accessors {
		vm.temps_count = each
		s := string_static(vm, row.name)
		(s != nil) or_return
		atom := string_atom(vm, s)
		(atom != nil) or_return
		(entry_add(vm, proto, string_value(atom), Value(uintptr(&row)), {.Enumerable, .Configurable, .Accessor, .Lazy, .Row}) != nil) or_return
	}
	for c in class.constants {
		vm.temps_count = each
		value_add(vm, constructor, c.name, int_value(c.value), {.Enumerable}) or_return
		value_add(vm, proto, c.name, int_value(c.value), {.Enumerable}) or_return
	}
	if class.lists != .None {
		(entry_add(vm, proto, vm.names[.Iterator], vm.names[.Array_Values], HIDDEN) != nil) or_return
	}
	if class.lists == .All {
		for name in ([4]string{"entries", "forEach", "keys", "values"}) {
			vm.temps_count = each
			found := find_own(vm, vm.protos[.Array], key_of(vm, name) or_return) or_return
			value_add(vm, proto, name, found.value, PLAIN) or_return
		}
	}
	tag_add(vm, proto, class.name) or_return
	(entry_add(vm, vm.classes, key, object_value(constructor), {}) != nil) or_return
	return constructor, proto, true
}

@(private="file")
class_refuse :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return UNDEFINED, throw_type(vm, "Illegal constructor")
}

// For the `make` of a Class, before it looks at its arguments: the prototype of the new object, which is another one if a
// class of the script extends this one. Throws without `new`.
// https://webidl.spec.whatwg.org/#internally-create-a-new-object-implementing-the-interface
vm_proto_for_new :: proc "contextless" (vm: ^VM) -> (proto: ^Object, ok: bool) {
	class := (^Class)(vm.callee.user_ptr)
	if vm.new_target == UNDEFINED {
		buffer: [64]u8
		return nil, throw_type(vm, "Failed to construct '%s': Please use the 'new' operator", key_text(vm.callee.name, buffer[:]))
	}
	v := get_name(vm, vm.new_target, .Prototype) or_return
	if is_object(v) {
		return as_object(v), true
	}
	_, proto = vm_class(vm, class) or_return
	return proto, true
}

// What an entry that is Lazy stands for, other than a method
@(private)
lazy_make :: proc "contextless" (vm: ^VM, entry: ^Entry) -> bool {
	if .Class in entry.flags {
		f, _ := vm_class(vm, (^Class)(uintptr(entry.value))) or_return
		entry.value = object_value(f)
		entry.flags -= {.Accessor, .Lazy, .Class}
		return true
	}
	row := (^Accessor_Row)(uintptr(entry.value))
	a := (^Accessor)(block_new(vm, .Accessor, size_of(Accessor)))
	(a != nil) or_return
	for native, i in ([2]Native_Proc{row.getter, row.setter}) {
		if native != nil {
			f := native_new(vm, entry.key, native, i)
			(f != nil) or_return
			f.prefix = .Get if i == 0 else .Set
			f.data[0] = int_value(row.data)
			if i == 0 {
				a.get = object_value(f)
			} else {
				a.set = object_value(f)
			}
		}
	}
	entry.value = pointer_value(.Internal, a)
	entry.flags -= {.Lazy, .Row}
	return true
}

// -- Calls --

// What a function threw
Caught :: struct {
	value: Value,
	line:  u32, // 0 if it is not known
}

/*
Calls a function of a script from anywhere, also from within a native, and takes what it throws, so that a listener does
not end those behind it. False if the script has to end, for lack of fuel or memory: a native returns false then too. Both
values are kept until the native returns, or as `vm_eval` says.
*/
vm_call_guarded :: proc "contextless" (vm: ^VM, f, this: Value, args: ..Value) -> (result: Value, caught: Caught, threw: bool, ok: bool) {
	enter(vm)
	if vm.error != .None { // from before, and not the function's
		return
	}
	temps := vm.temps_count
	called: bool
	result, called = call(vm, f, this, ..args)
	if !called {
		line := vm.error_line
		v, is_caught := exception_take(vm)
		if is_caught {
			caught, threw = {v, line}, true
		}
	}
	leave(vm, temps, result)
	keep(vm, caught.value)
	return result, caught, threw, vm.error == .None
}

// Runs a function when the script that runs now is through, in order with what waits for promises.
// https://html.spec.whatwg.org/multipage/timers-and-user-prompts.html#dom-queuemicrotask
vm_queue_microtask :: proc "contextless" (vm: ^VM, f: Value, args: ..Value) -> bool {
	callable_check(vm, f) or_return
	mark := vm.temps_count
	defer vm.temps_count = mark
	keep(vm, f)
	list := UNDEFINED
	if len(args) > 0 {
		a := array_of(vm, ..args)
		(a != nil) or_return
		list = object_value(a)
	}
	return job_add(vm, .Call, f, list, UNDEFINED)
}

// Gives what a function threw that nobody can catch to the host, if it wants that. False if the script has to end.
@(private)
uncaught_tell :: proc "contextless" (vm: ^VM) -> bool {
	if vm.on_uncaught == nil {
		return false
	}
	line := vm.error_line
	v := exception_take(vm) or_return
	vm.on_uncaught(vm, vm.host_user_ptr, {v, line})
	if vm.error == .Thrown {
		exception_take(vm) // There is no end to telling of errors in telling of errors.
	}
	return vm.error == .None
}

// Bytes of the program's stack that are left to what a native calls, or to all of a script if none runs
vm_stack_left :: proc "contextless" (vm: ^VM) -> int {
	here: u8 = ---
	return max(int(uintptr(&here)) - int(vm.stack_end), 0) if vm.depth > 0 else vm.stack_bytes
}