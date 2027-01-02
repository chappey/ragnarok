#+vet !unused-procedures
package dom

import "lib:net/url"
import "lib:web/html"
import "lib:web/js"
import "lib:web/page"

// The tree, and changes to it. https://dom.spec.whatwg.org/#nodes

// Our choice: how deep a script can put nodes into each other. A page can only go as far as well.
DEPTH_MOST :: html.DEPTH_MOST

// https://dom.spec.whatwg.org/#dom-node-nodetype
@(private, rodata)
NODE_TYPES := [html.Kind]i32{.Document = 9, .Element = 1, .Text = 3, .Comment = 8, .Doctype = 10, .Instruction = 7, .Fragment = 11, .Free = 0}

@(private)
node_type :: proc "contextless" (n: ^html.Node) -> i32 {
	return 4 if .Cdata in n.marks else NODE_TYPES[n.kind]
}

@(private)
is_in_page :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	at := id
	for at != 0 {
		top := top_of(d, at)
		if top == html.ROOT {
			return true
		}
		at = html.host_of(doc(d), top)
	}
	return false
}

@(private)
top_of :: proc "contextless" (d: ^Dom, id: Id) -> Id {
	doc := doc(d)
	at := id
	for doc.nodes[at].parent != 0 {
		at = doc.nodes[at].parent
		spend(d, 1)
	}
	return at
}

// The next element beside a node, or the one before it
@(private)
element_beside :: proc "contextless" (d: ^Dom, id: Id, back := false) -> Id {
	doc := doc(d)
	at := id
	for at != 0 && (at == id || doc.nodes[at].kind != .Element) {
		at = doc.nodes[at].before if back else doc.nodes[at].next
		spend(d, 1)
	}
	return at
}

@(private)
element_first :: proc "contextless" (d: ^Dom, up: Id, back := false) -> Id {
	doc := doc(d)
	at := doc.nodes[up].last if back else doc.nodes[up].first
	return at if at == 0 || doc.nodes[at].kind == .Element else element_beside(d, at, back)
}

// -- Changing it --

// What is in a node that goes somewhere else
@(private)
Load :: struct {
	height:    int, // with what is in a <template>, whose content is one step as well
	has_picture: bool, // or a <link>: what `pictures_tell` looks at
	has_frame: bool,
	has_track: bool,
	has_sheet, has_slot: bool, // not in one of its shadow trees
	has_shadow: bool,
}

@(private)
load_of :: proc "contextless" (d: ^Dom, top: Id) -> (l: Load) {
	doc := doc(d)
	depth, apart, shaded := 1, 0, 0 // and in how many <template>s and shadow trees it is
	for at := top; at != 0; {
		n := &doc.nodes[at]
		spend(d, 1)
		l.height = max(l.height, depth)
		l.has_sheet |= n.kind == .Element && (n.tag == .Style || n.tag == .Link) && apart == 0 && shaded == 0
		l.has_picture |= n.kind == .Element && (n.tag == .Img || n.tag == .Source || n.tag == .Link) && apart == 0
		l.has_track |= n.kind == .Element && n.tag == .Track && apart == 0
		l.has_slot |= html.is_slot(n) && apart == 0 && shaded == 0
		l.has_frame |= is_frame(n) && apart == 0
		if inner := html.inner(doc, at); inner != at {
			l.has_shadow |= n.shadow != 0 && apart == 0
			apart += int(n.shadow == 0)
			shaded += int(n.shadow != 0)
			at = inner
			depth += 1
			continue
		}
		if n.first != 0 {
			at = n.first
			depth += 1
			continue
		}
		for {
			if at == top {
				return
			}
			if next := doc.nodes[at].next; next != 0 {
				at = next
				break
			}
			is_content := doc.nodes[at].kind == .Fragment
			at = above(doc, at)
			depth -= 1
			if !is_content {
				continue
			}
			apart -= int(doc.nodes[at].shadow == 0)
			shaded -= int(doc.nodes[at].shadow != 0)
			if first := doc.nodes[at].first; first != 0 { // a <template> can have children of its own as well
				at = first
				depth += 1
				break
			}
		}
	}
	return
}

@(private)
depth_of :: proc "contextless" (d: ^Dom, id: Id) -> (depth: int) {
	for at := id; at != 0; at = above(doc(d), at) {
		depth += 1
	}
	spend(d, depth)
	return
}

// Whether a node can go into another one, in front of `next`, or in place of `old`: then the rules for a Document do not count
// that. Throws if not. https://dom.spec.whatwg.org/#concept-node-ensure-pre-insertion-validity
@(private)
place_check :: proc "contextless" (d: ^Dom, id, parent, next: Id, old := Id(0)) -> bool {
	doc := doc(d)
	n, up := &doc.nodes[id], &doc.nodes[parent]
	if up.kind != .Document && up.kind != .Fragment && up.kind != .Element {
		return throw_dom(d, .Hierarchy_Request, "This node cannot have children")
	}
	if html.is_within(doc, parent, id) {
		return throw_dom(d, .Hierarchy_Request, "The new child contains the parent")
	}
	if before := old if old != 0 else next; before != 0 && doc.nodes[before].parent != parent {
		return throw_dom(d, .Not_Found, "The reference is not a child of this node")
	}
	if n.kind == .Document {
		return throw_dom(d, .Hierarchy_Request, "This node cannot be a child")
	}
	if (n.kind == .Text && up.kind == .Document) || (n.kind == .Doctype && up.kind != .Document) {
		return throw_dom(d, .Hierarchy_Request, "This node cannot be here")
	}
	if up.kind == .Document {
		elements, others, doctypes := 0, 0, 0
		count :: proc "contextless" (n: ^html.Node, elements, others, doctypes: ^int) {
			#partial switch n.kind {
			case .Element: elements^ += 1
			case .Text:    others^ += 1
			case .Doctype: doctypes^ += 1
			}
		}
		if n.kind == .Fragment {
			for at := n.first; at != 0; at = doc.nodes[at].next {
				spend(d, 1)
				count(&doc.nodes[at], &elements, &others, &doctypes)
			}
		} else {
			count(n, &elements, &others, &doctypes)
		}
		had_element, had_doctype, is_past := false, false, false
		for at := up.first; at != 0; at = doc.nodes[at].next {
			spend(d, 1)
			is_past |= at == next || at == old
			if at == old {
				continue
			}
			kind := doc.nodes[at].kind
			had_element |= kind == .Element
			had_doctype |= kind == .Doctype
			if kind == .Doctype && is_past && elements > 0 || kind == .Element && !is_past && doctypes > 0 {
				return throw_dom(d, .Hierarchy_Request, "The document type comes before the element")
			}
		}
		if next == 0 && old == 0 && doctypes > 0 && had_element {
			return throw_dom(d, .Hierarchy_Request, "The document type comes before the element")
		}
		if others > 0 || elements > 1 || elements > 0 && had_element || doctypes > 0 && had_doctype {
			return throw_dom(d, .Hierarchy_Request, "A document has one element")
		}
	}
	if depth_of(d, parent) + load_of(d, id).height > DEPTH_MOST {
		return throw_dom(d, .Hierarchy_Request, "The page is too deep")
	}
	return js.burn(&d.vm, 1)
}

