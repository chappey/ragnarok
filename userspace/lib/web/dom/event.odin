#+vet !unused-procedures
package dom

import "lib:fmt"
import "lib:net/url"
import "lib:strings"
import "lib:web/html"
import "lib:web/js"

// Events, and those who listen to them. https://dom.spec.whatwg.org/#events

// Of the record of an event. The fields of its class follow, and E_KIND says which class that is, as a script can give the
// event any prototype.
@(private)
E_TYPE, E_TARGET, E_CURRENT, E_PATH, E_PHASE, E_FLAGS, E_TIME, E_KIND, E_FIELDS :: 0, 1, 2, 3, 4, 5, 6, 7, 8

@(private)
event_kind :: proc "contextless" (e: ^js.Host) -> Interface {
	return Interface(js.as_int(slot(e, E_KIND)^))
}

Event_Flag :: enum u8 {
	Stopped, // #stop-propagation-flag
	Stopped_Now, // #stop-immediate-propagation-flag
	Canceled,
	Passive, // the listener that runs cannot cancel it
	Ready, // #initialized-flag
	Runs, // #dispatch-flag
	Bubbles,
	Cancelable,
	Composed,
	Trusted,
}

Event_Flags :: bit_set[Event_Flag; u32]

@(private)
Field :: struct {
	of:   Interface,
	name: string,
	kind: enum u8 {
		Any, // null if it is not given
		Undefined,
		Text,
		Whole,
		Number,
		Finite,
		Flag,
		Element, // or null
	},
}

// Those of one class together, and in the order in which the classes come from each other
@(private, rodata)
FIELDS := [?]Field {
	{.Custom_Event, "detail", .Any},
	{.Ui_Event, "view", .Any}, {.Ui_Event, "detail", .Whole}, {.Ui_Event, "which", .Whole},
	{.Mouse_Event, "screenX", .Number}, {.Mouse_Event, "screenY", .Number}, {.Mouse_Event, "clientX", .Number}, {.Mouse_Event, "clientY", .Number},
	{.Mouse_Event, "ctrlKey", .Flag}, {.Mouse_Event, "shiftKey", .Flag}, {.Mouse_Event, "altKey", .Flag}, {.Mouse_Event, "metaKey", .Flag},
	{.Mouse_Event, "button", .Whole}, {.Mouse_Event, "buttons", .Whole}, {.Mouse_Event, "relatedTarget", .Any},
	{.Wheel_Event, "deltaX", .Number}, {.Wheel_Event, "deltaY", .Number}, {.Wheel_Event, "deltaZ", .Number}, {.Wheel_Event, "deltaMode", .Whole},
	{.Keyboard_Event, "key", .Text}, {.Keyboard_Event, "code", .Text}, {.Keyboard_Event, "location", .Whole},
	{.Keyboard_Event, "ctrlKey", .Flag}, {.Keyboard_Event, "shiftKey", .Flag}, {.Keyboard_Event, "altKey", .Flag}, {.Keyboard_Event, "metaKey", .Flag},
	{.Keyboard_Event, "repeat", .Flag}, {.Keyboard_Event, "isComposing", .Flag}, {.Keyboard_Event, "charCode", .Whole}, {.Keyboard_Event, "keyCode", .Whole},
	{.Focus_Event, "relatedTarget", .Any},
	{.Input_Event, "data", .Any}, {.Input_Event, "isComposing", .Flag}, {.Input_Event, "inputType", .Text},
	{.Composition_Event, "data", .Text},
	{.Error_Event, "message", .Text}, {.Error_Event, "filename", .Text}, {.Error_Event, "lineno", .Whole}, {.Error_Event, "colno", .Whole},
	{.Error_Event, "error", .Undefined},
	{.Rejection_Event, "promise", .Undefined}, {.Rejection_Event, "reason", .Undefined},
	{.Message_Event, "data", .Any}, {.Message_Event, "origin", .Text}, {.Message_Event, "lastEventId", .Text}, {.Message_Event, "source", .Any},
	{.Message_Event, "ports", .Any},
	{.Hash_Event, "oldURL", .Text}, {.Hash_Event, "newURL", .Text},
	{.Pop_Event, "state", .Any},
	{.Progress_Event, "lengthComputable", .Flag}, {.Progress_Event, "loaded", .Number}, {.Progress_Event, "total", .Number},
	{.Submit_Event, "submitter", .Any},
	{.Close_Event, "wasClean", .Flag}, {.Close_Event, "code", .Whole}, {.Close_Event, "reason", .Text},
	{.Page_Event, "persisted", .Flag},
	{.Version_Event, "oldVersion", .Number}, {.Version_Event, "newVersion", .Any},
	{.Storage_Event, "key", .Any}, {.Storage_Event, "oldValue", .Any}, {.Storage_Event, "newValue", .Any}, {.Storage_Event, "url", .Text},
	{.Storage_Event, "storageArea", .Any},
	{.Animation_Event, "animationName", .Text}, {.Animation_Event, "elapsedTime", .Finite}, {.Animation_Event, "pseudoElement", .Text},
	{.Transition_Event, "propertyName", .Text}, {.Transition_Event, "elapsedTime", .Finite}, {.Transition_Event, "pseudoElement", .Text}, {.Transition_Event, "animation", .Any},
	{.Playback_Event, "currentTime", .Any}, {.Playback_Event, "timelineTime", .Any},
	{.Toggle_Event, "oldState", .Text}, {.Toggle_Event, "newState", .Text}, {.Toggle_Event, "source", .Element},
	{.Command_Event, "command", .Text}, {.Command_Event, "source", .Element},
	{.Form_Data_Event, "formData", .Any}, {.Clipboard_Event, "clipboardData", .Any}, {.Track_Event, "track", .Any}, {.Drag_Event, "dataTransfer", .Any},
}

@(private)
FIELDS_MOST :: 24 // of one event with those of the classes above

// The classes of events, from the one itself up to Event
@(private)
event_line :: proc "contextless" (which: Interface) -> (line: [4]Interface, count: int) {
	for at := which; at != .Event && at != .None; at = KINDS[at].parent {
		line[count] = at
		count += 1
	}
	return
}

// Which slot has each field of a class: those of the class above come first.
@(private)
field_slot :: proc "contextless" (field: int) -> int {
	at := E_FIELDS
	line, count := event_line(FIELDS[field].of)
	for i := count - 1; i >= 0; i -= 1 {
		for f, j in FIELDS {
			if f.of == line[i] {
				if j == field {
					return at
				}
				at += 1
			}
		}
	}
	return at
}

