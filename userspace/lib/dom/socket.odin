#+vet !unused-procedures
package dom

import "lib:cors"
import "lib:js"
import "lib:url"

/*
WebSocket. https://websockets.spec.whatwg.org/

The program has the connection: `Hooks.socket_open` begins one, and `socket_told` says what became of it. Whatever goes wrong,
a script hears the same, as the difference would tell it what is in the network of the user.
*/

SOCKETS_MOST :: 16 // our choice: that are not closed yet. The program may have fewer

@(private)
Socket :: struct {
	serial: u32, // 0: this place is free
	host:   ^js.Host,
}

Socket_News :: struct {
	kind:     enum u8 {Opened, Message, Closed},
	data:     []u8, // Opened: the protocol that the server chose. Message: all of it. Closed: the reason
	is_text:  bool,
	code:     u16, // of Closed
	failed:   bool, // it could not be opened, or broke, or had to be given up
	is_clean: bool, // both sides have said that it ends
}

// The slots of its record
@(private)
WS_URL, WS_STATE, WS_PROTOCOL, WS_BUFFERS, WS_WAITING, WS_SERIAL :: 0, 1, 2, 3, 4, 5

@(private)
Socket_State :: enum i32 {Connecting, Open, Closing, Closed}

@(private)
socket_state :: proc "contextless" (h: ^js.Host) -> Socket_State {
	return Socket_State(int_of(h, WS_STATE))
}

@(private)
sockets_mark :: proc "contextless" (d: ^Dom) {
	for s in d.sockets {
		if s.serial != 0 {
			js.vm_mark(&d.vm, js.object_value(s.host))
		}
	}
}

// https://websockets.spec.whatwg.org/#dom-websocket-websocket
@(private)
socket_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	need(vm, args, 1) or_return
	proto := proto_for_new(vm) or_return
	s := js.to_string(vm, args[0]) or_return
	js.keep(vm, js.string_value(s))
	protocols := protocols_take(d, js.arg(args, 1)) or_return
	js.keep(vm, protocols)
	buffer, whole: [url.BYTES_MOST]u8
	address, fine := address_of(d, buffer[:], js.string_utf8(vm, s) or_return)
	p := url.split(address)
	scheme := ""
	switch p.scheme {
	case "ws", "http":   scheme = "ws"
	case "wss", "https": scheme = "wss"
	}
	if !fine || scheme == "" || len(address) + 2 > len(whole) {
		return js.UNDEFINED, throw_dom(d, .Syntax, "That is no address for a WebSocket")
	}
	for c in transmute([]u8)address {
		if c == '#' {
			return js.UNDEFINED, throw_dom(d, .Syntax, "The address of a WebSocket cannot have a fragment")
		}
	}
	count := copy(whole[:], scheme)
	count += copy(whole[count:], address[len(p.scheme):])
	address = string(whole[:count])
	name := text_value(vm, address) or_return
	js.keep(vm, name)
	d.socket_serial = max((d.socket_serial + 1) & 0x3FFF_FFFF, 1) // so that it fits into an Int
	serial := d.socket_serial
	h := record_on(d, proto, .Socket, &RECORD_CLASS, name, js.int_value(i32(Socket_State.Connecting)), vm.names[.Empty], js.FALSE, js.int_value(0), js.int_value(i32(serial))) or_return
	result = js.keep(vm, js.object_value(h))
	for &one in d.sockets {
		if one.serial != 0 {
			continue
		}
		if d.hooks.socket_open == nil || !d.hooks.socket_open(d.hooks.user_ptr, serial, address, js.string_utf8(vm, js.as_string(protocols)) or_return) {
			break
		}
		one = {serial, h}
		return result, true
	}
	_ = later(d, socket_fail_run, result) or_return
	return result, true
}

// As the header has them, with a comma between two
@(private)
protocols_take :: proc "contextless" (d: ^Dom, v: Value) -> (text: Value, ok: bool) {
	vm := &d.vm
	list: ^js.Array
	if js.is_object(v) {
		list = js.list_from(vm, v) or_return
	} else {
		list = js.array_new(vm)
		(list != nil) or_return
		if v != js.UNDEFINED {
			js.keep(vm, js.object_value(list))
			js.array_push(vm, list, v) or_return
		}
	}
	js.keep(vm, js.object_value(list))
	all := js.as_string(vm.names[.Empty])
	comma := text_value(vm, ", ") or_return
	js.keep(vm, comma)
	for i in 0 ..< int(list.count) {
		s := js.to_string(vm, list.items[i]) or_return
		js.keep(vm, js.string_value(s))
		list.items[i] = js.string_value(s)
		is_right := cors.is_token(js.string_utf8(vm, s) or_return)
		js.burn(vm, i) or_return
		for other in list.items[:i] {
			is_right &&= !js.string_equal(vm, js.as_string(other), s)
		}
		if !is_right {
			return js.UNDEFINED, throw_dom(d, .Syntax, "A protocol of a WebSocket is no word, or is there twice")
		}
		if i > 0 {
			all = js.string_join(vm, all, js.as_string(comma))
			(all != nil) or_return
			js.keep(vm, js.string_value(all))
		}
		all = js.string_join(vm, all, s)
		(all != nil) or_return
		js.keep(vm, js.string_value(all))
	}
	return js.string_value(all), true
}

