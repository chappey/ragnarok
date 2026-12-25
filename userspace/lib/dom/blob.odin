#+vet !unused-procedures
package dom

import "lib:fmt"
import "lib:js"

/*
Blob and File: bytes with a type, and a File also has a name. No script ever gets at the buffer that they are in, so it never
changes, and a request or an answer can have the same one.
https://w3c.github.io/FileAPI/

Left out: `stream()`, addresses by `URL.createObjectURL`, FileReader, `endings`, and files that the user picks in a page.
*/

// The slots of both. The name of a Blob is UNDEFINED.
@(private)
O_BYTES, O_TYPE, O_NAME, O_TIME :: 0, 1, 2, 3

@(private)
is_file :: #force_inline proc "contextless" (h: ^js.Host) -> bool {
	return slot(h, O_NAME)^ != js.UNDEFINED
}

@(private)
blob_new :: proc "contextless" (d: ^Dom, bytes, type: Value, name := js.UNDEFINED, time := js.UNDEFINED, proto: ^js.Object = nil) -> (value: Value, ok: bool) {
	on := proto
	if on == nil {
		on = proto_of(d, .Blob if name == js.UNDEFINED else .File) or_return
	}
	h := record_on(d, on, .Blob, &RECORD_CLASS, bytes, type, name, time) or_return
	return js.keep(&d.vm, js.object_value(h)), true
}

// In small letters, or empty if anything but ASCII is in it. https://w3c.github.io/FileAPI/#constructorBlob
@(private)
blob_type :: proc "contextless" (vm: ^VM, v: Value) -> (type: Value, ok: bool) {
	if v == js.UNDEFINED {
		return vm.names[.Empty], true
	}
	s := js.to_string(vm, v) or_return
	js.keep(vm, js.string_value(s))
	buffer: [256]u8
	text, fits := name_take(s, &buffer, true)
	if !fits {
		return vm.names[.Empty], true // our choice: no type is that long
	}
	for c in transmute([]u8)text {
		if c < 0x20 || c > 0x7E {
			return vm.names[.Empty], true
		}
	}
	type = text_value(vm, text) or_return
	return js.keep(vm, type), true
}

// All parts one after the other. https://w3c.github.io/FileAPI/#process-blob-parts
@(private)
parts_join :: proc "contextless" (d: ^Dom, v: Value) -> (bytes: Value, ok: bool) {
	vm := &d.vm
	list := js.array_new(vm)
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	if v != js.UNDEFINED {
		list = js.list_from(vm, v) or_return
		js.keep(vm, js.object_value(list))
	}
	// Texts are made first, as that can run a script, which could change a buffer that was measured already
	temps := vm.temps_count
	for i in 0 ..< int(list.count) {
		vm.temps_count = temps
		js.burn(vm, 1) or_return
		item := list.items[i]
		_, is_bytes := js.vm_bytes(item)
		_, is_blob := host_in(item, .Blob)
		if !is_bytes && !is_blob {
			s := js.to_string(vm, item) or_return
			list.items[i] = js.string_value(s)
		}
	}
	size := 0
	for i in 0 ..< int(list.count) {
		vm.temps_count = temps
		part := part_bytes(vm, list.items[i]) or_return
		size += len(part)
	}
	js.burn(vm, size >> 6) or_return
	b := js.vm_new_buffer(vm, size) or_return
	js.keep(vm, js.object_value(b))
	temps = vm.temps_count
	count := 0
	for i in 0 ..< int(list.count) {
		vm.temps_count = temps
		part := part_bytes(vm, list.items[i]) or_return
		count += copy(b.bytes[count:b.length], part)
	}
	return js.object_value(b), true
}

// Of a buffer, a text or a Blob
@(private)
part_bytes :: proc "contextless" (vm: ^VM, v: Value) -> (bytes: []u8, ok: bool) {
	if h, is_blob := host_in(v, .Blob); is_blob {
		return body_bytes(vm, slot(h, O_BYTES)^)
	}
	return body_bytes(vm, v)
}

@(private)
options_check :: proc "contextless" (vm: ^VM, v: Value) -> bool {
	return js.is_nullish(v) || js.is_object(v) || js.throw_type(vm, "The options are not an object")
}

@(private)
blob_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	bytes := parts_join(d, js.arg(args, 0)) or_return
	options := js.arg(args, 1)
	options_check(vm, options) or_return
	type := vm.names[.Empty]
	if js.is_object(options) {
		type = blob_type(vm, option_get(vm, options, "type") or_return) or_return
	}
	return blob_new(d, bytes, type, proto = proto)
}

@(private)
file_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	need(vm, args, 2) or_return
	proto := proto_for_new(vm) or_return
	bytes := parts_join(d, args[0]) or_return
	name := js.to_string(vm, args[1]) or_return
	js.keep(vm, js.string_value(name))
	options := js.arg(args, 2)
	options_check(vm, options) or_return
	type, time := vm.names[.Empty], file_now(d)
	if js.is_object(options) {
		if v := option_get(vm, options, "lastModified") or_return; v != js.UNDEFINED {
			number := js.to_number(vm, v) or_return
			time = js.number_value(whole(number))
		}
		type = blob_type(vm, option_get(vm, options, "type") or_return) or_return
	}
	return blob_new(d, bytes, type, js.string_value(name), time, proto)
}

