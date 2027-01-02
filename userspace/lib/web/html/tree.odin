#+vet !unused-procedures
package html

import "lib:encoding/charset"

// Makes the tree. https://html.spec.whatwg.org/multipage/parsing.html#tree-construction
// The names behind # here are places on that page.

DEPTH_MOST   :: 512 // our choice, as others have it: what is deeper stands beside its parent
@(private)
ACTIVE_MOST  :: 256 // our choice

// https://html.spec.whatwg.org/multipage/parsing.html#the-insertion-mode
@(private)
Mode :: enum u8 {
	Initial,
	Before_Html,
	Before_Head,
	In_Head,
	In_Head_Noscript,
	After_Head,
	In_Body,
	In_Text,
	In_Table,
	In_Caption,
	In_Column_Group,
	In_Table_Body,
	In_Row,
	In_Cell,
	In_Template,
	After_Body,
	In_Frameset,
	After_Frameset,
	After_After_Body,
	After_After_Frameset,
}

// What parsing one page takes, besides the Document. Some 11 KiB
Parser :: struct {
	using tokens:  Tokens,
	mode, original: Mode,
	open:          [DEPTH_MOST + 1]Id, // #the-stack-of-open-elements
	open_count:    int,
	active:        [ACTIVE_MOST]Id, // #the-list-of-active-formatting-elements. 0 is a marker
	active_count:  int,
	templates:     [DEPTH_MOST + 1]Mode,
	template_count: int,
	patches:       [PATCHES_MOST]Patch, // of those that are open
	patch_count:   int,
	marks:         Mark_Kinds, // what a <template for> can be for
	form:          Id,
	head:          Id, // #the-element-pointers
	host:          Id, // the element that a part of a page is for, or 0
	top:           Id, // what stands for the document
	script:        Id, // the one that waits to be run, or 0
	scripts:       bool, // they are run: #scripting-flag
	shadows:       bool, // a <template> can be a shadow tree: #allow-declarative-shadow-roots
	framed:        bool, // #frameset-ok-flag, the other way around
	foster:        bool, // #foster-parent
	line_skip:     bool, // an end of line at the start of a <pre> does not count
	over:          bool,
}

// Reads a page. The document has its memory, and nothing else is set. `said` is what the server says it is encoded in. With `scripts`
// this only gets ready, and `parse_on` reads.
parse :: proc "contextless" (p: ^Parser, d: ^Document, data: []u8, said := charset.Encoding.Unknown, scripts := false) {
	d.node_count, d.attr_count, d.used = 2, 0, 0
	d.nodes[0], d.nodes[ROOT] = {}, {}
	d.quirks, d.cut = false, false
	d.html, d.head, d.body = 0, 0, 0
	d.free, d.dead, d.serial = 0, 0, 0
	d.has_shadows, d.has_base, d.work = false, false, 0
	d.mark_count, d.marks_lost = 0, false
	p^ = {}
	p.d, p.shadows, p.top, p.marks = d, true, ROOT, ~{}
	input_take(d, data, said)
	p.end = d.used
	d.packed_used, d.packed_attrs = d.used, 0
	if p.scripts = scripts; scripts {
		d.serial = 1 // what is made while there is a parser can go as well
		return
	}
	parse_all(p)
	d.serial = 1
	d.packed_used, d.packed_attrs = d.used, d.attr_count
}

/*
Reads on to the end tag of a <script> and returns that, to be run if it is in the page, or to the end and returns 0.
https://html.spec.whatwg.org/multipage/parsing.html#scriptEndTag

In between a script can change the tree in any way, but what `held` gives must not be freed until the parser is over.
*/
parse_on :: proc "contextless" (p: ^Parser) -> Id {
	p.script = 0
	parse_all(p)
	return p.script
}

// The nodes from which the parser goes on, one after the other
held :: proc "contextless" (p: ^Parser, index: int) -> (id: Id, ok: bool) {
	index := index
	if p.over || p.d == nil {
		return
	}
	if index < p.open_count {
		return p.open[index], true
	}
	index -= p.open_count
	if index < p.active_count {
		return p.active[index], true // or 0, for a marker
	}
	index -= p.active_count
	switch index {
	case 0: return p.form, true
	case 1: return p.head, true
	case 2: return p.script, true
	}
	index -= 3
	if index < 3 * p.patch_count {
		patch := &p.patches[index / 3]
		return ([3]Id{patch.up, patch.start, patch.end})[index % 3], true
	}
	return
}

