#+vet !unused-procedures
package dom

import "lib:draw"
import "lib:web/canvas"
import "lib:web/js"

/*
OffscreenCanvas: a canvas without an element, which workers have as well. Its context is the one of canvas.odin.
https://html.spec.whatwg.org/multipage/canvas.html#the-offscreencanvas-interface

Left out: `transferToImageBitmap`, `transferControlToOffscreen`, one in a message, and text in a worker, which has no fonts.
*/

@(private)
OFF_WIDTH, OFF_HEIGHT, OFF_CONTEXT :: 0, 1, 2

@(private = "file")
SIZE_MOST :: 1 << 53 - 1 // what [EnforceRange] allows. Above the limits of canvas.odin there are no pixels

// A whole number from `least` to `most`, as [EnforceRange] wants it. https://webidl.spec.whatwg.org/#EnforceRange
@(private)
number_enforced :: proc "contextless" (vm: ^VM, v: Value, least, most: int) -> (number: int, ok: bool) {
	f := js.to_number(vm, v) or_return
	if !(f > f64(least) - 1 && f < f64(most) + 1) {
		return 0, js.throw_type(vm, "A number is out of range")
	}
	return int(f), true
}

@(private)
offscreen_size :: proc "contextless" (h: ^js.Host) -> (size: [2]int) {
	for &one, i in size {
		one = int(js.as_number(slot(h, OFF_WIDTH + i)^))
	}
	return
}

@(private)
offscreen_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	proto := proto_for_new(vm) or_return
	width := number_enforced(vm, args[0], 0, SIZE_MOST) or_return
	height := number_enforced(vm, args[1], 0, SIZE_MOST) or_return
	h := record_on(of(vm), proto, .Offscreen, &RECORD_CLASS, js.number_value(f64(width)), js.number_value(f64(height)), js.UNDEFINED) or_return
	return js.object_value(h), true
}

@(private = "file")
offscreen_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	which := int(js.as_int(vm.callee.data[0]))
	_, h := this_record(vm, this, .Offscreen) or_return
	return slot(h, which)^, true
}

@(private = "file")
offscreen_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	which := int(js.as_int(vm.callee.data[0]))
	_, h := this_record(vm, this, .Offscreen) or_return
	size := number_enforced(vm, js.arg(args, 0), 0, SIZE_MOST) or_return
	slot(h, which)^ = js.number_value(f64(size))
	if drawing, has := js.as_host(slot(h, OFF_CONTEXT)^); has {
		context_resized(drawing)
	}
	return js.UNDEFINED, true
}

// https://html.spec.whatwg.org/multipage/canvas.html#dom-offscreencanvas-getcontext
@(private = "file")
offscreen_context :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_record(vm, this, .Offscreen) or_return
	buffer: [16]u8
	switch js.string_text(arg_string(vm, args, 0) or_return, buffer[:]) {
	case "2d":
	case "bitmaprenderer", "webgl", "webgl2", "webgpu": return js.NULL, true
	case: return js.UNDEFINED, js.throw_type(vm, "There is no such context")
	}
	space, type := canvas.Space.Srgb, Color_Type.Unorm8
	if options := js.arg(args, 1); js.is_object(options) {
		space = space_option(vm, options, .Srgb) or_return
		type = color_type_option(vm, options) or_return
	}
	if slot(h, OFF_CONTEXT)^ == js.UNDEFINED {
		made := context_make(d, this, .Offscreen_Context, space, type) or_return
		slot(h, OFF_CONTEXT)^ = js.object_value(made)
	}
	return slot(h, OFF_CONTEXT)^, true
}

// https://html.spec.whatwg.org/multipage/canvas.html#dom-offscreencanvas-converttoblob
@(private = "file")
offscreen_blob :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	blob, good := offscreen_file(vm, this)
	return promised(vm, blob, good)
}

@(private = "file")
offscreen_file :: proc "contextless" (vm: ^VM, this: Value) -> (blob: Value, ok: bool) {
	d, _ := this_record(vm, this, .Offscreen) or_return
	s, good := source_for(d, this, .Srgb) // which is what a PNG without a profile has
	if !good {
		js.exception_take(vm) or_return
		return js.UNDEFINED, throw_dom(d, .Index_Size, "The canvas is empty")
	}
	if s.is_foreign {
		return js.UNDEFINED, throw_dom(d, .Security, "The canvas has a picture of another site")
	}
	from: draw.Surface
	if s.is_there {
		from = draw.surface(raw_data(s.pixels), s.pitch, s.size.x, s.size.y)
	}
	file, size := surface_file(d, from, s.size) or_return
	if file == nil {
		return js.UNDEFINED, throw_dom(d, .Index_Size, "The canvas has no pixels")
	}
	return file_blob(d, file, size)
}

@(private, rodata)
OFFSCREEN_METHODS := [?]js.Method{{"convertToBlob", offscreen_blob, 0}, {"getContext", offscreen_context, 1}}
@(private)
OFFSCREEN_ROWS := [?]js.Accessor_Row{{"width", offscreen_get, offscreen_set, OFF_WIDTH}, {"height", offscreen_get, offscreen_set, OFF_HEIGHT}}
