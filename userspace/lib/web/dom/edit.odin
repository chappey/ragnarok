#+vet !unused-procedures
package dom

import "lib:web/css"
import "lib:web/html"
import "lib:web/js"
import "lib:web/page"

/*
What `document.execCommand` works with: which nodes can be edited and seen, what is in the selection, and lists of nodes.
https://w3c.github.io/editing/docs/execCommand/, whose words are followed closely, as pages rely on what comes out. It is old:
where all browsers do something else by now, so does this, as with links, which are not made of an address that is typed.

The commands are in edit_command.odin, what they do to the looks of text in edit_value.odin, and to blocks in edit_block.odin.
No script runs during a command, and no node is freed, so all of it can hold numbers of nodes. What goes wrong is noted in
`Edit.failed`: then nothing changes any more, each loop ends at its next step, and the native says so.
*/

@(private)
EDIT_IDS_MOST     :: 1 << 16 // our choice: nodes in all lists that are in use at once
@(private)
EDIT_RECORDS_MOST :: 1 << 13 // our choice
@(private)
EDIT_VALUES_MOST  :: 1 << 11 // our choice: different ones during one command
@(private)
EDIT_BYTES_MOST   :: 1 << 17 // our choice: what those take

@(private)
Edit :: struct {
	d:            ^Dom,
	range:        ^js.Host, // what is selected, or nil
	failed:       bool,
	is_asked:     bool, // a value is given that the command asks for, and not one that was there before
	carried:      bool, // some node was moved with what is selected in it
	changed:      bool, // an attribute, which Dom.version does not tell
	ids:          [EDIT_IDS_MOST]Id, // lists, each behind the one that was begun before it
	id_count:     int,
	records:      [EDIT_RECORDS_MOST]Record,
	record_count: int,
	values:       [EDIT_VALUES_MOST]html.Span, // of `bytes`. 0 is none
	value_count:  int,
	bytes:        [EDIT_BYTES_MOST]u8,
	byte_count:   int,
	marks:        [(page.NODES_MOST + 63) / 64]u64, // for `insertParagraph`, and otherwise empty
}

@(private)
g_edit: Edit

// What a Dom keeps of this from one command to the next
@(private)
Editing :: struct {
	with_css:   bool, // `styleWithCSS`
	makes_p:    bool, // `defaultParagraphSeparator` is p, and not div
	design:     bool, // `document.designMode` is on
	at:         [2]Spot, // where these are for: they are forgotten as soon as something else is selected
	known, on:  bit_set[Command; u64], // what the next text will be, although nothing there is
	values:     [Kept_Value]Value, // the same as text, or UNDEFINED
}

@(private)
Kept_Value :: enum u8 {
	Link,
	Font,
	Size,
	Color,
	Back,
}

@(private)
editing_open :: proc "contextless" (d: ^Dom) {
	d.editing = {}
	for &v in d.editing.values {
		v = js.UNDEFINED
	}
}

@(private)
editing_mark :: proc "contextless" (d: ^Dom) {
	for v in d.editing.values {
		js.vm_mark(&d.vm, v)
	}
}

// -- Steps and lists --

// For each round of a loop. False once the script has no fuel left, or something else went wrong.
@(private)
step :: proc "contextless" (e: ^Edit, cost := 1) -> bool {
	return !e.failed && check(e, js.burn(&e.d.vm, cost))
}

@(private)
check :: proc "contextless" (e: ^Edit, ok: bool) -> bool {
	e.failed |= !ok
	return ok
}

@(private)
list_add :: proc "contextless" (e: ^Edit, id: Id) {
	if e.failed {
		return
	}
	if e.id_count == EDIT_IDS_MOST {
		check(e, js.throw_range(&e.d.vm, "Too much is selected"))
		return
	}
	e.ids[e.id_count] = id
	e.id_count += 1
}

// What was added since then. It is there until `id_count` is set back.
@(private)
list_since :: proc "contextless" (e: ^Edit, mark: int) -> []Id {
	return e.ids[mark:max(mark, e.id_count)]
}

