#+vet !unused-procedures
package js

// Promise, and the jobs that wait for one. The host runs the jobs with `vm_drain_microtasks`. A class of a script that extends
// it gets its own back from all of these.
// https://262.ecma-international.org/11.0/#sec-promise-objects
// https://262.ecma-international.org/11.0/#sec-jobs

@(private="file", rodata)
PROMISE_METHODS := [?]Method{{"catch", promise_catch, 1}, {"finally", promise_finally, 1}, {"then", promise_then, 2}}

@(private="file", rodata)
PROMISE_STATICS := [?]Method {
	{"all", promise_all, 1},
	{"allKeyed", promise_all_keyed, 1}, // stage 3, as allSettledKeyed
	{"allSettled", promise_all_settled, 1},
	{"allSettledKeyed", promise_all_settled_keyed, 1},
	{"any", promise_any, 1}, // 12th edition
	{"race", promise_race, 1},
	{"reject", promise_reject_static, 1},
	{"resolve", promise_resolve_static, 1},
	{"try", promise_try, 1}, // 16th
	{"withResolvers", promise_with_resolvers, 0}, // 15th
}

// Each job is four values in `vm.jobs`: which one it is, and what it needs.
@(private)
Job :: enum i32 {
	Fulfilled, // a function or undefined, its argument, and what gets the result, as `promise_wait` has it
	Rejected, // the same
	// https://262.ecma-international.org/11.0/#sec-newpromiseresolvethenablejob
	Then, // a promise, an object, and the `then` of that, which decides about the promise
	Call, // of vm_queue_microtask: a function, its arguments in an array or undefined
	Module, // to run, and the promise for that
}

@(private="file")
JOB_VALUES :: 4

@(private)
promise_setup :: proc "contextless" (vm: ^VM) -> bool {
	class := class_add(vm, "Promise", promise_make, 1, .Promise, PROMISE_METHODS[:], PROMISE_STATICS[:]) or_return
	vm.names[.Promise_Class] = object_value(class)
	species_add(vm, class) or_return
	return tag_add(vm, vm.protos[.Promise], "Promise")
}

@(private)
promise_new :: proc "contextless" (vm: ^VM, proto: ^Object = nil) -> ^Promise {
	return object_new(vm, Promise, .Promise, proto if proto != nil else vm.protos[.Promise])
}

@(private="file")
as_promise :: proc "contextless" (v: Value) -> (p: ^Promise, ok: bool) {
	if !is_object(v) || as_object(v).kind != .Promise {
		return
	}
	return (^Promise)(as_object(v)), true
}

@(private)
job_add :: proc "contextless" (vm: ^VM, job: Job, a, b, c: Value) -> bool {
	values := [JOB_VALUES]Value{int_value(i32(job)), a, b, c}
	return array_push_all(vm, vm.jobs, ..values[:])
}

// https://262.ecma-international.org/11.0/#sec-fulfillpromise
// https://262.ecma-international.org/11.0/#sec-rejectpromise
@(private="file")
settle :: proc "contextless" (vm: ^VM, p: ^Promise, state: Promise_State, value: Value) -> bool {
	if p.state != .Pending {
		return true
	}
	waiting := p.reactions
	p.state, p.value, p.reactions = state, value, nil
	if waiting != nil {
		keep(vm, object_value(waiting))
		for i := 0; i + 2 < int(waiting.count); i += 3 {
			handler := waiting.items[i if state == .Fulfilled else i + 1]
			job_add(vm, .Fulfilled if state == .Fulfilled else .Rejected, handler, value, waiting.items[i + 2]) or_return
		}
	}
	return state != .Rejected || p.is_handled || rejection_add(vm, p)
}

// Decides about a promise with a value, which may be another promise. For a host that has made one with
// `promise_pending`.
// https://262.ecma-international.org/11.0/#sec-promise-resolve-functions
promise_resolve :: proc "contextless" (vm: ^VM, p: ^Promise, value: Value) -> bool {
	if !is_object(value) {
		return settle(vm, p, .Fulfilled, value)
	}
	if as_object(value) == p {
		throw_type(vm, "Chaining cycle detected for promise")
		error := exception_take(vm) or_return
		return settle(vm, p, .Rejected, error)
	}
	then, ok := get_name(vm, value, .Then)
	if !ok {
		error := exception_take(vm) or_return
		return settle(vm, p, .Rejected, error)
	}
	if !is_callable(then) {
		return settle(vm, p, .Fulfilled, value)
	}
	return job_add(vm, .Then, object_value(p), value, then)
}

