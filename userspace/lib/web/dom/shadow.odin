package dom

import "lib:web/css"
import "lib:web/html"
import "lib:web/js"
import "lib:web/page"

/*
Shadow trees for scripts. https://dom.spec.whatwg.org/#interface-shadowroot

lib:web/html has the trees, and lib:web/css their styles. Here is what a script can do with them, what an event says to those outside
of a tree, and which sheets a script gave to one.

Left out: `slotAssignment: "manual"`.
*/

// Which list of `Dom.adoptions` a tree has is in what its root keeps above the flags.
@(private = "file")
ADOPTION_SHIFT :: 8

@(private = "file")
adoption_of :: proc "contextless" (d: ^Dom, root: Id) -> int {
	return int(doc(d).nodes[root].attrs >> ADOPTION_SHIFT)
}

@(private = "file")
adoption_set :: proc "contextless" (d: ^Dom, root: Id, number: int) {
	kept := &doc(d).nodes[root].attrs
	kept^ = kept^ & (1 << ADOPTION_SHIFT - 1) | u32(number) << ADOPTION_SHIFT
}

@(private)
shadows_open :: proc "contextless" (d: ^Dom) {
	d.adoptions, d.adoptions_most = js.UNDEFINED, 256
	d.slots_due, d.slots_run, d.trees_due = js.UNDEFINED, js.UNDEFINED, false
	if d.view != nil {
		d.view.trees.scripts, d.view.trees.changed, d.view.trees.adopted = d, sheet_changed, tree_adopted
	}
}

@(private)
shadows_mark :: proc "contextless" (d: ^Dom) {
	js.vm_mark(&d.vm, d.adoptions)
	js.vm_mark(&d.vm, d.slots_due)
	js.vm_mark(&d.vm, d.slots_run)
}

// The styles of what a host shows are others.
@(private)
host_told :: proc "contextless" (d: ^Dom, id: Id) {
	if is_in_page(d, id) {
		work := d.view.c.work
		page.host_changed(d.view, id)
		spend(d, d.view.c.work - work)
		d.trees_due = true
	}
	d.version += 1
}

// The text or the place of a <style> or <link> is another one, in `up` or right there.
@(private)
sheet_moved :: proc "contextless" (d: ^Dom, up: Id) {
	if host := html.host_of(doc(d), top_of(d, up)); host != 0 {
		host_told(d, host)
	} else {
		d.sheets_due = true
	}
}

// -- Slots --

// Something about who is in which slot of a host may have changed.
@(private)
slots_again :: proc "contextless" (d: ^Dom, host: Id) {
	if doc(d).nodes[host].shadow == 0 {
		return
	}
	told :: proc "contextless" (user_ptr: rawptr, slot: Id) {
		slot_told((^Dom)(user_ptr), slot)
	}
	work := doc(d).work
	html.slots_assign(doc(d), host, told, d)
	spend(d, doc(d).work - work)
	host_told(d, host)
}

// A child came to a slot, or left it.
@(private)
slot_changed :: proc "contextless" (d: ^Dom, slot: Id, was_empty: bool) {
	slot_told(d, slot)
	if was_empty != (doc(d).nodes[slot].content == 0) { // what is in the slot itself shows now, or no longer
		host_told(d, slot)
	}
}

// https://dom.spec.whatwg.org/#signal-a-slot-change
@(private = "file")
slot_told :: proc "contextless" (d: ^Dom, slot: Id) {
	add :: proc "contextless" (d: ^Dom, slot: Id) -> bool {
		vm := &d.vm
		v := wrap(d, slot) or_return
		js.keep(vm, v)
		if d.slots_due == js.UNDEFINED {
			if d.slots_run == js.UNDEFINED {
				d.slots_run = native_make(d, slots_tell) or_return
			}
			js.vm_queue_microtask(vm, d.slots_run) or_return
		}
		list := list_at(vm, &d.slots_due)
		(list != nil) or_return
		if list.count > 0 && list.items[list.count - 1] == v { // mostly it is the same one many times
			return true
		}
		spend(d, list.count >> 2)
		for one in list.items[:list.count] {
			if one == v {
				return true
			}
		}
		return js.array_push(vm, list, v)
	}
	if d.ended != .None {
		return
	}
	was := d.is_changing
	d.is_changing = true
	mark := d.vm.temps_count
	add(d, slot)
	d.vm.temps_count = mark
	d.is_changing = was
}

