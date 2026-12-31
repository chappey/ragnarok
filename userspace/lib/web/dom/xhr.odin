#+vet !unused-procedures
package dom

import "lib:encoding/charset"
import "lib:web/cors"
import "lib:web/js"
import "lib:web/viewer"

/*
XMLHttpRequest, on top of what fetch.odin has. https://xhr.spec.whatwg.org/

The answer comes at once, so there is one `progress` for all of it. Left out: requests that the script waits for, which
fail, and `document` as the type of an answer.
*/

// The slots of its record
@(private)
X_STATE, X_SENT, X_SERIAL, X_METHOD, X_URL, X_HEADERS, X_UPLOAD, X_TYPE, X_TIMEOUT, X_WITH, X_WAITS, X_STATUS, X_BODY, X_FIELDS, X_FINAL, X_RESULT, X_MIME :: 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16

@(private)
Xhr_State :: enum i32 {Unsent, Opened, Headers, Loading, Done}

@(private, rodata)
XHR_TYPES := [?]string{"", "text", "json", "arraybuffer", "blob"}

@(private)
xhr_state :: proc "contextless" (h: ^js.Host) -> Xhr_State {
	return Xhr_State(int_of(h, X_STATE))
}

@(private)
xhr_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	upload := record_new(d, .Xhr_Upload, .Target, &RECORD_CLASS) or_return
	js.keep(vm, js.object_value(upload))
	zero := js.int_value(0)
	h := record_on(d, proto, .Xhr, &RECORD_CLASS, zero, js.FALSE, zero, js.NULL, js.NULL, js.NULL, js.object_value(upload), zero, zero, js.FALSE,
		js.FALSE, zero, js.NULL, js.NULL, vm.names[.Empty], js.UNDEFINED, js.UNDEFINED) or_return
	return js.object_value(h), true
}

// Nothing of an answer is there
@(private)
xhr_clear :: proc "contextless" (d: ^Dom, h: ^js.Host) {
	serial := u32(int_of(h, X_SERIAL))
	slot(h, X_SERIAL)^, slot(h, X_SENT)^ = js.int_value(0), js.FALSE
	slot(h, X_STATUS)^, slot(h, X_BODY)^, slot(h, X_FIELDS)^ = js.int_value(0), js.NULL, js.NULL
	slot(h, X_FINAL)^, slot(h, X_RESULT)^ = d.vm.names[.Empty], js.UNDEFINED
	ask_forget(d, serial)
}

@(private)
xhr_open :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Xhr) or_return
	need(vm, args, 2) or_return
	s := js.to_string(vm, args[0]) or_return
	text := js.string_utf8(vm, s) or_return
	if !cors.is_token(text) {
		return js.UNDEFINED, throw_dom(d, .Syntax, "That is no valid HTTP method")
	}
	if cors.is_forbidden_method(text) {
		return js.UNDEFINED, throw_dom(d, .Security, "That method is not allowed")
	}
	method := method_take(vm, js.string_value(s)) or_return
	js.keep(vm, method)
	address, fine := call_address(d, args[1])
	if !fine {
		if vm.error == .Thrown {
			error_forget(vm)
			throw_dom(d, .Syntax, "That is no valid address")
		}
		return js.UNDEFINED, false
	}
	js.keep(vm, address)
	fields := js.array_new(vm)
	(fields != nil) or_return
	xhr_clear(d, h)
	slot(h, X_METHOD)^, slot(h, X_URL)^, slot(h, X_HEADERS)^ = method, address, js.object_value(fields)
	slot(h, X_WAITS)^ = js.bool_value(len(args) > 2 && !js.to_boolean(args[2]))
	if xhr_state(h) != .Opened {
		return js.UNDEFINED, xhr_turn(d, h, .Opened)
	}
	return js.UNDEFINED, true
}

@(private)
xhr_set_header :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Xhr) or_return
	need(vm, args, 2) or_return
	if xhr_state(h) != .Opened || slot(h, X_SENT)^ == js.TRUE {
		return js.UNDEFINED, throw_dom(d, .Invalid_State, "The request is not open")
	}
	name, value: Value
	name, ok = field_name(vm, args[0])
	if ok {
		js.keep(vm, name)
		value, ok = field_value(vm, args[1])
	}
	if !ok {
		if vm.error == .Thrown {
			error_forget(vm)
			throw_dom(d, .Syntax, "That is no valid header")
		}
		return js.UNDEFINED, false
	}
	js.keep(vm, value)
	a, b := js.string_utf8(vm, js.as_string(name)) or_return, js.string_utf8(vm, js.as_string(value)) or_return
	if cors.is_forbidden(a, b) {
		return js.UNDEFINED, true
	}
	list := (^js.Array)(js.as_object(slot(h, X_HEADERS)^))
	js.array_push_all(vm, list, name, value) or_return
	all := headers_find(vm, list, js.as_string(name)) or_return // a second one goes behind the first
	js.keep(vm, all)
	return js.UNDEFINED, pair_set(vm, list, name, all)
}

