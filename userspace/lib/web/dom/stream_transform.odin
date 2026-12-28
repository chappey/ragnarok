package dom

import "lib:web/js"

/*
Two streams of which one gets what was written to the other, changed on the way: TransformStream, and TextDecoderStream and
TextEncoderStream, which have one inside. As in stream.odin, the procedures are the operations of the specification.
https://streams.spec.whatwg.org/#ts https://encoding.spec.whatwg.org/#interface-textdecoderstream
*/

// The slots of the records
@(private)
TS_READABLE, TS_WRITABLE, TS_CONTROLLER, TS_PRESSED, TS_CHANGE :: 0, 1, 2, 3, 4
@(private)
TC_STREAM, TC_HOW, TC_OBJECT, TC_TRANSFORM, TC_FLUSH, TC_CANCEL, TC_FINISH :: 0, 1, 2, 3, 4, 5, 6 // of its controller
@(private)
TT_STREAM, TT_CODER :: 0, 1 // of the two for text: the TransformStream, and a TextDecoder or half of a character

// What is done to the chunks. What it needs is in TC_OBJECT, TC_TRANSFORM, TC_FLUSH and TC_CANCEL.
@(private)
Transformer :: enum i32 {
	None,
	Script, // the object that a script gave, and three functions or UNDEFINED. Without `transform` the chunks stay as they are.
	Decode, // the record of a TextDecoderStream
	Encode, // the same of a TextEncoderStream
}

// `started` is the promise that both sides wait for. https://streams.spec.whatwg.org/#initialize-transform-stream
@(private)
transform_new :: proc "contextless" (d: ^Dom, writes, reads: Strategy, started: Value, how: Transformer, object, transform, flush, cancel: Value, proto: ^js.Object = nil) -> (stream: ^js.Host, ok: bool) {
	vm := &d.vm
	on := proto
	if on == nil {
		on = proto_of(d, .Transform_Stream) or_return
	}
	none := js.UNDEFINED
	change := pending(vm) or_return
	stream = record_on(d, on, .Transform, &RECORD_CLASS, none, none, none, js.TRUE, change) or_return
	both := js.object_value(stream)
	writable := writable_new(d, writes.most, writes.size, .Transform, both, none, none, none) or_return
	slot(stream, TS_WRITABLE)^ = js.object_value(writable)
	writable_start(d, writable, started) or_return
	readable := readable_new(d, reads.most, reads.size, .Transform, both, none, none) or_return
	slot(stream, TS_READABLE)^ = js.object_value(readable)
	readable_start(d, readable, started) or_return
	c := record_new(d, .Transform_Controller, .Transform_Controller, &RECORD_CLASS, both, js.int_value(i32(how)), object, transform, flush, cancel, none) or_return
	slot(stream, TS_CONTROLLER)^ = js.object_value(c)
	return stream, true
}

// https://streams.spec.whatwg.org/#ts-constructor
@(private)
transform_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	object := js.arg(args, 0)
	if object != js.UNDEFINED && !js.is_object(object) {
		return js.UNDEFINED, js.throw_type(vm, "The transformer is not an object")
	}
	writes := strategy_read(vm, js.arg(args, 1)) or_return
	reads := strategy_read(vm, js.arg(args, 2)) or_return
	cancel, flush, start, transform := js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, js.UNDEFINED
	if object != js.UNDEFINED {
		cancel = option_function(vm, object, "cancel") or_return
		flush = option_function(vm, object, "flush") or_return
		reads_type := option_get(vm, object, "readableType") or_return
		start = option_function(vm, object, "start") or_return
		transform = option_function(vm, object, "transform") or_return
		writes_type := option_get(vm, object, "writableType") or_return
		if reads_type != js.UNDEFINED || writes_type != js.UNDEFINED {
			return js.UNDEFINED, js.throw_range(vm, "A transformer cannot have types yet")
		}
	}
	reads.most = strategy_most(vm, reads, 0) or_return
	writes.most = strategy_most(vm, writes, 1) or_return
	started := pending(vm) or_return
	stream := transform_new(d, writes, reads, started, .Script, object, transform, flush, cancel, proto) or_return
	given := js.UNDEFINED
	if start != js.UNDEFINED {
		given = js.call(vm, start, object, slot(stream, TS_CONTROLLER)^) or_return
	}
	js.promise_resolve(vm, promise_in(started), given) or_return
	return js.object_value(stream), true
}

