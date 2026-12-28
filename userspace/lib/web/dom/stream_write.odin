package dom

import "lib:web/js"

/*
Streams that a script writes to: WritableStream, its writer and its controller. And pipes, which read from one stream and
write to another. As in stream.odin, the procedures are the operations of the specification.
https://streams.spec.whatwg.org/#ws
*/

// The slots of the records. The state of a stream is where that of a ReadableStream is.
@(private)
WS_ERROR, WS_WRITER, WS_CONTROLLER, WS_WRITES, WS_WRITING, WS_CLOSE, WS_CLOSING, WS_ABORT, WS_ABORT_REASON, WS_ABORT_LATE, WS_PRESSED :: 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11
@(private)
WC_WRITE, WC_CLOSE, WC_ABORT, WC_SIGNAL :: 8, 9, 10, 11 // of its controller. What is before that is as in one for reading.
@(private)
WW_STREAM, WW_CLOSED, WW_READY :: 0, 1, 2 // of a writer
@(private)
PI_SOURCE, PI_DEST, PI_READER, PI_WRITER, PI_PROMISE, PI_SIGNAL, PI_FLAGS, PI_WRITE, PI_ACTION, PI_ERROR, PI_LEFT :: 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10

// Where the chunks go. What it needs is in RC_OBJECT, WC_WRITE, WC_CLOSE and WC_ABORT.
@(private)
Sink :: enum i32 {
	None,
	Script, // the object that a script gave, and three functions or UNDEFINED
	Transform, // a TransformStream
}

@(private)
Pipe_Flag :: enum i32 {
	Keeps_Abort, // `preventAbort`, and so on
	Keeps_Cancel,
	Keeps_Close,
	Reading, // it waits for a chunk
	Holding, // it has one that is not written yet
	Ending, // no more is read
	Has_Error, // and that is how it ends
	Ended,
}
@(private)
Pipe_Flags :: bit_set[Pipe_Flag; i32]

// What a pipe does before it ends
@(private)
Pipe_Action :: enum i32 {
	None,
	Abort,
	Cancel,
	Close,
	Both, // the first two, as far as they are wanted, since a signal says so
}

// -- WritableStream -- https://streams.spec.whatwg.org/#ws-class

// A stream with its controller. `writable_start` has to follow, and nothing is written before that.
// https://streams.spec.whatwg.org/#create-writable-stream
@(private)
writable_new :: proc "contextless" (d: ^Dom, most: f64, size: Value, sink: Sink, object, write, close, abort: Value, proto: ^js.Object = nil) -> (stream: ^js.Host, ok: bool) {
	vm := &d.vm
	on := proto
	if on == nil {
		on = proto_of(d, .Writable_Stream) or_return
	}
	writes := queue_new(vm) or_return
	none := js.UNDEFINED
	stream = record_on(d, on, .Writable, &RECORD_CLASS, js.int_value(0), none, none, none, writes, none, none, none, none, none, js.FALSE, js.bool_value(most <= 0)) or_return
	queue := queue_new(vm) or_return
	zero := js.int_value(0)
	c := record_new(d, .Writable_Controller, .Writable_Controller, &RECORD_CLASS,
		js.object_value(stream), queue, zero, js.number_value(most), size, zero, js.int_value(i32(sink)), object, write, close, abort, none) or_return
	slot(stream, WS_CONTROLLER)^ = js.object_value(c)
	return stream, true
}

@(private)
writable_start :: proc "contextless" (d: ^Dom, stream: ^js.Host, result := js.UNDEFINED) -> bool {
	p := resolved(&d.vm, result) or_return
	return after(d, p, .Writable_Started, slot(stream, WS_CONTROLLER)^)
}

// https://streams.spec.whatwg.org/#ws-constructor
@(private)
writable_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	sink := js.arg(args, 0)
	if sink != js.UNDEFINED && !js.is_object(sink) {
		return js.UNDEFINED, js.throw_type(vm, "The sink is not an object")
	}
	strategy := strategy_read(vm, js.arg(args, 1)) or_return
	abort, close, start, write := js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, js.UNDEFINED
	if sink != js.UNDEFINED {
		abort = option_function(vm, sink, "abort") or_return
		close = option_function(vm, sink, "close") or_return
		start = option_function(vm, sink, "start") or_return
		type := option_get(vm, sink, "type") or_return
		write = option_function(vm, sink, "write") or_return
		if type != js.UNDEFINED {
			return js.UNDEFINED, js.throw_range(vm, "A sink cannot have a type yet")
		}
	}
	most := strategy_most(vm, strategy, 1) or_return
	stream := writable_new(d, most, strategy.size, .Script, sink, write, close, abort, proto) or_return
	started := js.UNDEFINED
	if start != js.UNDEFINED {
		started = js.call(vm, start, sink, slot(stream, WS_CONTROLLER)^) or_return
	}
	writable_start(d, stream, started) or_return
	return js.object_value(stream), true
}