@(private)
is_among :: proc "contextless" (e: ^Edit, list: []Id, id: Id) -> bool {
	spend(e.d, len(list) >> 3)
	for one in list {
		if one == id {
			return id != 0
		}
	}
	return false
}

@(private)
kids_list :: proc "contextless" (e: ^Edit, up: Id) -> []Id {
	mark := e.id_count
	for at := first_in(e, up); at != 0 && step(e); at = next_to(e, at) {
		list_add(e, at)
	}
	return list_since(e, mark)
}

// -- Nodes. 0 stands for none, about which nothing is true --

@(private)
node :: #force_inline proc "contextless" (e: ^Edit, id: Id) -> ^html.Node {
	return &e.d.tree.nodes[id]
}

@(private)
up_from :: #force_inline proc "contextless" (e: ^Edit, id: Id) -> Id {
	return node(e, id).parent
}

@(private)
first_in :: #force_inline proc "contextless" (e: ^Edit, id: Id) -> Id {
	return node(e, id).first
}

@(private)
last_in :: #force_inline proc "contextless" (e: ^Edit, id: Id) -> Id {
	return node(e, id).last
}

@(private)
next_to :: #force_inline proc "contextless" (e: ^Edit, id: Id) -> Id {
	return node(e, id).next
}

@(private)
before_it :: #force_inline proc "contextless" (e: ^Edit, id: Id) -> Id {
	return node(e, id).before
}

// The child with that number, or 0, also for a number below 0
@(private)
child :: proc "contextless" (e: ^Edit, up: Id, index: int) -> Id {
	return kid_at(e.d, up, index) if index >= 0 && up != 0 else 0
}

@(private)
is_text :: #force_inline proc "contextless" (e: ^Edit, id: Id) -> bool {
	return id != 0 && node(e, id).kind == .Text
}

@(private)
is_element :: #force_inline proc "contextless" (e: ^Edit, id: Id) -> bool {
	return id != 0 && node(e, id).kind == .Element
}

@(private)
is_html :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	return is_element(e, id) && is_html_element(e.d, id)
}

// Unknown also if it is no element of HTML
@(private)
tag_of :: proc "contextless" (e: ^Edit, id: Id) -> html.Tag {
	return node(e, id).tag if is_html(e, id) else .Unknown
}

@(private)
is_tag :: proc "contextless" (e: ^Edit, id: Id, tags: ..html.Tag) -> bool {
	tag := tag_of(e, id)
	for one in tags {
		if one == tag {
			return tag != .Unknown
		}
	}
	return false
}

@(private)
is_list :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	return is_tag(e, id, .Ol, .Ul)
}

@(private)
Trait :: enum u8 {
	Apart, // "prohibited paragraph child"
	Holds_Text, // "element with inline contents"
	Format, // what `removeFormat` takes away
	Block, // "formattable block name"
	Line, // "non-list single-line container"
	Item, // the other single-line containers
	Heading,
	Table, // it takes no text
	Table_Part, // what can be in a table
	Modifies, // "modifiable element", if it has few attributes
}

@(private)
Traits :: bit_set[Trait; u16]