// Takes a node out of where it is. Without `notes`, the caller tells those who look at it.
@(private)
take_out :: proc "contextless" (d: ^Dom, id: Id, notes := true) {
	doc := doc(d)
	up := doc.nodes[id].parent
	if up == 0 {
		return
	}
	was_there := is_in_page(d, up)
	if notes {
		change_note(d, {kind = .Children, target = up, removed = {id, id}, before = doc.nodes[id].before, next = doc.nodes[id].next})
	}
	take_one(d, id, up, was_there)
	roots_find(d, up, was_there)
}

// The same for one of many out of the same node. `roots_find` is for the end.
@(private)
take_one :: proc "contextless" (d: ^Dom, id, up: Id, was_there: bool) {
	slot := doc(d).nodes[id].slot
	defer if doc(d).has_shadows {
		if slot != 0 {
			slot_changed(d, slot, false)
		}
		slots_look(d, id, up)
	}
	lives_removing(d, id)
	if d.popover_count > 0 {
		popovers_leave(d, id)
	}
	was_elsewhere := !was_there && customs_roam(d) && is_connected(d, up)
	owner_set(d, id, html.ROOT if was_there else owner_of(d, up))
	player_child_leaves(d, id, up)
	html.unlink(doc(d), id)
	track_left(d, id, up)
	if d.frame_count > 0 {
		frames_leave(d, id)
	}
	spend(d, 1)
	d.version += 1
	if was_elsewhere {
		customs_note(d, id, .Disconnected)
	} else if !was_there && d.has_fields {
		customs_note(d, id, .Field)
	}
	if was_there {
		customs_note(d, id, .Disconnected)
		if load := load_of(d, id); load.has_sheet || load.has_shadow {
			if load.has_sheet {
				sheet_moved(d, up)
			}
			sheets_forget_gone(d)
		}
		work := d.view.c.work
		page.node_removed(d.view, id, up)
		transitions_lose(d, id)
		spend(d, d.view.c.work - work)
	} else if d.frame_count > 0 && d.sheet_list != js.UNDEFINED && load_of(d, id).has_sheet {
		sheets_forget_gone(d)
	}
	if n := &doc(d).nodes[up]; n.kind == .Element && n.tag == .Style {
		style_changed(d, up)
	}
}

// What came to or left `up` may have slots of the shadow tree that this is in.
@(private)
slots_look :: proc "contextless" (d: ^Dom, id, up: Id) {
	if host := html.host_of(doc(d), top_of(d, up)); host != 0 && load_of(d, id).has_slot {
		slots_again(d, host)
	}
}

// Finds <html>, <head> and <body> again after a change to what is in `up`.
@(private)
roots_find :: proc "contextless" (d: ^Dom, up: Id, is_there: bool) {
	if is_there && (up == html.ROOT || up == doc(d).html) {
		spend(d, html.roots_find(doc(d)))
	}
}