promise_reject :: proc "contextless" (vm: ^VM, p: ^Promise, value: Value) -> bool {
	return settle(vm, p, .Rejected, value)
}

// A promise that the host decides about later, with one of the two above. It has to keep it: `vm_retain`.
promise_pending :: proc "contextless" (vm: ^VM) -> ^Promise {
	return promise_new(vm)
}

// The functions that a script gets to decide about a promise. Both know in the same place whether one of them
// was called.
// https://262.ecma-international.org/11.0/#sec-createresolvingfunctions
@(private="file")
deciders_new :: proc "contextless" (vm: ^VM, p: ^Promise) -> (resolve, reject: Value, ok: bool) {
	shared := array_of(vm, object_value(p))
	(shared != nil) or_return
	resolve = native_with(vm, decide, 1, object_value(shared), TRUE) or_return
	reject = native_with(vm, decide, 1, object_value(shared), FALSE) or_return
	return resolve, reject, true
}

@(private="file")
decide :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	shared := (^Array)(as_object(vm.callee.data[0]))
	p, waits := as_promise(shared.items[0])
	if !waits {
		return UNDEFINED, true
	}
	keep(vm, shared.items[0])
	shared.items[0] = UNDEFINED
	if vm.callee.data[1] == TRUE {
		return UNDEFINED, promise_resolve(vm, p, arg(args, 0))
	}
	return UNDEFINED, settle(vm, p, .Rejected, arg(args, 0))
}

// https://262.ecma-international.org/11.0/#sec-promise-executor
@(private="file")
promise_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Promise constructor cannot be invoked without 'new'")
	}
	new_target := vm.new_target
	callable_check(vm, arg(args, 0)) or_return
	proto := proto_for(vm, new_target, .Promise) or_return
	p := promise_new(vm, proto)
	(p != nil) or_return
	resolve, reject := deciders_new(vm, p) or_return
	if _, called := call(vm, args[0], UNDEFINED, resolve, reject); !called {
		error := exception_take(vm) or_return
		call(vm, reject, UNDEFINED, error) or_return
	}
	return object_value(p), true
}

// A promise of any class, with the functions that decide about it. Those are undefined for one that is only a Promise, as
// `capability_decide` needs none.
// https://262.ecma-international.org/11.0/#sec-promisecapability-records
@(private="file")
Capability :: struct {
	promise, resolve, reject: Value,
}

// https://262.ecma-international.org/11.0/#sec-newpromisecapability
@(private="file")
capability_new :: proc "contextless" (vm: ^VM, class: Value) -> (c: Capability, ok: bool) {
	if class == vm.names[.Promise_Class] {
		p := promise_new(vm)
		return {promise = object_value(p)}, p != nil
	}
	if !is_constructor(class) {
		buffer: [64]u8
		return c, throw_type(vm, "%s is not a constructor", value_text(class, buffer[:]))
	}
	box := array_of(vm, UNDEFINED, UNDEFINED)
	(box != nil) or_return
	executor := native_with(vm, capability_take, 2, object_value(box)) or_return
	c.promise = construct(vm, class, {executor}, class) or_return
	c.resolve, c.reject = keep(vm, box.items[0]), keep(vm, box.items[1])
	callable_check(vm, c.resolve) or_return
	callable_check(vm, c.reject) or_return
	return c, true
}

@(private="file")
capability_take :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	box := (^Array)(as_object(vm.callee.data[0]))
	if box.items[0] != UNDEFINED || box.items[1] != UNDEFINED {
		return UNDEFINED, throw_type(vm, "Promise executor has already been invoked with non-undefined arguments")
	}
	box.items[0], box.items[1] = arg(args, 0), arg(args, 1)
	return UNDEFINED, true
}

