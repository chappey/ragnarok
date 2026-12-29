#+vet !unused-procedures
package js

import "lib:math"

/*
Atomics: https://262.ecma-international.org/17.0/#sec-atomics-object

There is one thread, so what one of these does is never seen half done, and plain reads and writes are enough. Whatever runs
a script, such as the valueOf of an argument, comes before the item is looked at, and then it is looked at again.

`wait` holds up the whole program, so it is up to the host. `waitAsync` holds up nothing: it notes who waits in `VM.waiters`,
until `notify` or the time ends it.
*/

@(private="file", rodata)
ATOMICS_METHODS := [?]Method {
	{"add", atomics_add, 3},
	{"and", atomics_and, 3},
	{"compareExchange", atomics_compare_exchange, 4},
	{"exchange", atomics_exchange, 3},
	{"isLockFree", atomics_is_lock_free, 1},
	{"load", atomics_load, 2},
	{"notify", atomics_notify, 3},
	{"or", atomics_or, 3},
	{"pause", atomics_pause, 0},
	{"store", atomics_store, 3},
	{"sub", atomics_sub, 3},
	{"wait", atomics_wait, 4},
	{"waitAsync", atomics_wait_async, 4},
	{"xor", atomics_xor, 3},
}

@(private)
atomics_make :: proc "contextless" (vm: ^VM) -> (made: Value, ok: bool) {
	o := plain_new(vm)
	(o != nil) or_return
	tag_add(vm, o, "Atomics") or_return
	return object_value(o), methods_add(vm, o, ATOMICS_METHODS[:])
}

// The array and the place in it that the first two arguments say. Another argument that is converted after this can make
// the buffer smaller: `atomic_check`.
// https://262.ecma-international.org/17.0/#sec-validateintegertypedarray
// https://262.ecma-international.org/17.0/#sec-validateatomicaccess
@(private="file")
atomic_at :: proc "contextless" (vm: ^VM, args: []Value, is_waiting := false, is_shared := false, is_written := false) -> (v: ^View, index: int, ok: bool) {
	count: int
	v, count = view_check(vm, arg(args, 0), is_written) or_return
	fits: bool
	switch v.item {
	case .Int32, .Big_Int64: fits = true
	case .Int8, .Uint8, .Int16, .Uint16, .Uint32, .Big_Uint64: fits = !is_waiting
	case .Uint8_Clamped, .Float16, .Float32, .Float64:
	}
	if !fits {
		return nil, 0, throw_type(vm, "The typed array is not an Int32Array or a BigInt64Array" if is_waiting else "The typed array does not have whole numbers")
	}
	if is_shared && !v.buffer.is_shared {
		return nil, 0, throw_type(vm, "The typed array does not show a SharedArrayBuffer")
	}
	index = to_size(vm, arg(args, 1), "atomic access index") or_return
	return v, index, index < count || throw_range(vm, "Invalid atomic access index")
}

// https://262.ecma-international.org/17.0/#sec-revalidateatomicaccess
@(private="file")
atomic_check :: proc "contextless" (vm: ^VM, v: ^View, index: int) -> bool {
	count, is_there := view_count(v)
	if !is_there {
		return throw_type(vm, "The typed array is outside the bounds of its buffer")
	}
	return index < count || throw_range(vm, "Invalid atomic access index")
}

// An item that is there
@(private="file")
item_get :: proc "contextless" (vm: ^VM, v: ^View, index: int) -> (value: Value, ok: bool) {
	value, _ = view_load(vm, v, index)
	return value, vm.error == .None
}

// What a script gives for an item, for `item_write`, and that value converted. This can run a script.
@(private="file")
atomic_read :: proc "contextless" (vm: ^VM, v: ^View, value: Value) -> (bits: u64, converted: Value, ok: bool) {
	if is_big_item(v.item) {
		converted = to_big(vm, value) or_return
		return big_low(as_big(converted)), converted, true
	}
	number := to_whole(vm, value) or_return
	return transmute(u64)number, number_value(number), true
}

// Never -0
// https://262.ecma-international.org/17.0/#sec-tointegerorinfinity
@(private="file")
to_whole :: proc "contextless" (vm: ^VM, v: Value) -> (number: f64, ok: bool) {
	number = to_number(vm, v) or_return
	return math.trunc(number) if abs(number) >= 1 else 0, true // NaN is neither
}

// -- Reading and writing --

@(private="file")
Atomic_Op :: enum u8 {
	Add,
	And,
	Exchange,
	Or,
	Sub,
	Xor,
}

// https://262.ecma-international.org/17.0/#sec-atomicreadmodifywrite
@(private="file")
atomic_change :: proc "contextless" (vm: ^VM, args: []Value, op: Atomic_Op) -> (result: Value, ok: bool) {
	v, index := atomic_at(vm, args, is_written = true) or_return
	b, _ := atomic_read(vm, v, arg(args, 2)) or_return
	atomic_check(vm, v, index) or_return
	result = item_get(vm, v, index) or_return
	a, _ := view_get(v, index)
	is_big := is_big_item(v.item)
	if !is_big {
		a, b = whole_bits(a), whole_bits(b)
	}
	switch op { // The item takes the lowest bits of what comes out.
	case .Add:      a += b
	case .And:      a &= b
	case .Exchange: a = b
	case .Or:       a |= b
	case .Sub:      a -= b
	case .Xor:      a ~= b
	}
	view_put(v, index, a if is_big else transmute(u64)f64(u32(a & 0xFFFF_FFFF)))
	return result, true
}

