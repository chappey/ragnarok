package dom

import "base:intrinsics"
import "lib:web/html"
import "lib:web/js"
import "lib:web/page"

/*
Popovers, and the buttons that show and hide them or send a command. https://html.spec.whatwg.org/multipage/popover.html

`Dom.popovers` has those that are shown, of all documents, in the order in which they came. The page gets the same list as its top
layer. Each event can run a script that shows, hides or takes out any of them, so nothing here keeps a place in the list over one.
(Limits: no interest in hints, no ::backdrop, and `command` knows nothing about a <dialog>.)
*/

@(private)
POPOVERS_MOST :: page.TOPS_MOST

@(private)
Popover_Kind :: enum u8 {
	None,
	Auto, // others go when it comes
	Hint, // only other hints do
	Manual,
}

@(private)
Popover :: struct {
	node:   html.Ref,
	before: html.Ref, // what had the keyboard before it came, if that gets it back
	owner:  Id, // its document
	mode:   Popover_Kind, // as what it was shown, which its attribute need not say
	hides:  bool, // it is about to go
	holds_hints: bool, // the hints that are shown belong to it, and go with it
	retyped: bool, // its attribute says something else now
}

// https://html.spec.whatwg.org/multipage/popover.html#attr-popover
@(private)
popover_kind_of :: proc "contextless" (value: string, has: bool) -> Popover_Kind {
	switch {
	case !has: return .None
	case value == "", html.same(value, "auto"): return .Auto
	case html.same(value, "hint"): return .Hint
	}
	return .Manual
}

@(private)
popover_kind :: proc "contextless" (d: ^Dom, id: Id) -> Popover_Kind {
	if n := &doc(d).nodes[id]; n.kind != .Element || n.space != .None {
		return .None
	}
	return popover_kind_of(attr_of(d, id, "popover"))
}

// Its place in the list, or -1 if it is not shown
@(private = "file")
popover_at :: proc "contextless" (d: ^Dom, id: Id) -> int {
	if d.popover_count > 0 {
		ref := html.ref_of(doc(d), id)
		for &p, i in d.popovers[:d.popover_count] {
			if p.node == ref {
				return i
			}
		}
	}
	return -1
}

@(private = "file")
tops_give :: proc "contextless" (d: ^Dom, id: Id) {
	if d.view == nil {
		return
	}
	for &p, i in d.popovers[:d.popover_count] {
		d.view.tops[i] = p.node
	}
	d.view.top_count = d.popover_count
	page.top_changed(d.view, id)
}

// Whether one can be shown, or hidden if it is `shown`. With an `owner` it still has to be in that document. `throws` tells the
// script why not. https://html.spec.whatwg.org/multipage/popover.html#check-popover-validity
@(private = "file")
popover_fits :: proc "contextless" (d: ^Dom, id: Id, shown, throws: bool, owner := Id(0)) -> (fits, ok: bool) {
	is_shown := popover_at(d, id) >= 0
	if !is_shown && popover_kind(d, id) == .None {
		return false, !throws || throw_dom(d, .Not_Supported, "The element has no attribute `popover`")
	}
	if is_shown != shown {
		return false, true
	}
	now := owner_of(d, id)
	if !shown && (!is_connected(d, id) || now != html.ROOT && frame_with(d, now) == nil) {
		return false, !throws || throw_dom(d, .Invalid_State, "The element is in no page that is shown")
	}
	if owner != 0 && now != owner {
		return false, !throws || throw_dom(d, .Invalid_State, "The element went to another document")
	}
	return true, true
}

// Whether a node is in another one as they are shown, or is that one
@(private = "file")
is_in_flat :: proc "contextless" (d: ^Dom, id, top: Id) -> bool {
	for at := id; at != 0; at = html.flat_parent(doc(d), at) {
		spend(d, 1)
		if at == top {
			return true
		}
	}
	return false
}

// The last one that this one, or what shows it, is in, or an empty one: hints count as later than all others.
// https://html.spec.whatwg.org/multipage/popover.html#topmost-popover-ancestor
@(private = "file")
popover_around :: proc "contextless" (d: ^Dom, id, source, owner: Id) -> (around: Popover) {
	for mode in ([2]Popover_Kind{.Auto, .Hint}) {
		for p in d.popovers[:d.popover_count] {
			top := html.find(doc(d), p.node)
			if p.mode == mode && p.owner == owner && top != 0 && (is_in_flat(d, id, top) || source != 0 && is_in_flat(d, source, top)) {
				around = p
			}
		}
	}
	return
}