@(private)
writable_locked :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Writable) or_return
	return js.bool_value(slot(h, WS_WRITER)^ != js.UNDEFINED), true
}

@(private)
writable_unlocked :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, h: ^js.Host, ok: bool) {
	d, h = this_record(vm, this, .Writable) or_return
	return d, h, slot(h, WS_WRITER)^ == js.UNDEFINED || js.throw_type(vm, "The stream is locked")
}

// https://streams.spec.whatwg.org/#ws-abort
@(private)
writable_abort_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	abort :: proc "contextless" (vm: ^VM, this, reason: Value) -> (p: Value, ok: bool) {
		d, h := writable_unlocked(vm, this) or_return
		return writable_abort(d, h, reason)
	}
	return returned(vm, abort(vm, this, js.arg(args, 0)))
}

// https://streams.spec.whatwg.org/#ws-close
@(private)
writable_close_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	close :: proc "contextless" (vm: ^VM, this: Value) -> (p: Value, ok: bool) {
		d, h := writable_unlocked(vm, this) or_return
		return writable_close(d, h)
	}
	return returned(vm, close(vm, this))
}

@(private)
writable_get_writer :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Writable) or_return
	writer := writer_new(d, h) or_return
	return js.object_value(writer), true
}

// https://streams.spec.whatwg.org/#writable-stream-abort
@(private)
writable_abort :: proc "contextless" (d: ^Dom, stream: ^js.Host, reason: Value) -> (p: Value, ok: bool) {
	vm := &d.vm
	js.keep(vm, js.object_value(stream))
	if state_of(stream) >= .Closed {
		return resolved(vm)
	}
	signal := sink_signal(d, host_at(stream, WS_CONTROLLER)) or_return
	why := reason
	if why == js.UNDEFINED {
		why = error_make(d, .Abort, "The stream was aborted") or_return
	}
	signal_finish(d, signal, why) or_return
	if state_of(stream) >= .Closed { // by a listener of the signal
		return resolved(vm)
	}
	if slot(stream, WS_ABORT)^ != js.UNDEFINED {
		return js.keep(vm, slot(stream, WS_ABORT)^), true
	}
	is_late := state_of(stream) == .Erroring
	p = pending(vm) or_return
	slot(stream, WS_ABORT)^, slot(stream, WS_ABORT_LATE)^ = p, js.bool_value(is_late)
	slot(stream, WS_ABORT_REASON)^ = js.UNDEFINED if is_late else reason
	return p, is_late || writable_start_erroring(d, stream, reason)
}

// Throws if it was asked to already. https://streams.spec.whatwg.org/#writable-stream-close
@(private)
writable_close :: proc "contextless" (d: ^Dom, stream: ^js.Host) -> (p: Value, ok: bool) {
	vm := &d.vm
	if writable_is_closing(stream) || state_of(stream) >= .Closed {
		return js.UNDEFINED, js.throw_type(vm, "The stream is closed, closes or has failed")
	}
	p = pending(vm) or_return
	slot(stream, WS_CLOSE)^ = p
	writer := host_at(stream, WS_WRITER)
	if writer != nil && slot(stream, WS_PRESSED)^ == js.TRUE && state_of(stream) == .Open {
		js.promise_resolve(vm, promise_in(slot(writer, WW_READY)^), js.UNDEFINED) or_return
	}
	c := host_at(stream, WS_CONTROLLER)
	queue_add(vm, c, js.HOLE, 0) or_return // the close sentinel
	return p, sink_advance(d, c)
}

// https://streams.spec.whatwg.org/#writable-stream-close-queued-or-in-flight
@(private)
writable_is_closing :: proc "contextless" (stream: ^js.Host) -> bool {
	return slot(stream, WS_CLOSE)^ != js.UNDEFINED || slot(stream, WS_CLOSING)^ != js.UNDEFINED
}

// Whether the sink works on something. https://streams.spec.whatwg.org/#writable-stream-has-operation-marked-in-flight
@(private)
writable_is_busy :: proc "contextless" (stream: ^js.Host) -> bool {
	return slot(stream, WS_WRITING)^ != js.UNDEFINED || slot(stream, WS_CLOSING)^ != js.UNDEFINED
}

// https://streams.spec.whatwg.org/#writable-stream-start-erroring
@(private)
writable_start_erroring :: proc "contextless" (d: ^Dom, stream: ^js.Host, error: Value) -> bool {
	slot(stream, RS_STATE)^, slot(stream, WS_ERROR)^ = js.int_value(i32(Stream_State.Erroring)), error
	if writer := host_at(stream, WS_WRITER); writer != nil {
		writer_reject(d, writer, WW_READY, error) or_return
	}
	return writable_is_busy(stream) || !flag(host_at(stream, WS_CONTROLLER), .Started) || writable_finish_erroring(d, stream)
}