@(private, rodata)
TRAITS := #partial [html.Tag]Traits {
	.A          = {.Holds_Text, .Modifies},
	.Abbr       = {.Holds_Text, .Format},
	.Acronym    = {.Holds_Text, .Format},
	.Address    = {.Apart, .Block, .Line},
	.Article    = {.Apart, .Block},
	.Aside      = {.Apart, .Block},
	.B          = {.Holds_Text, .Format, .Modifies},
	.Bdi        = {.Holds_Text, .Format},
	.Bdo        = {.Holds_Text, .Format},
	.Big        = {.Holds_Text, .Format},
	.Blockquote = {.Apart, .Block},
	.Caption    = {.Apart, .Table_Part},
	.Center     = {.Apart},
	.Cite       = {.Holds_Text, .Format},
	.Code       = {.Holds_Text, .Format},
	.Col        = {.Apart, .Table_Part},
	.Colgroup   = {.Apart, .Table, .Table_Part},
	.Dd         = {.Apart, .Block, .Item},
	.Details    = {.Apart},
	.Dfn        = {.Holds_Text, .Format},
	.Dir        = {.Apart},
	.Div        = {.Apart, .Block, .Line},
	.Dl         = {.Apart},
	.Dt         = {.Apart, .Block, .Item},
	.Em         = {.Holds_Text, .Format, .Modifies},
	.Fieldset   = {.Apart},
	.Figcaption = {.Apart},
	.Figure     = {.Apart},
	.Font       = {.Holds_Text, .Format, .Modifies},
	.Footer     = {.Apart, .Block},
	.Form       = {.Apart},
	.H1         = {.Apart, .Holds_Text, .Block, .Line, .Heading},
	.H2         = {.Apart, .Holds_Text, .Block, .Line, .Heading},
	.H3         = {.Apart, .Holds_Text, .Block, .Line, .Heading},
	.H4         = {.Apart, .Holds_Text, .Block, .Line, .Heading},
	.H5         = {.Apart, .Holds_Text, .Block, .Line, .Heading},
	.H6         = {.Apart, .Holds_Text, .Block, .Line, .Heading},
	.Header     = {.Apart, .Block},
	.Hgroup     = {.Apart, .Block},
	.Hr         = {.Apart},
	.I          = {.Holds_Text, .Format, .Modifies},
	.Ins        = {.Format},
	.Kbd        = {.Holds_Text, .Format},
	.Li         = {.Apart, .Item},
	.Listing    = {.Apart, .Holds_Text, .Line},
	.Mark       = {.Holds_Text, .Format},
	.Marquee    = {.Holds_Text},
	.Menu       = {.Apart},
	.Nav        = {.Apart, .Block},
	.Nobr       = {.Holds_Text, .Format},
	.Ol         = {.Apart},
	.P          = {.Apart, .Holds_Text, .Block, .Line},
	.Plaintext  = {.Apart},
	.Pre        = {.Apart, .Holds_Text, .Block, .Line},
	.Q          = {.Holds_Text, .Format},
	.Rp         = {.Holds_Text},
	.Rt         = {.Holds_Text},
	.Ruby       = {.Holds_Text},
	.S          = {.Holds_Text, .Format, .Modifies},
	.Samp       = {.Holds_Text, .Format},
	.Section    = {.Apart, .Block},
	.Small      = {.Holds_Text, .Format},
	.Span       = {.Holds_Text, .Format, .Modifies},
	.Strike     = {.Holds_Text, .Format, .Modifies},
	.Strong     = {.Holds_Text, .Format, .Modifies},
	.Sub        = {.Holds_Text, .Format, .Modifies},
	.Summary    = {.Apart},
	.Sup        = {.Holds_Text, .Format, .Modifies},
	.Table      = {.Apart, .Table},
	.Tbody      = {.Apart, .Table, .Table_Part},
	.Td         = {.Apart, .Table_Part},
	.Tfoot      = {.Apart, .Table, .Table_Part},
	.Th         = {.Apart, .Table_Part},
	.Thead      = {.Apart, .Table, .Table_Part},
	.Tr         = {.Apart, .Table, .Table_Part},
	.Tt         = {.Holds_Text, .Format},
	.U          = {.Holds_Text, .Format, .Modifies},
	.Ul         = {.Apart},
	.Var        = {.Holds_Text, .Format},
	.Xmp        = {.Apart, .Holds_Text, .Line},
}

@(private)
has_trait :: proc "contextless" (e: ^Edit, id: Id, trait: Trait) -> bool {
	return trait in TRAITS[tag_of(e, id)]
}

@(private)
text_at :: proc "contextless" (e: ^Edit, id: Id) -> string {
	return html.text_of(e.d.tree, node(e, id).text) if is_text(e, id) else ""
}