// Puts a node, or all that is in a fragment, where `place_check` said that it can go. No script runs in this: the scripts
// among them are for `scripts_start`. Without `notes`, the caller tells those who look at `parent`, but not those who look at
// where the node was. https://dom.spec.whatwg.org/#concept-node-insert
@(private)
put_in :: proc "contextless" (d: ^Dom, id, parent, next: Id, notes := true) {
	doc := doc(d)
	one :: proc "contextless" (d: ^Dom, id, parent, next: Id, is_there: bool) {
		roams := customs_roam(d)
		from := owner_of(d, id) if roams else html.ROOT
		looked := doc(d).work
		html.link(doc(d), id, parent, next)
		spend(d, 1 + doc(d).work - looked)
		lives_added(d, id)
		player_source_came(d, id)
		track_came(d, id)
		if roams {
			customs_adopted(d, id, from, owner_of(d, parent))
		}
		defer if doc(d).has_shadows {
			if slot := doc(d).nodes[id].slot; slot != 0 {
				slot_changed(d, slot, doc(d).nodes[slot].content == id && html.flat_next(doc(d), id) == 0)
			}
			slots_look(d, id, parent)
		}
		if is_there {
			load := load_of(d, id)
			d.trees_due |= load.has_shadow
			if load.has_sheet {
				sheet_moved(d, parent)
				styles_placed(d, id)
			}
			if load.has_picture {
				d.pictures_due = true
				pictures_placed(d, id)
			}
			d.frames_due |= load.has_frame
			if load.has_track {
				tracks_placed(d, id)
			}
			work := d.view.c.work
			page.node_added(d.view, id)
			spend(d, d.view.c.work - work)
			customs_note(d, id, .Connected)
		} else {
			if roams && is_connected(d, parent) {
				customs_note(d, id, .Connected, upgrades = false)
			} else if d.has_fields {
				customs_note(d, id, .Field)
			}
			if d.frame_count > 0 && !d.frames_due {
				d.frames_due = load_of(d, id).has_frame
			}
			sheet_link_note(d, id)
		}
		if d.has_groups {
			details_placed(d, id)
		}
	}
	is_there := is_in_page(d, parent)
	d.version += 1
	last := doc.nodes[parent].last if next == 0 else doc.nodes[next].before
	defer {
		first := doc.nodes[parent].first if last == 0 else doc.nodes[last].next
		if notes && first != next {
			change_note(d, {
				kind = .Children, target = parent, added = {first, doc.nodes[parent].last if next == 0 else doc.nodes[next].before}, before = last, next = next,
			})
		}
	}
	if doc.nodes[id].kind == .Fragment {
		is_shadow, was_there := html.host_of(doc, id) != 0, is_in_page(d, id)
		if n := doc.nodes[id]; n.first != 0 {
			change_note(d, {kind = .Children, target = id, removed = {n.first, n.last}})
		}
		for doc.nodes[id].first != 0 {
			first := doc.nodes[id].first
			if is_shadow {
				take_one(d, first, id, was_there)
			}
			one(d, first, parent, next, is_there)
		}
	} else {
		take_out(d, id)
		last = doc.nodes[parent].last if next == 0 else doc.nodes[next].before // which it may have been itself
		one(d, id, parent, next, is_there)
	}
	roots_find(d, parent, is_there)
	if up := &doc.nodes[parent]; up.kind == .Element && up.tag == .Style {
		style_changed(d, parent)
	}
}

// https://dom.spec.whatwg.org/#concept-node-pre-insert
@(private)
insert :: proc "contextless" (d: ^Dom, id, parent, next: Id) -> bool {
	place_check(d, id, parent, next) or_return
	first, last := id, id
	if n := &doc(d).nodes[id]; n.kind == .Fragment {
		first, last = n.first, n.last
	}
	put_in(d, id, parent, doc(d).nodes[id].next if next == id else next)
	return scripts_start(d, first, last)
}

// https://dom.spec.whatwg.org/#concept-node-replace-all
@(private)
replace_all :: proc "contextless" (d: ^Dom, up, by: Id) -> bool {
	doc := doc(d)
	was_there := is_in_page(d, up)
	taken: ^js.Array
	if n := doc.nodes[up]; n.first != 0 && d.is_watched {
		was, listed := d.is_changing, false
		d.is_changing = true // nothing holds `by` yet
		taken, listed = nodes_listed(d, {n.first, n.last})
		d.is_changing = was
		listed or_return
	}
	for doc.nodes[up].first != 0 {
		take_one(d, doc.nodes[up].first, up, was_there)
	}
	roots_find(d, up, was_there)
	first, last := by, by
	if by != 0 {
		if n := &doc.nodes[by]; n.kind == .Fragment {
			first, last = n.first, n.last
		}
		put_in(d, by, up, 0, notes = false)
	}
	if first != 0 || taken != nil {
		change_note(d, {kind = .Children, target = up, added = {first, last}, taken = taken})
	}
	return scripts_start(d, first, last)
}

@(private)
text_make :: proc "contextless" (d: ^Dom, text: string, kind := html.Kind.Text) -> (id: Id, ok: bool) {
	for again in 0 ..< 2 {
		if id = html.text_new(doc(d), text, kind); id != 0 {
			return id, true
		}
		if again == 0 {
			room_make(d)
		}
	}
	return 0, no_room(d)
}

// `taken` is what the texts take of the end of the page.
@(private)
pair_make :: proc "contextless" (d: ^Dom, kind: html.Kind, text, first, second: string, taken := 0) -> (id: Id, ok: bool) {
	for again in 0 ..< 2 {
		all := tail_close(d, taken)
		id = html.pair_new(doc(d), kind, text, first, second)
		tail_open(d, all)
		if id != 0 {
			return id, true
		}
		if again == 0 {
			room_make(d)
		}
	}
	return 0, no_room(d)
}

@(private)
element_make :: proc "contextless" (d: ^Dom, name: string, space := html.Space.None) -> (id: Id, ok: bool) {
	for again in 0 ..< 2 {
		if id = html.element_new(doc(d), name, space); id != 0 {
			if doc(d).nodes[id].tag == .Script {
				fresh_set(d, id)
			}
			return id, true
		}
		if again == 0 {
			room_make(d)
		}
	}
	return 0, no_room(d)
}

@(private)
fragment_make :: proc "contextless" (d: ^Dom) -> (id: Id, ok: bool) {
	for again in 0 ..< 2 {
		if id = html.fragment_new(doc(d)); id != 0 {
			return id, true
		}
		if again == 0 {
			room_make(d)
		}
	}
	return 0, no_room(d)
}

@(private)
clone_make :: proc "contextless" (d: ^Dom, id: Id, deep: bool) -> (made: Id, ok: bool) {
	doc := doc(d)
	if deep || doc.nodes[id].shadow != 0 {
		load_of(d, id) // for what it costs
		js.burn(&d.vm, 1) or_return
	}
	for again in 0 ..< 2 {
		if made = html.clone(doc, id, deep); made != 0 {
			break
		}
		if again == 0 {
			room_make(d)
		}
	}
	if made == 0 {
		return 0, no_room(d)
	}
	if doc.nodes[made].kind != .Document {
		owner_set(d, made, owner_of(d, id))
	}
	if d.fresh_count > 0 {
		to := made
		for at := id; at != 0 && to != 0; {
			spend(d, 1)
			if bit(d.fresh[:], at) {
				fresh_set(d, to)
			}
			has_copy := doc.nodes[to].shadow != 0
			if !deep && !has_copy && at == id {
				break
			}
			at, to = following_deep(doc, at, id, doc.nodes[at].shadow != 0 && !has_copy), following_deep(doc, to, made)
		}
	}
	return made, true
}

