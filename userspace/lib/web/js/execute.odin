package js

import "lib:math"

// The interpreter: a loop over the instructions of compiler.odin. No machine code is made: Security 4.1
// [doc:security#4].

@(private)
Frame :: struct {
	function:   ^Function,
	pc:         int,
	base:       int, // of its slots on the stack. In front of them are the function and `this`
	new_target: Value,
	constructs: bool,
}

// -- Calls --

// Calls a function from a native. What is thrown goes on when that returns false.
call :: proc "contextless" (vm: ^VM, f, this: Value, args: ..Value) -> (result: Value, ok: bool) {
	return call_with(vm, f, this, args, UNDEFINED)
}

// `new`, for a native
construct :: proc "contextless" (vm: ^VM, f: Value, args: []Value, new_target: Value) -> (result: Value, ok: bool) {
	return call_with(vm, f, UNDEFINED, args, new_target)
}

@(private="file")
call_with :: proc "contextless" (vm: ^VM, f, this: Value, args: []Value, new_target: Value) -> (result: Value, ok: bool) {
	top, temps := vm.top, vm.temps_count
	stack_check(vm) or_return
	if top + len(args) + 2 > vm.stack_size {
		return UNDEFINED, throw_too_deep(vm)
	}
	vm.stack[top], vm.stack[top + 1] = f, this
	copy(vm.stack[top + 2:vm.stack_size], args)
	vm.top = top + 2 + len(args)
	vm.depth += 1
	pushed: bool
	if new_target == UNDEFINED {
		pushed, ok = begin_call(vm, len(args))
	} else {
		pushed, ok = begin_construct(vm, len(args), new_target)
	}
	if pushed && ok {
		ok = run(vm)
	}
	vm.depth -= 1
	if ok {
		result = vm.stack[top]
	}
	vm.top = top
	vm.temps_count = temps
	return keep(vm, result), ok
}

// Takes a function, `this` and arguments from the stack. A native is done when it returns, with its result in their
// place; for another one there is a new frame.
@(private)
begin_call :: proc "contextless" (vm: ^VM, count: int) -> (pushed: bool, ok: bool) {
	at := vm.top - count - 2
	v := vm.stack[at]
	if !is_callable(v) {
		buffer: [64]u8
		if v == UNDEFINED && vm.missing_at == at && is_string(vm.missing) { // which method it was says more
			return false, throw_type(vm, "%s is not a function", key_text(vm.missing, buffer[:]))
		}
		return false, throw_type(vm, "%s is not a function", value_text(v, buffer[:]))
	}
	f := (^Function)(as_object(v))
	if f.code == nil {
		if f.resumes != .None {
			return generator_call(vm, f.resumes, at)
		}
		return false, native_call(vm, f, at, UNDEFINED)
	}
	if f.is_class {
		buffer: [64]u8
		return false, throw_type(vm, "Class constructor %s cannot be invoked without 'new'", key_text(f.name, buffer[:]))
	}
	// https://262.ecma-international.org/11.0/#sec-ordinarycallbindthis
	if this := vm.stack[at + 1]; !is_object(this) && f.code.traits & {.Strict, .Arrow} == {} {
		if is_nullish(this) {
			vm.stack[at + 1] = object_value(f.code.source.scope.global)
		} else {
			o := to_object(vm, this) or_return
			vm.stack[at + 1] = object_value(o)
		}
	}
	new_target := f.data[0] if .Arrow in f.code.traits else UNDEFINED
	return true, frame_push(vm, f, count, new_target, false)
}

// The same for `new`
// https://262.ecma-international.org/11.0/#sec-ecmascript-function-objects-construct-argumentslist-newtarget
@(private="file")
begin_construct :: proc "contextless" (vm: ^VM, count: int, new_target: Value) -> (pushed: bool, ok: bool) {
	at := vm.top - count - 2
	v := vm.stack[at]
	if !is_constructor(v) {
		buffer: [64]u8
		if v == UNDEFINED && vm.missing_at == at && is_string(vm.missing) {
			return false, throw_type(vm, "%s is not a constructor", key_text(vm.missing, buffer[:]))
		}
		return false, throw_type(vm, "%s is not a constructor", value_text(v, buffer[:]))
	}
	f := (^Function)(as_object(v))
	if f.code == nil {
		return false, native_call(vm, f, at, new_target)
	}
	if .Derived in f.code.traits {
		vm.stack[at + 1] = HOLE
	} else {
		proto := proto_for(vm, new_target, .Object) or_return
		o := object_new(vm, Object, .Object, proto)
		if o == nil {
			return
		}
		vm.stack[at + 1] = object_value(o)
	}
	return true, frame_push(vm, f, count, new_target, true)
}

is_constructor :: proc "contextless" (v: Value) -> bool {
	return is_callable(v) && (^Function)(as_object(v)).is_maker
}

// What a constructor gives to what it makes
// https://262.ecma-international.org/11.0/#sec-getprototypefromconstructor
@(private)
proto_for :: proc "contextless" (vm: ^VM, new_target: Value, usual: Proto) -> (proto: ^Object, ok: bool) {
	if !is_object(new_target) {
		return vm.protos[usual], true
	}
	v := get_name(vm, new_target, .Prototype) or_return
	if is_object(v) {
		return as_object(v), true
	}
	// https://262.ecma-international.org/11.0/#sec-getfunctionrealm: there is one realm, but none behind what is revoked by now.
	_ = proxy_end(vm, as_object(new_target), "construct") or_return
	return vm.protos[usual], true
}

@(private="file")
native_call :: proc "contextless" (vm: ^VM, f: ^Function, at: int, new_target: Value) -> bool {
	burn(vm, 1) or_return
	callee, target := vm.callee, vm.new_target // which the stack keeps, as they run
	vm.callee, vm.new_target = f, new_target
	args := vm.stack[at + 2:vm.top]
	result, ok := f.native(vm, vm.stack[at + 1], args)
	vm.callee, vm.new_target = callee, target
	if !ok || vm.error != .None {
		return false
	}
	vm.stack[at] = result
	vm.top = at + 1
	if vm.host_due && vm.on_host_due != nil {
		vm.host_due = false
		return vm.on_host_due(vm, vm.host_user_ptr)
	}
	return true
}

@(private="file")
frame_push :: proc "contextless" (vm: ^VM, f: ^Function, count: int, new_target: Value, constructs: bool) -> bool {
	code := f.code
	if .Lazy in code.traits {
		code_compile(vm, code) or_return
	}
	base := vm.top - count
	if vm.frame_count >= vm.frames_most || base + int(code.slots + code.stack) > vm.stack_size {
		return throw_too_deep(vm)
	}
	burn(vm, 1 + int(code.inst_count) >> 5) or_return
	params := int(code.params)
	rest: ^Array
	all: ^Arguments
	if .Has_Rest in code.traits {
		rest = array_of(vm, ..vm.stack[base + min(params, count):base + count])
		(rest != nil) or_return
	}
	if .Has_Arguments in code.traits {
		all = arguments_new(vm, f, base, count)
		(all != nil) or_return
	}
	for i in base + min(count, params) ..< base + int(code.slots) {
		vm.stack[i] = UNDEFINED
	}
	if rest != nil {
		vm.stack[base + int(code.rest_slot)] = object_value(rest)
	}
	if all != nil {
		vm.stack[base + int(code.arguments_slot)] = object_value(all)
	}
	vm.top = base + int(code.slots)
	vm.frames[vm.frame_count] = {f, 0, base, new_target, constructs}
	vm.frame_count += 1
	return true
}

// The frame on top takes the place of the one below, which only has to return what the other gives. So calls like that can
// follow each other without end. A constructor stays, as it looks at the result.
// https://262.ecma-international.org/11.0/#sec-preparefortailcall
@(private="file")
frame_replace :: proc "contextless" (vm: ^VM) {
	frame, above := &vm.frames[vm.frame_count - 2], vm.frames[vm.frame_count - 1]
	if frame.constructs {
		return
	}
	from, to := above.base - 2, frame.base - 2
	// It may have cells already, for its `arguments` or as a generator that goes on. They are the first of the list, and move.
	least := uintptr(&vm.stack[from])
	moved := vm.open_cells
	last: ^Cell
	for cell := moved; cell != nil && uintptr(cell.at) >= least; cell = cell.next {
		cell.at = &vm.stack[to + int(uintptr(cell.at) - least) / size_of(Value)]
		last = cell
	}
	if last != nil {
		vm.open_cells = last.next
	}
	cells_close(vm, to + 1)
	if last != nil {
		last.next, vm.open_cells = vm.open_cells, moved
	}
	copy(vm.stack[to:vm.top], vm.stack[from:vm.top])
	vm.top -= from - to
	above.base = frame.base
	frame^ = above
	vm.frame_count -= 1
}

// Leaves a function that has returned what it must not, so that nothing in it catches the error.
@(private="file")
frame_drop :: proc "contextless" (vm: ^VM) {
	error_note(vm) // as long as it is there to say where that was
	frame := &vm.frames[vm.frame_count - 1]
	cells_close(vm, frame.base - 1)
	vm.top = frame.base - 2
	vm.frame_count -= 1
}

// -- Cells --

