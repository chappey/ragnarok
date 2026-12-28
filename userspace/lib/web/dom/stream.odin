package dom

import "lib:web/js"

/*
Streams that a script reads piece by piece: ReadableStream, its reader and its controller, and the two strategies for queues.
https://streams.spec.whatwg.org/#rs

The procedures are the abstract operations of the specification, in its order, as scripts can tell when each promise is
decided. What the specification calls an algorithm is one of `Source` here, and what follows on a promise is one of `After`,
since a native can only hold on to values.

Left out: byte streams (`type: 'bytes'`), and streams in messages.
*/

// The slots of the records
@(private)
RS_STATE, RS_DISTURBED, RS_ERROR, RS_READER, RS_CONTROLLER :: 0, 1, 2, 3, 4 // of a ReadableStream
@(private)
RC_STREAM, RC_QUEUE, RC_TOTAL, RC_MOST, RC_SIZE, RC_FLAGS, RC_SOURCE, RC_OBJECT, RC_PULL, RC_CANCEL :: 0, 1, 2, 3, 4, 5, 6, 7, 8, 9 // of its controller
@(private)
RR_STREAM, RR_CLOSED, RR_REQUESTS :: 0, 1, 2 // of a reader
@(private)
RI_READER, RI_ONGOING, RI_KEEPS, RI_ENDED :: 0, 1, 2, 3 // of what `for await` goes through
@(private)
T_STREAM, T_READER, T_READING, T_AGAIN, T_LEFT, T_REASON, T_BRANCH, T_PROMISE, T_CLONES :: 0, 1, 2, 3, 4, 6, 8, 10, 11 // of a tee: from T_LEFT to T_BRANCH there are two of each

@(private)
Stream_State :: enum i32 {
	Open, // "readable" or "writable"
	Erroring, // only of a WritableStream
	Closed,
	Errored,
}

@(private)
Stream_Flag :: enum i32 {
	Started,
	Closing, // it was asked to, and does once the queue is empty
	Pulling,
	Pull_Again,
}
@(private)
Stream_Flags :: bit_set[Stream_Flag; i32]

// Where the chunks of a stream come from. What it needs is in RC_OBJECT, RC_PULL and RC_CANCEL.
@(private)
Source :: enum i32 {
	None, // from the program, which has put them there
	Script, // the object that a script gave, and two functions or UNDEFINED
	Tee, // the record of it, and which branch this is
	Iterable, // an iterator and its `next`
	Transform, // a TransformStream
	Answer, // a server, by way of the program: the serial of what was asked. See answer_more
}

// Who waits for a chunk. https://streams.spec.whatwg.org/#read-request
@(private)
Read :: enum i32 {
	Promise, // of `read`
	Iterator, // a promise and the iterator
	Tee, // the record of it
	Pipe, // the same
	All, // the list of body_collect
}

@(private)
Read_Event :: enum {
	Chunk,
	Close,
	Error,
}

// What goes on once a promise is decided, or in a microtask
@(private)
After :: enum i32 {
	Settle_Empty, // a promise that gets no value, or the error
	Readable_Started, // a controller
	Readable_Pulled, // the same
	Iterator_Next, // the iterator, and the promise for what comes out
	Iterator_Return, // these two and a value
	Iterator_Read, // the iterator and the promise
	Iterator_Returned, // a promise and a value
	Tee_Chunk, // the record
	Tee_Failed, // the same
	Iterable_Next, // a controller and a promise
	Iterable_Closed, // a promise
	Writable_Started, // a controller
	Writable_Aborted, // a stream, and the promise of `abort`
	Sink_Written, // a controller
	Sink_Closed, // a stream
	Pipe_Turn, // the record
	Pipe_Chunk, // the same
	Pipe_Act, // the same
	Pipe_Acted, // the same
	Transform_Free, // the TransformStream, a chunk and the promise for when it is written
	Transformed, // the TransformStream and that promise
	Transform_Aborted, // the TransformStream and the reason
	Transform_Cancelled, // the same
	Transform_Flushed, // the TransformStream
	Body_More, // the list of body_collect
}

// -- Promises --

@(private)
promise_in :: #force_inline proc "contextless" (v: Value) -> ^js.Promise {
	return (^js.Promise)(js.as_object(v))
}

@(private)
pending :: proc "contextless" (vm: ^VM) -> (p: Value, ok: bool) {
	made := js.promise_pending(vm)
	return js.object_value(made), made != nil
}

@(private)
resolved :: proc "contextless" (vm: ^VM, value := js.UNDEFINED) -> (p: Value, ok: bool) {
	js.keep(vm, value)
	p = pending(vm) or_return
	return p, js.promise_resolve(vm, promise_in(p), value)
}

// `is_handled`: nobody is told of it if nothing waits for it
@(private)
rejected :: proc "contextless" (vm: ^VM, error: Value, is_handled := false) -> (p: Value, ok: bool) {
	js.keep(vm, error)
	p = pending(vm) or_return
	promise_in(p).is_handled = is_handled
	return p, js.promise_reject(vm, promise_in(p), error)
}

// What a method that returns a promise returns: the promise, or one that has failed with what was thrown
@(private)
returned :: proc "contextless" (vm: ^VM, p: Value, ok: bool) -> (result: Value, fine: bool) {
	if ok {
		return p, true
	}
	error := js.exception_take(vm) or_return
	return rejected(vm, error)
}

@(private)
type_error :: proc "contextless" (vm: ^VM, message: string) -> (error: Value, ok: bool) {
	js.throw_type(vm, message)
	return js.exception_take(vm)
}

// Calls a function of a script, or none, for a promise of what it returns or throws.
// https://webidl.spec.whatwg.org/#invoke-a-callback-function
@(private)
call_async :: proc "contextless" (vm: ^VM, f, this: Value, args: ..Value) -> (p: Value, ok: bool) {
	if f == js.UNDEFINED {
		return resolved(vm)
	}
	js.keep(vm, f)
	js.keep(vm, this)
	result, called := js.call(vm, f, this, ..args)
	if !called {
		return returned(vm, js.UNDEFINED, false)
	}
	return resolved(vm, result)
}

@(private)
after_make :: proc "contextless" (d: ^Dom, what: After, target: Value) -> (f: Value, ok: bool) {
	return js.native_with(&d.vm, after_run, 2, js.int_value(i32(what)), target)
}

