#+vet !unused-procedures
package html

/*
Shadow trees: a tree of its own that an element, its host, shows in place of what is in it. A <slot> in there shows some
of the children of the host. https://dom.spec.whatwg.org/#shadow-trees

The root of one is a Fragment, whose `content` is the host. Nothing that walks from a node to its children comes into it, as
scripts and selectors must not. There are two other walks: `flat_following` goes over what is shown, and `all_following`
over all there is.
https://drafts.csswg.org/css-scoping-1/#flattening

Left out: slots that a script fills itself, with `slotAssignment: "manual"`.
*/

Shadow_Flag :: enum u32 {
	Closed, // `shadowRoot` of the host does not give it away
	Delegates, // focus goes to what is in it
	Clonable,
	Serializable,
	Declared, // it came with the page, and no script has asked for it yet
	Asked, // `serialize` is to write it. Only set while that runs
}

Shadow_Flags :: bit_set[Shadow_Flag; u32]

// Those of a root of a shadow tree
shadow_flags :: #force_inline proc "contextless" (d: ^Document, root: Id) -> ^Shadow_Flags {
	return (^Shadow_Flags)(&d.nodes[root].attrs)
}

// Whether an element can be a host. https://dom.spec.whatwg.org/#valid-shadow-host-name
can_host :: proc "contextless" (d: ^Document, id: Id) -> bool {
	n := &d.nodes[id]
	if n.kind != .Element || n.space != .None {
		return false
	}
	#partial switch n.tag {
	case .Article, .Aside, .Blockquote, .Body, .Div, .Footer, .H1, .H2, .H3, .H4, .H5, .H6, .Header, .Main, .Nav, .P, .Section, .Span:
		return true
	case .Unknown: // the name of a custom element
		for c in transmute([]u8)name_of(d, id) {
			if c == '-' {
				return true
			}
		}
	}
	return false
}

// Gives an element an empty shadow tree and returns its root, or 0 if there is no room.
shadow_attach :: proc "contextless" (d: ^Document, host: Id, flags: Shadow_Flags) -> Id {
	root := fragment_new(d)
	if root != 0 {
		shadow_set(d, host, root, flags)
	}
	return root
}

@(private)
shadow_set :: proc "contextless" (d: ^Document, host, root: Id, flags: Shadow_Flags) {
	d.has_shadows = true
	d.nodes[root].content = host
	shadow_flags(d, root)^ = flags
	d.nodes[host].shadow = root
	slots_assign(d, host)
}

// The <template> that would make this shadow tree, up to what is in it
@(private)
shadow_tag :: proc "contextless" (d: ^Document, w: ^Writer, root: Id) {
	flags := shadow_flags(d, root)^
	write(w, "<template shadowrootmode=\"", "closed" if .Closed in flags else "open", "\"")
	write(w, " shadowrootdelegatesfocus=\"\"" if .Delegates in flags else "")
	write(w, " shadowrootserializable=\"\"" if .Serializable in flags else "")
	write(w, " shadowrootclonable=\"\"" if .Clonable in flags else "", ">")
}

// The host of the shadow tree that this is the root of, or 0
host_of :: #force_inline proc "contextless" (d: ^Document, root: Id) -> Id {
	n := &d.nodes[root]
	return n.content if n.kind == .Fragment && n.content != 0 && d.nodes[n.content].shadow == root else 0
}

// The root of the tree that a node is in, which may be itself. `whole`: out of shadow trees as well
root_of :: proc "contextless" (d: ^Document, id: Id, whole := false) -> Id {
	at := id
	for {
		for d.nodes[at].parent != 0 {
			at = d.nodes[at].parent
		}
		host := host_of(d, at) if whole else 0
		if host == 0 {
			return at
		}
		at = host
	}
}

// What is in a node apart from its children: that of a <template>, or a shadow tree. Without that, it is the node itself.
inner :: proc "contextless" (d: ^Document, id: Id) -> Id {
	n := &d.nodes[id]
	if n.shadow != 0 {
		return n.shadow
	}
	at := inside(d, id)
	return at if d.nodes[at].content == id else id // that of a <template> which made a shadow tree is not its own
}

// The same as `following`, also through shadow trees, each in front of the children of its host.
all_following :: proc "contextless" (d: ^Document, id: Id, top := ROOT, skip := false) -> Id {
	if n := &d.nodes[id]; !skip {
		if n.shadow != 0 {
			return n.shadow
		} else if n.first != 0 {
			return n.first
		}
	}
	for at := id; at != top && at != 0; {
		if next := d.nodes[at].next; next != 0 {
			return next
		}
		host := host_of(d, at)
		if host != 0 && d.nodes[host].first != 0 {
			return d.nodes[host].first
		}
		at = host if host != 0 else d.nodes[at].parent
	}
	return 0
}

// -- What is shown --

is_slot :: #force_inline proc "contextless" (n: ^Node) -> bool {
	return n.kind == .Element && n.tag == .Slot && n.space == .None
}

flat_first :: proc "contextless" (d: ^Document, id: Id) -> Id {
	n := &d.nodes[id]
	switch {
	case n.shadow != 0: return d.nodes[n.shadow].first
	case is_slot(n) && n.content != 0: return n.content
	}
	return n.first
}

flat_next :: proc "contextless" (d: ^Document, id: Id) -> Id {
	slot := d.nodes[id].slot
	at := d.nodes[id].next
	for slot != 0 && at != 0 && d.nodes[at].slot != slot {
		at = d.nodes[at].next
	}
	return at
}