@(private = "file")
slots_tell :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	if d.slots_due == js.UNDEFINED {
		return js.UNDEFINED, true
	}
	due := (^js.Array)(js.as_object(js.keep(vm, d.slots_due)))
	d.slots_due = js.UNDEFINED
	observers_tell(vm, js.UNDEFINED, nil) or_return // They hear of it first, and what they change is for the next time.
	mark := vm.temps_count
	for i in 0 ..< int(due.count) {
		vm.temps_count = mark
		type := text_value(vm, "slotchange") or_return
		js.keep(vm, type)
		e := event_make(d, .Event, type, {.Ready, .Trusted, .Bubbles}) or_return
		h, _ := js.as_host(due.items[i])
		_ = dispatch(d, h, e) or_return
	}
	return js.UNDEFINED, true
}

@(private)
slot_nodes :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return slot_assigned(vm, this, args, false)
}
@(private)
slot_elements :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return slot_assigned(vm, this, args, true)
}

// https://html.spec.whatwg.org/multipage/scripting.html#dom-slot-assignednodes
@(private = "file")
slot_assigned :: proc "contextless" (vm: ^VM, this: Value, args: []Value, only_elements: bool) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	flatten := false
	if options := js.arg(args, 0); js.is_object(options) {
		flatten = js.to_boolean(option_get(vm, options, "flatten") or_return)
	}
	doc := doc(d)
	list := js.array_new(vm)
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	if !html.is_slot(&doc.nodes[id]) || html.host_of(doc, html.root_of(doc, id)) == 0 {
		return js.object_value(list), true
	}
	temps := vm.temps_count
	at := html.flat_first(doc, id) if flatten else doc.nodes[id].content
	for at != 0 {
		js.burn(vm, 1) or_return
		n := &doc.nodes[at]
		if flatten && html.is_slot(n) && html.host_of(doc, html.root_of(doc, at)) != 0 {
			if first := html.flat_first(doc, at); first != 0 {
				at = first
				continue
			}
		} else if n.kind == .Element || n.kind == .Text && !only_elements {
			v := wrap(d, at) or_return
			js.array_push(vm, list, v) or_return
			vm.temps_count = temps
		}
		for at != 0 && html.flat_next(doc, at) == 0 {
			at = html.flat_parent(doc, at)
			if at == id {
				return js.object_value(list), true
			}
		}
		if at != 0 {
			at = html.flat_next(doc, at)
		}
	}
	return js.object_value(list), true
}

// https://dom.spec.whatwg.org/#dom-slotable-assignedslot
@(private)
node_get_slot :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_node(vm, this) or_return
	slot := doc(d).nodes[id].slot
	if slot != 0 && .Closed in html.shadow_flags(doc(d), top_of(d, slot))^ {
		slot = 0
	}
	return wrap(d, slot)
}

// -- Trees --

@(private = "file")
option_word :: proc "contextless" (vm: ^VM, options: Value, name, first, second: string) -> (is_second, has, ok: bool) {
	v := option_get(vm, options, name) or_return
	if v == js.UNDEFINED {
		return false, false, true
	}
	s := js.to_string(vm, v) or_return
	buffer: [256]u8
	text, _ := name_take(s, &buffer, false)
	if text != first && text != second {
		return false, false, js.throw_type(vm, "This is not a value that the option can have")
	}
	return text == second, true, true
}