@(private)
parse_all :: proc "contextless" (p: ^Parser) {
	d := p.d
	for !p.over && p.script == 0 {
		p.cdata = p.open_count > 0 && d.nodes[adjusted(p)].space != .None
		p.nulls = p.cdata && !is_integration(d, adjusted(p))
		token_next(p)
		if p.line_skip {
			p.line_skip = false
			if s := &p.token.text; p.token.kind == .Text && s.count > 0 && d.bytes[s.at] == '\n' {
				s.at += 1
				s.count -= 1
			}
		}
		if p.token.kind == .Text && p.token.text.count == 0 {
			continue
		}
		for token_do(p) {} // it returns true to have it done again, in another mode
	}
}

// -- Nodes --

@(private)
current :: proc "contextless" (p: ^Parser) -> Id {
	return p.open[p.open_count - 1] if p.open_count > 0 else p.top
}

// #adjusted-current-node
@(private)
adjusted :: proc "contextless" (p: ^Parser) -> Id {
	return p.host if p.open_count == 1 && p.host != 0 else current(p)
}

@(private)
host_tag :: proc "contextless" (p: ^Parser) -> Tag {
	n := &p.d.nodes[p.host]
	return n.tag if n.space == .None else .Unknown
}

@(private)
current_tag :: proc "contextless" (p: ^Parser) -> Tag {
	return tag_at(p, p.open_count - 1)
}

// Of the open elements. A foreign one is Unknown, since no rule for HTML means it.
@(private)
tag_at :: proc "contextless" (p: ^Parser, place: int) -> Tag {
	if place < 0 {
		return .Unknown
	}
	n := &p.d.nodes[p.open[place]]
	return n.tag if n.space == .None else .Unknown
}

// Where something goes that is to be in this node
inside :: proc "contextless" (d: ^Document, id: Id) -> Id {
	n := &d.nodes[id]
	return n.content if n.kind == .Element && n.tag == .Template && n.space == .None else id
}

// #appropriate-place-for-inserting-a-node
@(private)
place_find :: proc "contextless" (p: ^Parser, target: Id) -> (parent, next: Id) {
	d := p.d
	n := &d.nodes[target]
	if !p.foster || n.space != .None {
		return inside_open(p, target)
	}
	#partial switch n.tag {
	case .Table, .Tbody, .Tfoot, .Thead, .Tr:
	case: return inside_open(p, target)
	}
	for i := p.open_count - 1; i >= 0; i -= 1 {
		#partial switch tag_at(p, i) {
		case .Template: return inside_open(p, p.open[i])
		case .Table:
			if table := p.open[i]; d.nodes[table].parent != 0 {
				return d.nodes[table].parent, table
			}
			return inside_open(p, p.open[max(i - 1, 0)])
		}
	}
	return p.open[0], 0
}

@(private)
push :: proc "contextless" (p: ^Parser, id: Id) {
	if p.open_count == DEPTH_MOST {
		p.open_count -= 1
	}
	p.open[p.open_count] = id
	p.open_count += 1
}

// Moves a node that was there before. A script may have put the place into that node, and then it stays where it is.
// https://dom.spec.whatwg.org/#concept-node-ensure-pre-insertion-validity
@(private)
move :: proc "contextless" (p: ^Parser, id, parent, next: Id) {
	if !p.scripts || !is_within(p.d, parent, id) {
		link(p.d, id, parent, next)
	}
}

// #insert-an-html-element
@(private)
insert :: proc "contextless" (p: ^Parser, space := Space.None) -> Id {
	t := &p.token
	id := node_new(p.d, {kind = .Element, tag = t.tag, space = space, text = t.name if t.tag == .Unknown else {}, attrs = t.attrs, attr_count = t.attr_count})
	if id == 0 {
		p.over = true
		return p.top
	}
	if p.open_count == DEPTH_MOST {
		p.open_count -= 1
	}
	parent, next := place_find(p, current(p))
	link(p.d, id, parent, next)
	push(p, id)
	return id
}

// #insert-a-comment, and the same for a processing instruction. Where it goes hardly depends on the mode.
@(private)
insert_aside :: proc "contextless" (p: ^Parser) {
	parent, next := place_find(p, current(p))
	#partial switch p.mode {
	case .Initial, .Before_Html, .After_After_Body, .After_After_Frameset: parent, next = p.top, 0
	case .After_Body: parent, next = p.open[0], 0
	}
	t := &p.token
	n := Node{kind = .Comment, text = t.text}
	if t.kind == .Instruction {
		n = {kind = .Instruction, text = t.text, attrs = pair_add(p.d, t.name, {})}
	}
	if id := node_new(p.d, n); id != 0 {
		link(p.d, id, parent, next)
	} else {
		p.over = true
	}
}