// The character at that place of a text, or 0. Only what is ASCII and the no-break space are of interest.
@(private)
char_at :: proc "contextless" (e: ^Edit, id: Id, offset: int) -> rune {
	text := text_at(e, id)
	spend(e.d, len(text) >> 6)
	at, ok := byte_at(text, offset)
	if offset < 0 || !ok || at >= len(text) {
		return 0
	}
	if text[at] == 0xC2 && at + 1 < len(text) && text[at + 1] == 0xA0 {
		return 0xA0
	}
	return rune(text[at]) if text[at] < 0x80 else 0xFFFD
}

@(private)
is_blank_text :: proc "contextless" (text: string, line_feeds := true) -> bool {
	for c in transmute([]u8)text {
		if c != ' ' && c != '\t' && c != '\r' && (c != '\n' || !line_feeds) {
			return false
		}
	}
	return true
}

// -- How they look --

// The style of an element as it is now, without finding out where anything is. nil if it is not in the page, or not shown.
@(private)
look_of :: proc "contextless" (e: ^Edit, id: Id) -> ^css.Style {
	d := e.d
	if d.sheets_due || d.trees_due || !d.view.c.is_made {
		look_now(d)
	}
	spend(d, page.styles_refresh(d.view))
	return page.style_of(d.view, id)
}

@(private)
is_hidden_itself :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	if !is_element(e, id) {
		return false
	}
	s := look_of(e, id)
	return s != nil && s.word[.Display] == .None
}

@(private)
is_inline_word :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	if !is_element(e, id) {
		return false
	}
	s := look_of(e, id)
	return s.word[.Display] == .Inline if s != nil else !has_trait(e, id, .Apart)
}

// "block node"
@(private)
is_block :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	#partial switch node(e, id).kind {
	case .Document, .Fragment: return id != 0
	case .Element:
		s := look_of(e, id)
		if s == nil {
			return has_trait(e, id, .Apart)
		}
		#partial switch s.word[.Display] {
		case .Inline, .Inline_Block, .Inline_Table, .None: return false
		}
		return true
	}
	return false
}

@(private)
is_inline :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	return id != 0 && !is_block(e, id)
}

// How the text in an element breaks
@(private)
white_space :: proc "contextless" (e: ^Edit, up: Id) -> css.Word {
	s := look_of(e, up) if is_element(e, up) else nil
	return s.word[.White_Space] if s != nil else .Normal
}

@(private)
is_pre :: proc "contextless" (word: css.Word) -> bool {
	return word == .Pre || word == .Pre_Wrap || word == .Break_Spaces
}

/*
Whether something stands beside a <br> on the line that it ends, or on the one that it begins. The specification asks how high
the block is with and without it; the same can be told from the tree, and nothing has to be laid out.
*/
@(private = "file")
line_has :: proc "contextless" (e: ^Edit, br: Id, back: bool) -> bool {
	at := br
	outer: for step(e) {
		next := before_it(e, at) if back else next_to(e, at)
		for next == 0 {
			at = up_from(e, at)
			if at == 0 || !is_inline_word(e, at) {
				return false
			}
			next = before_it(e, at) if back else next_to(e, at)
		}
		at = next
		for step(e) {
			if is_text(e, at) {
				text := text_at(e, at)
				space := white_space(e, up_from(e, at))
				if !is_pre(space) {
					for back && text != "" && (text[len(text) - 1] == ' ' || text[len(text) - 1] == '\t') {
						text = text[:len(text) - 1]
					}
					if is_blank_text(text, space != .Pre_Line) {
						continue outer
					}
				}
				if text == "" {
					continue outer
				}
				return !back || is_pre(space) == false && space != .Pre_Line || text[len(text) - 1] != '\n'
			}
			if !is_element(e, at) {
				continue outer
			}
			if is_tag(e, at, .Br) {
				return !back
			}
			s := look_of(e, at)
			if s == nil || s.word[.Display] == .None || s.word[.Float] != .None || s.word[.Position] == .Absolute || s.word[.Position] == .Fixed {
				continue outer
			}
			if s.word[.Display] != .Inline {
				return !is_block(e, at)
			}
			if is_tag(e, at, .Img) {
				return true
			}
			inner := last_in(e, at) if back else first_in(e, at)
			if inner == 0 {
				continue outer
			}
			at = inner
		}
	}
	return false
}

