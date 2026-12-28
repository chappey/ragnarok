#+vet !unused-procedures
package js

// WeakRef and FinalizationRegistry, which come from the 12th edition. The collector says when something is gone: heap.odin.
// https://262.ecma-international.org/12.0/#sec-weak-ref-objects
// https://262.ecma-international.org/12.0/#sec-finalization-registry-objects

@(private="file", rodata)
WEAK_REF_METHODS := [?]Method{{"deref", weak_ref_deref, 0}}

@(private="file", rodata)
REGISTRY_METHODS := [?]Method{{"register", registry_register, 2}, {"unregister", registry_unregister, 1}}

@(private)
weak_setup :: proc "contextless" (vm: ^VM) -> bool {
	class_add(vm, "WeakRef", weak_ref_make, 1, .Weak_Ref, WEAK_REF_METHODS[:]) or_return
	class_add(vm, "FinalizationRegistry", registry_make, 1, .Finalization_Registry, REGISTRY_METHODS[:]) or_return
	tag_add(vm, vm.protos[.Weak_Ref], "WeakRef") or_return
	return tag_add(vm, vm.protos[.Finalization_Registry], "FinalizationRegistry")
}

// What nobody can make again, so that it makes a difference whether it is still there
// https://262.ecma-international.org/14.0/#sec-canbeheldweakly
@(private)
can_be_weak :: proc "contextless" (v: Value) -> bool {
	return is_object(v) || is_symbol(v) && .Registered not_in header_value(v).flags
}

@(private="file")
weak_ref_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor requires 'new'")
	}
	target := arg(args, 0)
	if !can_be_weak(target) {
		return UNDEFINED, throw_type(vm, "Invalid value used as the target of a WeakRef")
	}
	proto := proto_for(vm, vm.new_target, .Weak_Ref) or_return
	r := object_new(vm, Weak_Ref, .Weak_Ref, proto)
	(r != nil) or_return
	r.target, r.job = target, vm.job_count
	header_value(target).flags += {.Held_Weakly}
	return object_value(r), true
}

// Until the job that runs is through, it gives the same each time.
// https://262.ecma-international.org/12.0/#sec-weakrefderef
// https://262.ecma-international.org/12.0/#sec-addtokeptobjects
@(private="file")
weak_ref_deref :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(this) || as_object(this).kind != .Weak_Ref {
		return UNDEFINED, throw_type(vm, "Receiver is not a WeakRef")
	}
	r := (^Weak_Ref)(as_object(this))
	r.job = vm.job_count
	return r.target, true
}

@(private="file")
registry_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor requires 'new'")
	}
	callable_check(vm, arg(args, 0)) or_return
	proto := proto_for(vm, vm.new_target, .Finalization_Registry) or_return
	r := object_new(vm, Finalization_Registry, .Finalization_Registry, proto)
	(r != nil) or_return
	r.cleanup = args[0]
	return object_value(r), true
}

@(private="file")
this_registry :: proc "contextless" (vm: ^VM, this: Value) -> (r: ^Finalization_Registry, ok: bool) {
	if !is_object(this) || as_object(this).kind != .Finalization_Registry {
		return nil, throw_type(vm, "Receiver is not a FinalizationRegistry")
	}
	return (^Finalization_Registry)(as_object(this)), true
}

// https://262.ecma-international.org/12.0/#sec-finalization-registry.prototype.register
@(private="file")
registry_register :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	r := this_registry(vm, this) or_return
	target, held, token := arg(args, 0), arg(args, 1), arg(args, 2)
	if !can_be_weak(target) {
		return UNDEFINED, throw_type(vm, "Invalid value used as the target of a FinalizationRegistry")
	}
	if target == held {
		return UNDEFINED, throw_type(vm, "The target of a FinalizationRegistry and what is held for it must not be the same")
	}
	if token != UNDEFINED && !can_be_weak(token) {
		return UNDEFINED, throw_type(vm, "Invalid value used as a token to unregister")
	}
	if r.count == r.capacity {
		capacity := max(r.capacity * 2, 4)
		cells := raw_new(vm, Registry_Cell, int(capacity))
		(cells != nil) or_return
		copy(cells[:r.count], r.cells[:r.count])
		raw_free(vm, r.cells)
		r.cells, r.capacity = cells, capacity
	}
	r.cells[r.count] = {target, token, held}
	header_value(target).flags += {.Held_Weakly}
	if token != UNDEFINED {
		header_value(token).flags += {.Held_Weakly}
	}
	r.count += 1
	return UNDEFINED, true
}

// https://262.ecma-international.org/12.0/#sec-finalization-registry.prototype.unregister
@(private="file")
registry_unregister :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	r := this_registry(vm, this) or_return
	token := arg(args, 0)
	if !can_be_weak(token) {
		return UNDEFINED, throw_type(vm, "Invalid value used as a token to unregister")
	}
	before := r.count
	r.count = 0
	for cell in r.cells[:before] {
		if cell.token != token {
			r.cells[r.count] = cell
			r.count += 1
		}
	}
	return bool_value(r.count < before), burn(vm, int(before))
}

// The collector does this too, so it must not allocate.
@(private)
registry_queue :: proc "contextless" (vm: ^VM, r: ^Finalization_Registry) {
	if r.is_queued {
		return
	}
	r.is_queued = true
	if vm.registries == nil {
		vm.registries = r
	} else {
		vm.registries_last.later = r
	}
	vm.registries_last = r
}

// Calls the function of the first registry that waits, for what is gone. Such a function can do everything to the registry,
// so nothing of it is remembered over a call.
// https://262.ecma-international.org/12.0/#sec-cleanup-finalization-registry
@(private)
registries_run :: proc "contextless" (vm: ^VM) -> bool {
	r := vm.registries
	if r == nil {
		return true
	}
	vm.registries, r.later, r.is_queued = r.later, nil, false
	keep(vm, object_value(r))
	left := 0 // Those that a collection finds from here on are queued by it.
	for cell in r.cells[:r.count] {
		left += int(cell.target == HOLE)
	}
	vm.fuel -= i64(r.count >> 3)
	mark := vm.temps_count
	for i := u32(0); i < r.count && left > 0; {
		vm.temps_count = mark
		burn(vm, 1) or_return
		if r.cells[i].target != HOLE {
			i += 1
			continue
		}
		left -= 1
		held := keep(vm, r.cells[i].held)
		r.count -= 1
		r.cells[i] = r.cells[r.count]
		vm.job_count += 1
		if _, ok := call(vm, r.cleanup, UNDEFINED, held); !ok {
			if !uncaught_tell(vm) {
				registry_queue(vm, r) // for what is left
				return false
			}
		}
	}
	return true
}