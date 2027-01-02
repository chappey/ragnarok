package html

import "lib:text/utf8"

/*
A <template for="name"> brings new content for a place that came before it: <?marker name="name"?>, or all from
<?start name="name"?> to its <?end?>. It stands nowhere itself, and what is in it goes right to that place.
https://html.spec.whatwg.org/multipage/parsing.html#parsing-main-inhead
*/

PATCHES_MOST :: 64 // our choice: in one another. What is deeper is a <template> like any other
MARKS_MOST   :: 8192 // our choice: with more of them each <template for> goes through the tree

@(private)
Patch :: struct {
	template:   Id,
	up:         Id, // where its content goes, also if a script moves the marks
	start, end: Id, // both the same for a <?marker?>, and `end` is 0 if all to the end of `up` was meant
}

// Which instructions count
Mark_Kinds :: bit_set[Mark_Kind; u8]
Mark_Kind :: enum u8 {
	Marker,
	Start,
	End,
}

@(private="file")
mark_kind :: proc "contextless" (p: ^Parser, id: Id) -> (kind: Mark_Kind, ok: bool) {
	(p.d.nodes[id].kind == .Instruction) or_return
	target, _ := pair_of(p.d, id)
	switch target {
	case "marker": kind = .Marker
	case "start":  kind = .Start
	case "end":    kind = .End
	case: return
	}
	return kind, kind in p.marks
}

// Keeps in mind that there is a new instruction, if it can be the start of a place.
@(private)
mark_note :: proc "contextless" (d: ^Document, id: Id) {
	if target, _ := pair_of(d, id); target != "marker" && target != "start" {
		return
	}
	if d.mark_count == MARKS_MOST && !d.marks_lost {
		d.mark_count = 0
		for r in d.marks {
			if find(d, r) != 0 {
				d.marks[d.mark_count] = r
				d.mark_count += 1
			}
		}
	}
	if d.mark_count == MARKS_MOST {
		d.marks_lost = true
		return
	}
	d.marks[d.mark_count] = ref_of(d, id)
	d.mark_count += 1
}

// The first instruction in `scope` that begins a place with this name, or 0
@(private="file")
mark_find :: proc "contextless" (p: ^Parser, scope: Id, name: string) -> (found: Id) {
	is_it :: proc "contextless" (p: ^Parser, id: Id, name: string) -> bool {
		kind, is_mark := mark_kind(p, id)
		return is_mark && kind != .End && pseudo_is(text_of(p.d, p.d.nodes[id].text), "name", name)
	}
	d := p.d
	if !d.marks_lost {
		count := 0
		d.work += d.mark_count / 8
		for r in d.marks[:d.mark_count] {
			id := find(d, r)
			if id == 0 || d.nodes[id].parent == 0 || !is_it(p, id, name) {
				continue
			}
			up := d.nodes[id].parent
			for up != 0 && up != scope {
				up = d.nodes[up].parent
			}
			if up == scope {
				found = id
				count += 1
			}
		}
		if count < 2 {
			return found
		}
	}
	// A script can have changed their order, so the tree says which is the first.
	for at := following(d, scope, scope); at != 0; at = following(d, at, scope) {
		d.work += 1
		if is_it(p, at, name) {
			return at
		}
	}
	return 0
}

// Begins with the <template> in the token. False if it has no place to go to, and then it is one like any other.
@(private)
patch_begin :: proc "contextless" (p: ^Parser) -> bool {
	d, t := p.d, &p.token
	name := ""
	for a in d.attrs[t.attrs:][:t.attr_count] {
		if text_of(d, a.name) == "for" {
			name = text_of(d, a.value)
		}
	}
	if name == "" || d.mark_count == 0 || p.marks == {} || p.patch_count == PATCHES_MOST || p.open_count >= DEPTH_MOST - 1 {
		return false
	}
	scope, _ := place_find(p, current(p))
	if p.host == 0 && scope == d.body && d.nodes[scope].parent != 0 { // so that it can be for the <head>
		scope = d.nodes[scope].parent
	}
	start := mark_find(p, scope, name)
	if start == 0 {
		return false
	}
	kind, _ := mark_kind(p, start)
	id := node_new(d, {kind = .Element, tag = .Template, attrs = t.attrs, attr_count = t.attr_count})
	if id == 0 {
		p.over = true
		return true
	}
	patch := Patch{id, d.nodes[start].parent, start, start}
	if kind == .Start {
		patch.end = end_find(p, start)
		for at := d.nodes[start].next; at != patch.end; {
			next := d.nodes[at].next
			unlink(d, at) // and not freed, as the parser or a script may still have it
			d.work += 1
			at = next
		}
		if p.host == 0 && p.top == ROOT {
			roots_find(d)
		}
	}
	p.patches[p.patch_count] = patch
	p.patch_count += 1
	push(p, id)
	return true
}

// The <?end?> that belongs to a <?start?>, whatever its name, or 0
@(private="file")
end_find :: proc "contextless" (p: ^Parser, start: Id) -> Id {
	depth := 0
	for at := p.d.nodes[start].next; at != 0; at = p.d.nodes[at].next {
		p.d.work += 1
		kind, is_mark := mark_kind(p, at)
		switch {
		case !is_mark:
		case kind == .Start: depth += 1
		case kind == .End:
			if depth == 0 {
				return at
			}
			depth -= 1
		}
	}
	return 0
}

// Where something goes that is to be in this open element
@(private)
inside_open :: proc "contextless" (p: ^Parser, id: Id) -> (parent, next: Id) {
	for i := p.patch_count - 1; i >= 0; i -= 1 {
		if patch := &p.patches[i]; patch.template == id {
			return patch.up, patch.end if p.d.nodes[patch.end].parent == patch.up else 0
		}
	}
	return inside(p.d, id), 0
}

// The marks go once all is there, and the <template> that nobody ever saw. It is not open any more.
@(private)
patch_end :: proc "contextless" (p: ^Parser, template: Id) {
	if p.patch_count == 0 || p.patches[p.patch_count - 1].template != template {
		return
	}
	p.patch_count -= 1
	patch := p.patches[p.patch_count]
	unlink(p.d, patch.start)
	if patch.end != 0 {
		unlink(p.d, patch.end)
	}
	tree_free(p.d, template)
}

// Whether the data of an instruction has this attribute with this value
@(private="file")
pseudo_is :: proc "contextless" (data, name, value: string) -> bool {
	if len(data) < len(name) + len(value) + 3 { // a reference is never shorter than what it means
		return false
	}
	if first := len(name) + 2; data[:len(name)] == name && data[len(name):first] == "=\"" { // as nearly all are, and most have another name
		for i in 0 ..< len(value) {
			if data[first + i] == '&' {
				break
			}
			if data[first + i] != value[i] {
				return false
			}
		}
	}
	all: [ATTRS_EACH_MOST]Attr = ---
	for a in all[:pseudos_read(data, all[:])] {
		if part_of(data, a.name) != name {
			continue
		}
		text, left := part_of(data, a.value), value
		for len(text) > 0 {
			c, size := rune(text[0]), 1
			bytes: [4]u8 = {text[0], 0, 0, 0}
			wide := 1
			if c == '&' {
				c, size = reference_read(text)
				bytes, wide = utf8.encode_rune(c)
			}
			if size == 0 || len(left) < wide || left[:wide] != string(bytes[:wide]) {
				return false
			}
			text, left = text[size:], left[wide:]
		}
		return left == ""
	}
	return false
}
