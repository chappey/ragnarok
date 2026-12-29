#+vet !unused-procedures
package dom

import "lib:web/html"
import "lib:web/js"
import "lib:web/layout"
import "lib:web/page"

/*
A part of the page from one place to another, which editors, highlighters and `getSelection` are about.
https://dom.spec.whatwg.org/#ranges and https://w3c.github.io/selection-api/

A place is a node and an offset: characters in a text, children in others. Those of a Range move along when the page
changes, so each change goes through `Dom.lives`, which also has the NodeIterators. The list does not keep them.

What the user has selected in the window is not in the Selection yet, nor is what a script selects shown. Left out are its
event, `modify` and `getComposedRanges`.
*/

@(private)
LIVES_MOST :: 8192 // our choice: ranges and iterators that a script has at once

@(private)
START  :: 0 // slots of a range: the node, and behind it the offset
@(private)
END    :: 2
@(private = "file")
STATIC :: 4 // whether it stays as it is when the page changes

@(private)
Spot :: struct {
	node:   Id,
	offset: int,
}

@(private)
place_in :: proc "contextless" (d: ^Dom, h: ^js.Host, which: int) -> Spot {
	id, _ := node_in(d, slot(h, which)^)
	return {id, int(js.as_number(slot(h, which + 1)^))}
}

@(private = "file")
place_put :: proc "contextless" (d: ^Dom, h: ^js.Host, which: int, p: Spot) -> bool {
	v := wrap(d, p.node) or_return
	slot(h, which)^, slot(h, which + 1)^ = v, js.count_value(p.offset)
	return true
}

@(private)
places_put :: proc "contextless" (d: ^Dom, h: ^js.Host, start, end: Spot) -> bool {
	return place_put(d, h, START, start) && place_put(d, h, END, end)
}

// https://dom.spec.whatwg.org/#concept-node-length
@(private)
node_length :: proc "contextless" (d: ^Dom, id: Id) -> (length: int) {
	doc := doc(d)
	n := &doc.nodes[id]
	#partial switch n.kind {
	case .Doctype: return 0
	case .Text, .Comment, .Instruction:
		spend(d, n.text.count / 16)
		return units_in(html.text_of(doc, n.text))
	}
	for at := n.first; at != 0; at = doc.nodes[at].next {
		length += 1
	}
	spend(d, length)
	return
}

@(private)
index_of :: proc "contextless" (d: ^Dom, id: Id) -> (index: int) {
	for at := doc(d).nodes[id].before; at != 0; at = doc(d).nodes[at].before {
		index += 1
	}
	spend(d, index)
	return
}

// The child with that number, or 0
@(private)
kid_at :: proc "contextless" (d: ^Dom, up: Id, index: int) -> (at: Id) {
	at = doc(d).nodes[up].first
	for i := 0; i < index && at != 0; i += 1 {
		at = doc(d).nodes[at].next
	}
	spend(d, index)
	return
}

// The child of `up` that a node is in or is itself
@(private)
kid_with :: proc "contextless" (d: ^Dom, up, id: Id) -> (at: Id) {
	for at = id; at != 0 && doc(d).nodes[at].parent != up; at = doc(d).nodes[at].parent {
		spend(d, 1)
	}
	return
}

// Below 0 if `a` is in front of `b`. Both are in the same tree. https://dom.spec.whatwg.org/#concept-range-bp-position
@(private)
places_compare :: proc "contextless" (d: ^Dom, a, b: Spot) -> int {
	BEFORE, AROUND, INSIDE :: 2, 8, 16
	if a.node == b.node {
		return -1 if a.offset < b.offset else 1 if a.offset > b.offset else 0
	}
	is := position(d, a.node, b.node)
	switch {
	case is & INSIDE != 0: return 1 if index_of(d, kid_with(d, a.node, b.node)) < a.offset else -1
	case is & AROUND != 0: return -1 if index_of(d, kid_with(d, b.node, a.node)) < b.offset else 1
	}
	return 1 if is & BEFORE != 0 else -1
}

// Where a node is in front of, or behind
@(private)
place_beside_node :: proc "contextless" (d: ^Dom, id: Id, behind: bool) -> Spot {
	return {doc(d).nodes[id].parent, index_of(d, id) + int(behind)}
}

// -- Those that go along with the page --

@(private = "file")
live_add :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	if d.live_count == LIVES_MOST {
		js.keep(&d.vm, js.object_value(h))
		js.vm_gc(&d.vm)
		if d.live_count == LIVES_MOST {
			return js.throw_range(&d.vm, "The script has too many ranges")
		}
	}
	d.lives[d.live_count] = h
	d.live_count += 1
	return true
}

@(private)
lives_sweep :: proc "contextless" (d: ^Dom) {
	count := 0
	for h in d.lives[:d.live_count] {
		if js.vm_is_marked(&d.vm, js.object_value(h)) {
			d.lives[count] = h
			count += 1
		}
	}
	d.live_count = count
}

// Nothing may be collected in the middle of a change, as what is taken out is held by nobody then.
@(private = "file")
Quiet :: struct {
	was:   bool,
	temps: int,
}

@(private = "file")
quiet_begin :: proc "contextless" (d: ^Dom) -> Quiet {
	q := Quiet{d.is_changing, d.vm.temps_count}
	d.is_changing = true
	return q
}

@(private = "file")
quiet_end :: proc "contextless" (d: ^Dom, q: Quiet) {
	d.is_changing, d.vm.temps_count = q.was, q.temps
}

