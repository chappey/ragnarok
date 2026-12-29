#+vet !unused-procedures
package js

/*
What has to be disposed of: `using` and `await using`, DisposableStack and AsyncDisposableStack.
https://tc39.es/ecma262/#sec-operations-on-disposable-objects

A scope with a `using` has a Disposable_Stack that no script ever sees, once there is something to put into it. Its
instructions go through that with `scope_dispose`, and wait in between if they have to. An AsyncDisposableStack does the same
without a function: it waits for each promise in place of the next promise, as a From_Async does.
*/
Disposable_Stack :: struct { // and AsyncDisposableStack
	using object: Object,
	resources:    ^Array, // RESOURCE_VALUES for each, or nil if there was none
	promise:      ^Promise, // for the end of disposeAsync
	error:        Value, // what counts of all that was thrown, if `has_failed`
	has_failed:   bool,
	is_disposed:  bool,
	needs_await:  bool, // there was nothing in an `await using`, for which it has to wait all the same
	has_awaited:  bool,
}

// The value, its method or undefined if there is nothing to call, and a Resource_How
@(private="file")
RESOURCE_VALUES :: 3

@(private="file")
Resource_Flag :: enum u8 {
	Async, // what the method gives is awaited
	From_Sync, // but not that, only what it throws, as it is the method of a `using`
	As_Argument, // the method gets the value so, and not as `this`
}

@(private="file")
Resource_How :: bit_set[Resource_Flag; u8]

@(private="file", rodata)
STACK_METHODS := [?]Method{{"adopt", stack_adopt, 2}, {"defer", stack_defer, 1}, {"move", stack_move, 0}, {"use", stack_use, 1}}

@(private="file", rodata)
DISPOSE_METHODS := [?]Method{{"dispose", stack_dispose, 0}}

@(private="file", rodata)
DISPOSE_ASYNC_METHODS := [?]Method{{"disposeAsync", stack_dispose_async, 0}}

@(private)
dispose_setup :: proc "contextless" (vm: ^VM) -> bool {
	family_add(vm, "DisposableStack", proc "contextless" (vm: ^VM) -> (made: Value, ok: bool) {
		return stack_class_make(vm, "DisposableStack", false)
	}) or_return
	family_add(vm, "AsyncDisposableStack", proc "contextless" (vm: ^VM) -> (made: Value, ok: bool) {
		return stack_class_make(vm, "AsyncDisposableStack", true)
	}) or_return
	f := native_new(vm, vm.names[.Dispose], iterator_dispose, 0)
	(f != nil) or_return
	(entry_add(vm, vm.protos[.Iterator_Base], vm.names[.Dispose], object_value(f), HIDDEN) != nil) or_return
	f = native_new(vm, vm.names[.Async_Dispose], async_iterator_dispose, 0)
	(f != nil) or_return
	return entry_add(vm, vm.protos[.Async_Iterator_Base], vm.names[.Async_Dispose], object_value(f), HIDDEN) != nil
}

// All functions of a class find in their data whether it is the async one.
@(private="file")
stack_class_make :: proc "contextless" (vm: ^VM, name: string, is_async: bool) -> (made: Value, ok: bool) {
	which := Proto.Async_Disposable_Stack if is_async else .Disposable_Stack
	proto := plain_new(vm)
	(proto != nil) or_return
	vm.protos[which] = proto
	f := class_make(vm, name, stack_make, 0, which, STACK_METHODS[:], data = int(is_async)) or_return
	methods_add(vm, proto, DISPOSE_ASYNC_METHODS[:] if is_async else DISPOSE_METHODS[:]) or_return
	if is_async {
		method_share(vm, proto, "disposeAsync", proto, vm.names[.Async_Dispose]) or_return
	} else {
		method_share(vm, proto, "dispose", proto, vm.names[.Dispose]) or_return
	}
	getter_add(vm, proto, "disposed", stack_disposed, data = int(is_async)) or_return
	return object_value(f), tag_add(vm, proto, name)
}

// -- Resources --