// The lowest 32 bits of a whole number
@(private="file")
whole_bits :: proc "contextless" (bits: u64) -> u64 {
	return u64(u32(wrap_i32(transmute(f64)bits)))
}

// https://262.ecma-international.org/17.0/#sec-atomics.add
@(private="file")
atomics_add :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return atomic_change(vm, args, .Add)
}

// https://262.ecma-international.org/17.0/#sec-atomics.and
@(private="file")
atomics_and :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return atomic_change(vm, args, .And)
}

// https://262.ecma-international.org/17.0/#sec-atomics.exchange
@(private="file")
atomics_exchange :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return atomic_change(vm, args, .Exchange)
}

// https://262.ecma-international.org/17.0/#sec-atomics.or
@(private="file")
atomics_or :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return atomic_change(vm, args, .Or)
}

// https://262.ecma-international.org/17.0/#sec-atomics.sub
@(private="file")
atomics_sub :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return atomic_change(vm, args, .Sub)
}

// https://262.ecma-international.org/17.0/#sec-atomics.xor
@(private="file")
atomics_xor :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return atomic_change(vm, args, .Xor)
}

// https://262.ecma-international.org/17.0/#sec-atomics.compareexchange
@(private="file")
atomics_compare_exchange :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v, index := atomic_at(vm, args, is_written = true) or_return
	expected, _ := atomic_read(vm, v, arg(args, 2)) or_return
	replacement, _ := atomic_read(vm, v, arg(args, 3)) or_return
	atomic_check(vm, v, index) or_return
	result = item_get(vm, v, index) or_return
	bytes: [8]u8 // what is expected, as an item of that sort would have it
	item_write(&bytes, v.item, expected)
	if there, _ := view_get(v, index); item_read(&bytes, v.item) == there {
		view_put(v, index, replacement)
	}
	return result, true
}

// https://262.ecma-international.org/17.0/#sec-atomics.load
@(private="file")
atomics_load :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v, index := atomic_at(vm, args) or_return
	atomic_check(vm, v, index) or_return
	return item_get(vm, v, index)
}

// https://262.ecma-international.org/17.0/#sec-atomics.store
@(private="file")
atomics_store :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v, index := atomic_at(vm, args, is_written = true) or_return
	bits: u64
	bits, result = atomic_read(vm, v, arg(args, 2)) or_return
	atomic_check(vm, v, index) or_return
	view_put(v, index, bits)
	return result, true
}

// https://262.ecma-international.org/17.0/#sec-atomics.islockfree
@(private="file")
atomics_is_lock_free :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	size := to_whole(vm, arg(args, 0)) or_return
	return bool_value(size == 1 || size == 2 || size == 4 || size == 8), true
}

// A hint for the processor in a loop that waits for another thread, and there is none.
// https://tc39.es/proposal-atomics-microwait/#Atomics.pause
@(private="file")
atomics_pause :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if n := arg(args, 0); n != UNDEFINED && !is_whole(n) {
		return UNDEFINED, throw_type(vm, "The number of rounds must be a whole number")
	}
	return UNDEFINED, true
}

// -- Waiting --

/*
Each waiter takes these places in `VM.waiters`, in the order in which they came. The buffer cannot lose its bytes, so those
say which item it waits for, also if a clone of the buffer has them too.
https://262.ecma-international.org/17.0/#sec-waiter-record
*/
@(private="file")
Waiter :: enum u8 {
	Buffer,
	Offset, // of the item, in bytes
	Promise,
	Deadline, // in the time of `VM.clock`, or infinity
}

@(private="file") WAITER_SIZE :: len(Waiter)

// Ends the wait of those for this item, or else of those whose time is over. No script runs in it.
// https://262.ecma-international.org/17.0/#sec-removewaiters
// https://262.ecma-international.org/17.0/#sec-notifywaiter
@(private="file")
waiters_end :: proc "contextless" (vm: ^VM, bytes: rawptr, offset: Value, most, now: f64) -> (ended: int, ok: bool) {
	list := vm.waiters
	if list == nil || list.count == 0 {
		return 0, true
	}
	burn(vm, int(list.count) / WAITER_SIZE) or_return
	text := string_static(vm, "ok" if bytes != nil else "timed-out")
	(text != nil) or_return
	ok = true
	mark := vm.temps_count
	stay := 0
	for at := 0; at < int(list.count); at += WAITER_SIZE {
		w := (^[Waiter]Value)(&list.items[at])^
		is_meant := as_number(w[.Deadline]) <= now
		if bytes != nil {
			is_meant = f64(ended) < most && (^Buffer)(as_object(w[.Buffer])).bytes == bytes && w[.Offset] == offset
		}
		if is_meant && ok {
			vm.temps_count = mark
			ok = promise_resolve(vm, (^Promise)(as_object(keep(vm, w[.Promise]))), string_value(text))
			ended += 1
			continue
		}
		(^[Waiter]Value)(&list.items[stay])^ = w
		stay += WAITER_SIZE
	}
	list.count, list.length = u32(stay), u32(stay)
	return ended, ok
}