// A node is about to leave. https://dom.spec.whatwg.org/#live-range-pre-remove-steps
@(private)
lives_removing :: proc "contextless" (d: ^Dom, id: Id) {
	if d.live_count == 0 {
		return
	}
	q := quiet_begin(d)
	defer quiet_end(d, q)
	doc := doc(d)
	at := place_beside_node(d, id, false)
	for h in d.lives[:d.live_count] {
		spend(d, 1)
		if what_of(h) == .Walker {
			iterator_removing(d, h, id)
			continue
		}
		for which := START; which <= END; which += END {
			p := place_in(d, h, which)
			if p.node == at.node {
				if p.offset > at.offset {
					slot(h, which + 1)^ = js.count_value(p.offset - 1)
				}
			} else if p.node != 0 && html.is_within(doc, p.node, id) {
				place_put(d, h, which, at)
			}
		}
	}
}

// A node has come. https://dom.spec.whatwg.org/#concept-node-insert
@(private)
lives_added :: proc "contextless" (d: ^Dom, id: Id) {
	if d.live_count == 0 || doc(d).nodes[id].next == 0 { // no place is behind the last one
		return
	}
	at := place_beside_node(d, id, false)
	for h in d.lives[:d.live_count] {
		spend(d, 1)
		if what_of(h) == .Walker {
			continue
		}
		for which := START; which <= END; which += END {
			if p := place_in(d, h, which); p.node == at.node && p.offset > at.offset {
				slot(h, which + 1)^ = js.count_value(p.offset + 1)
			}
		}
	}
}

// Characters of a text are others now. https://dom.spec.whatwg.org/#concept-cd-replace
@(private)
lives_edited :: proc "contextless" (d: ^Dom, id: Id, offset, count, new: int) {
	for h in d.lives[:d.live_count] {
		spend(d, 1)
		if what_of(h) == .Walker {
			continue
		}
		for which := START; which <= END; which += END {
			if p := place_in(d, h, which); p.node == id && p.offset > offset {
				slot(h, which + 1)^ = js.count_value(offset if p.offset <= offset + count else p.offset + new - count)
			}
		}
	}
}

// What was behind `offset` in a text is in `to` now, from `begin` on. If `normalize` is about to take the text out, so are
// the places in front of it. https://dom.spec.whatwg.org/#dom-node-normalize
@(private)
lives_moved :: proc "contextless" (d: ^Dom, id: Id, offset: int, to: Id, begin: int, gone := Id(0)) {
	if d.live_count == 0 {
		return
	}
	q := quiet_begin(d)
	defer quiet_end(d, q)
	at := place_beside_node(d, gone, false) if gone != 0 else {}
	for h in d.lives[:d.live_count] {
		spend(d, 1)
		if what_of(h) == .Walker {
			continue
		}
		for which := START; which <= END; which += END {
			p := place_in(d, h, which)
			if p.node == id && p.offset > offset {
				place_put(d, h, which, {to, p.offset - offset + begin})
			} else if gone != 0 && p == at {
				place_put(d, h, which, {to, begin + 1})
			}
		}
	}
}

/*
Puts a node somewhere else, and what is selected in it or right beside it goes along. `from` and `to` are where it was and will
be, both as counted before that. https://w3c.github.io/editing/docs/execCommand/#preserving-ranges
*/
@(private)
lives_carry :: proc "contextless" (d: ^Dom, id, up, next: Id, from, to: Spot) {
	q := quiet_begin(d)
	defer quiet_end(d, q)
	count := d.live_count
	if from.node != 0 {
		for h in d.lives[:count] {
			if what_of(h) == .Walker {
				iterator_removing(d, h, id)
			}
		}
	}
	d.live_count = 0
	put_in(d, id, up, next)
	d.live_count = count
	for h in d.lives[:count] {
		spend(d, 1)
		if what_of(h) == .Walker {
			continue
		}
		for which := START; which <= END; which += END {
			p := place_in(d, h, which)
			if p.node == 0 || p.node != from.node && p.node != to.node {
				continue
			}
			was := p
			if p.node == to.node && p.offset > to.offset {
				p.offset += 1
			}
			if p.node == from.node && (p.offset == from.offset || p.offset == from.offset + 1) {
				p = {to.node, p.offset + to.offset - from.offset}
			}
			if p.node == from.node && p.offset > from.offset + 1 {
				p.offset -= 1
			}
			p.offset = min(p.offset, node_length(d, p.node))
			if p != was {
				place_put(d, h, which, p)
			}
		}
	}
}

// After some of those: a range whose end came in front of its start is empty.
@(private)
lives_order :: proc "contextless" (d: ^Dom) {
	for h in d.lives[:d.live_count] {
		spend(d, 1)
		if what_of(h) == .Walker {
			continue
		}
		start, end := place_in(d, h, START), place_in(d, h, END)
		if start != end && start.node != 0 && end.node != 0 && (top_of(d, start.node) != top_of(d, end.node) || places_compare(d, start, end) > 0) {
			slot(h, END)^, slot(h, END + 1)^ = slot(h, START)^, slot(h, START + 1)^
		}
	}
}

// A text was split, and what is around it goes on behind both. https://dom.spec.whatwg.org/#concept-text-split
@(private)
lives_split :: proc "contextless" (d: ^Dom, id: Id) {
	if d.live_count == 0 {
		return
	}
	at := place_beside_node(d, id, true)
	for h in d.lives[:d.live_count] {
		if what_of(h) == .Walker {
			continue
		}
		for which := START; which <= END; which += END {
			if p := place_in(d, h, which); p == at {
				slot(h, which + 1)^ = js.count_value(p.offset + 1)
			}
		}
	}
}

// -- Range --

@(private = "file")
range_make :: proc "contextless" (d: ^Dom, proto: ^js.Object, start, end: Spot) -> (h: ^js.Host, ok: bool) {
	first := wrap(d, start.node) or_return
	js.keep(&d.vm, first)
	last := wrap(d, end.node) or_return
	h = record_on(d, proto, .Range, &RECORD_CLASS, first, js.count_value(start.offset), last, js.count_value(end.offset), js.FALSE) or_return
	return h, live_add(d, h)
}

