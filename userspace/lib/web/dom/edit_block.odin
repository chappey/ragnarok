#+vet !unused-procedures
package dom

import "lib:web/html"

/*
Blocks, lines, lists and white space, for the commands that change them.
https://w3c.github.io/editing/docs/execCommand/#block-formatting-command-definitions
*/

// -- What can be in what --

/*
"allowed child": whether a node, or an element with that tag, can be in `up`, or in an element with the tag `within`. A tag is
.Unknown for what has none, and also for an element that HTML does not know.
*/
@(private)
can_hold :: proc "contextless" (e: ^Edit, id: Id, up: Id, within := html.Tag.Unknown) -> bool {
	#partial switch node(e, id).kind {
	case .Document, .Fragment, .Doctype: return false
	}
	return can_hold_what(e, tag_of(e, id), is_html(e, id), id, up, within)
}

@(private)
can_hold_tag :: proc "contextless" (e: ^Edit, tag: html.Tag, up: Id) -> bool {
	return can_hold_what(e, tag, true, 0, up, .Unknown)
}

@(private = "file")
can_hold_what :: proc "contextless" (e: ^Edit, tag: html.Tag, is_named: bool, id, up: Id, within: html.Tag) -> bool {
	within := tag_of(e, up) if up != 0 else within
	inner, outer := TRAITS[tag], TRAITS[within]
	if .Table in outer && is_text(e, id) {
		for c in transmute([]u8)text_at(e, id) {
			if !html.is_space(c) {
				return false
			}
		}
	}
	#partial switch within {
	case .Script, .Style, .Plaintext, .Xmp:
		if !is_text(e, id) {
			return false
		}
	}
	if !is_named {
		return true
	}
	if up != 0 {
		if !is_html(e, up) {
			return is_element(e, up) || node(e, up).kind == .Fragment
		}
		for at := up; at != 0 && step(e); at = up_from(e, at) {
			around := TRAITS[tag_of(e, at)]
			if tag == .A && is_tag(e, at, .A) || .Apart in inner && .Holds_Text in around || .Heading in inner && .Heading in around {
				return false
			}
		}
	}
	#partial switch within {
	case .Colgroup:              return tag == .Col
	case .Table:                 return .Table_Part in inner
	case .Tbody, .Thead, .Tfoot: return tag == .Td || tag == .Th || tag == .Tr
	case .Tr:                    return tag == .Td || tag == .Th
	case .Dl:                    return tag == .Dt || tag == .Dd
	case .Dir, .Ol, .Ul:         return tag == .Dir || tag == .Li || tag == .Ol || tag == .Ul
	case .Hgroup:                return .Heading in inner
	}
	#partial switch tag {
	case .Body, .Caption, .Col, .Colgroup, .Frame, .Frameset, .Head, .Html, .Tbody, .Td, .Tfoot, .Th, .Thead, .Tr, .Dd, .Dt, .Li: return false
	case .A:    return within != .A
	case .Nobr: return within != .Nobr
	}
	return !(.Heading in inner && .Heading in outer) && !(.Apart in inner && .Holds_Text in outer)
}

// -- Lines --

@(private)
block_starts_at :: proc "contextless" (e: ^Edit, p: Spot) -> bool {
	if up_from(e, p.node) == 0 && p.offset == 0 {
		return true
	}
	before := child(e, p.node, p.offset - 1)
	return before != 0 && (is_block(e, before) || is_tag(e, before, .Br)) && is_visible(e, before)
}

@(private)
block_ends_at :: proc "contextless" (e: ^Edit, p: Spot) -> bool {
	if up_from(e, p.node) == 0 && p.offset == node_length(e.d, p.node) {
		return true
	}
	next := child(e, p.node, p.offset)
	return is_block(e, next) && is_visible(e, next)
}

@(private = "file")
is_boundary :: proc "contextless" (e: ^Edit, p: Spot) -> bool {
	return block_starts_at(e, p) || block_ends_at(e, p)
}

// "block-extend" a range: to whole blocks and lines
@(private)
lines_around :: proc "contextless" (e: ^Edit, start, end: Spot) -> (from, to: Spot) {
	item_around :: proc "contextless" (e: ^Edit, id: Id) -> Id {
		for at := id; at != 0; at = up_from(e, at) {
			if is_tag(e, at, .Li) {
				return at
			}
		}
		return 0
	}
	from, to = start, end
	if item := item_around(e, from.node); item != 0 {
		from = in_front(e, item)
	}
	if !block_starts_at(e, from) {
		for step(e) {
			if from.offset == 0 {
				from = in_front(e, from.node)
			} else {
				from.offset -= 1
			}
			if is_boundary(e, from) {
				break
			}
		}
	}
	for from.offset == 0 && up_from(e, from.node) != 0 && step(e) {
		from = in_front(e, from.node)
	}
	if item := item_around(e, to.node); item != 0 {
		to = in_back(e, item)
	}
	if !block_ends_at(e, to) {
		for step(e) {
			if to.offset >= node_length(e.d, to.node) {
				to = in_back(e, to.node)
			} else {
				to.offset += 1
			}
			if is_boundary(e, to) {
				break
			}
		}
	}
	for up_from(e, to.node) != 0 && to.offset == node_length(e.d, to.node) && step(e) {
		to = in_back(e, to.node)
	}
	return
}

@(private)
follows_break :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	p := Spot{id, 0}
	for step(e) && !is_boundary(e, p) {
		before := child(e, p.node, p.offset - 1)
		if is_visible(e, before) {
			return false
		}
		if before == 0 {
			p = in_front(e, p.node)
		} else {
			p = {before, node_length(e.d, before)}
		}
	}
	return true
}

@(private)
precedes_break :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	p := Spot{id, node_length(e.d, id)}
	for step(e) && !is_boundary(e, p) {
		next := child(e, p.node, p.offset)
		if is_visible(e, next) {
			return false
		}
		if next == 0 {
			p = in_back(e, p.node)
		} else {
			p = {next, 0}
		}
	}
	return true
}

@(private)
is_line_container :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	return TRAITS[tag_of(e, id)] & {.Line, .Item} != {}
}

