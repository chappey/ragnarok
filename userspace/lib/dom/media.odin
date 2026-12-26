#+vet !unused-procedures
package dom

import "lib:js"

/*
<audio>, <video> and <canvas> as a script sees them. This browser plays and draws none of them, and says so in the ways that
a page can ask: no type can be played, `play` fails, and a canvas has no context.
https://html.spec.whatwg.org/multipage/media.html https://html.spec.whatwg.org/multipage/canvas.html
*/

@(private="file")
this_tag :: proc "contextless" (vm: ^VM, this: Value, is_canvas: bool) -> (d: ^Dom, ok: bool) {
	d = of(vm)
	if id, is_node := node_in(d, this); is_node && doc(d).nodes[id].kind == .Element {
		#partial switch doc(d).nodes[id].tag {
		case .Canvas:        return d, is_canvas || js.throw_type(vm, "Illegal invocation")
		case .Audio, .Video: return d, !is_canvas || js.throw_type(vm, "Illegal invocation")
		}
	}
	return d, js.throw_type(vm, "Illegal invocation")
}

@(private)
Player_Get :: enum i32 {Zero, One, True, False, Null, Empty, No_Number, Ranges, Network}

@(private)
player_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Player_Get(js.as_int(vm.callee.data[0]))
	d := this_tag(vm, this, false) or_return
	if h, _ := js.as_host(this); d.player != js.UNDEFINED && what < .Empty {
		if set := js.hidden_get(h, d.player); js.is_object(set) {
			if v := js.get(vm, set, vm.callee.name) or_return; v != js.UNDEFINED {
				return v, true
			}
		}
	}
	switch what {
	case .Zero:  return js.int_value(0), true
	case .One:   return js.int_value(1), true
	case .True:  return js.TRUE, true
	case .False: return js.FALSE, true
	case .Null:  return js.NULL, true
	case .Empty: return vm.names[.Empty], true
	case .Network: // NETWORK_NO_SOURCE if there is something that it could have tried
		id, _ := node_in(d, this)
		_, has := attr_of(d, id, "src")
		for at := doc(d).nodes[id].first; at != 0 && !has; at = doc(d).nodes[at].next {
			has = doc(d).nodes[at].tag == .Source
		}
		return js.int_value(3 if has else 0), true
	case .No_Number:
		zero := f64(0)
		return js.number_value(zero / zero), true
	case .Ranges: // https://html.spec.whatwg.org/multipage/media.html#time-ranges
		h := js.vm_new_object(vm)
		(h != nil) or_return
		js.keep(vm, js.object_value(h))
		prop(vm, h, "length", js.int_value(0)) or_return
		for name in ([2]string{"start", "end"}) {
			_ = js.vm_define_native(vm, h, name, ranges_at, 1) or_return
		}
		return js.object_value(h), true
	}
	return
}

@(private="file")
ranges_at :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return js.UNDEFINED, throw_dom(of(vm), .Index_Size, "There is no such range")
}

// What can be set is only remembered, in an object without a prototype that no script gets to see.
@(private)
player_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_tag(vm, this, false) or_return
	key, v := vm.callee.name, js.arg(args, 0)
	switch Player_Get(js.as_int(vm.callee.data[0])) {
	case .Zero, .One:
		number := js.to_number(vm, v) or_return
		if !(abs(number) <= max(f64)) {
			return js.UNDEFINED, js.throw_type(vm, "The number is not finite")
		}
		if key == (js.key_of(vm, "volume") or_return) && (number < 0 || number > 1) {
			return js.UNDEFINED, throw_dom(d, .Index_Size, "The volume is not from 0 to 1")
		}
		v = js.number_value(number)
	case .True, .False: v = js.bool_value(js.to_boolean(v))
	case .Null, .Empty, .No_Number, .Ranges, .Network:
	}
	if d.player == js.UNDEFINED {
		d.player = js.hidden_name(vm) or_return
	}
	js.keep(vm, v)
	h, _ := js.as_host(this)
	set := js.hidden_get(h, d.player)
	if !js.is_object(set) {
		made := js.vm_new_object(vm)
		(made != nil) or_return
		set = js.keep(vm, js.object_value(made))
		js.vm_set_proto(vm, made, nil) or_return
		js.hidden_set(vm, h, d.player, set) or_return
	}
	return js.UNDEFINED, js.define(vm, js.as_object(set), key, v)
}

@(private)
player_can_play :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	_ = this_tag(vm, this, false) or_return
	return vm.names[.Empty], true
}

@(private)
player_play :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, is_player := this_tag(vm, this, false)
	return promised(vm, js.UNDEFINED, is_player && throw_dom(d, .Not_Supported, "This browser plays no sound or video in a page"))
}

@(private)
player_nothing :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_ = this_tag(vm, this, false) or_return
	return js.UNDEFINED, true
}

@(private)
audio_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	id := element_make(d, "audio") or_return
	result = wrap(d, id) or_return
	js.vm_set_proto(vm, js.as_object(result), proto) or_return
	attr_from(d, id, "preload", js.key_of(vm, "auto") or_return) or_return
	if v := js.arg(args, 0); v != js.UNDEFINED {
		attr_from(d, id, "src", v) or_return
	}
	return result, true
}