// Without room it is the last one, whatever that is.
@(private)
pair_add :: proc "contextless" (d: ^Document, first, second: Span) -> u32 {
	if d.attr_count == len(d.attrs) {
		d.cut = true
		return u32(max(d.attr_count - 1, 0))
	}
	d.attrs[d.attr_count] = {first, second}
	d.attr_count += 1
	return u32(d.attr_count - 1)
}

@(private)
insert_as :: proc "contextless" (p: ^Parser, tag: Tag) -> Id {
	kept := p.token
	p.token = {kind = .Start, tag = tag}
	id := insert(p)
	p.token = kept
	return id
}

@(private)
insert_void :: proc "contextless" (p: ^Parser) -> Id {
	id := insert(p)
	pop(p)
	return id
}

@(private)
pop :: proc "contextless" (p: ^Parser) {
	p.open_count = max(p.open_count - 1, 0)
}

// #insert-a-character
@(private)
insert_text :: proc "contextless" (p: ^Parser, s: Span) {
	d := p.d
	if s.count == 0 {
		return
	}
	parent, next := place_find(p, current(p))
	if parent == p.top {
		return
	}
	before := d.nodes[next].before if next != 0 else d.nodes[parent].last
	if before != 0 && d.nodes[before].kind == .Text { // it goes on
		old := &d.nodes[before].text
		if old.at + old.count == s.at {
			old.count += s.count
			return
		}
		if int(old.at + old.count) != d.used {
			start := u32(d.used)
			bytes_add(d, d.bytes[old.at:][:old.count])
			if d.cut {
				return
			}
			old.at = start
		}
		used := d.used
		bytes_add(d, d.bytes[s.at:][:s.count])
		old.count += u32(d.used - used)
		return
	}
	if id := node_new(d, {kind = .Text, text = s}); id != 0 {
		link(d, id, parent, next)
	} else {
		p.over = true
	}
}

// White space at the start of the token, which is taken away from it.
@(private)
space_split :: proc "contextless" (p: ^Parser) -> Span {
	s := p.token.text
	count := u32(0)
	for count < s.count && is_space(p.d.bytes[s.at + count]) {
		count += 1
	}
	p.token.text = {s.at + count, s.count - count}
	return {s.at, count}
}

// Adds what an element does not have yet.
@(private)
attrs_merge :: proc "contextless" (p: ^Parser, id: Id) {
	d := p.d
	n := &d.nodes[id]
	if p.token.attr_count == 0 {
		return
	}
	merged := Token{attrs = u32(d.attr_count)}
	for i in 0 ..< n.attr_count {
		attr_add(d, &merged, d.attrs[n.attrs + u32(i)])
	}
	for i in 0 ..< p.token.attr_count {
		attr_add(d, &merged, d.attrs[p.token.attrs + u32(i)])
	}
	n.attrs, n.attr_count = merged.attrs, merged.attr_count
}

// -- The open elements --

@(private)
In :: enum u8 {
	Any, // #has-an-element-in-scope
	List,
	Button,
	Table,
}

@(private)
scope_ends :: proc "contextless" (p: ^Parser, place: int, which: In) -> bool {
	n := &p.d.nodes[p.open[place]]
	if n.space != .None {
		return which != .Table && is_integration(p.d, p.open[place])
	}
	if which == .Table {
		return .Table_Scope in tag_properties[n.tag]
	}
	return .Scope in tag_properties[n.tag] || (which == .List && (n.tag == .Ol || n.tag == .Ul)) || (which == .Button && n.tag == .Button)
}

@(private)
has :: proc "contextless" (p: ^Parser, which: In, tags: ..Tag) -> bool {
	for i := p.open_count - 1; i >= 0; i -= 1 {
		at := tag_at(p, i)
		for tag in tags {
			if at == tag && tag != .Unknown {
				return true
			}
		}
		if scope_ends(p, i, which) {
			return false
		}
	}
	return false
}

@(private)
is_open :: proc "contextless" (p: ^Parser, tag: Tag) -> bool {
	for i in 0 ..< p.open_count {
		if tag_at(p, i) == tag {
			return true
		}
	}
	return false
}

// #generate-implied-end-tags
@(private)
implied_end :: proc "contextless" (p: ^Parser, but := Tag.Unknown, all := false) {
	for {
		tag := current_tag(p)
		if tag == but || (Property.Implied_All if all else Property.Implied) not_in tag_properties[tag] {
			return
		}
		pop(p)
	}
}

@(private)
pop_until :: proc "contextless" (p: ^Parser, tags: ..Tag) {
	for p.open_count > 0 {
		at := current_tag(p)
		pop(p)
		for tag in tags {
			if at == tag {
				return
			}
		}
	}
}

// #clear-the-stack-back-to-a-table-context, and the two like it
@(private)
clear_to :: proc "contextless" (p: ^Parser, tags: ..Tag) {
	for p.open_count > 1 {
		at := current_tag(p)
		if at == .Template || at == .Html {
			return
		}
		for tag in tags {
			if at == tag {
				return
			}
		}
		pop(p)
	}
}

