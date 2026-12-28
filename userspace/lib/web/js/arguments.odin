package js

/*
The `arguments` of a function: https://262.ecma-international.org/11.0/#sec-arguments-exotic-objects

Its items are as those of an array until one gets an attribute, or one is added. Then all of them move to the table, where
each has its own attributes. In a function that is not strict they are tied to the parameters: an item has the Cell of its
parameter, as a closure would. That costs a block for each, so it is only done where somebody could notice (compiler.odin).
*/

@(private)
arguments_new :: proc "contextless" (vm: ^VM, f: ^Function, base, count: int) -> ^Arguments {
	a := object_new(vm, Arguments, .Arguments, vm.protos[.Object])
	if a == nil || count > 0 && !array_room(vm, a, count) {
		return nil
	}
	copy(a.items[:count], vm.stack[base:base + count])
	a.count, a.length = u32(count), u32(count)
	names := &vm.names
	is_strict := .Strict in f.code.traits || .Simple_Parameters not_in f.code.traits
	callee, callee_flags := object_value(f), HIDDEN
	if is_strict {
		callee, callee_flags = names[.Poison], Property_Flags{.Accessor}
	}
	if entry_add(vm, a, names[.Length], count_value(count), HIDDEN) == nil ||
	   entry_add(vm, a, names[.Iterator], names[.Array_Values], HIDDEN) == nil ||
	   entry_add(vm, a, names[.Callee], callee, callee_flags) == nil {
		return nil
	}
	if mapped := min(count, int(f.code.params)); mapped > 0 && .Maps_Arguments in f.code.traits {
		cells := raw_new(vm, ^Cell, mapped)
		if cells == nil {
			return nil
		}
		a.cells, a.mapped = cells, u32(mapped)
		for i in 0 ..< mapped {
			cells[i] = cell_for(vm, &vm.stack[base + i])
			if cells[i] == nil {
				return nil
			}
		}
	}
	return a
}

// The parameter that an item is tied to, or nil
@(private)
argument_cell :: #force_inline proc "contextless" (o: ^Object, key: Value) -> ^Cell {
	if o.kind != .Arguments || !is_int(key) {
		return nil
	}
	a := (^Arguments)(o)
	return a.cells[as_int(key)] if u32(as_int(key)) < a.mapped else nil
}

// From now on the item has a value of its own. The caller puts it there.
@(private)
argument_untie :: proc "contextless" (o: ^Object, key: Value) {
	if argument_cell(o, key) != nil {
		(^Arguments)(o).cells[as_int(key)] = nil
	}
}

// Moves the items to the table. Those that are tied to a parameter stay so.
@(private)
arguments_spill :: proc "contextless" (vm: ^VM, a: ^Arguments) -> bool {
	for a.count > 0 {
		// From the last one on, so that all are somewhere if there is no memory. The order in the table does not matter.
		if v := a.items[a.count - 1]; v != HOLE {
			(entry_add(vm, a, int_value(i32(a.count - 1)), v, PLAIN) != nil) or_return
		}
		a.count -= 1
	}
	return true
}

// -- What nobody may ask for --

// https://262.ecma-international.org/11.0/#sec-%throwtypeerror%
// https://262.ecma-international.org/11.0/#sec-addrestrictedfunctionproperties
@(private)
poison_setup :: proc "contextless" (vm: ^VM) -> bool {
	f := native_new(vm, vm.names[.Empty], poison, 0)
	(f != nil) or_return
	(entry_add(vm, f, vm.names[.Length], int_value(0), {}) != nil) or_return
	(entry_add(vm, f, vm.names[.Name], vm.names[.Empty], {}) != nil) or_return
	f.flags += {.Has_Fields, .Closed}
	accessor := (^Accessor)(block_new(vm, .Accessor, size_of(Accessor)))
	(accessor != nil) or_return
	accessor.get, accessor.set = object_value(f), object_value(f)
	vm.names[.Poison] = pointer_value(.Internal, accessor)
	proto := vm.protos[.Function]
	value_add(vm, proto, "caller", vm.names[.Poison], {.Accessor, .Configurable}) or_return
	return entry_add(vm, proto, vm.names[.Arguments], vm.names[.Poison], {.Accessor, .Configurable}) != nil
}

@(private="file")
poison :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	// Browsers answer for functions that are not strict, and scripts that look for their caller expect that.
	if is_callable(this) {
		if f := (^Function)(as_object(this)); f.code != nil && f.code.traits & {.Strict, .Arrow, .Method, .Generator, .Async} == {} {
			return UNDEFINED, true
		}
	}
	return UNDEFINED, throw_type(vm, "'caller', 'callee', and 'arguments' may not be read or written on functions in strict mode or their arguments")
}