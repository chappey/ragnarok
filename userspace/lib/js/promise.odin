#+vet !unused-procedures
package js

// Promise, and the jobs that wait for one. The host runs the jobs with `vm_drain_microtasks`. What
// `then` makes has the prototype of what it was called on: there is no @@species.
// https://262.ecma-international.org/11.0/#sec-promise-objects
// https://262.ecma-international.org/11.0/#sec-jobs

@(private="file", rodata)
PROMISE_METHODS := [?]Method{{"catch", promise_catch, 1}, {"finally", promise_finally, 1}, {"then", promise_then, 2}}

@(private="file", rodata)
PROMISE_STATICS := [?]Method {
	{"all", promise_all, 1},
	{"allSettled", promise_all_settled, 1},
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
	Fulfilled, // a function or undefined, its argument, the promise of its result
	Rejected, // the same
	// https://262.ecma-international.org/11.0/#sec-newpromiseresolvethenablejob
	Then, // a promise, an object, and the `then` of that, which decides about the promise
	Call, // of vm_queue_microtask: a function, its arguments in an array or undefined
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

// https://262.ecma-international.org/11.0/#sec-performpromisethen
@(private="file")
then_add :: proc "contextless" (vm: ^VM, p: ^Promise, on_fulfilled, on_rejected: Value) -> (derived: ^Promise, ok: bool) {
	derived = promise_new(vm, p.proto)
	(derived != nil) or_return
	fulfilled := on_fulfilled if is_callable(on_fulfilled) else UNDEFINED
	rejected := on_rejected if is_callable(on_rejected) else UNDEFINED
	return derived, promise_wait(vm, p, fulfilled, rejected, derived)
}

// What happens once it is decided: one of the functions is called, or none if that is undefined, and `derived` gets the
// result. A Coroutine in place of that goes on instead.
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
	derived := then_add(vm, p, arg(args, 0), arg(args, 1)) or_return
	return object_value(derived), true
}

@(private="file")
then_call :: proc "contextless" (vm: ^VM, this, on_fulfilled, on_rejected: Value) -> (result: Value, ok: bool) {
	then := get_name(vm, this, .Then) or_return
	return call(vm, then, this, on_fulfilled, on_rejected)
}

@(private="file")
promise_catch :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return then_call(vm, this, UNDEFINED, arg(args, 0))
}

// https://262.ecma-international.org/11.0/#sec-promise.prototype.finally
@(private="file")
promise_finally :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	f := arg(args, 0)
	if !is_callable(f) {
		return then_call(vm, this, f, f)
	}
	on_fulfilled := native_with(vm, finally_call, 1, f, FALSE) or_return
	on_rejected := native_with(vm, finally_call, 1, f, TRUE) or_return
	return then_call(vm, this, on_fulfilled, on_rejected)
}

// Calls the function, waits for what it returns, and goes on with what was there before.
@(private="file")
finally_call :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	f, throws := vm.callee.data[0], vm.callee.data[1]
	v := call(vm, f, UNDEFINED) or_return
	p := promise_from(vm, v) or_return
	same := native_with(vm, same_again, 0, arg(args, 0), throws) or_return
	return then_call(vm, object_value(p), same, UNDEFINED)
}

@(private="file")
same_again :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := vm.callee.data[0]
	return v, vm.callee.data[1] != TRUE || throw(vm, v)
}

// https://262.ecma-international.org/11.0/#sec-promise-resolve, where a class made from Promise gets its own back as well
@(private)
promise_from :: proc "contextless" (vm: ^VM, v: Value, class := UNDEFINED) -> (p: ^Promise, ok: bool) {
	if known, is_one := as_promise(v); is_one {
		constructor := get_name(vm, v, .Constructor) or_return
		if constructor == vm.names[.Promise_Class] || class != UNDEFINED && constructor == class {
			return known, true
		}
	}
	p = promise_new(vm)
	(p != nil) or_return
	return p, promise_resolve(vm, p, v)
}

@(private="file")
promise_resolve_static :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := promise_from(vm, arg(args, 0), this) or_return
	return object_value(p), true
}

@(private="file")
promise_reject_static :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := promise_new(vm)
	(p != nil) or_return
	return object_value(p), settle(vm, p, .Rejected, arg(args, 0))
}