// #close-a-p-element
@(private)
p_close :: proc "contextless" (p: ^Parser) {
	if has(p, .Button, .P) {
		implied_end(p, .P)
		pop_until(p, .P)
	}
}

@(private)
open_remove :: proc "contextless" (p: ^Parser, place: int) {
	copy(p.open[place:p.open_count - 1], p.open[place + 1:p.open_count])
	p.open_count -= 1
}

@(private)
open_find :: proc "contextless" (p: ^Parser, id: Id) -> int {
	for i := p.open_count - 1; i >= 0; i -= 1 {
		if p.open[i] == id {
			return i
		}
	}
	return -1
}

// -- The active formatting elements --

@(private)
active_remove :: proc "contextless" (p: ^Parser, place: int) {
	copy(p.active[place:p.active_count - 1], p.active[place + 1:p.active_count])
	p.active_count -= 1
}

@(private)
active_find :: proc "contextless" (p: ^Parser, id: Id) -> int {
	for i := p.active_count - 1; i >= 0; i -= 1 {
		if p.active[i] == id {
			return i
		}
	}
	return -1
}

// The last of that name behind the last marker
@(private)
active_named :: proc "contextless" (p: ^Parser, tag: Tag) -> int {
	for i := p.active_count - 1; i >= 0 && p.active[i] != 0; i -= 1 {
		if p.d.nodes[p.active[i]].tag == tag {
			return i
		}
	}
	return -1
}

@(private)
active_insert :: proc "contextless" (p: ^Parser, place: int, id: Id) {
	at := place
	if p.active_count == ACTIVE_MOST {
		active_remove(p, 0)
		at = max(at - 1, 0)
	}
	copy(p.active[at + 1:p.active_count + 1], p.active[at:p.active_count])
	p.active[at] = id
	p.active_count += 1
}

// #push-onto-the-list-of-active-formatting-elements, with at most three that are the same
@(private)
active_push :: proc "contextless" (p: ^Parser, id: Id) {
	alike, earliest := 0, 0
	for i := p.active_count - 1; i >= 0 && p.active[i] != 0; i -= 1 {
		if attrs_same(p.d, p.active[i], id) {
			alike += 1
			earliest = i
		}
	}
	if alike >= 3 {
		active_remove(p, earliest)
	}
	active_insert(p, p.active_count, id)
}

@(private)
attrs_same :: proc "contextless" (d: ^Document, a, b: Id) -> bool {
	x, y := &d.nodes[a], &d.nodes[b]
	if x.tag != y.tag || x.attr_count != y.attr_count {
		return false
	}
	for one in d.attrs[x.attrs:][:x.attr_count] {
		value, ok := attr(d, b, text_of(d, one.name))
		if !ok || value != text_of(d, one.value) {
			return false
		}
	}
	return true
}

@(private)
marker_add :: proc "contextless" (p: ^Parser) {
	active_insert(p, p.active_count, 0)
}

// #clear-the-list-of-active-formatting-elements-up-to-the-last-marker
@(private)
marker_clear :: proc "contextless" (p: ^Parser) {
	for p.active_count > 0 {
		p.active_count -= 1
		if p.active[p.active_count] == 0 {
			return
		}
	}
}

// #reconstruct-the-active-formatting-elements
@(private)
reconstruct :: proc "contextless" (p: ^Parser) {
	if p.active_count == 0 {
		return
	}
	i := p.active_count
	for i > 0 && p.active[i - 1] != 0 && open_find(p, p.active[i - 1]) < 0 {
		i -= 1
	}
	for ; i < p.active_count; i += 1 {
		made := clone(p.d, p.active[i])
		if made == 0 {
			p.over = true
			return
		}
		if p.open_count == DEPTH_MOST {
			p.open_count -= 1
		}
		parent, next := place_find(p, current(p))
		link(p.d, made, parent, next)
		push(p, made)
		p.active[i] = made
	}
}