// The last one that is no manual one, or 0. https://html.spec.whatwg.org/multipage/popover.html#topmost-auto-popover
@(private = "file")
popover_last :: proc "contextless" (d: ^Dom, owner: Id) -> (id: Id) {
	for mode in ([2]Popover_Kind{.Auto, .Hint}) {
		for p in d.popovers[:d.popover_count] {
			if p.mode == mode && p.owner == owner {
				id = html.find(doc(d), p.node)
			}
		}
	}
	return
}

// Tells it that it is about to be shown or hidden. The first can be canceled. `source` is as it may see that.
@(private = "file")
popover_tell :: proc "contextless" (d: ^Dom, id: Id, source: Value, opens: bool) -> (is_fine, ok: bool) {
	type := text_value(&d.vm, "beforetoggle") or_return
	js.keep(&d.vm, type)
	e := toggle_make(d, type, !opens, opens, source, {.Cancelable} if opens else {}) or_return
	target, _ := js.as_host(wrap(d, id) or_return)
	return dispatch(d, target, e)
}

@(private = "file")
popover_toggled :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return toggle_told(vm, args)
}

// What a popover may know of the element that shows or hides it
@(private = "file")
source_seen :: proc "contextless" (d: ^Dom, id, source: Id) -> (v: Value, ok: bool) {
	if source == 0 {
		return js.NULL, true
	}
	from := js.keep(&d.vm, wrap(d, source) or_return)
	v = retarget(d, from, wrap(d, id) or_return) or_return
	return js.keep(&d.vm, v), true
}

// https://html.spec.whatwg.org/multipage/popover.html#show-popover
@(private)
popover_show :: proc "contextless" (d: ^Dom, id, source: Id, throws: bool) -> bool {
	vm := &d.vm
	mark := vm.temps_count
	defer vm.temps_count = mark
	js.keep(vm, wrap(d, id) or_return) // so it stays where it is, as does `source`
	seen := source_seen(d, id, source) or_return
	if d.popover_shows || d.popover_hides > 0 {
		return !throws || throw_dom(d, .Invalid_State, "Another popover is being shown or hidden")
	}
	if fits := popover_fits(d, id, false, throws) or_return; !fits {
		return true
	}
	owner := owner_of(d, id)
	d.popover_shows = true
	defer d.popover_shows = false
	if is_fine := popover_tell(d, id, seen, true) or_return; !is_fine {
		return true
	}
	if fits := popover_fits(d, id, false, throws, owner) or_return; !fits {
		return true
	}
	type := popover_kind(d, id)
	mode, gives_back := type, false
	around: Popover
	if type != .Manual {
		around = popover_around(d, id, source, owner)
		if around.mode == .Hint {
			mode = .Hint
		}
		popovers_hide(d, owner, around.node, .Hint, false, true) or_return
		if mode == .Auto {
			popovers_hide(d, owner, around.node, .Auto, false, true) or_return
		}
		if popover_kind(d, id) != type {
			return !throws || throw_dom(d, .Invalid_State, "The attribute `popover` was changed meanwhile")
		}
		if fits := popover_fits(d, id, false, throws, owner) or_return; !fits {
			return true
		}
		gives_back = popover_last(d, owner) == 0
	}
	if d.popover_count == POPOVERS_MOST {
		return !throws || js.throw_range(vm, "There are too many popovers")
	}
	if mode == .Hint && around.mode == .Auto {
		for &p in d.popovers[:d.popover_count] {
			p.holds_hints |= p.node == around.node
		}
	}
	d.popovers[d.popover_count] = {node = html.ref_of(doc(d), id), owner = owner, mode = mode}
	d.popover_count += 1
	tops_give(d, id)
	before := html.ref_of(doc(d), page.focused(d.view)) if page.focused(d.view) != 0 else {}
	popover_focus(d, id) or_return
	if at := popover_at(d, id); at >= 0 && gives_back && popover_kind(d, id) != .None {
		d.popovers[at].before = before
	}
	return toggle_later(d, id, popover_toggled, .Popover, false, true, seen)
}

