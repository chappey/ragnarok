#+vet !unused-procedures
package css

import "lib:web/html"

/*
Styles of shadow trees. https://drafts.csswg.org/css-scoping-1/#shadow-dom

What a sheet in such a tree says is only for the elements of that tree, for its host with :host, and for what its slots
show with ::slotted(). There can be a thousand copies of one component in a page, each with its own tree and the same
sheets. So a sheet is read once, by a key that the caller gives it, and each tree has a list of those that it has. That
begins at `user` of its root.

Styles go down the tree as it is shown: https://drafts.csswg.org/css-scoping-1/#inheritance

Left out: names of layers, animations and registered variables that are only for one tree. All of them share theirs.
*/

LOCALS_MOST :: 1024 // our choice: different sheets for shadow trees
@(private)
USES_MOST   :: 16384 // our choice: sheets of all trees together
@(private)
PLACES_MOST :: 32 // our choice: sheets of one tree whose order counts

// That a tree has a sheet, and which one is next
@(private)
Use :: struct {
	local, next: u16,
}

// Forgets which sheets a tree has. All that it has follow.
tree_begin :: proc "contextless" (c: ^Sheets, root: Id) {
	c.d.nodes[root].user = 0
}

/*
Adds a sheet to a tree, behind the others that it has. If it `is_new`, its text has to follow with `sheet_add`, and then
`tree_sheet_end`. Without `adds` only one that was read before can be added. If that is not `ok`, all sheets of the page have
to be given again.
*/
tree_sheet :: proc "contextless" (c: ^Sheets, root: Id, key: u64, adds: bool) -> (is_new, ok: bool) {
	local := 0
	for one, i in c.locals[1:c.local_count] {
		if one == key {
			local = i + 1
			break
		}
	}
	if local == 0 {
		if c.local_count == LOCALS_MOST {
			c.cut = true
			return false, true
		}
		if !adds {
			return
		}
		local, is_new = c.local_count, true
		c.locals[local] = key
		c.local_count += 1
	}
	if c.use_count == USES_MOST {
		c.cut = true
		return false, true
	}
	c.uses[c.use_count] = {local = u16(local)}
	if first := &c.d.nodes[root].user; first^ == 0 {
		first^ = u32(c.use_count)
	} else {
		at := first^
		for c.uses[at].next != 0 {
			at = u32(c.uses[at].next)
		}
		c.uses[at].next = u16(c.use_count)
	}
	c.use_count += 1
	if is_new {
		c.local = u16(local)
	}
	return is_new, true
}

// All trees are given what they have again.
trees_begin :: proc "contextless" (c: ^Sheets) {
	c.use_count = 1
}

tree_sheet_end :: proc "contextless" (c: ^Sheets) {
	c.local = 0
}

@(private)
trees_forget :: proc "contextless" (c: ^Sheets) {
	c.local, c.local_count, c.use_count, c.has_context = 0, 1, 1, false
	if c.d.has_shadows {
		for &n in c.d.nodes[1:c.d.node_count] {
			if n.kind == .Fragment {
				n.user = 0
			}
		}
	}
}

// The root of the shadow tree that a node is in, or 0
@(private)
tree_of :: proc "contextless" (c: ^Sheets, id: Id) -> Id {
	if !c.d.has_shadows {
		return 0
	}
	root := html.root_of(c.d, id)
	return root if html.host_of(c.d, root) != 0 else 0
}

// -- Matching --

// What is around an element for a selector whose `rest` is still to fit: a host too, if that asks for one, but nothing
// around the host.
@(private)
element_above :: proc "contextless" (c: ^Sheets, id: Id, rest: []Part) -> Id {
	if id == c.host {
		return 0
	}
	up := c.d.nodes[id].parent
	switch {
	case c.d.nodes[up].kind == .Element: return up
	case up != 0 && up == c.root && says_host(c, rest): return c.host
	}
	return 0
}