// #adoption-agency-algorithm: </b> where other things have begun since <b>
@(private)
adopt :: proc "contextless" (p: ^Parser, tag: Tag) {
	d := p.d
	if current_tag(p) == tag && active_find(p, current(p)) < 0 {
		pop(p)
		return
	}
	for _ in 0 ..< 8 {
		listed := active_named(p, tag)
		if listed < 0 {
			end_other(p)
			return
		}
		formatting := p.active[listed]
		at := open_find(p, formatting)
		if at < 0 {
			active_remove(p, listed)
			return
		}
		for i := p.open_count - 1; i > at; i -= 1 {
			if scope_ends(p, i, .Any) {
				return
			}
		}
		block := at + 1 // the furthest one
		for block < p.open_count && (.Special not_in tag_properties[tag_at(p, block)]) {
			block += 1
		}
		if block == p.open_count {
			p.open_count = at
			active_remove(p, listed)
			return
		}
		furthest := p.open[block]
		ancestor := p.open[max(at - 1, 0)]
		mark := listed
		last := furthest
		inner := 0
		for i := block - 1; i > at; i -= 1 {
			inner += 1
			node := p.open[i]
			place := active_find(p, node)
			if inner > 3 && place >= 0 {
				active_remove(p, place)
				mark -= 1 if place < mark else 0
				place = -1
			}
			if place < 0 {
				open_remove(p, i)
				continue
			}
			made := clone(d, node)
			if made == 0 {
				p.over = true
				return
			}
			p.active[place], p.open[i] = made, made
			if last == furthest {
				mark = place + 1
			}
			move(p, last, made, 0)
			last = made
		}
		foster := p.foster
		p.foster = true // if the place is in a table
		parent, next := place_find(p, ancestor)
		p.foster = foster
		move(p, last, parent, next)
		made := clone(d, formatting)
		if made == 0 {
			p.over = true
			return
		}
		for d.nodes[furthest].first != 0 {
			link(d, d.nodes[furthest].first, made, 0)
		}
		link(d, made, furthest, 0)
		listed = active_find(p, formatting)
		active_remove(p, listed)
		mark -= 1 if listed < mark else 0
		active_insert(p, mark, made)
		open_remove(p, open_find(p, formatting))
		below := open_find(p, furthest) + 1
		copy(p.open[below + 1:p.open_count + 1], p.open[below:p.open_count])
		p.open[below] = made
		p.open_count += 1
	}
}

// -- Modes --

// #reset-the-insertion-mode-appropriately
@(private)
mode_reset :: proc "contextless" (p: ^Parser) {
	for i := p.open_count - 1; i >= 0; i -= 1 {
		tag := tag_at(p, i)
		is_last := i == 0 && p.host != 0
		tag = host_tag(p) if is_last else tag
		#partial switch tag {
		case .Td, .Th:
			if is_last {
				continue
			}
			p.mode = .In_Cell
		case .Tr:        p.mode = .In_Row
		case .Tbody, .Thead, .Tfoot: p.mode = .In_Table_Body
		case .Caption:   p.mode = .In_Caption
		case .Colgroup:  p.mode = .In_Column_Group
		case .Table:     p.mode = .In_Table
		case .Template:  p.mode = p.templates[max(p.template_count - 1, 0)]
		case .Head:
			if is_last {
				continue
			}
			p.mode = .In_Head
		case .Body:      p.mode = .In_Body
		case .Frameset:  p.mode = .In_Frameset
		case .Html:      p.mode = .Before_Head if p.head == 0 else .After_Head
		case: continue
		}
		return
	}
	p.mode = .In_Body
}

// #generic-raw-text-element-parsing-algorithm
@(private)
raw_begin :: proc "contextless" (p: ^Parser, raw: Raw) {
	insert(p)
	p.raw, p.raw_name = raw, tag_names[p.token.tag]
	p.original, p.mode = p.mode, .In_Text
}

@(private)
token_do :: proc "contextless" (p: ^Parser) -> (again: bool) {
	if p.over {
		return false
	}
	if p.token.kind == .Text && p.token.text.count == 0 {
		return false
	}
	if p.token.kind == .Comment || p.token.kind == .Instruction {
		insert_aside(p)
		return false
	}
	if p.open_count > 0 && p.d.nodes[adjusted(p)].space != .None && is_foreign_token(p) {
		return in_foreign(p)
	}
	return mode_do(p, p.mode)
}

@(private)
mode_do :: proc "contextless" (p: ^Parser, mode: Mode) -> (again: bool) {
	switch mode {
	case .Initial:          return in_initial(p)
	case .Before_Html:      return before_html(p)
	case .Before_Head:      return before_head(p)
	case .In_Head:          return in_head(p)
	case .In_Head_Noscript: return in_head_noscript(p)
	case .After_Head:       return after_head(p)
	case .In_Body:          return in_body(p)
	case .In_Text:          return in_text(p)
	case .In_Table:         return in_table(p)
	case .In_Caption:       return in_caption(p)
	case .In_Column_Group:  return in_column_group(p)
	case .In_Table_Body:    return in_table_body(p)
	case .In_Row:           return in_row(p)
	case .In_Cell:          return in_cell(p)
	case .In_Template:      return in_template(p)
	case .After_Body:       return after_body(p)
	case .In_Frameset:      return in_frameset(p)
	case .After_Frameset:   return after_frameset(p)
	case .After_After_Body:
		if p.token.kind == .Text && is_blank(p) || p.token.kind == .Doctype || (p.token.kind == .Start && p.token.tag == .Html) {
			return in_body(p)
		}
		if p.token.kind == .Finish {
			return finish(p)
		}
		p.mode = .In_Body
		return true
	case .After_After_Frameset:
		if p.token.kind == .Finish {
			return finish(p)
		}
		if p.token.kind == .Start && p.token.tag == .Noframes {
			return in_head(p)
		}
		if p.token.kind == .Text {
			spaces_insert(p)
		}
		return in_body(p) if p.token.kind == .Start && p.token.tag == .Html else false
	}
	return false
}

