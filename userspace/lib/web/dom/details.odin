package dom

import "lib:web/html"
import "lib:web/js"

/*
<details>: `toggle` once one was opened or closed, and those with the same name in one tree, of which at most one is open.
https://html.spec.whatwg.org/multipage/interactive-elements.html#the-details-element
(Limit: one that is copied while it is open does not say so.)
*/

@(private = "file")
is_details :: proc "contextless" (n: ^html.Node) -> bool {
	return n.kind == .Element && n.tag == .Details && n.space == .None
}

// The <details> that this <summary> opens, or 0. https://html.spec.whatwg.org/multipage/interactive-elements.html#summary-for-its-parent-details
@(private)
details_of :: proc "contextless" (d: ^Dom, summary: Id) -> Id {
	doc := doc(d)
	up := doc.nodes[summary].parent
	if up == 0 || !is_details(&doc.nodes[up]) {
		return 0
	}
	for at := element_first(d, up); at != 0; at = element_beside(d, at) {
		if n := &doc.nodes[at]; n.tag == .Summary && n.space == .None {
			return up if at == summary else 0
		}
	}
	return 0
}

@(private)
details_turn :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	if has_attr(d, id, "open") {
		return attr_drop(d, id, "open")
	}
	return attr_put(d, id, "open", "")
}

// The user has clicked its <summary>.
details_send :: proc "contextless" (d: ^Dom, id: Id) {
	if d.ended != .None {
		return
	}
	id := id
	as_native(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {return details_turn(d, (^Id)(data)^)}, &id)
	jobs_run(d)
}

// Another one of its group that is open, or 0. With `ahead` only those in front of it count.
@(private = "file")
rival :: proc "contextless" (d: ^Dom, id: Id, ahead := false) -> Id {
	name, _ := attr_of(d, id, "name")
	if name == "" {
		return 0
	}
	doc := doc(d)
	top := top_of(d, id)
	for at := top; at != 0; at = html.following(doc, at, top) {
		spend(d, 1)
		if at == id {
			if ahead {
				return 0
			}
			continue
		}
		if is_details(&doc.nodes[at]) && has_attr(d, at, "open") {
			if other, _ := attr_of(d, at, "name"); other == name {
				return at
			}
		}
	}
	return 0
}

// False if there is no room for that. No node is freed in this.
@(private = "file")
shut :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	before, has := attr_of(d, id, "open")
	if !has || !html.attr_remove(doc(d), id, "open") {
		return false
	}
	attr_left(d, id, "open", before)
	attr_told(d, id, "open", before)
	return true
}

// Its attribute `open` or `name` has changed.
@(private)
details_note :: proc "contextless" (d: ^Dom, id: Id, name: string, had: bool) {
	was := d.is_changing
	d.is_changing = true
	defer d.is_changing = was
	if name == "name" {
		d.has_groups = true
		if has_attr(d, id, "open") && rival(d, id) != 0 {
			shut(d, id)
		}
		return
	}
	has := has_attr(d, id, "open")
	if had == has {
		return
	}
	toggle_later(d, id, details_toggled, .Details, had, has)
	for has {
		other := rival(d, id)
		if other == 0 || !shut(d, other) {
			break
		}
	}
}

// All in `top` is in another tree now, and one of a group there may be open already.
@(private)
details_placed :: proc "contextless" (d: ^Dom, top: Id) {
	was := d.is_changing
	d.is_changing = true
	defer d.is_changing = was
	for at := top; at != 0; at = html.following(doc(d), at, top) {
		spend(d, 1)
		if is_details(&doc(d).nodes[at]) && has_attr(d, at, "open") && rival(d, at) != 0 {
			shut(d, at)
		}
	}
}

// The parser has made this node. Of a group it leaves the first one open.
@(private)
details_came :: proc "contextless" (d: ^Dom, id: Id) {
	if !is_details(&doc(d).nodes[id]) {
		return
	}
	was := d.is_changing
	d.is_changing = true
	defer d.is_changing = was
	d.has_groups |= has_attr(d, id, "name")
	if has_attr(d, id, "open") {
		toggle_later(d, id, details_toggled, .Details, false, true)
		if rival(d, id, ahead = true) != 0 {
			shut(d, id)
		}
	}
}

@(private = "file")
details_toggled :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return toggle_told(vm, args)
}

// An event about something that opens or closes. https://html.spec.whatwg.org/multipage/interaction.html#toggleevent
@(private)
toggle_make :: proc "contextless" (d: ^Dom, type: Value, was_open, is_open: bool, source: Value, flags: Event_Flags) -> (e: ^js.Host, ok: bool) {
	e = event_make(d, .Toggle_Event, type, flags + {.Ready, .Trusted}) or_return
	js.keep(&d.vm, js.object_value(e))
	field_put(e, .Toggle_Event, "oldState", text_value(&d.vm, "open" if was_open else "closed") or_return)
	field_put(e, .Toggle_Event, "newState", text_value(&d.vm, "open" if is_open else "closed") or_return)
	field_put(e, .Toggle_Event, "source", source)
	return e, true
}

// What `toggle_later` has put off
@(private)
toggle_told :: proc "contextless" (vm: ^VM, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	target, _ := js.as_host(args[0])
	type := js.keep(vm, text_value(vm, "toggle") or_return)
	e := toggle_make(d, type, args[1] == js.TRUE, args[2] == js.TRUE, args[3], {}) or_return
	_ = dispatch(d, target, e) or_return
	return js.UNDEFINED, true
}

// Sends `toggle` when the script is over. If one is on its way it goes, and the new one says how it was before that.
// https://html.spec.whatwg.org/multipage/interactive-elements.html#queue-a-details-toggle-event-task
@(private)
toggle_later :: proc "contextless" (d: ^Dom, id: Id, tell: js.Native_Proc, topic: Topic, was_open, is_open: bool, source := js.NULL) -> bool {
	was := js.bool_value(was_open)
	if t, _ := later_find(d, id, topic); t != nil {
		was = (^js.Array)(js.as_object(t.args)).items[1]
	}
	mark := d.vm.temps_count
	defer d.vm.temps_count = mark
	return later_once(d, id, tell, was, js.bool_value(is_open), source, topic = topic)
}