@(private)
flags_of :: #force_inline proc "contextless" (e: ^js.Host) -> Event_Flags {
	return transmute(Event_Flags)u32(js.as_int(slot(e, E_FLAGS)^))
}

@(private)
flags_set :: #force_inline proc "contextless" (e: ^js.Host, flags: Event_Flags) {
	slot(e, E_FLAGS)^ = js.int_value(i32(transmute(u32)flags))
}

// An event with the fields that `init` has, if that is an object. To ask for them can run a script.
@(private)
event_make :: proc "contextless" (d: ^Dom, which: Interface, type: Value, flags: Event_Flags, init := js.UNDEFINED, proto: ^js.Object = nil) -> (e: ^js.Host, ok: bool) {
	vm := &d.vm
	values: [E_FIELDS + FIELDS_MOST]Value
	flags := flags
	line, line_count := event_line(which)
	count := E_FIELDS
	if js.is_object(init) {
		for name, i in ([3]string{"bubbles", "cancelable", "composed"}) {
			v := js.get(vm, init, js.key_of(vm, name) or_return) or_return
			if js.to_boolean(v) {
				flags += {.Bubbles} if i == 0 else {.Cancelable} if i == 1 else {.Composed}
			}
		}
	}
	for i := line_count - 1; i >= 0; i -= 1 {
		for f in FIELDS {
			if f.of != line[i] {
				continue
			}
			v := js.UNDEFINED
			if js.is_object(init) {
				v = js.get(vm, init, js.key_of(vm, f.name) or_return) or_return
			}
			has := v != js.UNDEFINED
			switch f.kind {
			case .Any: v = v if has else js.NULL
			case .Undefined:
			case .Text:
				if has {
					s := js.to_string(vm, v) or_return
					v = js.string_value(s)
				} else {
					v = vm.names[.Empty]
				}
			case .Whole:
				number := js.to_int32(vm, v) or_return if has else 0
				v = js.int_value(number)
			case .Number:
				number := js.to_number(vm, v) or_return if has else 0
				v = js.number_value(number)
			case .Finite:
				number := finite_in(vm, v) or_return if has else 0
				v = js.number_value(number)
			case .Flag: v = js.bool_value(js.to_boolean(v))
			case .Element:
				v = js.NULL if js.is_nullish(v) else v
				if id, _ := node_in(d, v); v != js.NULL && (id == 0 || doc(d).nodes[id].kind != .Element) {
					return nil, js.throw_type(vm, "The source of an event has to be an Element")
				}
			}
			values[count] = js.keep(vm, v)
			count += 1
		}
	}
	values[E_TYPE], values[E_TARGET], values[E_CURRENT], values[E_PATH] = type, js.NULL, js.NULL, js.NULL
	values[E_PHASE], values[E_TIME], values[E_KIND] = js.int_value(0), js.number_value(now(d)), js.int_value(i32(which))
	on := proto
	if on == nil {
		on = proto_of(d, which) or_return
	}
	e = record_on(d, on, .Event, &RECORD_CLASS, ..values[:count]) or_return
	flags_set(e, flags)
	return e, true
}

// `new Event` and all others
@(private)
event_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	which := interface_from(vm.callee.user_ptr)
	d := of(vm)
	proto := proto_for_new(vm) or_return
	need(vm, args, 1) or_return
	type := arg_string(vm, args, 0) or_return
	init := js.arg(args, 1)
	if !js.is_nullish(init) && !js.is_object(init) {
		return js.UNDEFINED, js.throw_type(vm, "Argument 2 is not an object")
	}
	if which == .Rejection_Event && !js.is_object(init) {
		return js.UNDEFINED, js.throw_type(vm, "2 arguments are needed")
	}
	e := event_make(d, which, js.string_value(type), {.Ready}, init, proto) or_return
	return js.object_value(e), true
}

@(private)
Event_Get :: enum i32 {
	Type, Target, Current, Phase, Bubbles, Cancelable, Composed, Trusted, Prevented, Return, Time, Cancel_Bubble,
}

@(private)
event_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Event_Get(js.as_int(vm.callee.data[0]))
	d, e := this_record(vm, this, .Event) or_return
	flags := flags_of(e)
	switch what {
	case .Type:       return slot(e, E_TYPE)^, true
	case .Target:     return target_shown(d, slot(e, E_TARGET)^), true
	case .Current:    return target_shown(d, slot(e, E_CURRENT)^), true
	case .Phase:      return slot(e, E_PHASE)^, true
	case .Bubbles:    return js.bool_value(.Bubbles in flags), true
	case .Cancelable: return js.bool_value(.Cancelable in flags), true
	case .Composed:   return js.bool_value(.Composed in flags), true
	case .Trusted:    return js.bool_value(.Trusted in flags), true
	case .Prevented:  return js.bool_value(.Canceled in flags), true
	case .Return:     return js.bool_value(.Canceled not_in flags), true
	case .Time:       return slot(e, E_TIME)^, true
	case .Cancel_Bubble: return js.bool_value(.Stopped in flags), true
	}
	return
}

@(private)
cancel :: proc "contextless" (e: ^js.Host) {
	if flags := flags_of(e); .Cancelable in flags && .Passive not_in flags {
		flags_set(e, flags + {.Canceled})
	}
}

@(private)
event_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Event_Get(js.as_int(vm.callee.data[0]))
	_, e := this_record(vm, this, .Event) or_return
	on := js.to_boolean(js.arg(args, 0))
	#partial switch what {
	case .Return:
		if !on {
			cancel(e)
		}
	case .Cancel_Bubble:
		if on {
			flags_set(e, flags_of(e) + {.Stopped})
		}
	}
	return js.UNDEFINED, true
}

@(private)
event_field :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	field := int(js.as_int(vm.callee.data[0]))
	d, e := this_record(vm, this, .Event) or_return
	for kind := event_kind(e); kind != .None; kind = KINDS[kind].parent {
		if kind == FIELDS[field].of {
			return target_shown(d, slot(e, int(field_slots[field]))^), true
		}
	}
	return js.UNDEFINED, js.throw_type(vm, "Illegal invocation")
}

@(private)
event_prevent :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, e := this_record(vm, this, .Event) or_return
	cancel(e)
	return js.UNDEFINED, true
}

@(private)
event_stop :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, e := this_record(vm, this, .Event) or_return
	flags_set(e, flags_of(e) + {.Stopped})
	return js.UNDEFINED, true
}

@(private)
event_stop_now :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, e := this_record(vm, this, .Event) or_return
	flags_set(e, flags_of(e) + {.Stopped, .Stopped_Now})
	return js.UNDEFINED, true
}