@(private)
cell_for :: proc "contextless" (vm: ^VM, at: ^Value, last: ^Cell = nil) -> ^Cell {
	before: ^Cell
	open := vm.open_cells
	if last != nil && uintptr(last.at) > uintptr(at) { // So many of them in a row are found without beginning again.
		before, open = last, last.next
	}
	steps := 0
	for open != nil && uintptr(open.at) > uintptr(at) {
		before, open = open, open.next
		steps += 1
	}
	vm.fuel -= i64(steps >> 3)
	if open != nil && open.at == at {
		return open
	}
	cell := (^Cell)(block_new(vm, .Cell, size_of(Cell)))
	if cell == nil {
		return nil
	}
	cell.at, cell.next = at, open
	if before == nil {
		vm.open_cells = cell
	} else {
		before.next = cell
	}
	return cell
}

// Variables from there on are about to go, so their cells take the values.
@(private)
cells_close :: proc "contextless" (vm: ^VM, from: int) {
	least := uintptr(&vm.stack[from])
	for vm.open_cells != nil && uintptr(vm.open_cells.at) >= least {
		cell := vm.open_cells
		vm.open_cells = cell.next
		cell.next = nil
		cell.closed = cell.at^
		cell.at = &cell.closed
	}
}

@(private)
closure_new :: proc "contextless" (vm: ^VM, code: ^Code, frame: ^Frame) -> ^Function {
	f := object_new(vm, Function, .Function, vm.protos[.Function])
	if f == nil {
		return nil
	}
	f.name, f.arity = code.name, code.arity
	f.is_class = .Class in code.traits
	f.is_maker = code.traits & {.Arrow, .Method, .Generator, .Async} == {}
	if code.traits & {.Generator, .Async} != {} {
		f.proto = vm.protos[.Async_Function if .Generator not_in code.traits else .Async_Generator_Function if .Async in code.traits else .Generator_Function]
	}
	if frame != nil && .Arrow in code.traits {
		f.home = frame.function.home
		f.data[0] = frame.new_target
	}
	if code.capture_count > 0 {
		cells := raw_new(vm, ^Cell, int(code.capture_count))
		if cells == nil {
			return nil
		}
		last: ^Cell
		vm.fuel -= i64(code.capture_count >> 2)
		for i in 0 ..< code.capture_count {
			c := code.captures[i]
			if c.is_local {
				last = cell_for(vm, &vm.stack[frame.base + int(c.index)], last)
				cells[c.to] = last
				if last == nil {
					return nil
				}
			} else {
				cells[c.to] = frame.function.cells[c.index]
			}
		}
		f.cells = cells
	}
	f.code = code
	return f
}

// The superclass is on the stack, if there is one, and the class and its prototype take its place.
// https://262.ecma-international.org/11.0/#sec-runtime-semantics-classdefinitionevaluation
@(private="file")
class_new :: proc "contextless" (vm: ^VM, code: ^Code, frame: ^Frame, how: bit_set[Class_Flag; u32]) -> bool {
	has_super := .Has_Super in how
	parent, parent_proto := vm.protos[.Function], vm.protos[.Object]
	if has_super {
		super := vm.stack[vm.top - 1]
		if super == NULL {
			parent_proto = nil
		} else {
			if !is_constructor(super) {
				return throw_type(vm, "Class extends value is not a constructor or null")
			}
			v := get_name(vm, super, .Prototype) or_return
			if !is_object(v) && v != NULL {
				return throw_type(vm, "Class extends value does not have a valid prototype property")
			}
			parent, parent_proto = as_object(super), as_object(v) if is_object(v) else nil
		}
	}
	class := closure_new(vm, code, frame)
	(class != nil) or_return
	proto := object_new(vm, Object, .Object, parent_proto)
	(proto != nil) or_return
	class.proto, class.home = parent, proto // function_fields makes the property `prototype` of it.
	if .Is_Named_Below in how && class.name == UNDEFINED {
		function_name_set(vm, class, vm.stack[vm.top - int(has_super) - 1]) or_return
	}
	(entry_add(vm, proto, vm.names[.Constructor], object_value(class), HIDDEN) != nil) or_return
	at := vm.top - int(has_super)
	vm.stack[at], vm.stack[at + 1] = object_value(class), object_value(proto)
	return true
}

// Whether a `with` for an object has a name. The object has to be kept, as this can run a script.
// https://262.ecma-international.org/11.0/#sec-object-environment-records-hasbinding-n
@(private="file")
with_has :: proc "contextless" (vm: ^VM, o: ^Object, name: Value) -> (has, ok: bool) {
	if !has_key(vm, o, name) {
		return false, vm.error == .None
	}
	hidden := keep(vm, get(vm, object_value(o), vm.names[.Unscopables]) or_return)
	if !is_object(hidden) {
		return true, true
	}
	is_hidden := get(vm, hidden, name) or_return
	return !to_boolean(is_hidden), true
}

// -- Errors --

// Finds what catches the error in the frames from `first` on, and leaves those that do not. An async function catches all:
// it returns then.
// https://262.ecma-international.org/11.0/#sec-try-statement
@(private="file")
unwind :: proc "contextless" (vm: ^VM, first: int) -> bool {
	for vm.frame_count >= first {
		vm.fuel -= 2
		frame := &vm.frames[vm.frame_count - 1]
		code := frame.function.code
		at := frame.pc - 1
		error_note(vm)
		if vm.error == .Thrown {
			for i in 0 ..< code.handler_count {
				h := code.handlers[i]
				if at >= int(h.from) && at < int(h.to) {
					cells_close(vm, frame.base + int(h.slot))
					vm.top = frame.base + int(code.slots)
					vm.stack[vm.top] = vm.exception
					vm.top += 1
					vm.caught, vm.exception, vm.error = vm.exception, UNDEFINED, .None
					frame.pc = int(h.target)
					return true
				}
			}
		}
		cells_close(vm, frame.base - 1)
		vm.frame_count -= 1
		if code.traits & {.Generator, .Async} != {} {
			if result, ok := async_catch(vm, frame); ok {
				vm.top = frame.base - 1
				vm.stack[vm.top - 1] = result
				return true
			}
			coroutine_end(vm, frame, vm.frame_count < first)
		}
		vm.top = frame.base - 2
	}
	return false
}

// -- Operators that are not for two numbers --

// The upper two values, of any types. This and the sections up to 12.12:
// https://262.ecma-international.org/11.0/#sec-exp-operator
@(private="file")
binary_slow :: proc "contextless" (vm: ^VM, op: Op, first, second: Value) -> (result: Value, ok: bool) {
	a, b := first, second
	#partial switch op {
	case .Add: // https://262.ecma-international.org/11.0/#sec-addition-operator-plus
		if is_object(a) || is_object(b) {
			a = to_primitive(vm, a, .Default) or_return
			b = to_primitive(vm, b, .Default) or_return
		}
		if is_string(a) || is_string(b) {
			x := to_string(vm, a) or_return
			y := to_string(vm, b) or_return
			s := string_join(vm, x, y)
			return string_value(s), s != nil
		}
	// https://262.ecma-international.org/11.0/#sec-abstract-relational-comparison
	case .Less, .Greater, .Less_Equal, .Greater_Equal:
		a = to_primitive(vm, a, .Number) or_return
		b = to_primitive(vm, b, .Number) or_return
		if is_big(a) || is_big(b) {
			order, is_order := big_order(vm, a, b) or_return
			is := order < 0 if op == .Less else order > 0 if op == .Greater else order <= 0 if op == .Less_Equal else order >= 0
			return bool_value(is && is_order), true
		}
		if is_string(a) && is_string(b) {
			order := string_compare(vm, as_string(a), as_string(b))
			burn(vm, 0) or_return
			#partial switch op {
			case .Less:       return bool_value(order < 0), true
			case .Greater:    return bool_value(order > 0), true
			case .Less_Equal: return bool_value(order <= 0), true
			}
			return bool_value(order >= 0), true
		}
	case .Equal, .Not_Equal:
		equal := loose_equal(vm, a, b) or_return
		burn(vm, 0) or_return
		return bool_value(equal == (op == .Equal)), true
	case .Strict_Equal:     return bool_value(strict_equal(vm, a, b)), true
	case .Strict_Not_Equal: return bool_value(!strict_equal(vm, a, b)), true
	case .In: // https://262.ecma-international.org/11.0/#sec-relational-operators-runtime-semantics-evaluation
		if !is_object(b) {
			return UNDEFINED, throw_type(vm, "Cannot use 'in' operator to search in a primitive value")
		}
		key := to_key(vm, a) or_return
		has := has_key(vm, as_object(b), key)
		return bool_value(has), vm.error == .None
	case .Instance_Of:
		is := instance_of(vm, a, b) or_return
		return bool_value(is), true
	}
	a = to_numeric(vm, a) or_return
	b = to_numeric(vm, b) or_return
	if is_big(a) || is_big(b) {
		return big_operate(vm, op, a, b)
	}
	x, y := as_number(a), as_number(b)
	#partial switch op {
	case .Add:       return number_value(x + y), true
	case .Subtract:  return number_value(x - y), true
	case .Multiply:  return number_value(x * y), true
	case .Divide:    return number_value(x / y), true
	case .Remainder: return number_value(remainder(x, y)), burn(vm, 30 if abs(x) > 1e15 * abs(y) else 1)
	case .Power:     return number_value(power(x, y)), burn(vm, 5)
	case .Less:          return bool_value(x < y), true
	case .Greater:       return bool_value(x > y), true
	case .Less_Equal:    return bool_value(x <= y), true
	case .Greater_Equal: return bool_value(x >= y), true
	}
	return bits_operate(op, wrap_i32(x), wrap_i32(y)), true
}