// One that is there until the native that asks for it is through
@(private)
range_hold :: proc "contextless" (e: ^Edit, start, end: Spot) -> (h: ^js.Host, ok: bool) {
	if e.failed {
		return
	}
	proto, has := proto_of(e.d, .Range)
	if has {
		h, ok = range_make(e.d, proto, start, end)
	}
	if check(e, ok) {
		js.keep(&e.d.vm, js.object_value(h))
	}
	return
}

@(private)
document_create_range :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, root := this_document(vm, this) or_return
	h := range_make(d, proto_of(d, .Range) or_return, {root, 0}, {root, 0}) or_return
	return js.object_value(h), true
}

@(private)
range_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	h := range_make(of(vm), proto_for_new(vm) or_return, {html.ROOT, 0}, {html.ROOT, 0}) or_return
	return js.object_value(h), true
}

// https://dom.spec.whatwg.org/#dom-staticrange-staticrange
@(private)
static_range_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	proto := proto_for_new(vm) or_return
	if !js.is_object(args[0]) {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not an object")
	}
	d := of(vm)
	v: [4]Value
	for name, i in ([4]string{"startContainer", "startOffset", "endContainer", "endOffset"}) {
		v[i] = option_get(vm, args[0], name) or_return
		if i % 2 == 0 {
			id := arg_node(vm, v[:], i) or_return
			if doc(d).nodes[id].kind == .Doctype {
				return js.UNDEFINED, throw_dom(d, .Invalid_Node_Type, "A document type has no places in it")
			}
		} else {
			if v[i] == js.UNDEFINED {
				return js.UNDEFINED, js.throw_type(vm, "An offset is missing")
			}
			v[i] = js.count_value(arg_count(vm, v[:], i) or_return)
		}
	}
	h := record_on(d, proto, .Range, &RECORD_CLASS, v[0], v[1], v[2], v[3], js.TRUE) or_return
	return js.object_value(h), true
}

@(private = "file")
this_range :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, h: ^js.Host, ok: bool) {
	d, h = this_record(vm, this, .Range) or_return
	return d, h, slot(h, STATIC)^ == js.FALSE || js.throw_type(vm, "Illegal invocation")
}

@(private)
common_of :: proc "contextless" (d: ^Dom, a, b: Id) -> Id {
	at := a
	for at != 0 && !html.is_within(doc(d), b, at) {
		at = doc(d).nodes[at].parent
		spend(d, 1)
	}
	return at
}

@(private)
range_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := int(js.as_int(vm.callee.data[0]))
	d, h := this_record(vm, this, .Range) or_return
	switch what {
	case 4: return js.bool_value(slot(h, START)^ == slot(h, END)^ && slot(h, START + 1)^ == slot(h, END + 1)^), true
	case 5: return wrap(d, common_of(d, place_in(d, h, START).node, place_in(d, h, END).node))
	}
	return slot(h, what)^, true
}

@(private = "file")
arg_place :: proc "contextless" (d: ^Dom, args: []Value) -> (p: Spot, ok: bool) {
	need(&d.vm, args, 2) or_return
	p.node = arg_node(&d.vm, args, 0) or_return
	p.offset = arg_count(&d.vm, args, 1) or_return
	return p, place_check_in(d, p)
}

@(private = "file")
place_check_in :: proc "contextless" (d: ^Dom, p: Spot) -> bool {
	if doc(d).nodes[p.node].kind == .Doctype {
		return throw_dom(d, .Invalid_Node_Type, "A document type has no places in it")
	}
	return p.offset <= node_length(d, p.node) || throw_dom(d, .Index_Size, "The place is behind the end of the node")
}

// https://dom.spec.whatwg.org/#concept-range-bp-set
@(private = "file")
range_bound_set :: proc "contextless" (d: ^Dom, h: ^js.Host, which: int, p: Spot) -> bool {
	other := place_in(d, h, END - which)
	place_put(d, h, which, p) or_return
	if top_of(d, p.node) != top_of(d, other.node) || (places_compare(d, p, other) > 0) == (which == START) && p != other {
		return place_put(d, h, END - which, p)
	}
	return true
}

@(private)
range_set_start :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_range(vm, this) or_return
	return js.UNDEFINED, range_bound_set(d, h, START, arg_place(d, args) or_return)
}

@(private)
range_set_end :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_range(vm, this) or_return
	return js.UNDEFINED, range_bound_set(d, h, END, arg_place(d, args) or_return)
}

@(private = "file")
arg_with_parent :: proc "contextless" (d: ^Dom, args: []Value) -> (id: Id, ok: bool) {
	need(&d.vm, args, 1) or_return
	id = arg_node(&d.vm, args, 0) or_return
	return id, doc(d).nodes[id].parent != 0 || throw_dom(d, .Invalid_Node_Type, "The node is not in another one")
}

@(private = "file")
range_bound_beside :: proc "contextless" (vm: ^VM, this: Value, args: []Value, which: int, behind: bool) -> (result: Value, ok: bool) {
	d, h := this_range(vm, this) or_return
	id := arg_with_parent(d, args) or_return
	return js.UNDEFINED, range_bound_set(d, h, which, place_beside_node(d, id, behind))
}

@(private)
range_start_before :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return range_bound_beside(vm, this, args, START, false)}
@(private)
range_start_after :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return range_bound_beside(vm, this, args, START, true)}
@(private)
range_end_before :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return range_bound_beside(vm, this, args, END, false)}
@(private)
range_end_after :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return range_bound_beside(vm, this, args, END, true)}

@(private)
range_collapse :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_range(vm, this) or_return
	from := START if js.to_boolean(js.arg(args, 0)) else END
	slot(h, END - from)^, slot(h, END - from + 1)^ = slot(h, from)^, slot(h, from + 1)^
	return js.UNDEFINED, true
}

@(private)
range_select_node :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_range(vm, this) or_return
	id := arg_with_parent(d, args) or_return
	at := place_beside_node(d, id, false)
	return js.UNDEFINED, places_put(d, h, at, {at.node, at.offset + 1})
}