// https://dom.spec.whatwg.org/#dom-element-attachshadow
@(private)
element_attach_shadow :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, id := this_element(vm, this) or_return
	if !js.is_object(args[0]) {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not an object")
	}
	flags: html.Shadow_Flags
	for name, i in ([3]string{"clonable", "delegatesFocus", "serializable"}) {
		if js.to_boolean(option_get(vm, args[0], name) or_return) {
			flags += {.Clonable} if i == 0 else {.Delegates} if i == 1 else {.Serializable}
		}
	}
	is_closed, has := option_word(vm, args[0], "mode", "open", "closed") or_return
	if !has {
		return js.UNDEFINED, js.throw_type(vm, "`mode` is missing")
	}
	flags += {.Closed} if is_closed else {}
	_, _ = option_word(vm, args[0], "slotAssignment", "named", "manual") or_return
	if def := custom_of(d, id); !html.can_host(doc(d), id) || def != 0 && def_part(d, def, .No_Shadow) == js.TRUE {
		return js.UNDEFINED, throw_dom(d, .Not_Supported, "This element cannot have a shadow tree")
	}
	if root := doc(d).nodes[id].shadow; root != 0 {
		was := html.shadow_flags(doc(d), root)^
		if .Declared not_in was || .Closed in was != is_closed {
			return js.UNDEFINED, throw_dom(d, .Not_Supported, "This element has a shadow tree already")
		}
		replace_all(d, root, 0) or_return
		html.shadow_flags(doc(d), root)^ -= {.Declared}
		return wrap(d, root)
	}
	if depth_of(d, id) + 1 > DEPTH_MOST {
		return js.UNDEFINED, throw_dom(d, .Hierarchy_Request, "The page is too deep")
	}
	root := Id(0)
	for again in 0 ..< 2 {
		if root = html.shadow_attach(doc(d), id, flags); root != 0 {
			break
		}
		if again == 0 {
			room_make(d)
		}
	}
	if root == 0 {
		return js.UNDEFINED, no_room(d)
	}
	host_told(d, id)
	return wrap(d, root)
}

@(private)
element_get_shadow :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	root := doc(d).nodes[id].shadow
	return wrap(d, root if root != 0 && .Closed not_in html.shadow_flags(doc(d), root)^ else 0)
}

@(private)
Shadow_Get :: enum i32 {Mode, Host, Delegates, Assignment, Clonable, Serializable, Active, Markup}

@(private = "file")
this_shadow :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, root, host: Id, ok: bool) {
	d, root = this_node(vm, this) or_return
	host = html.host_of(doc(d), root)
	return d, root, host, host != 0 || js.throw_type(vm, "Illegal invocation")
}

@(private)
shadow_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Shadow_Get(js.as_int(vm.callee.data[0]))
	d, root, host := this_shadow(vm, this) or_return
	flags := html.shadow_flags(doc(d), root)^
	switch what {
	case .Mode:         return text_value(vm, "closed" if .Closed in flags else "open")
	case .Host:         return wrap(d, host)
	case .Delegates:    return js.bool_value(.Delegates in flags), true
	case .Assignment:   return text_value(vm, "named")
	case .Clonable:     return js.bool_value(.Clonable in flags), true
	case .Serializable: return js.bool_value(.Serializable in flags), true
	case .Active:
		at := page.focused(d.view)
		return wrap(d, seen_from(d, at, root) if at != 0 && page.is_there(d.view, at) else 0)
	case .Markup: return markup_of(d, root, false)
	}
	return
}

@(private)
shadow_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, root, host := this_shadow(vm, this) or_return
	fragment := markup_read(d, host, arg_markup(vm, args, 0) or_return) or_return
	return js.UNDEFINED, fragment_put(d, fragment, root, 0, true)
}

// `setHTMLUnsafe` of an element or a shadow tree: the text can have shadow trees in it.
// https://html.spec.whatwg.org/multipage/dynamic-markup-insertion.html#dom-element-sethtmlunsafe
@(private)
node_set_html :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, id := this_node(vm, this) or_return
	host := html.host_of(doc(d), id)
	fragment := markup_read(d, host if host != 0 else id, arg_string(vm, args, 0) or_return, shadows = true) or_return
	return js.UNDEFINED, fragment_put(d, fragment, id if host != 0 else html.inside(doc(d), id), 0, true)
}

