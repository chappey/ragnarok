#+vet !unused-procedures
package dom

import "lib:encoding/charset"
import "lib:fmt"
import "lib:math"
import "lib:net/url"
import "lib:strings"
import "lib:web/css"
import "lib:web/html"
import "lib:web/js"
import "lib:web/page"

// The window, the document, scripts and timers. https://html.spec.whatwg.org/multipage/nav-history-apis.html#the-window-object

@(private)
now :: proc "contextless" (d: ^Dom) -> f64 {
	return d.hooks.now(d.hooks.user_ptr)
}

@(private)
native_make :: proc "contextless" (d: ^Dom, native: js.Native_Proc) -> (f: Value, ok: bool) {
	holder := js.vm_new_object(&d.vm)
	(holder != nil) or_return
	made := js.vm_define_native(&d.vm, holder, "", native) or_return
	return js.keep(&d.vm, js.object_value(made)), true
}

// What a name means that is no variable: an element with that name. https://html.spec.whatwg.org/multipage/nav-history-apis.html#named-access-on-the-window-object
@(private)
NAMES_CLASS := js.Host_Class{find = names_find, trace = names_trace, names_behind = true}

@(private)
names_trace :: proc "contextless" (vm: ^VM, h: ^js.Host) {
	listeners_mark(of(vm), h)
}

@(private)
names_find :: proc "contextless" (vm: ^VM, h: ^js.Host, key: Value) -> (value: Value, flags: js.Property_Flags, has, ok: bool) {
	if !js.is_string(key) {
		w := frame_at(of(vm), html.ROOT, int(js.as_int(key))) if js.is_int(key) else nil
		return js.object_value(w) if w != nil else js.UNDEFINED, {.Configurable}, w != nil, true
	}
	d := of(vm)
	buffer: [256]u8
	name, fits := name_take(js.as_string(key), &buffer, false)
	if !fits || name == "" {
		return js.UNDEFINED, {}, false, true
	}
	doc := doc(d)
	for at := doc.html; at != 0; at = html.following(doc, at) {
		js.burn(vm, 1) or_return
		n := &doc.nodes[at]
		if n.kind != .Element || n.attr_count == 0 {
			continue
		}
		called, _ := attr_of(d, at, "id")
		if called != name && n.space == .None {
			#partial switch n.tag {
			case .Embed, .Form, .Img, .Object, .Iframe: called, _ = attr_of(d, at, "name")
			}
		}
		if called == name {
			value = wrap(d, at) or_return
			if id, _ := attr_of(d, at, "id"); id != name && is_frame(n) {
				if f := frame_find(d, at); f != nil {
					value = js.object_value(f.window)
				}
			}
			has = true
			break
		}
	}
	return value, {.Writable, .Configurable}, has, true
}

@(private)
window_make :: proc "contextless" (d: ^Dom) -> bool {
	vm := &d.vm
	proto := proto_of(d, .Window if d.view != nil else .Worker_Scope) or_return
	d.names = js.vm_new_object(vm, proto, nil, u32(What.Names), &NAMES_CLASS)
	(d.names != nil) or_return
	js.vm_set_proto(vm, vm.global, d.names) or_return
	for &class, which in classes {
		if d.view == nil && !IN_WORKERS[which] || d.view != nil && which == .Worker_Scope {
			continue
		}
		if class.name != "" && which != .Performance && which != .Css && which != .Readable_Iterator {
			js.vm_define_class(vm, &class) or_return
		}
	}
	d.runner = native_make(d, work_run) or_return
	if maker := js.vm_get_prop(vm, js.vm_global(vm), "URL") or_else js.UNDEFINED; js.is_object(maker) {
		_ = js.vm_define_native(vm, js.as_object(maker), "createObjectURL", blob_address_make, 1) or_return
		_ = js.vm_define_native(vm, js.as_object(maker), "revokeObjectURL", blob_address_end, 1) or_return
	}
	if d.view == nil {
		vm.temps_count = 0
		return true
	}
	js.vm_builtins_end(vm)
	js.vm_set_prop(vm, js.vm_global(vm), "HTMLDocument", js.vm_get_prop(vm, js.vm_global(vm), "Document") or_else js.UNDEFINED)
	vm.temps_count = 0
	return true
}

@(private)
Window_Get :: enum i32 {
	Self, Document, Location, Navigator, Null, Zero, False, Event, Width, Height, Ratio, Performance, Origin, True, Empty, Css, History, Screen, Customs, Secure,
	Parent, Top, Frame_Element, Length, Closed, Name,
}

@(private)
window_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	what := Window_Get(js.as_int(vm.callee.data[0]))
	switch what {
	case .Self, .Document, .Location, .Parent, .Top, .Frame_Element, .Length, .Closed, .Name: return window_part(d, window_in(this), what)
	case .Navigator:   return single(d, .Navigator, .Plain)
	case .Performance: return single(d, .Performance, .Plain)
	case .Css:         return single(d, .Css, .Plain)
	case .History:     return single(d, .History, .History)
	case .Customs:     return single(d, .Custom_Elements, .Plain)
	case .Null:        return js.NULL, true
	case .Screen: // which is only told as large as the window: https://drafts.csswg.org/cssom-view/#the-screen-interface
		h := js.vm_new_object(vm)
		(h != nil) or_return
		js.keep(vm, js.object_value(h))
		zoom := max(d.view.c.zoom, 0.01)
		for name, i in ([?]string{"width", "availWidth", "height", "availHeight"}) {
			prop(vm, h, name, js.number_value(f64((d.view.c.width if i < 2 else d.view.c.height) / zoom))) or_return
		}
		for name in ([2]string{"availLeft", "availTop"}) {
			prop(vm, h, name, js.int_value(0)) or_return
		}
		for name in ([2]string{"colorDepth", "pixelDepth"}) {
			prop(vm, h, name, js.int_value(24)) or_return
		}
		return js.object_value(h), true
	case .Zero:        return js.int_value(0), true
	case .False:       return js.FALSE, true
	case .True:        return js.TRUE, true
	case .Secure:      return js.bool_value(is_secure(d.address)), true
	case .Event:       return d.event, true
	case .Width:       return js.number_value(f64(d.view.c.width / max(d.view.c.zoom, 0.01))), true
	case .Height:      return js.number_value(f64(d.view.c.height / max(d.view.c.zoom, 0.01))), true
	case .Ratio:       return js.number_value(f64(d.view.c.zoom)), true
	case .Origin:      return address_part(vm, d.address, 8)
	case .Empty:       return vm.names[.Empty], true
	}
	return
}

// The one object of its kind
@(private)
single :: proc "contextless" (d: ^Dom, which: Interface, what: What) -> (v: Value, ok: bool) {
	h := kin_find(d, d.names, u32(which))
	if h == nil {
		h = record_new(d, which, what, &RECORD_CLASS) or_return
		kin_note(d, d.names, u32(which), h)
	}
	return js.object_value(h), true
}

@(private)
window_set_location :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return location_go(vm, this, args)
}

// Takes the place of what the window has under a name, as a script may: https://webidl.spec.whatwg.org/#Replaceable
@(private)
window_replace :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	w := window_in(this)
	return js.UNDEFINED, js.define(vm, w if w != nil else vm.global, vm.callee.name, js.arg(args, 0))
}

@(private)
window_report :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	return js.UNDEFINED, complain(of(vm), {value = args[0]})
}

// -- Location -- https://html.spec.whatwg.org/multipage/nav-history-apis.html#the-location-interface

// What addresses in the page count from: its own, or that of a <base> in its <head>
// https://html.spec.whatwg.org/multipage/urls-and-fetching.html#document-base-url
@(private)
base_of :: proc "contextless" (d: ^Dom, buffer: []u8, root := html.ROOT) -> string {
	if root != html.ROOT {
		return document_base(d, buffer, root)
	}
	doc := doc(d)
	for at := html.ROOT if doc.has_base else 0; at != 0; at = html.following(doc, at) {
		spend(d, 1)
		if n := &doc.nodes[at]; n.kind == .Element && n.tag == .Base && n.space == .None {
			if href, has := attr_of(d, at, "href"); has {
				if whole, fine := resolve(d, buffer, d.address, href); fine && is_base(whole) {
					return whole
				}
				break
			}
		}
	}
	return d.address
}

