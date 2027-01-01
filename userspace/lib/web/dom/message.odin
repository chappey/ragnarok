#+vet !unused-procedures
package dom

import "lib:web/html"
import "lib:web/js"

/*
What a script leaves for later without a timer: messages to itself, and work for when nothing else is to do. Frameworks take
turns with the page by these. https://html.spec.whatwg.org/multipage/web-messaging.html
Each is a timer that is due at once, so they come in their order with the others.
*/

// Of the record of a port. There is one queue for each, as a port only gets its messages once it was started.
@(private)
P_OTHER, P_QUEUE, P_STARTED :: 0, 1, 2

// Runs a native with these arguments when the script is over.
@(private)
later :: proc "contextless" (d: ^Dom, native: js.Native_Proc, args: ..Value) -> (id: u32, ok: bool) {
	return later_by(d, 0, native, ..args)
}

// The same after so many milliseconds
@(private)
later_by :: proc "contextless" (d: ^Dom, wait: f64, native: js.Native_Proc, args: ..Value) -> (id: u32, ok: bool) {
	f := native_make(d, native) or_return
	list := js.array_of(&d.vm, ..args)
	(list != nil) or_return
	js.keep(&d.vm, js.object_value(list))
	d.timer_serial += 1
	id = d.timer_serial
	return id, timer_add(d, {callback = f, args = js.object_value(list), due = now(d) + wait, every = -1, id = id, order = id, depth = d.timer_depth + 1})
}

// The timer that `later_once` has made for this element, or nil, and whether there is room for another one. Half of the places
// are left for the timers of scripts.
@(private)
later_find :: proc "contextless" (d: ^Dom, id: Id, topic := Topic.Any) -> (at: ^Timer, has_room: bool) {
	ref := html.ref_of(doc(d), id)
	spend(d, TIMERS_MOST / 8)
	free := 0
	for &t in d.timers {
		if t.id != 0 && t.about == ref && t.topic == topic {
			at = &t
		}
		free += int(t.id == 0)
	}
	return at, free > TIMERS_MOST / 2 || at != nil
}

// The same as `later` for an event of an element, whose wrapper is the first argument. In place of one that is still on its way,
// and not at all if there are too many: that is no fault of the script, which may not even know of it.
@(private)
later_once :: proc "contextless" (d: ^Dom, id: Id, native: js.Native_Proc, args: ..Value, topic := Topic.Any) -> bool {
	at, has_room := later_find(d, id, topic)
	if !has_room {
		return true
	}
	if at != nil {
		at^ = {}
	}
	values: [4]Value
	values[0] = js.keep(&d.vm, wrap(d, id) or_return)
	count := 1 + copy(values[1:], args)
	serial, ok := later(d, native, ..values[:count])
	for &t in d.timers {
		if ok && t.id == serial {
			t.about, t.topic = html.ref_of(doc(d), id), topic
		}
	}
	return ok
}

@(private)
channel_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	ports: [2]^js.Host
	for &p in ports {
		queue := js.array_new(vm)
		(queue != nil) or_return
		js.keep(vm, js.object_value(queue))
		p = record_new(d, .Message_Port, .Port, &RECORD_CLASS, js.NULL, js.object_value(queue), js.FALSE) or_return
		js.keep(vm, js.object_value(p))
	}
	slot(ports[0], P_OTHER)^, slot(ports[1], P_OTHER)^ = js.object_value(ports[1]), js.object_value(ports[0])
	h := record_on(d, proto, .Channel, &RECORD_CLASS, js.object_value(ports[0]), js.object_value(ports[1])) or_return
	return js.object_value(h), true
}

@(private)
channel_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	which := int(js.as_int(vm.callee.data[0]))
	_, h := this_record(vm, this, .Channel) or_return
	return slot(h, which)^, true
}

// The copy of a message, and the ports that go along with it. Buffers can move too.
@(private)
message_take :: proc "contextless" (d: ^Dom, message, options: Value) -> (copied, ports: Value, ok: bool) {
	vm := &d.vm
	list, buffers := js.array_new(vm), Value(js.UNDEFINED)
	(list != nil) or_return
	ports = js.keep(vm, js.object_value(list))
	transfer := options
	if js.is_object(options) && !js.is_array(options) {
		transfer = option_get(vm, options, "transfer") or_return
	}
	if js.is_object(transfer) {
		from := js.list_from(vm, transfer) or_return
		js.keep(vm, js.object_value(from))
		others := js.array_new(vm)
		(others != nil) or_return
		js.keep(vm, js.object_value(others))
		for v in from.items[:from.count] {
			h, is_host := js.as_host(v)
			js.array_push(vm, list if is_host && what_of(h) == .Port else others, v) or_return
		}
		o := js.plain_new(vm)
		(o != nil) or_return
		buffers = js.keep(vm, js.object_value(o))
		js.define(vm, o, js.key_of(vm, "transfer") or_return, js.object_value(others)) or_return
	}
	both := [2]Value{message, buffers}
	copied = js.structured_clone(vm, js.UNDEFINED, both[:]) or_return
	return js.keep(vm, copied), ports, true
}