@(private)
is_collapsed_break :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	return is_tag(e, id, .Br) && !line_has(e, id, false)
}

@(private)
is_extraneous_break :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	if !is_tag(e, id, .Br) || is_tag(e, up_from(e, id), .Li) && before_it(e, id) == 0 && next_to(e, id) == 0 {
		return false
	}
	return !line_has(e, id, false) && line_has(e, id, true)
}

// "whitespace node"
@(private)
is_space_node :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	if !is_text(e, id) {
		return false
	}
	text := text_at(e, id)
	if text == "" {
		return true
	}
	up := up_from(e, id)
	spend(e.d, len(text) >> 6)
	if !is_blank_text(text) || !is_element(e, up) {
		return false
	}
	#partial switch white_space(e, up) {
	case .Normal, .Nowrap: return true
	case .Pre_Line:        return is_blank_text(text, false)
	}
	return false
}

@(private = "file")
is_in_hidden :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	for at := id; at != 0; at = up_from(e, at) {
		if is_hidden_itself(e, at) {
			return true
		}
	}
	return false
}

// The one in front of a node in the order of the tree
@(private)
node_back :: proc "contextless" (e: ^Edit, id: Id) -> Id {
	at := before_it(e, id)
	if at == 0 {
		return up_from(e, id) if is_element(e, up_from(e, id)) else 0
	}
	for last_in(e, at) != 0 && step(e) {
		at = last_in(e, at)
	}
	return at
}

// "collapsed whitespace node"
@(private = "file")
is_collapsed_space :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	if !is_space_node(e, id) {
		return false
	}
	if node(e, id).text.count == 0 || up_from(e, id) == 0 || is_in_hidden(e, id) {
		return true
	}
	around := up_from(e, id)
	for !is_block(e, around) && up_from(e, around) != 0 {
		around = up_from(e, around)
	}
	ends :: proc "contextless" (e: ^Edit, at: Id) -> bool {
		return is_block(e, at) || is_tag(e, at, .Br)
	}
	shows :: proc "contextless" (e: ^Edit, at: Id) -> bool {
		return is_text(e, at) && !is_space_node(e, at) || is_tag(e, at, .Img)
	}
	for at := id; at != around && step(e); {
		at = node_back(e, at)
		if at == 0 || ends(e, at) {
			return true
		}
		if shows(e, at) {
			break
		}
	}
	stop := behind(e.d, around)
	for at := id; at != stop && step(e); {
		at = html.following(e.d.tree, at)
		if ends(e, at) {
			return true
		}
		if at == 0 || shows(e, at) {
			break
		}
	}
	return false
}

@(private)
is_visible :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	if id == 0 || is_in_hidden(e, id) {
		return false
	}
	for at := id; at != 0 && step(e); {
		if at != id && is_hidden_itself(e, at) {
			at = html.following(e.d.tree, at, id, true)
			continue
		}
		if is_block(e, at) || is_text(e, at) && !is_collapsed_space(e, at) || is_tag(e, at, .Img) || is_tag(e, at, .Br) && !is_extraneous_break(e, at) {
			return true
		}
		at = html.following(e.d.tree, at, id)
	}
	return false
}

@(private)
is_invisible :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	return id != 0 && !is_visible(e, id)
}

@(private)
has_visible_kid :: proc "contextless" (e: ^Edit, up: Id) -> bool {
	return visible_kid(e, up) != 0
}

@(private)
visible_kid :: proc "contextless" (e: ^Edit, up: Id, from_last := false) -> Id {
	for at := last_in(e, up) if from_last else first_in(e, up); at != 0 && step(e); at = before_it(e, at) if from_last else next_to(e, at) {
		if is_visible(e, at) {
			return at
		}
	}
	return 0
}