// One that was never begun
@(private)
socket_fail_run :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	h, _ := host_in(args[0], .Socket)
	return js.UNDEFINED, socket_end(of(vm), h, {kind = .Closed, code = 1006, failed = true})
}

// https://websockets.spec.whatwg.org/#dom-websocket-send
@(private)
socket_send :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Socket) or_return
	need(vm, args, 1) or_return
	v := args[0]
	_, is_bytes := js.vm_bytes(v)
	_, is_blob := host_in(v, .Blob)
	is_text := !is_bytes && !is_blob
	if is_text {
		s := js.to_string(vm, v) or_return
		v = js.string_value(s)
		js.keep(vm, v)
	}
	if socket_state(h) == .Connecting {
		return js.UNDEFINED, throw_dom(d, .Invalid_State, "The WebSocket is not open yet")
	}
	bytes := part_bytes(vm, v) or_return
	js.burn(vm, len(bytes) >> 6) or_return
	slot(h, WS_WAITING)^ = js.number_value(js.as_number(slot(h, WS_WAITING)^) + f64(len(bytes)))
	if socket_state(h) == .Open && d.hooks.socket_send != nil {
		d.hooks.socket_send(d.hooks.user_ptr, u32(int_of(h, WS_SERIAL)), is_text, bytes)
	}
	return js.UNDEFINED, true
}

// https://websockets.spec.whatwg.org/#dom-websocket-close
@(private)
socket_close :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Socket) or_return
	code := 0
	if v := js.arg(args, 0); v != js.UNDEFINED {
		n := js.to_number(vm, v) or_return
		if !(n == 1000 || n >= 2999.5 && n < 4999.5) { // [Clamp] rounds
			return js.UNDEFINED, throw_dom(d, .Invalid_Access, "The code has to be 1000, or from 3000 to 4999")
		}
		code = int(n + 0.5)
		if code < 3000 && code != 1000 {
			return js.UNDEFINED, throw_dom(d, .Invalid_Access, "The code has to be 1000, or from 3000 to 4999")
		}
	}
	reason := ""
	if v := js.arg(args, 1); v != js.UNDEFINED {
		s := js.to_string(vm, v) or_return
		js.keep(vm, js.string_value(s))
		reason = js.string_utf8(vm, s) or_return
		if len(reason) > 123 { // https://www.rfc-editor.org/rfc/rfc6455.html#section-5.5
			return js.UNDEFINED, throw_dom(d, .Syntax, "The reason has more than 123 bytes")
		}
		if code == 0 && reason != "" {
			code = 1000 // our choice: a reason needs a code before it
		}
	}
	if state := socket_state(h); state == .Closing || state == .Closed {
		return js.UNDEFINED, true
	}
	slot(h, WS_STATE)^ = js.int_value(i32(Socket_State.Closing))
	if d.hooks.socket_close != nil {
		d.hooks.socket_close(d.hooks.user_ptr, u32(int_of(h, WS_SERIAL)), u16(code), reason)
	}
	return js.UNDEFINED, true
}

// -- From the program, and not in the middle of a script --

// So many bytes that a script has sent are on their way.
socket_sent :: proc "contextless" (d: ^Dom, serial: u32, bytes: int) {
	for s in d.sockets {
		if serial != 0 && s.serial == serial {
			slot(s.host, WS_WAITING)^ = js.number_value(max(js.as_number(slot(s.host, WS_WAITING)^) - f64(bytes), 0))
		}
	}
}

@(private)
Socket_Told :: struct {
	host: ^js.Host,
	news: Socket_News,
}

socket_told :: proc "contextless" (d: ^Dom, serial: u32, news: Socket_News) {
	for &s in d.sockets {
		if serial == 0 || s.serial != serial {
			continue
		}
		told := Socket_Told{s.host, news}
		js.keep(&d.vm, js.object_value(s.host))
		if news.kind == .Closed {
			s = {}
		}
		if caught, threw, ok := guarded(d, socket_take, &told); ok && threw {
			complain(d, caught)
		}
		jobs_run(d)
		return
	}
}

