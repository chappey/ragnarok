#+vet !unused-procedures
package js

/*
Async functions, and `await`: https://262.ecma-international.org/11.0/#sec-async-function-objects

One that never waits is called like any other, and gets a promise when it returns. The first `await` makes a Coroutine of it
(coroutine.odin), and its promise, which the caller has from then on. The promise that it waits for has the Coroutine where
others have the promise for the next one, so nothing more is made for each `await`.
*/

@(private)
async_setup :: proc "contextless" (vm: ^VM) -> bool {
	function_kind_add(vm, "AsyncFunction", .Async_Function, .Async_Function, {.Async}) or_return
	itself := native_new(vm, vm.names[.Async_Iterator], iterator_itself, 0)
	(itself != nil) or_return
	(entry_add(vm, vm.protos[.Async_Iterator_Base], vm.names[.Async_Iterator], object_value(itself), HIDDEN) != nil) or_return
	proto := vm.protos[.Async_Generator]
	proto.proto = vm.protos[.Async_Iterator_Base]
	(entry_add(vm, proto, vm.names[.Constructor], object_value(vm.protos[.Async_Generator_Function]), {.Configurable}) != nil) or_return
	for name, how in ASYNC_METHODS {
		if how == .None {
			continue
		}
		f := native_new(vm, vm.names[name], async_generator_call, 1)
		(f != nil) or_return
		f.data[0] = int_value(i32(how))
		(entry_add(vm, proto, vm.names[name], object_value(f), HIDDEN) != nil) or_return
	}
	tag_add(vm, proto, "AsyncGenerator") or_return
	return function_kind_add(vm, "AsyncGeneratorFunction", .Async_Generator_Function, .Async_Generator, {.Async, .Generator})
}

@(private="file", rodata)
ASYNC_METHODS := #partial [Resume]Name{.Next = .Next, .Return = .Return, .Throw = .Throw}

// Does what coroutine_step leaves to it.
@(private)
async_step :: proc "contextless" (vm: ^VM, frame: ^Frame, op: Op, operand: int) -> bool {
	pc := frame.pc - 1
	top := &vm.stack[vm.top - 1]
	insts := frame.function.code.insts
	slots := vm.stack[frame.base + operand:]
	#partial switch op {
	case .Await, .Await_Inner: // https://262.ecma-international.org/11.0/#await
		p := promise_from(vm, top^) or_return
		result := UNDEFINED
		c := coroutine_of(vm, frame)
		if c == nil {
			c = coroutine_new(vm, frame, .Coroutine, nil)
			(c != nil) or_return
			c.waiting = promise_new(vm)
			(c.waiting != nil) or_return
			result = object_value(c.waiting)
		}
		promise_wait(vm, p, UNDEFINED, UNDEFINED, c) or_return
		vm.top -= 1
		coroutine_stop(vm, c, frame, pc, .Awaiting)
		vm.stack[vm.top - 1] = result

	case .Yield, .Yield_Inner: // https://262.ecma-international.org/11.0/#sec-asyncgeneratoryield
		c := coroutine_of(vm, frame)
		value := keep(vm, top^ if op == .Yield else get_name(vm, top^, .Value) or_return)
		vm.top -= 1
		coroutine_stop(vm, c, frame, pc, .Suspended)
		vm.stack[vm.top - 1] = UNDEFINED
		return call_answer(vm, c, value, false)

	case .Iter_Open_Async:
		iterator, next := iterator_open_async(vm, top^) or_return
		slots[0], slots[1] = iterator, next
		vm.top -= 1

	case .Iter_Call:
		return method_begin(vm, slots[1], slots[0])

	case .Iter_Result:
		value, done := result_read(vm, top^) or_return
		top^ = value
		frame.pc += 1
		if done {
			vm.top -= 1
			frame.pc = int(insts[pc + 1])
		}

	case .Iter_Close_Async:
		frame.pc += 1
		method := get_name(vm, slots[0], .Return) or_return
		if !is_nullish(method) {
			return method_begin(vm, method, slots[0])
		}
		frame.pc = int(insts[pc + 1])

	case .Iter_Closed:
		if !is_object(top^) {
			return throw_type(vm, "Iterator result is not an object")
		}
		vm.top -= 1

	case .Finish: // https://262.ecma-international.org/11.0/#sec-async-functions-abstract-operations-async-function-start
		c := coroutine_of(vm, frame)
		if .Generator in frame.function.code.traits {
			value := keep(vm, top^)
			keep(vm, object_value(c))
			if vm.open_cells != nil {
				cells_close(vm, frame.base - 1)
			}
			coroutine_free(vm, c)
			vm.top = frame.base - 1
			vm.stack[vm.top - 1] = UNDEFINED
			vm.frame_count -= 1
			return call_answer(vm, c, value, true)
		}
		p := (^Promise)(c.waiting) if c != nil else promise_new(vm)
		(p != nil) or_return
		promise_resolve(vm, p, top^) or_return
		if vm.open_cells != nil {
			cells_close(vm, frame.base - 1)
		}
		if c != nil {
			coroutine_free(vm, c)
		}
		vm.top = frame.base - 1
		vm.stack[vm.top - 1] = object_value(p) if c == nil else UNDEFINED
		vm.frame_count -= 1
	}
	return true
}