// "collapsed block prop"
@(private)
is_block_prop :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	is_one :: proc "contextless" (e: ^Edit, id: Id) -> bool {
		return is_collapsed_break(e, id) && !is_extraneous_break(e, id)
	}
	if id == 0 || is_one(e, id) {
		return id != 0
	}
	found := false
	for at := id; at != 0 && step(e); {
		skips := false
		if at != id && is_one(e, at) {
			found = true
		} else if at != id && is_invisible(e, at) {
			skips = true
		} else if !is_element(e, at) || is_block(e, at) || first_in(e, at) == 0 {
			return false
		}
		at = html.following(e.d.tree, at, id, skips)
	}
	return found
}

// -- What can be edited --

// https://html.spec.whatwg.org/multipage/interaction.html#attr-contenteditable
@(private)
Editable :: enum u8 {
	Inherit,
	True,
	Plain,
	False,
}

@(private, rodata)
EDITABLE_NAMES := [Editable]string{.Inherit = "inherit", .True = "true", .Plain = "plaintext-only", .False = "false"}

@(private)
editable_of :: proc "contextless" (d: ^Dom, id: Id) -> Editable {
	value, has := attr_of(d, id, "contenteditable")
	if !has {
		return .Inherit
	}
	if value == "" {
		return .True
	}
	for name, which in EDITABLE_NAMES {
		if which != .Inherit && html.same(name, value) {
			return which
		}
	}
	return .Inherit
}

// https://html.spec.whatwg.org/multipage/interaction.html#editing-host
@(private)
is_host :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	if !is_html(e, id) {
		return false
	}
	#partial switch editable_of(e.d, id) {
	case .True, .Plain: return true
	}
	return e.d.editing.design && up_from(e, id) == html.ROOT
}

// The editing host of a node that is one or is in one, or 0
@(private)
host_around :: proc "contextless" (e: ^Edit, id: Id) -> Id {
	for at := id; at != 0; {
		spend(e.d, 1)
		if is_host(e, at) {
			return at
		}
		n := node(e, at)
		up := n.parent
		if n.kind != .Element {
			if n.kind == .Document || n.kind == .Fragment || !is_html(e, up) {
				return 0
			}
		} else if editable_of(e.d, at) == .False || !is_html(e, at) && !(n.tag == .Svg && n.space == .Svg || n.tag == .Math && n.space == .Math) {
			return 0
		}
		at = up
	}
	return 0
}

@(private)
is_editable :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	return id != 0 && !is_host(e, id) && host_around(e, id) != 0
}

@(private)
in_same_host :: proc "contextless" (e: ^Edit, a, b: Id) -> bool {
	host := host_around(e, a)
	return host != 0 && host == host_around(e, b)
}

// "formattable node"
@(private)
is_formattable :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	return (is_text(e, id) || is_tag(e, id, .Img, .Br)) && is_editable(e, id) && is_visible(e, id)
}

@(private)
has_editable :: proc "contextless" (e: ^Edit, top: Id) -> bool {
	for at := html.following(e.d.tree, top, top); at != 0 && step(e); at = html.following(e.d.tree, at, top) {
		if is_editable(e, at) {
			return true
		}
	}
	return false
}

@(private)
has_apart :: proc "contextless" (e: ^Edit, top: Id) -> bool {
	for at := html.following(e.d.tree, top, top); at != 0 && step(e); at = html.following(e.d.tree, at, top) {
		if has_trait(e, at, .Apart) {
			return true
		}
	}
	return false
}

@(private)
has_tag_inside :: proc "contextless" (e: ^Edit, top: Id, tag: html.Tag) -> bool {
	for at := html.following(e.d.tree, top, top); at != 0 && step(e); at = html.following(e.d.tree, at, top) {
		if tag_of(e, at) == tag {
			return true
		}
	}
	return false
}

@(private)
is_inside :: proc "contextless" (e: ^Edit, id, up: Id) -> bool {
	return id != 0 && up != 0 && id != up && html.is_within(e.d.tree, id, up)
}

// -- What is selected --