@(private)
xhr_send :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Xhr) or_return
	if xhr_state(h) != .Opened || slot(h, X_SENT)^ == js.TRUE {
		return js.UNDEFINED, throw_dom(d, .Invalid_State, "The request is not open")
	}
	if slot(h, X_WAITS)^ == js.TRUE {
		return js.UNDEFINED, throw_dom(d, .Network, "A request that the script waits for is not supported")
	}
	c := Call {
		address     = js.string_utf8(vm, js.as_string(slot(h, X_URL)^)) or_return,
		method      = js.string_utf8(vm, js.as_string(slot(h, X_METHOD)^)) or_return,
		credentials = .Include if slot(h, X_WITH)^ == js.TRUE else .Same_Origin,
		timeout_ms  = u32(int_of(h, X_TIMEOUT)),
	}
	fields := (^js.Array)(js.as_object(slot(h, X_HEADERS)^))
	body := js.NULL
	if v := js.arg(args, 0); !js.is_nullish(v) && c.method != "GET" && c.method != "HEAD" {
		type: Value
		body, type = body_take(d, v) or_return
		if type != js.UNDEFINED {
			name := text_value(vm, "content-type") or_return
			js.keep(vm, name)
			if pair_find(vm, fields, js.as_string(name)) < 0 {
				js.array_push_all(vm, fields, name, type) or_return
			}
		}
	}
	slot(h, X_SENT)^ = js.TRUE
	serial, taken := ask_send(d, c, fields, body, js.object_value(h), nil)
	if !taken && vm.error != .Thrown {
		return
	}
	error_forget(vm)
	if !taken { // which the script hears of once it is over, as if a server had been asked
		d.ask_serial = max(d.ask_serial + 1, 1) & 0x3FFF_FFFF
		serial = max(d.ask_serial, 1)
	}
	slot(h, X_SERIAL)^ = js.int_value(i32(serial))
	if !taken {
		_ = later(d, xhr_lost, js.object_value(h), js.int_value(i32(serial))) or_return
	}
	return js.UNDEFINED, xhr_tell(d, h, "loadstart")
}

// Nobody was asked, and it was not given up or opened again since.
@(private = "file")
xhr_lost :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	h, _ := js.as_host(args[0])
	if int_of(h, X_SERIAL) != int(js.as_int(args[1])) {
		return js.UNDEFINED, true
	}
	return js.UNDEFINED, xhr_fail(of(vm), h, "error")
}

@(private)
xhr_abort :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Xhr) or_return
	state, was_sent := xhr_state(h), slot(h, X_SENT)^ == js.TRUE
	xhr_clear(d, h)
	if state == .Opened && was_sent || state == .Headers || state == .Loading {
		xhr_fail(d, h, "abort") or_return
	}
	if xhr_state(h) == .Done {
		slot(h, X_STATE)^ = js.int_value(i32(Xhr_State.Unsent))
	}
	return js.UNDEFINED, true
}

@(private)
xhr_turn :: proc "contextless" (d: ^Dom, h: ^js.Host, state: Xhr_State) -> bool {
	slot(h, X_STATE)^ = js.int_value(i32(state))
	type := text_value(&d.vm, "readystatechange") or_return
	e := event_make(d, .Event, type, {.Ready, .Trusted}) or_return
	_ = dispatch(d, h, e) or_return
	return true
}

@(private)
xhr_tell :: proc "contextless" (d: ^Dom, h: ^js.Host, name: string, loaded := 0, total := 0) -> bool {
	type := text_value(&d.vm, name) or_return
	js.keep(&d.vm, type)
	e := event_make(d, .Progress_Event, type, {.Ready, .Trusted}) or_return
	field_put(e, .Progress_Event, "loaded", js.number_value(f64(loaded)))
	field_put(e, .Progress_Event, "total", js.number_value(f64(total)))
	field_put(e, .Progress_Event, "lengthComputable", js.bool_value(total > 0))
	_ = dispatch(d, h, e) or_return
	return true
}