// Makes the functions if there are none, for a script to have or to be sure that only the first call counts.
@(private="file")
capability_functions :: proc "contextless" (vm: ^VM, c: ^Capability) -> bool {
	if c.resolve == UNDEFINED {
		p, _ := as_promise(c.promise)
		c.resolve, c.reject = deciders_new(vm, p) or_return
	}
	return true
}

@(private="file")
capability_decide :: proc "contextless" (vm: ^VM, c: Capability, state: Promise_State, value: Value) -> bool {
	if c.resolve == UNDEFINED {
		p, _ := as_promise(c.promise)
		return promise_resolve(vm, p, value) if state == .Fulfilled else settle(vm, p, .Rejected, value)
	}
	call(vm, c.resolve if state == .Fulfilled else c.reject, UNDEFINED, value) or_return
	return true
}

// What happens once it is decided: one of the functions is called, or none if that is undefined, and `derived` gets the
// result: a Promise, or an array with the two functions that decide about one of another class. A Coroutine in place of that,
// an AsyncDisposableStack or a Module goes on instead, and a Function is called as `vm_promise_wait` says.
// https://262.ecma-international.org/11.0/#sec-performpromisethen
@(private)
promise_wait :: proc "contextless" (vm: ^VM, p: ^Promise, fulfilled, rejected: Value, derived: ^Object) -> bool {
	was_handled := p.is_handled
	p.is_handled = true
	if p.is_reported && !was_handled {
		rejection_add(vm, p) or_return
	}
	switch p.state {
	case .Pending:
		if p.reactions == nil {
			p.reactions = array_new(vm)
			(p.reactions != nil) or_return
		}
		return array_push_all(vm, p.reactions, fulfilled, rejected, object_value(derived))
	case .Fulfilled: return job_add(vm, .Fulfilled, fulfilled, p.value, object_value(derived))
	case .Rejected:  return job_add(vm, .Rejected, rejected, p.value, object_value(derived))
	}
	return false
}

@(private="file")
promise_then :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p, is_one := as_promise(this)
	if !is_one {
		return UNDEFINED, throw_type(vm, "Promise.prototype.then called on incompatible receiver")
	}
	class := species_of(vm, this, vm.names[.Promise_Class]) or_return
	c := capability_new(vm, class) or_return
	derived := as_object(c.promise)
	if c.resolve != UNDEFINED {
		derived = array_of(vm, c.resolve, c.reject)
		(derived != nil) or_return
	}
	on_fulfilled := arg(args, 0) if is_callable(arg(args, 0)) else UNDEFINED
	on_rejected := arg(args, 1) if is_callable(arg(args, 1)) else UNDEFINED
	return c.promise, promise_wait(vm, p, on_fulfilled, on_rejected, derived)
}

@(private="file")
then_call :: proc "contextless" (vm: ^VM, this: Value, both: ..Value) -> (result: Value, ok: bool) {
	then := get_name(vm, this, .Then) or_return
	return call(vm, then, this, ..both)
}

@(private="file")
promise_catch :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return then_call(vm, this, UNDEFINED, arg(args, 0))
}

// https://262.ecma-international.org/11.0/#sec-promise.prototype.finally
@(private="file")
promise_finally :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(this) {
		return UNDEFINED, throw_type(vm, "Promise.prototype.finally called on a non-object")
	}
	class := species_of(vm, this, vm.names[.Promise_Class]) or_return
	f := arg(args, 0)
	if !is_callable(f) {
		return then_call(vm, this, f, f)
	}
	both := array_of(vm, f, class)
	(both != nil) or_return
	on_fulfilled := native_with(vm, finally_call, 1, object_value(both), FALSE) or_return
	on_rejected := native_with(vm, finally_call, 1, object_value(both), TRUE) or_return
	return then_call(vm, this, on_fulfilled, on_rejected)
}

// Calls the function, waits for what it returns, and goes on with what was there before.
@(private="file")
finally_call :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	both, throws := (^Array)(as_object(vm.callee.data[0])), vm.callee.data[1]
	v := call(vm, both.items[0], UNDEFINED) or_return
	p := promise_resolved(vm, both.items[1], v) or_return
	same := native_with(vm, same_again, 0, arg(args, 0), throws) or_return
	return then_call(vm, p, same)
}