@(private="file")
resource_add :: proc "contextless" (vm: ^VM, d: ^Disposable_Stack, value, method: Value, how: Resource_How) -> bool {
	if d.resources == nil {
		d.resources = array_new(vm)
		(d.resources != nil) or_return
	}
	return array_push_all(vm, d.resources, value, method, int_value(i32(transmute(u8)how)))
}

// https://tc39.es/ecma262/#sec-adddisposableresource
// https://tc39.es/ecma262/#sec-getdisposemethod
@(private="file")
resource_use :: proc "contextless" (vm: ^VM, d: ^Disposable_Stack, value: Value, is_async: bool) -> bool {
	if is_nullish(value) {
		return !is_async || resource_add(vm, d, UNDEFINED, UNDEFINED, {.Async})
	}
	if !is_object(value) {
		buffer: [64]u8
		return throw_type(vm, "%s cannot be disposed of, as it is not an object", value_text(value, buffer[:]))
	}
	how: Resource_How
	method := UNDEFINED
	if is_async {
		how = {.Async}
		method = method_of(vm, value, vm.names[.Async_Dispose]) or_return
	}
	if method == UNDEFINED {
		method = method_of(vm, value, vm.names[.Dispose]) or_return
		if is_async {
			how += {.From_Sync}
		}
	}
	if method == UNDEFINED {
		return throw_type(vm, "The object has no Symbol.asyncDispose or Symbol.dispose method" if is_async else "The object has no Symbol.dispose method")
	}
	return resource_add(vm, d, value, method, how)
}

// Notes what was thrown. An error before that is in the new one.
@(private="file")
dispose_fail :: proc "contextless" (vm: ^VM, d: ^Disposable_Stack, thrown: Value) -> bool {
	if !d.has_failed {
		d.error, d.has_failed = thrown, true
		return true
	}
	e := error_object_new(vm, vm.protos[.Suppressed_Error])
	(e != nil) or_return
	trace_take(vm, e) or_return
	suppressed_fill(vm, e, thrown, d.error) or_return
	d.error = object_value(e)
	return true
}

@(private)
suppressed_fill :: proc "contextless" (vm: ^VM, e: ^Object, error, suppressed: Value) -> bool {
	return value_add(vm, e, "error", error, HIDDEN) && value_add(vm, e, "suppressed", suppressed, HIDDEN)
}

// Disposes of the last one and those before it, until there are none or it has to wait for something. False only for what no
// script can catch.
// https://tc39.es/ecma262/#sec-disposeresources
@(private="file")
dispose_next :: proc "contextless" (vm: ^VM, d: ^Disposable_Stack) -> (waits_for: Value, waits: bool, ok: bool) {
	mark := vm.temps_count
	for list := d.resources; list != nil && list.count > 0; {
		vm.temps_count = mark
		burn(vm, 1) or_return
		resource := list.items[list.count - RESOURCE_VALUES:list.count]
		value, method, how := resource[0], resource[1], transmute(Resource_How)u8(as_int(resource[2]))
		if .Async not_in how && d.needs_await && !d.has_awaited {
			d.needs_await = false
			return UNDEFINED, true, true
		}
		list.count -= RESOURCE_VALUES
		list.length = list.count
		if method == UNDEFINED {
			d.needs_await = true
			continue
		}
		result: Value
		called: bool
		if .As_Argument in how {
			result, called = call(vm, method, UNDEFINED, value)
		} else {
			result, called = call(vm, method, value)
		}
		if !called {
			thrown := exception_take(vm) or_return
			if .From_Sync not_in how {
				dispose_fail(vm, d, thrown) or_return
				continue
			}
			p := promise_new(vm)
			(p != nil) or_return
			promise_reject(vm, p, thrown) or_return
			result = object_value(p)
		} else if .From_Sync in how {
			result = UNDEFINED
		}
		if .Async in how {
			d.has_awaited = true
			return result, true, true
		}
	}
	waits = d.needs_await && !d.has_awaited
	d.needs_await = false
	return UNDEFINED, waits, true
}

// -- Scopes --