@(private="file")
method_begin :: proc "contextless" (vm: ^VM, method, this: Value) -> bool {
	vm.stack[vm.top], vm.stack[vm.top + 1] = method, this
	vm.top += 2
	_, ok := begin_call(vm, 0)
	return ok
}

// If an async function in the frame that was on top has thrown, its promise has the error, and that is over. The result is
// for the caller.
@(private)
async_catch :: proc "contextless" (vm: ^VM, frame: ^Frame) -> (result: Value, ok: bool) {
	if .Async not_in frame.function.code.traits || vm.error != .Thrown {
		return
	}
	c := coroutine_of(vm, frame)
	is_generator := .Generator in frame.function.code.traits
	if is_generator && c == nil {
		return // The parameters are the matter of the caller.
	}
	error := exception_take(vm) or_return
	keep(vm, error)
	result = UNDEFINED
	p: ^Promise
	if c != nil {
		p = call_take(vm, c) or_return if is_generator else (^Promise)(c.waiting)
		coroutine_free(vm, c)
	} else {
		p = promise_new(vm)
		(p != nil) or_return
		result = object_value(p)
	}
	return result, promise_reject(vm, p, error)
}

// What it waited for is decided: https://262.ecma-international.org/11.0/#await-fulfilled and #await-rejected
@(private)
async_resume :: proc "contextless" (vm: ^VM, c: ^Coroutine, is_fulfilled: bool, value: Value) -> bool {
	if c.state != .Ending {
		module := c.function.code.source.module if .Program in c.function.code.traits else nil
		if _, ok := coroutine_run(vm, c, .Next if is_fulfilled else .Throw, value, false); !ok {
			if module != nil && vm.error > .Thrown { // It cannot tell those that wait for it any more.
				module_reject(vm, module)
			}
			return false
		}
	} else {
		c.state = .Done
		if is_fulfilled {
			call_answer(vm, c, value, true) or_return
		} else {
			p := call_take(vm, c) or_return
			promise_reject(vm, p, value) or_return
		}
	}
	return c.kind != .Async_Generator || calls_go_on(vm, c)
}

// -- Async generators: https://262.ecma-international.org/11.0/#sec-asyncgenerator-objects --

// Three values for each call in the Array: a Resume, what comes with it, and the promise that the caller got.
@(private="file")
CALL_VALUES :: 3

// The one method behind `next`, `return` and `throw`: https://262.ecma-international.org/11.0/#sec-asyncgeneratorenqueue
@(private="file")
async_generator_call :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	how := vm.callee.data[0]
	p := promise_new(vm)
	(p != nil) or_return
	if !is_object(this) || as_object(this).kind != .Async_Generator {
		throw_type(vm, "next method called on incompatible receiver, which is not an async generator")
		error := exception_take(vm) or_return
		return object_value(p), promise_reject(vm, p, error)
	}
	c := (^Coroutine)(as_object(this))
	if c.waiting == nil {
		c.waiting = array_new(vm)
		(c.waiting != nil) or_return
	}
	array_push_all(vm, (^Array)(c.waiting), how, arg(args, 0), object_value(p)) or_return
	calls_go_on(vm, c) or_return
	return object_value(p), true
}

// Takes the first call away, to be answered.
@(private="file")
call_take :: proc "contextless" (vm: ^VM, c: ^Coroutine) -> (p: ^Promise, ok: bool) {
	calls := (^Array)(c.waiting)
	p = (^Promise)(as_object(keep(vm, calls.items[c.first + 2])))
	c.first += CALL_VALUES
	if c.first == calls.count {
		calls.count, calls.length, c.first = 0, 0, 0
	} else if c.first >= 256 * CALL_VALUES && c.first > calls.count / 2 {
		array_shift(vm, calls, 0, int(c.first), 0) or_return
		c.first = 0
	}
	return p, true
}

// https://262.ecma-international.org/11.0/#sec-asyncgeneratorresolve
@(private="file")
call_answer :: proc "contextless" (vm: ^VM, c: ^Coroutine, value: Value, done: bool) -> bool {
	p := call_take(vm, c) or_return
	result := iterator_result(vm, value, done) or_return
	return promise_resolve(vm, p, result)
}