// #stop-parsing
@(private)
finish :: proc "contextless" (p: ^Parser) -> bool {
	p.over = true
	return false
}

@(private)
is_blank :: proc "contextless" (p: ^Parser) -> bool {
	for c in p.d.bytes[p.token.text.at:][:p.token.text.count] {
		if !is_space(c) {
			return false
		}
	}
	return true
}

@(private)
go :: proc "contextless" (p: ^Parser, mode: Mode) -> bool {
	p.mode = mode
	return true
}

// #the-initial-insertion-mode
@(private)
in_initial :: proc "contextless" (p: ^Parser) -> bool {
	if p.token.kind == .Text {
		space_split(p)
		if p.token.text.count == 0 {
			return false
		}
	}
	p.d.quirks = p.token.kind != .Doctype || is_quirky(p)
	if t := &p.token; t.kind == .Doctype {
		if id := node_new(p.d, {kind = .Doctype, text = t.name, attrs = pair_add(p.d, t.public, t.system)}); id != 0 {
			link(p.d, id, p.top, 0)
		}
	}
	return go(p, .Before_Html) && p.token.kind != .Doctype
}

@(private)
is_quirky :: proc "contextless" (p: ^Parser) -> bool {
	t := &p.token
	public, system := text_of(p.d, t.public), text_of(p.d, t.system)
	if t.forced || text_of(p.d, t.name) != "html" || same(system, "http://www.ibm.com/data/dtd/v11/ibmxhtml1-transitional.dtd") {
		return true
	}
	if !t.has_public {
		return false
	}
	@(static, rodata) all := [3]string{"-//W3O//DTD W3 HTML Strict 3.0//EN//", "-/W3C/DTD HTML 4.0 Transitional/EN", "HTML"}
	for name in all {
		if same(public, name) {
			return true
		}
	}
	@(static, rodata) begins := [?]string {
		"+//Silmaril//dtd html Pro v0r11 19970101//", "-//AS//DTD HTML 3.0 asWedit + extensions//",
		"-//AdvaSoft Ltd//DTD HTML 3.0 asWedit + extensions//", "-//IETF//DTD HTML 2.0 Level 1//",
		"-//IETF//DTD HTML 2.0 Level 2//", "-//IETF//DTD HTML 2.0 Strict Level 1//",
		"-//IETF//DTD HTML 2.0 Strict Level 2//", "-//IETF//DTD HTML 2.0 Strict//", "-//IETF//DTD HTML 2.0//",
		"-//IETF//DTD HTML 2.1E//", "-//IETF//DTD HTML 3.0//", "-//IETF//DTD HTML 3.2 Final//", "-//IETF//DTD HTML 3.2//",
		"-//IETF//DTD HTML 3//", "-//IETF//DTD HTML Level 0//", "-//IETF//DTD HTML Level 1//",
		"-//IETF//DTD HTML Level 2//", "-//IETF//DTD HTML Level 3//", "-//IETF//DTD HTML Strict Level 0//",
		"-//IETF//DTD HTML Strict Level 1//", "-//IETF//DTD HTML Strict Level 2//", "-//IETF//DTD HTML Strict Level 3//",
		"-//IETF//DTD HTML Strict//", "-//IETF//DTD HTML//", "-//Metrius//DTD Metrius Presentational//",
		"-//Microsoft//DTD Internet Explorer 2.0 HTML Strict//", "-//Microsoft//DTD Internet Explorer 2.0 HTML//",
		"-//Microsoft//DTD Internet Explorer 2.0 Tables//", "-//Microsoft//DTD Internet Explorer 3.0 HTML Strict//",
		"-//Microsoft//DTD Internet Explorer 3.0 HTML//", "-//Microsoft//DTD Internet Explorer 3.0 Tables//",
		"-//Netscape Comm. Corp.//DTD HTML//", "-//Netscape Comm. Corp.//DTD Strict HTML//",
		"-//O'Reilly and Associates//DTD HTML 2.0//", "-//O'Reilly and Associates//DTD HTML Extended 1.0//",
		"-//O'Reilly and Associates//DTD HTML Extended Relaxed 1.0//", "-//SQ//DTD HTML 2.0 HoTMetaL + extensions//",
		"-//SoftQuad Software//DTD HoTMetaL PRO 6.0::19990601::extensions to HTML 4.0//",
		"-//SoftQuad//DTD HoTMetaL PRO 4.0::19971010::extensions to HTML 4.0//", "-//Spyglass//DTD HTML 2.0 Extended//",
		"-//Sun Microsystems Corp.//DTD HotJava HTML//", "-//Sun Microsystems Corp.//DTD HotJava Strict HTML//",
		"-//W3C//DTD HTML 3 1995-03-24//", "-//W3C//DTD HTML 3.2 Draft//", "-//W3C//DTD HTML 3.2 Final//",
		"-//W3C//DTD HTML 3.2//", "-//W3C//DTD HTML 3.2S Draft//", "-//W3C//DTD HTML 4.0 Frameset//",
		"-//W3C//DTD HTML 4.0 Transitional//", "-//W3C//DTD HTML Experimental 19960712//",
		"-//W3C//DTD HTML Experimental 970421//", "-//W3C//DTD W3 HTML//", "-//W3O//DTD W3 HTML 3.0//",
		"-//WebTechs//DTD Mozilla HTML 2.0//", "-//WebTechs//DTD Mozilla HTML//",
	}
	for name in begins {
		if len(public) >= len(name) && same(public[:len(name)], name) {
			return true
		}
	}
	@(static, rodata) without_system := [2]string{"-//W3C//DTD HTML 4.01 Frameset//", "-//W3C//DTD HTML 4.01 Transitional//"}
	for name in without_system {
		if !t.has_system && len(public) >= len(name) && same(public[:len(name)], name) {
			return true
		}
	}
	return false
}