// All text in a node, or only what stands right in it: https://dom.spec.whatwg.org/#concept-child-text-content
// https://dom.spec.whatwg.org/#concept-descendant-text-content
@(private)
text_in :: proc "contextless" (d: ^Dom, top: Id, only_own := false) -> (v: Value, ok: bool) {
	doc := doc(d)
	size, only, count := 0, Id(0), 0
	for at := html.following(doc, top, top); at != 0; at = html.following(doc, at, top, only_own) {
		spend(d, 2) // as it is done twice
		if n := &doc.nodes[at]; n.kind == .Text {
			size += int(n.text.count)
			only = at
			count += 1
		}
	}
	js.burn(&d.vm, size / 16) or_return
	if count == 1 {
		return text_value(&d.vm, html.text_of(doc, doc.nodes[only].text))
	}
	if doc.used + size > len(doc.bytes) {
		room_make(d)
		if doc.used + size > len(doc.bytes) {
			return js.UNDEFINED, no_room(d)
		}
	}
	at_byte := doc.used
	for at := html.following(doc, top, top); at != 0; at = html.following(doc, at, top, only_own) {
		if n := &doc.nodes[at]; n.kind == .Text {
			at_byte += copy(doc.bytes[at_byte:], html.text_of(doc, n.text))
		}
	}
	return text_value(&d.vm, string(doc.bytes[doc.used:at_byte]))
}

@(private)
has_data :: proc "contextless" (n: ^html.Node) -> bool {
	return n.kind == .Text || n.kind == .Comment || n.kind == .Instruction
}

@(private)
data_set :: proc "contextless" (d: ^Dom, id: Id, text: string, is_part := false) -> bool {
	doc := doc(d)
	if d.live_count > 0 && !is_part {
		lives_edited(d, id, 0, units_in(html.text_of(doc, doc.nodes[id].text)), units_in(text))
	}
	change_note(d, {kind = .Data, target = id, old = html.text_of(doc, doc.nodes[id].text), has_old = true})
	if !html.text_set(doc, id, text) {
		room_make(d)
		if !html.text_set(doc, id, text) {
			return no_room(d)
		}
	}
	d.version += 1
	if up := doc.nodes[id].parent; doc.nodes[id].kind == .Text && up != 0 {
		if is_in_page(d, up) {
			page.text_changed(d.view, up)
		}
		if doc.nodes[up].tag == .Style {
			style_changed(d, up)
		}
	}
	return true
}

// The nodes that a script gave to `append` and such, as one. A text becomes a node.
// https://dom.spec.whatwg.org/#convert-nodes-into-a-node
@(private)
nodes_join :: proc "contextless" (d: ^Dom, args: []Value) -> (id: Id, ok: bool) {
	vm := &d.vm
	list := js.array_of(vm, ..args) // as `to_string` can run a script
	(list != nil) or_return
	temps := vm.temps_count
	for v, i in args {
		if _, is_node := node_in(d, v); !is_node {
			s := js.to_string(vm, v) or_return
			list.items[i] = js.string_value(s)
			vm.temps_count = temps
		}
	}
	one :: proc "contextless" (d: ^Dom, v: Value) -> (id: Id, ok: bool) {
		if id, ok = node_in(d, v); ok {
			return
		}
		taken := 0
		return text_make(d, text_take(d, js.as_string(v), &taken) or_return)
	}
	if len(args) == 1 {
		return one(d, list.items[0])
	}
	fragment := fragment_make(d) or_return
	wrap(d, fragment) or_return // which keeps it
	for i in 0 ..< len(args) {
		each := one(d, list.items[i]) or_return
		place_check(d, each, fragment, 0) or_return
		put_in(d, each, fragment, 0)
	}
	return fragment, true
}

// -- Node --

@(private)
Node_Get :: enum i32 {
	Type, Name, Value, Text, Base, Is_Connected, Owner, Parent, Parent_Element, First, Last, Before, Next, Kids,
	Children, First_Element, Last_Element, Element_Count, Before_Element, Next_Element,
}

@(private)
node_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Node_Get(js.as_int(vm.callee.data[0]))
	if h, is_host := js.as_host(this); is_host && what_of(h) == .Attr { // which has no children, and is in no tree
		d := of(vm)
		#partial switch what {
		case .Owner: return wrap(d, attr_document(d, h))
		case .Base:
			buffer: [url.BYTES_MOST]u8
			return text_value(vm, base_of(d, buffer[:], attr_document(d, h)))
		case .Is_Connected:
			room: Key_Buffer
			element, _ := attr_owner(d, h, &room)
			return js.bool_value(element != 0 && is_connected(d, element)), true
		case .Parent, .Parent_Element, .First, .Last, .Before, .Next: return js.NULL, true
		}
	}
	d, id := this_node(vm, this) or_return
	doc := doc(d)
	n := &doc.nodes[id]
	to: Id
	switch what {
	case .Type: return js.int_value(node_type(n)), true
	case .Name:
		switch n.kind {
		case .Element:  return tag_name(d, id)
		case .Text:     return text_value(vm, "#cdata-section" if .Cdata in n.marks else "#text")
		case .Comment:  return text_value(vm, "#comment")
		case .Document: return text_value(vm, "#document")
		case .Fragment: return text_value(vm, "#document-fragment")
		case .Doctype:  return text_value(vm, html.text_of(doc, n.text))
		case .Instruction:
			target, _ := html.pair_of(doc, id)
			return text_value(vm, target)
		case .Free:
		}
		return
	case .Value, .Text:
		if has_data(n) {
			return text_value(vm, html.text_of(doc, n.text))
		}
		if what == .Text && (n.kind == .Element || n.kind == .Fragment) {
			return text_in(d, id)
		}
		return js.NULL, true
	case .Base:
		buffer: [url.BYTES_MOST]u8
		return text_value(vm, base_of(d, buffer[:], owner_of(d, id)))
	case .Is_Connected:   return js.bool_value(is_connected(d, id)), true
	case .Owner:
		if n.kind == .Document {
			return js.NULL, true
		}
		is_content: bool
		if to, is_content = owner_around(d, id); is_content {
			to = inert_of(d, to) or_return
		}
	case .Parent:         to = n.parent
	case .Parent_Element: to = n.parent if doc.nodes[n.parent].kind == .Element else 0
	case .First:          to = n.first
	case .Last:           to = n.last
	case .Before:         to = n.before
	case .Next:           to = n.next
	case .Kids:           return list_of(d, this, .Kids)
	case .Children:       return list_of(d, this, .Children)
	case .First_Element:  to = element_first(d, id)
	case .Last_Element:   to = element_first(d, id, true)
	case .Before_Element: to = element_beside(d, id, true)
	case .Next_Element:   to = element_beside(d, id)
	case .Element_Count:
		count := i32(0)
		for at := element_first(d, id); at != 0; at = element_beside(d, at) {
			count += 1
		}
		return js.int_value(count), js.burn(vm, int(count))
	}
	return wrap(d, to)
}