@(private)
starts :: proc "contextless" (e: ^Edit) -> Spot {
	return place_in(e.d, e.range, START)
}

@(private)
ends :: proc "contextless" (e: ^Edit) -> Spot {
	return place_in(e.d, e.range, END)
}

@(private)
select :: proc "contextless" (e: ^Edit, start, end: Spot) {
	if e.failed || start.node == 0 || end.node == 0 {
		return
	}
	temps := e.d.vm.temps_count
	check(e, places_put(e.d, e.range, start, end))
	e.d.vm.temps_count = temps
	selection_turn(e.d)
}

@(private)
select_at :: proc "contextless" (e: ^Edit, p: Spot) {
	select(e, p, p)
}

@(private)
in_front :: proc "contextless" (e: ^Edit, id: Id) -> Spot {
	return place_beside_node(e.d, id, false)
}

@(private)
in_back :: proc "contextless" (e: ^Edit, id: Id) -> Spot {
	return place_beside_node(e.d, id, true)
}

@(private)
Pick :: #type proc "contextless" (e: ^Edit, id: Id) -> bool

// "contained" nodes, or if not `all`, only those that are in no other one that was picked
@(private)
contained_list :: proc "contextless" (e: ^Edit, start, end: Spot, pick: Pick, all := false) -> []Id {
	mark := e.id_count
	if start == end {
		return nil
	}
	doc := e.d.tree
	at, stop := nodes_in(e.d, start, end)
	if at == start.node { // a text of which only a part is in it
		at = behind(e.d, at)
	}
	for at != 0 && at != stop && step(e) {
		picked := !html.is_within(doc, end.node, at) && (pick == nil || pick(e, at))
		if picked {
			list_add(e, at)
		}
		at = html.following(doc, at, skip = picked && !all)
	}
	return list_since(e, mark)
}

/*
Whether a node that the start or the end is in is "effectively contained": all of its children are, which is so if nothing but
beginnings lies between it and the start, and nothing but ends between the end and it.
*/
@(private = "file")
is_covered :: proc "contextless" (e: ^Edit, id: Id, start, end: Spot) -> bool {
	doc := e.d.tree
	if html.is_within(doc, start.node, id) {
		if is_text(e, start.node) {
			length := node_length(e.d, start.node)
			if start.offset == length || id != start.node && start.offset != 0 {
				return false
			}
		} else if first_in(e, start.node) == 0 || start.offset != 0 {
			return false
		}
		for at := start.node; at != id; at = up_from(e, at) {
			spend(e.d, 1)
			if before_it(e, at) != 0 {
				return false
			}
		}
	}
	if html.is_within(doc, end.node, id) {
		if is_text(e, end.node) {
			if end.offset == 0 || id != end.node && end.offset != node_length(e.d, end.node) {
				return false
			}
		} else if first_in(e, end.node) == 0 || end.offset != node_length(e.d, end.node) {
			return false
		}
		for at := end.node; at != id; at = up_from(e, at) {
			spend(e.d, 1)
			if next_to(e, at) != 0 {
				return false
			}
		}
	}
	return true
}

// All nodes that are "effectively contained" in what is selected, or only the first of them
@(private)
covered_list :: proc "contextless" (e: ^Edit, pick: Pick, only_first := false) -> []Id {
	mark := e.id_count
	start, end := starts(e), ends(e)
	if start == end {
		return nil
	}
	doc := e.d.tree
	at := start.node
	for up := up_from(e, at); up != 0 && is_covered(e, up, start, end); up = up_from(e, at) {
		at = up
	}
	stop := 0 if has_data(node(e, end.node)) else kid_at(e.d, end.node, end.offset)
	if stop == 0 {
		stop = behind(e.d, end.node)
	}
	for at != 0 && at != stop && step(e) {
		if is_covered(e, at, start, end) && (pick == nil || pick(e, at)) {
			list_add(e, at)
			if only_first {
				break
			}
		}
		if at == start.node && first_in(e, at) != 0 {
			first := kid_at(e.d, at, start.offset)
			at = first if first != 0 else behind(e.d, at)
		} else {
			at = html.following(doc, at)
		}
	}
	return list_since(e, mark)
}