// `readable` and `writable`, also of the two for text
@(private)
transform_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	which := int(js.as_int(vm.callee.data[0]))
	h, _ := js.as_host(this)
	if h != nil && (what_of(h) == .Text_Decoder || what_of(h) == .Text_Encoder) {
		h = host_at(h, TT_STREAM)
	} else {
		_, h = this_record(vm, this, .Transform) or_return
	}
	return slot(h, which)^, true
}

@(private)
transform_source :: #force_inline proc "contextless" (stream: ^js.Host) -> ^js.Host {
	return host_at(host_at(stream, TS_READABLE), RS_CONTROLLER)
}

@(private)
transform_sink :: #force_inline proc "contextless" (stream: ^js.Host) -> ^js.Host {
	return host_at(host_at(stream, TS_WRITABLE), WS_CONTROLLER)
}

// https://streams.spec.whatwg.org/#transform-stream-set-backpressure
@(private)
transform_press :: proc "contextless" (d: ^Dom, stream: ^js.Host, is_pressed: bool) -> bool {
	js.promise_resolve(&d.vm, promise_in(slot(stream, TS_CHANGE)^), js.UNDEFINED) or_return
	slot(stream, TS_CHANGE)^ = pending(&d.vm) or_return
	slot(stream, TS_PRESSED)^ = js.bool_value(is_pressed)
	return true
}

// https://streams.spec.whatwg.org/#transform-stream-error
@(private)
transform_error :: proc "contextless" (d: ^Dom, stream: ^js.Host, error: Value) -> bool {
	source_error(d, transform_source(stream), error) or_return
	return transform_error_writable(d, stream, error)
}

// https://streams.spec.whatwg.org/#transform-stream-error-writable-and-unblock-write
@(private)
transform_error_writable :: proc "contextless" (d: ^Dom, stream: ^js.Host, error: Value) -> bool {
	transform_forget(host_at(stream, TS_CONTROLLER))
	sink_error_if_needed(d, transform_sink(stream), error) or_return
	return slot(stream, TS_PRESSED)^ == js.FALSE || transform_press(d, stream, false)
}

// -- Its controller -- https://streams.spec.whatwg.org/#ts-default-controller-class

@(private)
transform_get_desired :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, c := this_record(vm, this, .Transform_Controller) or_return
	return source_desired(transform_source(host_at(c, TC_STREAM))), true
}

@(private)
transform_enqueue_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, c := this_record(vm, this, .Transform_Controller) or_return
	return js.UNDEFINED, transform_enqueue(d, host_at(c, TC_STREAM), js.arg(args, 0))
}

@(private)
transform_error_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, c := this_record(vm, this, .Transform_Controller) or_return
	return js.UNDEFINED, transform_error(d, host_at(c, TC_STREAM), js.arg(args, 0))
}

// https://streams.spec.whatwg.org/#transform-stream-default-controller-terminate
@(private)
transform_terminate :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, c := this_record(vm, this, .Transform_Controller) or_return
	stream := host_at(c, TC_STREAM)
	source_close(d, transform_source(stream)) or_return
	error := type_error(vm, "The transform was terminated") or_return
	return js.UNDEFINED, transform_error_writable(d, stream, error)
}

// https://streams.spec.whatwg.org/#transform-stream-default-controller-clear-algorithms
@(private)
transform_forget :: proc "contextless" (c: ^js.Host) {
	slot(c, TC_HOW)^ = js.int_value(i32(Transformer.None))
	slot(c, TC_OBJECT)^, slot(c, TC_TRANSFORM)^, slot(c, TC_FLUSH)^, slot(c, TC_CANCEL)^ = js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, js.UNDEFINED
}

