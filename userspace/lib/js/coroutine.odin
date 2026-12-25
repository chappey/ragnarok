#+vet !unused-procedures
package js

import "base:intrinsics"

/*
Functions that stop in the middle: here are generators, https://262.ecma-international.org/11.0/#sec-generator-objects, and
what they share with async functions, which are in async.odin.

Such a function has a frame like any other while it runs. When it stops, all that it has on the stack goes to a Coroutine, and
back when it goes on. The room for that is made once, so nothing can fail while it stops, and a generator that is dropped is
only memory. A call of `next` in a script does not run anything itself: it puts the frame back on the stack, and the
interpreter goes on with that. So no native is ever below a function that stops.

An instruction that stops has behind it what happens next. `coroutine_push` looks at it to see how the function goes on.
*/

@(private="file")
code_values :: proc "contextless" (code: ^Code) -> int {
	return int(1 + code.slots + code.stack)
}

// For the function that runs in a frame. It takes the place of the function on the stack.
@(private)
coroutine_new :: proc "contextless" (vm: ^VM, frame: ^Frame, kind: Kind, proto: ^Object) -> ^Coroutine {
	c := object_new(vm, Coroutine, kind, proto)
	if c == nil {
		return nil
	}
	c.function = frame.function
	c.values = raw_new(vm, Value, code_values(frame.function.code))
	if c.values == nil {
		return nil
	}
	c.state = .Running
	vm.stack[frame.base - 2] = object_value(c)
	return c
}

// That of a frame, or nil if it has none yet
@(private)
coroutine_of :: proc "contextless" (vm: ^VM, frame: ^Frame) -> ^Coroutine {
	o := as_object(vm.stack[frame.base - 2])
	return nil if o.kind == .Function else (^Coroutine)(o)
}

// Takes the frame on top away, without the instruction at `pc` being done. What is on the stack up to `vm.top` comes back
// later. The result for the caller is put where the function was by whoever calls this.
@(private)
coroutine_stop :: proc "contextless" (vm: ^VM, c: ^Coroutine, frame: ^Frame, pc: int, state: Coroutine_State) {
	from := frame.base - 1
	count := vm.top - from
	intrinsics.mem_copy_non_overlapping(c.values, &vm.stack[from], count * size_of(Value))
	first := uintptr(&vm.stack[from])
	last: ^Cell
	for cell := vm.open_cells; cell != nil && uintptr(cell.at) >= first; cell = cell.next {
		cell.at = &c.values[(uintptr(cell.at) - first) / size_of(Value)]
		cell.closed = pointer_value(.Internal, header_of(c.values))
		last = cell
	}
	if last != nil {
		c.cells, vm.open_cells, last.next = vm.open_cells, last.next, nil
	}
	c.count, c.pc, c.state = u32(count), u32(pc), state
	vm.fuel -= i64(count >> 4)
	vm.top = frame.base - 1
	vm.frame_count -= 1
}

// Puts it back, with `at` for the place of the result, and says there what it goes on with. All that can fail does so
// before anything has changed.
@(private)
coroutine_push :: proc "contextless" (vm: ^VM, c: ^Coroutine, at: int, how: Resume, value: Value, flat: bool) -> bool {
	base := at + 2
	if vm.frame_count >= vm.frames_most || at + 1 + code_values(c.function.code) > vm.stack_size {
		return throw_too_deep(vm)
	}
	burn(vm, 1 + int(c.count >> 4)) or_return
	vm.stack[at] = object_value(c)
	intrinsics.mem_copy_non_overlapping(&vm.stack[at + 1], c.values, int(c.count) * size_of(Value))
	vm.top = at + 1 + int(c.count)
	last: ^Cell
	for cell := c.cells; cell != nil; cell = cell.next {
		cell.at = &vm.stack[at + 1 + int((uintptr(cell.at) - uintptr(c.values)) / size_of(Value))]
		cell.closed = UNDEFINED
		last = cell
	}
	if last != nil {
		last.next, vm.open_cells, c.cells = vm.open_cells, c.cells, nil
	}
	c.count, c.state, c.flat, c.wrapped = 0, .Running, flat, false

	insts := c.function.code.insts
	pc := int(c.pc)
	inst := insts[pc]
	#partial switch Op(inst & 0xFF) {
	case .Start_Generator:
		pc += 1
	case .Yield:
		pc = int(insts[pc + 1]) if how == .Next else pc + 2 if how == .Throw else pc + 3
	case .Await:
		pc += 2 if how == .Next else 1
	case .Yield_Inner:
		if how == .Return && c.kind == .Async_Generator {
			pc += 2 // It awaits the value first.
			break
		}
		vm.stack[base + int(inst >> 8) + 2] = int_value(i32(how))
		pc = int(insts[pc + 1])
	case .Await_Inner:
		vm.stack[base + int(inst >> 8) + 2] = int_value(i32(Resume.Return if how == .Next else Resume.Throw))
		pc = int(insts[pc + 1])
	}
	if Op(inst & 0xFF) != .Start_Generator {
		vm.stack[vm.top] = value
		vm.top += 1
	}
	// The `new.target` of an arrow function is with it, as in begin_call.
	vm.frames[vm.frame_count] = {c.function, pc, base, c.function.data[0] if .Arrow in c.function.code.traits else UNDEFINED, false}
	vm.frame_count += 1
	return true
}