@(private="file")
same_again :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := vm.callee.data[0]
	return v, vm.callee.data[1] != TRUE || throw(vm, v)
}

// https://262.ecma-international.org/11.0/#sec-promise-resolve
@(private="file")
promise_resolved :: proc "contextless" (vm: ^VM, class, v: Value) -> (p: Value, ok: bool) {
	if _, is_one := as_promise(v); is_one {
		constructor := get_name(vm, v, .Constructor) or_return
		if constructor == class {
			return v, true
		}
	}
	c := capability_new(vm, class) or_return
	return c.promise, capability_decide(vm, c, .Fulfilled, v)
}

// The same with Promise itself, for `await`
@(private)
promise_from :: proc "contextless" (vm: ^VM, v: Value) -> (p: ^Promise, ok: bool) {
	made := promise_resolved(vm, vm.names[.Promise_Class], v) or_return
	return as_promise(made)
}

@(private="file")
class_check :: proc "contextless" (vm: ^VM, class: Value) -> bool {
	return is_object(class) || throw_type(vm, "PromiseResolve called on non-object")
}

@(private="file")
promise_resolve_static :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	class_check(vm, this) or_return
	return promise_resolved(vm, this, arg(args, 0))
}

@(private="file")
promise_reject_static :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	c := capability_new(vm, this) or_return
	return c.promise, capability_decide(vm, c, .Rejected, arg(args, 0))
}

// -- Several at once --
// https://262.ecma-international.org/11.0/#sec-promise.all
// https://262.ecma-international.org/11.0/#sec-promise.allsettled
// https://262.ecma-international.org/11.0/#sec-promise.race
// https://262.ecma-international.org/12.0/#sec-promise.any
// And two that take an object and give one with the same keys, which are at stage 3:
// https://tc39.es/proposal-await-dictionary/#sec-performpromiseallkeyed

@(private="file")
Several :: enum i32 {
	All,
	All_Settled,
	Any,
	Race,
}

// What the functions for the items of one call share is in an array: what decides at the end, the values, and how many are
// missing. For `any` that are the errors, and the end is that all of them failed. The last is TRUE for that, or a list of keys.
@(private="file")
several :: proc "contextless" (vm: ^VM, class, from: Value, how: Several, keyed := false) -> (result: Value, ok: bool) {
	c := capability_new(vm, class) or_return
	capability_functions(vm, &c) or_return
	if !several_begin(vm, c, class, from, how, keyed) {
		error := exception_take(vm) or_return
		call(vm, c.reject, UNDEFINED, error) or_return
	}
	return c.promise, true
}

@(private="file")
several_begin :: proc "contextless" (vm: ^VM, c: Capability, class, from: Value, how: Several, keyed: bool) -> bool {
	values := array_new(vm)
	(values != nil) or_return
	shared := array_of(vm, c.reject if how == .Any else c.resolve, object_value(values), int_value(1), bool_value(how == .Any))
	(shared != nil) or_return
	// https://262.ecma-international.org/12.0/#sec-getpromiseresolve: a script can have a `resolve` of its own.
	turn := get_name(vm, class, .Resolve) or_return
	callable_check(vm, turn) or_return
	if keyed {
		return several_keyed(vm, c, shared, class, turn, from, how)
	}
	iterator, next := iterator_open(vm, from) or_return
	mark := vm.temps_count
	for index := i32(0); index < max(i32); index += 1 {
		vm.temps_count = mark
		item, done := iterator_next(vm, iterator, next) or_return
		if done {
			break
		}
		if !several_add(vm, shared, class, turn, item, how, index, c.resolve, c.reject) {
			iterator_close(vm, iterator, true)
			return false
		}
	}
	return how == .Race || several_count(vm, shared)
}