// -- Several at once --
// https://262.ecma-international.org/11.0/#sec-promise.all
// https://262.ecma-international.org/11.0/#sec-promise.allsettled
// https://262.ecma-international.org/11.0/#sec-promise.race
// https://262.ecma-international.org/12.0/#sec-promise.any

@(private="file")
Several :: enum i32 {
	All,
	All_Settled,
	Any,
	Race,
}

// What the functions for the items of one call share is in an array: what decides at the end, the values, and how many are
// missing. For `any` that are the errors, and the end is that all of them failed.
@(private="file")
several :: proc "contextless" (vm: ^VM, class, from: Value, how: Several) -> (result: Value, ok: bool) {
	p := promise_new(vm)
	(p != nil) or_return
	if !several_begin(vm, p, class, from, how) {
		error := exception_take(vm) or_return
		promise_reject(vm, p, error) or_return
	}
	return object_value(p), true
}


@(private="file")
several_begin :: proc "contextless" (vm: ^VM, p: ^Promise, class, from: Value, how: Several) -> bool {
	resolve, reject := deciders_new(vm, p) or_return
	values := array_new(vm)
	(values != nil) or_return
	shared := array_of(vm, reject if how == .Any else resolve, object_value(values), int_value(1), bool_value(how == .Any))
	(shared != nil) or_return
	// https://262.ecma-international.org/12.0/#sec-getpromiseresolve: a script can have a `resolve` of its own.
	class := class if is_object(class) else vm.names[.Promise_Class]
	turn := get_name(vm, class, .Resolve) or_return
	callable_check(vm, turn) or_return
	iterator, next := iterator_open(vm, from) or_return
	mark := vm.temps_count
	for index := i32(0); index < max(i32); index += 1 {
		vm.temps_count = mark
		item, done := iterator_next(vm, iterator, next) or_return
		if done {
			break
		}
		if !several_add(vm, shared, class, turn, item, how, index, resolve, reject) {
			iterator_close(vm, iterator, true)
			return false
		}
	}
	return how == .Race || several_count(vm, shared)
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
		e := object_new(vm, Object, .Error, vm.protos[.Aggregate_Error])
		(e != nil) or_return
		s := string_static(vm, "All promises were rejected")
		(s != nil) or_return
		(entry_add(vm, e, vm.names[.Message], string_value(s), HIDDEN) != nil) or_return
		(entry_add(vm, e, key_of(vm, "errors") or_return, v, HIDDEN) != nil) or_return
		v = object_value(e)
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
	p := promise_new(vm)
	(p != nil) or_return
	resolve, reject := deciders_new(vm, p) or_return
	o := plain_new(vm)
	(o != nil) or_return
	(entry_add(vm, o, key_of(vm, "promise") or_return, object_value(p), PLAIN) != nil) or_return
	(entry_add(vm, o, vm.names[.Resolve], resolve, PLAIN) != nil) or_return
	return object_value(o), entry_add(vm, o, key_of(vm, "reject") or_return, reject, PLAIN) != nil
}

// https://262.ecma-international.org/16.0/#sec-promise.try
@(private="file")
promise_try :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := promise_new(vm)
	(p != nil) or_return
	v, called := call(vm, arg(args, 0), UNDEFINED, ..args[min(len(args), 1):])
	if !called {
		error := exception_take(vm) or_return
		return object_value(p), promise_reject(vm, p, error)
	}
	return object_value(p), promise_resolve(vm, p, v)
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
promise_race :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return several(vm, this, arg(args, 0), .Race)
}

// -- Jobs --

// Until there are none, or one ends the script, which can only be for lack of fuel, stack or memory
@(private)
jobs_run :: proc "contextless" (vm: ^VM) -> bool {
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
		burn(vm, 1) or_return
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
	derived, is_promise := as_promise(c)
	if !is_promise {
		return async_resume(vm, (^Coroutine)(as_object(c)), job == .Fulfilled, b)
	}
	if a == UNDEFINED { // nothing was said for this case, so it goes on to the next one
		if job == .Rejected {
			return settle(vm, derived, .Rejected, b)
		}
		return promise_resolve(vm, derived, b)
	}
	v, ok := call(vm, a, UNDEFINED, b)
	if !ok {
		error := exception_take(vm) or_return
		return settle(vm, derived, .Rejected, error)
	}
	return promise_resolve(vm, derived, v)
}