// The same as a script gets from `new URL`. False as well if it is longer than what we go to. js.address_resolve can need
// more room than there is here, but not for anything that fits into `buffer`, unless nearly all of it has to be escaped.
// `encoding` is that of the document that the address stands in.
@(private)
resolve :: proc "contextless" (d: ^Dom, buffer: []u8, base, text: string, encoding := charset.Encoding.Utf8) -> (whole: string, ok: bool) {
	if charset.for_output(encoding) != .Utf8 {
		room: [url.BYTES_MOST]u8
		return resolve(d, buffer, base, charset.query_encode(room[:], text, encoding) or_return)
	}
	href, result := js.address_resolve(text, base, d.whole[:])
	if result != .Valid || len(href) > len(buffer) {
		return "", false
	}
	return string(buffer[:copy(buffer, href)]), true
}

// An address as it is written in the page, whole
@(private)
address_of :: proc "contextless" (d: ^Dom, buffer: []u8, text: string) -> (whole: string, ok: bool) {
	base: [url.BYTES_MOST]u8
	spend(d, (len(text) + 2 * len(d.address)) / 8)
	return resolve(d, buffer, base_of(d, base[:]), text)
}

// The same as the document of a node means it, which counts from its own base and has an encoding
// https://html.spec.whatwg.org/multipage/urls-and-fetching.html#encoding-parsing-a-url
@(private)
address_in :: proc "contextless" (d: ^Dom, buffer: []u8, id: Id, text: string) -> (whole: string, ok: bool) {
	base: [url.BYTES_MOST]u8
	spend(d, (len(text) + 2 * len(d.address)) / 8)
	root := owner_of(d, id)
	return resolve(d, buffer, base_of(d, base[:], root), text, document_encoding(d, root))
}

// https://url.spec.whatwg.org/#concept-url-origin
@(private)
origin_write :: proc "contextless" (address: string, buffer: []u8) -> string {
	p := url.split(address)
	switch p.scheme {
	case "http", "https", "ws", "wss", "ftp":
		at := copy(buffer, p.scheme)
		at += copy(buffer[at:], "://")
		return string(buffer[:at + copy(buffer[at:], host_of(p.authority))])
	}
	return "null"
}

// Without a name and a password
@(private)
host_of :: proc "contextless" (authority: string) -> string {
	#reverse for c, i in transmute([]u8)authority {
		if c == '@' {
			return authority[i + 1:]
		}
	}
	return authority
}

@(private)
location_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := js.as_int(vm.callee.data[0])
	d, _ := this_record(vm, this, .Location) or_return
	return address_part(vm, location_address(d, this) or_return, what)
}

// The same of an <a>: https://html.spec.whatwg.org/multipage/links.html#htmlhyperlinkelementutils
@(private)
link_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := js.as_int(vm.callee.data[0])
	d, id := this_element(vm, this) or_return
	href, has := attr_of(d, id, "href")
	buffer: [url.BYTES_MOST]u8
	whole, fine := address_in(d, buffer[:], id, href)
	if !has || !fine {
		return text_value(vm, ":" if what == 1 else "")
	}
	return address_part(vm, whole, what)
}

// What is no address, or would be none, stays as it is.
@(private)
link_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	parts := [?]js.Address_Part{.Href, .Protocol, .Host, .Hostname, .Port, .Pathname, .Search, .Hash} // as link_get has them
	part := parts[js.as_int(vm.callee.data[0])]
	d, id := this_element(vm, this) or_return
	text := js.string_utf8(vm, arg_string(vm, args, 0) or_return) or_return
	href, has := attr_of(d, id, "href")
	buffer: [url.BYTES_MOST]u8
	whole, fine := address_in(d, buffer[:], id, href)
	if !has || !fine {
		return js.UNDEFINED, true
	}
	changed, valid := js.address_change(vm, whole, part, text) or_return
	return js.UNDEFINED, !valid || attr_from(d, id, "href", changed)
}

@(private)
address_part :: proc "contextless" (vm: ^VM, a: string, what: i32) -> (result: Value, ok: bool) {
	p := url.split(a)
	both := host_of(p.authority)
	host, port := both, ""
	for at := len(host) - 1; at >= 0 && host[at] != ']'; at -= 1 {
		if host[at] == ':' {
			host, port = host[:at], host[at + 1:]
			break
		}
	}
	path_at := len(p.scheme) + 1 + (2 + len(p.authority) if p.has_authority else 0)
	search_at := path_at + len(p.path)
	hash_at := search_at + (1 + len(p.query) if p.has_query else 0)
	text := ""
	switch what {
	case 0: text = a
	case 1: text = a[:len(p.scheme) + 1]
	case 2: text = both
	case 3: text = host
	case 4: text = port
	case 5: text = p.path
	case 6: text = a[search_at:hash_at] if len(p.query) > 0 else ""
	case 7: text = a[hash_at:] if len(p.fragment) > 0 else ""
	case 8:
		buffer: [url.BYTES_MOST]u8
		return text_value(vm, origin_write(a, buffer[:]))
	}
	return text_value(vm, text)
}

@(private)
location_go :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d := of(vm)
	s := arg_string(vm, args, 0) or_return
	taken := 0
	text := text_take(d, s, &taken) or_return
	buffer: [url.BYTES_MOST]u8
	whole, fine := address_in(d, buffer[:], root_entered(d), text)
	if !fine {
		return js.UNDEFINED, throw_dom(d, .Syntax, "Invalid URL")
	}
	if w := location_window(d, this); w != nil {
		element, _ := node_in(d, slot(w, W_ELEMENT)^)
		f := frame_find(d, element)
		if f == nil || f.window != w {
			return js.UNDEFINED, true
		}
		return js.UNDEFINED, frame_send(d, f, whole, root_running(d))
	}
	if d.hooks.go != nil {
		d.hooks.go(d.hooks.user_ptr, whole)
	}
	return js.UNDEFINED, true
}

@(private)
location_reload :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	if w := location_window(d, this); w != nil {
		element, _ := node_in(d, slot(w, W_ELEMENT)^)
		if f := frame_find(d, element); f != nil && f.window == w && f.root.id != 0 && !f.is_first { // else what it shows first is still to come
			address := document_address(d, f.root.id)
			there := js.NULL if address == "about:srcdoc" else text_value(vm, address) or_return
			js.keep(vm, there)
			return js.UNDEFINED, frame_go(d, f, there, f.referrer, delays = false)
		}
		return js.UNDEFINED, true
	}
	if d.hooks.go != nil {
		d.hooks.go(d.hooks.user_ptr, d.address)
	}
	return js.UNDEFINED, true
}

@(private)
navigator_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	switch js.as_int(vm.callee.data[0]) {
	case 0: return text_value(vm, of(vm).hooks.agent)
	case 1: return text_value(vm, "en-US")
	case 2:
		v := text_value(vm, "en-US") or_return
		more := text_value(vm, "en") or_return
		list := js.array_of(vm, v, more)
		return js.object_value(list), list != nil
	case 3: return text_value(vm, "Netscape")
	case 4: return text_value(vm, "Mozilla")
	case 5: return text_value(vm, "Gecko")
	case 6: // https://html.spec.whatwg.org/multipage/system-state.html#dom-navigator-appversion
		agent := of(vm).hooks.agent
		MOZILLA :: "Mozilla/"
		return text_value(vm, agent[len(MOZILLA):] if len(agent) > len(MOZILLA) && agent[:len(MOZILLA)] == MOZILLA else "5.0")
	case 7: return js.TRUE, true
	case 8: return js.FALSE, true
	case 11: return text_value(vm, "Linux x86_64") // what the agent says, too
	case 13: return text_value(vm, "Google Inc.") // the two that go with an agent that names Chrome
	case 14: return text_value(vm, "20030107")
	case 12: return js.bool_value(of(vm).hooks.cookies != nil), true
	case 9: return js.int_value(1), true
	case 10: return js.int_value(0), true
	}
	return vm.names[.Empty], true
}

// -- matchMedia -- https://drafts.csswg.org/cssom-view/#extensions-to-the-window-interface

@(private)
window_match_media :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	s := arg_string(vm, args, 0) or_return
	said := js.keep(vm, js.string_value(s))
	buffer, into: [1024]u8
	if int(s.length) * 3 <= len(buffer) {
		said = js.keep(vm, text_value(vm, css.media_text(&of(vm).view.c, js.string_text(s, buffer[:]), into[:])) or_return)
	}
	h := record_new(of(vm), .Media_Query_List, .Media, &RECORD_CLASS, said, js.FALSE) or_return // and what was told last
	result = js.keep(vm, js.object_value(h))
	slot(h, 1)^ = media_fits(of(vm), h) or_return
	return result, true
}