// https://streams.spec.whatwg.org/#writable-stream-deal-with-rejection
@(private)
writable_fail :: proc "contextless" (d: ^Dom, stream: ^js.Host, error: Value) -> bool {
	if state_of(stream) == .Open {
		return writable_start_erroring(d, stream, error)
	}
	return writable_finish_erroring(d, stream)
}

// https://streams.spec.whatwg.org/#writable-stream-finish-erroring
@(private)
writable_finish_erroring :: proc "contextless" (d: ^Dom, stream: ^js.Host) -> bool {
	vm := &d.vm
	js.keep(vm, js.object_value(stream))
	slot(stream, RS_STATE)^ = js.int_value(i32(Stream_State.Errored))
	c := host_at(stream, WS_CONTROLLER)
	queue_reset(vm, c) or_return
	error := js.keep(vm, slot(stream, WS_ERROR)^)
	writes := queue_in(stream, WS_WRITES)
	mark := vm.temps_count
	for queue_count(writes) > 0 {
		vm.temps_count = mark
		js.burn(vm, 1) or_return
		js.promise_reject(vm, promise_in(queue_take(vm, writes)), error) or_return
	}
	abort := js.keep(vm, slot(stream, WS_ABORT)^)
	if abort == js.UNDEFINED {
		return writable_reject_close(d, stream)
	}
	slot(stream, WS_ABORT)^ = js.UNDEFINED
	if slot(stream, WS_ABORT_LATE)^ == js.TRUE {
		js.promise_reject(vm, promise_in(abort), error) or_return
		return writable_reject_close(d, stream)
	}
	p: Value
	reason := js.keep(vm, slot(stream, WS_ABORT_REASON)^)
	switch Sink(int_of(c, RC_SOURCE)) {
	case .None:      p = resolved(vm) or_return
	case .Script:    p = call_async(vm, slot(c, WC_ABORT)^, slot(c, RC_OBJECT)^, reason) or_return
	case .Transform: p = transform_abort(d, host_at(c, RC_OBJECT), reason) or_return
	}
	sink_forget(c)
	return after_list(d, p, .Writable_Aborted, js.object_value(stream), abort)
}

// https://streams.spec.whatwg.org/#writable-stream-reject-close-and-closed-promise-if-needed
@(private)
writable_reject_close :: proc "contextless" (d: ^Dom, stream: ^js.Host) -> bool {
	vm := &d.vm
	error := slot(stream, WS_ERROR)^
	if close := js.keep(vm, slot(stream, WS_CLOSE)^); close != js.UNDEFINED {
		slot(stream, WS_CLOSE)^ = js.UNDEFINED
		js.promise_reject(vm, promise_in(close), error) or_return
	}
	writer := host_at(stream, WS_WRITER)
	if writer == nil {
		return true
	}
	closed := promise_in(slot(writer, WW_CLOSED)^)
	closed.is_handled = true
	return js.promise_reject(vm, closed, error)
}

// Says to who writes whether there is room, or not any more.
// https://streams.spec.whatwg.org/#writable-stream-update-backpressure
@(private)
writable_press :: proc "contextless" (d: ^Dom, stream: ^js.Host) -> bool {
	is_pressed := js.bool_value(queue_space(host_at(stream, WS_CONTROLLER)) <= 0)
	writer := host_at(stream, WS_WRITER)
	if writer != nil && is_pressed != slot(stream, WS_PRESSED)^ {
		if is_pressed == js.TRUE {
			slot(writer, WW_READY)^ = pending(&d.vm) or_return
		} else {
			js.promise_resolve(&d.vm, promise_in(slot(writer, WW_READY)^), js.UNDEFINED) or_return
		}
	}
	slot(stream, WS_PRESSED)^ = is_pressed
	return true
}

// -- Its writer -- https://streams.spec.whatwg.org/#default-writer-class

// https://streams.spec.whatwg.org/#set-up-writable-stream-default-writer
@(private)
writer_new :: proc "contextless" (d: ^Dom, stream: ^js.Host, proto: ^js.Object = nil) -> (writer: ^js.Host, ok: bool) {
	vm := &d.vm
	if slot(stream, WS_WRITER)^ != js.UNDEFINED {
		return nil, js.throw_type(vm, "The stream is locked")
	}
	on := proto
	if on == nil {
		on = proto_of(d, .Writable_Writer) or_return
	}
	error := slot(stream, WS_ERROR)^
	closed, ready: Value
	switch state_of(stream) {
	case .Open:
		if !writable_is_closing(stream) && slot(stream, WS_PRESSED)^ == js.TRUE {
			ready = pending(vm) or_return
		} else {
			ready = resolved(vm) or_return
		}
		closed = pending(vm) or_return
	case .Erroring:
		ready = rejected(vm, error, true) or_return
		closed = pending(vm) or_return
	case .Closed:
		ready = resolved(vm) or_return
		closed = resolved(vm) or_return
	case .Errored:
		ready = rejected(vm, error, true) or_return
		closed = rejected(vm, error, true) or_return
	}
	writer = record_on(d, on, .Writer, &RECORD_CLASS, js.object_value(stream), closed, ready) or_return
	slot(stream, WS_WRITER)^ = js.object_value(writer)
	return writer, true
}

