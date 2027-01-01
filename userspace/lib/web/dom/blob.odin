#+vet !unused-procedures
package dom

import "lib:encoding/hex"
import "lib:strings"
import "lib:web/js"

/*
Blob and File: bytes with a type, and a File also has a name. No script ever gets at the buffer that they are in, so it never
changes, and a request or an answer can have the same one.
https://w3c.github.io/FileAPI/

Left out: `endings`, and files that the user picks in a page. An address of a Blob is only for `fetch` and
XMLHttpRequest: pictures, scripts and downloads do not take one.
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

// https://w3c.github.io/FileAPI/#stream-method-algo
@(private)
blob_stream :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Blob) or_return
	stream := bytes_stream(d, slot(h, O_BYTES)^) or_return
	return js.object_value(stream), true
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
	return name, type if strings.trim(type) != "" else "application/octet-stream", true
}

// -- Addresses of Blobs -- https://w3c.github.io/FileAPI/#url

@(private)
BLOB_SCHEME :: "blob:"

@(private)
blob_address_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	_, is_blob := host_in(args[0], .Blob)
	if !is_blob {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a Blob")
	}
	d := of(vm)
	if d.blobs == nil {
		d.blobs = js.array_new(vm)
		(d.blobs != nil) or_return
	}
	result = js.keep(vm, blob_address_new(d) or_return)
	return result, js.array_push_all(vm, d.blobs, result, args[0])
}

// An address that nothing has yet
@(private)
blob_address_new :: proc "contextless" (d: ^Dom) -> (address: Value, ok: bool) {
	d.blob_serial += 1
	// Nobody but this page can use it, so a number is as good as a random UUID.
	buffer: [512 + 48]u8
	count := copy(buffer[:], BLOB_SCHEME)
	count += len(origin_write(d.address, buffer[count:512]))
	count += copy(buffer[count:], "/00000000-0000-4000-8000-")
	count += len(hex.format(buffer[count:][:12], u64(d.blob_serial)))
	return text_value(&d.vm, string(buffer[:count]))
}

// Where it is among those that have an address, or -1
@(private)
blob_place :: proc "contextless" (d: ^Dom, address: ^js.String) -> int {
	for i := 0; d.blobs != nil && i + 1 < int(d.blobs.count); i += 2 {
		spend(d, 1)
		if js.string_equal(&d.vm, js.as_string(d.blobs.items[i]), address) {
			return i
		}
	}
	return -1
}

@(private)
blob_at :: proc "contextless" (d: ^Dom, address: ^js.String) -> (blob: ^js.Host) {
	if at := blob_place(d, address); at >= 0 {
		blob, _ = host_in(d.blobs.items[at + 1], .Blob)
	}
	return
}

@(private)
blob_address_end :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d := of(vm)
	s := arg_string(vm, args, 0) or_return
	if at := blob_place(d, s); at >= 0 {
		copy(d.blobs.items[at:d.blobs.count], d.blobs.items[at + 2:d.blobs.count])
		d.blobs.count -= 2
		d.blobs.length = d.blobs.count
	}
	return js.UNDEFINED, true
}

// Answers a request for such an address, when the script is over. https://fetch.spec.whatwg.org/#scheme-fetch
@(private)
blob_ask :: proc "contextless" (d: ^Dom, c: ^Call) -> bool {
	vm := &d.vm
	address := text_value(vm, c.address) or_return
	js.keep(vm, address)
	at := blob_place(d, js.as_string(address))
	if at < 0 || c.method != "GET" {
		return js.throw_type(vm, "Failed to fetch")
	}
	_ = later(d, blob_answer, js.int_value(i32(c.serial)), address, d.blobs.items[at + 1]) or_return
	return true
}

@(private)
blob_answer :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	h, _ := host_in(args[2], .Blob)
	type := js.string_utf8(vm, js.as_string(slot(h, O_TYPE)^)) or_return
	fields: [32 + 256]u8
	count := 0
	if type != "" {
		count = copy(fields[:], "content-type: ")
		count += copy(fields[count:len(fields) - 2], type)
		count += copy(fields[count:], "\r\n")
	}
	answer := Answer {
		is_there = true, kind = .Basic, status = 200, fields = string(fields[:count]),
		address  = js.string_utf8(vm, js.as_string(args[1])) or_return,
		body     = body_bytes(vm, slot(h, O_BYTES)^) or_return,
	}
	for &a in d.asks {
		if serial := u32(js.as_int(args[0])); serial != 0 && a.serial == serial {
			one := Arrived{a, &answer}
			a = {}
			return js.UNDEFINED, answer_take(d, &one)
		}
	}
	return js.UNDEFINED, true
}

// -- FileReader -- https://w3c.github.io/FileAPI/#APIASynch

// The slots of its record. The number grows with each that it begins, so that one that was given up is not told.
@(private)
F_STATE, F_RESULT, F_ERROR, F_SERIAL :: 0, 1, 2, 3

@(private)
Read_As :: enum i32 {Buffer, Text, Address, Latin}

@(private)
file_reader_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := proto_for_new(vm) or_return
	h := record_on(of(vm), proto, .File_Reader, &RECORD_CLASS, js.int_value(0), js.NULL, js.NULL, js.int_value(0)) or_return
	return js.object_value(h), true
}

@(private)
file_reader_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := int(js.as_int(vm.callee.data[0]))
	_, h := this_record(vm, this, .File_Reader) or_return
	return slot(h, what)^, true
}

@(private="file")
file_reader_begin :: proc "contextless" (vm: ^VM, this: Value, args: []Value, how: Read_As) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .File_Reader) or_return
	_, is_blob := host_in(js.arg(args, 0), .Blob)
	if !is_blob {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a Blob")
	}
	if int_of(h, F_STATE) == 1 {
		return js.UNDEFINED, throw_dom(d, .Invalid_State, "It reads another one")
	}
	serial := js.int_value(i32(int_of(h, F_SERIAL)) + 1)
	slot(h, F_STATE)^, slot(h, F_RESULT)^, slot(h, F_ERROR)^, slot(h, F_SERIAL)^ = js.int_value(1), js.NULL, js.NULL, serial
	_ = later(d, file_reader_run, this, args[0], js.int_value(i32(how)), serial) or_return
	return js.UNDEFINED, true
}

@(private)
file_reader_buffer :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return file_reader_begin(vm, this, args, .Buffer)}
@(private)
file_reader_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return file_reader_begin(vm, this, args, .Text)}
@(private)
file_reader_address :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return file_reader_begin(vm, this, args, .Address)}
@(private)
file_reader_latin :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return file_reader_begin(vm, this, args, .Latin)}

@(private)
file_reader_run :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	h, _ := host_in(args[0], .File_Reader)
	blob, _ := host_in(args[1], .Blob)
	is_mine :: proc "contextless" (h: ^js.Host, serial: Value) -> bool { // a listener may have given it up, or read another
		return slot(h, F_SERIAL)^ == serial
	}
	if !is_mine(h, args[3]) {
		return js.UNDEFINED, true
	}
	bytes := body_bytes(vm, slot(blob, O_BYTES)^) or_return
	size := len(bytes)
	xhr_tell(d, h, "loadstart", 0, size) or_return
	if is_mine(h, args[3]) && size > 0 {
		xhr_tell(d, h, "progress", size, size) or_return
	}
	if !is_mine(h, args[3]) {
		return js.UNDEFINED, true
	}
	value: Value
	switch Read_As(js.as_int(args[2])) {
	case .Buffer: value = bytes_as(vm, slot(blob, O_BYTES)^, .Buffer) or_return
	case .Text:   value = bytes_text(vm, bytes) or_return
	case .Address: // https://w3c.github.io/FileAPI/#readAsDataURL
		type := js.as_string(slot(blob, O_TYPE)^)
		head := text_value(vm, "data:") or_return
		js.keep(vm, head)
		kind := slot(blob, O_TYPE)^
		if type.length == 0 {
			kind = text_value(vm, "application/octet-stream") or_return
			js.keep(vm, kind)
		}
		comma := text_value(vm, ";base64,") or_return
		js.keep(vm, comma)
		digits := js.base64_text(vm, bytes) or_return
		js.keep(vm, digits)
		all := js.as_string(head)
		for part in ([3]Value{kind, comma, digits}) {
			all = js.string_join(vm, all, js.as_string(part))
			(all != nil) or_return
			js.keep(vm, js.string_value(all))
		}
		value = js.string_value(all)
	case .Latin: // one character for each byte
		js.burn(vm, size >> 4) or_return
		b := js.vm_new_buffer(vm, 2 * size) or_return
		js.keep(vm, js.object_value(b))
		at := 0
		for c in bytes {
			if c >= 0x80 {
				b.bytes[at] = 0xC0 | c >> 6
				at += 1
			}
			b.bytes[at] = c if c < 0x80 else 0x80 | c & 0x3F
			at += 1
		}
		value = text_value(vm, string(b.bytes[:at])) or_return
	}
	slot(h, F_STATE)^, slot(h, F_RESULT)^ = js.int_value(2), value
	xhr_tell(d, h, "load", size, size) or_return
	if is_mine(h, args[3]) {
		xhr_tell(d, h, "loadend", size, size) or_return
	}
	return js.UNDEFINED, true
}

@(private)
file_reader_abort :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .File_Reader) or_return
	slot(h, F_RESULT)^ = js.NULL
	if int_of(h, F_STATE) != 1 {
		return js.UNDEFINED, true
	}
	serial := js.int_value(i32(int_of(h, F_SERIAL)) + 1)
	slot(h, F_STATE)^, slot(h, F_SERIAL)^ = js.int_value(2), serial
	slot(h, F_ERROR)^ = error_make(d, .Abort, "The script gave it up") or_return
	xhr_tell(d, h, "abort") or_return
	if slot(h, F_SERIAL)^ == serial {
		xhr_tell(d, h, "loadend") or_return
	}
	return js.UNDEFINED, true
}

@(private, rodata)
FILE_READER_METHODS := [?]js.Method {
	{"abort", file_reader_abort, 0}, {"readAsArrayBuffer", file_reader_buffer, 1}, {"readAsBinaryString", file_reader_latin, 1}, {"readAsDataURL", file_reader_address, 1},
	{"readAsText", file_reader_text, 1},
}
@(private)
FILE_READER_ROWS := [?]js.Accessor_Row{{"readyState", file_reader_get, nil, i32(F_STATE)}, {"result", file_reader_get, nil, i32(F_RESULT)}, {"error", file_reader_get, nil, i32(F_ERROR)}}
@(private, rodata)
FILE_READER_CONSTANTS := [?]js.Constant{{"EMPTY", 0}, {"LOADING", 1}, {"DONE", 2}}