@(private)
media_fits :: proc "contextless" (d: ^Dom, h: ^js.Host) -> (fits: Value, ok: bool) {
	taken := 0
	text := text_take(d, js.as_string(slot(h, 0)^), &taken) or_return
	return js.bool_value(css.media_matches(&d.view.c, text)), js.burn(&d.vm, len(text))
}

@(private)
media_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := js.as_int(vm.callee.data[0])
	d, h := this_record(vm, this, .Media) or_return
	if what == 0 {
		return slot(h, 0)^, true
	}
	return media_fits(d, h)
}

// `addListener`, which came before `addEventListener`
@(private)
media_listen :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	type := text_value(vm, "change") or_return
	return target_add(vm, this, {type, js.arg(args, 0)})
}

@(private)
media_unlisten :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	type := text_value(vm, "change") or_return
	return target_remove(vm, this, {type, js.arg(args, 0)})
}

// -- Timers -- https://html.spec.whatwg.org/multipage/timers-and-user-prompts.html#timers

@(private)
timer_make :: proc "contextless" (vm: ^VM, args: []Value, repeats: bool) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d := of(vm)
	f := args[0]
	delay := 0
	if js.arg(args, 1) != js.UNDEFINED {
		wait := js.to_int32(vm, args[1]) or_return
		delay = max(int(wait), 0)
	}
	d.timer_serial += 1
	id := d.timer_serial
	if !js.is_callable(f) {
		f = js.string_value(js.to_string(vm, f) or_return)
		if !vm.can_evaluate {
			say(d, "The site does not allow a timer with a text as its script")
			return js.int_value(i32(id)), true
		}
		js.keep(vm, f)
	}
	depth := d.timer_depth + 1
	if depth > 5 {
		delay = max(delay, 4)
	}
	list := js.UNDEFINED
	if js.is_string(f) { // https://html.spec.whatwg.org/multipage/timers-and-user-prompts.html#timer-initialisation-steps
		base, owner := js.vm_origin_running(vm)
		a := js.array_of(vm, js.scope_value(js.scope_running(vm)), base, js.int_value(i32(owner)))
		(a != nil) or_return
		list = js.object_value(a)
	} else if len(args) > 2 {
		a := js.array_of(vm, ..args[2:])
		(a != nil) or_return
		list = js.object_value(a)
	}
	t := Timer{callback = f, args = list, due = now(d) + f64(delay), every = f64(delay) if repeats else -1, id = id, order = id, depth = depth}
	return js.int_value(i32(id)), timer_add(d, t)
}

@(private)
timer_add :: proc "contextless" (d: ^Dom, new: Timer) -> bool {
	spend(d, TIMERS_MOST / 8)
	for &t in d.timers {
		if t.id == 0 {
			t = new
			return true
		}
	}
	return js.throw_range(&d.vm, "The page has too many timers")
}

// When the next frame is, 60 of which are in a second. At the time of one, rounding can say that it is still to come.
@(private)
frame_next :: proc "contextless" (d: ^Dom) -> f64 {
	FRAME :: 1000.0 / 60
	number := math.floor(now(d) / FRAME) + 1
	return number * FRAME if number * FRAME > now(d) else (number + 1) * FRAME
}

/*
A timer for the next frame. All that are asked for in one frame are due together. They share their numbers with the other
timers, and `cancelAnimationFrame` ends those as well, which no page can count on.
https://html.spec.whatwg.org/multipage/imagebitmap-and-animations.html#dom-animationframeprovider-requestanimationframe
*/
@(private)
window_request_frame :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	if !js.is_callable(js.arg(args, 0)) {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a function")
	}
	d.timer_serial += 1
	t := Timer{callback = args[0], args = js.UNDEFINED, due = frame_next(d), every = -1, id = d.timer_serial, order = d.timer_serial, frame = true}
	return js.int_value(i32(d.timer_serial)), timer_add(d, t)
}

@(private)
window_set_timeout :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return timer_make(vm, args, false)
}

@(private)
window_set_interval :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return timer_make(vm, args, true)
}

@(private)
window_clear_timer :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	id := js.to_int32(vm, js.arg(args, 0)) or_return
	spend(of(vm), TIMERS_MOST / 8)
	for &t in of(vm).timers {
		if t.id == u32(id) && id > 0 {
			t = {}
		}
	}
	return js.UNDEFINED, true
}

@(private)
window_queue_microtask :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	return js.UNDEFINED, js.vm_queue_microtask(vm, args[0])
}

@(private)
timer_next :: proc "contextless" (d: ^Dom, frames: bool) -> ^Timer {
	first: ^Timer
	for &t in d.timers {
		if t.id != 0 && (frames || !t.frame) && (first == nil || t.due < first.due || t.due == first.due && t.order < first.order) {
			first = &t
		}
	}
	return first
}

// When the next timer is due, in milliseconds of `Hooks.now`. Without `frames` those for the next frame wait, as nobody
// can see the page. https://html.spec.whatwg.org/multipage/webappapis.html#rendering-opportunity
timer_due :: proc "contextless" (d: ^Dom, frames := true) -> (due: f64, has: bool) {
	if d.view != nil && d.view.c.is_made && page.lacks_rules(d.view) {
		look_now(d)
	}
	transitions_take(d) // of what was found when the page was shown
	t := timer_next(d, frames)
	return t.due if t != nil else 0, t != nil
}

// Runs one timer that is due. False if there is none.
timer_run :: proc "contextless" (d: ^Dom, frames := true) -> (ran: bool) {
	vm := &d.vm
	at := timer_next(d, frames)
	if at == nil || at.due > now(d) || d.ended != .None {
		return false
	}
	t := at^
	if t.every >= 0 {
		d.timer_serial += 1
		at.order, at.depth = d.timer_serial, t.depth + 1
		at.due = max(at.due, now(d)) + max(t.every, 4 if t.depth > 5 else 0)
	} else {
		at^ = {}
	}
	js.keep(vm, t.callback)
	js.keep(vm, t.args)
	args: []Value
	if t.args != js.UNDEFINED {
		list := (^js.Array)(js.as_object(t.args))
		args = list.items[:list.count]
	}
	time := [1]Value{js.number_value(now(d))}
	if t.frame {
		args = time[:]
	}
	d.timer_depth = t.depth
	eval_look(d)
	if js.is_string(t.callback) {
		if text, ok := js.string_utf8(vm, js.as_string(t.callback)); ok {
			script_do(d, 0, text, d.address, (^js.Scope)(js.as_pointer(args[0])), args[1], u32(js.as_int(args[2])))
		}
	} else if _, caught, threw, ok := js.vm_call_guarded(vm, t.callback, js.vm_global_of(vm, t.callback), ..args); ok && threw {
		complain(d, caught)
	}
	d.timer_depth = 0
	jobs_run(d)
	return true
}

// -- Scripts --

@(private)
Work :: #type proc "contextless" (d: ^Dom, data: rawptr) -> bool

@(private)
work_run :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	work, data := d.work, d.work_data
	d.work, d.work_data = nil, nil
	return js.UNDEFINED, work == nil || work(d, data)
}

// Does something in a native, and takes what it throws. False if the script has to end.
@(private)
guarded :: proc "contextless" (d: ^Dom, work: Work, data: rawptr) -> (caught: js.Caught, threw, ok: bool) {
	d.work, d.work_data = work, data
	_, caught, threw, ok = js.vm_call_guarded(&d.vm, d.runner, js.UNDEFINED)
	return
}

// Does something that needs its objects until it is through. In a native they are safe as they are, but outside of one the
// VM forgets what it noted whenever a function of a script returns.
@(private)
as_native :: proc "contextless" (d: ^Dom, work: Work, data: rawptr) -> bool {
	if d.vm.depth > 0 {
		return work(d, data)
	}
	_, threw, ok := guarded(d, work, data)
	return ok && !threw
}

// Runs what waits for promises, and tells of those that nobody took care of. After each thing that the host starts.
@(private)
jobs_run :: proc "contextless" (d: ^Dom) {
	vm := &d.vm
	if vm.depth > 0 {
		return
	}
	defer ended_note(d)
	if vm.temps_count = 0; ended_note(d) {
		return
	}
	if vm.host_due { // what the parser or the user did to elements of scripts
		as_native(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {return true}, nil)
	}
	js.vm_drain_microtasks(vm)
	for vm.error == .None {
		r, has := js.vm_rejection_next(vm)
		if !has {
			break
		}
		as_native(d, rejection_tell, rawptr(&r)) or_break
		js.vm_drain_microtasks(vm)
	}
	base_settle(d)
	load_send(d)
}