@(private)
writer_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := proto_for_new(vm) or_return
	stream, is_stream := host_in(js.arg(args, 0), .Writable)
	if !is_stream {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a WritableStream")
	}
	writer := writer_new(of(vm), stream, proto) or_return
	return js.object_value(writer), true
}

// `closed` and `ready`
@(private)
writer_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	promise :: proc "contextless" (vm: ^VM, this: Value, which: int) -> (p: Value, ok: bool) {
		_, h := this_record(vm, this, .Writer) or_return
		return slot(h, which)^, true
	}
	return returned(vm, promise(vm, this, int(js.as_int(vm.callee.data[0]))))
}

// The stream that a writer still has
@(private)
writer_stream :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, writer, stream: ^js.Host, ok: bool) {
	d, writer = this_record(vm, this, .Writer) or_return
	stream = host_at(writer, WW_STREAM)
	return d, writer, stream, stream != nil || js.throw_type(vm, "The writer was released")
}

// https://streams.spec.whatwg.org/#default-writer-desired-size
@(private)
writer_get_desired :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, _, stream := writer_stream(vm, this) or_return
	switch state_of(stream) {
	case .Erroring, .Errored: return js.NULL, true
	case .Closed:             return js.int_value(0), true
	case .Open:
	}
	return js.number_value(queue_space(host_at(stream, WS_CONTROLLER))), true
}

// https://streams.spec.whatwg.org/#default-writer-abort
@(private)
writer_abort :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	abort :: proc "contextless" (vm: ^VM, this, reason: Value) -> (p: Value, ok: bool) {
		d, _, stream := writer_stream(vm, this) or_return
		return writable_abort(d, stream, reason)
	}
	return returned(vm, abort(vm, this, js.arg(args, 0)))
}

// https://streams.spec.whatwg.org/#default-writer-close
@(private)
writer_close :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	close :: proc "contextless" (vm: ^VM, this: Value) -> (p: Value, ok: bool) {
		d, _, stream := writer_stream(vm, this) or_return
		return writable_close(d, stream)
	}
	return returned(vm, close(vm, this))
}

// https://streams.spec.whatwg.org/#default-writer-write
@(private)
writer_write_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	write :: proc "contextless" (vm: ^VM, this, chunk: Value) -> (p: Value, ok: bool) {
		d, writer, _ := writer_stream(vm, this) or_return
		return writer_write(d, writer, chunk)
	}
	return returned(vm, write(vm, this, js.arg(args, 0)))
}

// https://streams.spec.whatwg.org/#default-writer-release-lock
@(private)
writer_release_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Writer) or_return
	return js.UNDEFINED, slot(h, WW_STREAM)^ == js.UNDEFINED || writer_release(d, h)
}

// Has one of the two promises of a writer fail, or puts one that has failed in its place.
// https://streams.spec.whatwg.org/#writable-stream-default-writer-ensure-ready-promise-rejected
@(private)
writer_reject :: proc "contextless" (d: ^Dom, writer: ^js.Host, which: int, error: Value) -> bool {
	p := promise_in(slot(writer, which)^)
	if p.state != .Pending {
		slot(writer, which)^ = rejected(&d.vm, error, true) or_return
		return true
	}
	p.is_handled = true
	return js.promise_reject(&d.vm, p, error)
}

// https://streams.spec.whatwg.org/#writable-stream-default-writer-release
@(private)
writer_release :: proc "contextless" (d: ^Dom, writer: ^js.Host) -> bool {
	error := type_error(&d.vm, "The writer was released") or_return
	writer_reject(d, writer, WW_READY, error) or_return
	writer_reject(d, writer, WW_CLOSED, error) or_return
	slot(host_at(writer, WW_STREAM), WS_WRITER)^, slot(writer, WW_STREAM)^ = js.UNDEFINED, js.UNDEFINED
	return true
}