@(private="file")
bits_operate :: #force_inline proc "contextless" (op: Op, x, y: i32) -> Value {
	shift := u32(y) & 31
	#partial switch op {
	case .Shift_Left:  return int_value(i32(u32(x) << shift))
	case .Shift_Right: return int_value(x >> shift)
	case .Shift_Right_Zero: return count_value(int(u32(x) >> shift))
	case .Bit_And:     return int_value(x & y)
	case .Bit_Or:      return int_value(x | y)
	}
	return int_value(x ~ y)
}

// With the sign of x
// https://262.ecma-international.org/11.0/#sec-numeric-types-number-remainder
@(private)
remainder :: proc "contextless" (x, y: f64) -> f64 {
	if x != x || y != y || abs(x) == math.INF || y == 0 {
		return math.NAN
	}
	if abs(y) == math.INF || x == 0 {
		return x
	}
	return math.copy_sign(abs(math.mod(x, y)), x)
}

// Unlike in C, 1 to the power of NaN or infinity is no number.
// https://262.ecma-international.org/11.0/#sec-numeric-types-number-exponentiate
@(private)
power :: proc "contextless" (x, y: f64) -> f64 {
	if y != y || abs(x) == 1 && abs(y) == math.INF {
		return math.NAN
	}
	if y == 0.5 && x > 0 {
		return math.sqrt(x) // is exact
	}
	return math.pow(x, y)
}

// For a message
@(private)
value_text :: proc "contextless" (v: Value, buffer: []u8) -> string {
	switch {
	case is_callable(v):
		name := (^Function)(as_object(v)).name
		return key_text(name, buffer) if is_string(name) && as_string(name).length > 0 else "function"
	case is_object(v): return "object"
	case is_string(v): return "string"
	case is_symbol(v): return "symbol"
	case is_big(v):    return "bigint"
	case is_int(v):    return integer_text(buffer, i64(as_int(v)))
	case is_number(v): return "number"
	}
	switch v {
	case NULL:  return "null"
	case TRUE:  return "true"
	case FALSE: return "false"
	}
	return "undefined"
}

// -- Properties of the global object, and variables outside of functions --
// https://262.ecma-international.org/11.0/#sec-global-environment-records

LEXICAL_HINT :: 1 << 31

@(private="file")
global_get :: proc "contextless" (vm: ^VM, scope: ^Scope, name: Value, hint: ^u32, maybe: bool) -> (value: Value, ok: bool) {
	buffer: [64]u8
	if entry := table_find(&scope.lexicals, name); entry != nil {
		if entry.value == HOLE {
			return UNDEFINED, throw_error(vm, .Reference_Error, "Cannot access '%s' before initialization", key_text(name, buffer[:]))
		}
		hint^ = LEXICAL_HINT | u32((uintptr(entry) - uintptr(scope.lexicals.entries)) / size_of(Entry))
		return entry.value, true
	}
	if entry := table_find(&scope.global.table, name); entry != nil && .Accessor not_in entry.flags {
		hint^ = u32((uintptr(entry) - uintptr(scope.global.table.entries)) / size_of(Entry))
		return entry.value, true
	}
	if !maybe && !has_key(vm, scope.global, name) {
		return UNDEFINED, throw_error(vm, .Reference_Error, "%s is not defined", key_text(name, buffer[:]))
	}
	return get_from(vm, scope.global, name, object_value(scope.global))
}

@(private="file")
global_set :: proc "contextless" (vm: ^VM, scope: ^Scope, name, value: Value, strict: bool) -> bool {
	buffer: [64]u8
	if entry := table_find(&scope.lexicals, name); entry != nil {
		if entry.value == HOLE {
			return throw_error(vm, .Reference_Error, "Cannot access '%s' before initialization", key_text(name, buffer[:]))
		}
		if .Writable not_in entry.flags {
			return throw_type(vm, "Assignment to constant variable '%s'", key_text(name, buffer[:]))
		}
		entry.value = value
		return true
	}
	if entry := table_find(&scope.global.table, name); entry != nil && entry.flags & {.Writable, .Accessor} == {.Writable} {
		entry.value = value
		return true
	}
	if strict && !has_key(vm, scope.global, name) {
		return throw_error(vm, .Reference_Error, "%s is not defined", key_text(name, buffer[:]))
	}
	return set(vm, object_value(scope.global), name, value, strict)
}

// https://262.ecma-international.org/11.0/#sec-globaldeclarationinstantiation
@(private="file")
global_define :: proc "contextless" (vm: ^VM, scope: ^Scope, op: Op, name, value: Value, code: ^Code) -> bool {
	buffer: [64]u8
	lexical := table_find(&scope.lexicals, name)
	own := table_find(&scope.global.table, name)
	if op == .Define_Lexical || op == .Define_Constant {
		if lexical != nil || own != nil && .Configurable not_in own.flags {
			return throw_error(vm, .Syntax_Error, "Identifier '%s' has already been declared", key_text(name, buffer[:]))
		}
		entry := table_add(vm, &scope.lexicals, name, HOLE)
		(entry != nil) or_return
		entry.flags = {.Writable} if op == .Define_Lexical else {}
		scope.lexical_version += 1
		return true
	}
	if lexical != nil {
		return throw_error(vm, .Syntax_Error, "Identifier '%s' has already been declared", key_text(name, buffer[:]))
	}
	if own == nil { // What an `eval` declares can be deleted.
		return entry_add(vm, scope.global, name, value, PLAIN if .Eval_Vars in code.traits else {.Writable, .Enumerable}) != nil
	}
	if op == .Define_Function {
		// https://262.ecma-international.org/11.0/#sec-createglobalfunctionbinding
		if .Configurable in own.flags {
			return define(vm, scope.global, name, value, PLAIN if .Eval_Vars in code.traits else {.Writable, .Enumerable})
		}
		return set(vm, object_value(scope.global), name, value)
	}
	return true
}

// Whether a script can have a global variable of this name. If not, nothing of its variables is declared.
// https://262.ecma-international.org/11.0/#sec-candeclareglobalfunction
@(private="file")
global_can_define :: proc "contextless" (vm: ^VM, scope: ^Scope, name: Value, kind: Global_Kind) -> bool {
	buffer: [64]u8
	own := table_find(&scope.global.table, name)
	if table_find(&scope.lexicals, name) != nil || kind == .Lexical && own != nil && .Configurable not_in own.flags {
		return throw_error(vm, .Syntax_Error, "Identifier '%s' has already been declared", key_text(name, buffer[:]))
	}
	if kind == .Lexical {
		return true
	}
	can := own != nil || .Closed not_in scope.global.flags
	if own != nil && kind == .Function && .Configurable not_in own.flags {
		can = own.flags & {.Accessor, .Writable, .Enumerable} == {.Writable, .Enumerable}
	}
	return can || throw_type(vm, "Cannot define global variable '%s'", key_text(name, buffer[:]))
}

// A variable of a function that an `eval` in it declares. The object for them is made with the first one, and has no prototype,
// so no other names are found in it.
@(private="file")
inside_define :: proc "contextless" (vm: ^VM, cell: ^Cell, name, value: Value, is_function: bool) -> bool {
	if !is_object(cell.at^) {
		o := object_new(vm, Object, .Object, nil)
		(o != nil) or_return
		o.flags += {.Variables}
		cell.at^ = object_value(o)
	}
	o := as_object(cell.at^)
	if !is_function && table_find(&o.table, name) != nil {
		return true
	}
	return define(vm, o, name, value)
}

// -- Parts of objects and arrays --

// Before anything can have asked for the name
@(private="file")
function_name_set :: proc "contextless" (vm: ^VM, f: ^Function, key: Value) -> bool {
	f.name = number_string(vm, key) or_return if is_int(key) else key
	return true
}

@(private="file")
method_define :: proc "contextless" (vm: ^VM, object, key_from, function: Value, flags: bit_set[Method_Flag; u8]) -> bool {
	key := to_key(vm, key_from) or_return
	f := (^Function)(as_object(function))
	f.home = as_object(object)
	if f.name == UNDEFINED {
		function_name_set(vm, f, key) or_return
	}
	f.prefix = .Get if .Getter in flags else .Set if .Setter in flags else .None
	enumerable := Property_Flags{.Enumerable} if .Enumerable in flags else {}
	if flags & {.Getter, .Setter} != {} {
		getter := function if .Getter in flags else UNDEFINED
		setter := function if .Setter in flags else UNDEFINED
		return define_accessor(vm, as_object(object), key, getter, setter, HIDDEN + enumerable)
	}
	return define(vm, as_object(object), key, function, HIDDEN + enumerable)
}

@(private)
array_spread :: proc "contextless" (vm: ^VM, into: ^Array, from: Value) -> bool {
	iterator, next := iterator_open(vm, from) or_return
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		value, done := iterator_next(vm, iterator, next) or_return
		if done {
			return true
		}
		array_push(vm, into, value) or_return
	}
}