@(private)
after :: proc "contextless" (d: ^Dom, p: Value, what: After, target: Value) -> bool {
	f := after_make(d, what, target) or_return
	return js.vm_promise_wait(&d.vm, promise_in(p), f)
}

// The same with two or three things in a list
@(private)
after_list :: proc "contextless" (d: ^Dom, p: Value, what: After, targets: ..Value) -> bool {
	list := js.array_of(&d.vm, ..targets)
	(list != nil) or_return
	return after(d, p, what, js.object_value(list))
}

@(private)
after_run :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	what, target := After(js.as_int(vm.callee.data[0])), vm.callee.data[1]
	v, fine := args[0], args[1] == js.TRUE
	h, _ := js.as_host(target)
	list: []Value
	if js.is_array(target) {
		a := (^js.Array)(js.as_object(target))
		list = a.items[:a.count]
	}
	switch what {
	case .Settle_Empty:
		if fine {
			return js.UNDEFINED, js.promise_resolve(vm, promise_in(target), js.UNDEFINED)
		}
		return js.UNDEFINED, js.promise_reject(vm, promise_in(target), v)
	case .Readable_Started:
		if !fine {
			return js.UNDEFINED, source_error(d, h, v)
		}
		flag_set(h, .Started, true)
		return js.UNDEFINED, source_pull_if_needed(d, h)
	case .Readable_Pulled:
		if !fine {
			return js.UNDEFINED, source_error(d, h, v)
		}
		flag_set(h, .Pulling, false)
		if flag(h, .Pull_Again) {
			flag_set(h, .Pull_Again, false)
			return js.UNDEFINED, source_pull_if_needed(d, h)
		}
	case .Iterator_Next, .Iterator_Return:
		h, _ = js.as_host(list[0])
		p := iterator_step(d, h) or_return if what == .Iterator_Next else iterator_end(d, h, list[2]) or_return
		return js.UNDEFINED, js.promise_resolve(vm, promise_in(list[1]), p)
	case .Iterator_Read:
		h, _ = js.as_host(list[0])
		slot(h, RI_ONGOING)^ = js.UNDEFINED
		if !fine {
			slot(h, RI_ENDED)^ = js.TRUE
			return js.UNDEFINED, js.promise_reject(vm, promise_in(list[1]), v)
		}
		one := js.iterator_result(vm, v, slot(h, RI_ENDED)^ == js.TRUE) or_return
		return js.UNDEFINED, js.promise_resolve(vm, promise_in(list[1]), one)
	case .Iterator_Returned:
		if !fine {
			return js.UNDEFINED, js.promise_reject(vm, promise_in(list[0]), v)
		}
		one := js.iterator_result(vm, list[1], true) or_return
		return js.UNDEFINED, js.promise_resolve(vm, promise_in(list[0]), one)
	case .Tee_Chunk:  return js.UNDEFINED, tee_chunk(d, h, v)
	case .Tee_Failed: return js.UNDEFINED, fine || tee_failed(d, h, v)
	case .Iterable_Next:
		h, _ = js.as_host(list[0])
		if !iterable_take(d, h, v, fine) {
			error := js.exception_take(vm) or_return
			source_error(d, h, error) or_return
		}
		return js.UNDEFINED, js.promise_resolve(vm, promise_in(list[1]), js.UNDEFINED)
	case .Iterable_Closed:
		error := v
		if fine {
			if js.is_object(v) {
				return js.UNDEFINED, js.promise_resolve(vm, promise_in(target), js.UNDEFINED)
			}
			error = type_error(vm, "The iterator did not return an object") or_return
		}
		return js.UNDEFINED, js.promise_reject(vm, promise_in(target), error)
	case .Writable_Started:
		flag_set(h, .Started, true)
		return js.UNDEFINED, sink_advance(d, h) if fine else writable_fail(d, host_at(h, RC_STREAM), v)
	case .Writable_Aborted:
		h, _ = js.as_host(list[0])
		if fine {
			js.promise_resolve(vm, promise_in(list[1]), js.UNDEFINED) or_return
		} else {
			js.promise_reject(vm, promise_in(list[1]), v) or_return
		}
		return js.UNDEFINED, writable_reject_close(d, h)
	case .Sink_Written: return js.UNDEFINED, sink_written(d, h, v, fine)
	case .Sink_Closed:  return js.UNDEFINED, sink_closed(d, h, v, fine)
	case .Pipe_Turn:    return js.UNDEFINED, pipe_turn(d, h)
	case .Pipe_Chunk:   return js.UNDEFINED, pipe_write(d, h, v)
	case .Pipe_Act:     return js.UNDEFINED, pipe_act(d, h)
	case .Pipe_Acted:   return js.UNDEFINED, pipe_acted(d, h, v, fine)
	case .Transform_Free:
		h, _ = js.as_host(list[0])
		return js.UNDEFINED, transform_free(d, h, list[1], list[2])
	case .Transformed:
		h, _ = js.as_host(list[0])
		if fine {
			return js.UNDEFINED, js.promise_resolve(vm, promise_in(list[1]), js.UNDEFINED)
		}
		transform_error(d, h, v) or_return
		return js.UNDEFINED, js.promise_reject(vm, promise_in(list[1]), v)
	case .Transform_Aborted, .Transform_Cancelled:
		h, _ = js.as_host(list[0])
		return js.UNDEFINED, transform_end(d, h, what, v, fine, list[1])
	case .Transform_Flushed: return js.UNDEFINED, transform_end(d, h, what, v, fine)
	case .Body_More:
		h, _ = js.as_host(list[L_READER])
		return js.UNDEFINED, reader_read(d, h, .All, target)
	}
	return js.UNDEFINED, true
}

// -- Queues --

// A list from which things are taken at the front. Its first item is the index of what is there now.
@(private)
queue_new :: proc "contextless" (vm: ^VM) -> (queue: Value, ok: bool) {
	list := js.array_of(vm, js.int_value(1))
	return js.object_value(list), list != nil
}

@(private)
queue_in :: #force_inline proc "contextless" (h: ^js.Host, index: int) -> ^js.Array {
	return (^js.Array)(js.as_object(slot(h, index)^))
}

@(private)
queue_count :: #force_inline proc "contextless" (list: ^js.Array) -> int {
	return int(list.count) - int(js.as_int(list.items[0]))
}