// https://websockets.spec.whatwg.org/#feedback-from-the-protocol
@(private)
socket_take :: proc "contextless" (d: ^Dom, data: rawptr) -> bool {
	vm, told := &d.vm, (^Socket_Told)(data)
	h, news := told.host, told.news
	js.keep(vm, js.object_value(h))
	switch news.kind {
	case .Opened:
		if socket_state(h) != .Connecting {
			return true
		}
		protocol := text_value(vm, string(news.data)) or_return
		slot(h, WS_PROTOCOL)^, slot(h, WS_STATE)^ = protocol, js.int_value(i32(Socket_State.Open))
		return socket_event(d, h, .Event, "open")
	case .Message:
		if socket_state(h) != .Open {
			return true
		}
		content: Value
		if news.is_text {
			content = text_value(vm, string(news.data)) or_return
			js.keep(vm, content)
		} else {
			b := js.vm_new_buffer(vm, len(news.data)) or_return
			copy(b.bytes[:b.length], news.data)
			content = js.keep(vm, js.object_value(b))
			if slot(h, WS_BUFFERS)^ != js.TRUE {
				content = blob_new(d, content, vm.names[.Empty]) or_return
			}
		}
		buffer: [url.BYTES_MOST]u8
		address := js.string_utf8(vm, js.as_string(slot(h, WS_URL)^)) or_return
		origin := text_value(vm, origin_write(address, buffer[:])) or_return
		js.keep(vm, origin)
		return socket_event(d, h, .Message_Event, "message", {"data", content}, {"origin", origin})
	case .Closed: return socket_end(d, h, news)
	}
	return true
}

@(private)
socket_end :: proc "contextless" (d: ^Dom, h: ^js.Host, news: Socket_News) -> bool {
	slot(h, WS_STATE)^ = js.int_value(i32(Socket_State.Closed))
	if news.failed {
		socket_event(d, h, .Event, "error") or_return
	}
	reason := text_value(&d.vm, string(news.data)) or_return
	js.keep(&d.vm, reason)
	return socket_event(d, h, .Close_Event, "close", {"wasClean", js.bool_value(news.is_clean)}, {"code", js.int_value(i32(news.code))}, {"reason", reason})
}

@(private)
Event_Part :: struct {
	name:  string,
	value: Value,
}

@(private)
socket_event :: proc "contextless" (d: ^Dom, h: ^js.Host, which: Interface, name: string, parts: ..Event_Part) -> bool {
	type := text_value(&d.vm, name) or_return
	js.keep(&d.vm, type)
	e := event_make(d, which, type, {.Ready, .Trusted}) or_return
	for part in parts {
		field_put(e, which, part.name, part.value)
	}
	_ = dispatch(d, h, e) or_return
	return true
}

// -- What it says --

@(private)
socket_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := int(js.as_int(vm.callee.data[0]))
	_, h := this_record(vm, this, .Socket) or_return
	return slot(h, what)^, true
}

@(private)
socket_get_extensions :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, _ = this_record(vm, this, .Socket) or_return
	return vm.names[.Empty], true // the service asks for none
}

@(private)
socket_get_type :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Socket) or_return
	return text_value(vm, "arraybuffer" if slot(h, WS_BUFFERS)^ == js.TRUE else "blob")
}

// Anything else is not taken, as with every enumeration: https://webidl.spec.whatwg.org/#dfn-attribute-setter
@(private)
socket_set_type :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Socket) or_return
	s := arg_string(vm, args, 0) or_return
	switch js.string_utf8(vm, s) or_return {
	case "arraybuffer": slot(h, WS_BUFFERS)^ = js.TRUE
	case "blob":        slot(h, WS_BUFFERS)^ = js.FALSE
	}
	return js.UNDEFINED, true
}

@(private)
SOCKET_METHODS := [?]js.Method{{"close", socket_close, 0}, {"send", socket_send, 1}}
@(private)
SOCKET_ROWS := [?]js.Accessor_Row {
	{"url", socket_get, nil, i32(WS_URL)}, {"readyState", socket_get, nil, i32(WS_STATE)}, {"bufferedAmount", socket_get, nil, i32(WS_WAITING)},
	{"protocol", socket_get, nil, i32(WS_PROTOCOL)}, {"extensions", socket_get_extensions, nil, 0}, {"binaryType", socket_get_type, socket_set_type, 0},
}
@(private, rodata)
SOCKET_CONSTANTS := [?]js.Constant{{"CONNECTING", 0}, {"OPEN", 1}, {"CLOSING", 2}, {"CLOSED", 3}}