// Makes what Values say and adds it to an array or object. They stay, as constants of the function that runs, and so does
// what each is added to, as it is in the one around it before it gets its own.
@(private="file")
items_add :: proc "contextless" (vm: ^VM, to: ^Object, values: []Value, from: int, count: u32) -> (at: int, ok: bool) {
	stack_check(vm) or_return
	at = from
	is_array := to.kind == .Array
	if is_array {
		array := (^Array)(to)
		array_room(vm, array, int(array.length) + int(count)) or_return
	}
	mark := vm.temps_count
	for _ in 0 ..< count {
		key: Value
		if !is_array {
			key = values[at]
			at += 1
		}
		value := values[at]
		at += 1
		inner: ^Object
		if value == ARRAY_BEGINS {
			inner = array_new(vm)
		} else if value == OBJECT_BEGINS {
			inner = object_new(vm, Object, .Object, vm.protos[.Object])
		}
		if value == ARRAY_BEGINS || value == OBJECT_BEGINS {
			if inner == nil {
				return
			}
			value = object_value(inner)
		}
		if is_array {
			array_push(vm, (^Array)(to), value) or_return
		} else {
			define(vm, to, key, value) or_return
		}
		vm.temps_count = mark
		if inner != nil {
			at = items_add(vm, inner, values, at + 1, u32(as_int(values[at]))) or_return
			vm.temps_count = mark
		}
	}
	return at, true
}

@(private="file")
template_join :: proc "contextless" (vm: ^VM, values: []Value) -> (result: Value, ok: bool) {
	b := builder(vm)
	for v in values {
		s := to_string(vm, v) or_return
		put_string(&b, s)
	}
	return builder_done(&b)
}

@(private="file")
for_in_open :: proc "contextless" (vm: ^VM, from: Value) -> (list: Value, ok: bool) {
	// https://262.ecma-international.org/11.0/#sec-enumerate-object-properties
	keys := array_of(vm, UNDEFINED) // first the object, then its keys
	(keys != nil) or_return
	if is_nullish(from) {
		return object_value(keys), true
	}
	first := to_object(vm, from) or_return
	keys.items[0] = object_value(first)
	chain := array_new(vm) // what was gone through, as the next time a Proxy may say something else
	(chain != nil) or_return
	seen: ^Object // the keys of all proxies among them, which are not asked for each key again
	mark := vm.temps_count
	for o := first; o != nil; {
		vm.temps_count = mark
		keep_block(vm, o) // A Proxy can take itself out of the chain when it is asked.
		is_proxy := .Proxy in o.flags
		if is_proxy && seen == nil {
			seen = object_new(vm, Object, .Object, nil)
			(seen != nil) or_return
			mark = vm.temps_count
		}
		// Those of a Proxy that are not enumerable hide others as well, and are left out by for_in_next.
		more := own_keys(vm, o, .All_Strings if is_proxy else .Strings, true) or_return
		burn(vm, 1 + int(more.count) * int(chain.count + 1)) or_return
		next: for key in more.items[:more.count] {
			// A property further down hides this one, also if it is not enumerable itself.
			if seen != nil {
				if table_find(&seen.table, key) != nil {
					continue
				}
				if is_proxy {
					(table_add(vm, &seen.table, key, UNDEFINED) != nil) or_return
				}
			}
			for v in chain.items[:chain.count] {
				if below := as_object(v); .Proxy not_in below.flags {
					if _, has := find_own(vm, below, key); has {
						continue next
					}
					(vm.error == .None) or_return
				}
			}
			array_push(vm, keys, key) or_return
		}
		array_push(vm, chain, object_value(o)) or_return
		o = proto_own(vm, o) or_return
	}
	return object_value(keys), true
}

@(private="file")
for_in_next :: proc "contextless" (vm: ^VM, list: Value, at: ^Value) -> (key: Value, done: bool, ok: bool) {
	keys := (^Array)(as_object(list))
	for {
		index := as_int(at^) + 1
		at^ = int_value(index)
		if index >= i32(keys.count) {
			return UNDEFINED, true, true
		}
		key = keys.items[index]
		// It may be gone by now, or not enumerable any more.
		mark := vm.temps_count
		for o := as_object(keys.items[0]); o != nil; o = proto_own(vm, o) or_return {
			vm.temps_count = mark
			keep_block(vm, o) // as in for_in_open
			burn(vm, 1) or_return
			found, has := find_own(vm, o, key)
			if has {
				(.Enumerable in found.flags) or_break
				return number_string(vm, key) or_return if is_int(key) else key, false, true
			}
			(vm.error == .None) or_return
		}
	}
}

@(private="file")
object_rest :: proc "contextless" (vm: ^VM, source, keys: Value) -> (rest: Value, ok: bool) {
	except := (^Array)(as_object(keys))
	for i in 0 ..< except.count {
		except.items[i] = to_key(vm, except.items[i]) or_return
	}
	o := object_new(vm, Object, .Object, vm.protos[.Object])
	(o != nil) or_return
	copy_properties(vm, o, source, except, false) or_return
	return object_value(o), true
}

@(private="file")
super_class :: proc "contextless" (vm: ^VM, frame: ^Frame) -> (class: Value, ok: bool) {
	f := frame.function
	if .Arrow in f.code.traits { // it is in a constructor, whose prototype it has as its home
		v := get(vm, object_value(f.home), vm.names[.Constructor]) or_return
		if !is_callable(v) {
			return UNDEFINED, throw_type(vm, "Super constructor is not a constructor")
		}
		f = (^Function)(as_object(v))
	}
	return object_value(f.proto) if f.proto != nil else NULL, true // The arguments come before it has to be a constructor.
}

@(private)
hole_throw :: proc "contextless" (vm: ^VM, name: Value) -> bool {
	if name == vm.names[.This] {
		return throw_error(vm, .Reference_Error, "Must call super constructor in derived class before accessing 'this' or returning from derived constructor")
	}
	buffer: [64]u8
	return throw_error(vm, .Reference_Error, "Cannot access '%s' before initialization", key_text(name, buffer[:]))
}

// -- The loop --