@(private)
queue_take :: proc "contextless" (vm: ^VM, list: ^js.Array) -> Value {
	at := int(js.as_int(list.items[0]))
	v := js.keep(vm, list.items[at])
	list.items[at] = js.UNDEFINED
	at += 1
	if count := int(list.count); at == count || at >= 64 && at > count / 2 {
		copy(list.items[1:count], list.items[at:count])
		vm.fuel -= i64((count - at) >> 5)
		list.count = u32(1 + count - at)
		list.length = list.count
		at = 1
	}
	list.items[0] = js.int_value(i32(at))
	return v
}

// Leaves nothing of a queue with sizes. https://streams.spec.whatwg.org/#reset-queue
@(private)
queue_reset :: proc "contextless" (vm: ^VM, c: ^js.Host) -> bool {
	slot(c, RC_QUEUE)^ = queue_new(vm) or_return
	slot(c, RC_TOTAL)^ = js.int_value(0)
	return true
}

// https://streams.spec.whatwg.org/#enqueue-value-with-size
@(private)
queue_add :: proc "contextless" (vm: ^VM, c: ^js.Host, chunk: Value, size: f64) -> bool {
	if !(size >= 0) || size > max(f64) {
		return js.throw_range(vm, "The size of a chunk has to be finite and not negative")
	}
	js.array_push_all(vm, queue_in(c, RC_QUEUE), chunk, js.number_value(size)) or_return
	slot(c, RC_TOTAL)^ = js.number_value(js.as_number(slot(c, RC_TOTAL)^) + size)
	return true
}

// https://streams.spec.whatwg.org/#dequeue-value
@(private)
queue_next :: proc "contextless" (vm: ^VM, c: ^js.Host) -> (chunk: Value) {
	list := queue_in(c, RC_QUEUE)
	chunk = queue_take(vm, list)
	size := js.as_number(queue_take(vm, list))
	slot(c, RC_TOTAL)^ = js.number_value(max(js.as_number(slot(c, RC_TOTAL)^) - size, 0))
	return chunk
}

// How many there may be in a queue, and the function that says how much a chunk is, or UNDEFINED if each is 1
@(private)
Strategy :: struct {
	most: f64, // -1 if nothing was said
	size: Value,
}

// A function among options, or UNDEFINED
@(private)
option_function :: proc "contextless" (vm: ^VM, v: Value, name: string) -> (f: Value, ok: bool) {
	f = js.keep(vm, option_get(vm, v, name) or_return)
	return f, f == js.UNDEFINED || js.is_callable(f) || js.throw_type(vm, "'%s' is not a function", name)
}

// https://streams.spec.whatwg.org/#qs-api
@(private)
strategy_read :: proc "contextless" (vm: ^VM, v: Value) -> (s: Strategy, ok: bool) {
	s = {-1, js.UNDEFINED}
	options_check(vm, v) or_return
	if js.is_object(v) {
		if most := option_get(vm, v, "highWaterMark") or_return; most != js.UNDEFINED {
			s.most = js.to_number(vm, most) or_return
			if !(s.most >= 0) {
				s.most = -2 // to be thrown when it is its turn
			}
		}
		s.size = option_function(vm, v, "size") or_return
	}
	return s, true
}

// https://streams.spec.whatwg.org/#validate-and-normalize-high-water-mark
@(private)
strategy_most :: proc "contextless" (vm: ^VM, s: Strategy, usual: f64) -> (most: f64, ok: bool) {
	if s.most == -1 {
		return usual, true
	}
	return s.most, s.most >= 0 || js.throw_range(vm, "'highWaterMark' is negative or no number")
}

// How much a chunk is, which a script may have to say
@(private)
chunk_size :: proc "contextless" (vm: ^VM, f, chunk: Value) -> (size: f64, ok: bool) {
	if f == js.UNDEFINED {
		return 1, true
	}
	js.keep(vm, f)
	v := js.call(vm, f, js.UNDEFINED, chunk) or_return
	return js.to_number(vm, v)
}

// CountQueuingStrategy and ByteLengthQueuingStrategy. https://streams.spec.whatwg.org/#qs
@(private)
strategy_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := proto_for_new(vm) or_return
	options_check(vm, js.arg(args, 0)) or_return
	most := js.UNDEFINED
	if js.is_object(js.arg(args, 0)) {
		most = option_get(vm, args[0], "highWaterMark") or_return
	}
	if most == js.UNDEFINED {
		return js.UNDEFINED, js.throw_type(vm, "'highWaterMark' is missing")
	}
	number := js.to_number(vm, most) or_return
	h := record_on(of(vm), proto, .Strategy, &RECORD_CLASS, js.number_value(number)) or_return
	return js.object_value(h), true
}

// The number, and of 1 and 2 the function, of which there is one for all: https://streams.spec.whatwg.org/#count-queuing-strategy-size-function
@(private)
strategy_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	count :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
		return js.int_value(1), true
	}
	bytes :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
		return option_get(vm, js.arg(args, 0), "byteLength")
	}
	which := int(js.as_int(vm.callee.data[0]))
	d, h := this_record(vm, this, .Strategy) or_return
	if which == 0 {
		return slot(h, 0)^, true
	}
	f := &d.size_functions[which - 1]
	if f^ == js.UNDEFINED {
		holder := js.vm_new_object(vm)
		(holder != nil) or_return
		made := js.vm_define_native(vm, holder, "size", count if which == 1 else bytes, which - 1) or_return
		f^ = js.object_value(made)
	}
	return f^, true
}

// -- ReadableStream -- https://streams.spec.whatwg.org/#rs-class

@(private)
host_at :: #force_inline proc "contextless" (h: ^js.Host, index: int) -> ^js.Host {
	other, _ := js.as_host(slot(h, index)^)
	return other
}

@(private)
state_of :: #force_inline proc "contextless" (stream: ^js.Host) -> Stream_State {
	return Stream_State(int_of(stream, RS_STATE))
}

@(private)
flag :: #force_inline proc "contextless" (c: ^js.Host, f: Stream_Flag) -> bool {
	return f in transmute(Stream_Flags)i32(int_of(c, RC_FLAGS))
}

@(private)
flag_set :: proc "contextless" (c: ^js.Host, f: Stream_Flag, is_on: bool) {
	flags := transmute(Stream_Flags)i32(int_of(c, RC_FLAGS))
	if is_on {
		flags += {f}
	} else {
		flags -= {f}
	}
	slot(c, RC_FLAGS)^ = js.int_value(transmute(i32)flags)
}