@(private)
says_host :: proc "contextless" (c: ^Sheets, parts: []Part) -> bool {
	for &p in parts {
		if p.kind >= .Descendant {
			break
		}
		if p.kind == .Host {
			return true
		}
		if p.kind == .Any {
			for number := p.list; number != 0; number = c.selectors[number].next {
				s := &c.selectors[number]
				for one in c.parts[s.first:][:s.count] {
					if one.kind == .Host {
						return true
					}
				}
			}
		}
	}
	return false
}

// https://drafts.csswg.org/css-scoping-1/#host-selector
@(private)
host_fits :: proc "contextless" (c: ^Sheets, p: ^Part, id: Id) -> bool {
	if id != c.host || id == 0 {
		return false
	}
	if p.list == 0 {
		return true
	}
	root, host := c.root, c.host
	c.root, c.host = 0, 0
	defer c.root, c.host = root, host
	for at := id; at != 0; at = html.flat_parent(c.d, at) {
		c.work += 1
		for number := p.list; number != 0; number = c.selectors[number].next {
			if c.d.nodes[at].kind == .Element && fits(c, number, at) {
				return true
			}
		}
		if !p.folds {
			break
		}
	}
	return false
}

// The slot of the tree in question that shows an element. One slot can stand in another.
@(private)
slot_in :: proc "contextless" (c: ^Sheets, id: Id) -> Id {
	for at := c.d.nodes[id].slot; at != 0; at = c.d.nodes[at].slot {
		if html.root_of(c.d, at) == c.root {
			return at
		}
	}
	return 0
}

// -- Finding rules --

@(private)
KEYS_MOST :: 128 // our choice: a name, an id and classes of one element

@(private)
Finder :: struct {
	id:      Id,
	keys:    [KEYS_MOST]u32, // hashes of what rules can ask for
	key_count: int,
	matches: [MATCHES_MOST]Match,
	count:   int,
	pseudos: bit_set[Pseudo],
}

@(private)
keys_find :: proc "contextless" (c: ^Sheets, f: ^Finder) {
	d := c.d
	add :: proc "contextless" (f: ^Finder, key: u32) {
		if f.key_count == KEYS_MOST {
			return
		}
		for other in f.keys[:f.key_count] {
			if other == key {
				return
			}
		}
		f.keys[f.key_count] = key
		f.key_count += 1
	}
	add(f, hash(.Universal, ""))
	if tag := d.nodes[f.id].tag; tag != .Unknown {
		add(f, hash(.Tag, html.tag_names[tag]))
	}
	if name, ok := html.attr(d, f.id, "id"); ok {
		add(f, hash(.Named, name))
	}
	list, _ := html.attr(d, f.id, "class")
	for at := 0; at < len(list); {
		for at < len(list) && html.is_space(list[at]) {
			at += 1
		}
		from := at
		for at < len(list) && !html.is_space(list[at]) {
			at += 1
		}
		if at > from {
			add(f, hash(.Class, list[from:at]))
		}
	}
}

@(private)
Who :: enum u8 {
	Own, // the element is in the same tree as the rule
	Host,
	Slotted,
}

// Finds the rules of one sheet, or of all that are for the page. `place` is that of the sheet in its tree.
@(private)
rules_find :: proc "contextless" (c: ^Sheets, f: ^Finder, keys: []u32, local: u16, place: int, who: Who) {
	seen: [KEYS_MOST]u16 // two keys with one bucket would find its rules twice
	each: for key, i in keys {
		bucket := bucket_of(key, local)
		seen[i] = u16(bucket)
		for other in seen[:i] {
			if other == u16(bucket) {
				continue each
			}
		}
		search: for number := c.buckets[bucket]; number != 0; number = c.selectors[number].next {
			s := &c.selectors[number]
			if s.local != local || s.slotted != (who == .Slotted) || local == 0 && c.root != 0 && s.origin == .Author {
				continue
			}
			for has in s.above {
				if has != 0 && c.above[has] == 0 {
					continue search
				}
			}
			if s.pseudo == .Other || !fits(c, number, f.id) || f.count == MATCHES_MOST {
				continue
			}
			// What an element is itself only counts for its ::before, and is not known yet: see declarations_gather.
			if s.query != 0 && s.pseudo == .None && !query_fits(c, s.query, html.flat_parent(c.d, f.id)) {
				continue
			}
			f.pseudos += {s.pseudo}
			// The tree that the element is in goes before one that it is the host of, or is shown by.
			// https://drafts.csswg.org/css-cascade-5/#cascade-context
			order := u64(s.origin) << ORIGIN_BITS | u64(who == .Own) << TREE_BITS | u64(c.layers[s.layer].rank) << GROUP_BITS |
				u64(min(s.specificity, 1 << 30 - 1)) << 20 | u64(place) << NUMBER_BITS | u64(number)
			at := f.count
			for at > 0 && f.matches[at - 1].order > order {
				f.matches[at] = f.matches[at - 1]
				at -= 1
			}
			f.matches[at] = {order, number}
			f.count += 1
		}
	}
}