// https://html.spec.whatwg.org/multipage/form-elements.html#dom-option
@(private)
option_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	id := element_make(d, "option") or_return
	result = wrap(d, id) or_return
	js.vm_set_proto(vm, js.as_object(result), proto) or_return
	put :: proc "contextless" (vm: ^VM, to: Value, name: string, v: Value) -> bool {
		js.vm_set_prop(vm, to, name, v)
		return vm.error == .None
	}
	if v := js.arg(args, 0); v != js.UNDEFINED {
		put(vm, result, "text", v) or_return
	}
	if v := js.arg(args, 1); v != js.UNDEFINED {
		put(vm, result, "value", v) or_return
	}
	if js.to_boolean(js.arg(args, 2)) {
		attr_from(d, id, "selected", vm.names[.Empty]) or_return
	}
	if js.to_boolean(js.arg(args, 3)) {
		put(vm, result, "selected", js.TRUE) or_return
	}
	return result, true
}

@(private)
canvas_context :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	_ = this_tag(vm, this, true) or_return
	return js.NULL, true
}

// What a canvas without a single pixel gives: https://html.spec.whatwg.org/multipage/canvas.html#dom-canvas-todataurl
@(private)
canvas_address :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_ = this_tag(vm, this, true) or_return
	return text_value(vm, "data:,")
}

@(private)
canvas_blob :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_tag(vm, this, true) or_return
	if !js.is_callable(js.arg(args, 0)) {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a function")
	}
	_ = later(d, canvas_blob_run, args[0]) or_return
	return js.UNDEFINED, true
}

@(private="file")
canvas_blob_run :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return js.call(vm, args[0], js.vm_global(vm), js.NULL)
}

@(private, rodata)
PLAYER_METHODS := [?]js.Method{{"canPlayType", player_can_play, 1}, {"load", player_nothing, 0}, {"pause", player_nothing, 0}, {"play", player_play, 0}}
@(private)
PLAYER_ROWS := [?]js.Accessor_Row {
	{"error", player_get, nil, i32(Player_Get.Null)}, {"currentSrc", player_get, nil, i32(Player_Get.Empty)}, {"networkState", player_get, nil, i32(Player_Get.Network)},
	{"readyState", player_get, nil, i32(Player_Get.Zero)}, {"buffered", player_get, nil, i32(Player_Get.Ranges)}, {"seekable", player_get, nil, i32(Player_Get.Ranges)},
	{"played", player_get, nil, i32(Player_Get.Ranges)}, {"seeking", player_get, nil, i32(Player_Get.False)}, {"ended", player_get, nil, i32(Player_Get.False)},
	{"paused", player_get, nil, i32(Player_Get.True)}, {"duration", player_get, nil, i32(Player_Get.No_Number)}, {"srcObject", player_get, player_set, i32(Player_Get.Null)},
	{"currentTime", player_get, player_set, i32(Player_Get.Zero)}, {"volume", player_get, player_set, i32(Player_Get.One)}, {"muted", player_get, player_set, i32(Player_Get.False)},
	{"playbackRate", player_get, player_set, i32(Player_Get.One)}, {"defaultPlaybackRate", player_get, player_set, i32(Player_Get.One)},
	{"preservesPitch", player_get, player_set, i32(Player_Get.True)},
}
@(private)
VIDEO_ROWS := [?]js.Accessor_Row{{"videoWidth", player_get, nil, i32(Player_Get.Zero)}, {"videoHeight", player_get, nil, i32(Player_Get.Zero)}}
@(private, rodata)
PLAYER_CONSTANTS := [?]js.Constant {
	{"NETWORK_EMPTY", 0}, {"NETWORK_IDLE", 1}, {"NETWORK_LOADING", 2}, {"NETWORK_NO_SOURCE", 3},
	{"HAVE_NOTHING", 0}, {"HAVE_METADATA", 1}, {"HAVE_CURRENT_DATA", 2}, {"HAVE_FUTURE_DATA", 3}, {"HAVE_ENOUGH_DATA", 4},
}
@(private, rodata)
CANVAS_METHODS := [?]js.Method{{"getContext", canvas_context, 1}, {"toBlob", canvas_blob, 1}, {"toDataURL", canvas_address, 0}}

// A Path2D has nothing that it could be drawn on, so it takes all and keeps none of it. Some pages make them before they ask
// for a context.
@(private)
path_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := proto_for_new(vm) or_return
	h := record_on(of(vm), proto, .Plain, &RECORD_CLASS) or_return
	return js.object_value(h), true
}

@(private)
path_add :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return js.UNDEFINED, true
}

@(private, rodata)
PATH_METHODS := [?]js.Method {
	{"addPath", path_add, 1}, {"arc", path_add, 5}, {"arcTo", path_add, 5}, {"bezierCurveTo", path_add, 6}, {"closePath", path_add, 0}, {"ellipse", path_add, 7},
	{"lineTo", path_add, 2}, {"moveTo", path_add, 2}, {"quadraticCurveTo", path_add, 4}, {"rect", path_add, 4}, {"roundRect", path_add, 4},
}
