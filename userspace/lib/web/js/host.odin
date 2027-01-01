#+vet !unused-procedures
package js

import "base:intrinsics"

/*
What a program that has scripts gives them, beyond single functions: objects whose properties are its own data, classes
of them, and a say in what the collector keeps. A page needs all of it: https://webidl.spec.whatwg.org/#javascript-binding

A script is hostile, and most of what is here can run one: a setter that the host calls can run listeners. So no pointer
into data of the host or of the VM may be held over a call that can.
*/

/*
What is asked for the properties of an object itself, besides those that scripts put there. All of it may be nil. It is
static, and an object without one is as any other. A key is a whole number, as Int, or a string that is an atom, as
`to_key` makes them. Symbols are never asked for.

For a number the host comes first. For a name the object's own table does: a name is only there if `put` did not take it.
A Proxy of such an object is none itself: `as_host` says no, and what the script asks of the Proxy comes here through its target.
*/
Host_Class :: struct {
	// Writable is for what `put` takes. This one must not run a script: whoever asks holds on to what it looks at.
	find:         proc "contextless" (vm: ^VM, h: ^Host, key: Value) -> (value: Value, flags: Property_Flags, has: bool, ok: bool),
	// By assignment and Object.defineProperty. What it does not take becomes a property like others, unless `find` has it.
	put:          proc "contextless" (vm: ^VM, h: ^Host, key, value: Value) -> (taken: bool, ok: bool),
	remove:       proc "contextless" (vm: ^VM, h: ^Host, key: Value) -> (taken, deleted: bool, ok: bool),
	// Adds them to the list with `array_push`. Those that are not enumerable only belong there if `all`.
	keys:         proc "contextless" (vm: ^VM, h: ^Host, list: ^Array, all: bool) -> bool,
	// While collecting, once for each of these that is kept: what it keeps gets `vm_mark`.
	trace:        proc "contextless" (vm: ^VM, h: ^Host),
	// A name that the object has from above, such as a method, hides that of `find`. As Web IDL has it without
	// LegacyOverrideBuiltIns: https://webidl.spec.whatwg.org/#dfn-named-property-visibility
	names_behind: bool,
	// For an object that has the items of an array under its numbers: that array, so that whoever reads one item after the
	// other need not ask `find` for each. `find` has to say the same.
	items:        proc "contextless" (h: ^Host) -> ^Array,
	// Nothing can be put under a number, also where there is no item yet: https://webidl.spec.whatwg.org/#legacy-platform-object-set
	is_fixed:     bool,
}

#assert(size_of(Host) == 64) // what it was before there were classes

// An object that stands for something of the host. Nil if there is no memory.
vm_new_object :: proc "contextless" (vm: ^VM, proto: ^Object = nil, user_data: rawptr = nil, tag: u32 = 0, class: ^Host_Class = nil) -> ^Host {
	h := object_new(vm, Host, .Host, proto if proto != nil else vm.protos[.Object])
	if h != nil {
		h.user_data, h.tag, h.class = user_data, tag, class
	}
	return h
}

// The one that a value is, if it is one
as_host :: proc "contextless" (v: Value) -> (h: ^Host, ok: bool) {
	if !is_object(v) || as_object(v).kind != .Host {
		return
	}
	return (^Host)(as_object(v)), true
}

// Throws if that would be a circle.
vm_set_proto :: proc "contextless" (vm: ^VM, o, proto: ^Object) -> bool {
	return set_proto(vm, o, proto)
}

// -- What the objects ask --

// Whether the host may be asked for this key. For a name it is not if the table has it.
@(private="file")
class_for :: proc "contextless" (o: ^Object, key: Value) -> ^Host_Class {
	class := (^Host)(o).class if o.kind == .Host else nil
	if class == nil || !is_int(key) && (!is_string(key) || table_find(&o.table, key) != nil) {
		return nil
	}
	return class
}

// Whether what is above the object is in front of a name that the host has. Also true if that cannot be said.
@(private)
host_hides :: proc "contextless" (vm: ^VM, o: ^Object, key: Value) -> bool {
	if !(^Host)(o).class.names_behind || is_int(key) {
		return false
	}
	for p := o.proto; p != nil && (.Proxy not_in p.flags); p = p.proto { // A Proxy would run a script, so it hides nothing.
		if !burn(vm, 1) {
			return true
		}
		if p.kind == .Host { // Its own names do not count, and to ask for them could take time without end.
			if table_find(&p.table, key) != nil {
				return true
			}
		} else if _, has := find_own(vm, p, key); has || vm.error != .None {
			return true
		}
	}
	return false
}

@(private)
host_find :: proc "contextless" (vm: ^VM, o: ^Object, key: Value) -> (found: Found, ok: bool) {
	class := class_for(o, key)
	if class == nil || class.find == nil {
		return
	}
	if host_hides(vm, o, key) || vm.error != .None {
		return
	}
	value, flags, has, fine := class.find(vm, (^Host)(o), key)
	if !has || !fine || vm.error != .None {
		return
	}
	return {keep(vm, value), flags & PLAIN, nil}, true
}