// The function in the frame on top was left by an exception, and that frame was taken away. `is_last` if whoever goes on with
// it is not in this run of the interpreter.
@(private)
coroutine_end :: proc "contextless" (vm: ^VM, frame: ^Frame, is_last: bool) {
	if c := coroutine_of(vm, frame); c != nil {
		if c.flat && !is_last {
			loop_slot(vm)^ = UNDEFINED
		}
		coroutine_free(vm, c)
	}
}

@(private)
coroutine_free :: proc "contextless" (vm: ^VM, c: ^Coroutine) {
	c.state = .Done
	if c.cells == nil { // or they still have their values there
		raw_free(vm, c.values)
	}
	c.values, c.cells, c.function, c.count = nil, nil, nil, 0
}

/*
Does one of the instructions for these functions in the frame on top. Whatever that is afterwards, its place is in
`frame.pc` and `vm.top`. If a frame was taken away, the result is on the stack, as when a function returns.
*/
@(private)
coroutine_step :: proc "contextless" (vm: ^VM, frame: ^Frame, op: Op, operand, first: int) -> bool {
	insts := frame.function.code.insts
	pc := frame.pc - 1
	top := &vm.stack[vm.top - 1]
	#partial switch op {
	case .Start_Generator:
		if .Program in frame.function.code.traits { // a module
			c := coroutine_new(vm, frame, .Coroutine, nil)
			(c != nil) or_return
			coroutine_stop(vm, c, frame, pc, .Start)
			vm.stack[vm.top - 1] = object_value(c)
			break
		}
		is_async := .Async in frame.function.code.traits
		proto := proto_for(vm, object_value(frame.function), .Async_Generator if is_async else .Generator) or_return
		c := coroutine_new(vm, frame, .Async_Generator if is_async else .Generator, proto)
		(c != nil) or_return
		coroutine_stop(vm, c, frame, pc, .Start)
		vm.stack[vm.top - 1] = object_value(c)

	case .Yield, .Yield_Inner:
		if .Async in frame.function.code.traits {
			return async_step(vm, frame, op, operand)
		}
		c := coroutine_of(vm, frame)
		value := top^
		if op == .Yield && !c.flat {
			value = iterator_result(vm, value, false) or_return
		}
		vm.top -= 1
		coroutine_stop(vm, c, frame, pc, .Suspended)
		vm.stack[vm.top - 1] = value
		if op == .Yield_Inner && c.flat {
			if vm.frame_count < first {
				c.wrapped = true // for generator_next
				break
			}
			inner, done, ok := result_read(vm, value)
			if !ok {
				loop_slot(vm)^ = UNDEFINED // It must not be closed.
				return false
			}
			if done {
				loop_leave(vm)
			} else {
				vm.stack[vm.top - 1] = inner
			}
		}

	case .Finish:
		if .Async in frame.function.code.traits {
			return async_step(vm, frame, op, operand)
		}
		c := coroutine_of(vm, frame)
		value := top^
		if !c.flat {
			value = iterator_result(vm, value, true) or_return
		}
		if vm.open_cells != nil {
			cells_close(vm, frame.base - 1)
		}
		coroutine_free(vm, c)
		vm.top = frame.base - 1
		vm.stack[vm.top - 1] = value
		vm.frame_count -= 1
		if c.flat && vm.frame_count >= first {
			loop_leave(vm)
		}

	case .Inner_Call:
		return inner_call(vm, frame, operand)

	case .Inner_Result:
		how := Resume(as_int(vm.stack[frame.base + operand + 2]))
		if !is_object(top^) {
			return throw_type(vm, "Iterator result is not an object")
		}
		if how == .None { // It was only told to end: there is no `throw`.
			return throw_type(vm, "The iterator does not provide a 'throw' method")
		}
		done := get_name(vm, top^, .Done) or_return
		if !to_boolean(done) {
			frame.pc += 2
			break
		}
		top^ = get_name(vm, top^, .Value) or_return
		frame.pc = int(insts[pc + 1 if how != .Return else pc + 2])

	case:
		return async_step(vm, frame, op, operand)
	}
	return true
}

