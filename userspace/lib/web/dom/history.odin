package dom

import "lib:net/url"
import "lib:web/html"
import "lib:web/js"

// Where a page has been without being read again. https://html.spec.whatwg.org/multipage/nav-history-apis.html#the-history-interface

STATES_MOST :: 24 // our choice: places that have one. The oldest one makes room

@(private)
State :: struct {
	place:    u32,
	is_there: bool,
	value:    Value,
}

@(private)
state_at :: proc "contextless" (d: ^Dom) -> Value {
	for s in d.states {
		if s.is_there && s.place == d.place {
			return s.value
		}
	}
	return js.NULL
}

@(private)
history_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := js.as_int(vm.callee.data[0])
	d, _ := this_record(vm, this, .History) or_return
	switch what {
	case 0: return js.int_value(i32(d.hooks.places(d.hooks.user_ptr)) if d.hooks.places != nil else 1), true
	case 1: return state_at(d), true
	}
	return text_value(vm, "manual" if d.scroll_is_mine else "auto")
}

@(private)
history_set_scroll :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_record(vm, this, .History) or_return
	s := arg_string(vm, args, 0) or_return
	taken := 0
	switch text_take(d, s, &taken) or_return {
	case "auto":   d.scroll_is_mine = false
	case "manual": d.scroll_is_mine = true
	}
	return js.UNDEFINED, true
}

@(private)
history_go :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	by := js.to_int32(vm, args[0]) or_return if len(args) > 0 else 0
	return history_walk(vm, this, by)
}

@(private)
history_back :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return history_walk(vm, this, -1)
}

@(private)
history_forward :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return history_walk(vm, this, 1)
}

@(private)
history_walk :: proc "contextless" (vm: ^VM, this: Value, by: i32) -> (result: Value, ok: bool) {
	d, _ := this_record(vm, this, .History) or_return
	if d.hooks.walk != nil {
		d.hooks.walk(d.hooks.user_ptr, int(by))
	}
	return js.UNDEFINED, true
}

@(private)
history_push :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return history_state(vm, this, args, true)
}

@(private)
history_replace :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return history_state(vm, this, args, false)
}

// https://html.spec.whatwg.org/multipage/nav-history-apis.html#shared-history-push/replace-state-steps
@(private)
history_state :: proc "contextless" (vm: ^VM, this: Value, args: []Value, push: bool) -> (result: Value, ok: bool) {
	d, _ := this_record(vm, this, .History) or_return
	need(vm, args, 2) or_return
	value := js.clone(vm, args[0]) or_return
	buffer: [url.BYTES_MOST]u8
	whole := string(buffer[:copy(buffer[:], d.address)])
	if !js.is_nullish(js.arg(args, 2)) {
		s := arg_string(vm, args, 2) or_return
		taken := 0
		text := text_take(d, s, &taken) or_return
		fine: bool
		whole, fine = address_in(d, buffer[:], html.ROOT, text)
		// Only what the same server could have sent: the bar shows it.
		if a, b := url.split(whole), url.split(d.address); !fine || a.scheme != b.scheme || a.authority != b.authority || !a.has_authority {
			return js.UNDEFINED, throw_dom(d, .Security, "A page cannot give itself an address of another site")
		}
	}
	if d.hooks.move == nil {
		return js.UNDEFINED, throw_dom(d, .Security, "This page has no history")
	}
	d.place = d.hooks.move(d.hooks.user_ptr, whole, push)
	for &s in d.states {
		if s.is_there && s.place == d.place {
			s.value = value
			return js.UNDEFINED, true
		}
	}
	d.states[d.state_next] = {place = d.place, is_there = true, value = value}
	d.state_next = (d.state_next + 1) % STATES_MOST
	return js.UNDEFINED, true
}

/*
The page is at another place now, by the user, a link or `Hooks.walk`, and stays the same one. `Dom.address` is where it is
now, and `from` where it was. https://html.spec.whatwg.org/multipage/browsing-the-web.html#updating-the-document
*/
moved :: proc "contextless" (d: ^Dom, from: string, place: u32) {
	pop :: proc "contextless" (d: ^Dom, e: ^js.Host, data: rawptr) -> bool {
		field_put(e, .Pop_Event, "state", state_at(d))
		return true
	}
	turn :: proc "contextless" (d: ^Dom, e: ^js.Host, data: rawptr) -> bool {
		old := text_value(&d.vm, (^string)(data)^) or_return
		field_put(e, .Hash_Event, "oldURL", old)
		new := text_value(&d.vm, d.address) or_return
		field_put(e, .Hash_Event, "newURL", new)
		return true
	}
	d.place = place
	from := from
	a, b := url.split(from), url.split(d.address)
	turns := a.path == b.path && a.query == b.query && a.fragment != b.fragment
	sent(d, {which = .Pop_Event, type = "popstate", fill = pop})
	if turns {
		sent(d, {which = .Hash_Event, type = "hashchange", fill = turn, data = rawptr(&from)})
	}
}