// https://html.spec.whatwg.org/multipage/popover.html#popover-focusing-steps
@(private = "file")
popover_focus :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	for at := id; at != 0; at = html.flat_following(doc(d), at, id) {
		spend(d, 1)
		if doc(d).nodes[at].kind == .Element && has_attr(d, at, "autofocus") {
			if takes_focus(d, at) {
				return focus_move(d, at)
			}
			if at == id {
				break
			}
		}
	}
	return true
}

// Hides those of one kind in a document that came after `last`, or all if that is none of them, the last one first.
// https://html.spec.whatwg.org/multipage/popover.html#hide-popover-stack-until
@(private = "file")
popovers_hide :: proc "contextless" (d: ^Dom, owner: Id, last: html.Ref, mode: Popover_Kind, gives_back, tells: bool) -> bool {
	find :: proc "contextless" (d: ^Dom, owner: Id, mode: Popover_Kind, list: ^[POPOVERS_MOST]html.Ref) -> (count: int) {
		for p in d.popovers[:d.popover_count] {
			if p.owner == owner && p.mode == mode {
				list[count] = p.node
				count += 1
			}
		}
		return
	}
	list, late: [POPOVERS_MOST]html.Ref
	count, stays := find(d, owner, mode, &list), 0
	for one, i in list[:count] {
		if one == last {
			stays = i + 1
		}
	}
	for i := count - 1; i >= stays; i -= 1 {
		if id := html.find(doc(d), list[i]); id != 0 {
			popover_hide(d, id, gives_back, tells, false) or_return
		}
	}
	if !tells {
		return true
	}
	count = find(d, owner, mode, &late) // a script can have shown more of them, and they go without a word
	outer: for i := count - 1; i >= 0; i -= 1 {
		for one in list[:stays] {
			if one == late[i] {
				continue outer
			}
		}
		if id := html.find(doc(d), late[i]); id != 0 {
			popover_hide(d, id, gives_back, false, false) or_return
		}
	}
	return true
}

// Without `tells` and `gives_back` no script runs in this, and nothing is made.
// https://html.spec.whatwg.org/multipage/popover.html#hide-popover-algorithm
@(private)
popover_hide :: proc "contextless" (d: ^Dom, id: Id, gives_back, tells, throws: bool, source := Id(0)) -> bool {
	vm := &d.vm
	mark := vm.temps_count
	defer vm.temps_count = mark
	if fits := popover_fits(d, id, true, throws) or_return; !fits {
		return true
	}
	seen := js.NULL
	if tells || gives_back {
		js.keep(vm, wrap(d, id) or_return)
		seen = source_seen(d, id, source) or_return
	}
	p := d.popovers[popover_at(d, id)]
	d.popovers[popover_at(d, id)].hides = true
	d.popover_hides += 1
	defer {
		d.popover_hides -= 1
		if at := popover_at(d, id); at >= 0 && !p.hides {
			d.popovers[at].hides = false
		}
	}
	is_told := tells && !p.hides
	if p.mode != .Manual {
		if p.mode == .Hint {
			popovers_hide(d, p.owner, p.node, .Hint, gives_back, is_told) or_return
		}
		if at := popover_at(d, id); at >= 0 && d.popovers[at].holds_hints {
			popovers_hide(d, p.owner, {}, .Hint, gives_back, is_told) or_return
		}
		if p.mode == .Auto {
			popovers_hide(d, p.owner, p.node, .Auto, gives_back, is_told) or_return
		}
		if fits := popover_fits(d, id, true, throws, p.owner) or_return; !fits {
			return true
		}
	}
	if is_told {
		popover_tell(d, id, seen, false) or_return
		if fits := popover_fits(d, id, true, throws, p.owner) or_return; !fits {
			return true
		}
	}
	at := popover_at(d, id)
	before := d.popovers[at].before
	d.popover_count -= 1
	copy(d.popovers[at:d.popover_count], d.popovers[at + 1:])
	has_hints := false
	for one in d.popovers[:d.popover_count] {
		has_hints |= one.owner == p.owner && one.mode == .Hint
	}
	for &one in d.popovers[:d.popover_count] {
		one.holds_hints &&= has_hints || one.owner != p.owner
	}
	tops_give(d, id)
	if is_told {
		toggle_later(d, id, popover_toggled, .Popover, true, false, seen) or_return
	}
	if to := html.find(doc(d), before) if before != {} else 0; to != 0 && gives_back {
		if has := page.focused(d.view); has != 0 && html.is_within(doc(d), has, id) && takes_focus(d, to) {
			return focus_move(d, to)
		}
	}
	return true
}