// #the-before-html-insertion-mode
@(private)
before_html :: proc "contextless" (p: ^Parser) -> bool {
	t := &p.token
	#partial switch t.kind {
	case .Doctype: return false
	case .Text:
		space_split(p)
		if t.text.count == 0 {
			return false
		}
	case .Start:
		if t.tag == .Html {
			p.d.html = insert(p)
			p.mode = .Before_Head
			return false
		}
	case .End:
		if t.tag != .Head && t.tag != .Body && t.tag != .Html && t.tag != .Br {
			return false
		}
	}
	p.d.html = insert_as(p, .Html)
	return go(p, .Before_Head)
}

// #the-before-head-insertion-mode
@(private)
before_head :: proc "contextless" (p: ^Parser) -> bool {
	t := &p.token
	#partial switch t.kind {
	case .Doctype: return false
	case .Text:
		space_split(p)
		if t.text.count == 0 {
			return false
		}
	case .Start:
		if t.tag == .Html {
			return in_body(p)
		}
		if t.tag == .Head {
			p.head = insert(p)
			p.d.head = p.head
			p.mode = .In_Head
			return false
		}
	case .End:
		if t.tag != .Head && t.tag != .Body && t.tag != .Html && t.tag != .Br {
			return false
		}
	}
	p.head = insert_as(p, .Head)
	p.d.head = p.head
	return go(p, .In_Head)
}

// #parsing-main-inhead
@(private)
in_head :: proc "contextless" (p: ^Parser) -> bool {
	t := &p.token
	#partial switch t.kind {
	case .Doctype: return false
	case .Text:
		insert_text(p, space_split(p))
		if t.text.count == 0 {
			return false
		}
	case .Start:
		#partial switch t.tag {
		case .Html: return in_body(p)
		case .Base, .Basefont, .Bgsound, .Link, .Meta:
			insert_void(p)
			return false
		case .Title:
			raw_begin(p, .References)
			return false
		case .Noframes, .Style:
			raw_begin(p, .Plain)
			return false
		case .Noscript:
			if p.scripts {
				raw_begin(p, .Plain)
				return false
			}
			insert(p)
			p.mode = .In_Head_Noscript
			return false
		case .Script:
			raw_begin(p, .Script)
			return false
		case .Template:
			if !shadow_begin(p) && !patch_begin(p) {
				insert(p)
			}
			marker_add(p)
			p.framed = true
			p.mode = .In_Template
			template_push(p, .In_Template)
			return false
		case .Head: return false
		}
	case .End:
		#partial switch t.tag {
		case .Head:
			pop(p)
			p.mode = .After_Head
			return false
		case .Body, .Html, .Br:
		case .Template:
			if is_open(p, .Template) {
				implied_end(p, all = true)
				template_end(p)
			}
			return false
		case: return false
		}
	}
	pop(p)
	return go(p, .After_Head)
}