// Runs it for one call after the other, until there are none or it has to wait. That is a loop and not in the instructions
// that answer, so thousands of calls do not go deeper. https://262.ecma-international.org/11.0/#sec-asyncgeneratorresumenext
@(private="file")
calls_go_on :: proc "contextless" (vm: ^VM, c: ^Coroutine) -> bool {
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		calls := (^Array)(c.waiting)
		if c.state == .Running || c.state == .Awaiting || c.state == .Ending || calls.count == 0 {
			return true
		}
		burn(vm, 1) or_return
		how, value := Resume(as_int(calls.items[c.first])), keep(vm, calls.items[c.first + 1])
		if c.state == .Start && how != .Next {
			coroutine_free(vm, c)
		}
		switch {
		case c.state != .Done:
			coroutine_run(vm, c, how, value, false) or_return
		case how == .Next:
			call_answer(vm, c, UNDEFINED, true) or_return
		case how == .Throw:
			p := call_take(vm, c) or_return
			promise_reject(vm, p, value) or_return
		case:
			c.state = .Ending
			if p, ok := promise_from(vm, value); ok {
				promise_wait(vm, p, UNDEFINED, UNDEFINED, c) or_return
				return true
			}
			error := exception_take(vm) or_return
			c.state = .Done
			p := call_take(vm, c) or_return
			promise_reject(vm, p, error) or_return
		}
	}
}

// -- Iterators for them --

// `next` is null if it has none, so to call it throws.
// https://262.ecma-international.org/11.0/#sec-getiterator with the hint async
iterator_open_async :: proc "contextless" (vm: ^VM, from: Value) -> (iterator, next: Value, ok: bool) {
	method := UNDEFINED if is_nullish(from) else get(vm, from, vm.names[.Async_Iterator]) or_return
	if is_nullish(method) {
		iterator, next = iterator_open(vm, from) or_return
		return async_from_sync(vm, iterator, next)
	}
	iterator = call(vm, method, from) or_return
	if !is_object(iterator) {
		throw_type(vm, "Result of the Symbol.asyncIterator method is not an object")
		return
	}
	next = get_name(vm, iterator, .Next) or_return
	if next == UNDEFINED {
		next = NULL // as in iterator_open, where undefined stands for one of our own
	}
	return iterator, next, true
}

/*
https://262.ecma-international.org/11.0/#sec-async-from-sync-iterator-objects

As no script ever has one, it is an object with functions of its own. That an iterator is closed when one of its promises is
rejected, or when it has no `throw`, is from the 16th edition:
https://262.ecma-international.org/16.0/#sec-asyncfromsynciteratorcontinuation
*/
@(private)
async_from_sync :: proc "contextless" (vm: ^VM, iterator, next: Value) -> (result, method: Value, ok: bool) {
	shared := array_of(vm, iterator, next)
	(shared != nil) or_return
	o := plain_new(vm)
	(o != nil) or_return
	for name, how in ASYNC_METHODS {
		if how == .None {
			continue
		}
		f := native_with(vm, sync_call, 1, object_value(shared), int_value(i32(how))) or_return
		(entry_add(vm, o, vm.names[name], f, HIDDEN) != nil) or_return
		if how == .Next {
			method = f
		}
	}
	return object_value(o), method, true
}

@(private="file")
sync_call :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	shared, how := (^Array)(as_object(vm.callee.data[0])), Resume(as_int(vm.callee.data[1]))
	p := promise_new(vm)
	(p != nil) or_return
	if !sync_go_on(vm, p, shared.items[0], shared.items[1], how, args) {
		error := exception_take(vm) or_return
		promise_reject(vm, p, error) or_return
	}
	return object_value(p), true
}

@(private="file")
sync_go_on :: proc "contextless" (vm: ^VM, p: ^Promise, iterator, next: Value, how: Resume, args: []Value) -> bool {
	value: Value
	done: bool
	if how == .Next && next == UNDEFINED {
		value, done = iterator_step(vm, (^Iterator)(as_object(iterator))) or_return
	} else {
		method := next
		if how != .Next {
			method = get_name(vm, iterator, ASYNC_METHODS[how]) or_return
			if is_nullish(method) && how == .Return {
				result := iterator_result(vm, arg(args, 0), true) or_return
				return promise_resolve(vm, p, result)
			}
			if is_nullish(method) {
				iterator_close(vm, iterator) or_return
				return throw_type(vm, "The iterator does not provide a 'throw' method")
			}
		}
		result := call(vm, method, iterator, ..args) or_return
		if !is_object(result) {
			return throw_type(vm, "Iterator result is not an object")
		}
		done = to_boolean(get_name(vm, result, .Done) or_return)
		value = get_name(vm, result, .Value) or_return
	}
	closes := !done && how != .Return
	each, ok := promise_from(vm, value)
	if !ok {
		if closes {
			iterator_close(vm, iterator, true)
		}
		return false
	}
	on_fulfilled := native_with(vm, sync_value, 1, TRUE if done else FALSE) or_return
	on_rejected := UNDEFINED
	if closes {
		on_rejected = native_with(vm, sync_failed, 1, iterator) or_return
	}
	return promise_wait(vm, each, on_fulfilled, on_rejected, p)
}

@(private="file")
sync_value :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return iterator_result(vm, arg(args, 0), vm.callee.data[0] == TRUE)
}

@(private="file")
sync_failed :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	iterator_close(vm, vm.callee.data[0], true) or_return
	return UNDEFINED, throw(vm, arg(args, 0))
}