// All in `top` is about to leave its tree. No script runs in this.
// https://html.spec.whatwg.org/multipage/infrastructure.html#html-element-removing-steps
@(private)
popovers_leave :: proc "contextless" (d: ^Dom, top: Id) {
	list: [POPOVERS_MOST]html.Ref
	count := d.popover_count
	spend(d, count)
	for p, i in d.popovers[:count] {
		list[i] = p.node
	}
	for one in list[:count] {
		if id := html.find(doc(d), one); id != 0 && html.is_within(doc(d), id, top) {
			popover_hide(d, id, false, false, false)
		}
	}
}

// Its attribute has changed. What follows can run scripts, so it has to wait for the end of the native.
// https://html.spec.whatwg.org/multipage/infrastructure.html#html-element-attribute-change-steps
@(private)
popover_note :: proc "contextless" (d: ^Dom, id: Id, before: string, had: bool) {
	if at := popover_at(d, id); at >= 0 && popover_kind_of(before, had) != popover_kind(d, id) {
		d.popovers[at].retyped = true
		d.popovers_due, d.vm.host_due = true, true
	}
}

@(private)
popovers_settle :: proc "contextless" (d: ^Dom) -> bool {
	for d.popovers_due {
		d.popovers_due = false
		for &p in d.popovers[:d.popover_count] {
			if p.retyped {
				p.retyped, d.popovers_due = false, true
				if id := html.find(doc(d), p.node); id != 0 {
					popover_hide(d, id, true, true, false) or_return
				}
				break
			}
		}
	}
	return true
}

// -- For scripts --

@(private = "file")
this_html :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, id: Id, ok: bool) {
	d, id = this_element(vm, this) or_return
	return d, id, doc(d).nodes[id].space == .None || js.throw_type(vm, "Illegal invocation")
}

// The member `source` of what a script gave, or 0
@(private = "file")
source_read :: proc "contextless" (d: ^Dom, options: Value) -> (id: Id, ok: bool) {
	if js.is_nullish(options) {
		return 0, true
	}
	if !js.is_object(options) {
		return 0, js.throw_type(&d.vm, "The options are not an object")
	}
	v := js.get(&d.vm, options, js.key_of(&d.vm, "source") or_return) or_return
	if v == js.UNDEFINED {
		return 0, true
	}
	js.keep(&d.vm, v)
	id, _ = node_in(d, v)
	if id == 0 || doc(d).nodes[id].kind != .Element || doc(d).nodes[id].space != .None {
		return 0, js.throw_type(&d.vm, "`source` is not an HTMLElement")
	}
	return id, true
}

@(private)
element_show_popover :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_html(vm, this) or_return
	source := source_read(d, js.arg(args, 0)) or_return
	return js.UNDEFINED, popover_show(d, id, source, true)
}

@(private)
element_hide_popover :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_html(vm, this) or_return
	return js.UNDEFINED, popover_hide(d, id, true, true, true)
}

// https://html.spec.whatwg.org/multipage/popover.html#dom-togglepopover
@(private)
element_toggle_popover :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_html(vm, this) or_return
	options := js.arg(args, 0)
	force, source := js.UNDEFINED, Id(0)
	if js.is_object(options) {
		force = js.get(vm, options, js.key_of(vm, "force") or_return) or_return
		source = source_read(d, options) or_return
	} else if !js.is_nullish(options) {
		force = options
	}
	can_show, can_hide := true, true
	if force != js.UNDEFINED {
		can_show = js.to_boolean(force)
		can_hide = !can_show
	}
	is_shown := popover_at(d, id) >= 0
	switch {
	case is_shown && can_hide: popover_hide(d, id, true, true, true) or_return
	case can_show:             popover_show(d, id, source, true) or_return
	case:                      popover_fits(d, id, is_shown, true) or_return
	}
	return js.bool_value(popover_at(d, id) >= 0), true
}