@(private)
range_select_contents :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_range(vm, this) or_return
	id := arg_node(vm, args, 0) or_return
	place_check_in(d, {id, 0}) or_return
	return js.UNDEFINED, places_put(d, h, {id, 0}, {id, node_length(d, id)})
}

@(private)
range_clone :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_range(vm, this) or_return
	made := range_make(d, proto_of(d, .Range) or_return, place_in(d, h, START), place_in(d, h, END)) or_return
	return js.object_value(made), true
}

@(private)
range_detach :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	this_range(vm, this) or_return
	return js.UNDEFINED, true // It does nothing: https://dom.spec.whatwg.org/#dom-range-detach
}

// https://dom.spec.whatwg.org/#dom-range-compareboundarypoints
@(private)
range_compare :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, h := this_range(vm, this) or_return
	how := (js.to_int32(vm, args[0]) or_return) & 0xFFFF
	other, is_host := js.as_host(args[1])
	if !is_host || what_of(other) != .Range || slot(other, STATIC)^ == js.TRUE {
		return js.UNDEFINED, js.throw_type(vm, "Argument 2 is not a Range")
	}
	if how > 3 {
		return js.UNDEFINED, throw_dom(d, .Not_Supported, "There is no such way to compare")
	}
	mine := place_in(d, h, START if how == 0 || how == 3 else END)
	theirs := place_in(d, other, START if how < 2 else END)
	if top_of(d, mine.node) != top_of(d, theirs.node) {
		return js.UNDEFINED, throw_dom(d, .Wrong_Document, "The ranges are not in the same tree")
	}
	return js.int_value(i32(places_compare(d, mine, theirs))), true
}

@(private = "file")
range_point :: proc "contextless" (vm: ^VM, this: Value, args: []Value, asks: bool) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, h := this_range(vm, this) or_return
	id := arg_node(vm, args, 0) or_return
	offset := arg_count(vm, args, 1) or_return
	start, end := place_in(d, h, START), place_in(d, h, END)
	if top_of(d, id) != top_of(d, start.node) {
		return js.FALSE, asks || throw_dom(d, .Wrong_Document, "The node is not in the tree of the range")
	}
	p := Spot{id, offset}
	place_check_in(d, p) or_return
	at := i32(-1) if places_compare(d, p, start) < 0 else 1 if places_compare(d, p, end) > 0 else 0
	return js.bool_value(at == 0) if asks else js.int_value(at), true
}

@(private)
range_has_point :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return range_point(vm, this, args, true)}
@(private)
range_compare_point :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return range_point(vm, this, args, false)}

@(private = "file")
touches :: proc "contextless" (d: ^Dom, h: ^js.Host, id: Id) -> bool {
	start, end := place_in(d, h, START), place_in(d, h, END)
	if top_of(d, id) != top_of(d, start.node) {
		return false
	}
	if doc(d).nodes[id].parent == 0 {
		return true
	}
	at := place_beside_node(d, id, false)
	return places_compare(d, at, end) < 0 && places_compare(d, {at.node, at.offset + 1}, start) > 0
}

@(private)
range_intersects :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_range(vm, this) or_return
	return js.bool_value(touches(d, h, arg_node(vm, args, 0) or_return)), true
}

// The next node in the order of the tree that is not in this one
@(private)
behind :: proc "contextless" (d: ^Dom, id: Id) -> Id {
	for at := id; at != 0; at = doc(d).nodes[at].parent {
		spend(d, 1)
		if next := doc(d).nodes[at].next; next != 0 {
			return next
		}
	}
	return 0
}

// The nodes that begin in a range, with the one that it begins in if that is a text: from `at` up to `stop`
@(private)
nodes_in :: proc "contextless" (d: ^Dom, start, end: Spot) -> (at, stop: Id) {
	doc := doc(d)
	at = start.node
	if !has_data(&doc.nodes[at]) {
		at = kid_at(d, start.node, start.offset)
		if at == 0 {
			at = behind(d, start.node)
		}
	}
	if has_data(&doc.nodes[end.node]) {
		return at, behind(d, end.node)
	}
	stop = kid_at(d, end.node, end.offset)
	if stop == 0 {
		stop = behind(d, end.node)
	}
	return
}

// The part of a text that is in a range, in bytes
@(private = "file")
bytes_in :: proc "contextless" (text: string, id: Id, start, end: Spot) -> (from, to: int) {
	to = len(text)
	if id == end.node {
		to, _ = byte_at(text, end.offset)
	}
	if id == start.node {
		from, _ = byte_at(text, start.offset)
	}
	return from, max(from, to)
}

// https://dom.spec.whatwg.org/#dom-range-stringifier
@(private)
range_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_range(vm, this) or_return
	return text_between(d, place_in(d, h, START), place_in(d, h, END))
}

@(private = "file")
text_between :: proc "contextless" (d: ^Dom, start, end: Spot) -> (v: Value, ok: bool) {
	doc := doc(d)
	at, stop := nodes_in(d, start, end)
	size := 0
	for one := at; one != 0 && one != stop; one = html.following(doc, one) {
		js.burn(&d.vm, 1) or_return
		if n := &doc.nodes[one]; n.kind == .Text {
			from, to := bytes_in(html.text_of(doc, n.text), one, start, end)
			size += to - from
		}
	}
	js.burn(&d.vm, size / 16) or_return
	if doc.used + size > len(doc.bytes) {
		room_make(d)
		if doc.used + size > len(doc.bytes) {
			return js.UNDEFINED, no_room(d)
		}
	}
	used := doc.used
	for one := at; one != 0 && one != stop; one = html.following(doc, one) {
		if n := &doc.nodes[one]; n.kind == .Text {
			text := html.text_of(doc, n.text)
			from, to := bytes_in(text, one, start, end)
			used += copy(doc.bytes[used:], text[from:to])
		}
	}
	return text_value(&d.vm, string(doc.bytes[doc.used:used]))
}