@(private)
event_path :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, e := this_record(vm, this, .Event) or_return
	list := js.array_new(vm)
	(list != nil) or_return
	if slot(e, E_PATH)^ != js.NULL && slot(e, E_CURRENT)^ != js.NULL {
		path := (^js.Array)(js.as_object(slot(e, E_PATH)^))
		for i in 0 ..< int(path.count) {
			if !path_shows(d, path.items[i], slot(e, E_CURRENT)^) {
				continue
			}
			js.array_push(vm, list, target_shown(d, path.items[i])) or_return
		}
	}
	return js.object_value(list), true
}

// `initEvent`, and `initCustomEvent` and so on, whose further arguments are the first fields
@(private)
event_init :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	_, e := this_record(vm, this, .Event) or_return
	type := arg_string(vm, args, 0) or_return
	if .Runs in flags_of(e) {
		return js.UNDEFINED, true
	}
	flags := Event_Flags{.Ready}
	flags += {.Bubbles} if js.to_boolean(js.arg(args, 1)) else {}
	flags += {.Cancelable} if js.to_boolean(js.arg(args, 2)) else {}
	flags_set(e, flags)
	slot(e, E_TYPE)^, slot(e, E_TARGET)^ = js.string_value(type), js.NULL
	return js.UNDEFINED, true
}

@(private)
event_init_more :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	_, e := this_record(vm, this, .Event) or_return
	if .Runs in flags_of(e) {
		return js.UNDEFINED, true
	}
	event_init(vm, this, args) or_return
	for i in E_FIELDS ..< int((^js.Array)(e.user_data).count) {
		v := js.arg(args, i - E_FIELDS + 3)
		has := v != js.UNDEFINED
		old := slot(e, i)^
		switch { // a field stays of the kind that it is
		case js.is_string(old):
			s := js.as_string(vm.names[.Empty])
			if has {
				s = js.to_string(vm, v) or_return
			}
			v = js.string_value(s)
		case js.is_bool(old): v = js.bool_value(js.to_boolean(v))
		case js.is_int(old), js.is_number(old):
			number := js.to_number(vm, v) or_return if has else 0
			v = js.number_value(number)
		case !has: v = js.NULL
		}
		slot(e, i)^ = v
	}
	return js.UNDEFINED, true
}

// https://dom.spec.whatwg.org/#dom-document-createevent
@(private)
document_create_event :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, _ := this_node(vm, this) or_return
	s := arg_string(vm, args, 0) or_return
	buffer: [256]u8
	name, _ := name_take(s, &buffer, true)
	which := Interface.None
	switch name {
	case "event", "events", "htmlevents", "svgevents": which = .Event
	case "customevent": which = .Custom_Event
	case "uievent", "uievents": which = .Ui_Event
	case "mouseevent", "mouseevents": which = .Mouse_Event
	case "keyboardevent": which = .Keyboard_Event
	case "focusevent": which = .Focus_Event
	case "messageevent": which = .Message_Event
	case "hashchangeevent": which = .Hash_Event
	case "storageevent": which = .Storage_Event
	case "dragevent": which = .Drag_Event
	case "compositionevent", "textevent": which = .Composition_Event
	case: return js.UNDEFINED, throw_dom(d, .Not_Supported, "There is no such event")
	}
	e := event_make(d, which, vm.names[.Empty], {}) or_return
	return js.object_value(e), true
}

// -- Listeners --

/*
What events go to is a Host: the wrapper of a node, a record, or `Dom.names`, which stands for the window. This is the one
that a value of a script means, or nil.
*/
@(private)
target_in :: proc "contextless" (d: ^Dom, v: Value) -> ^js.Host {
	if js.is_nullish(v) {
		return window_running(d)
	}
	if v == js.vm_global(&d.vm) {
		return d.names
	}
	h, is_host := js.as_host(v)
	if !is_host {
		return nil
	}
	#partial switch what_of(h) {
	case .Node, .Target, .Signal, .Names, .Window_Frame, .Media, .Xhr, .Port, .Socket, .Motion, .Fonts, .Worker, .File_Reader, .Base_Request, .Base_Link, .Base_Transaction,
	     .Text_Track, .Track_List, .Cue, .Offscreen:
		js.keep(&d.vm, v)
		return h
	}
	return nil
}

// The other way around
@(private)
target_shown :: proc "contextless" (d: ^Dom, v: Value) -> Value {
	return js.vm_global(&d.vm) if v == js.object_value(d.names) else v
}

@(private)
listeners_mark :: proc "contextless" (d: ^Dom, h: ^js.Host) {
	for at := first_listener(h); at != 0; at = d.listeners[at].next {
		js.vm_mark(&d.vm, d.listeners[at].type)
		js.vm_mark(&d.vm, d.listeners[at].callback)
	}
}

// Puts a listener behind another one of the same host, or in front of all if that is 0.
@(private)
listener_link :: proc "contextless" (d: ^Dom, h: ^js.Host, before, index: u16) {
	if before != 0 {
		d.listeners[before].next = index
	} else {
		h.tag = u32(what_of(h)) | u32(index) << LISTENER_SHIFT
	}
}

@(private)
listener_free :: proc "contextless" (d: ^Dom, index: u16) {
	l := &d.listeners[index]
	if l.host == nil {
		return
	}
	before := u16(0)
	for at := first_listener(l.host); at != index; at = d.listeners[at].next {
		spend(d, 1)
		before = at
	}
	listener_link(d, l.host, before, l.next)
	l^ = {next = d.listener_free}
	d.listener_free = index
}

@(private)
listener_add :: proc "contextless" (d: ^Dom, l: Listener, first := false) -> bool {
	index := d.listener_free
	if index != 0 {
		d.listener_free = d.listeners[index].next
	} else if d.listener_count < LISTENERS_MOST {
		index = u16(d.listener_count)
		d.listener_count += 1
	} else {
		return js.throw_range(&d.vm, "The page has too many listeners")
	}
	d.listener_serial += 1
	d.listeners[index] = l
	d.listeners[index].serial = d.listener_serial
	before, next := u16(0), first_listener(l.host)
	for next != 0 && !first {
		spend(d, 1)
		before, next = next, d.listeners[next].next
	}
	d.listeners[index].next = next
	listener_link(d, l.host, before, index)
	return true
}