// `data` is what js.vm_rejection_next gave. https://html.spec.whatwg.org/multipage/webappapis.html#notify-about-rejected-promises
@(private)
rejection_tell :: proc "contextless" (d: ^Dom, data: rawptr) -> bool {
	vm, r := &d.vm, (^js.Rejection)(data)^
	js.keep(vm, r.promise)
	js.keep(vm, r.reason)
	type := text_value(vm, "rejectionhandled" if r.is_handled else "unhandledrejection") or_return
	e := event_make(d, .Rejection_Event, type, {.Ready, .Trusted, .Cancelable}) or_return
	slot(e, E_FIELDS)^, slot(e, E_FIELDS + 1)^ = r.promise, r.reason
	w := window_in(js.vm_error_global(r.reason))
	is_fine := dispatch(d, w if w != nil else d.names, e) or_return
	if is_fine && !r.is_handled {
		s := error_said(d, r.reason) or_return
		buffer: [512]u8
		copy(buffer[:], "Uncaught (in promise) ")
		at := len("Uncaught (in promise) ")
		say(d, string(buffer[:at + copy(buffer[at:], js.string_text(s, buffer[256:]))]))
	}
	return true
}

// A script that took too long or too much memory was cut off anywhere, so nothing of the page runs after it.
@(private)
ended_note :: proc "contextless" (d: ^Dom) -> bool {
	if d.vm.error > .Thrown {
		d.ended = d.vm.error
		if d.vm.error_line > 0 {
			name: [160]u8
			d.ended_at_count = len(fmt.bprintf(d.ended_at[:], "%s:%i:%i", js.vm_error_name(&d.vm, name[:]), d.vm.error_line, d.vm.error_column))
		}
	}
	return d.ended != .None
}

@(private)
fresh_set :: proc "contextless" (d: ^Dom, id: Id) {
	if !bit(d.fresh[:], id) {
		d.fresh[id / 64] |= 1 << (id % 64)
		d.fresh_count += 1
	}
}

@(private)
fresh_clear :: proc "contextless" (d: ^Dom, id: Id) {
	if bit(d.fresh[:], id) {
		d.fresh[id / 64] &~= 1 << (id % 64)
		d.fresh_count -= 1
	}
}

// https://html.spec.whatwg.org/multipage/scripting.html#prepare-the-script-element
@(private)
is_script_type :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	type, has := attr_of(d, id, "type")
	if !has {
		type, has = attr_of(d, id, "language")
		if !has || type == "" {
			return true
		}
		return html.same(type, "javascript") || html.same(type, "jscript") || html.same(type[:min(len(type), 12)], "javascript1.")
	}
	if type == "" {
		return true
	}
	words := type
	type, _ = word_next(&words)
	return is_script_name(type)
}

// https://mimesniff.spec.whatwg.org/#javascript-mime-type
@(private)
is_script_name :: proc "contextless" (type: string) -> bool {
	switch len(type) {
	case 15: return html.same(type, "text/javascript") || html.same(type, "text/ecmascript")
	case 22: return html.same(type, "application/javascript") || html.same(type, "application/ecmascript")
	case 24: return html.same(type, "application/x-javascript") || html.same(type, "application/x-ecmascript")
	case 17, 12, 13: return html.same(type, "text/x-javascript") || html.same(type, "text/x-ecmascript") || html.same(type, "text/jscript")
	}
	return false
}

/*
Runs the scripts among the nodes from `first` to `last`, which were just put somewhere, as they are to run at once, and opens the
frames there. They can do anything, so all of them are found before.
https://html.spec.whatwg.org/multipage/scripting.html#script-processing-model
*/
@(private)
scripts_start :: proc "contextless" (d: ^Dom, first, last: Id) -> bool {
	if d.fresh_count == 0 && !d.frames_due || first == 0 {
		return true
	}
	d.frames_due = false
	vm := &d.vm
	doc := doc(d)
	up := doc.nodes[first].parent
	if !is_shown(d, up) {
		return true
	}
	list := js.array_new(vm)
	(list != nil) or_return
	note :: proc "contextless" (d: ^Dom, list: ^js.Array, id: Id) -> bool {
		if n := &doc(d).nodes[id]; (n.tag != .Script || !bit(d.fresh[:], id)) && !is_frame(n) {
			return true
		}
		v := wrap(d, id) or_return
		return js.array_push(&d.vm, list, v)
	}
	temps := vm.temps_count
	note(d, list, up) or_return
	for at := first; at != 0; at = doc.nodes[at].next {
		for one := at; one != 0; one = html.all_following(doc, one, at) {
			spend(d, 1)
			note(d, list, one) or_return
			vm.temps_count = temps
		}
		if at == last {
			break
		}
	}
	for i in 0 ..< int(list.count) {
		id, _ := node_in(d, list.items[i])
		if is_frame(&doc.nodes[id]) && is_shown(d, id) {
			frame_open(d, id) or_return
			vm.temps_count = temps
			continue
		}
		if !is_shown(d, id) || !bit(d.fresh[:], id) || scope_of(d, id) == nil {
			continue
		}
		kind := script_kind(d, id)
		if kind == .None || kind != .Classic && !is_in_page(d, id) { // a frame has no modules
			continue
		}
		_, has := attr_of(d, id, "src")
		if !has && !has_own_text(d, id) { // it can still get some, and is run then
			continue
		}
		fresh_clear(d, id)
		if kind == .Import_Map {
			import_map_take(d, id) or_return
			continue
		}
		if has || kind == .Module {
			if lacks_address(d, id) {
				script_lose(d, id) or_return
			} else if d.hooks.fetch != nil {
				d.hooks.fetch(d.hooks.user_ptr, html.ref_of(doc, id))
			}
			continue
		}
		script_inline(d, id) or_return
		vm.temps_count = temps
	}
	return true
}

// The `src` of a <script> is another one. If it was put somewhere without anything that could run, it runs now.
// https://html.spec.whatwg.org/multipage/scripting.html#script-processing-model
@(private)
script_attr_note :: proc "contextless" (d: ^Dom, id: Id) {
	if !bit(d.fresh[:], id) || doc(d).nodes[id].space != .None || !has_attr(d, id, "src") || !is_shown(d, id) {
		return
	}
	if f := frame_around(d, id); f == nil || f.parts == nil { // or else its turn is still to come: frame_step
		scripts_start(d, id, id)
	}
}

// Whether a script says that it has an address, but not which one: then nothing is asked for.
@(private)
lacks_address :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	src, has := attr_of(d, id, "src")
	return has && src == ""
}

// Has a script hear `error` once the one that runs is over.
@(private)
script_lose :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	v := wrap(d, id) or_return
	js.keep(&d.vm, v)
	_, ok := later(d, proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		if id, has := node_in(d, args[0]); has {
			event_send(d, id, "error", {})
		}
		return js.UNDEFINED, vm.error == .None
	}, v)
	return ok
}

// What is in elements in a <script> does not count.
@(private)
has_own_text :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	doc := doc(d)
	for at := doc.nodes[id].first; at != 0; at = doc.nodes[at].next {
		spend(d, 1)
		if n := &doc.nodes[at]; n.kind == .Text && n.text.count > 0 {
			return true
		}
	}
	return false
}

// Runs what stands in a <script>, if the page may have it.
@(private)
script_inline :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	doc := doc(d)
	n := &doc.nodes[id]
	if n.first == 0 {
		return true
	}
	text := ""
	if n.first == n.last && doc.nodes[n.first].kind == .Text {
		text = html.text_of(doc, doc.nodes[n.first].text)
	} else {
		v := text_in(d, id, only_own = true) or_return
		js.keep(&d.vm, v)
		taken := 0
		text = text_take(d, js.as_string(v), &taken) or_return
	}
	if !is_allowed(d, .Inline, id, text) {
		say(d, "The site does not allow a script that stands in this page")
		return true
	}
	return script_do(d, id, text, document_address(d, owner_of(d, id)))
}

/*
What names in `import()` count from in a script, if that is not its name: for one that stands in the page, the base of its document as
it is now. The name of one with an address is that address, unless whoever brought it has another name for it.
https://html.spec.whatwg.org/multipage/scripting.html#prepare-the-script-element
*/
@(private = "file")
script_base :: proc "contextless" (d: ^Dom, id: Id, name: string) -> (base: Value, ok: bool) {
	room: [url.BYTES_MOST]u8
	src, has := attr_of(d, id, "src")
	if !has {
		return text_value(&d.vm, base_of(d, room[:], owner_of(d, id)))
	}
	if _, is_address := resolve(d, room[:], "", name); is_address || url.is_data(name) {
		return js.UNDEFINED, true
	}
	whole, fine := address_in(d, room[:], id, src)
	if !fine {
		return js.UNDEFINED, true
	}
	return text_value(&d.vm, whole)
}