@(private = "file")
breaks_drop_before :: proc "contextless" (e: ^Edit, id: Id) {
	at := before_it(e, id)
	if at == 0 {
		return
	}
	for last_in(e, at) != 0 && step(e) {
		at = last_in(e, at)
	}
	for at != up_from(e, id) && is_invisible(e, at) && !is_extraneous_break(e, at) && step(e) {
		at = node_back(e, at)
	}
	if is_extraneous_break(e, at) && is_editable(e, at) {
		node_drop(e, at)
	}
}

@(private)
breaks_drop_at_end :: proc "contextless" (e: ^Edit, id: Id) {
	at := id
	for last_in(e, at) != 0 && step(e) {
		at = last_in(e, at)
	}
	for at != id && is_invisible(e, at) && !is_extraneous_break(e, at) && step(e) {
		at = node_back(e, at)
	}
	if !is_extraneous_break(e, at) || !is_editable(e, at) {
		return
	}
	for is_editable(e, up_from(e, at)) && is_invisible(e, up_from(e, at)) && step(e) {
		at = up_from(e, at)
	}
	node_drop(e, at)
}

// -- Wrapping and splitting --

// Which elements beside some nodes can take them as well
@(private)
Like :: struct {
	kind:    enum u8 {
		None,
		Tag,
		Bare, // the same, but without attributes
		Indentation,
		Value, // it does nothing but give that value
		Aligned,
	},
	tag:     html.Tag,
	command: Command,
	value:   Val,
	align:   string,
}

// What is made if there is none
@(private)
Make :: struct {
	tag:       html.Tag, // .Unknown: nothing
	align:     string,
	in_before: bool, // a list, at the end of the one in front of the blocks that these nodes are in
}

@(private = "file")
is_like :: proc "contextless" (e: ^Edit, id: Id, l: Like) -> bool {
	if id == 0 {
		return false
	}
	switch l.kind {
	case .None:
	case .Tag:         return is_tag(e, id, l.tag)
	case .Bare:        return is_tag(e, id, l.tag) && node(e, id).attr_count == 0
	case .Indentation: return is_simple_indentation(e, id)
	case .Value:
		if is_tag(e, id, .Strong, .Em) {
			return false // It says more than how it looks, and no command makes it.
		}
		return is_simple_modifiable(e, id) && equals(e, l.command, specified_val(e, id, l.command), l.value) && nearly_equals(e, l.command, effective_val(e, id, l.command), l.value)
	case .Aligned:
		if !is_tag(e, id, .Div) {
			return false
		}
		known := 0
		if align, has := attr_of(e.d, id, "align"); has {
			if !html.same(align, l.align) {
				return false
			}
			known += 1
		}
		if has_attr(e.d, id, "style") {
			count, _, only := own_styles(e, id, "text-align")
			if count != 1 || !only || val_text(e, own_style(e, id, "text-align")) != l.align {
				return false
			}
			known += 1
		}
		return known == int(node(e, id).attr_count)
	}
	return false
}

@(private = "file")
wrapper_make :: proc "contextless" (e: ^Edit, first: Id, m: Make) -> Id {
	if m.tag == .Unknown {
		return 0
	}
	if m.in_before {
		up := up_from(e, first)
		list := before_it(e, up)
		if is_simple_indentation(e, up) && is_editable(e, up) && is_tag(e, list, m.tag) && is_editable(e, list) {
			sublists_normalize(e, last_in(e, list))
			if !is_tag(e, last_in(e, list), m.tag) || !is_editable(e, last_in(e, list)) {
				node_add(e, node_make(e, m.tag), list, 0)
			}
			return last_in(e, list)
		}
	}
	made := node_make(e, m.tag)
	if m.align != "" && !e.failed {
		buffer: [32]u8
		count := copy(buffer[:], "text-align: ")
		count += copy(buffer[count:], m.align)
		check(e, attr_put(e.d, made, "style", string(buffer[:count])))
	}
	return made
}

// "wrap" nodes that follow each other. Returns what they are in then, or 0.
@(private)
nodes_wrap :: proc "contextless" (e: ^Edit, nodes: []Id, like: Like, make := Make{}) -> Id {
	mark := e.id_count
	defer e.id_count = mark
	if len(nodes) == 0 || up_from(e, nodes[0]) == 0 {
		return 0
	}
	shows := false
	for id in nodes {
		shows ||= is_tag(e, id, .Br) || is_visible(e, id)
	}
	if !shows || e.failed || like.kind == .None && make.tag == .Unknown {
		return 0
	}
	first := nodes[0]
	for is_invisible(e, before_it(e, first)) && step(e) {
		first = before_it(e, first)
	}
	for at := first; at != nodes[0] && step(e); at = next_to(e, at) {
		list_add(e, at)
	}
	for id in nodes {
		list_add(e, id)
	}
	last := nodes[len(nodes) - 1]
	if is_inline(e, last) && !is_tag(e, last, .Br) && is_tag(e, next_to(e, last), .Br) {
		last = next_to(e, last)
		list_add(e, last)
	}
	for is_invisible(e, next_to(e, last)) && step(e) {
		last = next_to(e, last)
		list_add(e, last)
	}
	if e.failed {
		return 0
	}
	all := list_since(e, mark)
	into: Id
	if before := before_it(e, first); is_like(e, before, like) && is_editable(e, before) {
		into = before
	} else if next := next_to(e, last); is_like(e, next, like) && is_editable(e, next) {
		into = next
	} else {
		into = wrapper_make(e, nodes[0], make)
	}
	if into == 0 || e.failed {
		return 0
	}
	if up_from(e, into) == 0 {
		node_add(e, into, up_from(e, first), first)
		at, start, end := in_front(e, into), starts(e), ends(e)
		if start == at || end == at {
			select(e, {at.node, at.offset + 1} if start == at else start, {at.node, at.offset + 1} if end == at else end)
		}
	}
	BEHIND :: 4 // DOCUMENT_POSITION_FOLLOWING
	visible_in :: proc "contextless" (e: ^Edit, list: []Id, from_last: bool) -> Id {
		for _, i in list {
			if id := list[len(list) - 1 - i if from_last else i]; is_visible(e, id) {
				return id
			}
		}
		return 0
	}
	was_in := up_from(e, first)
	if position(e.d, into, first) & BEHIND != 0 {
		if is_block(e, into) && is_inline(e, visible_kid(e, into, true)) && is_inline(e, visible_in(e, all, false)) && !is_tag(e, last_in(e, into), .Br) {
			break_add(e, into, 0)
		}
		for id in all {
			node_move(e, id, into, 0)
		}
	} else {
		if is_block(e, into) && is_inline(e, visible_kid(e, into)) && is_inline(e, visible_in(e, all, true)) && !is_tag(e, last, .Br) {
			break_add(e, into, first_in(e, into))
		}
		#reverse for id in all {
			node_move(e, id, into, first_in(e, into))
		}
	}
	if first_in(e, was_in) == 0 && is_editable(e, was_in) {
		node_drop(e, was_in)
	}
	if next := next_to(e, into); is_like(e, next, like) && is_editable(e, next) {
		if is_block(e, into) && is_inline(e, last_in(e, into)) && is_inline(e, first_in(e, next)) && !is_tag(e, last_in(e, into), .Br) {
			break_add(e, into, 0)
		}
		for first_in(e, next) != 0 && step(e) {
			node_move(e, first_in(e, next), into, 0)
		}
		node_drop(e, next)
	}
	breaks_drop_before(e, into)
	breaks_drop_at_end(e, into)
	return into
}