// A stream with its controller. `readable_start` has to follow, and nothing is pulled before that.
// https://streams.spec.whatwg.org/#create-readable-stream
@(private)
readable_new :: proc "contextless" (d: ^Dom, most: f64, size: Value, source: Source, object, pull, cancel: Value, proto: ^js.Object = nil) -> (stream: ^js.Host, ok: bool) {
	vm := &d.vm
	on := proto
	if on == nil {
		on = proto_of(d, .Readable_Stream) or_return
	}
	stream = record_on(d, on, .Readable, &RECORD_CLASS, js.int_value(0), js.FALSE, js.UNDEFINED, js.UNDEFINED, js.UNDEFINED) or_return
	queue := queue_new(vm) or_return
	zero := js.int_value(0)
	c := record_new(d, .Readable_Controller, .Readable_Controller, &RECORD_CLASS,
		js.object_value(stream), queue, zero, js.number_value(most), size, zero, js.int_value(i32(source)), object, pull, cancel) or_return
	slot(stream, RS_CONTROLLER)^ = js.object_value(c)
	return stream, true
}

// `result` is what the start of the source gave.
@(private)
readable_start :: proc "contextless" (d: ^Dom, stream: ^js.Host, result := js.UNDEFINED) -> bool {
	p := resolved(&d.vm, result) or_return
	return after(d, p, .Readable_Started, slot(stream, RS_CONTROLLER)^)
}

// https://streams.spec.whatwg.org/#rs-constructor
@(private)
readable_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	source := js.arg(args, 0)
	if source != js.UNDEFINED && !js.is_object(source) {
		return js.UNDEFINED, js.throw_type(vm, "The source is not an object")
	}
	strategy := strategy_read(vm, js.arg(args, 1)) or_return
	start, pull, cancel := js.UNDEFINED, js.UNDEFINED, js.UNDEFINED
	if source != js.UNDEFINED { // in the order of their names, as Web IDL reads them
		cancel = option_function(vm, source, "cancel") or_return
		pull = option_function(vm, source, "pull") or_return
		start = option_function(vm, source, "start") or_return
		if type := option_get(vm, source, "type") or_return; type != js.UNDEFINED {
			name := js.to_string(vm, type) or_return
			text := js.string_utf8(vm, name) or_return
			if text == "bytes" {
				return js.UNDEFINED, js.throw_type(vm, "Byte streams are not supported")
			}
			return js.UNDEFINED, js.throw_type(vm, "'%s' is no type of a source", text)
		}
	}
	most := strategy_most(vm, strategy, 1) or_return
	stream := readable_new(d, most, strategy.size, .Script, source, pull, cancel, proto) or_return
	started := js.UNDEFINED
	if start != js.UNDEFINED {
		started = js.call(vm, start, source, slot(stream, RS_CONTROLLER)^) or_return
	}
	readable_start(d, stream, started) or_return
	return js.object_value(stream), true
}

@(private)
readable_locked :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Readable) or_return
	return js.bool_value(slot(h, RS_READER)^ != js.UNDEFINED), true
}

// https://streams.spec.whatwg.org/#rs-cancel
@(private)
readable_cancel_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	cancel :: proc "contextless" (vm: ^VM, this, reason: Value) -> (p: Value, ok: bool) {
		d, h := this_record(vm, this, .Readable) or_return
		unlocked_check(vm, h) or_return
		return readable_cancel(d, h, reason)
	}
	return returned(vm, cancel(vm, this, js.arg(args, 0)))
}

@(private)
unlocked_check :: proc "contextless" (vm: ^VM, stream: ^js.Host) -> bool {
	return slot(stream, RS_READER)^ == js.UNDEFINED || js.throw_type(vm, "The stream is locked")
}

// https://streams.spec.whatwg.org/#rs-get-reader
@(private)
readable_get_reader :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Readable) or_return
	options_check(vm, js.arg(args, 0)) or_return
	if js.is_object(js.arg(args, 0)) {
		if mode := option_get(vm, args[0], "mode") or_return; mode != js.UNDEFINED {
			name := js.to_string(vm, mode) or_return
			text := js.string_utf8(vm, name) or_return
			if text == "byob" {
				return js.UNDEFINED, js.throw_type(vm, "This is no stream of bytes")
			}
			return js.UNDEFINED, js.throw_type(vm, "'%s' is no mode of a reader", text)
		}
	}
	reader := reader_new(d, h) or_return
	return js.object_value(reader), true
}

// https://streams.spec.whatwg.org/#rs-from
@(private)
readable_from :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	from := js.arg(args, 0)
	if !js.is_object(from) { // https://webidl.spec.whatwg.org/#js-async-iterable
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not iterable")
	}
	iterator, next := js.iterator_open_async(vm, from) or_return
	js.keep(vm, next)
	stream := readable_new(d, 0, js.UNDEFINED, .Iterable, iterator, next, js.UNDEFINED) or_return
	readable_start(d, stream) or_return
	return js.object_value(stream), true
}

// What an iterator gave for the next chunk. False if that threw.
// https://streams.spec.whatwg.org/#readable-stream-from-iterable
@(private)
iterable_take :: proc "contextless" (d: ^Dom, c: ^js.Host, v: Value, fine: bool) -> bool {
	vm := &d.vm
	if !fine {
		return js.throw(vm, v)
	}
	if !js.is_object(v) {
		return js.throw_type(vm, "The iterator did not return an object")
	}
	done := js.get(vm, v, vm.names[.Done]) or_return
	if js.to_boolean(done) {
		return source_close(d, c)
	}
	chunk := js.get(vm, v, vm.names[.Value]) or_return
	return source_enqueue(d, c, js.keep(vm, chunk))
}

// https://webidl.spec.whatwg.org/#async-iterator-close
@(private)
iterable_close :: proc "contextless" (d: ^Dom, iterator, reason: Value) -> (p: Value, ok: bool) {
	vm := &d.vm
	js.keep(vm, iterator)
	f, found := js.get(vm, iterator, vm.names[.Return])
	if !found {
		return returned(vm, js.UNDEFINED, false)
	}
	if js.is_nullish(f) {
		return resolved(vm)
	}
	asked := call_async(vm, f, iterator, reason) or_return
	p = pending(vm) or_return
	return p, after(d, asked, .Iterable_Closed, p)
}