// `text` is copied before any of it runs. False if the script has to end. One that is in no element belongs to the page if `scope`
// is nil, and has the `base` and the `owner` of js.vm_eval. What comes out of it is put into the first place of `result`.
@(private)
script_do :: proc "contextless" (d: ^Dom, id: Id, text, name: string, scope: ^js.Scope = nil, base := js.UNDEFINED, owner: u32 = 0, result: ^js.Array = nil) -> bool {
	if d.ended != .None {
		return false
	}
	vm := &d.vm
	scope := scope
	if id != 0 {
		if scope = scope_of(d, id); scope == nil { // its frame is gone
			return true
		}
	}
	before := js.keep(vm, d.script)
	defer d.script = before
	d.script = js.NULL
	if id != 0 {
		v := wrap(d, id) or_return
		d.script = v if is_shown(d, id) else js.NULL
	}
	Source_Text :: struct {
		id:         Id,
		text, name: string,
		base:       Value,
		owner:      u32,
		scope:      ^js.Scope,
		result:     ^js.Array,
	}
	eval :: proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		s := (^Source_Text)(data)
		if s.id != 0 {
			s.base = script_base(d, s.id, s.name) or_return
		}
		v, error := js.vm_eval(&d.vm, s.text, s.name, owner = s.owner, scope = s.scope, base = s.base)
		if s.result != nil && error == .None {
			s.result.items[0] = v
		}
		return error == .None
	}
	source := Source_Text{id, text, name, base, u32(nonce_of(d, id)) if id != 0 else owner, scope, result}
	entry := d.entry
	defer d.entry = entry
	d.entry = vm.frame_count
	eval_look(d)
	caught, threw := guarded(d, eval, rawptr(&source)) or_return
	return !threw || complain(d, caught)
}

/*
Reads the page on until there is a script that has an address, for which it has to wait: then `script_run` is to be called
with it, and this again. Scripts in the page itself run in here.
*/
read_on :: proc "contextless" (d: ^Dom) -> (script: html.Ref, waits: bool) {
	for {
		from := doc(d).node_count
		id := page.read_on(d.view)
		as_native(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {
			for at in (^int)(data)^ ..< doc(d).node_count {
				details_came(d, Id(at))
				style_module_came(d, Id(at)) or_return
				style_tell_later(d, Id(at))
				picture_lack_note(d, Id(at))
				sheet_link_note(d, Id(at))
				player_came(d, Id(at))
				if doc(d).nodes[at].tag == .Track && is_in_page(d, Id(at)) {
					track_came(d, Id(at))
				}
			}
			return true
		}, &from)
		tracks_read(d)
		if d.players_due {
			d.players_due = false
			jobs_run(d)
		}
		d.version += 1
		d.pictures_due = true
		d.sheets_due = true // a script in the middle of the page can ask for sizes
		frames_read(d)
		if d.def_count > 0 {
			customs_note(d, html.ROOT, .Upgrade)
			jobs_run(d)
		}
		if id == 0 {
			return
		}
		if !is_in_page(d, id) { // in a <template>, for one, whose copies are run where they are put
			fresh_set(d, id)
			continue
		}
		kind := script_kind(d, id)
		if kind == .None {
			continue
		}
		if kind == .Import_Map {
			import_map_take(d, id)
			jobs_run(d)
			continue
		}
		if lacks_address(d, id) {
			id := id
			as_native(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {return script_lose(d, (^Id)(data)^)}, &id)
			continue
		}
		if _, has := attr_of(d, id, "src"); has || kind == .Module {
			return html.ref_of(doc(d), id), true
		}
		script_inline(d, id)
		jobs_run(d)
	}
}

// Runs a script that has come from the network, or a text that belongs to no element, or gives a <track> its file. If `script` is a frame, the text is the bytes
// of the page for it, from `name`, in the encoding that its server has `said` or, as for any page, in the one that is found in it.
// `type` is PAGE_HTML or PAGE_XML. Whoever does not know it does not say so, and then the name or the text has to look like a page.
script_run :: proc "contextless" (d: ^Dom, script: html.Ref, text, name: string, type := "", said := charset.Encoding.Unknown) {
	id := html.find(doc(d), script)
	if id != 0 && is_frame(&doc(d).nodes[id]) {
		type := type
		if type == "" && text != "" {
			type = page_type(name)
			if type == "" && is_markup(text) {
				type = PAGE_HTML
			}
		}
		frame_came(d, {asked = script, text = text, name = name, type = type, said = said, is_empty = text == ""})
		return
	}
	if id != 0 && track_answered(d, id, text, true) {
		return
	}
	script_do(d, id, text, name)
	jobs_run(d)
	if id = html.find(doc(d), script); id != 0 {
		event_send(d, id, "load", {})
	}
	frame_resume(d, script)
}

/*
The text of a script whose address has all of it, if the page may have that. It stays where it is until the next object is made.
https://fetch.spec.whatwg.org/#data-urls
Left out: one with `integrity`, as only the program can look at that.
*/
@(private = "file")
script_unpack :: proc "contextless" (d: ^Dom, id: Id) -> (text, name: string, ok: bool) {
	name, _ = attr_of(d, id, "src")
	name = strings.trim_controls(name)
	data := url.data_open(name) or_return
	if d.hooks.allows == nil && has_policy(d, owner_of(d, id)) { // and nobody is there who could say what that means
		return
	}
	if d.ended != .None || script_kind(d, id) != .Classic || has_attr(d, id, "integrity") || !is_allowed(d, .Address, id, name) {
		return
	}
	d.vm.temps_count = 0
	spend(d, len(name) / 16)
	b, has_room := js.vm_new_buffer(&d.vm, len(data.rest) + 3)
	if !has_room {
		js.exception_take(&d.vm)
		ended_note(d)
		return
	}
	js.keep(&d.vm, js.object_value(b))
	count := url.data_next(&data, b.bytes[:b.length]) or_return
	return string(b.bytes[:count]), name, true
}

// One that did not come, or that the program asks nobody for as its address is a data URL: then it `ran`, if it may
script_fail :: proc "contextless" (d: ^Dom, script: html.Ref) -> (ran: bool) {
	if id := html.find(doc(d), script); id != 0 && is_frame(&doc(d).nodes[id]) {
		frame_came(d, {asked = script})
		return false
	} else if id != 0 && track_answered(d, id, "", false) {
		return false
	} else if id != 0 {
		if text, name, ok := script_unpack(d, id); ok {
			script_run(d, script, text, name)
			return true
		}
		event_send(d, id, "error", {})
	}
	frame_resume(d, script)
	return false
}

// The address of what `Hooks.fetch` asks for, whole, as `src` says it in the document that the element belongs to
script_address :: proc "contextless" (d: ^Dom, script: html.Ref, buffer: []u8) -> (whole: string, ok: bool) {
	id := html.find(doc(d), script)
	src := attr_of(d, id, "src") or_return
	return address_in(d, buffer, id, src)
}

// The parser is through. What has `defer` runs after this, and then `read_end` follows.
// https://html.spec.whatwg.org/multipage/parsing.html#the-end
read_over :: proc "contextless" (d: ^Dom) {
	frames_read(d, all = true) // also those in places that were free again
	d.is_loading, d.state, d.times[0] = false, .Interactive, now(d)
	players_find(d)
	tracks_read(d)
	jobs_run(d)
	event_send(d, html.ROOT, "readystatechange", {})
}

// All scripts that waited for that were run.
read_end :: proc "contextless" (d: ^Dom) {
	if d.state == .Loading {
		read_over(d)
	}
	event_send(d, html.ROOT, "DOMContentLoaded", {.Bubbles})
}

// And all else that the page needs is there, but for what is in its frames: the page has loaded once they have.
load_end :: proc "contextless" (d: ^Dom) {
	styles_tell(d)
	styles_flush(d) // it was shown by now, so what a listener of the event changes is a change
	d.load_due = true
	load_send(d)
}