@(private)
message_send :: proc "contextless" (d: ^Dom, target: ^js.Host, data, ports: Value, source := js.UNDEFINED) -> bool {
	vm := &d.vm
	js.keep(vm, js.object_value(target))
	type := text_value(vm, "message") or_return
	js.keep(vm, type)
	e := event_make(d, .Message_Event, type, {.Ready, .Trusted}) or_return
	js.keep(vm, js.object_value(e))
	field_put(e, .Message_Event, "data", data)
	field_put(e, .Message_Event, "ports", ports)
	if source != js.UNDEFINED { // It is for a window.
		origin := address_part(vm, d.address, 8) or_return
		field_put(e, .Message_Event, "origin", origin)
		field_put(e, .Message_Event, "source", source)
	}
	_ = dispatch(d, target, e) or_return
	return true
}

@(private)
port_post :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_record(vm, this, .Port) or_return
	data, ports := message_take(d, args[0], js.arg(args, 1)) or_return
	other, is_open := js.as_host(slot(h, P_OTHER)^)
	if !is_open {
		return js.UNDEFINED, true
	}
	js.array_push_all(vm, (^js.Array)(js.as_object(slot(other, P_QUEUE)^)), data, ports) or_return
	if slot(other, P_STARTED)^ == js.TRUE {
		_ = later(d, port_run, js.object_value(other)) or_return
	}
	return js.UNDEFINED, true
}

// Gives a port the first of its messages.
@(private)
port_run :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	h, _ := js.as_host(args[0])
	queue := (^js.Array)(js.as_object(slot(h, P_QUEUE)^))
	if queue.count < 2 {
		return js.UNDEFINED, true
	}
	data, ports := queue.items[0], queue.items[1]
	js.keep(vm, data)
	js.keep(vm, ports)
	js.burn(vm, int(queue.count) / 16) or_return
	copy(queue.items[:queue.count - 2], queue.items[2:queue.count])
	queue.count -= 2
	queue.length = queue.count
	return js.UNDEFINED, message_send(of(vm), h, data, ports)
}

@(private)
port_start :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Port) or_return
	if slot(h, P_STARTED)^ == js.TRUE {
		return js.UNDEFINED, true
	}
	slot(h, P_STARTED)^ = js.TRUE
	waiting := (^js.Array)(js.as_object(slot(h, P_QUEUE)^)).count / 2
	for _ in 0 ..< waiting {
		_ = later(d, port_run, this) or_return
	}
	return js.UNDEFINED, true
}

@(private)
port_close :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Port) or_return
	if other, is_open := js.as_host(slot(h, P_OTHER)^); is_open {
		slot(other, P_OTHER)^ = js.NULL
	}
	slot(h, P_OTHER)^ = js.NULL
	return js.UNDEFINED, true
}

// `onmessage` starts it as well.
@(private)
port_handler_write :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_ = handler_write(vm, this, args) or_return
	return port_start(vm, this, {})
}

// https://html.spec.whatwg.org/multipage/web-messaging.html#dom-window-postmessage-options
@(private)
window_post :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d := of(vm)
	options, wanted := js.arg(args, 2), js.arg(args, 1)
	if js.is_object(wanted) {
		options = wanted
		wanted = option_get(vm, options, "targetOrigin") or_return
	}
	reaches := true
	if wanted != js.UNDEFINED {
		s := js.to_string(vm, wanted) or_return
		js.keep(vm, js.string_value(s))
		text := js.string_utf8(vm, s) or_return
		if text != "*" && text != "/" {
			theirs, ours: [512]u8
			whole, fine := address_of(d, d.origin_room[:], text)
			if !fine {
				return js.UNDEFINED, throw_dom(d, .Syntax, "That is no origin")
			}
			reaches = origin_write(whole, theirs[:]) == origin_write(d.address, ours[:])
		}
	}
	from := window_running(d)
	w := window_in(this if !js.is_nullish(this) else js.object_value(from))
	if w != nil && slot(w, W_DOCUMENT)^ == js.NULL {
		reaches = false // nobody listens there
	}
	data, ports := message_take(d, args[0], options) or_return
	if reaches {
		_ = later(d, window_message_run, data, ports, js.object_value(w) if w != nil else js.NULL, target_shown(d, js.object_value(from))) or_return
	}
	return js.UNDEFINED, true
}

@(private)
window_message_run :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	w := window_in(args[2])
	return js.UNDEFINED, message_send(of(vm), w if w != nil else of(vm).names, args[0], args[1], args[3])
}

// -- requestIdleCallback -- https://w3c.github.io/requestidlecallback/

@(private)
IDLE_MS :: 10 // our choice: what a callback may think that it has

@(private)
window_request_idle :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !js.is_callable(js.arg(args, 0)) {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a function")
	}
	id := later(of(vm), idle_run, args[0]) or_return
	return js.int_value(i32(id)), true
}

@(private)
idle_run :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	deadline := js.vm_new_object(vm)
	(deadline != nil) or_return
	js.keep(vm, js.object_value(deadline))
	prop(vm, deadline, "didTimeout", js.FALSE) or_return
	f := js.vm_define_native(vm, deadline, "timeRemaining", idle_left) or_return
	f.data[0] = js.number_value(now(d) + IDLE_MS)
	return js.call(vm, args[0], js.vm_global(vm), js.object_value(deadline))
}

@(private)
idle_left :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	end := js.to_number(vm, vm.callee.data[0]) or_return
	return js.number_value(max(end - now(of(vm)), 0)), true
}

@(private)
prop :: proc "contextless" (vm: ^VM, h: ^js.Object, name: string, v: Value) -> bool {
	js.keep(vm, v)
	return js.define(vm, h, js.key_of(vm, name) or_return, v)
}