@(private)
listener_find :: proc "contextless" (d: ^Dom, h: ^js.Host, type, callback: Value, capture: bool) -> u16 {
	for at := first_listener(h); at != 0; at = d.listeners[at].next {
		spend(d, 1)
		if l := &d.listeners[at]; l.type == type && !l.handler && l.callback == callback && l.capture == capture {
			return at
		}
	}
	return 0
}

// What the third argument says. https://dom.spec.whatwg.org/#event-flatten-more
@(private)
options_read :: proc "contextless" (d: ^Dom, v: Value, l: ^Listener, all: bool) -> bool {
	vm := &d.vm
	if !js.is_object(v) {
		l.capture = js.to_boolean(v)
		return true
	}
	l.capture = js.to_boolean(option_get(vm, v, "capture") or_return)
	if !all {
		return true
	}
	l.once = js.to_boolean(option_get(vm, v, "once") or_return)
	if passive := option_get(vm, v, "passive") or_return; passive != js.UNDEFINED {
		l.passive = js.to_boolean(passive)
	}
	signal := option_get(vm, v, "signal") or_return
	if signal != js.UNDEFINED {
		h, is_host := js.as_host(signal)
		if !is_host || what_of(h) != .Signal {
			return js.throw_type(vm, "`signal` is not an AbortSignal")
		}
		l.signal = h
	}
	return true
}

@(private)
option_get :: proc "contextless" (vm: ^VM, v: Value, name: string) -> (value: Value, ok: bool) {
	return js.get(vm, v, js.key_of(vm, name) or_return)
}

@(private)
this_target :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, h: ^js.Host, ok: bool) {
	d = of(vm)
	h = target_in(d, this)
	return d, h, h != nil || js.throw_type(vm, "Illegal invocation")
}

@(private)
arg_type :: proc "contextless" (vm: ^VM, args: []Value) -> (type: Value, ok: bool) {
	s := arg_string(vm, args, 0) or_return
	type = js.to_key(vm, js.string_value(s)) or_return
	return js.keep(vm, type), true
}

@(private)
target_add :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, h := this_target(vm, this) or_return
	l := Listener{host = h, callback = args[1]}
	l.type = arg_type(vm, args) or_return
	if !js.is_object(args[1]) && !js.is_nullish(args[1]) {
		return js.UNDEFINED, js.throw_type(vm, "Argument 2 is not a function or an object")
	}
	l.passive = is_passive(d, h, l.type)
	options_read(d, js.arg(args, 2), &l, true) or_return
	if l.signal != nil && signal_is_done(l.signal) || js.is_nullish(args[1]) || listener_find(d, h, l.type, l.callback, l.capture) != 0 {
		return js.UNDEFINED, true
	}
	return js.UNDEFINED, listener_add(d, l)
}

// Whether a listener cannot cancel an event if it doesn't say so: scrolling need not wait for one that is about all of the page.
// https://dom.spec.whatwg.org/#default-passive-value
@(private)
is_passive :: proc "contextless" (d: ^Dom, h: ^js.Host, type: Value) -> bool {
	buffer: [32]u8
	if !js.is_string(type) || js.as_string(type).length > 10 {
		return false
	}
	switch js.string_text(js.as_string(type), buffer[:]) {
	case "touchstart", "touchmove", "wheel", "mousewheel":
		id, is_node := node_in(d, js.object_value(h))
		return h == d.names || is_node && (id == html.ROOT || id == doc(d).html || id == doc(d).body)
	}
	return false
}

@(private)
target_remove :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, h := this_target(vm, this) or_return
	type := arg_type(vm, args) or_return
	l: Listener
	options_read(d, js.arg(args, 2), &l, false) or_return
	if at := listener_find(d, h, type, args[1], l.capture); at != 0 {
		listener_free(d, at)
	}
	return js.UNDEFINED, true
}

@(private)
target_dispatch :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_target(vm, this) or_return
	e, is_host := js.as_host(args[0])
	if !is_host || what_of(e) != .Event {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not an Event")
	}
	flags := flags_of(e)
	if .Runs in flags || .Ready not_in flags {
		return js.UNDEFINED, throw_dom(d, .Invalid_State, "The event is not ready, or is already dispatched")
	}
	flags_set(e, flags - {.Trusted})
	if id, is_node := node_in(d, this); is_node && doc(d).nodes[id].kind == .Element && event_kind(e) == .Mouse_Event {
		if js.is_string(slot(e, E_TYPE)^) && js.string_text(js.as_string(slot(e, E_TYPE)^), nil) == "click" {
			is_fine := click(d, h, id, e) or_return
			return js.bool_value(is_fine), true
		}
	}
	is_fine := dispatch(d, h, e) or_return
	return js.bool_value(is_fine), true
}

@(private)
target_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := proto_for_new(vm) or_return
	h := record_on(of(vm), proto, .Target, &RECORD_CLASS) or_return
	return js.object_value(h), true
}

// -- Dispatch --