// Tells the inner iterator of a yield* what the generator was told. The result takes the place of the value on the stack,
// maybe only when the function that is called returns.
@(private="file")
inner_call :: proc "contextless" (vm: ^VM, frame: ^Frame, slot: int) -> bool {
	at := vm.top - 1
	slots := vm.stack[frame.base + slot:][:3]
	iterator, method, value := slots[0], slots[1], vm.stack[at]
	how := Resume(as_int(slots[2]))
	word := frame.pc
	frame.pc += 1
	count := 1
	if how == .Next && method == UNDEFINED {
		item, done := iterator_step(vm, (^Iterator)(as_object(iterator))) or_return
		vm.stack[at] = iterator_result(vm, item, done) or_return
		return true
	}
	if how != .Next {
		method = get_name(vm, iterator, .Throw if how == .Throw else .Return) or_return
	}
	if how == .Throw && is_nullish(method) {
		slots[2] = int_value(i32(Resume.None))
		method = get_name(vm, iterator, .Return) or_return
		if is_nullish(method) {
			return throw_type(vm, "The iterator does not provide a 'throw' method")
		}
		count = 0
	} else if how == .Return && is_nullish(method) {
		frame.pc = int(frame.function.code.insts[word])
		return true
	}
	vm.stack[at], vm.stack[at + 1], vm.stack[at + 2] = method, iterator, value
	vm.top = at + 2 + count
	_, ok := begin_call(vm, count)
	return ok
}

// What an iterator gives: https://262.ecma-international.org/11.0/#sec-iteratorcomplete and #sec-iteratorvalue
@(private)
result_read :: proc "contextless" (vm: ^VM, result: Value) -> (value: Value, done: bool, ok: bool) {
	if !is_object(result) {
		throw_type(vm, "Iterator result is not an object")
		return
	}
	is_done := get_name(vm, result, .Done) or_return
	if to_boolean(is_done) {
		return UNDEFINED, true, true
	}
	value = get_name(vm, result, .Value) or_return
	return value, false, true
}

// The generator that the Iter_Next of the frame on top went on with is done. The instruction is right in front of its place.
@(private="file")
loop_leave :: proc "contextless" (vm: ^VM) {
	loop_slot(vm)^ = UNDEFINED
	frame := &vm.frames[vm.frame_count - 1]
	vm.top -= 1
	frame.pc = int(frame.function.code.insts[frame.pc - 1])
}

// Where that instruction has its iterator
@(private="file")
loop_slot :: proc "contextless" (vm: ^VM) -> ^Value {
	frame := &vm.frames[vm.frame_count - 1]
	return &vm.stack[frame.base + int(frame.function.code.insts[frame.pc - 2] >> 8)]
}

// -- Generator objects --