// https://html.spec.whatwg.org/multipage/dynamic-markup-insertion.html#dom-element-gethtml
@(private)
node_get_html :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	ask :: proc "contextless" (d: ^Dom, roots: []Value, wanted: bool) {
		for v in roots {
			root, _ := node_in(d, v)
			flags := html.shadow_flags(doc(d), root)
			flags^ = flags^ + {.Asked} if wanted else flags^ - {.Asked}
		}
	}
	d, id := this_node(vm, this) or_return
	options := js.arg(args, 0)
	if js.is_nullish(options) {
		return markup_of(d, id, false)
	}
	if !js.is_object(options) {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not an object")
	}
	shown := html.Shadow_Flags{.Asked}
	if js.to_boolean(option_get(vm, options, "serializableShadowRoots") or_return) {
		shown += {.Serializable}
	}
	roots: []Value
	if from := js.keep(vm, option_get(vm, options, "shadowRoots") or_return); from != js.UNDEFINED {
		list := js.list_iterate(vm, from) or_return
		js.keep(vm, js.object_value(list))
		roots = list.items[:list.count]
		js.burn(vm, len(roots)) or_return
		for v in roots {
			if root, is_node := node_in(d, v); !is_node || html.host_of(doc(d), root) == 0 {
				return js.UNDEFINED, js.throw_type(vm, "`shadowRoots` has something that is not a ShadowRoot")
			}
		}
	}
	ask(d, roots, true)
	defer ask(d, roots, false)
	return markup_of(d, id, false, shown)
}

// -- What those outside see --

// The node itself, or the host around it that is in the tree with this root, or 0
@(private)
seen_from :: proc "contextless" (d: ^Dom, id, root: Id) -> Id {
	for at := id; at != 0; {
		top := top_of(d, at)
		if top == root {
			return at
		}
		at = html.host_of(doc(d), top)
	}
	return 0
}

// https://dom.spec.whatwg.org/#retarget
@(private)
retarget :: proc "contextless" (d: ^Dom, v, to: Value) -> (seen: Value, ok: bool) {
	id, is_node := node_in(d, v)
	if !is_node {
		return v, true
	}
	whom, _ := node_in(d, to) // 0 for the window
	at := id
	for {
		root := top_of(d, at)
		host := html.host_of(doc(d), root)
		if host == 0 || whom != 0 && holds_tree(d, root, whom) {
			break
		}
		at = host
	}
	if at == id {
		return v, true
	}
	return wrap(d, at)
}

// Whether a node is in the tree with that root, or in a shadow tree somewhere in it
@(private)
holds_tree :: proc "contextless" (d: ^Dom, root, id: Id) -> bool {
	for at := id; at != 0; {
		top := top_of(d, at)
		if top == root {
			return true
		}
		at = html.host_of(doc(d), top)
	}
	return false
}

// Which nodes an event goes to after `at`, or 0. https://dom.spec.whatwg.org/#get-the-parent
@(private)
event_above :: proc "contextless" (d: ^Dom, at, first_root: Id, composed: bool) -> Id {
	n := &doc(d).nodes[at]
	if n.slot != 0 {
		return n.slot
	}
	if n.parent != 0 {
		return n.parent
	}
	return html.host_of(doc(d), at) if composed || at != first_root else 0
}

// The field of an event that can name another node than its target, or 0
@(private = "file")
related_slot :: proc "contextless" (e: ^js.Host) -> int {
	for f, i in FIELDS {
		if f.name == "relatedTarget" || f.kind == .Element {
			for which := &classes[event_kind(e)]; which != nil; which = which.parent {
				if which == &classes[f.of] {
					return int(field_slots[i])
				}
			}
		}
	}
	return 0
}

// The target and the other node of an event, as the one that hears of it may see them
@(private)
Seen :: struct {
	target, related: Value,
	related_at: int, // which slot of the event has it, or 0
	is_source: bool, // the other one is where it comes from, which can still be asked for when all have heard of it
	others: ^js.Array, // what the other one is for each on the way, and then for the page, or nil as long as that is not known
}