/*
Runs the frame on top until it returns, with its result on the stack then. `sp` is behind the uppermost operand. Before
anything that may collect, throw or call, `vm.top` is set to it, so that all operands are seen.
*/
@(private)
run :: proc "contextless" (vm: ^VM) -> bool {
	first := vm.frame_count
	temps := vm.temps_count
	frames: for {
		frame := &vm.frames[vm.frame_count - 1]
		code := frame.function.code
		insts := code.insts
		constants := code.constants
		scope := code.source.scope
		slots := ([^]Value)(&vm.stack[frame.base])
		sp := ([^]Value)(&vm.stack[vm.top])
		pc := frame.pc
		stack := vm.stack

		failed: {
			for {
				inst := insts[pc]
				operand := int(i32(inst) >> 8)
				pc += 1
				op := Op(inst & 0xFF)
				switch op {
				case .Constant:
					sp[0] = constants[operand]
					sp = sp[1:]
				case .Int:
					sp[0] = int_value(i32(operand))
					sp = sp[1:]
				case .Undefined:
					sp[0] = UNDEFINED
					sp = sp[1:]
				case .Null:
					sp[0] = NULL
					sp = sp[1:]
				case .True:
					sp[0] = TRUE
					sp = sp[1:]
				case .False:
					sp[0] = FALSE
					sp = sp[1:]
				case .Pop:
					sp = below(sp, 1)
				case .Dup:
					sp[0] = below(sp, 1)[0]
					sp = sp[1:]
				case .Dup_2:
					from := below(sp, 2)
					sp[0], sp[1] = from[0], from[1]
					sp = sp[2:]
				case .Roll:
					from := below(sp, operand + 1)
					v := from[0]
					for i in 0 ..< operand {
						from[i] = from[i + 1]
					}
					from[operand] = v
				case .Pick:
					sp[0] = below(sp, operand + 1)[0]
					sp = sp[1:]
				case .Insert:
					to := below(sp, operand + 1)
					v := below(sp, 1)[0]
					for i := operand + 1; i > 0; i -= 1 {
						to[i] = to[i - 1]
					}
					to[0] = v
					sp = sp[1:]
				case .Nip:
					v := below(sp, 1)[0]
					sp = below(sp, operand)
					below(sp, 1)[0] = v

				case .Get_Local:
					sp[0] = slots[operand]
					sp = sp[1:]
				case .Get_Local_Checked:
					sp[0] = slots[operand]
					pc += 1
					if sp[0] == HOLE {
						vm.top = top_of(stack, sp)
						hole_throw(vm, constants[insts[pc - 1]])
						break failed
					}
					sp = sp[1:]
				case .Set_Local:
					slots[operand] = below(sp, 1)[0]
				case .Set_Local_Checked:
					pc += 1
					if slots[operand] == HOLE {
						vm.top = top_of(stack, sp)
						hole_throw(vm, constants[insts[pc - 1]])
						break failed
					}
					slots[operand] = below(sp, 1)[0]
				case .Put_Local:
					sp = below(sp, 1)
					slots[operand] = sp[0]
				case .Holes:
					for i in 0 ..< int(insts[pc]) {
						slots[operand + i] = HOLE
					}
					pc += 1
				case .Get_Cell:
					sp[0] = frame.function.cells[operand].at^
					sp = sp[1:]
				case .Get_Cell_Checked:
					sp[0] = frame.function.cells[operand].at^
					pc += 1
					if sp[0] == HOLE {
						vm.top = top_of(stack, sp)
						hole_throw(vm, constants[insts[pc - 1]])
						break failed
					}
					sp = sp[1:]
				case .Set_Cell:
					frame.function.cells[operand].at^ = below(sp, 1)[0]
				case .Set_Cell_Checked:
					pc += 1
					if frame.function.cells[operand].at^ == HOLE {
						vm.top = top_of(stack, sp)
						hole_throw(vm, constants[insts[pc - 1]])
						break failed
					}
					frame.function.cells[operand].at^ = below(sp, 1)[0]
				case .Close:
					if vm.open_cells != nil {
						cells_close(vm, frame.base + operand)
					}

				case .Get_Global, .Get_Global_Maybe:
					name := constants[operand]
					hint, version := insts[pc], insts[pc + 1]
					pc += 2
					if hint & LEXICAL_HINT != 0 {
						sp[0] = scope.lexicals.entries[hint & (LEXICAL_HINT - 1)].value // only there once it has a value
						sp = sp[1:]
						continue
					}
					if t := &scope.global.table; version == scope.lexical_version && hint < t.count {
						if entry := &t.entries[hint]; entry.key == name && .Accessor not_in entry.flags {
							sp[0] = entry.value
							sp = sp[1:]
							continue
						}
					}
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					insts[pc - 1] = scope.lexical_version
					v, ok := global_get(vm, scope, name, &insts[pc - 2], op == .Get_Global_Maybe)
					if !ok {
						break failed
					}
					sp[0] = v
					sp = sp[1:]
				case .Set_Global:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					if !global_set(vm, scope, constants[operand], below(sp, 1)[0], .Strict in code.traits) {
						break failed
					}
				case .Define_Lexical, .Define_Constant, .Define_Var:
					vm.top, vm.temps_count = top_of(stack, sp), temps
					if !global_define(vm, scope, op, constants[operand], UNDEFINED, code) {
						break failed
					}
				case .Define_Function:
					vm.top, vm.temps_count = top_of(stack, sp), temps
					if !global_define(vm, scope, op, constants[operand], below(sp, 1)[0], code) {
						break failed
					}
					sp = below(sp, 1)
				case .Can_Define:
					kind := Global_Kind(insts[pc])
					pc += 1
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					if !global_can_define(vm, scope, constants[operand], kind) {
						break failed
					}
				case .Define_Inside:
					cell, is_function := frame.function.cells[insts[pc]], insts[pc + 1] != 0
					pc += 2
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					if !inside_define(vm, cell, constants[operand], below(sp, 1)[0] if is_function else UNDEFINED, is_function) {
						break failed
					}
					sp = below(sp, 1 if is_function else 0)
				case .Delete_Global:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					deleted := table_find(&scope.lexicals, constants[operand]) == nil
					if deleted {
						ok: bool
						deleted, ok = delete_key(vm, scope.global, constants[operand], false)
						if !ok {
							break failed
						}
					}
					sp[0] = bool_value(deleted)
					sp = sp[1:]
				case .Eval:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					inside := (^Function)(as_object(below(sp, 1)[0]))
					sp = below(sp, 1)
					text := UNDEFINED
					f := below(sp, abs(operand) + 2)
					if operand > 0 {
						text = below(sp, operand)[0]
					} else if operand < 0 {
						if list := (^Array)(as_object(below(sp, 1)[0])); list.count > 0 {
							text = list.items[0]
						}
					}
					called, ok := direct_eval(vm, f[0], text, inside)
					if !ok {
						break failed
					}
					f[0] = called
				case .Put_Lexical:
					sp = below(sp, 1)
					if entry := table_find(&scope.lexicals, constants[operand]); entry != nil {
						entry.value = sp[0]
					}
				case .Throw_Constant:
					vm.top = top_of(stack, sp)
					buffer: [64]u8
					throw_type(vm, "Assignment to constant variable '%s'", key_text(constants[operand], buffer[:]))
					break failed

				case .Get_Property, .Get_Method:
					at := below(sp, 1)
					from, key, value := at[0], constants[operand], UNDEFINED
					found, is_above := false, false
					if is_object(from) {
						t := &as_object(from).table
						hint := insts[pc]
						if hint >= t.count || t.entries[hint].key != key {
							if entry := table_find(t, key); entry != nil {
								hint = u32((uintptr(entry) - uintptr(t.entries)) / size_of(Entry))
								insts[pc] = hint
							} else {
								is_above = true
							}
						}
						if !is_above && .Accessor not_in t.entries[hint].flags {
							value, found = t.entries[hint].value, true
						}
					}
					pc += 1
					if !found {
						vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
						v: Value
						ok: bool
						if is_above {
							v, ok = get_above(vm, as_object(from), key, &insts[pc - 1])
						} else {
							v, ok = get(vm, from, key)
						}
						if !ok || vm.error != .None {
							break failed
						}
						value = v
					}
					at[0] = value
					if value == UNDEFINED {
						vm.missing, vm.missing_at = key, top_of(stack, sp) - 1
					}
					if op == .Get_Method {
						sp[0] = from
						sp = sp[1:]
					}
				case .Set_Property:
					at := below(sp, 2)
					value := at[1]
					found := false
					if is_object(at[0]) {
						t := &as_object(at[0]).table
						if hint := insts[pc]; hint < t.count && t.entries[hint].key == constants[operand] && t.entries[hint].flags & {.Writable, .Accessor} == {.Writable} {
							t.entries[hint].value = value
							found = true
						}
					}
					pc += 1
					if !found {
						vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
						if !set(vm, at[0], constants[operand], value, .Strict in code.traits) {
							break failed
						}
						if is_object(at[0]) {
							t := &as_object(at[0]).table
							if entry := table_find(t, constants[operand]); entry != nil {
								insts[pc - 1] = u32((uintptr(entry) - uintptr(t.entries)) / size_of(Entry))
							}
						}
					}
					at[0] = value
					sp = at[1:]
				case .Get_Index, .Get_Index_Method:
					at := below(sp, 2)
					from, value := at[0], HOLE
					if is_int(at[1]) && is_object(from) {
						if a := (^Array)(as_object(from)); a.kind == .Array {
							if u32(as_int(at[1])) < a.count {
								value = a.items[as_int(at[1])]
							}
						} else if a.kind == .View && !is_big_item((^View)(a).item) {
							if item, has := view_load(vm, (^View)(as_object(from)), int(as_int(at[1]))); has {
								value = item
							}
						} else if a.kind == .Host {
							value = host_item(a, int(as_int(at[1])))
						}
					}
					if value == HOLE {
						vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
						if is_nullish(from) && is_object(at[1]) {
							throw_type(vm, "Cannot read properties of %s", "null" if from == NULL else "undefined")
							break failed
						}
						key, key_ok := to_key(vm, at[1])
						if !key_ok {
							break failed
						}
						v, ok := get(vm, from, key)
						if !ok || vm.error != .None {
							break failed
						}
						value = v
					}
					at[0] = value
					if op == .Get_Index_Method {
						at[1] = from
					} else {
						sp = at[1:]
					}
				case .Set_Index:
					at := below(sp, 3)
					value := at[2]
					found := false
					if is_int(at[1]) && is_object(at[0]) {
						if a := (^Array)(as_object(at[0])); a.kind == .Array {
							if index := u32(as_int(at[1])); index < a.count && a.items[index] != HOLE && .Frozen not_in a.flags {
								a.items[index] = value
								found = true
							}
						} else if a.kind == .View && is_number(value) && !is_big_item((^View)(a).item) && !(^View)(a).buffer.is_immutable {
							view_put((^View)(as_object(at[0])), int(as_int(at[1])), transmute(u64)as_number(value))
							found = as_int(at[1]) >= 0
						}
					}
					if !found {
						vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
						key, ok := to_key(vm, at[1])
						if !ok || !set(vm, at[0], key, value, .Strict in code.traits) {
							break failed
						}
					}
					at[0] = value
					sp = at[1:]
				case .Delete_Property, .Delete_Index:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					at := below(sp, 1 if op == .Delete_Property else 2)
					o, ok := to_object(vm, at[0])
					if !ok {
						break failed
					}
					key := constants[operand] if op == .Delete_Property else UNDEFINED
					if op == .Delete_Index {
						key, ok = to_key(vm, at[1])
						if !ok {
							break failed
						}
					}
					deleted: bool
					deleted, ok = delete_key(vm, o, key, .Strict in code.traits)
					if !ok {
						break failed
					}
					at[0] = bool_value(deleted)
					sp = at[1:]
				case .Super_Base:
					home := frame.function.home
					slots[operand] = object_value(home.proto) if home != nil && home.proto != nil else NULL
				case .Get_Super:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					at := below(sp, 2)
					if slots[operand] == NULL {
						throw_type(vm, "Cannot read properties of null")
						break failed
					}
					key, ok := to_key(vm, at[1])
					if !ok {
						break failed
					}
					at[0], ok = get_from(vm, as_object(slots[operand]), key, at[0])
					if !ok || vm.error != .None {
						break failed
					}
					sp = at[1:]
				case .Set_Super:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					at := below(sp, 3)
					if slots[operand] == NULL {
						throw_type(vm, "Cannot set properties of null")
						break failed
					}
					key, ok := to_key(vm, at[1])
					if !ok {
						break failed
					}
					if _, set_ok := set_from(vm, as_object(slots[operand]), at[0], key, at[2], .Strict in code.traits); !set_ok {
						break failed
					}
					at[0] = at[2]
					sp = at[1:]

				case .New_Object:
					vm.top, vm.temps_count = top_of(stack, sp), temps
					o := object_new(vm, Object, .Object, vm.protos[.Object])
					if o == nil {
						break failed
					}
					sp[0] = object_value(o)
					sp = sp[1:]
				case .New_Array:
					vm.top, vm.temps_count = top_of(stack, sp), temps
					at := below(sp, operand)
					a := array_of(vm, ..at[:operand])
					if a == nil {
						break failed
					}
					at[0] = object_value(a)
					sp = at[1:]
				case .Array_Push:
					vm.top, vm.temps_count = top_of(stack, sp), temps
					if !array_push(vm, (^Array)(as_object(below(sp, 2)[0])), below(sp, 1)[0]) {
						break failed
					}
					sp = below(sp, 1)
				case .Array_Hole:
					(^Array)(as_object(below(sp, 1)[0])).length += 1
				case .Add_Items:
					vm.top, vm.temps_count = top_of(stack, sp), temps
					values := (^Values)(header_value(constants[operand]))
					if !burn(vm, int(values.count) >> 1) {
						break failed
					}
					if _, ok := items_add(vm, as_object(below(sp, 1)[0]), values_of(values), 0, values.items); !ok {
						break failed
					}
				case .Array_Spread:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					if !array_spread(vm, (^Array)(as_object(below(sp, 2)[0])), below(sp, 1)[0]) {
						break failed
					}
					sp = below(sp, 1)
				case .Define_Field: // A class above can have given a Proxy as `this`, which runs a script.
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					if !define(vm, as_object(below(sp, 2)[0]), constants[operand], below(sp, 1)[0]) {
						break failed
					}
					sp = below(sp, 1)
				case .Define_Index:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					at := below(sp, 3)
					key, ok := to_key(vm, at[1])
					if !ok || !define(vm, as_object(at[0]), key, at[2]) {
						break failed
					}
					sp = at[1:]
				case .Define_Method:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					at := below(sp, 3)
					if !method_define(vm, at[0], at[1], at[2], transmute(bit_set[Method_Flag; u8])u8(operand)) {
						break failed
					}
					sp = at[1:]
				case .Set_Proto:
					sp = below(sp, 1)
					if o := as_object(below(sp, 1)[0]); is_object(sp[0]) || sp[0] == NULL {
						o.proto = as_object(sp[0]) if is_object(sp[0]) else nil // nothing can lead to it yet
					}
				case .To_Key:
					if operand == 1 && (!is_object(below(sp, 1)[0]) || is_nullish(below(sp, 2)[0])) {
						continue // With null or undefined in front, that is the mistake to report.
					}
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					key, ok := to_key(vm, below(sp, 1)[0])
					if !ok {
						break failed
					}
					below(sp, 1)[0] = key
				case .Set_Name:
					at := below(sp, 2)
					if f := (^Function)(as_object(at[1])); f.name == UNDEFINED {
						vm.top, vm.temps_count = top_of(stack, sp), temps
						if !function_name_set(vm, f, at[0]) {
							break failed
						}
					}
				case .Set_Home:
					(^Function)(as_object(below(sp, 1)[0])).home = as_object(below(sp, operand + 2)[0])
				case .New_Private:
					vm.top, vm.temps_count = top_of(stack, sp), temps
					name, ok := private_new(vm, constants[operand])
					if !ok {
						break failed
					}
					sp[0] = name
					sp = sp[1:]
				case .Get_Private, .Get_Private_Method:
					at := below(sp, 2)
					from, value := at[0], HOLE
					if is_object(from) {
						t := &as_object(from).table
						if hint := insts[pc]; hint < t.count && t.entries[hint].key == at[1] && .Accessor not_in t.entries[hint].flags {
							value = t.entries[hint].value
						}
					}
					pc += 1
					if value == HOLE {
						vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
						v, ok := private_get(vm, from, at[1], &insts[pc - 1])
						if !ok {
							break failed
						}
						value = v
					}
					at[0] = value
					if op == .Get_Private_Method {
						at[1] = from
					} else {
						sp = at[1:]
					}
				case .Set_Private:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					at := below(sp, 3)
					if !private_set(vm, at[0], at[1], at[2]) {
						break failed
					}
					at[0] = at[2]
					sp = at[1:]
				case .Define_Private:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					at := below(sp, 3)
					if !private_define(vm, as_object(at[0]), at[1], at[2], transmute(bit_set[Method_Flag; u8])u8(operand)) {
						break failed
					}
					sp = at[1:]
				case .Has_Private:
					at := below(sp, 2)
					if !is_object(at[1]) {
						vm.top = top_of(stack, sp)
						throw_type(vm, "Cannot use 'in' operator to search in a primitive value")
						break failed
					}
					at[0] = bool_value(table_find(&as_object(at[1]).table, at[0]) != nil)
					sp = at[1:]
				case .Copy_Properties:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					if !copy_properties(vm, as_object(below(sp, 2)[0]), below(sp, 1)[0], nil, false) {
						break failed
					}
					sp = below(sp, 1)
				case .Object_Rest:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					at := below(sp, 2)
					v, ok := object_rest(vm, at[0], at[1])
					if !ok {
						break failed
					}
					at[0] = v
					sp = at[1:]
				case .Closure:
					vm.top, vm.temps_count = top_of(stack, sp), temps
					f := closure_new(vm, (^Code)(as_pointer(constants[operand])), frame)
					if f == nil {
						break failed
					}
					sp[0] = object_value(f)
					sp = sp[1:]
				case .New_Class:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc + 1
					how := transmute(bit_set[Class_Flag; u32])insts[pc]
					has_super := .Has_Super in how
					pc += 1
					if !class_new(vm, (^Code)(as_pointer(constants[operand])), frame, how) {
						break failed
					}
					sp = sp[1 if has_super else 2:]

				case .Call:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					pushed, ok := begin_call(vm, operand)
					if !ok {
						break failed
					}
					if pushed {
						continue frames
					}
					sp = below(sp, operand + 1)
				case .Tail_Call:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					pushed, ok := begin_call(vm, operand)
					if !ok {
						break failed
					}
					if pushed {
						frame_replace(vm)
						continue frames
					}
					sp = below(sp, operand + 1)
				case .Call_Spread, .Tail_Call_Spread, .New_Spread, .Super_Call_Spread:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					list := (^Array)(as_object(below(sp, 1)[0]))
					count := int(list.count)
					vm.top -= 1
					if vm.top + count > vm.stack_size {
						throw_too_deep(vm)
						break failed
					}
					for i in 0 ..< count {
						stack[vm.top + i] = UNDEFINED if list.items[i] == HOLE else list.items[i]
					}
					vm.top += count
					at := vm.top - count - 2
					pushed, ok: bool
					#partial switch op {
					case .Call_Spread, .Tail_Call_Spread: pushed, ok = begin_call(vm, count)
					case .New_Spread: pushed, ok = begin_construct(vm, count, stack[at])
					case:             pushed, ok = begin_construct(vm, count, frame.new_target)
					}
					if !ok {
						break failed
					}
					if pushed {
						if op == .Tail_Call_Spread {
							frame_replace(vm)
						}
						continue frames
					}
					sp = ([^]Value)(&stack[at + 1])
				case .New, .Super_Call:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					at := below(sp, operand + 2)
					pushed, ok := begin_construct(vm, operand, at[0] if op == .New else frame.new_target)
					if !ok {
						break failed
					}
					if pushed {
						continue frames
					}
					sp = at[1:]
				case .Super_Class:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					class, ok := super_class(vm, frame)
					if !ok {
						break failed
					}
					sp[0], sp[1] = class, UNDEFINED
					sp = sp[2:]
				case .Set_This, .Set_This_Cell:
					at := &slots[operand] if op == .Set_This else frame.function.cells[operand].at
					if at^ != HOLE {
						vm.top = top_of(stack, sp)
						throw_error(vm, .Reference_Error, "Super constructor may only be called once")
						break failed
					}
					at^ = below(sp, 1)[0]
				case .New_Target:
					sp[0] = frame.new_target
					sp = sp[1:]
				case .Import_Meta:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					meta := import_meta(vm, frame.function.code.source)
					if meta == nil {
						break failed
					}
					sp[0] = object_value(meta)
					sp = sp[1:]
				case .Import:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					at := below(sp, 2)
					p := import_begin(vm, frame.function.code.source, at[0], at[1], Import_Phase(operand))
					if p == nil {
						break failed
					}
					at[0] = object_value(p)
					sp = at[1:]
				case .Callee:
					sp[0] = object_value(frame.function)
					sp = sp[1:]
				case .Return:
					result := below(sp, 1)[0]
					if frame.constructs && !is_object(result) {
						// https://262.ecma-international.org/11.0/#sec-ecmascript-function-objects-construct-argumentslist-newtarget
						if .Derived in code.traits && result != UNDEFINED { // step 13
							vm.top, frame.pc = top_of(stack, sp), pc
							throw_type(vm, "Derived constructors may only return object or undefined")
							frame_drop(vm)
							break failed
						}
						result = slots_this(slots)
						if result == HOLE {
							vm.top, frame.pc = top_of(stack, sp), pc
							hole_throw(vm, vm.names[.This])
							frame_drop(vm)
							break failed
						}
					}
					if vm.open_cells != nil {
						cells_close(vm, frame.base - 1)
					}
					vm.top = frame.base - 1
					stack[vm.top - 1] = result
					vm.frame_count -= 1
					if vm.frame_count < first {
						return true
					}
					continue frames

				case .Add:
					at := below(sp, 2)
					a, b := at[0], at[1]
					sp = at[1:]
					if is_int(a) && is_int(b) {
						at[0] = count_value(int(as_int(a)) + int(as_int(b)))
						continue
					}
					if is_number(a) && is_number(b) {
						at[0] = float_value(as_number(a) + as_number(b))
						continue
					}
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp) + 1, temps, pc
					if is_string(a) && is_string(b) {
						s := string_join(vm, as_string(a), as_string(b))
						if s == nil {
							break failed
						}
						at[0] = string_value(s)
						continue
					}
					v, ok := binary_slow(vm, op, a, b)
					if !ok {
						break failed
					}
					at[0] = v
				case .Subtract:
					at := below(sp, 2)
					a, b := at[0], at[1]
					sp = at[1:]
					if is_int(a) && is_int(b) {
						at[0] = count_value(int(as_int(a)) - int(as_int(b)))
						continue
					}
					if is_number(a) && is_number(b) {
						at[0] = float_value(as_number(a) - as_number(b))
						continue
					}
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp) + 1, temps, pc
					v, ok := binary_slow(vm, op, a, b)
					if !ok {
						break failed
					}
					at[0] = v
				case .Multiply:
					at := below(sp, 2)
					a, b := at[0], at[1]
					sp = at[1:]
					if is_int(a) && is_int(b) {
						// 0 times a number below 0 is -0, which is no Int, and beyond 2^53 only an f64 is right.
						if product := int(as_int(a)) * int(as_int(b)); product != 0 && product < 1 << 53 && product > -(1 << 53) {
							at[0] = count_value(product)
							continue
						}
					}
					if is_number(a) && is_number(b) {
						at[0] = number_value(as_number(a) * as_number(b))
						continue
					}
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp) + 1, temps, pc
					v, ok := binary_slow(vm, op, a, b)
					if !ok {
						break failed
					}
					at[0] = v
				case .Remainder:
					at := below(sp, 2)
					a, b := at[0], at[1]
					sp = at[1:]
					if is_int(a) && is_int(b) && as_int(a) >= 0 && as_int(b) > 0 {
						at[0] = int_value(as_int(a) % as_int(b))
						continue
					}
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp) + 1, temps, pc
					v, ok := binary_slow(vm, op, a, b)
					if !ok {
						break failed
					}
					at[0] = v
				case .Shift_Left, .Shift_Right, .Shift_Right_Zero, .Bit_And, .Bit_Or, .Bit_Xor:
					at := below(sp, 2)
					a, b := at[0], at[1]
					sp = at[1:]
					if is_int(a) && is_int(b) {
						at[0] = bits_operate(op, as_int(a), as_int(b))
						continue
					}
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp) + 1, temps, pc
					v, ok := binary_slow(vm, op, a, b)
					if !ok {
						break failed
					}
					at[0] = v
				case .Less, .Greater, .Less_Equal, .Greater_Equal:
					at := below(sp, 2)
					a, b := at[0], at[1]
					sp = at[1:]
					if is_int(a) && is_int(b) {
						x, y := as_int(a), as_int(b)
						at[0] = bool_value(x < y if op == .Less else x > y if op == .Greater else x <= y if op == .Less_Equal else x >= y)
						continue
					}
					if is_number(a) && is_number(b) {
						x, y := as_number(a), as_number(b)
						at[0] = bool_value(x < y if op == .Less else x > y if op == .Greater else x <= y if op == .Less_Equal else x >= y)
						continue
					}
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp) + 1, temps, pc
					v, ok := binary_slow(vm, op, a, b)
					if !ok {
						break failed
					}
					at[0] = v
				case .Strict_Equal, .Strict_Not_Equal:
					at := below(sp, 2)
					is_text := is_string(at[0]) || is_big(at[0]) // which can be long
					at[0] = bool_value(strict_equal(vm, at[0], at[1]) == (op == .Strict_Equal))
					if is_text && vm.fuel <= 0 && !fuel_more(vm) {
						vm.top = top_of(stack, sp)
						break failed
					}
					sp = at[1:]
				case .Divide, .Power, .Equal, .Not_Equal, .In, .Instance_Of:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					at := below(sp, 2)
					v, ok := binary_slow(vm, op, at[0], at[1])
					if !ok {
						break failed
					}
					at[0] = v
					sp = at[1:]

				case .Increment, .Decrement, .Negate, .To_Number:
					at := below(sp, 1)
					by := i32(1) if op == .Increment else -1
					if is_int(at[0]) {
						number := as_int(at[0])
						#partial switch op {
						case .Increment, .Decrement:
							at[0] = count_value(int(number) + int(by))
							continue
						case .To_Number:
							continue
						}
						if number != 0 && number != min(i32) {
							at[0] = int_value(-number)
							continue
						}
					}
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					v, ok := to_numeric(vm, at[0])
					if ok && is_big(v) {
						if op == .To_Number && operand == 0 {
							to_number(vm, v) // which throws
							break failed
						}
						at[0], ok = big_unary(vm, op, v)
						if ok {
							continue
						}
					}
					if !ok {
						break failed
					}
					number := as_number(v)
					#partial switch op {
					case .Increment, .Decrement: number += f64(by)
					case .Negate: number = -number
					}
					at[0] = number_value(number)
				case .Increment_Local, .Decrement_Local:
					by := 1 if op == .Increment_Local else -1
					if is_int(slots[operand]) {
						slots[operand] = count_value(int(as_int(slots[operand])) + by)
						continue
					}
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					v, ok := to_numeric(vm, slots[operand])
					if ok && is_big(v) {
						v, ok = big_unary(vm, op, v)
					} else if ok {
						v = number_value(as_number(v) + f64(by))
					}
					if !ok {
						break failed
					}
					slots[operand] = v
				case .Not:
					below(sp, 1)[0] = bool_value(!to_boolean(below(sp, 1)[0]))
				case .Bit_Not:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					v, ok := to_numeric(vm, below(sp, 1)[0])
					if ok && is_big(v) {
						v, ok = big_unary(vm, op, v)
					} else if ok {
						v = int_value(~wrap_i32(as_number(v)))
					}
					if !ok {
						break failed
					}
					below(sp, 1)[0] = v
				case .Typeof:
					below(sp, 1)[0] = vm.names[type_name(below(sp, 1)[0])]
				case .Template:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					at := below(sp, operand)
					v, ok := template_join(vm, at[:operand])
					if !ok {
						break failed
					}
					at[0] = v
					sp = at[1:]
				case .Regexp:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					r: ^Regexp
					if made := constants[insts[pc + 1]]; made != HOLE {
						r = regexp_copy(vm, (^Regexp)(as_object(made)))
					} else {
						r, _ = regexp_new(vm, as_string(constants[operand]), as_string(constants[insts[pc]]), vm.protos[.Regexp])
						if r != nil {
							constants[insts[pc + 1]] = object_value(r)
							r = regexp_copy(vm, r)
						}
					}
					if r == nil {
						break failed
					}
					pc += 2
					sp[0] = object_value(r)
					sp = sp[1:]
				case .Check_Object:
					if v := below(sp, 1)[0]; is_nullish(v) {
						vm.top = top_of(stack, sp)
						throw_type(vm, "Cannot destructure '%s' as it is %s", "null" if v == NULL else "undefined", "null" if v == NULL else "undefined")
						break failed
					}

				case .To_Object:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					o, ok := to_object(vm, below(sp, 1)[0])
					if !ok {
						break failed
					}
					below(sp, 1)[0] = object_value(o)
				case .With_Find:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					object := below(sp, 1)[0] // which the host can have none for
					if !is_object(object) {
						below(sp, 1)[0] = UNDEFINED
						break
					}
					has, ok := with_has(vm, as_object(object), constants[operand])
					if !ok {
						break failed
					}
					if !has {
						below(sp, 1)[0] = UNDEFINED
					}
				case .With_This:
					if .Variables in as_object(below(sp, 1)[0]).flags {
						below(sp, 1)[0] = UNDEFINED
					}
				case .With_Check:
					above := int(insts[pc])
					pc += 1
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					if !has_key(vm, as_object(below(sp, above + 1)[0]), constants[operand]) {
						if vm.error == .None && .Strict in frame.function.code.traits {
							buffer: [64]u8
							throw_error(vm, .Reference_Error, "%s is not defined", key_text(constants[operand], buffer[:]))
						}
						if vm.error != .None {
							break failed
						}
					}

				case .Jump:
					pc = operand
				case .Loop:
					vm.fuel -= 1 + i64((pc - operand) >> 5) // A round can be long without calling anything.
					if vm.fuel <= 0 && !fuel_more(vm) {
						break failed
					}
					pc = operand
				case .Jump_If_False:
					sp = below(sp, 1)
					if v := sp[0]; v == FALSE || v != TRUE && !to_boolean(v) {
						pc = operand
					}
				case .Jump_If_True:
					sp = below(sp, 1)
					if v := sp[0]; v == TRUE || v != FALSE && to_boolean(v) {
						pc = operand
					}
				case .Loop_If_True:
					sp = below(sp, 1)
					if v := sp[0]; v == TRUE || v != FALSE && to_boolean(v) {
						vm.fuel -= 1 + i64((pc - operand) >> 5)
						if vm.fuel <= 0 && !fuel_more(vm) {
							vm.top = top_of(stack, sp)
							break failed
						}
						pc = operand
					}
				case .Jump_If_False_Keep:
					if !to_boolean(below(sp, 1)[0]) {
						pc = operand
					} else {
						sp = below(sp, 1)
					}
				case .Jump_If_True_Keep:
					if to_boolean(below(sp, 1)[0]) {
						pc = operand
					} else {
						sp = below(sp, 1)
					}
				case .Jump_If_Value_Keep:
					if !is_nullish(below(sp, 1)[0]) {
						pc = operand
					} else {
						sp = below(sp, 1)
					}
				case .Jump_If_Defined_Keep:
					if below(sp, 1)[0] != UNDEFINED {
						pc = operand
					} else {
						sp = below(sp, 1)
					}
				case .Jump_If_Value:
					pc += 1
					if !is_nullish(below(sp, 1 + int(insts[pc - 1]))[0]) {
						pc = operand
					}

				case .Iter_Open:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					iterator, next, ok := iterator_open(vm, below(sp, 1)[0])
					if !ok {
						break failed
					}
					slots[operand], slots[operand + 1] = iterator, next
					sp = below(sp, 1)
				case .Iter_Next, .Iter_Step:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					value, done := UNDEFINED, true
					if slots[operand] != UNDEFINED {
						ok: bool
						if op == .Iter_Next && slots[operand + 1] == vm.names[.Generator_Next] && as_object(slots[operand]).kind == .Generator {
							frame.pc += 1
							c := (^Coroutine)(as_object(slots[operand]))
							done, ok = generator_begin(vm, c)
							if ok && !done {
								if !coroutine_push(vm, c, vm.top, .Next, UNDEFINED, true) {
									break failed
								}
								continue frames
							}
						} else {
							value, done, ok = iterator_next(vm, slots[operand], slots[operand + 1])
						}
						if !ok {
							// https://262.ecma-international.org/11.0/#sec-runtime-semantics-forin-div-ofbodyevaluation-lhs-stmt-iterator-lhskind-labelset
							slots[operand] = UNDEFINED // it is not closed when it was its own fault
							break failed
						}
					}
					if done {
						slots[operand] = UNDEFINED
						if op == .Iter_Next {
							pc = int(insts[pc])
							continue
						}
						value = UNDEFINED
					}
					pc += int(op == .Iter_Next)
					sp[0] = value
					sp = sp[1:]
				case .Iter_Rest:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					list := array_new(vm)
					if list == nil {
						break failed
					}
					sp[0] = object_value(list)
					sp = sp[1:]
					vm.top += 1
					for slots[operand] != UNDEFINED {
						vm.temps_count = temps
						value, done, ok := iterator_next(vm, slots[operand], slots[operand + 1])
						if !ok || done {
							slots[operand] = UNDEFINED
							if !ok {
								break failed
							}
						} else if !array_push(vm, list, value) {
							break failed
						}
					}
				case .Iter_Close, .Iter_Abandon:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					iterator := slots[operand]
					slots[operand] = UNDEFINED
					if iterator != UNDEFINED && slots[operand + 1] != UNDEFINED {
						if !iterator_close(vm, iterator, op == .Iter_Abandon) {
							break failed
						}
					}
				case .For_In_Open:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					list, ok := for_in_open(vm, below(sp, 1)[0])
					if !ok {
						break failed
					}
					slots[operand], slots[operand + 1] = list, int_value(0)
					sp = below(sp, 1)
				case .For_In_Next:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					key, done, ok := for_in_next(vm, slots[operand], &slots[operand + 1])
					if !ok {
						break failed
					}
					if done {
						pc = int(insts[pc])
						continue
					}
					pc += 1
					sp[0] = key
					sp = sp[1:]
				case .Throw_Place:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					throw_error(vm, .Reference_Error, "Invalid left-hand side in assignment" if operand == 1 else "Unsupported reference to 'super'")
					break failed
				case .Throw, .Rethrow:
					place := vm.error_place if vm.caught == below(sp, 1)[0] else {} // another one can have been caught since
					vm.top = top_of(stack, sp)
					throw(vm, below(sp, 1)[0])
					if op == .Rethrow {
						vm.error_place = place
					}
					break failed

				case .Dispose_Add:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					if !scope_use(vm, slots[operand:][:SCOPE_SLOTS], below(sp, 1)[0], insts[pc] != 0) {
						break failed
					}
					pc += 1
				case .Dispose:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					value, waits, ok := scope_dispose(vm, slots[operand:][:SCOPE_SLOTS])
					if !ok {
						break failed
					}
					if !waits {
						pc = int(insts[pc])
						continue
					}
					pc += 1
					sp[0] = value
					sp = sp[1:]
				case .Dispose_Failed:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					if !scope_dispose_failed(vm, slots[operand:][:SCOPE_SLOTS], below(sp, 1)[0]) {
						break failed
					}
					sp = below(sp, 1)

				case .Export:
					cell_tie(vm, frame.function.code.source.module.cells[insts[pc]], &slots[operand])
					pc += 1
				case .Start_Generator, .Yield, .Yield_Inner, .Inner_Call, .Inner_Result, .Finish, .Await, .Await_Inner,
				     .Iter_Open_Async, .Iter_Call, .Iter_Result, .Iter_Close_Async, .Iter_Closed:
					vm.top, vm.temps_count, frame.pc = top_of(stack, sp), temps, pc
					if !coroutine_step(vm, frame, op, operand, first) {
						break failed
					}
					if vm.frame_count < first {
						return true
					}
					continue frames
				}
			}
		}
		// Every way out of the block above leads here, with something thrown or the script ended.
		frame.pc = pc
		vm.temps_count = temps
		if !unwind(vm, first) {
			return false
		}
		if vm.frame_count < first {
			return true
		}
	}
}