@(private)
Take :: enum {
	Delete,
	Extract,
	Clone,
}

/*
What is in a range, taken out of the page or copied, or both, or deleted. The specification does it with a range for what is
in the first child that is only partly in it, and so on; here it goes down along the two edges, as a page can be deeper than
the stack. https://dom.spec.whatwg.org/#concept-range-extract
*/
@(private)
contents_take :: proc "contextless" (d: ^Dom, h: ^js.Host, how: Take) -> (fragment: Id, ok: bool) {
	doc := doc(d)
	vm := &d.vm
	start, end := place_in(d, h, START), place_in(d, h, END)
	if how != .Delete {
		fragment = fragment_make(d) or_return
		js.keep(vm, wrap(d, fragment) or_return)
	}
	if start == end {
		return fragment, true
	}
	// A text of which only a part is in it
	partly :: proc "contextless" (d: ^Dom, id: Id, offset, count: int, into, next: Id, how: Take) -> bool {
		doc := doc(d)
		if into != 0 {
			made := clone_make(d, id, false) or_return
			n := &doc.nodes[made]
			text := html.text_of(doc, n.text)
			js.burn(&d.vm, len(text) / 16) or_return
			from, _ := byte_at(text, offset)
			size, _ := byte_at(text[from:], count)
			n.text = {n.text.at + u32(from), u32(size)}
			put_in(d, made, into, next)
		}
		return how == .Clone || data_splice(d, id, offset, count, nil)
	}
	whole :: proc "contextless" (d: ^Dom, id, into: Id, how: Take) -> bool {
		js.burn(&d.vm, 1) or_return
		switch how {
		case .Delete:  take_out(d, id)
		case .Extract: put_in(d, id, into, 0)
		case .Clone:   put_in(d, clone_make(d, id, true) or_return, into, 0)
		}
		return true
	}
	if start.node == end.node && has_data(&doc.nodes[start.node]) {
		return fragment, partly(d, start.node, start.offset, end.offset - start.offset, fragment, 0, how)
	}
	common := common_of(d, start.node, end.node)
	left := kid_with(d, common, start.node) if start.node != common else 0
	right := kid_with(d, common, end.node) if end.node != common else 0
	first := doc.nodes[left].next if left != 0 else kid_at(d, common, start.offset)
	stop := right if right != 0 else kid_at(d, common, end.offset)
	if how != .Delete {
		for at := first; at != 0 && at != stop; at = doc.nodes[at].next {
			if doc.nodes[at].kind == .Doctype {
				return 0, throw_dom(d, .Hierarchy_Request, "A document type cannot be taken out")
			}
		}
	}
	after := start
	if left != 0 {
		after = place_beside_node(d, left, true)
	}
	// Only wrappers and the page keep nodes, and the script can have none for those that are held here.
	own := Held{common, d.held}
	d.held = &own
	defer d.held = own.before
	if how != .Clone {
		places_put(d, h, after, after) or_return
	}
	into := fragment
	for at := left; at != 0; {
		if has_data(&doc.nodes[at]) {
			partly(d, at, start.offset, node_length(d, at) - start.offset, into, doc.nodes[into].first, how) or_return
			break
		}
		if into != 0 {
			made := clone_make(d, at, false) or_return
			put_in(d, made, into, doc.nodes[into].first)
			into = made
		}
		inner := kid_with(d, at, start.node) if at != start.node else 0
		// What is behind that goes first, and what comes out of it in front then.
		for one := doc.nodes[inner].next if inner != 0 else kid_at(d, at, start.offset); one != 0; {
			next := doc.nodes[one].next
			whole(d, one, into, how) or_return
			one = next
		}
		at = inner
	}
	for one := first; one != 0 && one != stop; {
		next := doc.nodes[one].next
		whole(d, one, fragment, how) or_return
		one = next
	}
	into = fragment
	for at := right; at != 0; {
		if has_data(&doc.nodes[at]) {
			partly(d, at, 0, end.offset, into, 0, how) or_return
			break
		}
		if into != 0 {
			made := clone_make(d, at, false) or_return
			put_in(d, made, into, 0)
			into = made
		}
		inner := kid_with(d, at, end.node) if at != end.node else 0
		upto := inner if inner != 0 else kid_at(d, at, end.offset)
		for one := doc.nodes[at].first; one != 0 && one != upto; {
			next := doc.nodes[one].next
			whole(d, one, into, how) or_return
			one = next
		}
		at = inner
	}
	return fragment, true
}

@(private)
range_delete :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_range(vm, this) or_return
	_, ok = contents_take(d, h, .Delete)
	return js.UNDEFINED, ok
}

@(private)
range_extract :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_range(vm, this) or_return
	return wrap(d, contents_take(d, h, .Extract) or_return)
}

@(private)
range_clone_contents :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_range(vm, this) or_return
	return wrap(d, contents_take(d, h, .Clone) or_return)
}

// https://dom.spec.whatwg.org/#concept-range-insert
@(private = "file")
range_put :: proc "contextless" (d: ^Dom, h: ^js.Host, id: Id) -> bool {
	doc := doc(d)
	start := place_in(d, h, START)
	n := &doc.nodes[start.node]
	if n.kind == .Instruction || n.kind == .Comment || n.kind == .Text && n.parent == 0 || start.node == id {
		return throw_dom(d, .Hierarchy_Request, "Nothing can be put in there")
	}
	next := start.node if n.kind == .Text else kid_at(d, start.node, start.offset)
	up := start.node if n.kind != .Text else n.parent
	place_check(d, id, up, next) or_return
	if n.kind == .Text {
		next = split(d, start.node, start.offset) or_return
	}
	if next == id {
		next = doc.nodes[id].next
	}
	take_out(d, id)
	behind := (index_of(d, next) if next != 0 else node_length(d, up)) + (node_length(d, id) if doc.nodes[id].kind == .Fragment else 1)
	insert(d, id, up, next) or_return
	if slot(h, START)^ == slot(h, END)^ && slot(h, START + 1)^ == slot(h, END + 1)^ {
		return place_put(d, h, END, {up, min(behind, node_length(d, up))}) // as the scripts in it can have run
	}
	return true
}