@(private)
seen_open :: proc "contextless" (e: ^js.Host, target: Value) -> (s: Seen) {
	s = {target = target, related = js.NULL, related_at = related_slot(e)}
	if s.related_at != 0 {
		s.related = slot(e, s.related_at)^
		kind := event_kind(e)
		s.is_source = kind == .Toggle_Event || kind == .Command_Event
	}
	return
}

// The first listener can take the other node to another place, which changes nothing for the rest of them.
// https://dom.spec.whatwg.org/#concept-event-path-append
@(private)
seen_settle :: proc "contextless" (d: ^Dom, s: ^Seen, path: ^js.Array) -> bool {
	if s.related_at == 0 || s.related == js.NULL {
		return true
	}
	others := js.array_new(&d.vm)
	(others != nil) or_return
	js.keep(&d.vm, js.object_value(others))
	for i in 0 ..= int(path.count) {
		temps := d.vm.temps_count
		v := retarget(d, s.related, path.items[i] if i < int(path.count) else js.NULL) or_return
		js.array_push(&d.vm, others, v) or_return
		d.vm.temps_count = temps
	}
	s.others = others
	return true
}

// False for one that would hear that something came from itself to itself, inside of it.
@(private)
seen_set :: proc "contextless" (d: ^Dom, e: ^js.Host, s: ^Seen, current: Value, at := -1) -> (concerns, ok: bool) {
	concerns = true
	target := retarget(d, s.target, current) or_return
	slot(e, E_TARGET)^ = target
	if s.related_at != 0 && s.related != js.NULL {
		related := s.others.items[at] if at >= 0 && s.others != nil else retarget(d, s.related, current) or_return
		slot(e, s.related_at)^ = related
		concerns = related != target || s.target == s.related
	}
	return concerns, true
}

// The node that the other one is to a node, or 0
@(private)
seen_related :: proc "contextless" (d: ^Dom, s: ^Seen, to: Id) -> (id: Id, ok: bool) {
	if s.related_at == 0 || s.related == js.NULL {
		return 0, true
	}
	v := retarget(d, s.related, wrap(d, to) or_return) or_return
	id, _ = node_in(d, v)
	return id, true
}

// Once all have heard of it: what is in a shadow tree is not told to those who still have the event.
// https://dom.spec.whatwg.org/#concept-event-dispatch
@(private)
seen_end :: proc "contextless" (d: ^Dom, e: ^js.Host, s: ^Seen, by: Id) -> bool {
	seen_set(d, e, s, wrap(d, by) or_return) or_return
	hides := html.host_of(doc(d), top_of(d, by)) != 0
	if s.related_at != 0 {
		if s.is_source && s.others != nil {
			slot(e, s.related_at)^ = s.others.items[s.others.count - 1]
		}
		id, is_node := node_in(d, slot(e, s.related_at)^)
		hides ||= is_node && html.host_of(doc(d), top_of(d, id)) != 0
	}
	if hides {
		slot(e, E_TARGET)^ = js.NULL
		if s.related_at != 0 && !s.is_source {
			slot(e, s.related_at)^ = js.NULL
		}
	}
	return true
}

// Whether one that hears of an event may know that this one does too. https://dom.spec.whatwg.org/#dom-event-composedpath
@(private)
path_shows :: proc "contextless" (d: ^Dom, item, current: Value) -> bool {
	at, is_node := node_in(d, item)
	if !is_node || !doc(d).has_shadows {
		return true
	}
	whom, _ := node_in(d, current)
	for at != 0 {
		root := top_of(d, at)
		host := html.host_of(doc(d), root)
		if host == 0 || whom != 0 && holds_tree(d, root, whom) {
			return true
		}
		if .Closed in html.shadow_flags(doc(d), root)^ {
			return false
		}
		at = host
	}
	return true
}

// -- Sheets --