// https://xhr.spec.whatwg.org/#request-error-steps
@(private)
xhr_fail :: proc "contextless" (d: ^Dom, h: ^js.Host, name: string) -> bool {
	slot(h, X_SENT)^, slot(h, X_SERIAL)^ = js.FALSE, js.int_value(0)
	xhr_turn(d, h, .Done) or_return
	if xhr_state(h) == .Done {
		xhr_tell(d, h, name) or_return
	}
	if xhr_state(h) == .Done {
		xhr_tell(d, h, "loadend") or_return
	}
	return true
}

@(private)
xhr_answered :: proc "contextless" (d: ^Dom, h: ^js.Host, serial: u32, a: ^Answer) -> bool {
	vm := &d.vm
	if u32(int_of(h, X_SERIAL)) != serial {
		return true
	}
	if !a.is_there {
		return xhr_fail(d, h, "timeout" if a.timed_out else "error")
	}
	fields := js.array_new(vm)
	(fields != nil) or_return
	js.keep(vm, js.object_value(fields))
	fields_read(vm, fields, a.fields) or_return
	address := text_value(vm, a.address) or_return
	js.keep(vm, address)
	b := js.vm_new_buffer(vm, len(a.body)) or_return
	copy(b.bytes[:b.length], a.body)
	slot(h, X_FIELDS)^, slot(h, X_BODY)^, slot(h, X_FINAL)^ = js.object_value(fields), js.object_value(b), address
	slot(h, X_STATUS)^ = js.int_value(i32(a.status))
	is_mine :: proc "contextless" (h: ^js.Host, serial: u32) -> bool { // a listener may have given it up, or opened it again
		return u32(int_of(h, X_SERIAL)) == serial
	}
	size := len(a.body)
	xhr_turn(d, h, .Headers) or_return
	if is_mine(h, serial) && size > 0 {
		xhr_turn(d, h, .Loading) or_return
	}
	if is_mine(h, serial) {
		xhr_tell(d, h, "progress", size, size) or_return
	}
	if is_mine(h, serial) {
		slot(h, X_SENT)^ = js.FALSE
		xhr_turn(d, h, .Done) or_return
	}
	if is_mine(h, serial) {
		xhr_tell(d, h, "load", size, size) or_return
	}
	if is_mine(h, serial) {
		xhr_tell(d, h, "loadend", size, size) or_return
	}
	return true
}

// -- What it says --

@(private)
xhr_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := int(js.as_int(vm.callee.data[0]))
	_, h := this_record(vm, this, .Xhr) or_return
	if what == X_TYPE {
		return text_value(vm, XHR_TYPES[int_of(h, X_TYPE)])
	}
	return slot(h, what)^, true
}

@(private)
xhr_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := int(js.as_int(vm.callee.data[0]))
	d, h := this_record(vm, this, .Xhr) or_return
	v := js.arg(args, 0)
	switch what {
	case X_TIMEOUT:
		number := js.to_int32(vm, v) or_return
		slot(h, what)^ = js.int_value(max(number, 0))
	case X_WITH:
		if state := xhr_state(h); state > .Opened || slot(h, X_SENT)^ == js.TRUE {
			return js.UNDEFINED, throw_dom(d, .Invalid_State, "The request was sent")
		}
		slot(h, what)^ = js.bool_value(js.to_boolean(v))
	case X_TYPE:
		if xhr_state(h) >= .Loading {
			return js.UNDEFINED, throw_dom(d, .Invalid_State, "The answer is there")
		}
		s := js.to_string(vm, v) or_return
		text := js.string_utf8(vm, s) or_return
		for one, i in XHR_TYPES { // another word changes nothing
			if one == text {
				slot(h, what)^ = js.int_value(i32(i))
			}
		}
	}
	return js.UNDEFINED, true
}

@(private)
xhr_mime :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Xhr) or_return
	if xhr_state(h) >= .Loading {
		return js.UNDEFINED, throw_dom(d, .Invalid_State, "The answer is there")
	}
	s := arg_string(vm, args, 0) or_return
	slot(h, X_MIME)^ = js.string_value(s)
	return js.UNDEFINED, true
}