/*
Sends an event to a target, and returns whether nobody canceled it. The path is made before the first listener runs, and has
wrappers, so all that is in it stays, whatever a listener does to the tree.
https://dom.spec.whatwg.org/#concept-event-dispatch
*/
@(private)
dispatch :: proc "contextless" (d: ^Dom, target: ^js.Host, e: ^js.Host) -> (is_fine: bool, ok: bool) {
	vm := &d.vm
	js.keep(vm, js.object_value(target))
	js.keep(vm, js.object_value(e))
	type := js.to_key(vm, slot(e, E_TYPE)^) or_return
	js.keep(vm, type)
	path := js.array_of(vm, js.object_value(target))
	(path != nil) or_return
	flags_set(e, flags_of(e) + {.Runs})
	slot(e, E_TARGET)^, slot(e, E_PATH)^ = js.object_value(target), js.object_value(path)
	at, is_node := node_in(d, js.object_value(target))
	parts := is_node && doc(d).has_shadows // what some may see is not what others may
	seen := seen_open(e, js.object_value(target)) if parts else {}
	if parts && !(seen_set(d, e, &seen, js.object_value(target)) or_return) { // It came from outside, to the same place outside.
		flags_set(e, flags_of(e) - {.Runs})
		return true, true
	}
	seen_by := at // the node that the last ones on the path take for the target
	if is_node {
		temps := vm.temps_count
		first_root := top_of(d, at) if parts else 0
		root := first_root
		for {
			up := event_above(d, at, first_root, .Composed in flags_of(e))
			if up == 0 {
				break
			}
			if parts && !holds_tree(d, root, up) { // Out of a shadow tree it only goes if it is not from there to there.
				if other := seen_related(d, &seen, up) or_return; other == up {
					break
				}
				seen_by, root = up, top_of(d, up)
			}
			at = up
			v := wrap(d, at) or_return
			js.array_push(vm, path, v) or_return
			vm.temps_count = temps
		}
		load: [8]u8
		is_load := js.is_string(type) && js.as_string(type).length == 4 && js.string_text(js.as_string(type), load[:]) == "load"
		if at == html.ROOT && !is_load {
			js.array_push(vm, path, js.object_value(d.names)) or_return
		} else if f := frame_with(d, at); f != nil && !is_load {
			js.array_push(vm, path, js.object_value(f.window)) or_return
		}
	}
	// https://w3c.github.io/IndexedDB/#request-construct: a request is in its transaction, and that in its database.
	if what_of(target) == .Base_Request && slot(target, R_TX)^ != js.NULL && js.as_int(slot(target, R_OP)^) != i32(Base_Op.Open) {
		tx, _ := js.as_host(slot(target, R_TX)^)
		js.array_push_all(vm, path, slot(target, R_TX)^, slot(tx, T_LINK)^) or_return
	} else if what_of(target) == .Base_Transaction {
		js.array_push(vm, path, slot(target, T_LINK)^) or_return
	}
	if parts {
		seen_settle(d, &seen, path) or_return
	}
	bubbles := .Bubbles in flags_of(e)
	last := int(path.count) - 1
	temps := vm.temps_count
	for i := last; i >= 0; i -= 1 {
		vm.temps_count = temps
		if parts && !(seen_set(d, e, &seen, path.items[i], i) or_return) {
			continue
		}
		slot(e, E_PHASE)^ = js.int_value(2 if i == 0 || slot(e, E_TARGET)^ == path.items[i] else 1)
		invoke(d, e, path.items[i], type, true) or_return
	}
	for i in 0 ..= (last if bubbles || parts else 0) {
		vm.temps_count = temps
		if parts && !(seen_set(d, e, &seen, path.items[i], i) or_return) {
			continue
		}
		is_target := i == 0 || slot(e, E_TARGET)^ == path.items[i]
		if !bubbles && !is_target {
			continue
		}
		slot(e, E_PHASE)^ = js.int_value(2 if is_target else 3)
		invoke(d, e, path.items[i], type, false) or_return
	}
	if parts { // https://dom.spec.whatwg.org/#concept-event-dispatch, step 11: nothing in a shadow tree is told afterwards
		seen_end(d, e, &seen, seen_by) or_return
	}
	flags := flags_of(e)
	flags_set(e, flags - {.Runs, .Stopped, .Stopped_Now})
	slot(e, E_PHASE)^, slot(e, E_CURRENT)^, slot(e, E_PATH)^ = js.int_value(0), js.NULL, js.NULL
	return .Canceled not_in flags, true
}

// https://dom.spec.whatwg.org/#concept-event-listener-invoke
@(private)
invoke :: proc "contextless" (d: ^Dom, e: ^js.Host, current, type: Value, capture: bool) -> bool {
	vm := &d.vm
	if .Stopped in flags_of(e) {
		return true
	}
	h, _ := js.as_host(current)
	slot(e, E_CURRENT)^ = current
	temps := vm.temps_count
	if !capture {
		handler_get(d, h, type)
		vm.temps_count = temps
	}
	limit := d.listener_serial // those that are added from here on have to wait
	js.burn(vm, 1) or_return
	for at := first_listener(h); at != 0; {
		js.burn(vm, 1) or_return
		l := d.listeners[at]
		if l.type != type || l.capture != capture || l.serial > limit {
			at = l.next
			continue
		}
		js.keep(vm, l.callback)
		if l.once {
			listener_free(d, at)
		}
		listener_run(d, e, current, &l) or_return
		vm.temps_count = temps
		if .Stopped_Now in flags_of(e) {
			break
		}
		if same := &d.listeners[at]; same.serial == l.serial && same.host == h {
			at = same.next
			continue
		}
		// It is gone, so this goes on with the first one that is newer.
		at = first_listener(h)
		for at != 0 && d.listeners[at].serial <= l.serial {
			js.burn(vm, 1) or_return
			at = d.listeners[at].next
		}
	}
	return true
}

@(private)
listener_run :: proc "contextless" (d: ^Dom, e: ^js.Host, current: Value, l: ^Listener) -> bool {
	vm := &d.vm
	f, this := l.callback, target_shown(d, current)
	if l.handler && !js.is_callable(f) {
		return true
	}
	before := js.keep(vm, d.event)
	d.event = js.object_value(e)
	defer d.event = before
	entry := d.entry
	defer d.entry = entry
	d.entry = vm.frame_count
	if l.passive {
		flags_set(e, flags_of(e) + {.Passive})
	}
	defer flags_set(e, flags_of(e) - {.Passive})
	is_error := l.handler && event_kind(e) == .Error_Event && (current == js.object_value(d.names) || window_in(current) != nil)
	if !js.is_callable(f) {
		f, this = handle_event_of(d, f), f
		if f == js.UNDEFINED {
			return vm.error == .None
		}
	}
	result: Value
	caught: js.Caught
	threw := false
	if is_error { // https://html.spec.whatwg.org/multipage/webappapis.html#the-event-handler-processing-algorithm
		all: [5]Value
		for &v, i in all {
			v = slot(e, E_FIELDS + i)^
		}
		result, caught, threw = js.vm_call_guarded(vm, f, this, ..all[:]) or_return
	} else {
		result, caught, threw = js.vm_call_guarded(vm, f, this, js.object_value(e)) or_return
	}
	if threw {
		d.has_thrown = true
		return complain(d, caught) && js.vm_checkpoint(vm)
	}
	js.vm_checkpoint(vm) or_return
	if l.handler && result == (js.TRUE if is_error else js.FALSE) {
		cancel(e)
	}
	return true
}

// The method of an object that listens, or UNDEFINED. What goes wrong with it is told.
@(private)
handle_event_of :: proc "contextless" (d: ^Dom, listener: Value) -> Value {
	vm := &d.vm
	getter :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
		result = option_get(vm, js.arg(args, 0), "handleEvent") or_return
		return result, js.is_callable(result) || js.throw_type(vm, "`handleEvent` is not a function")
	}
	f, made := native_make(d, getter)
	if !made {
		return js.UNDEFINED
	}
	result, caught, threw, ok := js.vm_call_guarded(vm, f, js.UNDEFINED, listener)
	if !ok {
		return js.UNDEFINED
	}
	if threw {
		d.has_thrown = true
		complain(d, caught)
		return js.UNDEFINED
	}
	return result
}

