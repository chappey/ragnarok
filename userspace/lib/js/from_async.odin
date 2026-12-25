#+vet !unused-procedures
package js

/*
Array.fromAsync: https://262.ecma-international.org/17.0/#sec-array.fromasync

The specification has it as an async function. Here it is a native that notes how far it is in a From_Async, and waits for a
promise with that in place of the next promise, as an async function does with its Coroutine. Each value that it waits for
is one job, so nothing goes deeper however many there are.
*/
From_Async :: struct {
	using object:   Object,
	promise:        ^Promise, // for the result
	made:           ^Object, // the result
	source:         Value, // something with a length, if there is no iterator
	iterator, next: Value, // or UNDEFINED
	function, this: Value, // or UNDEFINED, which maps nothing
	reason:         Value, // Closing: what was thrown before
	index, length:  int,
	is_plain:       bool, // `made` is an array that no script has seen
	waits_for:      From_Async_Stage,
}

@(private="file")
From_Async_Stage :: enum u8 {
	Item, // of `source`, or what `next` gave
	Mapped, // what the function gave
	Closing, // what `return` of the iterator gave
}

@(private)
array_from_async :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := object_new(vm, From_Async, .From_Async, nil)
	(s != nil) or_return
	s.promise = promise_new(vm)
	(s.promise != nil) or_return
	if !from_async_begin(vm, s, this, args) || !from_async_next(vm, s) {
		from_async_reject(vm, s) or_return
	}
	return object_value(s.promise), true
}

@(private="file")
from_async_begin :: proc "contextless" (vm: ^VM, s: ^From_Async, class: Value, args: []Value) -> bool {
	from := arg(args, 0)
	if arg(args, 1) != UNDEFINED {
		callable_check(vm, args[1]) or_return
		s.function, s.this = args[1], arg(args, 2)
	}
	class := class if is_constructor(class) else UNDEFINED
	made: Made
	if method := method_of(vm, from, vm.names[.Async_Iterator]) or_return; method != UNDEFINED {
		s.iterator = call(vm, method, from) or_return
		if !is_object(s.iterator) {
			return throw_type(vm, "Result of the Symbol.asyncIterator method is not an object")
		}
		s.next = get_name(vm, s.iterator, .Next) or_return
		made = array_by(vm, class, nil, 0) or_return
	} else if method = method_of(vm, from, vm.names[.Iterator]) or_return; method != UNDEFINED {
		iterator, next := iterator_open(vm, from, method) or_return
		s.iterator, s.next = async_from_sync(vm, iterator, next) or_return
		made = array_by(vm, class, nil, 0) or_return
	} else {
		s.source = object_value(to_object(vm, from) or_return)
		s.length = length_of(vm, s.source) or_return
		made = array_by(vm, class, {count_value(s.length)}, s.length) or_return
	}
	s.made, s.is_plain = made.o, made.is_plain
	return true
}

// Something was thrown, and that is what the promise gets. False if no script may see it.
@(private="file")
from_async_reject :: proc "contextless" (vm: ^VM, s: ^From_Async) -> bool {
	error := exception_take(vm) or_return
	return promise_reject(vm, s.promise, error)
}

@(private="file")
from_async_wait :: proc "contextless" (vm: ^VM, s: ^From_Async, value: Value, stage: From_Async_Stage) -> bool {
	p := promise_from(vm, value) or_return
	s.waits_for = stage
	return promise_wait(vm, p, UNDEFINED, UNDEFINED, s)
}

// Asks for the next value, or is through.
@(private="file")
from_async_next :: proc "contextless" (vm: ^VM, s: ^From_Async) -> bool {
	value: Value
	if s.iterator != UNDEFINED {
		value = call(vm, s.next, s.iterator) or_return
	} else {
		if s.index == s.length {
			return from_async_end(vm, s)
		}
		value = get_index(vm, s.source, s.index) or_return
	}
	return from_async_wait(vm, s, value, .Item)
}

@(private="file")
from_async_end :: proc "contextless" (vm: ^VM, s: ^From_Async) -> bool {
	length_set(vm, s.made, s.index) or_return
	return promise_resolve(vm, s.promise, object_value(s.made))
}

// What it waited for is decided. Only something that no script can catch gives false.
@(private)
from_async_resume :: proc "contextless" (vm: ^VM, s: ^From_Async, is_fulfilled: bool, value: Value) -> bool {
	value := value
	switch s.waits_for {
	case .Item:
		if !is_fulfilled {
			return promise_reject(vm, s.promise, value)
		}
		done, ok: bool
		value, done, ok = from_async_item(vm, s, value)
		if !ok || done {
			return ok && from_async_end(vm, s) || from_async_reject(vm, s)
		}
		if s.function != UNDEFINED {
			mapped, called := call(vm, s.function, s.this, value, count_value(s.index))
			return called && from_async_wait(vm, s, mapped, .Mapped) || from_async_fail(vm, s)
		}
	case .Mapped:
		if !is_fulfilled {
			throw(vm, value)
			return from_async_fail(vm, s)
		}
	case .Closing: // Whatever came of that, the first error counts.
		return promise_reject(vm, s.promise, s.reason)
	}
	if !item_define(vm, {s.made, s.is_plain}, s.index, value) {
		return from_async_fail(vm, s)
	}
	s.index += 1
	return from_async_next(vm, s) || from_async_reject(vm, s)
}
// The value in what `next` gave, or the value itself if there is no iterator
@(private="file")
from_async_item :: proc "contextless" (vm: ^VM, s: ^From_Async, value: Value) -> (item: Value, done: bool, ok: bool) {
	if s.iterator == UNDEFINED {
		return value, false, true
	}
	return result_read(vm, value)
}

// The function has thrown, or the array does not take the value, so the iterator is closed first.
// https://262.ecma-international.org/17.0/#sec-asynciteratorclose
@(private="file")
from_async_fail :: proc "contextless" (vm: ^VM, s: ^From_Async) -> bool {
	if s.iterator == UNDEFINED {
		return from_async_reject(vm, s)
	}
	s.reason = exception_take(vm) or_return
	if from_async_close(vm, s) {
		return true
	}
	exception_take(vm) or_return
	return promise_reject(vm, s.promise, s.reason)
}

@(private="file")
from_async_close :: proc "contextless" (vm: ^VM, s: ^From_Async) -> bool {
	method := method_of(vm, s.iterator, vm.names[.Return]) or_return
	if method == UNDEFINED {
		return promise_reject(vm, s.promise, s.reason)
	}
	result := call(vm, method, s.iterator) or_return
	return from_async_wait(vm, s, result, .Closing)
}