// https://streams.spec.whatwg.org/#readable-stream-cancel
@(private)
readable_cancel :: proc "contextless" (d: ^Dom, stream: ^js.Host, reason: Value) -> (p: Value, ok: bool) {
	vm := &d.vm
	slot(stream, RS_DISTURBED)^ = js.TRUE
	#partial switch state_of(stream) {
	case .Closed:  return resolved(vm)
	case .Errored: return rejected(vm, slot(stream, RS_ERROR)^)
	}
	readable_close(d, stream) or_return
	c := host_at(stream, RS_CONTROLLER)
	queue_reset(vm, c) or_return
	asked := source_cancel(d, c, reason) or_return
	source_forget(c)
	p = pending(vm) or_return
	return p, after(d, asked, .Settle_Empty, p)
}

// https://streams.spec.whatwg.org/#readable-stream-close
@(private)
readable_close :: proc "contextless" (d: ^Dom, stream: ^js.Host) -> bool {
	slot(stream, RS_STATE)^ = js.int_value(i32(Stream_State.Closed))
	reader := host_at(stream, RS_READER)
	if reader == nil {
		return true
	}
	js.promise_resolve(&d.vm, promise_in(slot(reader, RR_CLOSED)^), js.UNDEFINED) or_return
	return reads_end(d, reader, .Close, js.UNDEFINED)
}

// https://streams.spec.whatwg.org/#readable-stream-error
@(private)
readable_error :: proc "contextless" (d: ^Dom, stream: ^js.Host, error: Value) -> bool {
	slot(stream, RS_STATE)^, slot(stream, RS_ERROR)^ = js.int_value(i32(Stream_State.Errored)), error
	reader := host_at(stream, RS_READER)
	if reader == nil {
		return true
	}
	closed := promise_in(slot(reader, RR_CLOSED)^)
	closed.is_handled = true
	js.promise_reject(&d.vm, closed, error) or_return
	return reads_end(d, reader, .Error, error)
}

// -- Its reader -- https://streams.spec.whatwg.org/#default-reader-class

// https://streams.spec.whatwg.org/#acquire-readable-stream-reader
@(private)
reader_new :: proc "contextless" (d: ^Dom, stream: ^js.Host, proto: ^js.Object = nil) -> (reader: ^js.Host, ok: bool) {
	vm := &d.vm
	unlocked_check(vm, stream) or_return
	on := proto
	if on == nil {
		on = proto_of(d, .Readable_Reader) or_return
	}
	closed: Value
	switch state_of(stream) {
	case .Open, .Erroring: closed = pending(vm) or_return
	case .Closed:          closed = resolved(vm) or_return
	case .Errored:         closed = rejected(vm, slot(stream, RS_ERROR)^, true) or_return
	}
	queue := queue_new(vm) or_return
	reader = record_on(d, on, .Reader, &RECORD_CLASS, js.object_value(stream), closed, queue) or_return
	slot(stream, RS_READER)^ = js.object_value(reader)
	return reader, true
}

@(private)
reader_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := proto_for_new(vm) or_return
	stream, is_stream := host_in(js.arg(args, 0), .Readable)
	if !is_stream {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a ReadableStream")
	}
	reader := reader_new(of(vm), stream, proto) or_return
	return js.object_value(reader), true
}

@(private)
reader_closed :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	closed :: proc "contextless" (vm: ^VM, this: Value) -> (p: Value, ok: bool) {
		_, h := this_record(vm, this, .Reader) or_return
		return slot(h, RR_CLOSED)^, true
	}
	return returned(vm, closed(vm, this))
}

// The stream that a reader still has
@(private)
reader_stream :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, reader, stream: ^js.Host, ok: bool) {
	d, reader = this_record(vm, this, .Reader) or_return
	stream = host_at(reader, RR_STREAM)
	return d, reader, stream, stream != nil || js.throw_type(vm, "The reader was released")
}

// https://streams.spec.whatwg.org/#generic-reader-cancel
@(private)
reader_cancel :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	cancel :: proc "contextless" (vm: ^VM, this, reason: Value) -> (p: Value, ok: bool) {
		d, _, stream := reader_stream(vm, this) or_return
		return readable_cancel(d, stream, reason)
	}
	return returned(vm, cancel(vm, this, js.arg(args, 0)))
}

// https://streams.spec.whatwg.org/#default-reader-read
@(private)
reader_read_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	read :: proc "contextless" (vm: ^VM, this: Value) -> (p: Value, ok: bool) {
		d, reader, _ := reader_stream(vm, this) or_return
		p = pending(vm) or_return
		return p, reader_read(d, reader, .Promise, p)
	}
	return returned(vm, read(vm, this))
}

// https://streams.spec.whatwg.org/#default-reader-release-lock
@(private)
reader_release_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Reader) or_return
	return js.UNDEFINED, slot(h, RR_STREAM)^ == js.UNDEFINED || reader_release(d, h)
}

// Asks for the next chunk, which can be there at once. https://streams.spec.whatwg.org/#readable-stream-default-reader-read
@(private)
reader_read :: proc "contextless" (d: ^Dom, reader: ^js.Host, read: Read, data: Value) -> bool {
	vm := &d.vm
	stream := host_at(reader, RR_STREAM)
	slot(stream, RS_DISTURBED)^ = js.TRUE
	switch state_of(stream) {
	case .Closed:  return read_tell(d, read, data, .Close, js.UNDEFINED)
	case .Errored: return read_tell(d, read, data, .Error, slot(stream, RS_ERROR)^)
	case .Open, .Erroring:
	}
	c := host_at(stream, RS_CONTROLLER)
	if queue_count(queue_in(c, RC_QUEUE)) == 0 {
		js.array_push_all(vm, queue_in(reader, RR_REQUESTS), js.int_value(i32(read)), data) or_return
		return source_pull_if_needed(d, c)
	}
	chunk := queue_next(vm, c)
	if flag(c, .Closing) && queue_count(queue_in(c, RC_QUEUE)) == 0 {
		source_forget(c)
		readable_close(d, stream) or_return
	} else {
		source_pull_if_needed(d, c) or_return
	}
	return read_tell(d, read, data, .Chunk, chunk)
}