@(private)
generator_setup :: proc "contextless" (vm: ^VM) -> bool {
	proto := vm.protos[.Generator]
	proto.proto = vm.protos[.Iterator_Base]
	(entry_add(vm, proto, vm.names[.Constructor], object_value(vm.protos[.Generator_Function]), {.Configurable}) != nil) or_return
	@(static, rodata) NAMES := [3]Name{.Next, .Return, .Throw}
	@(static, rodata) HOW := [3]Resume{.Next, .Return, .Throw}
	for name, i in NAMES {
		f := native_new(vm, vm.names[name], nil, 1)
		(f != nil) or_return
		f.resumes = HOW[i]
		(entry_add(vm, proto, vm.names[name], object_value(f), HIDDEN) != nil) or_return
		if name == .Next {
			vm.names[.Generator_Next] = object_value(f)
		}
	}
	tag_add(vm, proto, "Generator") or_return
	return function_kind_add(vm, "GeneratorFunction", .Generator_Function, .Generator, {.Generator})
}

// https://262.ecma-international.org/11.0/#sec-generatorfunction-objects. A script only finds the constructor through a
// function of the kind.
@(private)
function_kind_add :: proc "contextless" (vm: ^VM, name: string, proto, instances: Proto, traits: bit_set[Code_Flag; u16]) -> bool {
	o := vm.protos[proto]
	o.proto = vm.protos[.Function]
	f := native_new(vm, key_of(vm, name) or_return, function_make, 1)
	(f != nil) or_return
	f.is_maker, f.data[0] = true, int_value(i32(transmute(u16)traits))
	if above := table_find(&vm.protos[.Function].table, vm.names[.Constructor]); above != nil {
		f.proto = as_object(above.value)
	}
	(entry_add(vm, f, vm.names[.Prototype], object_value(o), {}) != nil) or_return
	(entry_add(vm, o, vm.names[.Constructor], object_value(f), {.Configurable}) != nil) or_return
	if instances != proto {
		(entry_add(vm, o, vm.names[.Prototype], object_value(vm.protos[instances]), {.Configurable}) != nil) or_return
	}
	return tag_add(vm, o, name)
}

// Whether there is anything to go on with: https://262.ecma-international.org/11.0/#sec-generatorvalidate
@(private)
generator_begin :: proc "contextless" (vm: ^VM, c: ^Coroutine) -> (done: bool, ok: bool) {
	if c.state == .Running {
		return false, throw_type(vm, "Generator is already running")
	}
	return c.state == .Done, true
}

// A call of `next`, `throw` or `return`, which is on the stack from `at` on. As begin_call: if there is no new frame, the
// result is on the stack.
@(private)
generator_call :: proc "contextless" (vm: ^VM, how: Resume, at: int) -> (pushed: bool, ok: bool) {
	this := vm.stack[at + 1]
	value := vm.stack[at + 2] if vm.top > at + 2 else UNDEFINED
	if !is_object(this) || as_object(this).kind != .Generator {
		return false, throw_type(vm, "next method called on incompatible receiver, which is not a generator")
	}
	c := (^Coroutine)(as_object(this))
	done := generator_begin(vm, c) or_return
	if c.state == .Start && how != .Next {
		coroutine_free(vm, c)
		done = true
	}
	if !done {
		return true, coroutine_push(vm, c, at, how, value, false)
	}
	burn(vm, 1) or_return
	if how == .Throw {
		return false, throw(vm, value)
	}
	result := iterator_result(vm, value if how == .Return else UNDEFINED, true) or_return
	vm.stack[at] = result
	vm.top = at + 1
	return false, true
}

// For a native that goes through an iterator
@(private)
generator_next :: proc "contextless" (vm: ^VM, c: ^Coroutine) -> (value: Value, done: bool, ok: bool) {
	if generator_begin(vm, c) or_return {
		return UNDEFINED, true, true
	}
	value = coroutine_run(vm, c, .Next, UNDEFINED, true) or_return
	if c.wrapped {
		return result_read(vm, value)
	}
	done = c.state == .Done
	return UNDEFINED if done else value, done, true
}

// Goes on until it stops again
@(private)
coroutine_run :: proc "contextless" (vm: ^VM, c: ^Coroutine, how: Resume, value: Value, flat: bool) -> (result: Value, ok: bool) {
	top, temps := vm.top, vm.temps_count
	stack_check(vm) or_return
	coroutine_push(vm, c, top, how, value, flat) or_return
	vm.depth += 1
	ok = run(vm)
	vm.depth -= 1
	if ok {
		result = vm.stack[top]
	}
	vm.top, vm.temps_count = top, temps
	return keep(vm, result), ok
}