/*
What such a scope has in its slots: the first two are those of a `finally`, which are a value and what is to happen with it, and
the third is the Disposable_Stack, or undefined as long as there is none.
*/
@(private)
SCOPE_SLOTS :: 3

@(private)
scope_use :: proc "contextless" (vm: ^VM, slots: []Value, value: Value, is_async: bool) -> bool {
	if slots[2] == UNDEFINED {
		if is_nullish(value) && !is_async {
			return true
		}
		d := object_new(vm, Disposable_Stack, .Disposable_Stack, nil)
		(d != nil) or_return
		slots[2] = object_value(d)
	}
	return resource_use(vm, (^Disposable_Stack)(as_object(slots[2])), value, is_async)
}

// As `dispose_next`. What is thrown takes the place of whatever was to happen.
@(private)
scope_dispose :: proc "contextless" (vm: ^VM, slots: []Value) -> (waits_for: Value, waits: bool, ok: bool) {
	if slots[2] == UNDEFINED {
		return UNDEFINED, false, true
	}
	d := (^Disposable_Stack)(as_object(slots[2]))
	d.error, d.has_failed = slots[0], slots[1] == int_value(THROWN_EXIT)
	waits_for, waits = dispose_next(vm, d) or_return
	scope_failed(slots, d)
	return waits_for, waits, true
}

// What the scope has waited for was rejected.
@(private)
scope_dispose_failed :: proc "contextless" (vm: ^VM, slots: []Value, thrown: Value) -> bool {
	d := (^Disposable_Stack)(as_object(slots[2]))
	dispose_fail(vm, d, thrown) or_return
	scope_failed(slots, d)
	return true
}

@(private="file")
scope_failed :: proc "contextless" (slots: []Value, d: ^Disposable_Stack) {
	if d.has_failed {
		slots[0], slots[1] = d.error, int_value(THROWN_EXIT)
	}
}

// -- DisposableStack and AsyncDisposableStack --
// https://tc39.es/ecma262/#sec-disposablestack-objects
// https://tc39.es/ecma262/#sec-asyncdisposablestack-objects

@(private="file")
stack_new :: proc "contextless" (vm: ^VM, is_async: bool, proto: ^Object) -> ^Disposable_Stack {
	return object_new(vm, Disposable_Stack, .Async_Disposable_Stack if is_async else .Disposable_Stack, proto)
}

@(private="file")
is_async_class :: proc "contextless" (vm: ^VM) -> bool {
	return vm.callee.data[0] == int_value(1)
}

@(private="file")
this_stack :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Disposable_Stack, ok: bool) {
	is_async := is_async_class(vm)
	if !is_object(this) || as_object(this).kind != (.Async_Disposable_Stack if is_async else .Disposable_Stack) {
		return nil, throw_type(vm, "Receiver is not an AsyncDisposableStack" if is_async else "Receiver is not a DisposableStack")
	}
	return (^Disposable_Stack)(as_object(this)), true
}

// The same if something can still be put into it
@(private="file")
this_stack_open :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Disposable_Stack, ok: bool) {
	d = this_stack(vm, this) or_return
	return d, !d.is_disposed || throw_error(vm, .Reference_Error, "The stack is already disposed of")
}

@(private="file")
stack_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor requires 'new'")
	}
	is_async := is_async_class(vm)
	proto := proto_for(vm, vm.new_target, .Async_Disposable_Stack if is_async else .Disposable_Stack) or_return
	d := stack_new(vm, is_async, proto)
	return object_value(d), d != nil
}

@(private="file")
stack_disposed :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_stack(vm, this) or_return
	return bool_value(d.is_disposed), true
}

@(private="file")
stack_adopt :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_stack_open(vm, this) or_return
	callable_check(vm, arg(args, 1)) or_return
	return args[0], resource_add(vm, d, args[0], args[1], {.As_Argument, .Async} if is_async_class(vm) else {.As_Argument})
}

@(private="file")
stack_defer :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_stack_open(vm, this) or_return
	callable_check(vm, arg(args, 0)) or_return
	return UNDEFINED, resource_add(vm, d, UNDEFINED, args[0], {.Async} if is_async_class(vm) else {})
}