// "split the parent" of nodes that follow each other, so that they stand beside what is left of it.
@(private)
parent_split :: proc "contextless" (e: ^Edit, nodes: ..Id) {
	if len(nodes) == 0 || e.failed {
		return
	}
	first, last := nodes[0], nodes[len(nodes) - 1]
	up := up_from(e, first)
	if !is_editable(e, up) || up_from(e, up) == 0 {
		return
	}
	has_first, has_last := is_among(e, nodes, first_in(e, up)), is_among(e, nodes, last_in(e, up))
	if has_first {
		breaks_drop_before(e, up)
	}
	follows := has_first && follows_break(e, up)
	precedes := has_last && precedes_break(e, up)
	if !has_first && has_last {
		#reverse for id in nodes {
			node_move(e, id, up_from(e, up), next_to(e, up))
		}
		if precedes && !precedes_break(e, last) {
			break_add(e, up_from(e, last), next_to(e, last))
		}
		breaks_drop_at_end(e, up)
		return
	}
	if !has_first {
		copied, ok := clone_make(e.d, up, false)
		if !check(e, ok) {
			return
		}
		attr_leave(e, up, "id")
		node_add(e, copied, up_from(e, up), up)
		for before_it(e, first) != 0 && step(e) {
			node_move(e, first_in(e, up), copied, 0)
		}
	}
	for id in nodes {
		node_move(e, id, up_from(e, up), up)
	}
	if follows && !follows_break(e, first) {
		break_add(e, up_from(e, first), first)
	}
	if is_inline(e, last) && !is_tag(e, last, .Br) && is_tag(e, first_in(e, up), .Br) && is_block(e, up) {
		node_drop(e, first_in(e, up))
	}
	if first_in(e, up) == 0 {
		node_drop(e, up)
		if precedes && !precedes_break(e, last) {
			break_add(e, up_from(e, last), next_to(e, last))
		}
	} else {
		breaks_drop_before(e, up)
	}
	if next_to(e, last) == 0 && up_from(e, last) != 0 {
		breaks_drop_at_end(e, up_from(e, last))
	}
}

// "remove a node, preserving its descendants"
@(private)
node_unwrap :: proc "contextless" (e: ^Edit, id: Id) {
	if first_in(e, id) == 0 {
		node_drop(e, id)
		return
	}
	mark := e.id_count
	defer e.id_count = mark
	parent_split(e, ..kids_list(e, id))
}

@(private)
is_misplaced :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	for at := up_from(e, id); at != 0 && step(e); at = up_from(e, at) {
		if in_same_host(e, id, at) && can_hold(e, id, at) {
			return false
		}
	}
	return true
}

@(private)
separator_of :: proc "contextless" (e: ^Edit) -> html.Tag {
	return .P if e.d.editing.makes_p else .Div
}

// "fix disallowed ancestors": takes a node out of all that it cannot be in.
@(private)
ancestors_fix :: proc "contextless" (e: ^Edit, id: Id) {
	id := id
	mark, had := e.id_count, e.record_count
	defer e.id_count, e.record_count = mark, had
	if !is_editable(e, id) {
		return
	}
	renamed := false
	for is_misplaced(e, id) {
		one := [1]Id{id}
		switch {
		case e.failed: return
		case is_tag(e, id, .Dd, .Dt):
			nodes_wrap(e, one[:], {kind = .Bare, tag = .Dl}, {tag = .Dl})
			return
		case renamed || !can_hold_tag(e, .P, host_around(e, id)) || !has_trait(e, id, .Apart):
			if renamed {
				kids_split_off(e, id)
			}
			return
		}
		id = node_rename(e, id, separator_of(e))
		renamed = true
	}
	records := values_record(e, id)
	for !can_hold(e, id, up_from(e, id)) && step(e) {
		up := up_from(e, id)
		parent_split(e, id)
		if up_from(e, id) == up {
			break
		}
	}
	values_restore(e, records)
	if renamed {
		kids_split_off(e, id)
	}
}

@(private = "file")
kids_split_off :: proc "contextless" (e: ^Edit, id: Id) {
	mark, had := e.id_count, e.record_count
	defer e.id_count, e.record_count = mark, had
	for kid in kids_list(e, id) {
		if has_trait(e, kid, .Apart) && step(e) {
			records := values_record(e, kid)
			parent_split(e, kid)
			values_restore(e, records)
			e.record_count = had
		}
	}
}

// -- Lists and indentation --

// "normalize sublists": those in an item go beside it.
@(private)
sublists_normalize :: proc "contextless" (e: ^Edit, item: Id) {
	if !is_tag(e, item, .Li) || !is_editable(e, item) || !is_editable(e, up_from(e, item)) {
		return
	}
	holds_list :: proc "contextless" (e: ^Edit, item: Id) -> bool {
		for at := first_in(e, item); at != 0 && step(e); at = next_to(e, at) {
			if is_list(e, at) {
				return true
			}
		}
		return false
	}
	made: Id
	for holds_list(e, item) {
		kid := last_in(e, item)
		if is_list(e, kid) || made == 0 && is_text(e, kid) && is_blank_text(text_at(e, kid)) {
			made = 0
			node_move(e, kid, up_from(e, item), next_to(e, item))
			continue
		}
		if made == 0 {
			made = node_make(e, .Li)
			node_add(e, made, up_from(e, item), next_to(e, item))
		}
		node_move(e, kid, made, first_in(e, made))
	}
}