@(private)
element_get_popover :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_html(vm, this) or_return
	switch popover_kind(d, id) {
	case .None:   return js.NULL, true
	case .Auto:   return text_value(vm, "auto")
	case .Hint:   return text_value(vm, "hint")
	case .Manual: return text_value(vm, "manual")
	}
	return
}

@(private)
element_set_popover :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_html(vm, this) or_return
	v := js.arg(args, 0)
	return js.UNDEFINED, attr_drop(d, id, "popover") if js.is_nullish(v) else attr_from(d, id, "popover", v)
}

// -- Buttons --

// What a button is for, as a script or an attribute says
@(private)
Aim :: enum i32 {
	Popover,
	Command,
}

@(private = "file", rodata)
AIM_ATTRS := [Aim]string{.Popover = "popovertarget", .Command = "commandfor"}

@(private = "file")
aims_find :: proc "contextless" (d: ^Dom, id: Id) -> ^js.Array {
	h := d.wrappers[id]
	if h == nil || d.aimed == js.UNDEFINED {
		return nil
	}
	v := js.hidden_get(h, d.aimed)
	return (^js.Array)(js.as_object(v)) if js.is_object(v) else nil
}

// https://html.spec.whatwg.org/multipage/common-dom-interfaces.html#get-the-attr-associated-element
@(private = "file")
aim_of :: proc "contextless" (d: ^Dom, id: Id, which: Aim) -> Id {
	value, has := attr_of(d, id, AIM_ATTRS[which])
	if !has {
		return 0
	}
	if aims := aims_find(d, id); aims != nil && aims.items[which] != js.UNDEFINED {
		to, _ := node_in(d, aims.items[which])
		if to == 0 {
			return 0
		}
		root := top_of(d, to)
		for at := id; at != 0; { // it must not say what is in a shadow tree that it is not in itself
			top := top_of(d, at)
			if top == root {
				return to
			}
			at = html.host_of(doc(d), top)
		}
		return 0
	}
	spend(d, doc(d).node_count / 4)
	return html.named(doc(d), value, id)
}

// Its attribute was set, and says from now on what it is for.
@(private)
aim_note :: proc "contextless" (d: ^Dom, id: Id, name: string) {
	for attr, which in AIM_ATTRS {
		if aims := aims_find(d, id); aims != nil && attr == name {
			aims.items[which] = js.UNDEFINED
		}
	}
}

@(private)
aim_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	which := Aim(js.as_int(vm.callee.data[0]))
	d, id := this_html(vm, this) or_return
	return wrap(d, aim_of(d, id, which))
}

@(private)
aim_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	which := Aim(js.as_int(vm.callee.data[0]))
	d, id := this_html(vm, this) or_return
	v := js.arg(args, 0)
	if js.is_nullish(v) {
		return js.UNDEFINED, attr_drop(d, id, AIM_ATTRS[which])
	}
	if to, _ := node_in(d, v); to == 0 || doc(d).nodes[to].kind != .Element {
		return js.UNDEFINED, js.throw_type(vm, "This is not an Element")
	}
	attr_put(d, id, AIM_ATTRS[which], "") or_return
	aims := aims_find(d, id)
	if aims == nil {
		if d.aimed == js.UNDEFINED {
			d.aimed = js.hidden_name(vm) or_return
		}
		aims = js.array_of(vm, js.UNDEFINED, js.UNDEFINED)
		(aims != nil) or_return
		js.keep(vm, js.object_value(aims))
		h, _ := js.as_host(this)
		js.hidden_set(vm, h, d.aimed, js.object_value(aims)) or_return
	}
	aims.items[which] = v
	return js.UNDEFINED, true
}

@(private = "file")
Command :: enum u8 {
	None,
	Custom,
	Toggle_Popover,
	Show_Popover,
	Hide_Popover,
	Close,
	Request_Close,
	Show_Modal,
}

@(private = "file", rodata)
COMMANDS := [Command]string {
	.None = "", .Custom = "--", .Toggle_Popover = "toggle-popover", .Show_Popover = "show-popover", .Hide_Popover = "hide-popover",
	.Close = "close", .Request_Close = "request-close", .Show_Modal = "show-modal",
}