// The answer as text, in the encoding that its type says. https://xhr.spec.whatwg.org/#text-response
@(private)
xhr_text :: proc "contextless" (vm: ^VM, h: ^js.Host) -> (text: Value, ok: bool) {
	if xhr_state(h) < .Loading || slot(h, X_BODY)^ == js.NULL {
		return vm.names[.Empty], true
	}
	if js.is_string(slot(h, X_RESULT)^) {
		return slot(h, X_RESULT)^, true
	}
	bytes := body_bytes(vm, slot(h, X_BODY)^) or_return
	type := slot(h, X_MIME)^
	if type == js.UNDEFINED {
		name := text_value(vm, "content-type") or_return
		js.keep(vm, name)
		type = headers_find(vm, (^js.Array)(js.as_object(slot(h, X_FIELDS)^)), js.as_string(name)) or_return
		js.keep(vm, type)
	}
	encoding := charset.Encoding.Unknown
	if js.is_string(type) {
		said := js.string_utf8(vm, js.as_string(type)) or_return
		_, encoding = viewer.type_read(said)
	}
	if encoding == .Unknown || encoding == .Utf8 {
		text = bytes_text(vm, bytes) or_return
	} else {
		js.burn(vm, len(bytes) >> 4) or_return
		b := js.vm_new_buffer(vm, 3 * len(bytes) + 4) or_return
		js.keep(vm, js.object_value(b))
		count, _ := charset.decode(b.bytes[:b.length], bytes, encoding, keeps_lines = true)
		text = text_value(vm, string(b.bytes[:count])) or_return
	}
	slot(h, X_RESULT)^ = text
	return text, true
}

@(private)
xhr_get_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Xhr) or_return
	if int_of(h, X_TYPE) > 1 {
		return js.UNDEFINED, throw_dom(d, .Invalid_State, "responseType is not text")
	}
	return xhr_text(vm, h)
}

@(private)
xhr_get_response :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Xhr) or_return
	type := int_of(h, X_TYPE)
	if type < 2 {
		return xhr_text(vm, h)
	}
	if xhr_state(h) != .Done || slot(h, X_BODY)^ == js.NULL {
		return js.NULL, true
	}
	if slot(h, X_RESULT)^ != js.UNDEFINED {
		return slot(h, X_RESULT)^, true
	}
	if type == 3 {
		slot(h, X_RESULT)^ = slot(h, X_BODY)^
		return slot(h, X_BODY)^, true
	}
	if type == 4 {
		value := blob_of(d, slot(h, X_BODY)^, (^js.Array)(js.as_object(slot(h, X_FIELDS)^))) or_return
		slot(h, X_RESULT)^ = value
		return value, true
	}
	bytes := body_bytes(vm, slot(h, X_BODY)^) or_return
	text := bytes_text(vm, bytes) or_return
	js.keep(vm, text)
	value, fine := js.json_read(vm, text)
	if !fine {
		(vm.error == .Thrown) or_return
		error_forget(vm)
		value = js.NULL
	}
	slot(h, X_RESULT)^ = value
	return value, true
}

// Servers of today send no words with a status, and those of the others are not told.
@(private)
xhr_get_words :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return vm.names[.Empty], true
}

@(private)
xhr_get_xml :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return js.NULL, true
}

@(private)
xhr_get_header :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Xhr) or_return
	need(vm, args, 1) or_return
	name, fine := field_name(vm, args[0])
	if !fine {
		(vm.error == .Thrown) or_return
		error_forget(vm)
		return js.NULL, true
	}
	if slot(h, X_FIELDS)^ == js.NULL || xhr_state(h) < .Headers {
		return js.NULL, true
	}
	js.keep(vm, name)
	return headers_find(vm, (^js.Array)(js.as_object(slot(h, X_FIELDS)^)), js.as_string(name))
}

@(private)
xhr_get_headers :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Xhr) or_return
	if slot(h, X_FIELDS)^ == js.NULL || xhr_state(h) < .Headers {
		return vm.names[.Empty], true
	}
	list := headers_sorted(vm, (^js.Array)(js.as_object(slot(h, X_FIELDS)^))) or_return
	colon, end := text_value(vm, ": ") or_return, text_value(vm, "\r\n") or_return
	js.keep(vm, colon)
	js.keep(vm, end)
	all := js.as_string(vm.names[.Empty])
	for i := 0; i + 1 < int(list.count); i += 2 {
		js.burn(vm, 1) or_return
		for part in ([4]Value{list.items[i], colon, list.items[i + 1], end}) {
			all = js.string_join(vm, all, js.as_string(part))
			(all != nil) or_return
			js.keep(vm, js.string_value(all))
		}
	}
	return js.string_value(all), true
}