// https://streams.spec.whatwg.org/#transform-stream-default-controller-enqueue
@(private)
transform_enqueue :: proc "contextless" (d: ^Dom, stream: ^js.Host, chunk: Value) -> bool {
	vm := &d.vm
	c := transform_source(stream)
	source_open_check(vm, c) or_return
	if !source_enqueue(d, c, chunk) {
		error := js.exception_take(vm) or_return
		transform_error_writable(d, stream, error) or_return
		return js.throw(vm, slot(host_at(stream, TS_READABLE), RS_ERROR)^)
	}
	if !source_should_pull(c) && slot(stream, TS_PRESSED)^ == js.FALSE {
		return transform_press(d, stream, true)
	}
	return true
}

// -- What the two sides ask it --

// https://streams.spec.whatwg.org/#transform-stream-default-sink-write-algorithm
@(private)
transform_write :: proc "contextless" (d: ^Dom, stream: ^js.Host, chunk: Value) -> (p: Value, ok: bool) {
	if slot(stream, TS_PRESSED)^ == js.FALSE {
		return transform_perform(d, stream, chunk)
	}
	p = pending(&d.vm) or_return
	return p, after_list(d, slot(stream, TS_CHANGE)^, .Transform_Free, js.object_value(stream), chunk, p)
}

// There is room for what comes out now.
@(private)
transform_free :: proc "contextless" (d: ^Dom, stream: ^js.Host, chunk, p: Value) -> bool {
	writable := host_at(stream, TS_WRITABLE)
	if state_of(writable) == .Erroring {
		return js.promise_reject(&d.vm, promise_in(p), slot(writable, WS_ERROR)^)
	}
	done := transform_perform(d, stream, chunk) or_return
	return js.promise_resolve(&d.vm, promise_in(p), done)
}

// https://streams.spec.whatwg.org/#transform-stream-default-controller-perform-transform
@(private)
transform_perform :: proc "contextless" (d: ^Dom, stream: ^js.Host, chunk: Value) -> (p: Value, ok: bool) {
	vm := &d.vm
	c := host_at(stream, TS_CONTROLLER)
	object := slot(c, TC_OBJECT)^
	done: Value
	how := Transformer(int_of(c, TC_HOW))
	if f := slot(c, TC_TRANSFORM)^; how == .Script && f != js.UNDEFINED {
		done = call_async(vm, f, object, chunk, js.object_value(c)) or_return
	} else {
		fine := true
		h, _ := js.as_host(object)
		switch how {
		case .None:
		case .Script: fine = transform_enqueue(d, stream, chunk)
		case .Decode: fine = text_decode(d, h, chunk, true)
		case .Encode: fine = text_encode(d, h, chunk)
		}
		done = resolved(vm) or_return if fine else returned(vm, js.UNDEFINED, false) or_return
	}
	p = pending(vm) or_return
	return p, after_list(d, done, .Transformed, js.object_value(stream), p)
}

// The promise for the end, and whether it is a new one: only the first of the three below decides about it.
@(private)
transform_finish :: proc "contextless" (vm: ^VM, stream: ^js.Host) -> (p: Value, is_new: bool, ok: bool) {
	finish := slot(host_at(stream, TS_CONTROLLER), TC_FINISH)
	if finish^ != js.UNDEFINED {
		return js.keep(vm, finish^), false, true
	}
	finish^ = pending(vm) or_return
	return finish^, true, true
}

@(private)
transform_tell_cancel :: proc "contextless" (d: ^Dom, stream: ^js.Host, reason: Value) -> (p: Value, ok: bool) {
	c := host_at(stream, TS_CONTROLLER)
	p = call_async(&d.vm, slot(c, TC_CANCEL)^, slot(c, TC_OBJECT)^, reason) or_return
	transform_forget(c)
	return p, true
}