// `name` is as scripts see it. https://html.spec.whatwg.org/multipage/form-elements.html#attr-button-command
@(private = "file")
command_of :: proc "contextless" (d: ^Dom, id: Id) -> (command: Command, name: string) {
	value, _ := attr_of(d, id, "command")
	if len(value) >= 2 && value[:2] == "--" {
		return .Custom, value
	}
	for one, which in COMMANDS {
		if which > .Custom && html.same(value, one) {
			return which, one
		}
	}
	return .None, ""
}

@(private)
button_get_command :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_html(vm, this) or_return
	_, name := command_of(d, id)
	return text_value(vm, name)
}

@(private)
button_set_command :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_html(vm, this) or_return
	return js.UNDEFINED, attr_from(d, id, "command", js.arg(args, 0))
}

// https://html.spec.whatwg.org/multipage/form-elements.html#dom-button-type
@(private)
button_get_type :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_html(vm, this) or_return
	#partial switch html.control_of(doc(d), id) {
	case .Reset:  return text_value(vm, "reset")
	case .Button: return text_value(vm, "button")
	}
	return text_value(vm, "submit")
}

@(private)
button_set_type :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_html(vm, this) or_return
	return js.UNDEFINED, attr_from(d, id, "type", js.arg(args, 0))
}

// What a button does once its click is over, if it has no form to send or to reset. `from` was clicked, in it or in its label.
// https://html.spec.whatwg.org/multipage/form-elements.html#the-button-element:activation-behaviour
@(private)
button_act :: proc "contextless" (d: ^Dom, id, from: Id) -> bool {
	doc := doc(d)
	type, _ := attr_of(d, id, "type")
	is_button := doc.nodes[id].tag == .Button
	if html.is_disabled(doc, id) || is_button && !html.same(type, "button") && html.form_of(doc, id) != 0 {
		return true
	}
	if target := aim_of(d, id, .Command) if is_button else 0; target != 0 {
		return command_send(d, id, target)
	}
	to := popover_for(d, id)
	if to == 0 || to != id && from != 0 && html.is_within(doc, from, to) && html.is_within(doc, to, id) { // it is in the button itself
		return true
	}
	action, _ := attr_of(d, id, "popovertargetaction")
	is_shown := popover_at(d, to) >= 0
	if html.same(action, "show") && is_shown || html.same(action, "hide") && !is_shown {
		return true
	}
	js.keep(&d.vm, wrap(d, id) or_return)
	return popover_hide(d, to, true, true, false, id) if is_shown else popover_show(d, to, id, false)
}

// The popover that a button is for by its `popovertarget`, or 0. https://html.spec.whatwg.org/multipage/popover.html#popover-target-element
@(private = "file")
popover_for :: proc "contextless" (d: ^Dom, id: Id) -> Id {
	kind := html.control_of(doc(d), id)
	#partial switch kind {
	case .Submit, .Image, .Reset, .Button:
	case: return 0
	}
	if !has_attr(d, id, "popovertarget") || html.is_disabled(doc(d), id) {
		return 0
	}
	if (kind == .Submit || kind == .Image) && html.form_of(doc(d), id) != 0 {
		return 0
	}
	to := aim_of(d, id, .Popover)
	return to if to != 0 && popover_kind(d, to) != .None else 0
}

@(private = "file")
command_send :: proc "contextless" (d: ^Dom, id, target: Id) -> bool {
	vm := &d.vm
	command, name := command_of(d, id)
	if command == .None || command > .Hide_Popover || command != .Custom && doc(d).nodes[target].space != .None {
		return true
	}
	js.keep(vm, wrap(d, id) or_return)
	to := js.keep(vm, wrap(d, target) or_return)
	said := js.keep(vm, text_value(vm, name) or_return)
	type := js.keep(vm, text_value(vm, "command") or_return)
	e := event_make(d, .Command_Event, type, {.Ready, .Trusted, .Cancelable, .Composed}) or_return
	js.keep(vm, js.object_value(e))
	field_put(e, .Command_Event, "command", said)
	field_put(e, .Command_Event, "source", source_seen(d, target, id) or_return)
	h, _ := js.as_host(to)
	is_fine := dispatch(d, h, e) or_return
	if !is_fine || !is_connected(d, target) {
		return true
	}
	is_shown := popover_at(d, target) >= 0
	#partial switch command {
	case .Toggle_Popover:
	case .Show_Popover:
		if is_shown {
			return true
		}
	case .Hide_Popover:
		if !is_shown {
			return true
		}
	case: return true
	}
	return popover_hide(d, target, true, true, false, id) if is_shown else popover_show(d, target, id, false)
}