// Those that the selection begins or ends in, the outer ones first
@(private)
items_normalize :: proc "contextless" (e: ^Edit) {
	mark := e.id_count
	defer e.id_count = mark
	start, end := starts(e).node, ends(e).node
	for at := end; at != 0 && !html.is_within(e.d.tree, start, at); at = up_from(e, at) {
		if is_tag(e, at, .Li) {
			list_add(e, at)
		}
	}
	for at := start; at != 0; at = up_from(e, at) {
		if is_tag(e, at, .Li) {
			list_add(e, at)
		}
	}
	#reverse for item in list_since(e, mark) {
		sublists_normalize(e, item)
	}
}

@(private)
is_indentation :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	#partial switch tag_of(e, id) {
	case .Blockquote: return true
	case .Div:
		_, some, _ := own_styles(e, id, "margin")
		return some
	}
	return false
}

@(private)
is_simple_indentation :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	if !is_indentation(e, id) {
		return false
	}
	known := int(has_attr(e.d, id, "style")) + int(has_attr(e.d, id, "dir"))
	_, _, only := own_styles(e, id, "margin", "border", "padding")
	return known == int(node(e, id).attr_count) && only
}

@(private)
is_list_part :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	return is_editable(e, id) && !is_indentation(e, id) && (is_list(e, id) || is_list(e, up_from(e, id)) || can_hold(e, id, 0, .Li))
}

@(private)
List_State :: enum u8 {
	None,
	Ol,
	Ul,
	Mixed,
	Mixed_Ol,
	Mixed_Ul,
}

@(private)
list_state :: proc "contextless" (e: ^Edit) -> List_State {
	mark := e.id_count
	defer e.id_count = mark
	nodes := contained_list(e, lines_around(e, starts(e), ends(e)), is_list_part)
	if len(nodes) == 0 {
		return .None
	}
	all, some, holds: [2]bool
	for tag, i in ([2]html.Tag{.Ol, .Ul}) {
		all[i] = true
		for id in nodes {
			up := up_from(e, id)
			is_one := is_tag(e, id, tag) || is_tag(e, up, tag) || is_tag(e, up, .Li) && is_tag(e, up_from(e, up), tag)
			has := is_tag(e, id, tag) || has_tag_inside(e, id, tag)
			all[i] &= is_one
			holds[i] |= has
			some[i] |= is_one || has
		}
	}
	switch {
	case all[0] && !holds[1]:  return .Ol
	case all[1] && !holds[0]:  return .Ul
	case some[0] && some[1]:   return .Mixed
	case some[0]:              return .Mixed_Ol
	case some[1]:              return .Mixed_Ul
	}
	return .None
}

@(private)
nodes_indent :: proc "contextless" (e: ^Edit, nodes: []Id) {
	if len(nodes) == 0 {
		return
	}
	if up := up_from(e, nodes[0]); is_list(e, up) {
		nodes_wrap(e, nodes, {kind = .Tag, tag = tag_of(e, up)}, {tag = tag_of(e, up)})
		return
	}
	ancestors_fix(e, nodes_wrap(e, nodes, {kind = .Indentation}, {tag = .Blockquote}))
}

@(private)
node_outdent :: proc "contextless" (e: ^Edit, id: Id) {
	mark, had := e.id_count, e.record_count
	defer e.id_count, e.record_count = mark, had
	id := id
	for step(e) { // again with an element around it, for as long as that is not one that only indents
		e.id_count = mark
		if !is_editable(e, id) {
			return
		}
		if is_simple_indentation(e, id) {
			node_unwrap(e, id)
			return
		}
		if is_indentation(e, id) {
			attr_leave(e, id, "dir")
			for name in ([?]string{"margin", "padding", "border"}) {
				own_style_put(e, id, name, "")
			}
			node_rename(e, id, .Div)
			return
		}
		around: Id
		for test in ([2]Pick{is_simple_indentation, is_indentation}) {
			e.id_count = mark
			around = up_from(e, id)
			for is_element(e, around) && is_editable(e, around) && !test(e, around) && !is_list(e, around) && step(e) {
				list_add(e, around)
				around = up_from(e, around)
			}
			if test(e, around) && is_editable(e, around) {
				break
			}
			around = 0
		}
		if around == 0 {
			if is_list(e, id) {
				e.id_count = mark
				list_outdent(e, id)
			}
			return
		}
		list_add(e, around)
		path := list_since(e, mark)
		for i := len(path) - 1; i >= 0 && step(e); i -= 1 {
			target := id if i == 0 else path[i - 1]
			if is_inline(e, target) && !is_tag(e, target, .Br) && is_tag(e, next_to(e, target), .Br) {
				node_drop(e, next_to(e, target))
			}
			from := e.id_count
			for at := first_in(e, path[i]); at != 0 && at != target; at = next_to(e, at) {
				list_add(e, at)
			}
			middle := e.id_count
			for at := next_to(e, target); at != 0; at = next_to(e, at) {
				list_add(e, at)
			}
			if !e.failed {
				last := e.id_count
				nodes_indent(e, e.ids[from:middle])
				nodes_indent(e, e.ids[middle:last])
			}
			e.id_count = from
		}
		id = around
	}
}

// A list that is in nothing that could be outdented goes away, and what was in it stays.
@(private = "file")
list_outdent :: proc "contextless" (e: ^Edit, id: Id) {
	for name in ([?]string{"reversed", "start", "type"}) {
		attr_leave(e, id, name)
	}
	kids := kids_list(e, id)
	if node(e, id).attr_count > 0 && !is_list(e, up_from(e, id)) {
		node_rename(e, id, .Div)
	} else {
		records := values_record(e, ..kids)
		node_unwrap(e, id)
		values_restore(e, records)
	}
	for kid in kids {
		if step(e) {
			ancestors_fix(e, kid)
		}
	}
}

// How many of the nodes from `at` on stand right beside each other
@(private)
run_length :: proc "contextless" (e: ^Edit, nodes: []Id, ends: Pick = nil) -> (count: int) {
	for count = 1; count < len(nodes) && nodes[count] == next_to(e, nodes[count - 1]) && (ends == nil || !ends(e, nodes[count])) && step(e); {
		count += 1
	}
	return min(count, len(nodes))
}