// https://html.spec.whatwg.org/multipage/parsing.html#the-end, from where nothing delays the load event any more
@(private)
load_send :: proc "contextless" (d: ^Dom) {
	if !d.load_due || frames_loading(d) || players_loading(d) {
		return
	}
	d.load_due = false
	d.state, d.times[1] = .Complete, now(d)
	fonts_settle(d)
	event_send(d, html.ROOT, "readystatechange", {})
	event_send(d, 0, "load", {})
	if d.watchers != nil {
		as_native(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {
			page := navigation_entry(d) or_return
			return entry_tell(d, js.object_value(page))
		}, nil)
	}
	frames_settle(d)
}

// -- Document --

@(private)
Document_Get :: enum i32 {
	Element, Head, Body, Title, Url, Compat, Charset, Type, Ready, Script, Window, Referrer, Domain, Hidden, Visibility, Doctype, Active,
	Implementation, Null, Location, Scrolling,
}

@(private)
document_part :: proc "contextless" (d: ^Dom, root: Id, tag: html.Tag) -> Id {
	doc := doc(d)
	top := element_first(d, root)
	if tag == .Html || top == 0 {
		return top
	}
	for at := element_first(d, top); at != 0; at = element_beside(d, at) {
		if n := &doc.nodes[at]; n.space == .None && (n.tag == tag || tag == .Body && n.tag == .Frameset) {
			return at
		}
	}
	return 0
}

@(private)
title_find :: proc "contextless" (d: ^Dom, root: Id) -> Id {
	doc := doc(d)
	for at := html.following(doc, root, root); at != 0; at = html.following(doc, at, root) {
		spend(d, 1)
		if n := &doc.nodes[at]; n.kind == .Element && n.tag == .Title && n.space == .None {
			return at
		}
	}
	return 0
}

@(private)
this_document :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, id: Id, ok: bool) {
	d, id = this_node(vm, this) or_return
	return d, id, doc(d).nodes[id].kind == .Document || js.throw_type(vm, "Illegal invocation")
}

@(private)
document_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Document_Get(js.as_int(vm.callee.data[0]))
	d, id := this_document(vm, this) or_return
	doc := doc(d)
	is_main := id == html.ROOT
	switch what {
	case .Element: return wrap(d, document_part(d, id, .Html))
	case .Head:    return wrap(d, document_part(d, id, .Head))
	case .Body:    return wrap(d, document_part(d, id, .Body))
	case .Active:
		if at := page.focused(d.view); is_main && at != 0 && page.is_there(d.view, at) {
			return wrap(d, seen_from(d, at, id))
		}
		return wrap(d, document_part(d, id, .Body))
	case .Title:
		buffer: [1024]u8
		title := title_find(d, id)
		load_of(d, title) // for what it costs
		return text_value(vm, string(buffer[:html.text_collect(doc, title, buffer[:])]) if title != 0 else "")
	case .Url:     return text_value(vm, document_address(d, id))
	case .Scrolling: return wrap(d, (doc.body if doc.quirks else doc.html) if is_main else 0) // https://drafts.csswg.org/cssom-view/#dom-document-scrollingelement
	case .Compat:
		_, is_quirky := attr_of(d, id, "quirks")
		return text_value(vm, "BackCompat" if is_quirky || doc.quirks && is_main else "CSS1Compat")
	case .Charset: return text_value(vm, charset.names[document_encoding(d, id)])
	case .Type:
		type, has := attr_of(d, id, "type")
		return text_value(vm, type if has else "text/html")
	case .Ready:
		if f := frame_with(d, id); !is_main {
			state := f.state if f != nil else .Complete
			return text_value(vm, "loading" if state == .Loading else "interactive" if state == .Interactive else "complete")
		}
		return text_value(vm, "complete" if d.state == .Complete else "loading" if d.state == .Loading else "interactive")
	case .Script:
		at, has := node_in(d, d.script)
		return d.script if has && owner_of(d, at) == id else js.NULL, true
	case .Window, .Location:
		f := frame_with(d, id)
		if !is_main && f == nil {
			return js.NULL, true
		}
		return window_part(d, f.window if f != nil else nil, .Self if what == .Window else .Location)
	case .Referrer:
		referrer := ""
		if !is_main {
			referrer, _ = attr_of(d, id, "referrer")
		}
		return text_value(vm, referrer)
	case .Domain:
		return address_part(vm, d.address, 3)
	case .Hidden:     return js.bool_value(!is_main && frame_with(d, id) == nil), true
	case .Visibility: return text_value(vm, "visible" if is_main || frame_with(d, id) != nil else "hidden")
	case .Doctype:
		at := doc.nodes[id].first
		for at != 0 && doc.nodes[at].kind != .Doctype {
			spend(d, 1)
			at = doc.nodes[at].next
		}
		return wrap(d, at)
	case .Implementation:
		if is_main {
			return single(d, .Dom_Implementation, .Plain)
		}
		own, _ := js.as_host(this)
		h := kin_find(d, own, KIN_IMPLEMENTATION)
		if h == nil {
			h = record_new(d, .Dom_Implementation, .Plain, &RECORD_CLASS, this) or_return
			kin_note(d, own, KIN_IMPLEMENTATION, h)
		}
		return js.object_value(h), true
	case .Null: return js.NULL, true
	}
	return
}

@(private)
document_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Document_Get(js.as_int(vm.callee.data[0]))
	d, id := this_document(vm, this) or_return
	#partial switch what {
	case .Location: return location_go(vm, this, args)
	case .Title:
		s := arg_string(vm, args, 0) or_return
		title := title_find(d, id)
		if title == 0 {
			head := document_part(d, id, .Head)
			if head == 0 {
				return js.UNDEFINED, true
			}
			title = element_make(d, "title") or_return
			put_in(d, title, head, 0)
		}
		taken := 0
		text := text_take(d, s, &taken) or_return
		made := text_make(d, text) or_return if text != "" else 0
		return js.UNDEFINED, replace_all(d, title, made)
	case .Body:
		body, has := node_in(d, js.arg(args, 0))
		top := document_part(d, id, .Html)
		if tag := doc(d).nodes[body].tag; !has || tag != .Body && tag != .Frameset || top == 0 {
			return js.UNDEFINED, throw_dom(d, .Hierarchy_Request, "This cannot be the body")
		}
		if old := document_part(d, id, .Body); old == 0 {
			return js.UNDEFINED, insert(d, body, top, 0)
		} else if old != body {
			return js.UNDEFINED, replace(d, body, top, old)
		}
	}
	return js.UNDEFINED, true
}

@(private)
document_create_element :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, root := this_document(vm, this) or_return
	s := arg_string(vm, args, 0) or_return
	buffer: [256]u8
	type, is_xml := attr_of(d, root, "type")
	has_space := !is_xml || type == "application/xhtml+xml"
	name, fits := name_take(s, &buffer, !is_xml)
	if !fits || !is_element_name(name) {
		return js.UNDEFINED, throw_dom(d, .Invalid_Character, "Invalid element name")
	}
	if def := def_of(d, name) if has_space else 0; def != 0 {
		return custom_in(d, root, def)
	}
	if is_xml {
		return made_in(d, root, element_make_named(d, {name, name, html.SPACES[.None] if has_space else ""}) or_return)
	}
	return made_in(d, root, element_make(d, name) or_return)
}

@(private)
custom_in :: proc "contextless" (d: ^Dom, root: Id, def: int) -> (result: Value, ok: bool) {
	result = custom_make(d, def) or_return
	if id, has := node_in(d, result); has && doc(d).nodes[id].parent == 0 {
		owner_set(d, id, root)
	}
	return result, true
}

@(private)
document_create_element_ns :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, root := this_document(vm, this) or_return
	buffer: Key_Buffer
	name := name_extract(d, args, &buffer, false) or_return
	if def := def_of(d, name.local) if name.space == html.SPACES[.None] else 0; def != 0 {
		return custom_in(d, root, def)
	}
	return made_in(d, root, element_make_named(d, name) or_return)
}
@(private)
document_create_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, root := this_document(vm, this) or_return
	s := arg_string(vm, args, 0) or_return
	taken := 0
	return made_in(d, root, text_make(d, text_take(d, s, &taken) or_return) or_return)
}

// https://dom.spec.whatwg.org/#dom-document-createcdatasection
@(private)
document_create_cdata :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, root := this_document(vm, this) or_return
	s := arg_string(vm, args, 0) or_return
	if is_html_document(d, root) {
		return js.UNDEFINED, throw_dom(d, .Not_Supported, "HTML has no CDATA sections")
	}
	taken := 0
	text := text_take(d, s, &taken) or_return
	if has_text(text, "]]>") {
		return js.UNDEFINED, throw_dom(d, .Invalid_Character, "This would end the CDATA section")
	}
	id := text_make(d, text) or_return
	doc(d).nodes[id].marks += {.Cdata}
	return made_in(d, root, id)
}