@(private="file")
several_keyed :: proc "contextless" (vm: ^VM, c: Capability, shared: ^Array, class, turn, from: Value, how: Several) -> bool {
	if !is_object(from) {
		return throw_type(vm, "The promises are not in an object")
	}
	keys := array_new(vm)
	(keys != nil) or_return
	shared.items[3] = object_value(keys)
	source := as_object(from)
	all := own_keys(vm, source, .All, true) or_return
	mark := vm.temps_count
	for i in 0 ..< all.count {
		vm.temps_count = mark
		burn(vm, 1) or_return
		key := all.items[i]
		found, has := find_own(vm, source, key) // a getter before may have changed it
		if !has || .Enumerable not_in found.flags {
			(vm.error == .None) or_return
			continue
		}
		item := keep(vm, get(vm, from, key) or_return)
		array_push(vm, keys, key) or_return
		several_add(vm, shared, class, turn, item, how, i32(keys.count - 1), c.resolve, c.reject) or_return
	}
	return several_count(vm, shared)
}

// What comes out for keys, without a prototype, as any key can be in it
@(private="file")
keyed_object :: proc "contextless" (vm: ^VM, keys, values: ^Array) -> (result: Value, ok: bool) {
	burn(vm, int(keys.count)) or_return
	o := object_new(vm, Object, .Object, nil)
	(o != nil) or_return
	for i in 0 ..< keys.count {
		define(vm, o, keys.items[i], values.items[i]) or_return
	}
	return object_value(o), true
}

@(private="file")
several_add :: proc "contextless" (vm: ^VM, shared: ^Array, class, turn, item: Value, how: Several, index: i32, resolve, reject: Value) -> bool {
	each := call(vm, turn, class, item) or_return
	if how == .Race {
		then_call(vm, each, resolve, reject) or_return
		return true
	}
	array_push(vm, (^Array)(as_object(shared.items[1])), UNDEFINED) or_return
	shared.items[2] = int_value(as_int(shared.items[2]) + 1)
	done := native_with(vm, several_settled if how == .All_Settled else several_done, 1, object_value(shared), int_value(index)) or_return
	on_fulfilled, on_rejected := done, reject
	#partial switch how {
	case .Any: on_fulfilled, on_rejected = resolve, done
	// The two of an item have to know if one of them was called, so the second one refers to the first.
	case .All_Settled: on_rejected = native_with(vm, several_settled, 1, object_value(shared), done) or_return
	}
	then_call(vm, each, on_fulfilled, on_rejected) or_return
	return true
}

// One is less missing. When it was the last, the promise gets all values, or an error with all errors.
@(private="file")
several_count :: proc "contextless" (vm: ^VM, shared: ^Array) -> bool {
	left := as_int(shared.items[2]) - 1
	shared.items[2] = int_value(left)
	if left > 0 {
		return true
	}
	v := shared.items[1]
	if shared.items[3] == TRUE {
		e := error_object_new(vm, vm.protos[.Aggregate_Error])
		(e != nil) or_return
		s := string_static(vm, "All promises were rejected")
		(s != nil) or_return
		(entry_add(vm, e, vm.names[.Message], string_value(s), HIDDEN) != nil) or_return
		(entry_add(vm, e, key_of(vm, "errors") or_return, v, HIDDEN) != nil) or_return
		v = object_value(e)
	} else if is_object(shared.items[3]) {
		v = keyed_object(vm, (^Array)(as_object(shared.items[3])), (^Array)(as_object(v))) or_return
	}
	call(vm, shared.items[0], UNDEFINED, v) or_return
	return true
}

@(private="file")
several_done :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return several_put(vm, vm.callee, arg(args, 0))
}

// `f` is the function that has the index of the item, and keeps it until this was done once.
@(private="file")
several_put :: proc "contextless" (vm: ^VM, f: ^Function, v: Value) -> (result: Value, ok: bool) {
	if f.data[1] == UNDEFINED { // it was called before
		return UNDEFINED, true
	}
	shared := (^Array)(as_object(f.data[0]))
	index := u32(as_int(f.data[1]))
	f.data[1] = UNDEFINED
	// Once all are there, the list belongs to the script, which can have made it shorter.
	if values := (^Array)(as_object(shared.items[1])); as_int(shared.items[2]) > 0 && index < values.count {
		values.items[index] = v
	}
	return UNDEFINED, several_count(vm, shared)
}