// The first formattable node that is "effectively contained", or 0
@(private)
formattable_first :: proc "contextless" (e: ^Edit) -> Id {
	mark := e.id_count
	defer e.id_count = mark
	list := covered_list(e, is_formattable, true)
	return list[0] if len(list) > 0 else 0
}

// -- Changing the tree --

@(private)
node_drop :: proc "contextless" (e: ^Edit, id: Id) {
	if !e.failed && id != 0 {
		take_out(e.d, id)
	}
}

// Puts a node where the page can have it, and leaves places where they were.
@(private)
node_add :: proc "contextless" (e: ^Edit, id, up, next: Id) {
	if e.failed || id == 0 || up == 0 || !check(e, place_check(e.d, id, up, next)) {
		return
	}
	put_in(e.d, id, up, next_to(e, id) if next == id else next)
}

// "Moves a node to a new location, preserving ranges": what was selected in it or right beside it still is.
@(private)
node_move :: proc "contextless" (e: ^Edit, id, up, next: Id) {
	d := e.d
	if e.failed || id == 0 || up == 0 || next == id || !check(e, place_check(d, id, up, next)) {
		return
	}
	from := in_front(e, id)
	to := Spot{up, index_of(d, next) if next != 0 else node_length(d, up)}
	e.carried = true
	lives_carry(d, id, up, next, from, to)
}

@(private)
node_make :: proc "contextless" (e: ^Edit, tag: html.Tag) -> Id {
	if e.failed {
		return 0
	}
	id, ok := element_make(e.d, html.tag_names[tag])
	check(e, ok)
	return id
}

@(private)
break_add :: proc "contextless" (e: ^Edit, up, next: Id) {
	node_add(e, node_make(e, .Br), up, next)
}

// Puts a node where the selection begins, as `insertNode` of a Range does. No script runs in here.
@(private)
node_put_here :: proc "contextless" (e: ^Edit, id: Id) {
	if e.failed || id == 0 {
		return
	}
	d := e.d
	start, end := starts(e), ends(e)
	up, next := start.node, Id(0)
	if is_text(e, up) {
		made, ok := split(d, start.node, start.offset)
		if !check(e, ok) {
			return
		}
		up, next = up_from(e, start.node), made
	} else {
		next = kid_at(d, up, start.offset)
	}
	at := index_of(d, next) if next != 0 else node_length(d, up)
	at += node_length(d, id) if node(e, id).kind == .Fragment else 1
	node_add(e, id, up, next)
	if start == end {
		select(e, start, {up, at})
	}
}

// "Sets the tag name" of an element: another one takes its place.
@(private)
node_rename :: proc "contextless" (e: ^Edit, id: Id, tag: html.Tag) -> Id {
	if tag_of(e, id) == tag || up_from(e, id) == 0 {
		return id
	}
	made := node_make(e, tag)
	if e.failed {
		return id
	}
	html.attrs_share(e.d.tree, id, made)
	node_add(e, made, up_from(e, id), id)
	for first_in(e, id) != 0 && step(e) {
		node_move(e, first_in(e, id), made, 0)
	}
	node_drop(e, id)
	return made
}

@(private)
attr_leave :: proc "contextless" (e: ^Edit, id: Id, name: string) {
	if !e.failed && is_element(e, id) {
		e.changed |= check(e, attr_drop(e.d, id, name))
	}
}

// Puts a short text in place of a part of the one that a node has.
@(private)
text_put :: proc "contextless" (e: ^Edit, id: Id, offset, count: int, text: string) {
	if e.failed || !is_text(e, id) {
		return
	}
	temps := e.d.vm.temps_count
	defer e.d.vm.temps_count = temps
	s: ^js.String
	if text != "" {
		s = js.string_new(&e.d.vm, text)
		if !check(e, s != nil) {
			return
		}
	}
	check(e, data_splice(e.d, id, offset, count, s))
}