// -- Handlers, as `onclick` -- https://html.spec.whatwg.org/multipage/webappapis.html#event-handler-attributes

// Attributes of the <body> that are about the window
@(private)
is_for_window :: proc "contextless" (d: ^Dom, id: Id, type: string) -> bool {
	if tag := doc(d).nodes[id].tag; tag != .Body && tag != .Frameset {
		return false
	}
	switch type {
	case "blur", "error", "focus", "load", "resize", "scroll", "hashchange", "message", "popstate", "unload", "beforeunload", "pagehide", "pageshow",
	     "storage", "online", "offline", "languagechange", "unhandledrejection", "rejectionhandled", "messageerror", "afterprint", "beforeprint":
		return true
	}
	return false
}

@(private)
handler_find :: proc "contextless" (d: ^Dom, h: ^js.Host, type: Value) -> u16 {
	for at := first_listener(h); at != 0; at = d.listeners[at].next {
		spend(d, 1)
		if l := &d.listeners[at]; l.handler && l.type == type {
			return at
		}
	}
	return 0
}

// An attribute `on...` is another one now, or gone.
@(private)
handler_forget :: proc "contextless" (d: ^Dom, id: Id, type: string) {
	h := window_of(d, id) if is_for_window(d, id, type) else d.wrappers[id]
	if h == nil {
		return
	}
	buffer: [64]u8
	for at := first_listener(h); at != 0; at = d.listeners[at].next {
		spend(d, 1)
		l := &d.listeners[at]
		if l.handler && js.is_string(l.type) && js.string_text(js.as_string(l.type), buffer[:]) == type {
			l.callback = js.HOLE
		}
	}
}

/*
The handler that a target has for a type, as a function or NULL. That of an attribute is made when it is asked for the first
time. A text that is no function is told, and counts as none.
*/
@(private)
handler_get :: proc "contextless" (d: ^Dom, h: ^js.Host, type: Value) -> Value {
	vm := &d.vm
	at := handler_find(d, h, type)
	if at != 0 && d.listeners[at].callback != js.HOLE {
		return d.listeners[at].callback
	}
	id := doc(d).body
	is_window := h == d.names
	if w := window_in(js.object_value(h)); w != nil {
		root, _ := node_in(d, slot(w, W_DOCUMENT)^)
		id, is_window = document_part(d, root, .Body) if root != 0 else 0, true
	} else if !is_window {
		id, _ = node_in(d, js.object_value(h))
	}
	if id == 0 || !js.is_string(type) || js.as_string(type).length > 20 {
		return js.NULL
	}
	short: [64]u8
	buffer: [66]u8
	buffer[0], buffer[1] = 'o', 'n'
	name := string(buffer[:2 + copy(buffer[2:], js.string_text(js.as_string(type), short[:]))])
	source, has := attr_of(d, id, name)
	scope := scope_of(d, id)
	if !has || scope == nil || is_for_window(d, id, name[2:]) != is_window {
		if at != 0 {
			listener_free(d, at)
		}
		return js.NULL
	}
	if !is_allowed(d, .Handler, id, source) {
		say(d, "The site does not allow a handler in an attribute")
		if at == 0 {
			listener_add(d, {host = h, type = type, callback = js.NULL, handler = true}, true) // so that this is asked once
			error_forget(vm)
		} else {
			d.listeners[at].callback = js.NULL
		}
		return js.NULL
	}
	params := [?]string{"event", "source", "lineno", "colno", "error"}
	is_error := is_window && name == "onerror"
	// Names in it are those of the element, its form and the document first.
	scopes := [3]Value{js.UNDEFINED, js.UNDEFINED, js.UNDEFINED}
	if !is_window {
		scopes[0] = wrap(d, owner_of(d, id)) or_else js.UNDEFINED
		if form := html.form_of(doc(d), id) if doc(d).nodes[id].space == .None && html.control_of(doc(d), id) != .None else 0; form != 0 {
			scopes[1] = wrap(d, form) or_else js.UNDEFINED
		}
		scopes[2] = js.object_value(h)
	}
	// Names in `import()` count from the base of the document, whatever script has put the text there.
	// https://html.spec.whatwg.org/multipage/webappapis.html#getting-the-current-value-of-the-event-handler
	room: [url.BYTES_MOST]u8
	base := text_value(vm, base_of(d, room[:], owner_of(d, id))) or_else js.UNDEFINED
	f, error := js.vm_function(vm, name, params[:5 if is_error else 1], source, document_address(d, owner_of(d, id)), 1, scope, base, ..scopes[:])
	if error != .None {
		if error != .Thrown {
			return js.NULL
		}
		text: [256]u8
		say(d, js.vm_error_text(vm, text[:]))
		error_forget(vm)
		f = js.NULL
	}
	if at = handler_find(d, h, type); at != 0 {
		d.listeners[at].callback = f
	} else if !listener_add(d, {host = h, type = type, callback = f, handler = true}, true) {
		error_forget(vm)
	}
	return f
}

@(private, rodata)
HANDLERS := [?]string {
	"onabort", "onauxclick", "onbeforeinput", "onbeforetoggle", "onblur", "oncancel", "oncanplay", "oncanplaythrough", "onchange", "onclick", "onclose", "oncommand", "oncontextmenu", "oncopy", "oncuechange", "oncut", "ondblclick",
	"ondrag", "ondragend", "ondragenter", "ondragleave", "ondragover", "ondragstart", "ondrop", "ondurationchange", "onemptied", "onended", "onerror", "onfocus", "onformdata", "oninput",
	"oninvalid", "onkeydown", "onkeypress", "onkeyup", "onload", "onloadeddata", "onloadedmetadata", "onloadstart", "onmousedown", "onmouseenter", "onmouseleave", "onmousemove",
	"onmouseout", "onmouseover", "onmouseup", "onpaste", "onpause", "onplay", "onplaying", "onpointerdown", "onpointerenter", "onpointerleave", "onpointermove",
	"onpointerout", "onpointerover", "onpointerup", "onprogress", "onratechange", "onreset", "onresize", "onscroll", "onseeked", "onseeking", "onselect", "onselectionchange", "onselectstart",
	"onstalled", "onsubmit", "onsuspend", "ontimeupdate", "ontoggle", "ontouchcancel", "ontouchend", "ontouchmove", "ontouchstart", "ontransitionrun", "ontransitionstart", "ontransitionend", "ontransitioncancel", "onanimationend",
	"onanimationiteration", "onanimationstart", "onvolumechange", "onwaiting", "onwheel",
	// Only of the window, from here on
	"onafterprint", "onbeforeprint", "onbeforeunload", "onhashchange", "onlanguagechange", "onmessage", "onmessageerror", "onoffline", "ononline",
	"onpagehide", "onpageshow", "onpopstate", "onrejectionhandled", "onstorage", "onunhandledrejection", "onunload",
	// Only of an XMLHttpRequest, then a WebSocket, and then of IndexedDB
	"onloadend", "onreadystatechange", "ontimeout", "onopen", "onblocked", "oncomplete", "onsuccess", "onupgradeneeded", "onversionchange",
	"onfinish", "onremove", // of an Animation
	"onaddtrack", "onremovetrack", "onenter", "onexit", // of text tracks and their cues
}