// https://streams.spec.whatwg.org/#transform-stream-default-sink-abort-algorithm
@(private)
transform_abort :: proc "contextless" (d: ^Dom, stream: ^js.Host, reason: Value) -> (p: Value, ok: bool) {
	is_new: bool
	p, is_new = transform_finish(&d.vm, stream) or_return
	if !is_new {
		return p, true
	}
	asked := transform_tell_cancel(d, stream, reason) or_return
	return p, after_list(d, asked, .Transform_Aborted, js.object_value(stream), reason)
}

// https://streams.spec.whatwg.org/#transform-stream-default-source-cancel
@(private)
transform_cancel :: proc "contextless" (d: ^Dom, stream: ^js.Host, reason: Value) -> (p: Value, ok: bool) {
	is_new: bool
	p, is_new = transform_finish(&d.vm, stream) or_return
	if !is_new {
		return p, true
	}
	asked := transform_tell_cancel(d, stream, reason) or_return
	return p, after_list(d, asked, .Transform_Cancelled, js.object_value(stream), reason)
}

// https://streams.spec.whatwg.org/#transform-stream-default-sink-close-algorithm
@(private)
transform_flush :: proc "contextless" (d: ^Dom, stream: ^js.Host) -> (p: Value, ok: bool) {
	vm := &d.vm
	is_new: bool
	p, is_new = transform_finish(vm, stream) or_return
	if !is_new {
		return p, true
	}
	c := host_at(stream, TS_CONTROLLER)
	object := slot(c, TC_OBJECT)^
	h, _ := js.as_host(object)
	asked: Value
	fine := true
	#partial switch Transformer(int_of(c, TC_HOW)) {
	case .Script: asked = call_async(vm, slot(c, TC_FLUSH)^, object, js.object_value(c)) or_return
	case .Decode: fine = text_decode(d, h, js.UNDEFINED, false)
	case .Encode: fine = text_encode(d, h, js.UNDEFINED, true)
	}
	if asked == js.UNDEFINED {
		asked = resolved(vm) or_return if fine else returned(vm, js.UNDEFINED, false) or_return
	}
	transform_forget(c)
	return p, after(d, asked, .Transform_Flushed, js.object_value(stream))
}

// What the first of them has led to. `other` is the side that has not asked, and its error counts if it has one.
@(private)
transform_end :: proc "contextless" (d: ^Dom, stream: ^js.Host, what: After, v: Value, fine: bool, reason := js.UNDEFINED) -> bool {
	vm := &d.vm
	p := promise_in(slot(host_at(stream, TS_CONTROLLER), TC_FINISH)^)
	other, error := host_at(stream, TS_READABLE), RS_ERROR
	if what == .Transform_Cancelled {
		other, error = host_at(stream, TS_WRITABLE), WS_ERROR
	}
	if fine && state_of(other) == .Errored {
		return js.promise_reject(vm, p, slot(other, error)^)
	}
	#partial switch what {
	case .Transform_Aborted:
		source_error(d, transform_source(stream), reason if fine else v) or_return
	case .Transform_Flushed:
		if fine {
			source_close(d, transform_source(stream)) or_return
		} else {
			source_error(d, transform_source(stream), v) or_return
		}
	case .Transform_Cancelled:
		sink_error_if_needed(d, transform_sink(stream), reason if fine else v) or_return
		if slot(stream, TS_PRESSED)^ == js.TRUE {
			transform_press(d, stream, false) or_return
		}
	}
	return js.promise_resolve(vm, p, js.UNDEFINED) if fine else js.promise_reject(vm, p, v)
}

// -- Text --

@(private)
text_stream_new :: proc "contextless" (d: ^Dom, h: ^js.Host, how: Transformer) -> bool {
	none := js.UNDEFINED
	stream := transform_new(d, {1, none}, {0, none}, none, how, js.object_value(h), none, none, none) or_return
	slot(h, TT_STREAM)^ = js.object_value(stream)
	return true
}