// Throws where the specification returns a promise that has failed. https://streams.spec.whatwg.org/#writable-stream-default-writer-write
@(private)
writer_write :: proc "contextless" (d: ^Dom, writer: ^js.Host, chunk: Value) -> (p: Value, ok: bool) {
	vm := &d.vm
	stream := host_at(writer, WW_STREAM)
	c := host_at(stream, WS_CONTROLLER)
	js.keep(vm, js.object_value(stream))
	size, fine := chunk_size(vm, slot(c, RC_SIZE)^, chunk)
	if !fine {
		error := js.exception_take(vm) or_return
		sink_error_if_needed(d, c, error) or_return
		size = 1
	}
	if host_at(writer, WW_STREAM) != stream { // that function can do anything
		return js.UNDEFINED, js.throw_type(vm, "The writer was released")
	}
	state := state_of(stream)
	if state == .Errored || state == .Erroring && !writable_is_closing(stream) {
		return js.UNDEFINED, js.throw(vm, slot(stream, WS_ERROR)^)
	}
	if state != .Open || writable_is_closing(stream) {
		return js.UNDEFINED, js.throw_type(vm, "The stream is closed or closes")
	}
	p = pending(vm) or_return
	js.array_push(vm, queue_in(stream, WS_WRITES), p) or_return
	return p, sink_write(d, c, chunk, size)
}

// -- Its controller -- https://streams.spec.whatwg.org/#ws-default-controller-class

// Made when it is asked for, as most sinks never do
@(private)
sink_signal :: proc "contextless" (d: ^Dom, c: ^js.Host) -> (signal: ^js.Host, ok: bool) {
	if slot(c, WC_SIGNAL)^ == js.UNDEFINED {
		signal = signal_new(d) or_return
		slot(c, WC_SIGNAL)^ = js.object_value(signal)
	}
	return host_at(c, WC_SIGNAL), true
}

@(private)
sink_get_signal :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, c := this_record(vm, this, .Writable_Controller) or_return
	signal := sink_signal(d, c) or_return
	return js.object_value(signal), true
}

// https://streams.spec.whatwg.org/#ws-default-controller-error
@(private)
sink_error_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, c := this_record(vm, this, .Writable_Controller) or_return
	return js.UNDEFINED, sink_error_if_needed(d, c, js.arg(args, 0))
}

// https://streams.spec.whatwg.org/#writable-stream-default-controller-error-if-needed
@(private)
sink_error_if_needed :: proc "contextless" (d: ^Dom, c: ^js.Host, error: Value) -> bool {
	stream := host_at(c, RC_STREAM)
	if state_of(stream) != .Open {
		return true
	}
	js.keep(&d.vm, error)
	sink_forget(c)
	return writable_start_erroring(d, stream, error)
}

// https://streams.spec.whatwg.org/#writable-stream-default-controller-clear-algorithms
@(private)
sink_forget :: proc "contextless" (c: ^js.Host) {
	slot(c, RC_SOURCE)^ = js.int_value(i32(Sink.None))
	slot(c, RC_OBJECT)^, slot(c, RC_SIZE)^ = js.UNDEFINED, js.UNDEFINED
	slot(c, WC_WRITE)^, slot(c, WC_CLOSE)^, slot(c, WC_ABORT)^ = js.UNDEFINED, js.UNDEFINED, js.UNDEFINED
}

// https://streams.spec.whatwg.org/#writable-stream-default-controller-write
@(private)
sink_write :: proc "contextless" (d: ^Dom, c: ^js.Host, chunk: Value, size: f64) -> bool {
	vm := &d.vm
	if !queue_add(vm, c, chunk, size) {
		error := js.exception_take(vm) or_return
		return sink_error_if_needed(d, c, error)
	}
	stream := host_at(c, RC_STREAM)
	if !writable_is_closing(stream) && state_of(stream) == .Open {
		writable_press(d, stream) or_return
	}
	return sink_advance(d, c)
}

// Hands the next thing in the queue to the sink, if it has nothing to do.
// https://streams.spec.whatwg.org/#writable-stream-default-controller-advance-queue-if-needed
@(private)
sink_advance :: proc "contextless" (d: ^Dom, c: ^js.Host) -> bool {
	vm := &d.vm
	stream := host_at(c, RC_STREAM)
	if !flag(c, .Started) || slot(stream, WS_WRITING)^ != js.UNDEFINED {
		return true
	}
	if state_of(stream) == .Erroring {
		return writable_finish_erroring(d, stream)
	}
	queue := queue_in(c, RC_QUEUE)
	if queue_count(queue) == 0 {
		return true
	}
	object := js.keep(vm, slot(c, RC_OBJECT)^)
	sink := Sink(int_of(c, RC_SOURCE))
	chunk := queue.items[js.as_int(queue.items[0])] // it stays there until it is written
	p: Value
	if chunk == js.HOLE {
		slot(stream, WS_CLOSING)^, slot(stream, WS_CLOSE)^ = slot(stream, WS_CLOSE)^, js.UNDEFINED
		queue_next(vm, c)
		switch sink {
		case .None:      p = resolved(vm) or_return
		case .Script:    p = call_async(vm, slot(c, WC_CLOSE)^, object) or_return
		case .Transform: p = transform_flush(d, host_at(c, RC_OBJECT)) or_return
		}
		sink_forget(c)
		return after(d, p, .Sink_Closed, js.object_value(stream))
	}
	slot(stream, WS_WRITING)^ = queue_take(vm, queue_in(stream, WS_WRITES))
	switch sink {
	case .None:      p = resolved(vm) or_return
	case .Script:    p = call_async(vm, slot(c, WC_WRITE)^, object, chunk, js.object_value(c)) or_return
	case .Transform: p = transform_write(d, host_at(c, RC_OBJECT), chunk) or_return
	}
	return after(d, p, .Sink_Written, js.object_value(c))
}