@(private)
document_create_comment :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, root := this_document(vm, this) or_return
	s := arg_string(vm, args, 0) or_return
	taken := 0
	return made_in(d, root, text_make(d, text_take(d, s, &taken) or_return, .Comment) or_return)
}

@(private)
document_create_fragment :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, root := this_document(vm, this) or_return
	return made_in(d, root, fragment_make(d) or_return)
}

@(private)
document_create_attribute :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, root := this_document(vm, this) or_return
	buffer: [256]u8
	name, fits := arg_attr_name(d, args, 0, &buffer, is_html_document(d, root)) or_return
	if !fits || !is_attr_name(name) {
		return js.UNDEFINED, throw_dom(d, .Invalid_Character, "Invalid attribute name")
	}
	return attr_make(d, js.NULL, {name, name, ""}, this)
}

@(private)
document_create_attribute_ns :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, _ := this_document(vm, this) or_return
	buffer: Key_Buffer
	return attr_make(d, js.NULL, name_extract(d, args, &buffer, true) or_return, this)
}

@(private)
document_import :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, root := this_document(vm, this) or_return
	if h, is_attr := attr_in(args[0]); is_attr {
		return attr_clone(d, h, root)
	}
	id := arg_node(vm, args, 0) or_return
	if doc(d).nodes[id].kind == .Document {
		return js.UNDEFINED, throw_dom(d, .Not_Supported, "A document cannot be in another one")
	}
	if html.host_of(doc(d), id) != 0 {
		return js.UNDEFINED, throw_dom(d, .Not_Supported, "A shadow root cannot be copied")
	}
	made := clone_make(d, id, js.to_boolean(js.arg(args, 1))) or_return
	owner_set(d, made, root)
	customs_note(d, made, .Upgrade)
	return wrap(d, made)
}

@(private)
document_adopt :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, root := this_document(vm, this) or_return
	if h, is_attr := attr_in(args[0]); is_attr {
		attr_adopt(d, h, this)
		return args[0], true
	}
	id := arg_node(vm, args, 0) or_return
	if doc(d).nodes[id].kind == .Document {
		return js.UNDEFINED, throw_dom(d, .Not_Supported, "A document cannot be in another one")
	}
	if html.host_of(doc(d), id) != 0 {
		return js.UNDEFINED, throw_dom(d, .Hierarchy_Request, "A shadow root stays with its element")
	}
	take_out(d, id)
	from := owner_of(d, id)
	owner_set(d, id, root)
	if customs_roam(d) {
		customs_adopted(d, id, from, owner_of(d, id))
	}
	return args[0], true
}

@(private)
always_true :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return js.TRUE, true
}

@(private)
nothing :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return js.UNDEFINED, true
}

/*
A document that is not shown, which has its nodes in the same tables as the page. No script runs in it.
https://dom.spec.whatwg.org/#dom-domimplementation-createhtmldocument
*/
@(private)
document_make :: proc "contextless" (d: ^Dom) -> (root, top: Id, v: Value, ok: bool) {
	root, v = document_empty(d) or_return
	top = element_make(d, "html") or_return
	html.link(doc(d), top, root, 0)
	return root, top, v, true
}

// `new Document()`
@(private)
document_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto_for_new(vm) or_return
	root, v := document_empty(of(vm)) or_return
	return v, document_note(of(vm), root, "type", "application/xml")
}

@(private)
document_empty :: proc "contextless" (d: ^Dom) -> (root: Id, v: Value, ok: bool) {
	return document_of(d, fragment_make(d) or_return)
}

// The document with what a whole page says. No script in it runs.
@(private)
document_read :: proc "contextless" (d: ^Dom, text: ^js.String, quirks: ^bool, shadows := false) -> (root: Id, v: Value, ok: bool) {
	return document_of(d, markup_read(d, 0, text, shadows, quirks) or_return)
}

// `is_xml` makes it an XMLDocument, which only few of the documents with XML are.
@(private)
document_of :: proc "contextless" (d: ^Dom, fragment: Id, is_xml := false) -> (root: Id, v: Value, ok: bool) {
	doc(d).nodes[fragment].kind = .Document
	d.has_documents = true
	if is_xml {
		own := Held{fragment, d.held}
		d.held = &own
		defer d.held = own.before
		document_note(d, fragment, "xml", "") or_return
	}
	v = wrap(d, fragment) or_return // from here on it is kept
	return fragment, v, true
}

// `createDocument(namespace, name, doctype)`
@(private)
implementation_create_document :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d := of(vm)
	root, v := document_of(d, fragment_make(d) or_return, is_xml = true) or_return
	space := args[0]
	type := "application/xml"
	if !js.is_nullish(space) { // https://dom.spec.whatwg.org/#dom-domimplementation-createdocument, step 7
		s := js.to_string(vm, space) or_return
		space = js.string_value(s)
		short: [64]u8
		switch js.string_text(s, short[:]) {
		case html.SPACES[.None]: type = "application/xhtml+xml"
		case html.SPACES[.Svg]:  type = "image/svg+xml"
		}
	}
	name := js.to_string(vm, args[1] if args[1] != js.NULL else vm.names[.Empty]) or_return
	doctype := Id(0)
	if kind := js.arg(args, 2); !js.is_nullish(kind) {
		doctype = arg_node(vm, args, 2) or_return
		if doc(d).nodes[doctype].kind != .Doctype {
			return js.UNDEFINED, js.throw_type(vm, "Argument 3 is not a DocumentType")
		}
	}
	document_note(d, root, "type", type) or_return
	top := Id(0)
	if name.length > 0 {
		made := document_create_element_ns(vm, v, {space, js.string_value(name)}) or_return
		top, _ = node_in(d, made)
	}
	if doctype != 0 {
		take_out(d, doctype)
		html.link(doc(d), doctype, root, 0)
	}
	if top != 0 {
		html.link(doc(d), top, root, 0)
	}
	return v, true
}

// https://dom.spec.whatwg.org/#dom-domimplementation-createdocumenttype
@(private)
implementation_create_doctype :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 3) or_return
	d := of(vm)
	strings: [3]^js.String
	for &s, i in strings {
		s = arg_string(vm, args, i) or_return
	}
	taken := 0
	texts: [3]string
	for &text, i in texts {
		text = text_take(d, strings[i], &taken) or_return
	}
	for c in transmute([]u8)texts[0] { // https://dom.spec.whatwg.org/#valid-doctype-name
		if html.is_space(c) || c == 0 || c == '>' {
			return js.UNDEFINED, throw_dom(d, .Invalid_Character, "Invalid document type name")
		}
	}
	root := html.ROOT // or the document whose `implementation` this is
	if h, is_plain := host_in(this, .Plain); is_plain && (^js.Array)(h.user_data).count > 0 {
		if id, has := node_in(d, slot(h, 0)^); has {
			root = id
		}
	}
	return made_in(d, root, pair_make(d, .Doctype, texts[0], texts[1], texts[2], taken) or_return)
}

// https://dom.spec.whatwg.org/#dom-document-createprocessinginstruction
@(private)
document_create_instruction :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, root := this_document(vm, this) or_return
	first := arg_string(vm, args, 0) or_return
	second := arg_string(vm, args, 1) or_return
	taken := 0
	target := text_take(d, first, &taken) or_return
	data := text_take(d, second, &taken) or_return
	if !html.is_xml_name(target) || has_text(data, "?>") {
		return js.UNDEFINED, throw_dom(d, .Invalid_Character, "Invalid processing instruction")
	}
	return made_in(d, root, pair_make(d, .Instruction, data, target, "", taken) or_return)
}

@(private)
has_text :: proc "contextless" (text, part: string) -> bool {
	for i in 0 ..= len(text) - len(part) {
		if text[i:][:len(part)] == part {
			return true
		}
	}
	return false
}

@(private)
implementation_create :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	title := js.arg(args, 0)
	s: ^js.String
	if title != js.UNDEFINED {
		s = js.to_string(vm, title) or_return
	}
	root, top, v := document_make(d) or_return
	html.link(doc(d), pair_make(d, .Doctype, "html", "", "") or_return, root, top)
	head := element_make(d, "head") or_return
	html.link(doc(d), head, top, 0)
	if s != nil {
		made := element_make(d, "title") or_return
		html.link(doc(d), made, head, 0)
		taken := 0
		text := text_make(d, text_take(d, s, &taken) or_return) or_return
		html.link(doc(d), text, made, 0)
	}
	html.link(doc(d), element_make(d, "body") or_return, top, 0)
	return v, true
}