@(private)
node_value_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Node_Get(js.as_int(vm.callee.data[0]))
	d, id := this_node(vm, this) or_return
	v := js.arg(args, 0)
	s: ^js.String
	if v != js.NULL {
		s = js.to_string(vm, v) or_return
	}
	taken := 0
	text := text_take(d, s, &taken) or_return if s != nil else ""
	n := &doc(d).nodes[id]
	if has_data(n) {
		return js.UNDEFINED, data_set(d, id, text)
	}
	if what == .Text && (n.kind == .Element || n.kind == .Fragment) {
		made := text_make(d, text) or_return if text != "" else 0
		return js.UNDEFINED, replace_all(d, id, made)
	}
	return js.UNDEFINED, true
}

@(private)
node_insert_before :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, up := this_node(vm, this) or_return
	id := arg_node(vm, args, 0) or_return
	next := arg_node_or_null(vm, args, 1) or_return
	return args[0], insert(d, id, up, next)
}

@(private)
node_append_child :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, up := this_node(vm, this) or_return
	id := arg_node(vm, args, 0) or_return
	return args[0], insert(d, id, up, 0)
}

// https://dom.spec.whatwg.org/#concept-node-replace
@(private)
node_replace_child :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, up := this_node(vm, this) or_return
	id := arg_node(vm, args, 0) or_return
	old := arg_node(vm, args, 1) or_return
	return args[1], replace(d, id, up, old)
}

@(private)
replace :: proc "contextless" (d: ^Dom, id, up, old: Id) -> bool {
	place_check(d, id, up, 0, old) or_return
	return swap(d, id, up, old)
}

// `replace` for what can go there. Who looks at `up` hears once of both, but before that of a node that leaves its own place.
@(private)
swap :: proc "contextless" (d: ^Dom, id, up, old: Id) -> bool {
	doc := doc(d)
	taken: ^js.Array
	if d.is_watched && old != id {
		taken = nodes_listed(d, {old, old}) or_return
	}
	before, next := doc.nodes[old].before, doc.nodes[old].next
	if next == id {
		next = doc.nodes[id].next
	}
	first, last := id, id
	if n := &doc.nodes[id]; n.kind == .Fragment {
		first, last = n.first, n.last
	}
	take_out(d, id)
	take_out(d, old, notes = false) // which is out already if it is `id`
	put_in(d, id, up, next, notes = false)
	change_note(d, {kind = .Children, target = up, added = {first, last}, taken = taken, before = before, next = next})
	return scripts_start(d, first, last)
}

@(private)
node_remove_child :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, up := this_node(vm, this) or_return
	id := arg_node(vm, args, 0) or_return
	if doc(d).nodes[id].parent != up {
		return js.UNDEFINED, throw_dom(d, .Not_Found, "The node to be removed is not a child of this node")
	}
	take_out(d, id)
	return args[0], true
}

@(private)
node_has_child_nodes :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_node(vm, this) or_return
	return js.bool_value(doc(d).nodes[id].first != 0), true
}

@(private)
node_clone :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if h, is_attr := attr_in(this); is_attr {
		return attr_clone(of(vm), h, attr_document(of(vm), h))
	}
	d, id := this_node(vm, this) or_return
	if doc(d).nodes[id].kind == .Document {
		return document_clone(d, id, js.to_boolean(js.arg(args, 0)))
	}
	if html.host_of(doc(d), id) != 0 {
		return js.UNDEFINED, throw_dom(d, .Not_Supported, "A shadow tree cannot be copied")
	}
	top := top_of(d, id)
	made := clone_make(d, id, js.to_boolean(js.arg(args, 0))) or_return
	if above(doc(d), top) == 0 { // and not in a <template>, whose elements wait until they are put into the page
		customs_note(d, made, .Upgrade)
	}
	return wrap(d, made)
}

@(private)
node_get_root :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_node(vm, this) or_return
	composed := false
	if options := js.arg(args, 0); js.is_object(options) {
		composed = js.to_boolean(option_get(vm, options, "composed") or_return)
	}
	top := top_of(d, id)
	for composed && html.host_of(doc(d), top) != 0 {
		top = top_of(d, html.host_of(doc(d), top))
	}
	return wrap(d, top)
}

@(private)
node_contains :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, id := this_node(vm, this) or_return
	other := arg_node_or_null(vm, args, 0) or_return
	for at := other; at != 0; at = doc(d).nodes[at].parent {
		spend(d, 1)
		if at == id {
			return js.TRUE, true
		}
	}
	return js.FALSE, true
}