// https://streams.spec.whatwg.org/#writable-stream-default-controller-process-write
@(private)
sink_written :: proc "contextless" (d: ^Dom, c: ^js.Host, error: Value, fine: bool) -> bool {
	vm := &d.vm
	stream := host_at(c, RC_STREAM)
	p := promise_in(js.keep(vm, slot(stream, WS_WRITING)^))
	slot(stream, WS_WRITING)^ = js.UNDEFINED
	if !fine {
		if state_of(stream) == .Open {
			sink_forget(c)
		}
		js.promise_reject(vm, p, error) or_return
		return writable_fail(d, stream, error)
	}
	js.promise_resolve(vm, p, js.UNDEFINED) or_return
	queue_next(vm, c)
	if !writable_is_closing(stream) && state_of(stream) == .Open {
		writable_press(d, stream) or_return
	}
	return sink_advance(d, c)
}

// https://streams.spec.whatwg.org/#writable-stream-finish-in-flight-close
@(private)
sink_closed :: proc "contextless" (d: ^Dom, stream: ^js.Host, error: Value, fine: bool) -> bool {
	vm := &d.vm
	p := promise_in(js.keep(vm, slot(stream, WS_CLOSING)^))
	abort := js.keep(vm, slot(stream, WS_ABORT)^)
	slot(stream, WS_CLOSING)^, slot(stream, WS_ABORT)^ = js.UNDEFINED, js.UNDEFINED
	if !fine {
		js.promise_reject(vm, p, error) or_return
		if abort != js.UNDEFINED {
			js.promise_reject(vm, promise_in(abort), error) or_return
		}
		return writable_fail(d, stream, error)
	}
	js.promise_resolve(vm, p, js.UNDEFINED) or_return
	if abort != js.UNDEFINED {
		js.promise_resolve(vm, promise_in(abort), js.UNDEFINED) or_return
	}
	slot(stream, RS_STATE)^, slot(stream, WS_ERROR)^ = js.int_value(i32(Stream_State.Closed)), js.UNDEFINED
	writer := host_at(stream, WS_WRITER)
	return writer == nil || js.promise_resolve(vm, promise_in(slot(writer, WW_CLOSED)^), js.UNDEFINED)
}

// -- Pipes -- https://streams.spec.whatwg.org/#readable-stream-pipe-to

@(private)
pipe_flag :: #force_inline proc "contextless" (h: ^js.Host, f: Pipe_Flag) -> bool {
	return f in transmute(Pipe_Flags)i32(int_of(h, PI_FLAGS))
}

@(private)
pipe_flag_set :: proc "contextless" (h: ^js.Host, f: Pipe_Flag, is_on: bool) {
	flags := transmute(Pipe_Flags)i32(int_of(h, PI_FLAGS))
	if is_on {
		flags += {f}
	} else {
		flags -= {f}
	}
	slot(h, PI_FLAGS)^ = js.int_value(transmute(i32)flags)
}

// https://streams.spec.whatwg.org/#dictdef-streampipeoptions
@(private)
pipe_options :: proc "contextless" (vm: ^VM, v: Value) -> (flags: Pipe_Flags, signal: Value, ok: bool) {
	options_check(vm, v) or_return
	if !js.is_object(v) {
		return {}, js.UNDEFINED, true
	}
	for name, i in ([3]string{"preventAbort", "preventCancel", "preventClose"}) {
		if is_on := option_get(vm, v, name) or_return; js.to_boolean(is_on) {
			flags += {Pipe_Flag(i)}
		}
	}
	signal = option_get(vm, v, "signal") or_return
	_, is_signal := host_in(signal, .Signal)
	return flags, js.keep(vm, signal), signal == js.UNDEFINED || is_signal || js.throw_type(vm, "'signal' is not an AbortSignal")
}

// https://streams.spec.whatwg.org/#rs-pipe-to
@(private)
readable_pipe_to :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	begin :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (p: Value, ok: bool) {
		d, source := this_record(vm, this, .Readable) or_return
		dest, is_stream := host_in(js.arg(args, 0), .Writable)
		if !is_stream {
			return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a WritableStream")
		}
		flags, signal := pipe_options(vm, js.arg(args, 1)) or_return
		return pipe_begin(d, source, dest, flags, signal)
	}
	return returned(vm, begin(vm, this, args))
}