// "toggle lists"
@(private)
lists_toggle :: proc "contextless" (e: ^Edit, tag: html.Tag) {
	mark, had := e.id_count, e.record_count
	defer e.id_count, e.record_count = mark, had
	other := html.Tag.Ul if tag == .Ol else .Ol
	enables := list_state(e) != (.Ol if tag == .Ol else .Ul)
	items_normalize(e)
	start, end := lines_around(e, starts(e), ends(e))
	if enables {
		is_other := is_ul_editable if tag == .Ol else is_ol_editable
		// The places of what was found are those of that time, so they go along with what is changed now.
		around, ok := range_hold(e, start, end)
		if !ok {
			return
		}
		for list in contained_list(e, start, end, is_other, all = true) {
			if !step(e) {
				return
			}
			before, next := before_it(e, list), next_to(e, list)
			if is_tag(e, before, tag) && is_editable(e, before) || is_tag(e, next, tag) && is_editable(e, next) {
				at := e.id_count
				kids := kids_list(e, list)
				records := values_record(e, ..kids)
				parent_split(e, ..kids)
				nodes_wrap(e, kids, {kind = .Tag, tag = tag})
				values_restore(e, records)
				e.id_count, e.record_count = at, had
			} else {
				node_rename(e, list, tag)
			}
		}
		start, end = place_in(e.d, around, START), place_in(e.d, around, END)
	}
	e.id_count = mark
	nodes := contained_list(e, start, end, is_list_part)
	if !enables {
		for len(nodes) > 0 && step(e) {
			at := e.id_count
			e.record_count = had
			if is_tag(e, nodes[0], tag) {
				node_outdent(e, nodes[0])
				nodes = nodes[1:]
				continue
			}
			count := 1
			for count < len(nodes) && nodes[count] == next_to(e, nodes[count - 1]) && !is_tag(e, nodes[count], tag) {
				count += 1
			}
			records := values_record(e, ..nodes[:count])
			parent_split(e, ..nodes[:count])
			for id in nodes[:count] {
				ancestors_fix(e, id)
			}
			values_restore(e, records)
			nodes = nodes[count:]
			e.id_count = at
		}
		return
	}
	kept := 0
	for id in nodes {
		if !is_list(e, id) || is_list(e, up_from(e, id)) {
			nodes[kept] = id
			kept += 1
		}
	}
	nodes = nodes[:kept]
	base := e.id_count
	for len(nodes) > 0 && step(e) {
		e.id_count, e.record_count = base, had
		last: Id
		for len(nodes) > 0 && (last == 0 || nodes[0] == next_to(e, last)) && step(e) {
			id := nodes[0]
			if is_tag(e, id, .P, .Div) {
				last = node_rename(e, id, .Li)
				nodes = nodes[1:]
			} else if is_tag(e, id, .Li) || is_list(e, id) {
				last = id
				nodes = nodes[1:]
			} else {
				count := 1
				for count < len(nodes) && nodes[count] == next_to(e, nodes[count - 1]) && is_inline(e, nodes[count]) && is_inline(e, nodes[count - 1]) && !is_tag(e, nodes[count - 1], .Br) {
					count += 1
				}
				last = nodes_wrap(e, nodes[:count], {}, {tag = .Li})
				nodes = nodes[count:]
				if last == 0 { // nobody can see them
					break
				}
			}
			list_add(e, last)
		}
		run := list_since(e, base)
		if len(run) == 0 || e.failed {
			continue
		}
		only_lists := true
		for id in run {
			only_lists &= is_list(e, id)
		}
		up := up_from(e, run[0])
		if is_tag(e, up, tag) || only_lists {
			continue
		}
		if is_tag(e, up, other) {
			records := values_record(e, ..run)
			parent_split(e, ..run)
			nodes_wrap(e, run, {kind = .Tag, tag = tag}, {tag = tag})
			values_restore(e, records)
			continue
		}
		ancestors_fix(e, nodes_wrap(e, run, {kind = .Tag, tag = tag}, {tag = tag, in_before = true}))
	}
}

@(private = "file")
is_ol_editable :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	return is_tag(e, id, .Ol) && is_editable(e, id)
}

@(private = "file")
is_ul_editable :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	return is_tag(e, id, .Ul) && is_editable(e, id)
}

// -- Alignment --

@(private)
alignment_of :: proc "contextless" (e: ^Edit, id: Id) -> string {
	at := id
	for at != 0 && (!is_element(e, at) || is_inline_word(e, at) || is_hidden_itself(e, at)) {
		at = up_from(e, at)
	}
	s := look_of(e, at) if at != 0 else nil
	if s == nil {
		return "left"
	}
	left, right := "left", "right"
	for up := at; is_html(e, up); up = up_from(e, up) {
		dir, _ := attr_of(e.d, up, "dir")
		if html.same(dir, "rtl") {
			left, right = right, left
		}
		if html.same(dir, "rtl") || html.same(dir, "ltr") {
			break
		}
	}
	#partial switch s.word[.Text_Align] {
	case .End:     return right
	case .Center:  return "center"
	case .Justify: return "justify"
	case .Left:    return "left"
	case .Right:   return "right"
	}
	return left
}

@(private)
is_edge :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	return first_in(e, id) == 0 && is_editable(e, id) && is_visible(e, id)
}

// "justify the selection"
@(private)
selection_justify :: proc "contextless" (e: ^Edit, align: string) {
	mark := e.id_count
	defer e.id_count = mark
	is_aligned :: proc "contextless" (e: ^Edit, id: Id) -> bool {
		return is_element(e, id) && is_editable(e, id) && (has_attr(e.d, id, "align") || is_tag(e, id, .Center) || own_style(e, id, "text-align") != 0)
	}
	for id in contained_list(e, lines_around(e, starts(e), ends(e)), is_aligned, all = true) {
		if !step(e) {
			return
		}
		attr_leave(e, id, "align")
		own_style_put(e, id, "text-align", "")
		if node(e, id).attr_count == 0 && is_tag(e, id, .Div, .Span, .Center) {
			node_unwrap(e, id)
		} else if is_tag(e, id, .Center) {
			node_rename(e, id, .Div)
		}
	}
	e.id_count = mark
	goes_in_div :: proc "contextless" (e: ^Edit, id: Id) -> bool {
		return is_editable(e, id) && can_hold(e, id, 0, .Div)
	}
	start, end := lines_around(e, starts(e), ends(e))
	// What is aligned as it should be is left out, but not what is in a block that is not.
	doc := e.d.tree
	at, stop := nodes_in(e.d, start, end)
	for at != 0 && at != stop && step(e) {
		picked := !html.is_within(doc, end.node, at) && goes_in_div(e, at) && alignment_of(e, at) != align
		if picked {
			list_add(e, at)
		}
		at = html.following(doc, at, skip = picked)
	}
	nodes := list_since(e, mark)
	for len(nodes) > 0 && step(e) {
		count := run_length(e, nodes)
		nodes_wrap(e, nodes[:count], {kind = .Aligned, align = align}, {tag = .Div, align = align})
		nodes = nodes[count:]
	}
}