@(private="file")
several_settled :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	f := vm.callee
	is_rejected := is_object(f.data[1])
	if is_rejected {
		f = (^Function)(as_object(f.data[1]))
	}
	if f.data[1] == UNDEFINED {
		return UNDEFINED, true
	}
	o := plain_new(vm)
	(o != nil) or_return
	s := string_new(vm, "rejected" if is_rejected else "fulfilled")
	(s != nil) or_return
	(entry_add(vm, o, key_of(vm, "status") or_return, string_value(s), PLAIN) != nil) or_return
	(entry_add(vm, o, key_of(vm, "reason" if is_rejected else "value") or_return, arg(args, 0), PLAIN) != nil) or_return
	return several_put(vm, f, object_value(o))
}

@(private="file")
promise_any :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return several(vm, this, arg(args, 0), .Any)
}

// https://262.ecma-international.org/15.0/#sec-promise.withResolvers
@(private="file")
promise_with_resolvers :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	c := capability_new(vm, this) or_return
	capability_functions(vm, &c) or_return
	o := plain_new(vm)
	(o != nil) or_return
	(entry_add(vm, o, key_of(vm, "promise") or_return, c.promise, PLAIN) != nil) or_return
	(entry_add(vm, o, vm.names[.Resolve], c.resolve, PLAIN) != nil) or_return
	return object_value(o), entry_add(vm, o, key_of(vm, "reject") or_return, c.reject, PLAIN) != nil
}

// https://262.ecma-international.org/16.0/#sec-promise.try
@(private="file")
promise_try :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	class_check(vm, this) or_return
	v, called := call(vm, arg(args, 0), UNDEFINED, ..args[min(len(args), 1):])
	if called { // A promise of that class is not wrapped, which is newer than the 16th edition and what test262 wants.
		return promise_resolved(vm, this, v)
	}
	error := exception_take(vm) or_return
	return promise_reject_static(vm, this, {error})
}

@(private="file")
promise_all :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return several(vm, this, arg(args, 0), .All)
}

@(private="file")
promise_all_settled :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return several(vm, this, arg(args, 0), .All_Settled)
}

@(private="file")
promise_all_keyed :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return several(vm, this, arg(args, 0), .All, true)
}

@(private="file")
promise_all_settled_keyed :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return several(vm, this, arg(args, 0), .All_Settled, true)
}

@(private="file")
promise_race :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return several(vm, this, arg(args, 0), .Race)
}

// -- Jobs --

// Until there are none, or one ends the script, which can only be for lack of fuel, stack or memory
@(private)
jobs_run :: proc "contextless" (vm: ^VM) -> bool {
	waiters_expire(vm) or_return
	was_draining := vm.is_draining
	vm.is_draining = true
	defer vm.is_draining = was_draining
	mark := vm.temps_count
	cleanups := -1
	for {
		vm.temps_count = mark
		if vm.jobs_done == vm.jobs.count {
			// Only what was gone by now. Their functions can lead to more that is gone, again and again, and that waits for
			// the next time, or the page would.
			if cleanups < 0 {
				cleanups = 0
				for r := vm.registries; r != nil; r = r.later {
					cleanups += 1
				}
			}
			if cleanups == 0 {
				break
			}
			cleanups -= 1
			registries_run(vm) or_return
			continue
		}
		burn(vm, 1) or_return // before it is taken, or it would be lost
		at := vm.jobs_done
		job: [JOB_VALUES]Value
		copy(job[:], vm.jobs.items[at:at + JOB_VALUES])
		for v in job {
			keep(vm, v)
		}
		vm.jobs_done += JOB_VALUES
		if vm.jobs_done == vm.jobs.count {
			vm.jobs.count, vm.jobs.length, vm.jobs_done = 0, 0, 0
		} else if vm.jobs_done >= 1024 && vm.jobs_done > vm.jobs.count / 2 {
			array_shift(vm, vm.jobs, 0, int(vm.jobs_done), 0) or_return
			vm.jobs_done = 0
		}
		vm.job_count += 1
		job_run(vm, Job(as_int(job[0])), job[1], job[2], job[3]) or_return
	}
	rejections_clean(vm)
	return true
}