// -- For the program around the page --

// The user has clicked a button that sends and resets nothing, and no script minds.
button_send :: proc "contextless" (d: ^Dom, id: Id) {
	if d.ended != .None {
		return
	}
	id := id
	as_native(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		return button_act(d, (^Id)(data)^, html.find(doc(d), d.clicked) if d.clicked != {} else 0)
	}, &id)
	jobs_run(d)
}

// The mouse went down or up at a node: what is not around that goes away, if it did both at the same popover.
// https://html.spec.whatwg.org/multipage/popover.html#popover-light-dismiss
popovers_press :: proc "contextless" (d: ^Dom, id: Id, is_down: bool) {
	if d.ended != .None || id == 0 || popover_last(d, owner_of(d, id)) == 0 {
		return
	}
	at := popover_pressed(d, id)
	around := d.popovers[at].node if at >= 0 else {}
	if is_down {
		d.popover_pressed = around
		return
	}
	was := d.popover_pressed
	d.popover_pressed = {}
	if was != around {
		return
	}
	Press :: struct {
		owner:  Id,
		around: html.Ref,
	}
	press := Press{owner_of(d, id), around}
	as_native(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool { // https://html.spec.whatwg.org/multipage/popover.html#hide-all-popovers-until
		press := (^Press)(data)
		last := press.around
		for p in d.popovers[:d.popover_count] {
			if p.node == last && p.mode == .Hint { // those stay that its hints belong to
				last = {}
				for one in d.popovers[:d.popover_count] {
					last = one.node if one.holds_hints && one.owner == press.owner else last
				}
				break
			}
		}
		popovers_hide(d, press.owner, press.around, .Hint, false, true) or_return
		return popovers_hide(d, press.owner, last, .Auto, false, true)
	}, &press)
	jobs_run(d)
}

// The last popover around a node or around what a button there is for, or -1
// https://html.spec.whatwg.org/multipage/popover.html#topmost-clicked-popover
@(private = "file")
popover_pressed :: proc "contextless" (d: ^Dom, id: Id) -> int {
	best := -1
	note :: proc "contextless" (d: ^Dom, best: ^int, id: Id) -> bool {
		at := popover_at(d, id) if id != 0 else -1
		if at < 0 || d.popovers[at].mode == .Manual {
			return false
		}
		if best^ < 0 || d.popovers[at].mode > d.popovers[best^].mode || d.popovers[at].mode == d.popovers[best^].mode && at > best^ {
			best^ = at
		}
		return true
	}
	for at := id; at != 0; at = html.flat_parent(doc(d), at) {
		spend(d, 1)
		if note(d, &best, at) {
			break
		}
	}
	for at := id; at != 0; at = html.flat_parent(doc(d), at) {
		spend(d, 1)
		to := popover_for(d, at)
		if n := &doc(d).nodes[at]; n.kind == .Element && n.tag == .Button && n.space == .None && !html.is_disabled(doc(d), at) {
			if target := aim_of(d, at, .Command); target != 0 {
				command, _ := command_of(d, at)
				type, _ := attr_of(d, at, "type")
				is_for := command >= .Toggle_Popover && command <= .Hide_Popover && (html.same(type, "button") || html.form_of(doc(d), at) == 0)
				to = target if is_for else 0
			}
		}
		if note(d, &best, to) {
			break
		}
	}
	return best
}

// The user wants the last one to go. False if there is none. https://html.spec.whatwg.org/multipage/interaction.html#close-requests
popover_close :: proc "contextless" (d: ^Dom) -> bool {
	id := popover_last(d, html.ROOT)
	if d.ended != .None || id == 0 {
		return false
	}
	as_native(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {return popover_hide(d, (^Id)(data)^, true, true, false)}, &id)
	jobs_run(d)
	return true
}

@(private)
popovers_open :: proc "contextless" (d: ^Dom) {
	intrinsics.mem_zero(&d.popovers, size_of(d.popovers))
	d.popover_count, d.popover_hides, d.popover_shows, d.popovers_due = 0, 0, false, false
	d.popover_pressed, d.clicked, d.aimed = {}, {}, js.UNDEFINED
}