// -- White space --

NO_BREAK :: "\u00a0"

@(private = "file")
is_space_char :: proc "contextless" (c: rune) -> bool {
	return c == ' ' || c == 0xA0
}

// Whether spaces in a text run together
@(private = "file")
is_loose_text :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	if !is_text(e, id) {
		return false
	}
	space := white_space(e, up_from(e, id))
	return space != .Pre && space != .Pre_Wrap
}

// The space with that number in the "canonical space sequence" of so many: whether it is one that does not break
@(private = "file")
is_no_break :: proc "contextless" (index, count: int, at_start, at_end: bool) -> bool {
	if count == 1 {
		return at_start || at_end
	}
	pairs := (count - 2) / 2 * 2 // before the last two or three
	if index < pairs {
		return (index % 2 == 0) == at_start
	}
	if count % 2 == 0 {
		return index == pairs != (at_end && !at_start)
	}
	switch index - pairs {
	case 0: return at_start
	case 1: return !(at_start && at_end)
	}
	return at_end
}

/*
The same after something is deleted, where the specification and browsers differ: they begin with one that does not break, and
take turns from there.
*/
@(private = "file")
is_no_break_left :: proc "contextless" (index, count: int, at_start, at_end: bool) -> bool {
	if count == 1 {
		return at_start || at_end
	}
	return index % 2 == 0 || at_end && index == count - 1
}

@(private)
Space_Order :: enum u8 {
	Typed, // the "canonical space sequence"
	Left, // what is there after something is deleted
	Same, // only spaces that are not seen go
}

// "canonicalize whitespace" around a place, so that as few spaces as possible do not break, and all of them can be seen
@(private)
space_canonicalize :: proc "contextless" (e: ^Edit, id: Id, offset: int, fixes := true, order := Space_Order.Typed) {
	if host_around(e, id) == 0 {
		return
	}
	d := e.d
	start := Spot{id, offset}
	for step(e) {
		if before := child(e, start.node, start.offset - 1); before != 0 && in_same_host(e, start.node, before) {
			start = {before, node_length(d, before)}
		} else if start.offset == 0 && !follows_break(e, start.node) && in_same_host(e, start.node, up_from(e, start.node)) {
			start = in_front(e, start.node)
		} else if start.offset > 0 && is_space_char(char_at(e, start.node, start.offset - 1)) && is_loose_text(e, start.node) {
			start.offset -= 1
		} else {
			break
		}
	}
	end := start
	length := 0
	collapses := start.offset == 0 && follows_break(e, start.node)
	for step(e) {
		if next := child(e, end.node, end.offset); next != 0 && in_same_host(e, end.node, next) {
			end = {next, 0}
			continue
		}
		if end.offset == node_length(d, end.node) {
			if precedes_break(e, end.node) || !in_same_host(e, end.node, up_from(e, end.node)) {
				break
			}
			end = in_back(e, end.node)
			continue
		}
		c := char_at(e, end.node, end.offset)
		if !is_space_char(c) || !is_loose_text(e, end.node) {
			break
		}
		if fixes && collapses && c == ' ' {
			text_put(e, end.node, end.offset, 1, "")
			continue
		}
		collapses = c == ' '
		end.offset += 1
		length += 1
	}
	for fixes && step(e) && places_compare(d, start, end) < 0 {
		if before := child(e, end.node, end.offset - 1); before != 0 && in_same_host(e, end.node, before) {
			end = {before, node_length(d, before)}
		} else if end.offset == 0 && in_same_host(e, end.node, up_from(e, end.node)) {
			end = in_front(e, end.node)
		} else if is_loose_text(e, end.node) && end.offset > 0 && end.offset == node_length(d, end.node) && char_at(e, end.node, end.offset - 1) == ' ' && precedes_break(e, end.node) {
			end.offset -= 1
			length -= 1
			text_put(e, end.node, end.offset, 1, "")
		} else {
			break
		}
	}
	if order == .Same {
		return
	}
	at_start := start.offset == 0 && follows_break(e, start.node)
	at_end := end.offset == node_length(d, end.node) && precedes_break(e, end.node)
	for index := 0; step(e) && places_compare(d, start, end) < 0; {
		if next := child(e, start.node, start.offset); next != 0 {
			start = {next, 0}
			continue
		}
		if !is_text(e, start.node) || start.offset == node_length(d, start.node) {
			start = in_back(e, start.node)
			continue
		}
		if index < length {
			space_put(e, start, (is_no_break_left if order == .Left else is_no_break)(index, length, at_start, at_end))
		}
		index += 1
		start.offset += 1
	}
}

// Makes the space at a place one that does not break, or one that does.
@(private = "file")
space_put :: proc "contextless" (e: ^Edit, at: Spot, no_break: bool) {
	if (char_at(e, at.node, at.offset) == 0xA0) != no_break { // two steps, so that a place behind it stays there
		text_put(e, at.node, at.offset, 0, NO_BREAK if no_break else " ")
		text_put(e, at.node, at.offset + 1, 1, "")
	}
}

// The text that is next to a place on its line, or 0
@(private = "file")
text_beside :: proc "contextless" (e: ^Edit, p: Spot, back: bool) -> Id {
	p := p
	for step(e) && !is_boundary(e, p) {
		next := child(e, p.node, p.offset - 1 if back else p.offset)
		if next == 0 {
			p = in_front(e, p.node) if back else in_back(e, p.node)
			continue
		}
		if is_visible(e, next) {
			if !is_inline(e, next) || !in_same_host(e, p.node, next) {
				return 0
			}
			if is_text(e, next) {
				return next
			}
			if !has_visible_kid(e, next) {
				return 0
			}
		}
		p = {next, node_length(e.d, next) if back else 0}
	}
	return 0
}