// -- Those that nobody waits for --
// https://262.ecma-international.org/11.0/#sec-host-promise-rejection-tracker
// https://html.spec.whatwg.org/multipage/webappapis.html#unhandled-promise-rejections

Rejection :: struct {
	promise, reason: Value,
	is_handled:      bool, // it was told before, and something waits for it by now
}

/*
A rejected promise that nothing waits for, or one that was told before and has something now. A page makes the events
`unhandledrejection` and `rejectionhandled` of them. To be called until there is none, each time that
`vm_drain_microtasks` is through: before that, a script can still do something about it.
*/
vm_rejection_next :: proc "contextless" (vm: ^VM) -> (r: Rejection, ok: bool) {
	rejections_clean(vm)
	list := vm.rejections
	if list.count == 0 {
		return
	}
	p := as_promise(keep(vm, list.items[0])) or_return
	array_shift(vm, list, 0, 1, 0) or_return
	p.is_reported = !p.is_handled
	return {object_value(p), keep(vm, p.value), p.is_handled}, true
}

@(private="file")
REJECTIONS_MOST :: 256 // our choice: a script can make any number, and a host does not have to ask

@(private="file")
rejection_add :: proc "contextless" (vm: ^VM, p: ^Promise) -> bool {
	if vm.rejections.count == REJECTIONS_MOST {
		rejections_clean(vm)
		vm.fuel -= REJECTIONS_MOST / 8
		if vm.rejections.count == REJECTIONS_MOST {
			return true
		}
	}
	return array_push(vm, vm.rejections, object_value(p))
}

// Forgets those that are handled and were never told.
@(private="file")
rejections_clean :: proc "contextless" (vm: ^VM) {
	list := vm.rejections
	count := u32(0)
	for v in list.items[:list.count] {
		if p, _ := as_promise(v); p.is_reported == p.is_handled {
			list.items[count] = v
			count += 1
		}
	}
	list.count, list.length = count, count
}

@(private="file")
job_run :: proc "contextless" (vm: ^VM, job: Job, a, b, c: Value) -> bool {
	if job == .Call {
		args: []Value
		if is_object(b) {
			list := (^Array)(as_object(b))
			args = list.items[:list.count]
		}
		_, called := call(vm, a, UNDEFINED, ..args)
		return called || uncaught_tell(vm)
	}
	if job == .Then {
		p, _ := as_promise(a)
		resolve, reject := deciders_new(vm, p) or_return
		if _, ok := call(vm, c, b, resolve, reject); !ok {
			error := exception_take(vm) or_return
			call(vm, reject, UNDEFINED, error) or_return
		}
		return true
	}
	if job == .Module {
		p, _ := as_promise(b)
		return module_job(vm, (^Module)(as_object(a)), p)
	}
	derived := Capability{promise = c}
	#partial switch as_object(c).kind {
	case .Promise:
	case .Array:
		both := (^Array)(as_object(c))
		derived.resolve, derived.reject = both.items[0], both.items[1]
	case .From_Async:
		return from_async_resume(vm, (^From_Async)(as_object(c)), job == .Fulfilled, b)
	case .Async_Disposable_Stack:
		return stack_resume(vm, (^Disposable_Stack)(as_object(c)), job == .Fulfilled, b)
	case .Module:
		return module_settled(vm, (^Module)(as_object(c)), job == .Fulfilled, b)
	case .Function:
		_, called := call(vm, c, UNDEFINED, b, bool_value(job == .Fulfilled))
		return called || uncaught_tell(vm)
	case:
		return async_resume(vm, (^Coroutine)(as_object(c)), job == .Fulfilled, b)
	}
	state, v := Promise_State.Fulfilled if job == .Fulfilled else .Rejected, b // which go on to the next one if nothing was said
	if a != UNDEFINED {
		result, ok := call(vm, a, UNDEFINED, b)
		if !ok {
			result = exception_take(vm) or_return
		}
		state, v = .Fulfilled if ok else .Rejected, result
	}
	return capability_decide(vm, derived, state, v) || uncaught_tell(vm)
}