// The item at an index of an object that has `items`. HOLE if there is none, or if it has to be looked up like any property.
@(private)
host_item :: #force_inline proc "contextless" (o: ^Object, index: int) -> Value {
	class := (^Host)(o).class
	if class == nil || class.items == nil {
		return HOLE
	}
	a := class.items((^Host)(o))
	return a.items[index] if index >= 0 && index < int(a.count) else HOLE
}

@(private)
host_put :: proc "contextless" (vm: ^VM, o: ^Object, key, value: Value) -> (taken: bool, ok: bool) {
	class := class_for(o, key)
	if class == nil || class.put == nil {
		return false, true
	}
	taken = class.put(vm, (^Host)(o), key, value) or_return
	return taken, vm.error == .None
}

@(private)
host_remove :: proc "contextless" (vm: ^VM, o: ^Object, key: Value) -> (taken, deleted: bool, ok: bool) {
	class := class_for(o, key)
	if class == nil || class.remove == nil {
		return false, false, true
	}
	taken, deleted = class.remove(vm, (^Host)(o), key) or_return
	return taken, deleted, vm.error == .None
}

// Its keys, or nil if it has none of its own
@(private)
host_keys :: proc "contextless" (vm: ^VM, o: ^Object, all: bool) -> (list: ^Array, ok: bool) {
	class := (^Host)(o).class if o.kind == .Host else nil
	if class == nil || class.keys == nil {
		return nil, true
	}
	list = array_new(vm)
	(list != nil) or_return
	class.keys(vm, (^Host)(o), list, all) or_return
	return list, vm.error == .None && burn(vm, int(list.count))
}

// Such an object cannot promise that it stays as it is.
// https://webidl.spec.whatwg.org/#legacy-platform-object-preventextensions
@(private)
host_changes :: proc "contextless" (o: ^Object) -> bool {
	return o.kind == .Host && (^Host)(o).class != nil && (^Host)(o).class.find != nil
}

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
	static_accessors: []Accessor_Row, // of the constructor
	constants:        []Constant, // of the constructor and the prototype
	iterates:         string, // the method that for-of asks, or ""
	iterates_async:   string, // the same for `for await`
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