// Before the jobs that wait
@(private)
waiters_expire :: proc "contextless" (vm: ^VM) -> bool {
	if vm.waiters == nil || vm.waiters.count == 0 {
		return true
	}
	_, ok := waiters_end(vm, nil, UNDEFINED, 0, clock_now(vm))
	return ok
}

// When the first wait of Atomics.waitAsync is over, in the time of `VM.clock`. A host asks for it once a script is through,
// and calls `vm_drain_microtasks` at that time, which ends the wait.
vm_wait_next :: proc "contextless" (vm: ^VM) -> (time: f64, has: bool) {
	if vm.waiters == nil {
		return
	}
	time = math.INF
	for at := int(Waiter.Deadline); at < int(vm.waiters.count); at += WAITER_SIZE {
		time = min(time, as_number(vm.waiters.items[at]))
	}
	return time, time < math.INF
}

@(private="file")
clock_now :: proc "contextless" (vm: ^VM) -> f64 {
	return f64(vm.clock(vm.clock_user_ptr)) if vm.clock != nil else 0
}

// https://262.ecma-international.org/17.0/#sec-atomics.notify
@(private="file")
atomics_notify :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v, index := atomic_at(vm, args, is_waiting = true) or_return
	most := math.INF
	if arg(args, 2) != UNDEFINED {
		most = max(to_whole(vm, args[2]) or_return, 0)
	}
	if !v.buffer.is_shared {
		return int_value(0), true
	}
	ended := waiters_end(vm, v.buffer.bytes, item_offset(v, index), most, 0) or_return
	return count_value(ended), true
}

@(private="file")
item_offset :: proc "contextless" (v: ^View, index: int) -> Value {
	return count_value(int(v.offset) + index << ITEM_SHIFTS[v.item])
}

// The steps that both have: whether the item is what the script says, and how long it wants to wait
// https://262.ecma-international.org/17.0/#sec-dowait
@(private="file")
wait_begin :: proc "contextless" (vm: ^VM, args: []Value, can_wait: bool) -> (v: ^View, index: int, is_equal: bool, timeout: f64, ok: bool) {
	v, index = atomic_at(vm, args, is_waiting = true, is_shared = true) or_return
	expected: u64 // as `item_read` gives it
	if is_big_item(v.item) {
		big := to_big(vm, arg(args, 2)) or_return
		expected = big_low(as_big(big))
	} else {
		expected = transmute(u64)f64(wrap_i32(to_number(vm, arg(args, 2)) or_return))
	}
	timeout = to_number(vm, arg(args, 3)) or_return
	timeout = max(timeout, 0) if timeout == timeout else math.INF
	if !can_wait {
		throw_type(vm, "Atomics.wait cannot be called here, as nothing else could go on")
		return
	}
	there, _ := view_get(v, index)
	return v, index, there == expected, timeout, true
}

// https://262.ecma-international.org/17.0/#sec-atomics.wait
@(private="file")
atomics_wait :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, _, is_equal, timeout := wait_begin(vm, args, vm.on_wait != nil) or_return
	if is_equal && timeout > 0 && (timeout == math.INF || !vm.on_wait(vm.wait_user_ptr, timeout)) {
		return UNDEFINED, abort(vm, .Timeout) // Nobody is there to notify it, so it would never end.
	}
	s := string_static(vm, "timed-out" if is_equal else "not-equal")
	return string_value(s), s != nil
}

// https://262.ecma-international.org/17.0/#sec-atomics.waitasync
@(private="file")
atomics_wait_async :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v, index, is_equal, timeout := wait_begin(vm, args, true) or_return
	o := plain_new(vm)
	(o != nil) or_return
	is_waiting := is_equal && timeout > 0
	value: Value
	if is_waiting {
		p := promise_new(vm)
		(p != nil) or_return
		value = object_value(p)
		if vm.waiters == nil {
			vm.waiters = array_new(vm)
			(vm.waiters != nil) or_return
		}
		w := [Waiter]Value {
			.Buffer = object_value(v.buffer), .Offset = item_offset(v, index), .Promise = value, .Deadline = number_value(clock_now(vm) + timeout),
		}
		array_push_all(vm, vm.waiters, w[.Buffer], w[.Offset], w[.Promise], w[.Deadline]) or_return
	} else {
		s := string_static(vm, "timed-out" if is_equal else "not-equal")
		(s != nil) or_return
		value = string_value(s)
	}
	value_add(vm, o, "async", bool_value(is_waiting), PLAIN) or_return
	return object_value(o), value_add(vm, o, "value", value, PLAIN)
}