@(private)
matches_find :: proc "contextless" (c: ^Sheets, f: ^Finder) {
	of_tree :: proc "contextless" (c: ^Sheets, f: ^Finder, keys: []u32, root: Id, who: Who) {
		c.root, c.host = root, html.host_of(c.d, root)
		place := 0
		for at := c.d.nodes[root].user; at != 0; at = u32(c.uses[at].next) {
			rules_find(c, f, keys, c.uses[at].local, min(place, PLACES_MOST - 1), who)
			place += 1
		}
	}
	keys_find(c, f)
	keys := f.keys[:f.key_count]
	c.root, c.host = tree_of(c, f.id), 0
	rules_find(c, f, keys, 0, 0, .Own)
	if c.d.has_shadows {
		n := &c.d.nodes[f.id]
		if c.root != 0 {
			of_tree(c, f, keys, c.root, .Own)
		}
		if n.shadow != 0 {
			key := [1]u32{hash(.Host, "")}
			of_tree(c, f, key[:], n.shadow, .Host)
		}
		for slot := n.slot; slot != 0; slot = c.d.nodes[slot].slot {
			of_tree(c, f, keys, html.root_of(c.d, slot), .Slotted)
		}
	}
	c.root, c.host = 0, 0
}

// -- After a change --

// The children of a host that no slot shows, and of a slot that shows others, have no style.
@(private)
unshown_drop :: proc "contextless" (c: ^Sheets, id: Id) {
	n := &c.d.nodes[id]
	if n.shadow == 0 && !(html.is_slot(n) && n.content != 0) {
		return
	}
	for at := n.first; at != 0; at = c.d.nodes[at].next {
		if c.d.nodes[at].slot == 0 && c.d.nodes[at].kind == .Element {
			c.d.nodes[at].user = 0
			styles_drop(c, at)
		}
	}
}

// The sheets that can say something about an element, or about others by what it is
@(private)
Speaks :: [LOCALS_MOST / 64]u64

@(private)
speaks_find :: proc "contextless" (c: ^Sheets, id: Id) -> (s: Speaks) {
	of_tree :: proc "contextless" (c: ^Sheets, s: ^Speaks, root: Id) {
		for at := c.d.nodes[root].user; at != 0; at = u32(c.uses[at].next) {
			local := c.uses[at].local
			s[local / 64] |= 1 << (local % 64)
		}
	}
	root := tree_of(c, id)
	if root == 0 {
		s[0] = 1
	} else {
		of_tree(c, &s, root)
	}
	if n := &c.d.nodes[id]; n.shadow != 0 {
		of_tree(c, &s, n.shadow)
	}
	for slot := c.d.nodes[id].slot; slot != 0; slot = c.d.nodes[slot].slot {
		of_tree(c, &s, html.root_of(c.d, slot))
	}
	return
}

@(private)
speaks :: #force_inline proc "contextless" (c: ^Sheets, s: ^Speaks, one: ^Selector) -> bool {
	return one.origin == .Browser || c.has_context || s[one.local / 64] >> (one.local % 64) & 1 != 0
}

// An element has a shadow tree now, or that has other sheets, or its slots show others: all in it gets its style anew.
host_changed :: proc "contextless" (c: ^Sheets, host: Id) {
	if !c.is_made || c.d.nodes[host].user == 0 {
		return
	}
	styles_drop(c, host)
	mark(c, host)
	mark_inside(c, host)
}