@(private="file")
below :: #force_inline proc "contextless" (sp: [^]Value, count: int) -> [^]Value {
	return ([^]Value)(uintptr(sp) - uintptr(count * size_of(Value)))
}

@(private="file")
slots_this :: #force_inline proc "contextless" (slots: [^]Value) -> Value {
	return below(slots, 1)[0]
}

@(private="file")
top_of :: #force_inline proc "contextless" (stack, sp: [^]Value) -> int {
	return int(uintptr(sp) - uintptr(stack)) / size_of(Value)
}

// -- Iterators --
// https://262.ecma-international.org/11.0/#sec-operations-on-iterator-objects

// `next` is undefined for one of our own, which needs no call and no object for each value. `how` is its method, if that was
// looked up already.
@(private)
iterator_open :: proc "contextless" (vm: ^VM, from: Value, how := UNDEFINED) -> (iterator, next: Value, ok: bool) {
	if is_nullish(from) {
		throw_type(vm, "%s is not iterable", "null" if from == NULL else "undefined")
		return
	}
	method := how
	if how == UNDEFINED {
		method = get(vm, from, vm.names[.Iterator]) or_return
	}
	if !is_callable(method) {
		buffer: [64]u8
		throw_type(vm, "%s is not iterable", value_text(from, buffer[:]))
		return
	}
	iterator = call(vm, method, from) or_return
	if !is_object(iterator) {
		throw_type(vm, "Result of the Symbol.iterator method is not an object")
		return
	}
	next = iterator_direct(vm, iterator) or_return
	return iterator, next, true
}