@(private)
node_is_same :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	_, is_attr := attr_in(this)
	id: Id
	if !is_attr {
		_, id = this_node(vm, this) or_return
	}
	if _, other_is := attr_in(args[0]); other_is {
		return js.bool_value(this == args[0]), true
	}
	other := arg_node_or_null(vm, args, 0) or_return
	return js.bool_value(!is_attr && id == other), true
}

// https://dom.spec.whatwg.org/#concept-node-equals
@(private)
node_is_equal :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	if a, is_attr := attr_in(this); is_attr {
		b, other_is := attr_in(args[0])
		if !other_is {
			_ = arg_node_or_null(vm, args, 0) or_return
			return js.FALSE, true
		}
		return js.bool_value(attr_is_equal(of(vm), a, b) or_return), true
	}
	d, first := this_node(vm, this) or_return
	if _, other_is := attr_in(args[0]); other_is {
		return js.FALSE, true
	}
	second := arg_node_or_null(vm, args, 0) or_return
	if second == 0 {
		return js.FALSE, true
	}
	doc := doc(d)
	same :: proc "contextless" (d: ^Dom, a, b: Id, is_top: bool) -> bool {
		doc := doc(d)
		x, y := &doc.nodes[a], &doc.nodes[b]
		spend(d, x.text.count / 64)
		if node_type(x) != node_type(y) || x.kind != .Document && x.attr_count != y.attr_count || (x.first == 0) != (y.first == 0) || !is_top && (x.next == 0) != (y.next == 0) {
			return false
		}
		#partial switch x.kind {
		case .Text, .Comment: return html.text_of(doc, x.text) == html.text_of(doc, y.text)
		case .Doctype, .Instruction:
			one, two := html.pair_of(doc, a)
			three, four := html.pair_of(doc, b)
			return one == three && two == four && html.text_of(doc, x.text) == html.text_of(doc, y.text)
		case .Element:
			if x.tag != y.tag || html.element_name(doc, a) != html.element_name(doc, b) {
				return false
			}
			for one, i in doc.attrs[x.attrs:][:x.attr_count] {
				name := html.attr_name(doc, a, i)
				at := html.attr_find_in(doc, b, name.space, name.local)
				spend(d, 1 + one.value.count / 64 + u32(y.attr_count >> 1))
				if at < 0 || html.text_of(doc, doc.attrs[int(y.attrs) + at].value) != html.text_of(doc, one.value) {
					return false
				}
			}
		}
		return true
	}
	a, b := first, second
	for a != 0 && b != 0 {
		if !same(d, a, b, a == first) {
			return js.FALSE, true
		}
		js.burn(vm, 1) or_return
		a, b = html.following(doc, a, first), html.following(doc, b, second)
	}
	return js.bool_value(a == b), true
}

// https://dom.spec.whatwg.org/#dom-node-comparedocumentposition
@(private)
node_compare :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, id := this_node(vm, this) or_return
	other := arg_node(vm, args, 0) or_return
	return js.int_value(position(d, id, other)), true
}

@(private)
position :: proc "contextless" (d: ^Dom, id, other: Id) -> i32 {
	doc := doc(d)
	APART, BEFORE, BEHIND, AROUND, INSIDE, OWN :: 1, 2, 4, 8, 16, 32
	if id == other {
		return 0
	}
	if top_of(d, id) != top_of(d, other) {
		return APART | OWN | (BEFORE if other < id else BEHIND)
	}
	a, b := id, other
	deep, wide := depth_of(d, a), depth_of(d, b)
	for ; deep > wide; deep -= 1 {
		if a = doc.nodes[a].parent; a == other {
			return BEFORE | AROUND
		}
	}
	for ; wide > deep; wide -= 1 {
		if b = doc.nodes[b].parent; b == id {
			return BEHIND | INSIDE
		}
	}
	for doc.nodes[a].parent != doc.nodes[b].parent {
		a, b = doc.nodes[a].parent, doc.nodes[b].parent
	}
	for at := a; at != 0; at = doc.nodes[at].next {
		spend(d, 1)
		if at == b {
			return BEHIND
		}
	}
	return BEFORE
}

// https://dom.spec.whatwg.org/#dom-node-normalize
@(private)
node_normalize :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, top := this_node(vm, this) or_return
	doc := doc(d)
	is_there := is_in_page(d, top)
	for at := html.following(doc, top, top); at != 0; {
		js.burn(vm, 1) or_return
		n := &doc.nodes[at]
		if n.kind != .Text || .Cdata in n.marks {
			at = html.following(doc, at, top)
			continue
		}
		if n.text.count == 0 {
			next := html.following(doc, at, top)
			change_note(d, {kind = .Children, target = n.parent, removed = {at, at}, before = n.before, next = n.next})
			take_one(d, at, n.parent, is_there)
			at = next
			continue
		}
		size, more := int(n.text.count), false
		for next := n.next; next != 0 && node_type(&doc.nodes[next]) == 3; next = doc.nodes[next].next {
			size += int(doc.nodes[next].text.count)
			more = true
			spend(d, 2) // as it is done twice
		}
		if more {
			js.burn(vm, size / 64) or_return
			if doc.used + size > len(doc.bytes) {
				room_make(d)
				if doc.used + size > len(doc.bytes) {
					return js.UNDEFINED, no_room(d)
				}
			}
			from, length := doc.used, units_in(html.text_of(doc, n.text)) if d.live_count > 0 else 0
			doc.used += copy(doc.bytes[doc.used:], html.text_of(doc, n.text))
			for next := n.next; next != 0 && node_type(&doc.nodes[next]) == 3; next = n.next {
				doc.used += copy(doc.bytes[doc.used:], html.text_of(doc, doc.nodes[next].text))
				if d.live_count > 0 {
					lives_moved(d, next, -1, at, length - 1, gone = next)
					length += units_in(html.text_of(doc, doc.nodes[next].text))
				}
				change_note(d, {kind = .Children, target = n.parent, removed = {next, next}, before = at, next = doc.nodes[next].next})
				take_one(d, next, n.parent, is_there)
			}
			n.text = {u32(from), u32(size)}
			d.version += 1
		}
		at = html.following(doc, at, top)
	}
	return js.UNDEFINED, true
}