@(private)
range_insert_node :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_range(vm, this) or_return
	return js.UNDEFINED, range_put(d, h, arg_node(vm, args, 0) or_return)
}

// https://dom.spec.whatwg.org/#dom-range-surroundcontents
@(private)
range_surround :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_range(vm, this) or_return
	id := arg_node(vm, args, 0) or_return
	doc := doc(d)
	a, b := place_in(d, h, START).node, place_in(d, h, END).node
	common := common_of(d, a, b)
	for side in ([2]Id{a, b}) {
		if side != common && (doc.nodes[side].kind != .Text || doc.nodes[side].parent != common) {
			return js.UNDEFINED, throw_dom(d, .Invalid_State, "An element is only partly in the range")
		}
	}
	#partial switch doc.nodes[id].kind {
	case .Document, .Doctype, .Fragment: return js.UNDEFINED, throw_dom(d, .Invalid_Node_Type, "This node cannot be around others")
	}
	fragment := contents_take(d, h, .Extract) or_return
	if doc.nodes[id].first != 0 {
		replace_all(d, id, 0) or_return
	}
	range_put(d, h, id) or_return
	insert(d, fragment, id, 0) or_return
	if doc.nodes[id].parent == 0 {
		return js.UNDEFINED, true
	}
	at := place_beside_node(d, id, false)
	return js.UNDEFINED, places_put(d, h, at, {at.node, at.offset + 1})
}

// https://html.spec.whatwg.org/multipage/dynamic-markup-insertion.html#dom-range-createcontextualfragment
@(private)
range_markup :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_range(vm, this) or_return
	s := arg_string(vm, args, 0) or_return
	doc := doc(d)
	host := place_in(d, h, START).node
	for host != 0 && doc.nodes[host].kind != .Element {
		host = doc.nodes[host].parent
	}
	fragment := markup_read(d, host_for(d, host if host != 0 else html.ROOT), s) or_return
	result = js.keep(vm, wrap(d, fragment) or_return)
	for at := fragment; at != 0; at = html.following(doc, at, fragment) {
		js.burn(vm, 1) or_return
		if doc.nodes[at].tag == .Script { // Unlike those of `innerHTML`, these run once they are put into the page.
			fresh_set(d, at)
		}
	}
	return result, true
}

// The rectangles of all that is in a range. https://drafts.csswg.org/cssom-view/#dom-range-getclientrects
@(private = "file")
range_rects :: proc "contextless" (d: ^Dom, h: ^js.Host, list: ^js.Array) -> (around: [4]f32, count: int, ok: bool) {
	vm := &d.vm
	if !look_now(d) {
		return {}, 0, true
	}
	doc := doc(d)
	start, end := place_in(d, h, START), place_in(d, h, END)
	at, stop := nodes_in(d, start, end)
	add :: proc "contextless" (d: ^Dom, list: ^js.Array, r: layout.Rect, around: ^[4]f32, count: ^int) -> bool {
		if count^ == 0 {
			around^ = {r.x, r.y, r.x + r.w, r.y + r.h}
		}
		around^ = {min(around[0], r.x), min(around[1], r.y), max(around[2], r.x + r.w), max(around[3], r.y + r.h)}
		count^ += 1
		if list == nil {
			return true
		}
		temps := d.vm.temps_count
		defer d.vm.temps_count = temps
		return js.array_push(&d.vm, list, rect_value(d, r) or_return)
	}
	for one := at; one != 0 && one != stop; one = html.following(doc, one) {
		js.burn(vm, 1) or_return
		n := &doc.nodes[one]
		if n.kind == .Text {
			from, to := bytes_in(html.text_of(doc, n.text), one, start, end)
			out := 0
			for {
				r := page.text_place(d.view, one, from, to, &out) or_break
				add(d, list, r, &around, &count) or_return
			}
			spend(d, d.view.l.out_count >> 4)
		} else if n.kind == .Element && !html.is_within(doc, end.node, one) {
			if r, has := place_now(d, one); has {
				add(d, list, r, &around, &count) or_return
			}
		}
	}
	return around, count, true
}

@(private)
range_get_rects :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_range(vm, this) or_return
	list := js.array_new(vm)
	(list != nil) or_return
	result = js.keep(vm, js.object_value(list))
	_, _ = range_rects(d, h, list) or_return
	return result, true
}

@(private)
range_get_rect :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_range(vm, this) or_return
	r, count := range_rects(d, h, nil) or_return
	return rect_value(d, {r[0], r[1], r[2] - r[0], r[3] - r[1]}, from_page = count > 0)
}

// -- Selection --

@(private = "file")
S_RANGE     :: 0 // or null
@(private = "file")
S_BACKWARDS :: 1 // it was begun at its end

@(private)
document_get_selection :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	if d.selection == nil {
		d.selection = record_new(d, .Selection, .Selection, &RECORD_CLASS, js.NULL, js.FALSE) or_return
	}
	return js.object_value(d.selection), true
}

// The range that is selected in the page, or nil
@(private)
selection_range :: proc "contextless" (d: ^Dom) -> ^js.Host {
	if d.selection == nil {
		return nil
	}
	range, _ := js.as_host(slot(d.selection, S_RANGE)^)
	if range == nil {
		return nil
	}
	start, end := place_in(d, range, START).node, place_in(d, range, END).node
	return range if start != 0 && end != 0 && is_in_page(d, start) && is_in_page(d, end) else nil
}

// From now on, its start is where it was begun.
@(private)
selection_turn :: proc "contextless" (d: ^Dom) {
	slot(d.selection, S_BACKWARDS)^ = js.FALSE
}