/*
Keeps the spaces seen that are left where something on a line was deleted. As in browsers, those of one text count alone: the
text that goes on there, or the next one, or if the line ends there, the one before it. Empty texts right there go.
*/
@(private = "file")
spaces_settle :: proc "contextless" (e: ^Edit, at: Spot) {
	is_empty_text :: proc "contextless" (e: ^Edit, id: Id) -> bool {
		return is_text(e, id) && node_length(e.d, id) == 0 && is_editable(e, id)
	}
	at := at
	if is_text(e, at.node) {
		for next := next_to(e, at.node); at.offset == node_length(e.d, at.node) && is_empty_text(e, next) && step(e); next = next_to(e, at.node) {
			node_drop(e, next)
		}
	} else {
		for next := child(e, at.node, at.offset); is_empty_text(e, next) && step(e); next = child(e, at.node, at.offset) {
			node_drop(e, next)
		}
		for before := child(e, at.node, at.offset - 1); is_empty_text(e, before) && step(e); before = child(e, at.node, at.offset - 1) {
			node_drop(e, before)
			at.offset -= 1
		}
	}
	if length := node_length(e.d, at.node); !is_text(e, at.node) || at.offset == length {
		if next := text_beside(e, at, false); next != 0 {
			at = {next, 0}
		} else if !is_text(e, at.node) || length == 0 {
			before := text_beside(e, at, true)
			at = {before, node_length(e.d, before) if before != 0 else 0}
		}
	}
	if !is_loose_text(e, at.node) {
		return
	}
	from, to := at.offset, at.offset
	for from > 0 && is_space_char(char_at(e, at.node, from - 1)) && step(e) {
		from -= 1
	}
	length := node_length(e.d, at.node)
	for to < length && is_space_char(char_at(e, at.node, to)) && step(e) {
		to += 1
	}
	for offset in from ..< to {
		if !step(e) {
			return
		}
		space_put(e, {at.node, offset}, is_no_break_left(offset - from, to - from, from == 0, to == length))
	}
}

// -- Deleting --

// The place that is the same for whoever sees it, as far in the tree as it goes in that direction
@(private = "file")
place_equal :: proc "contextless" (e: ^Edit, p: Spot, forwards: bool) -> Spot {
	p := p
	for step(e) {
		length := node_length(e.d, p.node)
		if length == 0 {
			break
		}
		if forwards {
			if p.offset == length && up_from(e, p.node) != 0 && is_inline(e, p.node) {
				p = in_back(e, p.node)
				continue
			}
			next := child(e, p.node, p.offset)
			if next == 0 || node_length(e.d, next) == 0 || !is_inline(e, next) {
				break
			}
			p = {next, 0}
			continue
		}
		q, ok := place_equal_before(e, p)
		if !ok {
			break
		}
		p = q
	}
	return p
}

// "previous equivalent point"
@(private)
place_equal_before :: proc "contextless" (e: ^Edit, p: Spot) -> (q: Spot, ok: bool) {
	if node_length(e.d, p.node) == 0 {
		return
	}
	if p.offset == 0 && up_from(e, p.node) != 0 && is_inline(e, p.node) {
		return in_front(e, p.node), true
	}
	before := child(e, p.node, p.offset - 1)
	if before == 0 || !is_inline(e, before) {
		return
	}
	length := node_length(e.d, before)
	return {before, length}, length != 0
}

@(private)
Delete_Flag :: enum u8 {
	Keeps_Blocks, // what begins in one and ends in another stays in two
	Keeps_Wrappers, // <b> and such stay around where the selection began, though they are empty
	Backward,
	In_Line, // one letter or picture: only the spaces of one text beside it change
}

// Goes up from a place to the block that can take what stood in another one, or 0
@(private = "file")
merge_block :: proc "contextless" (e: ^Edit, id: Id) -> Id {
	at := id
	for is_inline(e, at) && in_same_host(e, at, up_from(e, at)) && step(e) {
		at = up_from(e, at)
	}
	if !is_block(e, at) && !is_host(e, at) || !can_hold_tag(e, .Span, at) || is_tag(e, at, .Td, .Th) {
		return 0
	}
	return at
}

// "delete the selection"
@(private)
selection_delete_all :: proc "contextless" (e: ^Edit, flags: bit_set[Delete_Flag] = {}) {
	d := e.d
	mark, had := e.id_count, e.record_count
	defer e.id_count, e.record_count = mark, had
	collapse :: proc "contextless" (e: ^Edit, flags: bit_set[Delete_Flag]) {
		at := ends(e) if .Backward in flags else starts(e)
		if .In_Line in flags {
			if before := child(e, at.node, at.offset - 1); is_text(e, before) {
				at = {before, node_length(e.d, before)}
			} else if next := child(e, at.node, at.offset); is_text(e, next) {
				at = {next, 0}
			}
		}
		select_at(e, at)
	}
	order: Space_Order = .Same if .In_Line in flags else .Left
	if order == .Left && places_compare(d, starts(e), ends(e)) == 0 {
		order = .Typed // Nothing goes, and what is typed next counts on that order.
	}
	at := starts(e)
	space_canonicalize(e, at.node, at.offset, true, order)
	at = ends(e)
	space_canonicalize(e, at.node, at.offset, true, order)
	start := place_equal(e, starts(e), true)
	end := place_equal(e, ends(e), false)
	if e.failed {
		return
	}
	if places_compare(d, end, start) <= 0 {
		collapse(e, flags)
		return
	}
	if is_text(e, start.node) && start.offset == 0 {
		start = in_front(e, start.node)
	}
	if is_text(e, end.node) && end.offset == node_length(d, end.node) {
		end = in_back(e, end.node)
	}
	select(e, start, end)
	start_block, end_block := merge_block(e, start.node), merge_block(e, end.node)
	looks := looks_record(e)
	if start.node == end.node && is_text(e, start.node) && is_editable(e, start.node) {
		text_put(e, start.node, start.offset, end.offset - start.offset, "")
		if .In_Line in flags {
			spaces_settle(e, start)
		} else {
			space_canonicalize(e, start.node, start.offset, false, order)
		}
		collapse(e, flags)
		looks_restore(e, looks)
		return
	}
	if is_text(e, start.node) && is_editable(e, start.node) {
		text_put(e, start.node, start.offset, node_length(d, start.node) - start.offset, "")
	}
	goes :: proc "contextless" (e: ^Edit, id: Id) -> bool {
		return is_editable(e, id) && !is_tag(e, id, .Thead, .Tbody, .Tfoot, .Tr, .Th, .Td)
	}
	for id in contained_list(e, starts(e), ends(e), goes) {
		if !step(e) {
			return
		}
		up := up_from(e, id)
		node_drop(e, id)
		block := up
		for is_inline(e, block) && up_from(e, block) != 0 {
			block = up_from(e, block)
		}
		is_empty := !has_visible_kid(e, block)
		if .Keeps_Wrappers not_in flags || !html.is_within(d.tree, start.node, up) {
			for first_in(e, up) == 0 && is_inline(e, up) && is_element(e, up) && is_editable(e, up) && step(e) {
				around := up_from(e, up)
				node_drop(e, up)
				up = around
			}
		}
		if is_empty && host_around(e, up) != 0 && !(is_host(e, up) && is_inline(e, up)) {
			break_add(e, up, 0)
		}
	}
	if is_text(e, end.node) && is_editable(e, end.node) {
		text_put(e, end.node, 0, end.offset, "")
	}
	at = starts(e)
	if .In_Line in flags {
		spaces_settle(e, at)
	} else {
		space_canonicalize(e, at.node, at.offset, false, order)
		at = ends(e)
		space_canonicalize(e, at.node, at.offset, false, order)
	}
	if .Keeps_Blocks in flags || start_block == 0 || end_block == 0 || start_block == end_block || !in_same_host(e, start_block, end_block) {
		collapse(e, flags)
		looks_restore(e, looks)
		return
	}
	blocks_merge(e, start_block, end_block, looks)
}