// -- ParentNode and ChildNode --

@(private)
Put :: enum i32 {
	Prepend,
	Append,
	Replace_Children,
	Before,
	After,
	Replace_With,
}

// `append` and all that are like it. https://dom.spec.whatwg.org/#interface-childnode
@(private)
node_put :: proc "contextless" (vm: ^VM, this: Value, args: []Value, how: Put) -> (result: Value, ok: bool) {
	d, id := this_node(vm, this) or_return
	doc := doc(d)
	if how <= .Replace_Children {
		joined := nodes_join(d, args) or_return
		own := Held{joined, d.held}
		d.held = &own
		defer d.held = own.before
		if how == .Replace_Children {
			place_check(d, joined, id, 0) or_return
			return js.UNDEFINED, replace_all(d, id, joined)
		}
		return js.UNDEFINED, insert(d, joined, id, doc.nodes[id].first if how == .Prepend else 0)
	}
	if doc.nodes[id].parent == 0 {
		return js.UNDEFINED, true
	}
	is_given :: proc "contextless" (d: ^Dom, args: []Value, id: Id) -> bool {
		for v in args {
			if one, is_node := node_in(d, v); is_node && one == id {
				return true
			}
		}
		return false
	}
	// The nearest one that does not move itself. This can be long, as a list of arguments can.
	near := id
	for {
		near = doc.nodes[near].before if how == .Before else doc.nodes[near].next
		js.burn(vm, 1 + len(args)) or_return
		if near == 0 || !is_given(d, args, near) {
			break
		}
	}
	up := doc.nodes[id].parent
	near_value := wrap(d, near) or_return // `nodes_join` can run a script
	up_value := wrap(d, up) or_return
	joined := nodes_join(d, args) or_return
	own := Held{joined, d.held}
	d.held = &own
	defer d.held = own.before
	near, _ = node_in(d, near_value)
	up, _ = node_in(d, up_value)
	switch how {
	case .Before:
		next := doc.nodes[near].next if near != 0 && doc.nodes[near].parent == up else doc.nodes[up].first
		return js.UNDEFINED, insert(d, joined, up, next)
	case .Replace_With:
		if doc.nodes[id].parent == up {
			return js.UNDEFINED, replace(d, joined, up, id)
		}
	case .After, .Prepend, .Append, .Replace_Children:
	}
	return js.UNDEFINED, insert(d, joined, up, near)
}

@(private)
node_prepend :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return node_put(vm, this, args, .Prepend)
}
@(private)
node_append :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return node_put(vm, this, args, .Append)
}
@(private)
node_replace_children :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return node_put(vm, this, args, .Replace_Children)
}
@(private)
node_before :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return node_put(vm, this, args, .Before)
}
@(private)
node_after :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return node_put(vm, this, args, .After)
}
@(private)
node_replace_with :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return node_put(vm, this, args, .Replace_With)
}

@(private)
node_remove :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_node(vm, this) or_return
	take_out(d, id)
	return js.UNDEFINED, true
}

// -- CharacterData --

/*
Places in a text count its characters in UTF-16, and the page has it in UTF-8. So a text is split where a script says, and a
pair of surrogates that would come apart stays with what is in front of it.
https://dom.spec.whatwg.org/#interface-characterdata
*/
@(private)
byte_at :: proc "contextless" (text: string, units: int) -> (byte: int, ok: bool) {
	at := 0
	for left := units; left > 0; {
		if at >= len(text) {
			return at, false
		}
		size := 1 if text[at] < 0x80 else 2 if text[at] < 0xE0 else 3 if text[at] < 0xF0 else 4
		at += size
		left -= 2 if size == 4 else 1
	}
	return min(at, len(text)), true
}

@(private)
units_in :: proc "contextless" (text: string) -> (count: int) {
	for c in transmute([]u8)text {
		count += 1 if c & 0xC0 != 0x80 else 0
		count += 1 if c >= 0xF0 else 0
	}
	return
}

@(private)
this_data :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, id: Id, ok: bool) {
	d, id = this_node(vm, this) or_return
	return d, id, has_data(&doc(d).nodes[id]) || js.throw_type(vm, "Illegal invocation")
}

@(private)
data_length :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_data(vm, this) or_return
	text := html.text_of(doc(d), doc(d).nodes[id].text)
	return js.count_value(units_in(text)), js.burn(vm, len(text) / 16)
}

@(private)
data_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_data(vm, this) or_return
	return text_value(vm, html.text_of(doc(d), doc(d).nodes[id].text))
}

@(private)
data_put :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_data(vm, this) or_return
	v := js.arg(args, 0)
	text := ""
	if v != js.NULL {
		s := js.to_string(vm, v) or_return
		taken := 0
		text = text_take(d, s, &taken) or_return
	}
	return js.UNDEFINED, data_set(d, id, text)
}

// A number of characters. https://webidl.spec.whatwg.org/#es-unsigned-long
@(private)
arg_count :: proc "contextless" (vm: ^VM, args: []Value, index: int) -> (count: int, ok: bool) {
	n := js.to_int32(vm, js.arg(args, index)) or_return
	return int(u32(n)), true
}