@(private)
selection_all :: proc "contextless" (d: ^Dom) -> bool {
	document_get_selection(&d.vm, js.UNDEFINED, nil) or_return
	id := doc(d).body if doc(d).body != 0 else doc(d).html
	if id == 0 {
		slot(d.selection, S_RANGE)^ = js.NULL
		return true
	}
	return selection_put(d, d.selection, {id, 0}, {id, node_length(d, id)})
}

@(private = "file")
this_selection :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, s, range: ^js.Host, ok: bool) {
	d, s = this_record(vm, this, .Selection) or_return
	range, _ = js.as_host(slot(s, S_RANGE)^)
	if range != nil && !is_in_page(d, place_in(d, range, START).node) {
		range = nil
	}
	return d, s, range, true
}

@(private)
Selection_Get :: enum i32 {
	Anchor, Anchor_Offset, Focus, Focus_Offset, Collapsed, Count, Type, Direction,
}

@(private)
selection_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Selection_Get(js.as_int(vm.callee.data[0]))
	_, s, range := this_selection(vm, this) or_return
	backwards := slot(s, S_BACKWARDS)^ == js.TRUE
	is_empty := range == nil || slot(range, START)^ == slot(range, END)^ && slot(range, START + 1)^ == slot(range, END + 1)^
	switch what {
	case .Anchor, .Focus:
		return slot(range, END if (what == .Focus) != backwards else START)^ if range != nil else js.NULL, true
	case .Anchor_Offset, .Focus_Offset:
		return slot(range, (END if (what == .Focus_Offset) != backwards else START) + 1)^ if range != nil else js.int_value(0), true
	case .Collapsed: return js.bool_value(is_empty), true
	case .Count:     return js.int_value(1 if range != nil else 0), true
	case .Type:      return text_value(vm, "None" if range == nil else "Caret" if is_empty else "Range")
	case .Direction: return text_value(vm, "none" if is_empty else "backward" if backwards else "forward")
	}
	return
}

@(private = "file")
selection_put :: proc "contextless" (d: ^Dom, s: ^js.Host, anchor, focus: Spot) -> bool {
	backwards := places_compare(d, focus, anchor) < 0
	start, end := focus if backwards else anchor, anchor if backwards else focus
	made := range_make(d, proto_of(d, .Range) or_return, start, end) or_return
	slot(s, S_RANGE)^, slot(s, S_BACKWARDS)^ = js.object_value(made), js.bool_value(backwards)
	return true
}

@(private)
selection_get_range :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, _, range := this_selection(vm, this) or_return
	index := arg_count(vm, args, 0) or_return
	if range == nil || index != 0 {
		return js.UNDEFINED, throw_dom(d, .Index_Size, "There is no such range")
	}
	return js.object_value(range), true
}

@(private = "file")
arg_range :: proc "contextless" (vm: ^VM, args: []Value) -> (h: ^js.Host, ok: bool) {
	need(vm, args, 1) or_return
	is_host: bool
	h, is_host = js.as_host(args[0])
	return h, is_host && what_of(h) == .Range && slot(h, STATIC)^ == js.FALSE || js.throw_type(vm, "Argument 1 is not a Range")
}

@(private)
selection_add_range :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, s, range := this_selection(vm, this) or_return
	h := arg_range(vm, args) or_return
	if range == nil && is_in_page(d, place_in(d, h, START).node) {
		slot(s, S_RANGE)^, slot(s, S_BACKWARDS)^ = args[0], js.FALSE
	}
	return js.UNDEFINED, true
}

@(private)
selection_remove_range :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, s, range := this_selection(vm, this) or_return
	if h := arg_range(vm, args) or_return; h != range {
		return js.UNDEFINED, throw_dom(d, .Not_Found, "This range is not selected")
	}
	slot(s, S_RANGE)^ = js.NULL
	return js.UNDEFINED, true
}

@(private)
selection_clear :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, s, _ := this_selection(vm, this) or_return
	slot(s, S_RANGE)^ = js.NULL
	return js.UNDEFINED, true
}

@(private)
selection_collapse :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, s, _ := this_selection(vm, this) or_return
	if js.is_nullish(args[0]) {
		slot(s, S_RANGE)^ = js.NULL
		return js.UNDEFINED, true
	}
	p := Spot{arg_node(vm, args, 0) or_return, arg_count(vm, args, 1) or_return if len(args) > 1 else 0}
	place_check_in(d, p) or_return
	return js.UNDEFINED, !is_in_page(d, p.node) || selection_put(d, s, p, p)
}

@(private = "file")
selection_collapse_to :: proc "contextless" (vm: ^VM, this: Value, which: int) -> (result: Value, ok: bool) {
	d, s, range := this_selection(vm, this) or_return
	if range == nil {
		return js.UNDEFINED, throw_dom(d, .Invalid_State, "Nothing is selected")
	}
	p := place_in(d, range, which)
	return js.UNDEFINED, selection_put(d, s, p, p)
}

@(private)
selection_to_start :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return selection_collapse_to(vm, this, START)}
@(private)
selection_to_end :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return selection_collapse_to(vm, this, END)}

// https://w3c.github.io/selection-api/#dom-selection-extend
@(private)
selection_extend :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, s, range := this_selection(vm, this) or_return
	p := Spot{arg_node(vm, args, 0) or_return, arg_count(vm, args, 1) or_return if len(args) > 1 else 0}
	if !is_in_page(d, p.node) {
		return js.UNDEFINED, true
	}
	if range == nil {
		return js.UNDEFINED, throw_dom(d, .Invalid_State, "Nothing is selected")
	}
	place_check_in(d, p) or_return
	anchor := place_in(d, range, END if slot(s, S_BACKWARDS)^ == js.TRUE else START)
	if top_of(d, anchor.node) != top_of(d, p.node) {
		anchor = p
	}
	return js.UNDEFINED, selection_put(d, s, anchor, p)
}