@(private = "file")
adoption_list :: proc "contextless" (d: ^Dom, root: Id) -> ^js.Array {
	number := adoption_of(d, root)
	if number == 0 || d.adoptions == js.UNDEFINED {
		return nil
	}
	all := (^js.Array)(js.as_object(d.adoptions))
	return (^js.Array)(js.as_object(all.items[number - 1]))
}

// Gives a tree a list of sheets. Those of trees that are gone make room now and then.
@(private = "file")
adoption_put :: proc "contextless" (d: ^Dom, root: Id, list: ^js.Array) -> bool {
	vm := &d.vm
	all := list_at(vm, &d.adoptions)
	(all != nil) or_return
	if number := adoption_of(d, root); number != 0 {
		all.items[number - 1] = js.object_value(list)
		return true
	}
	if int(all.count) >= d.adoptions_most {
		spend(d, doc(d).node_count >> 2)
		fresh := js.array_new(vm)
		(fresh != nil) or_return
		js.keep(vm, js.object_value(fresh))
		for i in 1 ..< doc(d).node_count {
			if one := Id(i); html.host_of(doc(d), one) != 0 {
				if number := adoption_of(d, one); number != 0 {
					js.array_push(vm, fresh, all.items[number - 1]) or_return
				}
			}
		}
		count := 0
		for i in 1 ..< doc(d).node_count {
			if one := Id(i); html.host_of(doc(d), one) != 0 && adoption_of(d, one) != 0 {
				count += 1
				adoption_set(d, one, count)
			}
		}
		d.adoptions, all = js.object_value(fresh), fresh
		d.adoptions_most = max(256, 2 * count)
	}
	js.array_push(vm, all, js.object_value(list)) or_return
	adoption_set(d, root, int(all.count))
	return true
}

@(private)
shadow_get_adopted :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, root, host := this_shadow(vm, this) or_return
	list := adoption_list(d, root)
	if list == nil {
		list = js.array_new(vm)
		(list != nil) or_return
		js.keep(vm, js.object_value(list))
		adoption_put(d, root, list) or_return
	}
	host_told(d, host) // it may be on its way to a `push`, of which nobody would hear
	return js.object_value(list), true
}

@(private)
shadow_set_adopted :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, root, host := this_shadow(vm, this) or_return
	list := sheets_check(d, js.arg(args, 0)) or_return
	adoption_put(d, root, list) or_return
	host_told(d, host)
	return js.UNDEFINED, true
}

// For lib:web/page, which asks for them while it gives the sheets. Neither makes anything in the VM.
@(private = "file")
tree_adopted :: proc "contextless" (scripts: rawptr, root: Id, adds: bool) -> bool {
	d := (^Dom)(scripts)
	list := adoption_list(d, root)
	if list == nil {
		return true
	}
	for v in list.items[:list.count] {
		if h, is_sheet := host_in(v, .Sheet); is_sheet {
			tree_give(d, h, root, adds) or_return
		}
	}
	return true
}

@(private = "file")
sheet_changed :: proc "contextless" (scripts: rawptr, root, id: Id, adds: bool) -> (is_mine, ok: bool) {
	d := (^Dom)(scripts)
	if sheet_is_module(d, id) {
		h := sheet_link_sheet(d, id)
		return true, h == nil || tree_give(d, h, root, adds)
	}
	if style_is_module(d, id) {
		return true, true
	}
	h, _ := sheet_known(d, id)
	if h == nil || !sheet_is_own(h) {
		return
	}
	return true, tree_give(d, h, root, adds)
}

@(private = "file")
tree_give :: proc "contextless" (d: ^Dom, h: ^js.Host, root: Id, adds: bool) -> bool {
	if !sheet_counts(d, h, &d.view.c) {
		return true
	}
	c := &d.view.c
	is_new := css.tree_sheet(c, root, page.KEY_OF_SCRIPT | u64(js.as_int(slot(h, K_SERIAL)^)), adds) or_return
	if is_new {
		give(d, h, 0)
		css.tree_sheet_end(c)
	}
	return true
}