// https://streams.spec.whatwg.org/#abstract-opdef-readablestreamdefaultreaderrelease
@(private)
reader_release :: proc "contextless" (d: ^Dom, reader: ^js.Host) -> bool {
	vm := &d.vm
	stream := host_at(reader, RR_STREAM)
	error := type_error(vm, "The reader was released") or_return
	closed := slot(reader, RR_CLOSED)
	if state_of(stream) == .Open {
		promise_in(closed^).is_handled = true
		js.promise_reject(vm, promise_in(closed^), error) or_return
	} else {
		closed^ = rejected(vm, error, true) or_return
	}
	slot(stream, RS_READER)^, slot(reader, RR_STREAM)^ = js.UNDEFINED, js.UNDEFINED
	return reads_end(d, reader, .Error, error)
}

// Tells all who wait for a chunk that none will come.
@(private)
reads_end :: proc "contextless" (d: ^Dom, reader: ^js.Host, event: Read_Event, error: Value) -> bool {
	vm := &d.vm
	list := queue_in(reader, RR_REQUESTS)
	if queue_count(list) == 0 {
		return true
	}
	js.keep(vm, js.object_value(list))
	slot(reader, RR_REQUESTS)^ = queue_new(vm) or_return
	mark := vm.temps_count
	for queue_count(list) > 0 {
		vm.temps_count = mark
		js.burn(vm, 1) or_return
		read := Read(js.as_int(queue_take(vm, list)))
		read_tell(d, read, queue_take(vm, list), event, error) or_return
	}
	return true
}

@(private)
read_tell :: proc "contextless" (d: ^Dom, read: Read, data: Value, event: Read_Event, v: Value) -> bool {
	vm := &d.vm
	switch read {
	case .Promise:
		if event == .Error {
			return js.promise_reject(vm, promise_in(data), v)
		}
		one := js.iterator_result(vm, v, event == .Close) or_return
		return js.promise_resolve(vm, promise_in(data), one)
	case .Iterator:
		both := (^js.Array)(js.as_object(data))
		p, iterator := promise_in(both.items[0]), both.items[1]
		if event == .Chunk {
			return js.promise_resolve(vm, p, v)
		}
		h, _ := js.as_host(iterator)
		reader_release(d, host_at(h, RI_READER)) or_return
		if event == .Error {
			return js.promise_reject(vm, p, v)
		}
		slot(h, RI_ENDED)^ = js.TRUE
		return js.promise_resolve(vm, p, js.UNDEFINED)
	case .Tee:
		h, _ := js.as_host(data)
		if event == .Chunk {
			// Not at once, so that an error of the stream comes to both branches before a chunk that was there already
			f := after_make(d, .Tee_Chunk, data) or_return
			return js.vm_queue_microtask(vm, f, v, js.TRUE)
		}
		slot(h, T_READING)^ = js.FALSE
		return event == .Error || tee_closed(d, h)
	case .Pipe:
		h, _ := js.as_host(data)
		if event == .Chunk {
			return pipe_take(d, h, v)
		}
		pipe_flag_set(h, .Reading, false) // and the rest once `closed` of the reader says so
	case .All:
		switch event {
		case .Chunk: return body_chunk(d, data, v)
		case .Close: return body_whole(d, data)
		case .Error:
			list := (^js.Array)(js.as_object(data))
			return js.promise_reject(vm, promise_in(list.items[L_PROMISE]), v)
		}
	}
	return true
}

// -- Its controller -- https://streams.spec.whatwg.org/#rs-default-controller-class

// null if there is no more, or a number. https://streams.spec.whatwg.org/#readable-stream-default-controller-get-desired-size
@(private)
source_get_desired :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, c := this_record(vm, this, .Readable_Controller) or_return
	return source_desired(c), true
}

@(private)
source_desired :: proc "contextless" (c: ^js.Host) -> Value {
	#partial switch state_of(host_at(c, RC_STREAM)) {
	case .Errored: return js.NULL
	case .Closed:  return js.int_value(0)
	}
	return js.number_value(queue_space(c))
}

@(private)
queue_space :: #force_inline proc "contextless" (c: ^js.Host) -> f64 {
	return js.as_number(slot(c, RC_MOST)^) - js.as_number(slot(c, RC_TOTAL)^)
}

// https://streams.spec.whatwg.org/#rs-default-controller-close
@(private)
source_close_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, c := this_record(vm, this, .Readable_Controller) or_return
	source_open_check(vm, c) or_return
	return js.UNDEFINED, source_close(d, c)
}

// https://streams.spec.whatwg.org/#rs-default-controller-enqueue
@(private)
source_enqueue_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, c := this_record(vm, this, .Readable_Controller) or_return
	source_open_check(vm, c) or_return
	return js.UNDEFINED, source_enqueue(d, c, js.arg(args, 0))
}

// https://streams.spec.whatwg.org/#rs-default-controller-error
@(private)
source_error_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, c := this_record(vm, this, .Readable_Controller) or_return
	return js.UNDEFINED, source_error(d, c, js.arg(args, 0))
}

// Whether more may come. https://streams.spec.whatwg.org/#readable-stream-default-controller-can-close-or-enqueue
@(private)
source_is_open :: proc "contextless" (c: ^js.Host) -> bool {
	return !flag(c, .Closing) && state_of(host_at(c, RC_STREAM)) == .Open
}

@(private)
source_open_check :: proc "contextless" (vm: ^VM, c: ^js.Host) -> bool {
	return source_is_open(c) || js.throw_type(vm, "The stream is closed or has failed")
}

// https://streams.spec.whatwg.org/#readable-stream-default-controller-should-call-pull
@(private)
source_should_pull :: proc "contextless" (c: ^js.Host) -> bool {
	if !source_is_open(c) || !flag(c, .Started) {
		return false
	}
	reader := host_at(host_at(c, RC_STREAM), RS_READER)
	return reader != nil && queue_count(queue_in(reader, RR_REQUESTS)) > 0 || queue_space(c) > 0
}

// https://streams.spec.whatwg.org/#readable-stream-default-controller-call-pull-if-needed
@(private)
source_pull_if_needed :: proc "contextless" (d: ^Dom, c: ^js.Host) -> bool {
	if !source_should_pull(c) {
		return true
	}
	if flag(c, .Pulling) {
		flag_set(c, .Pull_Again, true)
		return true
	}
	flag_set(c, .Pulling, true)
	js.keep(&d.vm, js.object_value(c))
	p := source_pull(d, c) or_return
	return after(d, p, .Readable_Pulled, js.object_value(c))
}