// https://streams.spec.whatwg.org/#rs-pipe-through
@(private)
readable_pipe_through :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, source := this_record(vm, this, .Readable) or_return
	need(vm, args, 1) or_return
	options_check(vm, args[0]) or_return
	readable, writable := js.UNDEFINED, js.UNDEFINED
	is_readable, is_writable: bool
	dest: ^js.Host
	if js.is_object(args[0]) {
		readable = js.keep(vm, option_get(vm, args[0], "readable") or_return)
		_, is_readable = host_in(readable, .Readable)
		if is_readable {
			writable = js.keep(vm, option_get(vm, args[0], "writable") or_return)
			dest, is_writable = host_in(writable, .Writable)
		}
	}
	if !is_writable {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 has no 'readable' and 'writable' that are streams")
	}
	flags, signal := pipe_options(vm, js.arg(args, 1)) or_return
	p := pipe_begin(d, source, dest, flags, signal) or_return
	promise_in(p).is_handled = true
	return readable, true
}

@(private)
pipe_begin :: proc "contextless" (d: ^Dom, source, dest: ^js.Host, flags: Pipe_Flags, signal: Value) -> (p: Value, ok: bool) {
	vm := &d.vm
	unlocked_check(vm, source) or_return
	if slot(dest, WS_WRITER)^ != js.UNDEFINED {
		return js.UNDEFINED, js.throw_type(vm, "The stream to write to is locked")
	}
	reader := reader_new(d, source) or_return
	writer := writer_new(d, dest) or_return
	slot(source, RS_DISTURBED)^ = js.TRUE
	p = pending(vm) or_return
	none, zero := js.UNDEFINED, js.int_value(0)
	h := record_on(d, nil, .Pipe, &RECORD_CLASS, js.object_value(source), js.object_value(dest), js.object_value(reader), js.object_value(writer), p, signal,
		js.int_value(transmute(i32)flags), none, zero, none, zero) or_return
	if s, _ := js.as_host(signal); s != nil {
		if signal_is_done(s) {
			return p, pipe_end(d, h, .Both, slot(s, 1)^, true)
		}
		signal_follow(vm, s, js.object_value(h)) or_return
	}
	after(d, slot(reader, RR_CLOSED)^, .Pipe_Turn, js.object_value(h)) or_return
	after(d, slot(writer, WW_CLOSED)^, .Pipe_Turn, js.object_value(h)) or_return
	return p, pipe_turn(d, h)
}

// Looks at both ends, and asks for the next chunk if there is room for one.
@(private)
pipe_turn :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	vm := &d.vm
	if pipe_flag(h, .Ending) {
		return true
	}
	source, dest := host_at(h, PI_SOURCE), host_at(h, PI_DEST)
	none := js.UNDEFINED
	if state_of(source) == .Errored {
		return pipe_end(d, h, .None if pipe_flag(h, .Keeps_Abort) else .Abort, slot(source, RS_ERROR)^, true)
	}
	if state_of(dest) == .Errored {
		return pipe_end(d, h, .None if pipe_flag(h, .Keeps_Cancel) else .Cancel, slot(dest, WS_ERROR)^, true)
	}
	if state_of(source) == .Closed {
		return pipe_end(d, h, .None if pipe_flag(h, .Keeps_Close) else .Close, none, false)
	}
	if writable_is_closing(dest) || state_of(dest) == .Closed {
		error := type_error(vm, "The stream to write to is closed") or_return
		return pipe_end(d, h, .None if pipe_flag(h, .Keeps_Cancel) else .Cancel, error, true)
	}
	if pipe_flag(h, .Reading) || pipe_flag(h, .Holding) || state_of(dest) == .Erroring {
		return true
	}
	if queue_space(host_at(dest, WS_CONTROLLER)) <= 0 {
		return after(d, slot(host_at(h, PI_WRITER), WW_READY)^, .Pipe_Turn, js.object_value(h))
	}
	pipe_flag_set(h, .Reading, true)
	return reader_read(d, host_at(h, PI_READER), .Pipe, js.object_value(h))
}

// A chunk is there. It is written in a microtask of its own, so that `enqueue` never calls the sink.
@(private)
pipe_take :: proc "contextless" (d: ^Dom, h: ^js.Host, chunk: Value) -> bool {
	pipe_flag_set(h, .Reading, false)
	pipe_flag_set(h, .Holding, true)
	f := after_make(d, .Pipe_Chunk, js.object_value(h)) or_return
	return js.vm_queue_microtask(&d.vm, f, chunk, js.TRUE)
}