@(private)
HANDLERS_OF_WINDOW :: 16
@(private)
ONMESSAGE :: 5 // its place among those
@(private)
HANDLERS_USUAL :: len(HANDLERS) - HANDLERS_OF_WINDOW - 15

@(private)
handler_target :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, h: ^js.Host, type: Value, ok: bool) {
	name := HANDLERS[js.as_int(vm.callee.data[0])][2:]
	d, h = this_target(vm, this) or_return
	if id, is_node := node_in(d, js.object_value(h)); is_node && is_for_window(d, id, name) {
		h = window_of(d, id) // or nil, if there is nothing that could hear of it
	}
	type = js.key_of(vm, name) or_return
	js.keep(vm, type)
	return d, h, type, true
}

@(private)
handler_read :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h, type := handler_target(vm, this) or_return
	if h == nil {
		return js.NULL, true
	}
	result = handler_get(d, h, type)
	return result, vm.error == .None
}

@(private)
handler_write :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h, type := handler_target(vm, this) or_return
	if h == nil {
		return js.UNDEFINED, true
	}
	f := js.arg(args, 0)
	if !js.is_object(f) {
		f = js.NULL
	}
	if at := handler_find(d, h, type); at != 0 {
		d.listeners[at].callback = f
		return js.UNDEFINED, true
	}
	return js.UNDEFINED, listener_add(d, {host = h, type = type, callback = f, handler = true})
}

// -- What went wrong --

// An error that nobody caught goes to the window, and if nobody there minds it, to the console.
// https://html.spec.whatwg.org/multipage/webappapis.html#report-an-exception
@(private)
complain :: proc "contextless" (d: ^Dom, caught: js.Caught) -> bool {
	if d.telling {
		return true // of an error in telling of an error
	}
	caught := caught
	return as_native(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {return complaint_make(d, (^js.Caught)(data)^)}, rawptr(&caught))
}

@(private)
complaint_make :: proc "contextless" (d: ^Dom, caught: js.Caught) -> bool {
	vm := &d.vm
	d.telling = true
	defer d.telling = false
	mark := vm.temps_count
	defer vm.temps_count = mark
	js.keep(vm, caught.value)
	js.keep(vm, caught.global)
	text := error_said(d, caught.value) or_return
	name := caught.name
	if !js.is_string(name) {
		name = text_value(vm, d.address) or_return
	}
	js.keep(vm, name)
	said, line: [512]u8
	type := text_value(vm, "error") or_return
	e := event_make(d, .Error_Event, type, {.Ready, .Trusted, .Cancelable}) or_return
	from: [url.BYTES_MOST]u8
	if is_muted(d, js.string_text(js.as_string(name), from[:])) {
		slot(e, E_FIELDS)^ = text_value(vm, "Script error.") or_return
		slot(e, E_FIELDS + 1)^ = vm.names[.Empty]
		slot(e, E_FIELDS + 2)^, slot(e, E_FIELDS + 3)^, slot(e, E_FIELDS + 4)^ = js.int_value(0), js.int_value(0), js.NULL
	} else {
		slot(e, E_FIELDS)^ = text_value(vm, fmt.bprintf(line[:], "Uncaught %s", js.string_text(text, said[:]))) or_return
		slot(e, E_FIELDS + 1)^ = name
		slot(e, E_FIELDS + 2)^, slot(e, E_FIELDS + 3)^ = js.int_value(i32(caught.line)), js.int_value(i32(caught.column))
		slot(e, E_FIELDS + 4)^ = caught.value
	}
	w := window_in(caught.global)
	is_fine := dispatch(d, w if w != nil else d.names, e) or_return
	if is_fine {
		place: [256]u8
		words, from := js.string_text(text, said[:]), js.string_text(js.as_string(name), place[:])
		if d.hooks.parent_error != nil {
			news := Worker_News{kind = .Error, name = from, line = int(caught.line), column = int(caught.column)}
			news.text = fmt.bprintf(line[:], "Uncaught %s", words)
			d.hooks.parent_error(d.hooks.user_ptr, &news)
		}
		say(d, fmt.bprintf(line[:], "Uncaught %s (%s:%i)", words, from, caught.line))
	}
	return true
}

// Whether an error comes from a script of another server. Its text could say what that server only tells this user, if a
// page runs as a script what is none. https://html.spec.whatwg.org/multipage/webappapis.html#muted-errors
// (Limit: also if that server allows it by CORS, as a script does not know how it came.)
@(private)
is_muted :: proc "contextless" (d: ^Dom, name: string) -> bool {
	page, has_page := url.parse(d.address)
	from, has_from := url.parse(name)
	is_web := strings.starts_fold(name, "http://") || strings.starts_fold(name, "https://") // else it is a name that we gave
	return is_web && !(has_page && has_from && url.same_origin(page, from))
}

// What was thrown, as text. To ask it for that can throw as well.
@(private)
error_said :: proc "contextless" (d: ^Dom, v: Value) -> (s: ^js.String, ok: bool) {
	vm := &d.vm
	as_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
		s := js.to_string(vm, js.arg(args, 0)) or_return
		return js.string_value(s), true
	}
	f := native_make(d, as_text) or_return
	result, _, threw := js.vm_call_guarded(vm, f, js.UNDEFINED, v) or_return
	if threw {
		result = text_value(vm, "an object") or_return
	}
	return js.as_string(result), true
}

@(private)
say :: proc "contextless" (d: ^Dom, text: string) {
	if d.hooks.complain != nil {
		d.hooks.complain(d.hooks.user_ptr, text)
	}
}

// Of what the VM itself runs, such as a job for a promise
@(private)
uncaught :: proc "contextless" (vm: ^VM, user_ptr: rawptr, caught: js.Caught) {
	complain((^Dom)(user_ptr), caught)
}