@(private)
source_pull :: proc "contextless" (d: ^Dom, c: ^js.Host) -> (p: Value, ok: bool) {
	vm := &d.vm
	object, pull := slot(c, RC_OBJECT)^, slot(c, RC_PULL)^
	switch Source(int_of(c, RC_SOURCE)) {
	case .None, .Answer:
	case .Script: return call_async(vm, pull, object, js.object_value(c))
	case .Tee:
		h, _ := js.as_host(object)
		tee_pull(d, h) or_return
	case .Transform: // https://streams.spec.whatwg.org/#transform-stream-default-source-pull
		h, _ := js.as_host(object)
		transform_press(d, h, false) or_return
		return slot(h, TS_CHANGE)^, true
	case .Iterable:
		next := call_async(vm, pull, object) or_return
		p = pending(vm) or_return
		return p, after_list(d, next, .Iterable_Next, js.object_value(c), p)
	}
	return resolved(vm)
}

@(private)
source_cancel :: proc "contextless" (d: ^Dom, c: ^js.Host, reason: Value) -> (p: Value, ok: bool) {
	object := slot(c, RC_OBJECT)^
	switch Source(int_of(c, RC_SOURCE)) {
	case .None:
	case .Script:   return call_async(&d.vm, slot(c, RC_CANCEL)^, object, reason)
	case .Iterable: return iterable_close(d, object, reason)
	case .Answer:   ask_forget(d, u32(js.as_int(object)))
	case .Transform:
		h, _ := js.as_host(object)
		return transform_cancel(d, h, reason)
	case .Tee:
		h, _ := js.as_host(object)
		return tee_cancel(d, h, int_of(c, RC_PULL), reason)
	}
	return resolved(&d.vm)
}

// Lets go of all that a script gave. https://streams.spec.whatwg.org/#readable-stream-default-controller-clear-algorithms
@(private)
source_forget :: proc "contextless" (c: ^js.Host) {
	slot(c, RC_SOURCE)^ = js.int_value(i32(Source.None))
	slot(c, RC_OBJECT)^, slot(c, RC_PULL)^, slot(c, RC_CANCEL)^, slot(c, RC_SIZE)^ = js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, js.UNDEFINED
}

// https://streams.spec.whatwg.org/#readable-stream-default-controller-close
@(private)
source_close :: proc "contextless" (d: ^Dom, c: ^js.Host) -> bool {
	if !source_is_open(c) {
		return true
	}
	flag_set(c, .Closing, true)
	if queue_count(queue_in(c, RC_QUEUE)) > 0 {
		return true
	}
	source_forget(c)
	return readable_close(d, host_at(c, RC_STREAM))
}

// False if the size of the chunk cannot be had, which also is the end of the stream.
// https://streams.spec.whatwg.org/#readable-stream-default-controller-enqueue
@(private)
source_enqueue :: proc "contextless" (d: ^Dom, c: ^js.Host, chunk: Value) -> bool {
	vm := &d.vm
	if !source_is_open(c) {
		return true
	}
	js.keep(vm, chunk)
	reader := host_at(host_at(c, RC_STREAM), RS_READER)
	if reader != nil && queue_count(queue_in(reader, RR_REQUESTS)) > 0 {
		list := queue_in(reader, RR_REQUESTS)
		read := Read(js.as_int(queue_take(vm, list)))
		read_tell(d, read, queue_take(vm, list), .Chunk, chunk) or_return
	} else {
		size, fine := chunk_size(vm, slot(c, RC_SIZE)^, chunk)
		if !fine || !queue_add(vm, c, chunk, size) {
			error := js.exception_take(vm) or_return
			source_error(d, c, error) or_return
			return js.throw(vm, error)
		}
	}
	return source_pull_if_needed(d, c)
}

// https://streams.spec.whatwg.org/#readable-stream-default-controller-error
@(private)
source_error :: proc "contextless" (d: ^Dom, c: ^js.Host, error: Value) -> bool {
	stream := host_at(c, RC_STREAM)
	if state_of(stream) != .Open {
		return true
	}
	js.keep(&d.vm, error)
	queue_reset(&d.vm, c) or_return
	source_forget(c)
	return readable_error(d, stream, error)
}

// -- `for await` -- https://streams.spec.whatwg.org/#rs-asynciterator

@(private)
readable_values :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Readable) or_return
	options_check(vm, js.arg(args, 0)) or_return
	keeps := js.UNDEFINED
	if js.is_object(js.arg(args, 0)) {
		keeps = option_get(vm, args[0], "preventCancel") or_return
	}
	is_first := d.protos[.Readable_Iterator] == nil
	proto := proto_of(d, .Readable_Iterator) or_return
	if is_first { // This one belongs to no class. https://webidl.spec.whatwg.org/#js-asynchronous-iterator-prototype-object
		js.delete_key(vm, proto, vm.names[.Constructor], false) or_return
	}
	reader := reader_new(d, h) or_return
	made := record_on(d, proto, .Readable_Iterator, &RECORD_CLASS, js.object_value(reader), js.UNDEFINED, js.bool_value(js.to_boolean(keeps)), js.FALSE) or_return
	return js.object_value(made), true
}

// Both wait for what was asked for before.
@(private)
iterator_next_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	next :: proc "contextless" (vm: ^VM, this: Value) -> (p: Value, ok: bool) {
		d, h := this_record(vm, this, .Readable_Iterator) or_return
		if ongoing := js.keep(vm, slot(h, RI_ONGOING)^); ongoing != js.UNDEFINED {
			p = pending(vm) or_return
			after_list(d, ongoing, .Iterator_Next, this, p) or_return
		} else {
			p = iterator_step(d, h) or_return
		}
		slot(h, RI_ONGOING)^ = p
		return p, true
	}
	return returned(vm, next(vm, this))
}

@(private)
iterator_return_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	end :: proc "contextless" (vm: ^VM, this, value: Value) -> (result: Value, ok: bool) {
		d, h := this_record(vm, this, .Readable_Iterator) or_return
		p: Value
		if ongoing := js.keep(vm, slot(h, RI_ONGOING)^); ongoing != js.UNDEFINED {
			p = pending(vm) or_return
			after_list(d, ongoing, .Iterator_Return, this, p, value) or_return
		} else {
			p = iterator_end(d, h, value) or_return
		}
		slot(h, RI_ONGOING)^ = p
		result = pending(vm) or_return
		return result, after_list(d, p, .Iterator_Returned, result, value)
	}
	return returned(vm, end(vm, this, js.arg(args, 0)))
}