// `new DOMParser()`
@(private)
parser_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := proto_for_new(vm) or_return
	h := record_on(of(vm), proto, .Plain, &RECORD_CLASS) or_return
	return js.object_value(h), true
}

// https://html.spec.whatwg.org/multipage/dynamic-markup-insertion.html#dom-domparser-parsefromstring
@(private)
parser_parse :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d := of(vm)
	s := arg_string(vm, args, 0) or_return
	type := arg_string(vm, args, 1) or_return
	buffer: [256]u8
	name, _ := name_take(type, &buffer, false)
	root: Id
	switch name {
	case "text/html":
		quirks: bool
		root, result = document_read(d, s, &quirks) or_return
		if quirks {
			document_note(d, root, "quirks", "") or_return
		}
	case "text/xml", "application/xml", "application/xhtml+xml", "image/svg+xml":
		root, result = document_of(d, markup_read(d, 0, s, is_xml = true) or_return) or_return
		document_note(d, root, "type", name) or_return
	case: return js.UNDEFINED, js.throw_type(vm, "Argument 2 is not a type that can be read")
	}
	return result, document_note(d, root, "url", d.address)
}

// -- TreeWalker -- https://dom.spec.whatwg.org/#interface-treewalker

@(private)
Step :: enum i32 {
	Parent,
	First,
	Last,
	Before,
	Next,
	Back, // previousNode
	On, // nextNode
}

@(private)
walker_wants :: proc "contextless" (vm: ^VM, args: []Value) -> (show, filter: Value, ok: bool) {
	need(vm, args, 1) or_return
	arg_node(vm, args, 0) or_return
	show = js.int_value(-1)
	if js.arg(args, 1) != js.UNDEFINED {
		show = js.int_value(js.to_int32(vm, args[1]) or_return)
	}
	filter = js.arg(args, 2)
	if js.is_nullish(filter) {
		filter = js.NULL
	} else if !js.is_object(filter) {
		return show, filter, js.throw_type(vm, "Argument 3 is not a function or an object")
	}
	return show, filter, true
}

@(private)
document_create_walker :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_document(vm, this) or_return
	show, filter := walker_wants(vm, args) or_return
	h := record_new(d, .Tree_Walker, .Walker, &RECORD_CLASS, args[0], show, filter, args[0], js.FALSE) or_return
	return js.object_value(h), true
}

@(private)
walker_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := js.as_int(vm.callee.data[0])
	_, h := this_record(vm, this, .Walker) or_return
	if what == 1 {
		return js.number_value(f64(u32(js.as_int(slot(h, 1)^)))), true
	}
	return slot(h, int(what))^, true
}

@(private)
walker_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Walker) or_return
	arg_node(vm, args, 0) or_return
	slot(h, 3)^ = args[0]
	return js.UNDEFINED, true
}

/*
Whether the script wants a node: 1 yes, 2 not with what is in it, 3 not. The filter can change the tree, so afterwards the
node is where it is by then, but it is still there, as its wrapper is.
https://dom.spec.whatwg.org/#concept-node-filter
*/
@(private)
walker_ask :: proc "contextless" (d: ^Dom, h: ^js.Host, held: ^js.Array, id: Id) -> (answer: i32, ok: bool) {
	vm := &d.vm
	if slot(h, 4)^ == js.TRUE {
		return 3, throw_dom(d, .Invalid_State, "The filter uses its own walker")
	}
	js.burn(vm, 1) or_return
	show := u32(js.as_int(slot(h, 1)^))
	if show >> u32(node_type(&doc(d).nodes[id]) - 1) & 1 == 0 {
		return 3, true
	}
	filter := slot(h, 2)^
	if filter == js.NULL {
		return 1, true
	}
	temps := vm.temps_count
	defer vm.temps_count = temps
	v := wrap(d, id) or_return
	held.items[0] = v // for `walker_go`, which goes on from here
	slot(h, 4)^ = js.TRUE
	defer slot(h, 4)^ = js.FALSE
	f, this := filter, js.UNDEFINED
	if !js.is_callable(f) {
		f, this = option_get(vm, filter, "acceptNode") or_return, filter
	}
	result := js.call(vm, f, this, v) or_return
	answer = js.to_int32(vm, result) or_return
	return answer, true
}

@(private)
walker_go :: proc "contextless" (vm: ^VM, this: Value, how: Step) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Walker) or_return
	root, _ := node_in(d, slot(h, 0)^)
	at, _ := node_in(d, slot(h, 3)^)
	// Whatever is held here over `walker_ask` has a wrapper, which `held` keeps.
	held := js.array_of(vm, js.NULL)
	(held != nil) or_return
	take :: proc "contextless" (d: ^Dom, h: ^js.Host, id: Id) -> (v: Value, ok: bool) {
		v = wrap(d, id) or_return
		slot(h, 3)^ = v
		return v, true
	}
	ask :: walker_ask
	doc := doc(d)
	switch how {
	case .Parent:
		for at != 0 && at != root {
			at = doc.nodes[at].parent
			if at == 0 {
				break
			}
			if (ask(d, h, held, at) or_return) == 1 {
				return take(d, h, at)
			}
		}
	case .First, .Last:
		back := how == .Last
		top := at
		at = doc.nodes[at].last if back else doc.nodes[at].first
		for at != 0 {
			answer := ask(d, h, held, at) or_return
			if answer == 1 {
				return take(d, h, at)
			}
			if inner := doc.nodes[at].last if back else doc.nodes[at].first; answer == 3 && inner != 0 {
				at = inner
				continue
			}
			for at != 0 {
				if beside := doc.nodes[at].before if back else doc.nodes[at].next; beside != 0 {
					at = beside
					break
				}
				at = doc.nodes[at].parent
				if at == 0 || at == root || at == top {
					return js.NULL, true
				}
			}
		}
	case .Before, .Next:
		back := how == .Before
		if at == root {
			return js.NULL, true
		}
		for {
			beside := doc.nodes[at].before if back else doc.nodes[at].next
			for beside != 0 {
				at = beside
				answer := ask(d, h, held, at) or_return
				if answer == 1 {
					return take(d, h, at)
				}
				beside = doc.nodes[at].last if back else doc.nodes[at].first
				if answer == 2 || beside == 0 {
					beside = doc.nodes[at].before if back else doc.nodes[at].next
				}
			}
			at = doc.nodes[at].parent
			if at == 0 || at == root || (ask(d, h, held, at) or_return) == 1 {
				return js.NULL, true
			}
		}
	case .Back:
		for at != 0 && at != root {
			beside := doc.nodes[at].before
			for beside != 0 {
				at = beside
				answer := ask(d, h, held, at) or_return
				for answer != 2 && doc.nodes[at].last != 0 {
					at = doc.nodes[at].last
					answer = ask(d, h, held, at) or_return
				}
				if answer == 1 {
					return take(d, h, at)
				}
				beside = doc.nodes[at].before
			}
			if at == root || doc.nodes[at].parent == 0 {
				return js.NULL, true
			}
			at = doc.nodes[at].parent
			if (ask(d, h, held, at) or_return) == 1 {
				return take(d, h, at)
			}
		}
	case .On:
		answer := i32(1)
		for {
			for answer != 2 && doc.nodes[at].first != 0 {
				at = doc.nodes[at].first
				answer = ask(d, h, held, at) or_return
				if answer == 1 {
					return take(d, h, at)
				}
			}
			next := Id(0)
			for up := at; up != 0 && up != root; up = doc.nodes[up].parent {
				if next = doc.nodes[up].next; next != 0 {
					break
				}
			}
			if next == 0 {
				return js.NULL, true
			}
			at = next
			answer = ask(d, h, held, at) or_return
			if answer == 1 {
				return take(d, h, at)
			}
		}
	}
	return js.NULL, true
}

@(private)
walker_parent :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return walker_go(vm, this, .Parent)}
@(private)
walker_first :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return walker_go(vm, this, .First)}
@(private)
walker_last :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return walker_go(vm, this, .Last)}
@(private)
walker_before :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return walker_go(vm, this, .Before)}
@(private)
walker_next :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return walker_go(vm, this, .Next)}
@(private)
walker_back :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return walker_go(vm, this, .Back)}
@(private)
walker_on :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return walker_go(vm, this, .On)}