// Puts a text in place of a part of the one that a node has.
@(private)
data_splice :: proc "contextless" (d: ^Dom, id: Id, offset, count: int, by: ^js.String) -> bool {
	doc := doc(d)
	taken := 0
	new := text_take(d, by, &taken) or_return if by != nil else ""
	old := html.text_of(doc, doc.nodes[id].text)
	js.burn(&d.vm, len(old) / 16) or_return
	from, is_in := byte_at(old, offset)
	if !is_in {
		return throw_dom(d, .Index_Size, "The place is behind the end of the text")
	}
	size, _ := byte_at(old[from:], count)
	if doc.used + len(old) - size + len(new) > len(doc.bytes) - taken {
		room_make(d)
		old = html.text_of(doc, doc.nodes[id].text)
		if doc.used + len(old) - size + len(new) > len(doc.bytes) - taken {
			return no_room(d)
		}
	}
	start := doc.used // nobody has what is there, and `data_set` takes it as it is
	end := start + copy(doc.bytes[start:], old[:from])
	end += copy(doc.bytes[end:], new)
	end += copy(doc.bytes[end:], old[from + size:])
	if d.live_count > 0 {
		lives_edited(d, id, offset, units_in(old[from:][:size]), units_in(new))
	}
	return data_set(d, id, string(doc.bytes[start:end]), true)
}

@(private)
data_substring :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, id := this_data(vm, this) or_return
	offset := arg_count(vm, args, 0) or_return
	count := arg_count(vm, args, 1) or_return
	text := html.text_of(doc(d), doc(d).nodes[id].text)
	js.burn(vm, len(text) / 16) or_return
	from, is_in := byte_at(text, offset)
	if !is_in {
		return js.UNDEFINED, throw_dom(d, .Index_Size, "The place is behind the end of the text")
	}
	size, _ := byte_at(text[from:], count)
	return text_value(vm, text[from:][:size])
}

@(private)
data_append :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, id := this_data(vm, this) or_return
	s := arg_string(vm, args, 0) or_return
	text := html.text_of(doc(d), doc(d).nodes[id].text)
	spend(d, len(text) / 16)
	return js.UNDEFINED, data_splice(d, id, units_in(text), 0, s)
}

@(private)
data_insert :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, id := this_data(vm, this) or_return
	offset := arg_count(vm, args, 0) or_return
	return js.UNDEFINED, data_splice(d, id, offset, 0, arg_string(vm, args, 1) or_return)
}

@(private)
data_delete :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, id := this_data(vm, this) or_return
	offset := arg_count(vm, args, 0) or_return
	return js.UNDEFINED, data_splice(d, id, offset, arg_count(vm, args, 1) or_return, nil)
}

@(private)
data_replace :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 3) or_return
	d, id := this_data(vm, this) or_return
	offset := arg_count(vm, args, 0) or_return
	count := arg_count(vm, args, 1) or_return
	return js.UNDEFINED, data_splice(d, id, offset, count, arg_string(vm, args, 2) or_return)
}

// https://dom.spec.whatwg.org/#concept-text-split
@(private)
text_split :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, id := this_data(vm, this) or_return
	return wrap(d, split(d, id, arg_count(vm, args, 0) or_return) or_return)
}

@(private)
split :: proc "contextless" (d: ^Dom, id: Id, offset: int) -> (made: Id, ok: bool) {
	doc := doc(d)
	js.burn(&d.vm, int(doc.nodes[id].text.count) / 16) or_return
	from, is_in := byte_at(html.text_of(doc, doc.nodes[id].text), offset)
	if !is_in {
		return 0, throw_dom(d, .Index_Size, "The place is behind the end of the text")
	}
	made = text_make(d, "") or_return
	owner_set(d, made, owner_of(d, id))
	n := &doc.nodes[id]
	was := n.text
	doc.nodes[made].text = {was.at + u32(from), was.count - u32(from)}
	if n.parent != 0 {
		put_in(d, made, n.parent, n.next)
		lives_moved(d, id, offset, made, 0)
		lives_split(d, id)
	}
	change_note(d, {kind = .Data, target = id, old = html.text_of(doc, was), has_old = true})
	n.text.count = u32(from)
	if n.parent == 0 && d.live_count > 0 {
		lives_edited(d, id, offset, int(was.count), 0)
	}
	d.version += 1
	return made, true
}

@(private)
text_whole :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_data(vm, this) or_return
	doc := doc(d)
	first := id
	for doc.nodes[first].before != 0 && doc.nodes[doc.nodes[first].before].kind == .Text {
		first = doc.nodes[first].before
		spend(d, 1)
	}
	size := 0
	for at := first; at != 0 && doc.nodes[at].kind == .Text; at = doc.nodes[at].next {
		size += int(doc.nodes[at].text.count)
		spend(d, 2)
	}
	js.burn(vm, size / 16) or_return
	if doc.used + size > len(doc.bytes) {
		room_make(d)
		if doc.used + size > len(doc.bytes) {
			return js.UNDEFINED, no_room(d)
		}
	}
	end := doc.used
	for at := first; at != 0 && doc.nodes[at].kind == .Text; at = doc.nodes[at].next {
		end += copy(doc.bytes[end:], html.text_of(doc, doc.nodes[at].text))
	}
	return text_value(vm, string(doc.bytes[doc.used:end]))
}

// `new Text`, `new Comment` and `new DocumentFragment`
@(private)
text_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return data_construct(vm, args, .Text)
}

@(private)
comment_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return data_construct(vm, args, .Comment)
}

@(private)
data_construct :: proc "contextless" (vm: ^VM, args: []Value, kind: html.Kind) -> (result: Value, ok: bool) {
	d, root := of(vm), root_for_new(vm)
	proto := proto_for_new(vm) or_return
	text := ""
	if js.arg(args, 0) != js.UNDEFINED {
		s := arg_string(vm, args, 0) or_return
		taken := 0
		text = text_take(d, s, &taken) or_return
	}
	result = made_in(d, root, text_make(d, text, kind) or_return) or_return
	return result, js.vm_set_proto(vm, js.as_object(result), proto)
}

@(private)
fragment_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, root := of(vm), root_for_new(vm)
	proto := proto_for_new(vm) or_return
	result = made_in(d, root, fragment_make(d) or_return) or_return
	return result, js.vm_set_proto(vm, js.as_object(result), proto)
}