// https://encoding.spec.whatwg.org/#dom-textdecoderstream
@(private)
text_decoder_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	decoder := js.text_decoder_new(vm, js.arg(args, 0), js.arg(args, 1)) or_return
	h := record_on(d, proto, .Text_Decoder, &RECORD_CLASS, js.UNDEFINED, js.object_value(decoder)) or_return
	return js.object_value(h), text_stream_new(d, h, .Decode)
}

// https://encoding.spec.whatwg.org/#dom-textencoderstream
@(private)
text_encoder_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	h := record_on(d, proto, .Text_Encoder, &RECORD_CLASS, js.UNDEFINED, js.UNDEFINED) or_return
	return js.object_value(h), text_stream_new(d, h, .Encode)
}

// `encoding`, `fatal` and `ignoreBOM`
@(private)
text_stream_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	which := js.as_int(vm.callee.data[0])
	h, _ := js.as_host(this)
	if which > 0 || h == nil || what_of(h) != .Text_Encoder {
		_, h = this_record(vm, this, .Text_Decoder) or_return
		decoder := (^js.Text_Decoder)(js.as_object(slot(h, TT_CODER)^))
		switch which {
		case 1: return js.bool_value(decoder.is_fatal), true
		case 2: return js.bool_value(decoder.keeps_mark), true
		}
	}
	return text_value(vm, "utf-8")
}

// https://encoding.spec.whatwg.org/#decode-and-enqueue-a-chunk https://encoding.spec.whatwg.org/#flush-and-enqueue
@(private)
text_decode :: proc "contextless" (d: ^Dom, h: ^js.Host, chunk: Value, goes_on: bool) -> bool {
	vm := &d.vm
	if _, is_bytes := js.vm_bytes(chunk); !is_bytes && goes_on {
		return js.throw_type(vm, "The chunk is not an ArrayBuffer or a view of one")
	}
	decoder := (^js.Text_Decoder)(js.as_object(slot(h, TT_CODER)^))
	text := js.text_decode(vm, decoder, chunk, goes_on) or_return
	return js.as_string(text).length == 0 || transform_enqueue(d, host_at(h, TT_STREAM), text)
}

// A chunk can end in the middle of a character, whose first half waits for the next one then. Without a chunk it waits no more.
// https://encoding.spec.whatwg.org/#encode-and-enqueue-a-chunk https://encoding.spec.whatwg.org/#encode-and-flush
@(private)
text_encode :: proc "contextless" (d: ^Dom, h: ^js.Host, chunk: Value, is_end := false) -> bool {
	vm := &d.vm
	half := slot(h, TT_CODER)
	s := js.as_string(vm.names[.Empty])
	if !is_end {
		s = js.to_string(vm, chunk) or_return
		js.keep(vm, js.string_value(s))
	}
	if half^ != js.UNDEFINED && (is_end || s.length > 0) {
		first := js.string_unit(vm, u16(js.as_int(half^)))
		(first != nil) or_return
		half^ = js.UNDEFINED
		s = js.string_join(vm, first, s)
		(s != nil) or_return
	}
	if s.length == 0 {
		return true
	}
	text := js.string_utf8(vm, s) or_return // where halves are U+FFFD already
	if last := js.unit_at(s, int(s.length) - 1); !is_end && last >= 0xD800 && last < 0xDC00 {
		half^ = js.int_value(i32(last))
		text = text[:len(text) - 3]
	}
	if len(text) == 0 {
		return true
	}
	view := bytes_view(vm, transmute([]u8)text) or_return
	return transform_enqueue(d, host_at(h, TT_STREAM), view)
}

// An Uint8Array with a buffer of its own
@(private)
bytes_view :: proc "contextless" (vm: ^VM, bytes: []u8) -> (view: Value, ok: bool) {
	js.burn(vm, len(bytes) >> 6) or_return
	b := js.vm_new_buffer(vm, len(bytes)) or_return
	copy(b.bytes[:b.length], bytes)
	made := js.vm_new_view(vm, .Uint8, b, 0, len(bytes)) or_return
	return js.object_value(made), true
}