@(private)
selection_set_both :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 4) or_return
	d, s, _ := this_selection(vm, this) or_return
	a := arg_place(d, args[:2]) or_return
	b := arg_place(d, args[2:]) or_return
	if !is_in_page(d, a.node) || top_of(d, a.node) != top_of(d, b.node) {
		return js.UNDEFINED, true
	}
	return js.UNDEFINED, selection_put(d, s, a, b)
}

@(private)
selection_select_all :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, s, _ := this_selection(vm, this) or_return
	id := arg_node(vm, args, 0) or_return
	place_check_in(d, {id, 0}) or_return
	count := 0
	for at := doc(d).nodes[id].first; at != 0; at = doc(d).nodes[at].next {
		count += 1
	}
	spend(d, count)
	return js.UNDEFINED, !is_in_page(d, id) || selection_put(d, s, {id, 0}, {id, count})
}

@(private)
selection_delete :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _, range := this_selection(vm, this) or_return
	if range != nil {
		_ = contents_take(d, range, .Delete) or_return
	}
	return js.UNDEFINED, true
}

// https://w3c.github.io/selection-api/#dom-selection-containsnode
@(private)
selection_contains :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, _, range := this_selection(vm, this) or_return
	id := arg_node(vm, args, 0) or_return
	if range == nil || !touches(d, range, id) {
		return js.FALSE, true
	}
	if js.to_boolean(js.arg(args, 1)) || doc(d).nodes[id].parent == 0 {
		return js.TRUE, true
	}
	at := place_beside_node(d, id, false)
	return js.bool_value(places_compare(d, at, place_in(d, range, START)) >= 0 && places_compare(d, {at.node, at.offset + 1}, place_in(d, range, END)) <= 0), true
}

@(private)
selection_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _, range := this_selection(vm, this) or_return
	if range == nil {
		return text_value(vm, "")
	}
	return text_between(d, place_in(d, range, START), place_in(d, range, END))
}

// -- NodeIterator -- https://dom.spec.whatwg.org/#interface-nodeiterator
// It has the slots of a TreeWalker, and behind them whether it stands in front of its node.

@(private = "file")
I_NODE   :: 3
@(private = "file")
I_BEFORE :: 5

@(private)
document_create_iterator :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_document(vm, this) or_return
	show, filter := walker_wants(vm, args) or_return
	h := record_new(d, .Node_Iterator, .Walker, &RECORD_CLASS, args[0], show, filter, args[0], js.FALSE, js.TRUE) or_return
	return js.object_value(h), live_add(d, h)
}

@(private = "file")
this_iterator :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, h: ^js.Host, ok: bool) {
	d, h = this_record(vm, this, .Walker) or_return
	return d, h, (^js.Array)(h.user_data).count > I_BEFORE || js.throw_type(vm, "Illegal invocation")
}

@(private)
iterator_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := js.as_int(vm.callee.data[0])
	_, h := this_iterator(vm, this) or_return
	if what == 1 {
		return js.number_value(f64(u32(js.as_int(slot(h, 1)^)))), true
	}
	return slot(h, int(what))^, true
}

// https://dom.spec.whatwg.org/#concept-nodeiterator-traverse
@(private = "file")
iterator_go :: proc "contextless" (vm: ^VM, this: Value, back: bool) -> (result: Value, ok: bool) {
	d, h := this_iterator(vm, this) or_return
	root, _ := node_in(d, slot(h, 0)^)
	at, _ := node_in(d, slot(h, I_NODE)^)
	before := slot(h, I_BEFORE)^ == js.TRUE
	held := js.array_of(vm, js.NULL)
	(held != nil) or_return
	doc := doc(d)
	for {
		if before == back {
			next := html.following(doc, at, root)
			if back {
				next = 0
				if at != root {
					next = doc.nodes[at].before
					if next == 0 {
						next = doc.nodes[at].parent
					} else {
						for doc.nodes[next].last != 0 {
							next = doc.nodes[next].last
							spend(d, 1)
						}
					}
				}
			}
			if next == 0 {
				return js.NULL, true
			}
			at = next
		} else {
			before = back
		}
		if (walker_ask(d, h, held, at) or_return) == 1 {
			break
		}
		if doc.nodes[at].kind == .Free || !html.is_within(doc, at, root) { // the filter took it out
			return js.NULL, true
		}
	}
	result = wrap(d, at) or_return
	slot(h, I_NODE)^, slot(h, I_BEFORE)^ = result, js.bool_value(before)
	return result, true
}

@(private)
iterator_next :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return iterator_go(vm, this, false)}
@(private)
iterator_back :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return iterator_go(vm, this, true)}
@(private)
iterator_detach :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	this_iterator(vm, this) or_return
	return js.UNDEFINED, true // It does nothing: https://dom.spec.whatwg.org/#dom-nodeiterator-detach
}

// https://dom.spec.whatwg.org/#nodeiterator-pre-removing-steps
@(private = "file")
iterator_removing :: proc "contextless" (d: ^Dom, h: ^js.Host, id: Id) {
	doc := doc(d)
	root, _ := node_in(d, slot(h, 0)^)
	at, _ := node_in(d, slot(h, I_NODE)^)
	if root == 0 || at == 0 || id == root || !html.is_within(doc, id, root) || !html.is_within(doc, at, id) {
		return
	}
	to: Id
	if slot(h, I_BEFORE)^ == js.TRUE {
		for up := id; up != root && up != 0 && to == 0; up = doc.nodes[up].parent {
			to = doc.nodes[up].next
		}
		if to == 0 {
			slot(h, I_BEFORE)^ = js.FALSE
		}
	}
	if to == 0 {
		to = doc.nodes[id].parent
		for one := doc.nodes[id].before; one != 0; one = doc.nodes[one].last {
			to = one
		}
	}
	if v, ok := wrap(d, to); ok {
		slot(h, I_NODE)^ = v
	}
}