// An error that was seen to, in a native
@(private)
error_forget :: proc "contextless" (vm: ^VM) {
	if vm.error == .Thrown {
		vm.error, vm.exception = .None, js.UNDEFINED
	}
}

// -- AbortController -- https://dom.spec.whatwg.org/#interface-abortcontroller

// The record of a signal: whether it is aborted, why, and a list of the pipes that end with it, or UNDEFINED
@(private)
signal_new :: proc "contextless" (d: ^Dom, is_done := js.FALSE, reason := js.UNDEFINED) -> (h: ^js.Host, ok: bool) {
	return record_new(d, .Abort_Signal, .Signal, &RECORD_CLASS, is_done, reason, js.UNDEFINED)
}

@(private)
signal_is_done :: proc "contextless" (h: ^js.Host) -> bool {
	return slot(h, 0)^ == js.TRUE
}

@(private)
controller_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	signal := signal_new(d) or_return
	h := record_on(d, proto, .Controller, &RECORD_CLASS, js.object_value(signal)) or_return
	return js.object_value(h), true
}

@(private)
controller_signal :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Controller) or_return
	return slot(h, 0)^, true
}

@(private)
arg_reason :: proc "contextless" (d: ^Dom, args: []Value) -> (reason: Value, ok: bool) {
	if v := js.arg(args, 0); v != js.UNDEFINED {
		return v, true
	}
	return error_make(d, .Abort, "It was aborted")
}

@(private)
controller_abort :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Controller) or_return
	signal, _ := js.as_host(slot(h, 0)^)
	if signal_is_done(signal) {
		return js.UNDEFINED, true
	}
	reason := arg_reason(d, args) or_return
	return js.UNDEFINED, signal_finish(d, signal, reason)
}

@(private)
signal_finish :: proc "contextless" (d: ^Dom, signal: ^js.Host, reason: Value) -> bool {
	vm := &d.vm
	if signal_is_done(signal) {
		return true
	}
	slot(signal, 0)^, slot(signal, 1)^ = js.TRUE, reason
	for i in 1 ..< d.listener_count {
		if l := &d.listeners[i]; l.host != nil && l.signal == signal {
			listener_free(d, u16(i))
		}
		js.burn(vm, i & 1) or_return
	}
	asks_abort(d, signal, reason) or_return
	pipes := js.keep(vm, slot(signal, 2)^)
	slot(signal, 2)^ = js.UNDEFINED
	if pipes != js.UNDEFINED {
		list := (^js.Array)(js.as_object(pipes))
		for i := 0; i < int(list.count); i += 1 {
			pipe, _ := js.as_host(list.items[i])
			pipe_end(d, pipe, .Both, reason, true) or_return
		}
	}
	type := text_value(vm, "abort") or_return
	e := event_make(d, .Event, type, {.Ready, .Trusted}) or_return
	_ = dispatch(d, signal, e) or_return
	return true
}

// Has a pipe end with a signal, before its listeners are called. https://dom.spec.whatwg.org/#abortsignal-add
@(private)
signal_follow :: proc "contextless" (vm: ^VM, signal: ^js.Host, pipe: Value) -> bool {
	if slot(signal, 2)^ == js.UNDEFINED {
		list := js.array_new(vm)
		(list != nil) or_return
		slot(signal, 2)^ = js.object_value(list)
	}
	return js.array_push(vm, (^js.Array)(js.as_object(slot(signal, 2)^)), pipe)
}

// https://dom.spec.whatwg.org/#abortsignal-remove
@(private)
signal_leave :: proc "contextless" (signal: ^js.Host, pipe: Value) {
	if slot(signal, 2)^ == js.UNDEFINED {
		return
	}
	list := (^js.Array)(js.as_object(slot(signal, 2)^))
	for i in 0 ..< int(list.count) {
		if list.items[i] == pipe {
			copy(list.items[i:list.count], list.items[i + 1:list.count])
			list.count -= 1
			list.length = list.count
			return
		}
	}
}

// https://dom.spec.whatwg.org/#dom-abortsignal-timeout
@(private)
signal_timeout :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	run :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
		h, _ := js.as_host(args[0])
		reason := error_make(of(vm), .Timeout, "It took too long") or_return
		js.keep(vm, reason)
		return js.UNDEFINED, signal_finish(of(vm), h, reason)
	}
	need(vm, args, 1) or_return
	d := of(vm)
	wait := js.to_number(vm, args[0]) or_return
	if !(wait >= 0) {
		return js.UNDEFINED, js.throw_type(vm, "That is no time")
	}
	h := signal_new(d) or_return
	js.keep(vm, js.object_value(h))
	id := later(d, run, js.object_value(h)) or_return
	for &t in d.timers {
		if t.id == id {
			t.due += min(wait, 1e12)
		}
	}
	return js.object_value(h), true
}

// One that ends with the first of these. https://dom.spec.whatwg.org/#dom-abortsignal-any
@(private)
signal_any :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	run :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
		own, _ := js.as_host(vm.callee.data[0])
		from, _ := js.as_host(vm.callee.data[1])
		return js.UNDEFINED, signal_finish(of(vm), own, slot(from, 1)^)
	}
	d := of(vm)
	if !js.is_array(js.arg(args, 0)) {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a list")
	}
	list := (^js.Array)(js.as_object(args[0]))
	own := signal_new(d) or_return
	result = js.keep(vm, js.object_value(own))
	for i := 0; i < int(list.count); i += 1 {
		one, is_host := js.as_host(list.items[i])
		if !is_host || what_of(one) != .Signal {
			return js.UNDEFINED, js.throw_type(vm, "Argument 1 has something in it that is no AbortSignal")
		}
		if signal_is_done(one) {
			slot(own, 0)^, slot(own, 1)^ = js.TRUE, slot(one, 1)^
			return result, true
		}
	}
	for i := 0; i < int(list.count); i += 1 {
		f := native_make(d, run) or_return
		fn := (^js.Function)(js.as_object(f))
		fn.data = {result, list.items[i]}
		type := text_value(vm, "abort") or_return
		_ = target_add(vm, list.items[i], {type, f}) or_return
	}
	return result, true
}

@(private)
signal_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := js.as_int(vm.callee.data[0])
	_, h := this_record(vm, this, .Signal) or_return
	return slot(h, int(what))^, true
}

@(private)
signal_throw :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Signal) or_return
	return js.UNDEFINED, !signal_is_done(h) || js.throw(vm, slot(h, 1)^)
}

@(private)
signal_abort :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	reason := arg_reason(d, args) or_return
	h := signal_new(d, js.TRUE, reason) or_return
	return js.object_value(h), true
}