// What the engine or a class of the host has as a global variable, unless a script has put something else there. It runs none.
vm_builtin :: proc "contextless" (vm: ^VM, key: Value) -> (value: Value, has: bool) {
	if !is_string(key) {
		return
	}
	t := &vm.global.table
	if entry := table_find(t, key); entry == nil || uintptr(entry) >= uintptr(&t.entries[vm.builtins]) {
		return
	}
	found := find_own(vm, vm.global, key) or_return
	if .Accessor in found.flags || !is_object(found.value) {
		return
	}
	if o := as_object(found.value); o.kind == .Function {
		f := (^Function)(o)
		return found.value, f.native != nil && f.name == key
	}
	buffer: [16]u8
	if s := as_string(key); int(s.length) <= len(buffer) / 3 * 2 {
		switch string_text(s, buffer[:]) {
		case "Atomics", "Intl", "JSON", "Math", "Reflect", "Temporal": return found.value, true
		}
	}
	return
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
	for rows, i in ([2][]Accessor_Row{class.accessors, class.static_accessors}) {
		for &row in rows {
			vm.temps_count = each
			s := string_static(vm, row.name)
			(s != nil) or_return
			atom := string_atom(vm, s)
			(atom != nil) or_return
			(entry_add(vm, proto if i == 0 else constructor, string_value(atom), Value(uintptr(&row)), {.Enumerable, .Configurable, .Accessor, .Lazy, .Row}) != nil) or_return
		}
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
	if class.iterates != "" {
		method_share(vm, proto, class.iterates, proto, vm.names[.Iterator]) or_return
	}
	if class.iterates_async != "" {
		method_share(vm, proto, class.iterates_async, proto, vm.names[.Async_Iterator]) or_return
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
	if .Bytes in entry.flags {
		return buffers_ready(vm) // which writes to the entry
	}
	if .Family in entry.flags {
		entry.value = (transmute(Family_Proc)uintptr(entry.value))(vm) or_return
		entry.flags = HIDDEN
		return true
	}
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

// -- Scopes --

// Global variables: those of the page, or of a document in a frame of it. All else is shared, as the classes are, so there is one
// realm. Each script belongs to one of them, with all functions in it and what they evaluate.
// https://262.ecma-international.org/11.0/#sec-global-environment-records
Scope :: struct {
	using header:    Header,
	global:          ^Object, // whose properties are the variables
	lexicals:        Table, // what let, const and class declare outside of functions
	lexical_version: u32, // changes with each of them, as one can hide a property of the global object
}

@(private)
scope_new :: proc "contextless" (vm: ^VM, global: ^Object) -> ^Scope {
	s := (^Scope)(block_new(vm, .Scope, size_of(Scope)))
	if s != nil {
		s.global, s.lexical_version = global, 1
	}
	return s
}

// Has scripts run with an object of the host as their global one. `find` of that has to give what `vm_builtin` knows. What was
// put into it before stays only if it `keeps` that. The host marks the scope while collecting, by `scope_value`.
vm_scope_new :: proc "contextless" (vm: ^VM, global: ^Object, keeps: bool) -> (scope: ^Scope, ok: bool) {
	mark := vm.temps_count
	defer vm.temps_count = mark
	scope = scope_new(vm, global)
	(scope != nil) or_return
	if !keeps {
		global.table = {}
	}
	own := native_new(vm, vm.names[.Eval], global_eval, 1)
	(own != nil) or_return
	own.data[0] = scope_value(scope)
	define(vm, global, vm.names[.Eval], object_value(own), HIDDEN) or_return
	for name in ([3]string{"undefined", "NaN", "Infinity"}) { // the only ones that `vm_builtin` leaves out
		key := key_of(vm, name) or_return
		if table_find(&global.table, key) == nil {
			(entry_add(vm, global, key, table_find(&vm.global.table, key).value, {}) != nil) or_return
		}
	}
	keep_block(vm, scope)
	return scope, true
}

scope_value :: proc "contextless" (scope: ^Scope) -> Value {
	return pointer_value(.Internal, scope)
}

// Of the script that runs, or that of the page if none does
scope_running :: proc "contextless" (vm: ^VM) -> ^Scope {
	return vm.frames[vm.frame_count - 1].function.code.source.scope if vm.frame_count > 0 else vm.scope
}

// The same for the function that is at a place in the calls, or for the page if there is none
scope_at :: proc "contextless" (vm: ^VM, at: int) -> ^Scope {
	return vm.frames[at].function.code.source.scope if at < vm.frame_count else vm.scope
}

// The global object for a function: of the script that it is from, or that of the page
vm_global_of :: proc "contextless" (vm: ^VM, f: Value) -> Value {
	code := (^Function)(as_object(f)).code if is_callable(f) else nil
	return object_value(code.source.scope.global if code != nil else vm.global)
}

// All that the global object has by now is for each scope. What the host puts there later is for the page alone.
vm_builtins_end :: proc "contextless" (vm: ^VM) {
	vm.builtins = vm.global.table.count
}

// -- Collecting --

/*
A page has one object in the script for each element that a script has seen, and a script must not notice if that goes
and comes again. So the host keeps those with which it could: that is what `vm_would_miss` says. What it does:

`VM.host_roots` is called once at the start, and marks what the host itself still needs. After that `trace` is called for
each object that is kept, so an element can mark what belongs to its document. It should do so only for the first of them
in each collection: `VM.collections` is another number each time. This takes no more time than there are objects.

`VM.host_sweep` is called once at the end, before anything is freed. There the host forgets what is not marked.

None of the three may make anything or run anything in the VM. The program ends if it does.
*/
Phase :: enum u8 {
	None,
	Marking,
	Sweeping,
}

// Whether a script could tell if this object was replaced by a new one for the same thing: it has properties of its own or
// another prototype, takes no new ones, or something that is weak refers to it.
vm_would_miss :: proc "contextless" (h: ^Host, usual_proto: ^Object) -> bool {
	return h.table.live > 0 || h.proto != usual_proto || h.flags & {.Closed, .Held_Weakly} != {}
}

@(private)
no_collection :: #force_inline proc "contextless" (vm: ^VM) {
	if vm.phase != .None {
		intrinsics.trap() // a mistake of the host, and to go on would free what is in use
	}
}

// -- Calls --

// What a function threw
Caught :: struct {
	value:        Value,
	line, column: u32, // 0 if it is not known
	name:         Value, // a string, of the script that threw it, as `vm_eval` got it, or UNDEFINED
	global:       Value, // the global object of that script, or UNDEFINED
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
		caught, threw = caught_take(vm)
	}
	leave(vm, temps, result)
	keep(vm, caught.value)
	keep(vm, caught.name)
	keep(vm, caught.global)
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

// Calls a function once a promise is decided, with the value and whether it was fulfilled. For a host that goes on with
// something then, as it needs only one function and no promise of its own for that.
// https://262.ecma-international.org/11.0/#sec-performpromisethen
vm_promise_wait :: proc "contextless" (vm: ^VM, p: ^Promise, f: Value) -> bool {
	callable_check(vm, f) or_return
	return promise_wait(vm, p, UNDEFINED, UNDEFINED, as_object(f))
}

@(private="file")
caught_take :: proc "contextless" (vm: ^VM) -> (caught: Caught, ok: bool) {
	caught.line, caught.column = place_find(vm, vm.error_place)
	if from := vm.error_place.source; from != nil {
		caught.name, caught.global = keep(vm, from.name), keep(vm, object_value(from.scope.global))
	}
	caught.value, ok = exception_take(vm)
	return caught if ok else {}, ok
}

// Gives what a function threw that nobody can catch to the host, if it wants that. False if the script has to end.
@(private)
uncaught_tell :: proc "contextless" (vm: ^VM) -> bool {
	if vm.on_uncaught == nil {
		return false
	}
	caught := caught_take(vm) or_return
	vm.on_uncaught(vm, vm.host_user_ptr, caught)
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