@(private)
pipe_write :: proc "contextless" (d: ^Dom, h: ^js.Host, chunk: Value) -> bool {
	if !pipe_flag(h, .Holding) {
		return true
	}
	p := returned(&d.vm, writer_write(d, host_at(h, PI_WRITER), chunk)) or_return
	promise_in(p).is_handled = true
	slot(h, PI_WRITE)^ = p
	pipe_flag_set(h, .Holding, false)
	if pipe_flag(h, .Ending) {
		return pipe_drain(d, h)
	}
	return pipe_turn(d, h)
}

// Reads no more, and ends with that once all that was read is written.
// https://streams.spec.whatwg.org/#rs-pipeTo-shutdown-with-action
@(private)
pipe_end :: proc "contextless" (d: ^Dom, h: ^js.Host, action: Pipe_Action, error: Value, has_error: bool) -> bool {
	if pipe_flag(h, .Ending) {
		return true
	}
	pipe_flag_set(h, .Ending, true)
	pipe_flag_set(h, .Has_Error, has_error)
	slot(h, PI_ACTION)^, slot(h, PI_ERROR)^ = js.int_value(i32(action)), error
	dest := host_at(h, PI_DEST)
	if state_of(dest) == .Open && !writable_is_closing(dest) {
		return pipe_flag(h, .Holding) || pipe_drain(d, h)
	}
	pipe_flag_set(h, .Holding, false) // Nothing can be written any more, so the chunk is lost.
	return pipe_act(d, h)
}

@(private)
pipe_drain :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	p := slot(h, PI_WRITE)^ // They are written in order, so this is all of them.
	if p == js.UNDEFINED { // Also a microtask then: a sink that is new has started by then, and hears of it before the source does.
		p = resolved(&d.vm) or_return
	}
	return after(d, p, .Pipe_Act, js.object_value(h))
}

@(private)
pipe_act :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	vm := &d.vm
	source, dest, error := host_at(h, PI_SOURCE), host_at(h, PI_DEST), slot(h, PI_ERROR)^
	asked: [2]Value
	count := 0
	switch Pipe_Action(int_of(h, PI_ACTION)) {
	case .None: return pipe_finish(d, h)
	case .Abort:
		asked[0], count = writable_abort(d, dest, error) or_return, 1
	case .Cancel:
		asked[0], count = readable_cancel(d, source, error) or_return, 1
	case .Close: // https://streams.spec.whatwg.org/#writable-stream-default-writer-close-with-error-propagation
		count = 1
		if writable_is_closing(dest) || state_of(dest) == .Closed {
			asked[0] = resolved(vm) or_return
		} else if state_of(dest) == .Errored {
			asked[0] = rejected(vm, slot(dest, WS_ERROR)^) or_return
		} else {
			asked[0] = writable_close(d, dest) or_return
		}
	case .Both:
		if !pipe_flag(h, .Keeps_Abort) {
			if state_of(dest) == .Open {
				asked[count] = writable_abort(d, dest, error) or_return
			} else {
				asked[count] = resolved(vm) or_return
			}
			count += 1
		}
		if !pipe_flag(h, .Keeps_Cancel) {
			if state_of(source) == .Open {
				asked[count] = readable_cancel(d, source, error) or_return
			} else {
				asked[count] = resolved(vm) or_return
			}
			count += 1
		}
		if count == 0 {
			asked[0], count = resolved(vm) or_return, 1
		}
	}
	slot(h, PI_LEFT)^ = js.int_value(i32(count))
	for p in asked[:count] {
		after(d, p, .Pipe_Acted, js.object_value(h)) or_return
	}
	return true
}

@(private)
pipe_acted :: proc "contextless" (d: ^Dom, h: ^js.Host, v: Value, fine: bool) -> bool {
	left := js.as_int(slot(h, PI_LEFT)^) - 1
	slot(h, PI_LEFT)^ = js.int_value(left)
	if fine {
		return left > 0 || pipe_finish(d, h)
	}
	if !pipe_flag(h, .Ended) {
		slot(h, PI_ERROR)^ = v
		pipe_flag_set(h, .Has_Error, true)
	}
	return pipe_finish(d, h)
}

// https://streams.spec.whatwg.org/#rs-pipeTo-finalize
@(private)
pipe_finish :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	vm := &d.vm
	if pipe_flag(h, .Ended) {
		return true
	}
	pipe_flag_set(h, .Ended, true)
	writer_release(d, host_at(h, PI_WRITER)) or_return
	reader_release(d, host_at(h, PI_READER)) or_return
	if signal := host_at(h, PI_SIGNAL); signal != nil {
		signal_leave(signal, js.object_value(h))
	}
	p := promise_in(slot(h, PI_PROMISE)^)
	if pipe_flag(h, .Has_Error) {
		return js.promise_reject(vm, p, slot(h, PI_ERROR)^)
	}
	return js.promise_resolve(vm, p, js.UNDEFINED)
}