@(private)
iterator_next :: proc "contextless" (vm: ^VM, iterator, next: Value) -> (value: Value, done: bool, ok: bool) {
	if next == UNDEFINED {
		return iterator_step(vm, (^Iterator)(as_object(iterator)))
	}
	if next == vm.names[.Generator_Next] && as_object(iterator).kind == .Generator {
		return generator_next(vm, (^Coroutine)(as_object(iterator)))
	}
	if next == vm.names[.Helper_Next] && as_object(iterator).kind == .Iterator_Helper && (^Iterator_Helper)(as_object(iterator)).what != .Wrapped {
		return helper_step(vm, (^Iterator_Helper)(as_object(iterator)))
	}
	result := call(vm, next, iterator) or_return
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

// Tells it that nobody wants more. If something was thrown already, that counts and not what `return` throws
// https://262.ecma-international.org/11.0/#sec-iteratorclose
@(private)
iterator_close :: proc "contextless" (vm: ^VM, iterator: Value, after_throw := false) -> bool {
	exception, error, place := vm.exception, vm.error, vm.error_place
	if error > .Thrown {
		return false
	}
	temps := vm.temps_count
	defer vm.temps_count = temps
	keep(vm, exception)
	keep(vm, iterator) // The loop has taken it out of its slot.
	vm.exception, vm.error = UNDEFINED, .None
	method, ok := get_name(vm, iterator, .Return)
	if ok && !is_nullish(method) {
		result: Value
		result, ok = call(vm, method, iterator)
		if ok && !after_throw && error == .None && !is_object(result) {
			ok = throw_type(vm, "Iterator result is not an object")
		}
	}
	if vm.error > .Thrown {
		return false
	}
	if after_throw || error != .None {
		vm.exception, vm.error, vm.error_place = exception, error, place
		return true
	}
	return ok
}