// Or 0 for what no slot of the host shows
flat_parent :: proc "contextless" (d: ^Document, id: Id) -> Id {
	n := &d.nodes[id]
	if n.slot != 0 {
		return n.slot
	}
	up := &d.nodes[n.parent]
	if up.shadow != 0 {
		return 0
	}
	host := host_of(d, n.parent)
	return host if host != 0 else n.parent
}

flat_following :: proc "contextless" (d: ^Document, id: Id, top := ROOT, skip := false) -> Id {
	if first := flat_first(d, id); first != 0 && !skip {
		return first
	}
	for at := id; at != top && at != 0; at = flat_parent(d, at) {
		if next := flat_next(d, at); next != 0 {
			return next
		}
	}
	return 0
}

// Whether a node is to be seen if it stands in a <details>: its summary always, the rest if it is open.
// https://html.spec.whatwg.org/multipage/rendering.html#the-details-and-summary-elements
details_shows :: proc "contextless" (d: ^Document, id: Id) -> bool {
	details := d.nodes[id].parent
	if d.nodes[details].tag != .Details {
		return true
	}
	if _, open := attr(d, details, "open"); open {
		return true
	}
	for at := d.nodes[details].first; at != 0; at = d.nodes[at].next {
		if d.nodes[at].tag == .Summary {
			return at == id
		}
	}
	return false
}

// -- Slots --

@(private = "file")
SLOTS_MOST :: 64 // our choice: slots of one shadow tree with names of their own

@(private = "file")
slot_name :: proc "contextless" (d: ^Document, id: Id) -> string {
	name, _ := attr(d, id, "slot")
	return name
}

@(private = "file")
is_slottable :: proc "contextless" (d: ^Document, id: Id) -> bool {
	kind := d.nodes[id].kind
	return kind == .Element || kind == .Text
}

/*
Finds the slot of each child of a host again. Call it after a change to its slots, or to what a child asks for; children
that come and go do so by themselves. The first slot of a name has all that ask for it. `told` hears of each slot that has
others now, maybe more than once.
https://dom.spec.whatwg.org/#assign-slotables-for-a-tree
*/
slots_assign :: proc "contextless" (d: ^Document, host: Id, told: proc "contextless" (user_ptr: rawptr, slot: Id) = nil, user_ptr: rawptr = nil) {
	Named :: struct {
		name: string,
		slot: Id,
		is_changed: bool,
	}
	root := d.nodes[host].shadow
	if root == 0 {
		return
	}
	for at := d.nodes[host].first; at != 0; at = d.nodes[at].next {
		d.work += 1
		if n := &d.nodes[at]; n.slot != 0 {
			d.nodes[n.slot].content = 0
		}
	}
	named: [SLOTS_MOST]Named
	count := 0
	find :: proc "contextless" (named: []Named, name: string) -> ^Named {
		for &one in named {
			if one.name == name {
				return &one
			}
		}
		return nil
	}
	for at := root; at != 0; at = following(d, at, root) {
		d.work += 1
		if n := &d.nodes[at]; is_slot(n) {
			n.content = 0
			name, _ := attr(d, at, "name")
			if count < len(named) && find(named[:count], name) == nil {
				named[count] = {name, at, false}
				count += 1
			}
		}
	}
	for at := d.nodes[host].first; at != 0; at = d.nodes[at].next {
		if !is_slottable(d, at) {
			continue
		}
		d.work += 1 + count / 8
		one, before := find(named[:count], slot_name(d, at)), d.nodes[at].slot
		slot := one.slot if one != nil else 0
		d.nodes[at].slot = slot
		if slot != 0 && d.nodes[slot].content == 0 {
			d.nodes[slot].content = at
		}
		if told == nil || slot == before {
			continue
		}
		if one != nil {
			one.is_changed = true
		}
		is_known := before == 0
		for &other in named[:count] {
			if other.slot == before {
				other.is_changed, is_known = true, true
			}
		}
		if !is_known {
			told(user_ptr, before)
		}
	}
	for one in named[:count] {
		if one.is_changed {
			told(user_ptr, one.slot)
		}
	}
}

// A new child of a host mostly has the slot of the one beside it.
@(private)
slot_join :: proc "contextless" (d: ^Document, id, host: Id) {
	if !is_slottable(d, id) {
		return
	}
	n := &d.nodes[id]
	for beside in ([2]Id{n.before, n.next}) {
		if beside == 0 || !is_slottable(d, beside) || slot_name(d, beside) != slot_name(d, id) {
			continue
		}
		n.slot = d.nodes[beside].slot
		if n.slot != 0 && beside == n.next && d.nodes[n.slot].content == beside {
			d.nodes[n.slot].content = id
		}
		return
	}
	slots_assign(d, host)
}

@(private)
slot_leave :: proc "contextless" (d: ^Document, id: Id) {
	n := &d.nodes[id]
	if slot := &d.nodes[n.slot]; slot.content == id {
		slot.content = flat_next(d, id)
	}
	n.slot = 0
}

// Nobody is in a slot that is gone.
@(private)
slot_empty :: proc "contextless" (d: ^Document, id: Id) {
	for at := d.nodes[id].content; at != 0; at = d.nodes[at].next {
		if d.nodes[at].slot == id {
			d.nodes[at].slot = 0
		}
	}
	d.nodes[id].content = 0
}