/*
A <template> that says that what is in it is the shadow tree of the element around, and stands nowhere itself. `innerHTML`
does not do that. False if it is one like any other.
https://html.spec.whatwg.org/multipage/parsing.html#parsing-main-inhead:attr-template-shadowrootmode
*/
@(private)
shadow_begin :: proc "contextless" (p: ^Parser) -> bool {
	d, t := p.d, &p.token
	flags := Shadow_Flags{.Declared}
	is_declared := false
	for a in d.attrs[t.attrs:][:t.attr_count] {
		switch text_of(d, a.name) {
		case "shadowrootmode":
			value := text_of(d, a.value)
			is_closed := same(value, "closed")
			is_declared = is_closed || same(value, "open")
			flags += {.Closed} if is_closed else {}
		case "shadowrootdelegatesfocus": flags += {.Delegates}
		case "shadowrootclonable":       flags += {.Clonable}
		case "shadowrootserializable":   flags += {.Serializable}
		}
	}
	host := current(p)
	if !is_declared || !p.shadows || d.nodes[host].shadow != 0 || !can_host(d, host) {
		return false
	}
	id := node_new(d, {kind = .Element, tag = .Template, attrs = t.attrs, attr_count = t.attr_count})
	if id == 0 {
		p.over = true
		return true
	}
	shadow_set(d, host, d.nodes[id].content, flags)
	push(p, id)
	return true
}

@(private)
shadow_end :: proc "contextless" (p: ^Parser, id: Id) {
	if host := host_of(p.d, inside(p.d, id)); host != 0 {
		slots_assign(p.d, host)
	}
}

// Leaves the innermost <template> that is open.
@(private)
template_end :: proc "contextless" (p: ^Parser) {
	template := Id(0)
	for i := p.open_count - 1; i >= 0 && template == 0; i -= 1 {
		template = p.open[i] if tag_at(p, i) == .Template else 0
	}
	shadow_end(p, template)
	pop_until(p, .Template)
	patch_end(p, template)
	marker_clear(p)
	p.template_count = max(p.template_count - 1, 0)
	mode_reset(p)
}

@(private)
template_push :: proc "contextless" (p: ^Parser, mode: Mode) {
	if p.template_count < len(p.templates) {
		p.templates[p.template_count] = mode
		p.template_count += 1
	}
}

// #parsing-main-inheadnoscript
@(private)
in_head_noscript :: proc "contextless" (p: ^Parser) -> bool {
	t := &p.token
	#partial switch t.kind {
	case .Doctype: return false
	case .Text:
		insert_text(p, space_split(p))
		if t.text.count == 0 {
			return false
		}
	case .Start:
		#partial switch t.tag {
		case .Html: return in_body(p)
		case .Basefont, .Bgsound, .Link, .Meta, .Noframes, .Style: return in_head(p)
		case .Head, .Noscript: return false
		}
	case .End:
		if t.tag == .Noscript {
			pop(p)
			p.mode = .In_Head
			return false
		}
		if t.tag != .Br {
			return false
		}
	}
	pop(p)
	return go(p, .In_Head)
}

// #the-after-head-insertion-mode
@(private)
after_head :: proc "contextless" (p: ^Parser) -> bool {
	t := &p.token
	#partial switch t.kind {
	case .Doctype: return false
	case .Text:
		insert_text(p, space_split(p))
		if t.text.count == 0 {
			return false
		}
	case .Start:
		#partial switch t.tag {
		case .Html: return in_body(p)
		case .Body:
			p.d.body = insert(p)
			p.framed = true
			p.mode = .In_Body
			return false
		case .Frameset:
			insert(p)
			p.mode = .In_Frameset
			return false
		case .Base, .Basefont, .Bgsound, .Link, .Meta, .Noframes, .Script, .Style, .Template, .Title:
			push(p, p.head)
			in_head(p)
			if at := open_find(p, p.head); at >= 0 {
				open_remove(p, at)
			}
			return false
		case .Head: return false
		}
	case .End:
		if t.tag == .Template {
			return in_head(p)
		}
		if t.tag != .Body && t.tag != .Html && t.tag != .Br {
			return false
		}
	}
	p.d.body = insert_as(p, .Body)
	p.framed = false
	return go(p, .In_Body)
}

// #parsing-main-incdata
@(private)
in_text :: proc "contextless" (p: ^Parser) -> bool {
	#partial switch p.token.kind {
	case .Text: insert_text(p, p.token.text)
	case .Finish:
		pop(p)
		return go(p, p.original)
	case .End:
		if p.scripts && current_tag(p) == .Script {
			p.script = current(p)
		}
		pop(p)
		p.mode = p.original
	}
	return false
}