@(private)
file_now :: proc "contextless" (d: ^Dom) -> Value {
	return js.number_value(whole(f64(d.vm.clock(d.vm.clock_user_ptr))) if d.vm.clock != nil else 0)
}

// Without what is behind the point, and 0 for what is no number
@(private="file")
whole :: proc "contextless" (number: f64) -> f64 {
	if number != number {
		return 0
	}
	return f64(i64(clamp(number, -(1 << 53), 1 << 53)))
}

@(private)
Blob_Get :: enum i32 {Size, Type, Name, Time, Folder}

@(private)
blob_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Blob_Get(js.as_int(vm.callee.data[0]))
	_, h := this_record(vm, this, .Blob) or_return
	if what >= .Name && !is_file(h) {
		return js.UNDEFINED, js.throw_type(vm, "Illegal invocation")
	}
	switch what {
	case .Size:
		bytes, _ := js.vm_bytes(slot(h, O_BYTES)^)
		return js.number_value(f64(len(bytes))), true
	case .Type:   return slot(h, O_TYPE)^, true
	case .Name:   return slot(h, O_NAME)^, true
	case .Time:   return slot(h, O_TIME)^, true
	case .Folder: return vm.names[.Empty], true
	}
	return
}

// https://w3c.github.io/FileAPI/#slice-blob
@(private)
blob_slice :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Blob) or_return
	bytes, _ := js.vm_bytes(slot(h, O_BYTES)^)
	size := len(bytes)
	place :: proc "contextless" (vm: ^VM, v: Value, usual, size: int) -> (at: int, ok: bool) {
		if v == js.UNDEFINED {
			return usual, true
		}
		number := whole(js.to_number(vm, v) or_return)
		if number < 0 {
			return int(max(number + f64(size), 0)), true
		}
		return int(min(number, f64(size))), true
	}
	from := place(vm, js.arg(args, 0), 0, size) or_return
	to := max(place(vm, js.arg(args, 1), size, size) or_return, from)
	type := blob_type(vm, js.arg(args, 2)) or_return
	js.burn(vm, (to - from) >> 6) or_return
	b := js.vm_new_buffer(vm, to - from) or_return
	js.keep(vm, js.object_value(b))
	bytes, _ = js.vm_bytes(slot(h, O_BYTES)^)
	copy(b.bytes[:b.length], bytes[from:to])
	return blob_new(d, js.object_value(b), type)
}

@(private)
blob_read :: proc "contextless" (vm: ^VM, this: Value, how: Body_As) -> (value: Value, ok: bool) {
	_, h := this_record(vm, this, .Blob) or_return
	return bytes_as(vm, slot(h, O_BYTES)^, how)
}

@(private)
blob_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, blob_read(vm, this, .Text))
}

@(private)
blob_buffer :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, blob_read(vm, this, .Buffer))
}

@(private)
blob_view :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, blob_read(vm, this, .Bytes))
}

// The body of an answer as a Blob, with the type that its header says
@(private)
blob_of :: proc "contextless" (d: ^Dom, body: Value, fields: ^js.Array) -> (value: Value, ok: bool) {
	vm := &d.vm
	name := text_value(vm, "content-type") or_return
	js.keep(vm, name)
	type := headers_find(vm, fields, js.as_string(name)) or_return
	js.keep(vm, type)
	type = blob_type(vm, type if type != js.NULL else js.UNDEFINED) or_return
	bytes := body
	if !js.is_object(body) { // nothing, or a text
		part: []u8
		if js.is_string(body) {
			part = body_bytes(vm, body) or_return
		}
		b := js.vm_new_buffer(vm, len(part)) or_return
		copy(b.bytes[:b.length], part)
		bytes = js.keep(vm, js.object_value(b))
	}
	return blob_new(d, bytes, type)
}

// What a form holds for a value: a text, or a File. https://xhr.spec.whatwg.org/#create-an-entry
@(private)
form_value :: proc "contextless" (d: ^Dom, v, name: Value) -> (value: Value, ok: bool) {
	vm := &d.vm
	h, is_blob := host_in(v, .Blob)
	if !is_blob {
		if name != js.UNDEFINED {
			return js.UNDEFINED, js.throw_type(vm, "Argument 2 is not a Blob")
		}
		s := js.to_string(vm, v) or_return
		return js.keep(vm, js.string_value(s)), true
	}
	called := js.UNDEFINED
	if name != js.UNDEFINED {
		s := js.to_string(vm, name) or_return
		called = js.keep(vm, js.string_value(s))
	} else if is_file(h) {
		return v, true
	} else {
		called = text_value(vm, "blob") or_return
		js.keep(vm, called)
	}
	return blob_new(d, slot(h, O_BYTES)^, slot(h, O_TYPE)^, called, slot(h, O_TIME)^ if is_file(h) else file_now(d))
}

@(private)
file_name :: proc "contextless" (vm: ^VM, h: ^js.Host) -> (name, type: string, ok: bool) {
	name = js.string_utf8(vm, js.as_string(slot(h, O_NAME)^)) or_return
	type = js.string_utf8(vm, js.as_string(slot(h, O_TYPE)^)) or_return
	return name, type if fmt.trim(type) != "" else "application/octet-stream", true
}