@(private = "file")
blocks_merge :: proc "contextless" (e: ^Edit, start_block, end_block: Id, looks: Kept) {
	d := e.d
	end_block := end_block
	if first := element_first(d, start_block); first != 0 && element_beside(d, first) == 0 && is_block_prop(e, first_in(e, start_block)) {
		node_drop(e, first_in(e, start_block))
	}
	mark := e.id_count
	records: []Record
	kid_towards :: proc "contextless" (e: ^Edit, up, id: Id) -> Id {
		return kid_with(e.d, up, id)
	}
	if is_inside(e, end_block, start_block) {
		select_at(e, in_front(e, kid_towards(e, start_block, end_block)))
		if first_in(e, end_block) == 0 {
			for up := up_from(e, end_block); is_editable(e, end_block) && up != start_block && first_in(e, up) == last_in(e, up) && step(e); up = up_from(e, end_block) {
				node_drop(e, end_block)
				end_block = up
			}
			if is_editable(e, end_block) {
				if is_block(e, end_block) && is_inline(e, before_it(e, end_block)) && is_inline(e, next_to(e, end_block)) {
					break_add(e, up_from(e, end_block), next_to(e, end_block))
				}
				node_drop(e, end_block)
			}
			looks_restore(e, looks)
			return
		}
		if is_block(e, first_in(e, end_block)) {
			looks_restore(e, looks)
			return
		}
		for at := first_in(e, end_block); at != 0 && step(e); at = next_to(e, at) {
			list_add(e, at)
			if is_tag(e, at, .Br) || !is_inline(e, next_to(e, at)) {
				break
			}
		}
		line := list_since(e, mark)
		if len(line) == 0 {
			return
		}
		records = values_record(e, ..line)
		for up := up_from(e, line[0]); up != start_block && step(e); {
			parent_split(e, ..line)
			if up_from(e, line[0]) == up {
				break
			}
			up = up_from(e, line[0])
		}
		if before := before_it(e, line[0]); is_tag(e, before, .Br) && is_editable(e, before) {
			node_drop(e, before)
		}
	} else if is_inside(e, start_block, end_block) {
		select_at(e, {start_block, node_length(d, start_block)})
		next := next_to(e, kid_towards(e, end_block, start_block))
		if is_inline(e, next) && is_tag(e, last_in(e, start_block), .Br) {
			node_drop(e, last_in(e, start_block))
		}
		if is_inline(e, next) {
			list_add(e, next)
			if after := next_to(e, next); !is_tag(e, next, .Br) && is_inline(e, after) {
				list_add(e, after)
			}
		}
		line := list_since(e, mark)
		records = values_record(e, ..line)
		for id in line {
			node_move(e, id, start_block, 0)
		}
	} else {
		select_at(e, {start_block, node_length(d, start_block)})
		if is_inline(e, first_in(e, end_block)) && is_tag(e, last_in(e, start_block), .Br) {
			node_drop(e, last_in(e, start_block))
		}
		records = values_record(e, ..kids_list(e, end_block))
		for first_in(e, end_block) != 0 && step(e) {
			node_move(e, first_in(e, end_block), start_block, 0)
		}
		for first_in(e, end_block) == 0 && up_from(e, end_block) != 0 && step(e) {
			up := up_from(e, end_block)
			node_drop(e, end_block)
			end_block = up
		}
	}
	// Lists that stand beside each other now become one.
	joins :: proc "contextless" (e: ^Edit, id: Id) -> bool {
		next := next_to(e, id)
		return is_list(e, id) && is_tag(e, next, tag_of(e, id)) && in_same_host(e, id, next)
	}
	for at := start_block; at != 0 && in_same_host(e, start_block, at) && step(e); {
		if !joins(e, at) {
			at = up_from(e, at)
			continue
		}
		next := next_to(e, at)
		for first_in(e, next) != 0 && step(e) {
			node_move(e, first_in(e, next), at, 0)
		}
		node_drop(e, next)
	}
	values_restore(e, records)
	if first_in(e, start_block) == 0 {
		break_add(e, start_block, 0)
	}
	breaks_drop_at_end(e, start_block)
	// Spaces that ended the one block and began the other are beside each other now.
	at := starts(e)
	before := at.node if is_text(e, at.node) && at.offset > 0 else text_beside(e, at, true)
	if before != 0 && is_space_char(char_at(e, before, node_length(d, before) - 1)) {
		space_canonicalize(e, at.node, at.offset, false, .Left)
	}
	looks_restore(e, looks)
}