@(private="file")
stack_use :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_stack_open(vm, this) or_return
	return arg(args, 0), resource_use(vm, d, arg(args, 0), is_async_class(vm))
}

// https://tc39.es/ecma262/#sec-disposablestack.prototype.move
@(private="file")
stack_move :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_stack_open(vm, this) or_return
	is_async := is_async_class(vm)
	made := stack_new(vm, is_async, vm.protos[.Async_Disposable_Stack if is_async else .Disposable_Stack])
	(made != nil) or_return
	made.resources, d.resources, d.is_disposed = d.resources, nil, true
	return object_value(made), true
}

// https://tc39.es/ecma262/#sec-disposablestack.prototype.dispose
@(private="file")
stack_dispose :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_stack(vm, this) or_return
	if d.is_disposed {
		return UNDEFINED, true
	}
	d.is_disposed = true
	_, _ = dispose_next(vm, d) or_return // It never waits, as nothing in it is async.
	return UNDEFINED, !d.has_failed || throw(vm, d.error)
}

// https://tc39.es/ecma262/#sec-asyncdisposablestack.prototype.disposeAsync
@(private="file")
stack_dispose_async :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := promise_new(vm)
	(p != nil) or_return
	// Without data, unlike the other methods, as only one class has it
	if !is_object(this) || as_object(this).kind != .Async_Disposable_Stack {
		throw_type(vm, "Receiver is not an AsyncDisposableStack")
		error := exception_take(vm) or_return
		return object_value(p), promise_reject(vm, p, error)
	}
	d := (^Disposable_Stack)(as_object(this))
	if d.is_disposed {
		return object_value(p), promise_resolve(vm, p, UNDEFINED)
	}
	d.is_disposed, d.promise = true, p
	return object_value(p), stack_go_on(vm, d)
}

// Until it waits again, or is through and says so.
@(private="file")
stack_go_on :: proc "contextless" (vm: ^VM, d: ^Disposable_Stack) -> bool {
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		value, waits := dispose_next(vm, d) or_return
		if !waits {
			return promise_reject(vm, d.promise, d.error) if d.has_failed else promise_resolve(vm, d.promise, UNDEFINED)
		}
		if p, ok := promise_from(vm, value); ok {
			return promise_wait(vm, p, UNDEFINED, UNDEFINED, d)
		}
		thrown := exception_take(vm) or_return
		dispose_fail(vm, d, thrown) or_return
	}
}

// What it waited for is decided. Only something that no script can catch gives false.
@(private)
stack_resume :: proc "contextless" (vm: ^VM, d: ^Disposable_Stack, is_fulfilled: bool, value: Value) -> bool {
	if !is_fulfilled {
		dispose_fail(vm, d, value) or_return
	}
	return stack_go_on(vm, d)
}

// -- Iterators --

// https://tc39.es/ecma262/#sec-%iteratorprototype%-%symbol.dispose%
@(private="file")
iterator_dispose :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if method := method_of(vm, this, vm.names[.Return]) or_return; method != UNDEFINED {
		_ = call(vm, method, this) or_return
	}
	return UNDEFINED, true
}

// https://tc39.es/ecma262/#sec-%asynciteratorprototype%-%symbol.asyncdispose%
@(private="file")
async_iterator_dispose :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	begin :: proc "contextless" (vm: ^VM, this: Value, p: ^Promise) -> bool {
		method := method_of(vm, this, vm.names[.Return]) or_return
		if method == UNDEFINED {
			return promise_resolve(vm, p, UNDEFINED)
		}
		result := call(vm, method, this) or_return
		each := promise_from(vm, result) or_return
		on_fulfilled := native_with(vm, nothing, 1) or_return
		return promise_wait(vm, each, on_fulfilled, UNDEFINED, p)
	}
	p := promise_new(vm)
	(p != nil) or_return
	if !begin(vm, this, p) {
		error := exception_take(vm) or_return
		promise_reject(vm, p, error) or_return
	}
	return object_value(p), true
}