@(private)
iterator_step :: proc "contextless" (d: ^Dom, h: ^js.Host) -> (p: Value, ok: bool) {
	vm := &d.vm
	if slot(h, RI_ENDED)^ == js.TRUE {
		one := js.iterator_result(vm, js.UNDEFINED, true) or_return
		return resolved(vm, one)
	}
	chunk := pending(vm) or_return
	both := js.array_of(vm, chunk, js.object_value(h))
	(both != nil) or_return
	reader_read(d, host_at(h, RI_READER), .Iterator, js.object_value(both)) or_return
	p = pending(vm) or_return
	return p, after_list(d, chunk, .Iterator_Read, js.object_value(h), p)
}

@(private)
iterator_end :: proc "contextless" (d: ^Dom, h: ^js.Host, value: Value) -> (p: Value, ok: bool) {
	vm := &d.vm
	if slot(h, RI_ENDED)^ == js.TRUE {
		one := js.iterator_result(vm, value, true) or_return
		return resolved(vm, one)
	}
	slot(h, RI_ENDED)^ = js.TRUE
	reader := host_at(h, RI_READER)
	if slot(h, RI_KEEPS)^ == js.TRUE {
		reader_release(d, reader) or_return
		return resolved(vm)
	}
	p = readable_cancel(d, host_at(reader, RR_STREAM), value) or_return
	return p, reader_release(d, reader)
}

// -- Two out of one -- https://streams.spec.whatwg.org/#abstract-opdef-readablestreamdefaulttee

@(private)
readable_tee_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Readable) or_return
	branches := readable_tee(d, h, false) or_return
	both := js.array_of(vm, js.object_value(branches[0]), js.object_value(branches[1]))
	return js.object_value(both), both != nil
}

// `clones`: the second one gets copies of the chunks.
@(private)
readable_tee :: proc "contextless" (d: ^Dom, stream: ^js.Host, clones: bool) -> (branches: [2]^js.Host, ok: bool) {
	vm := &d.vm
	reader := reader_new(d, stream) or_return
	p := pending(vm) or_return
	no, none := js.FALSE, js.UNDEFINED
	h := record_on(d, nil, .Tee, &RECORD_CLASS, js.object_value(stream), js.object_value(reader), no, no, no, no, none, none, none, none, p, js.bool_value(clones)) or_return
	for &branch, i in branches {
		branch = readable_new(d, 1, none, .Tee, js.object_value(h), js.int_value(i32(i)), none) or_return
		slot(h, T_BRANCH + i)^ = slot(branch, RS_CONTROLLER)^
		readable_start(d, branch) or_return
	}
	return branches, after(d, slot(reader, RR_CLOSED)^, .Tee_Failed, js.object_value(h))
}

@(private)
tee_pull :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	if slot(h, T_READING)^ == js.TRUE {
		slot(h, T_AGAIN)^ = js.TRUE
		return true
	}
	slot(h, T_READING)^ = js.TRUE
	return reader_read(d, host_at(h, T_READER), .Tee, js.object_value(h))
}

@(private)
tee_chunk :: proc "contextless" (d: ^Dom, h: ^js.Host, chunk: Value) -> bool {
	vm := &d.vm
	slot(h, T_AGAIN)^ = js.FALSE
	chunks := [2]Value{chunk, chunk}
	if slot(h, T_CLONES)^ == js.TRUE && slot(h, T_LEFT + 1)^ == js.FALSE {
		copied, fine := js.structured_clone(vm, js.UNDEFINED, chunks[:1])
		if !fine {
			error := js.exception_take(vm) or_return
			for i in 0 ..< 2 {
				source_error(d, host_at(h, T_BRANCH + i), error) or_return
			}
			p := readable_cancel(d, host_at(h, T_STREAM), error) or_return
			return js.promise_resolve(vm, promise_in(slot(h, T_PROMISE)^), p)
		}
		chunks[1] = js.keep(vm, copied)
	}
	for i in 0 ..< 2 {
		if slot(h, T_LEFT + i)^ == js.FALSE {
			source_enqueue(d, host_at(h, T_BRANCH + i), chunks[i]) or_return
		}
	}
	slot(h, T_READING)^ = js.FALSE
	return slot(h, T_AGAIN)^ == js.FALSE || tee_pull(d, h)
}

@(private)
tee_is_wanted :: proc "contextless" (h: ^js.Host) -> bool {
	return slot(h, T_LEFT)^ == js.FALSE || slot(h, T_LEFT + 1)^ == js.FALSE
}

@(private)
tee_closed :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	for i in 0 ..< 2 {
		if slot(h, T_LEFT + i)^ == js.FALSE {
			source_close(d, host_at(h, T_BRANCH + i)) or_return
		}
	}
	return !tee_is_wanted(h) || js.promise_resolve(&d.vm, promise_in(slot(h, T_PROMISE)^), js.UNDEFINED)
}

@(private)
tee_failed :: proc "contextless" (d: ^Dom, h: ^js.Host, error: Value) -> bool {
	for i in 0 ..< 2 {
		source_error(d, host_at(h, T_BRANCH + i), error) or_return
	}
	return !tee_is_wanted(h) || js.promise_resolve(&d.vm, promise_in(slot(h, T_PROMISE)^), js.UNDEFINED)
}

// The stream itself only ends once neither branch wants more.
@(private)
tee_cancel :: proc "contextless" (d: ^Dom, h: ^js.Host, which: int, reason: Value) -> (p: Value, ok: bool) {
	vm := &d.vm
	js.keep(vm, js.object_value(h))
	slot(h, T_LEFT + which)^, slot(h, T_REASON + which)^ = js.TRUE, reason
	p = slot(h, T_PROMISE)^
	if !tee_is_wanted(h) {
		reasons := js.array_of(vm, slot(h, T_REASON)^, slot(h, T_REASON + 1)^)
		(reasons != nil) or_return
		asked := readable_cancel(d, host_at(h, T_STREAM), js.object_value(reasons)) or_return
		js.promise_resolve(vm, promise_in(p), asked) or_return
	}
	return p, true
}
