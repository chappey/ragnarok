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
	return function_kind_add(vm, "AsyncFunction", .Async_Function, .Async_Function, {.Async})
}

// Does what coroutine_step leaves to it.
@(private)
async_step :: proc "contextless" (vm: ^VM, frame: ^Frame, op: Op, operand: int) -> bool {
	pc := frame.pc - 1
	top := &vm.stack[vm.top - 1]
	#partial switch op {
	case .Await: // https://262.ecma-international.org/11.0/#await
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

	case .Finish: // https://262.ecma-international.org/11.0/#sec-async-functions-abstract-operations-async-function-start
		c := coroutine_of(vm, frame)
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

// If an async function in the frame that was on top has thrown, its promise has the error, and that is over. The result is
// for the caller.
@(private)
async_catch :: proc "contextless" (vm: ^VM, frame: ^Frame) -> (result: Value, ok: bool) {
	if .Async not_in frame.function.code.traits || vm.error != .Thrown {
		return
	}
	error := exception_take(vm) or_return
	keep(vm, error)
	result = UNDEFINED
	c := coroutine_of(vm, frame)
	p: ^Promise
	if c != nil {
		p = (^Promise)(c.waiting)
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
	coroutine_run(vm, c, .Next if is_fulfilled else .Throw, value, false) or_return
	return true
}
