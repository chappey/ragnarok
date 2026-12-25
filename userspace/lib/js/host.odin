package js

/*
What a program that has scripts gives them, beyond single functions: calls that go on after a
listener threw, and jobs. A page needs all of it: https://webidl.spec.whatwg.org/#javascript-binding

A script is hostile, and most of what is here can run one: a setter that the host calls can run listeners. So no pointer
into data of the host or of the VM may be held over a call that can.
*/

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