#+vet !unused-procedures
package dom

import "lib:web/css"
import "lib:web/html"
import "lib:web/js"

/*
`document.execCommand` and its queries, and each command that there is. Left out is what needs the clipboard or a history of
changes: copy, cut, paste, undo and redo. https://w3c.github.io/editing/docs/execCommand/#methods-to-query-and-execute-commands
*/

@(private)
Command :: enum u8 {
	None,
	Back_Color,
	Bold,
	Create_Link,
	Default_Paragraph_Separator,
	Delete,
	Font_Name,
	Font_Size,
	Fore_Color,
	Format_Block,
	Forward_Delete,
	Hilite_Color,
	Indent,
	Insert_Horizontal_Rule,
	Insert_Html,
	Insert_Image,
	Insert_Line_Break,
	Insert_Ordered_List,
	Insert_Paragraph,
	Insert_Text,
	Insert_Unordered_List,
	Italic,
	Justify_Center,
	Justify_Full,
	Justify_Left,
	Justify_Right,
	Outdent,
	Remove_Format,
	Select_All,
	Strikethrough,
	Style_With_Css,
	Subscript,
	Superscript,
	Underline,
	Unlink,
	Use_Css,
}

@(private)
Active :: enum u8 {
	Bold,
	Italic,
	Line,
	Under,
	Sub,
	Sup,
}

@(private)
Command_Info :: struct {
	name:     string, // in small letters
	type:     string, // `inputType` of its event. https://www.w3.org/TR/input-events-1/#interface-InputEvent-Attributes
	property: Command_Property,
	active:   bit_set[Active; u8], // which values count as on
	align:    string,
	flags:    bit_set[Command_Flag; u8],
}

@(private)
Command_Flag :: enum u8 {
	Has_Value,
	Keeps_Looks, // what the next text will be is the same after it
	Always, // it needs no selection
}

@(private, rodata)
COMMANDS := [Command]Command_Info {
	.None = {},
	.Back_Color = {name = "backcolor", type = "formatBackColor", property = .Back, flags = {.Has_Value}},
	.Bold = {name = "bold", type = "formatBold", property = .Weight, active = {.Bold}},
	.Create_Link = {name = "createlink", type = "insertLink"},
	.Default_Paragraph_Separator = {name = "defaultparagraphseparator", flags = {.Always}},
	.Delete = {name = "delete", type = "deleteContentBackward", flags = {.Keeps_Looks}},
	.Font_Name = {name = "fontname", type = "formatFontName", property = .Family, flags = {.Has_Value}},
	.Font_Size = {name = "fontsize", property = .Size, flags = {.Has_Value}},
	.Fore_Color = {name = "forecolor", type = "formatFontColor", property = .Color, flags = {.Has_Value}},
	.Format_Block = {name = "formatblock", flags = {.Keeps_Looks}},
	.Forward_Delete = {name = "forwarddelete", type = "deleteContentForward", flags = {.Keeps_Looks}},
	.Hilite_Color = {name = "hilitecolor", type = "formatBackColor", property = .Back, flags = {.Has_Value}},
	.Indent = {name = "indent", type = "formatIndent", flags = {.Keeps_Looks}},
	.Insert_Horizontal_Rule = {name = "inserthorizontalrule", type = "insertHorizontalRule", flags = {.Keeps_Looks}},
	.Insert_Html = {name = "inserthtml", flags = {.Keeps_Looks}},
	.Insert_Image = {name = "insertimage", flags = {.Keeps_Looks}},
	.Insert_Line_Break = {name = "insertlinebreak", type = "insertLineBreak", flags = {.Keeps_Looks}},
	.Insert_Ordered_List = {name = "insertorderedlist", type = "insertOrderedList", flags = {.Keeps_Looks}},
	.Insert_Paragraph = {name = "insertparagraph", type = "insertParagraph", flags = {.Keeps_Looks}},
	.Insert_Text = {name = "inserttext", type = "insertText"},
	.Insert_Unordered_List = {name = "insertunorderedlist", type = "insertUnorderedList", flags = {.Keeps_Looks}},
	.Italic = {name = "italic", type = "formatItalic", property = .Slant, active = {.Italic}},
	.Justify_Center = {name = "justifycenter", type = "formatJustifyCenter", align = "center", flags = {.Keeps_Looks}},
	.Justify_Full = {name = "justifyfull", type = "formatJustifyFull", align = "justify", flags = {.Keeps_Looks}},
	.Justify_Left = {name = "justifyleft", type = "formatJustifyLeft", align = "left", flags = {.Keeps_Looks}},
	.Justify_Right = {name = "justifyright", type = "formatJustifyRight", align = "right", flags = {.Keeps_Looks}},
	.Outdent = {name = "outdent", type = "formatOutdent", flags = {.Keeps_Looks}},
	.Remove_Format = {name = "removeformat", type = "formatRemove"},
	.Select_All = {name = "selectall", flags = {.Always}},
	.Strikethrough = {name = "strikethrough", type = "formatStrikeThrough", active = {.Line}},
	.Style_With_Css = {name = "stylewithcss", flags = {.Always}},
	.Subscript = {name = "subscript", type = "formatSubscript", active = {.Sub}},
	.Superscript = {name = "superscript", type = "formatSuperscript", active = {.Sup}},
	.Underline = {name = "underline", type = "formatUnderline", active = {.Under}},
	.Unlink = {name = "unlink"},
	.Use_Css = {name = "usecss", flags = {.Always}},
}

// -- What is so now --

// Whether that is an "inline command activated value"
@(private)
is_active :: proc "contextless" (e: ^Edit, c: Command, v: Val) -> bool {
	if v == 0 {
		return false
	}
	active: bit_set[Active; u8]
	switch val_text(e, v) {
	case "bold", "600", "700", "800", "900": active = {.Bold}
	case "italic", "oblique": active = {.Italic}
	case "line-through":      active = {.Line}
	case "underline":         active = {.Under}
	case "subscript":         active = {.Sub}
	case "superscript":       active = {.Sup}
	}
	return active & COMMANDS[c].active != {}
}

@(private)
is_on :: proc "contextless" (e: ^Edit, c: Command) -> bool {
	if on, has := state_kept(e, c); has {
		return on
	}
	mark := e.id_count
	defer e.id_count = mark
	if COMMANDS[c].active != {} {
		nodes := covered_list(e, is_formattable)
		if len(nodes) == 0 {
			return is_active(e, c, effective_val(e, starts(e).node, c))
		}
		for id in nodes {
			if !step(e) || !is_active(e, c, effective_val(e, id, c)) {
				return false
			}
		}
		return true
	}
	if align := COMMANDS[c].align; align != "" {
		some, others := alignments(e, align)
		return some && !others
	}
	return c == .Insert_Ordered_List && list_state(e) == .Ol || c == .Insert_Unordered_List && list_state(e) == .Ul
}

// Whether any of what is selected is aligned like that, and any is not
@(private = "file")
alignments :: proc "contextless" (e: ^Edit, align: string) -> (some, others: bool) {
	mark := e.id_count
	defer e.id_count = mark
	from, to := lines_around(e, starts(e), ends(e))
	for id in contained_list(e, from, to, is_edge, all = true) {
		if !step(e) {
			break
		}
		if alignment_of(e, id) == align {
			some = true
		} else {
			others = true
		}
	}
	return
}

@(private = "file")
is_mixed :: proc "contextless" (e: ^Edit, c: Command) -> bool {
	mark := e.id_count
	defer e.id_count = mark
	#partial switch c {
	case .Insert_Ordered_List:
		state := list_state(e)
		return state == .Mixed || state == .Mixed_Ol
	case .Insert_Unordered_List:
		state := list_state(e)
		return state == .Mixed || state == .Mixed_Ul
	case .Format_Block:
		from, to := lines_around(e, starts(e), ends(e))
		nodes := contained_list(e, from, to, is_edge, all = true)
		for id in nodes {
			if !step(e) || block_format(e, id) != block_format(e, nodes[0]) {
				return true
			}
		}
		return false
	}
	what := &COMMANDS[c]
	if what.align != "" {
		some, others := alignments(e, what.align)
		return some && others
	}
	if what.active == {} && .Has_Value not_in what.flags {
		return false
	}
	is_editable_text :: proc "contextless" (e: ^Edit, id: Id) -> bool {
		return is_text(e, id) && is_editable(e, id)
	}
	some, others := false, false
	first: Val
	for id, i in covered_list(e, is_formattable) {
		if !step(e) {
			break
		}
		v := effective_val(e, id, c)
		if i == 0 {
			first = v
		}
		if (c == .Subscript || c == .Superscript) && v != 0 && val_text(e, v) == "mixed" {
			return true
		}
		if is_active(e, c, v) if what.active != {} else v == first {
			some = true
		} else {
			others = true
		}
	}
	return some && others
}

// The value of a command as `queryCommandValue` gives it, but for the size of a font
@(private)
value_shown :: proc "contextless" (e: ^Edit, c: Command) -> Val {
	if v := value_kept(e, c); v != 0 {
		return v
	}
	id := formattable_first(e)
	return effective_val(e, id if id != 0 else starts(e).node, c)
}

// The "formattable block name" of the block that a node is in, or .Unknown
@(private = "file")
block_format :: proc "contextless" (e: ^Edit, id: Id) -> html.Tag {
	at := id
	for !has_trait(e, at, .Block) && is_editable(e, up_from(e, at)) && step(e) {
		at = up_from(e, at)
	}
	return tag_of(e, at) if has_trait(e, at, .Block) && is_editable(e, at) && !has_apart(e, at) else .Unknown
}

@(private = "file")
text_of_value :: proc "contextless" (e: ^Edit, c: Command) -> string {
	mark := e.id_count
	defer e.id_count = mark
	#partial switch c {
	case .Default_Paragraph_Separator: return html.tag_names[separator_of(e)]
	case .Format_Block, .Justify_Center, .Justify_Full, .Justify_Left, .Justify_Right:
		if e.range == nil {
			return ""
		}
		from, to := lines_around(e, starts(e), ends(e))
		nodes := contained_list(e, from, to, is_edge, all = true)
		if c == .Format_Block {
			return html.tag_names[block_format(e, nodes[0])] if len(nodes) > 0 else ""
		}
		return alignment_of(e, nodes[0]) if len(nodes) > 0 else "left"
	}
	if e.range == nil || .Has_Value not_in COMMANDS[c].flags {
		return ""
	}
	v := value_shown(e, c)
	return size_legacy(val_text(e, v)) if c == .Font_Size else val_text(e, v)
}

// -- What they do --

@(private)
link_make :: proc "contextless" (e: ^Edit, v: Val) {
	mark := e.id_count
	defer e.id_count = mark
	last: Id
	for id in covered_list(e, nil) {
		if up_from(e, id) == last { // what is around the ones before it was done
			continue
		}
		last = up_from(e, id)
		for at := last; at != 0 && step(e); at = up_from(e, at) {
			if is_tag(e, at, .A) && has_attr(e.d, at, "href") && is_editable(e, at) {
				e.changed |= check(e, attr_put(e.d, at, "href", val_text(e, v)))
			}
		}
	}
	selection_value_set(e, .Create_Link, v)
}

// For the commands that turn something on or off
@(private)
state_switch :: proc "contextless" (e: ^Edit, c: Command) {
	on := is_on(e, c)
	#partial switch c {
	case .Bold:          selection_value_set(e, c, val_of(e, "normal" if on else "bold"))
	case .Italic:        selection_value_set(e, c, val_of(e, "normal" if on else "italic"))
	case .Strikethrough: selection_value_set(e, c, 0 if on else val_of(e, "line-through"))
	case .Underline:     selection_value_set(e, c, 0 if on else val_of(e, "underline"))
	case .Subscript, .Superscript:
		selection_value_set(e, c, 0)
		if !on {
			selection_value_set(e, c, val_of(e, COMMANDS[c].name))
		}
	}
}

@(private = "file")
color_set :: proc "contextless" (e: ^Edit, c: Command, v: Val) -> bool {
	text := val_text(e, v)
	buffer: [7]u8
	if len(text) == 3 || len(text) == 6 {
		is_hex := true
		for i in 0 ..< len(text) {
			is_hex &= html.is_digit(text[i]) || html.lower(text[i]) >= 'a' && html.lower(text[i]) <= 'f'
		}
		if is_hex {
			buffer[0] = '#'
			text = string(buffer[:1 + copy(buffer[1:], text)])
		}
	}
	if _, fits := css.color_parse(text); !fits || html.same(text, "currentcolor") {
		return false
	}
	selection_value_set(e, c, val_of(e, text))
	return true
}

@(private = "file")
format_remove :: proc "contextless" (e: ^Edit) {
	mark := e.id_count
	defer e.id_count = mark
	goes :: proc "contextless" (e: ^Edit, id: Id) -> bool {
		return has_trait(e, id, .Format) && is_editable(e, id)
	}
	for id in covered_list(e, goes) {
		for first_in(e, id) != 0 && step(e) {
			node_move(e, first_in(e, id), up_from(e, id), id)
		}
		node_drop(e, id)
	}
	e.id_count = mark
	selection_split(e)
	for id in covered_list(e, is_editable) {
		for up := up_from(e, id); goes(e, up) && in_same_host(e, up, id) && step(e); up = up_from(e, id) {
			parent_split(e, id)
			if up_from(e, id) == up {
				break
			}
		}
	}
	for c in RECORDED {
		selection_value_set(e, c, 0)
	}
}

@(private = "file")
links_remove :: proc "contextless" (e: ^Edit) {
	mark := e.id_count
	defer e.id_count = mark
	is_one :: proc "contextless" (e: ^Edit, id: Id) -> bool {
		return is_tag(e, id, .A) && has_attr(e.d, id, "href")
	}
	for at := up_from(e, starts(e).node); at != 0; at = up_from(e, at) {
		if is_one(e, at) {
			list_add(e, at)
		}
	}
	#reverse for id in list_since(e, mark) {
		value_clear(e, id, .Unlink)
	}
	e.id_count = mark
	from, to := starts(e), ends(e)
	first, stop := from.node, behind(e.d, to.node)
	if last := kid_at(e.d, to.node, to.offset); last != 0 {
		stop = last
	}
	for at := first; at != 0 && at != stop && step(e); {
		if is_one(e, at) {
			list_add(e, at)
		}
		if at == from.node && first_in(e, at) != 0 {
			first = kid_at(e.d, at, from.offset)
			at = first if first != 0 else behind(e.d, at)
			continue
		}
		at = html.following(e.d.tree, at)
	}
	for id in list_since(e, mark) {
		value_clear(e, id, .Unlink)
	}
}

// What is deleted as a whole: something that cannot be edited in what can be, and what shows no text of its own
@(private = "file")
is_atom :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	if !is_element(e, id) || host_around(e, up_from(e, id)) == 0 {
		return false
	}
	#partial switch tag_of(e, id) {
	case .Canvas, .Embed, .Iframe, .Meter, .Progress, .Select, .Textarea, .Video: return true
	case .Audio:  return has_attr(e.d, id, "controls")
	case .Object: return has_attr(e.d, id, "data")
	}
	return host_around(e, id) == 0
}

// If the caret is behind an element on its line, it goes to the end of the text in that, so that what is typed looks the same.
@(private = "file")
caret_settle :: proc "contextless" (e: ^Edit) {
	at := starts(e)
	if e.failed || at != ends(e) || is_text(e, at.node) {
		return
	}
	id := child(e, at.node, at.offset - 1)
	for is_element(e, id) && is_inline(e, id) && is_editable(e, id) && step(e) {
		id = last_in(e, id)
	}
	if is_text(e, id) {
		select_at(e, {id, node_length(e.d, id)})
	}
}

// Whether white space of that kind, where the text breaks like that, can come to less than it is
@(private = "file")
is_loose_char :: proc "contextless" (c: rune, space: css.Word) -> bool {
	return !is_pre(space) && (c == ' ' || c == '\t' || (c == '\n' || c == '\r') && space != .Pre_Line)
}

/*
The part of a text that goes with one of its characters: all white space around it that is seen as one with it. Where line feeds
are kept, that is one of them and the spaces beside it.
*/
@(private = "file")
space_run :: proc "contextless" (e: ^Edit, id: Id, offset: int) -> (from, to: int) {
	from, to = offset, offset + 1
	space := white_space(e, up_from(e, id))
	c := char_at(e, id, offset)
	has_feed := c == '\n'
	if !is_loose_char(c, space) && !(has_feed && space == .Pre_Line) {
		return
	}
	goes :: proc "contextless" (c: rune, space: css.Word, has_feed: ^bool) -> bool {
		if c == '\n' && space == .Pre_Line && !has_feed^ {
			has_feed^ = true
			return true
		}
		return is_loose_char(c, space)
	}
	for goes(char_at(e, id, from - 1), space, &has_feed) && step(e) {
		from -= 1
	}
	for goes(char_at(e, id, to), space, &has_feed) && step(e) {
		to += 1
	}
	return
}

// How many units the character in front of a place takes
@(private = "file")
char_units :: proc "contextless" (e: ^Edit, id: Id, offset: int) -> int {
	text := text_at(e, id)
	if offset < 2 {
		return 1
	}
	at, _ := byte_at(text, offset - 2)
	return 2 if at < len(text) && text[at] >= 0xF0 else 1
}

@(private = "file")
delete_back :: proc "contextless" (e: ^Edit) {
	d := e.d
	if starts(e) != ends(e) {
		selection_delete_all(e)
		return
	}
	at := starts(e)
	space_canonicalize(e, at.node, at.offset, true, .Same)
	at = starts(e)
	for step(e) {
		before := child(e, at.node, at.offset - 1)
		if is_atom(e, before) || at.offset == 0 && is_atom(e, before_it(e, at.node)) && is_inline(e, at.node) {
			gone := before if before != 0 else before_it(e, at.node)
			at = in_front(e, gone)
			node_drop(e, gone)
			select_at(e, at)
			return
		}
		if beside := before_it(e, at.node); at.offset == 0 && is_invisible(e, beside) && is_editable(e, beside) {
			node_drop(e, beside)
		} else if is_invisible(e, before) && is_editable(e, before) {
			node_drop(e, before)
			at.offset -= 1
		} else if up_from(e, at.node) != 0 && (at.offset == 0 && is_inline(e, at.node) || is_invisible(e, at.node)) {
			at = in_front(e, at.node)
		} else if is_tag(e, before, .A) && is_editable(e, before) {
			node_unwrap(e, before)
			return
		} else if before != 0 && !is_block(e, before) && !is_tag(e, before, .Br, .Img) {
			at = {before, node_length(d, before)}
		} else {
			break
		}
	}
	if is_text(e, at.node) && at.offset != 0 {
		from, to := space_run(e, at.node, at.offset - 1)
		if to - from == 1 {
			from, to = at.offset - char_units(e, at.node, at.offset), at.offset
		}
		select(e, {at.node, from}, {at.node, to})
		selection_delete_all(e, {.In_Line})
		return
	}
	if is_block(e, at.node) && is_tag(e, child(e, at.node, at.offset - 1), .Br, .Hr, .Img) {
		select(e, {at.node, at.offset - 1}, at)
		selection_delete_all(e, {.In_Line})
		return
	}
	if is_inline(e, at.node) || e.failed {
		return
	}
	if has_trait(e, at.node, .Item) && at.offset == 0 && before_it(e, at.node) == 0 {
		item_leave(e, at.node)
		return
	}
	start := at
	for step(e) {
		before := child(e, start.node, start.offset - 1)
		if start.offset == 0 && up_from(e, start.node) != 0 {
			start = in_front(e, start.node)
		} else if is_invisible(e, before) && is_editable(e, before) {
			node_drop(e, before)
			start.offset -= 1
		} else {
			break
		}
	}
	if at.offset == 0 && outdent_around(e, at.node) {
		return
	}
	next, before := child(e, start.node, start.offset), child(e, start.node, start.offset - 1)
	if is_tag(e, next, .Table) {
		return
	}
	if is_tag(e, before, .Table) {
		select(e, {start.node, start.offset - 1}, start)
		return
	}
	is_item :: proc "contextless" (e: ^Edit, id: Id) -> bool {
		return has_trait(e, id, .Item)
	}
	if at.offset == 0 && (is_tag(e, before, .Hr) || is_tag(e, before, .Br) && (is_tag(e, before_it(e, before), .Br) || !is_inline(e, before_it(e, before)))) {
		select(e, {start.node, start.offset - 1}, start)
		selection_delete_all(e)
		select_at(e, at)
		return
	}
	if is_item(e, next) && is_inline(e, first_in(e, next)) && before != 0 {
		if is_inline(e, last_in(e, before)) && !is_tag(e, last_in(e, before), .Br) {
			break_add(e, before, 0)
		}
		if is_inline(e, last_in(e, before)) {
			break_add(e, before, 0)
		}
	}
	if is_item(e, next) && is_item(e, before) {
		kept, ok := range_hold(e, starts(e), ends(e))
		if !ok {
			return
		}
		select(e, {before, node_length(d, before)}, {next, 0})
		selection_delete_all(e)
		select(e, place_in(d, kept, START), place_in(d, kept, END))
		return
	}
	for step(e) {
		before = child(e, start.node, start.offset - 1)
		if before == 0 {
			break
		}
		if is_invisible(e, before) && is_editable(e, before) {
			node_drop(e, before)
			start.offset -= 1
		} else {
			start = {before, node_length(d, before)}
		}
	}
	select(e, start, at)
	selection_delete_all(e, {.Backward})
	caret_settle(e)
}

// The first item of a list, at whose start something is deleted, is no item any more.
@(private = "file")
item_leave :: proc "contextless" (e: ^Edit, id: Id) {
	id := id
	mark, had := e.id_count, e.record_count
	defer e.id_count, e.record_count = mark, had
	for at := up_from(e, id); at != 0; at = up_from(e, at) {
		if is_tag(e, at, .Li) {
			list_add(e, at)
		}
	}
	#reverse for item in list_since(e, mark) {
		sublists_normalize(e, item)
	}
	records := values_record(e, id)
	parent_split(e, id)
	values_restore(e, records)
	if is_tag(e, id, .Dd, .Dt) && is_misplaced(e, id) {
		id = node_rename(e, id, separator_of(e))
	}
	ancestors_fix(e, id)
}

@(private = "file")
outdent_around :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	found := false
	for at := id; at != 0 && !found; at = up_from(e, at) {
		found = is_indentation(e, at) && is_editable(e, at) && in_same_host(e, at, id)
	}
	if !found {
		return false
	}
	mark := e.id_count
	defer e.id_count = mark
	is_leaf :: proc "contextless" (e: ^Edit, id: Id) -> bool {
		return is_editable(e, id) && !has_editable(e, id)
	}
	from, to := lines_around(e, {id, 0}, {id, 0})
	for one in contained_list(e, from, to, is_leaf) {
		if step(e) {
			node_outdent(e, one)
		}
	}
	return true
}

@(private = "file")
delete_forward :: proc "contextless" (e: ^Edit) {
	d := e.d
	if starts(e) != ends(e) {
		selection_delete_all(e)
		return
	}
	at := starts(e)
	space_canonicalize(e, at.node, at.offset, true, .Same)
	at = starts(e)
	for step(e) {
		next, length := child(e, at.node, at.offset), node_length(d, at.node)
		if beside := next_to(e, at.node); is_atom(e, next) || at.offset == length && is_atom(e, beside) && is_inline(e, at.node) {
			gone := next if next != 0 else beside
			if !is_text(e, at.node) {
				at = in_front(e, gone)
			}
			node_drop(e, gone)
			select_at(e, at)
			return
		}
		if is_tag(e, next, .Br) && next_to(e, next) == 0 && is_tag(e, at.node, .Td, .Th) && at.offset > 0 {
			return // It only keeps the last line of a cell.
		}
		if beside := next_to(e, at.node); at.offset == length && is_invisible(e, beside) && is_editable(e, beside) {
			node_drop(e, beside)
		} else if is_invisible(e, next) && is_editable(e, next) {
			node_drop(e, next)
		} else if up_from(e, at.node) != 0 && (at.offset == length && is_inline(e, at.node) || is_invisible(e, at.node)) {
			at = in_back(e, at.node)
		} else if next != 0 && !is_block(e, next) && !is_tag(e, next, .Br, .Img) && !is_block_prop(e, next) {
			at = {next, 0}
		} else {
			break
		}
	}
	if length := node_length(d, at.node); is_text(e, at.node) && at.offset != length {
		if from, to := space_run(e, at.node, at.offset); to - from > 1 {
			select(e, {at.node, from}, {at.node, to})
			selection_delete_all(e, {.In_Line})
			return
		}
		text := text_at(e, at.node)
		from, _ := byte_at(text, at.offset)
		end := at.offset + (2 if from < len(text) && text[from] >= 0xF0 else 1)
		for end < length && is_mark_at(e, at.node, end) && step(e) {
			end += 1
		}
		select(e, at, {at.node, min(end, length)})
		selection_delete_all(e, {.In_Line})
		return
	}
	if is_inline(e, at.node) || e.failed {
		return
	}
	next := child(e, at.node, at.offset)
	if before := child(e, at.node, at.offset - 1); is_tag(e, next, .Br) && !is_tag(e, at.node, .Li) && (before == 0 || is_block(e, before)) && is_block(e, next_to(e, next)) {
		next = next_to(e, next) // An empty line goes, and what is on both sides of it stays two blocks.
		node_drop(e, before_it(e, next))
		for is_block(e, next) && first_in(e, next) != 0 && step(e) {
			next = first_in(e, next)
		}
		select_at(e, {next, 0})
		return
	}
	if is_tag(e, next, .Br, .Hr, .Img) && !is_block_prop(e, next) {
		select(e, at, {at.node, at.offset + 1})
		selection_delete_all(e, {.In_Line})
		return
	}
	end := at
	if is_block_prop(e, next) {
		end.offset += 1
	}
	for step(e) {
		next = child(e, end.node, end.offset)
		if next == 0 && up_from(e, end.node) != 0 {
			end = in_back(e, end.node)
		} else if is_invisible(e, next) && is_editable(e, next) {
			node_drop(e, next)
		} else {
			break
		}
	}
	if is_tag(e, child(e, end.node, end.offset - 1), .Table) {
		return
	}
	if is_tag(e, next, .Table) {
		select(e, end, {end.node, end.offset + 1})
		return
	}
	if at.offset == node_length(d, at.node) && is_tag(e, next, .Br, .Hr) {
		select(e, end, {end.node, end.offset + 1})
		selection_delete_all(e)
		select_at(e, at)
		return
	}
	for step(e) {
		next = child(e, end.node, end.offset)
		if next == 0 {
			break
		}
		if is_invisible(e, next) && is_editable(e, next) {
			node_drop(e, next)
		} else {
			end = {next, 0}
		}
	}
	select(e, at, end)
	selection_delete_all(e)
	caret_settle(e)
}

// Whether a mark stands there that belongs to the letter in front of it: U+0300 to U+036F, U+0591 to U+05BD, U+05C1 and U+05C2
@(private = "file")
is_mark_at :: proc "contextless" (e: ^Edit, id: Id, offset: int) -> bool {
	text := text_at(e, id)
	at, _ := byte_at(text, offset)
	if at + 1 >= len(text) || text[at] < 0xC0 || text[at] >= 0xE0 {
		return false
	}
	c := int(text[at] & 0x1F) << 6 | int(text[at + 1] & 0x3F)
	return c >= 0x300 && c <= 0x36F || c >= 0x591 && c <= 0x5BD || c == 0x5C1 || c == 0x5C2
}

@(private = "file")
block_set :: proc "contextless" (e: ^Edit, value: string) -> bool {
	name := value
	if len(name) > 1 && name[0] == '<' && name[len(name) - 1] == '>' {
		name = name[1:len(name) - 1]
	}
	tag := html.Tag.Unknown
	for traits, one in TRAITS {
		if .Block in traits && html.same(name, html.tag_names[one]) {
			tag = one
		}
	}
	if tag == .Unknown {
		return false
	}
	mark, had := e.id_count, e.record_count
	defer e.id_count, e.record_count = mark, had
	fits :: proc "contextless" (e: ^Edit, id: Id) -> bool {
		return is_editable(e, id) && (has_trait(e, id, .Line) || is_tag(e, id, .Dd, .Dt) || can_hold(e, id, 0, .P)) && !has_apart(e, id)
	}
	is_formatted :: proc "contextless" (e: ^Edit, id: Id) -> bool {
		for at := up_from(e, id); at != 0; at = up_from(e, at) {
			if has_trait(e, at, .Block) && is_editable(e, at) && in_same_host(e, at, id) && !has_apart(e, at) {
				return true
			}
		}
		return false
	}
	from, to := lines_around(e, starts(e), ends(e))
	nodes := contained_list(e, from, to, fits)
	records := values_record(e, ..nodes)
	for id in nodes {
		for is_formatted(e, id) && step(e) {
			parent_split(e, id)
		}
	}
	values_restore(e, records)
	e.record_count = had
	like := Like{kind = .None if tag == .Div || tag == .P else .Bare, tag = tag}
	at := e.id_count
	for len(nodes) > 0 && step(e) {
		e.id_count, e.record_count = at, had
		id := nodes[0]
		if is_line_container(e, id) {
			kids := kids_list(e, id)
			records = values_record(e, ..kids)
			node_unwrap(e, id)
			values_restore(e, records)
			nodes = nodes[1:]
			ancestors_fix(e, nodes_wrap(e, kids, like, {tag = tag}))
			continue
		}
		count := 1
		for count < len(nodes) && nodes[count] == next_to(e, nodes[count - 1]) && !is_line_container(e, nodes[count]) && !is_tag(e, nodes[count - 1], .Br) {
			count += 1
		}
		ancestors_fix(e, nodes_wrap(e, nodes[:count], like, {tag = tag}))
		nodes = nodes[count:]
	}
	return true
}

@(private = "file")
indent :: proc "contextless" (e: ^Edit) {
	mark := e.id_count
	defer e.id_count = mark
	items_normalize(e)
	fits :: proc "contextless" (e: ^Edit, id: Id) -> bool {
		return is_editable(e, id) && (can_hold(e, id, 0, .Div) || can_hold(e, id, 0, .Ol))
	}
	from, to := lines_around(e, starts(e), ends(e))
	nodes := contained_list(e, from, to, fits)
	for id in nodes {
		if !is_visible(e, id) {
			continue
		}
		if is_tag(e, id, .Li) && is_list(e, up_from(e, id)) {
			beside := before_it(e, id)
			for is_invisible(e, beside) && step(e) {
				beside = before_it(e, beside)
			}
			sublists_normalize(e, beside)
		}
		break
	}
	for len(nodes) > 0 && step(e) {
		count := run_length(e, nodes)
		nodes_indent(e, nodes[:count])
		nodes = nodes[count:]
	}
}

@(private = "file")
outdent :: proc "contextless" (e: ^Edit) {
	mark, had := e.id_count, e.record_count
	defer e.id_count, e.record_count = mark, had
	items_normalize(e)
	fits :: proc "contextless" (e: ^Edit, id: Id) -> bool {
		return is_editable(e, id) && (is_list(e, id) || is_tag(e, id, .Li) && is_list(e, up_from(e, id)) || !has_editable(e, id))
	}
	from, to := lines_around(e, starts(e), ends(e))
	nodes := contained_list(e, from, to, fits)
	for len(nodes) > 0 && step(e) {
		id := nodes[0]
		if is_list(e, id) || !is_list(e, up_from(e, id)) {
			node_outdent(e, id)
			nodes = nodes[1:]
			continue
		}
		count := run_length(e, nodes, is_list)
		records := values_record(e, ..nodes[:count])
		parent_split(e, ..nodes[:count])
		for one in nodes[:count] {
			ancestors_fix(e, one)
		}
		values_restore(e, records)
		e.record_count = had
		nodes = nodes[count:]
	}
}

// If the selection begins at one end of a text, it is beside that text after this.
@(private = "file")
text_leave :: proc "contextless" (e: ^Edit) {
	at := starts(e)
	if !is_text(e, at.node) {
		return
	}
	if at.offset == 0 {
		select_at(e, in_front(e, at.node))
	} else if at.offset == node_length(e.d, at.node) {
		select_at(e, in_back(e, at.node))
	}
}

@(private = "file")
can_type :: proc "contextless" (e: ^Edit) -> bool {
	return !e.failed && host_around(e, starts(e).node) != 0
}

@(private = "file")
rule_insert :: proc "contextless" (e: ^Edit) {
	start, end := starts(e), ends(e)
	for start.offset == 0 && up_from(e, start.node) != 0 {
		start = in_front(e, start.node)
	}
	for up_from(e, end.node) != 0 && end.offset == node_length(e.d, end.node) {
		end = in_back(e, end.node)
	}
	select(e, start, end)
	selection_delete_all(e, {.Keeps_Blocks})
	if !can_type(e) {
		return
	}
	text_leave(e)
	made := node_make(e, .Hr)
	node_put_here(e, made)
	ancestors_fix(e, made)
	if !e.failed {
		select_at(e, in_back(e, made))
	}
}

@(private = "file")
markup_insert :: proc "contextless" (e: ^Edit, s: ^js.String) {
	d := e.d
	selection_delete_all(e)
	if !can_type(e) {
		return
	}
	around := starts(e).node
	for around != 0 && !is_element(e, around) {
		around = up_from(e, around)
	}
	fragment, ok := markup_read(d, host_for(d, around if around != 0 else html.ROOT), s)
	if !check(e, ok) {
		return
	}
	last := last_in(e, fragment)
	if last == 0 {
		return
	}
	mark := e.id_count
	defer e.id_count = mark
	for at := html.following(d.tree, fragment, fragment); at != 0 && step(e); at = html.following(d.tree, at, fragment) {
		list_add(e, at)
	}
	made := list_since(e, mark)
	if start := starts(e); is_block(e, start.node) {
		for at := kid_at(d, start.node, start.offset); at != 0 && step(e); {
			next := next_to(e, at)
			if is_block_prop(e, at) && is_editable(e, at) {
				node_drop(e, at)
			}
			at = next
		}
	}
	node_put_here(e, fragment)
	if start := starts(e).node; !e.failed && is_block(e, start) && !has_visible_kid(e, start) {
		break_add(e, start, 0)
	}
	if e.failed {
		return
	}
	select_at(e, in_back(e, last))
	for id in made {
		if step(e) {
			ancestors_fix(e, id)
		}
	}
}

@(private = "file")
image_insert :: proc "contextless" (e: ^Edit, address: string) {
	selection_delete_all(e)
	if !can_type(e) {
		return
	}
	if at := starts(e); at.offset == 0 && is_block(e, at.node) && is_tag(e, first_in(e, at.node), .Br) && first_in(e, at.node) == last_in(e, at.node) {
		node_drop(e, first_in(e, at.node))
	}
	made := node_make(e, .Img)
	if e.failed || !check(e, attr_put(e.d, made, "src", address)) {
		return
	}
	node_put_here(e, made)
	if !e.failed {
		select_at(e, in_back(e, made))
	}
}

@(private = "file")
line_break_insert :: proc "contextless" (e: ^Edit) {
	selection_delete_all(e, {.Keeps_Wrappers})
	if !can_type(e) {
		return
	}
	at := starts(e).node
	if !can_hold_tag(e, .Br, at if is_element(e, at) else up_from(e, at)) {
		return
	}
	text_leave(e)
	made := node_make(e, .Br)
	node_put_here(e, made)
	if e.failed {
		return
	}
	select_at(e, in_back(e, made))
	if is_collapsed_break(e, made) {
		node_put_here(e, node_make(e, .Br))
		select_at(e, in_back(e, made))
	}
}

@(private = "file")
paragraph_insert :: proc "contextless" (e: ^Edit) {
	d := e.d
	mark, had := e.id_count, e.record_count
	defer e.id_count, e.record_count = mark, had
	selection_delete_all(e)
	if !can_type(e) {
		return
	}
	at := starts(e)
	if is_text(e, at.node) && at.offset != 0 {
		if at.offset != node_length(d, at.node) {
			_, ok := split(d, at.node, at.offset)
			if !check(e, ok) {
				return
			}
		}
		at = in_back(e, at.node)
	}
	if has_data(node(e, at.node)) {
		at = in_front(e, at.node)
	}
	select_at(e, at)
	container := at.node
	for !is_line_container(e, container) && is_editable(e, up_from(e, container)) && in_same_host(e, at.node, up_from(e, container)) && step(e) {
		container = up_from(e, container)
	}
	if is_tag(e, container, .P, .Div) && is_editable(e, container) && in_same_host(e, at.node, up_from(e, container)) {
		outer := container
		for !has_trait(e, outer, .Item) && is_editable(e, up_from(e, outer)) && step(e) {
			outer = up_from(e, outer)
		}
		if has_trait(e, outer, .Item) {
			container = outer
		}
	}
	if !is_line_container(e, container) || !is_editable(e, container) || !in_same_host(e, container, at.node) {
		goes_in_p :: proc "contextless" (e: ^Edit, id: Id) -> bool {
			return can_hold(e, id, 0, .P)
		}
		tag := separator_of(e)
		from, to := lines_around(e, starts(e), ends(e))
		list := e.id_count
		if found := contained_list(e, from, to, goes_in_p); len(found) == 0 {
			if !can_hold_tag(e, tag, starts(e).node) {
				return
			}
			container = node_make(e, tag)
			node_put_here(e, container)
			break_add(e, container, 0)
			select_at(e, {container, 0})
			return
		}
		e.id_count = list + 1
		for next := next_to(e, e.ids[list]); next != 0 && goes_in_p(e, next) && step(e); next = next_to(e, next) {
			list_add(e, next)
		}
		container = nodes_wrap(e, list_since(e, list), {}, {tag = tag})
		if container == 0 {
			return
		}
	}
	if is_tag(e, container, .Address, .Listing, .Pre) {
		made := node_make(e, .Br)
		node_put_here(e, made)
		select_at(e, {at.node, at.offset + 1})
		if e.failed {
			return
		}
		if next := html.following(d.tree, made); !is_inside(e, next, container) {
			node_put_here(e, node_make(e, .Br))
			select_at(e, {at.node, at.offset + 1})
		}
		return
	}
	first := first_in(e, container)
	if has_trait(e, container, .Item) && (first == 0 || first == last_in(e, container) && is_tag(e, first, .Br)) {
		parent_split(e, container)
		if first_in(e, container) == 0 {
			break_add(e, container, 0)
		}
		if is_tag(e, container, .Dd, .Dt) && is_misplaced(e, container) {
			container = node_rename(e, container, separator_of(e))
		}
		ancestors_fix(e, container)
		return
	}
	line_split(e, container)
}

/*
One of two lines is empty after a line was split at one of its ends. It gets what is around the text at that end of the other
one, as whoever types there goes on with the same looks, but not a link.
*/
@(private = "file")
line_dress :: proc "contextless" (e: ^Edit, left, right: Id) {
	empty, full := right, last_in(e, left)
	if first_in(e, left) == 0 {
		empty, full = left, first_in(e, right)
	} else if is_tag(e, full, .Br) {
		return
	}
	if first := first_in(e, empty); first != 0 && next_to(e, first) != 0 || has_trait(e, empty, .Heading) != has_trait(e, up_from(e, full), .Heading) {
		return
	}
	into := empty
	for at := full; is_element(e, at) && has_trait(e, at, .Holds_Text) && first_in(e, at) != 0 && step(e); at = last_in(e, at) if empty == right else first_in(e, at) {
		if is_tag(e, at, .A) || !is_editable(e, at) {
			break
		}
		if !has_trait(e, at, .Format) || is_tag(e, at, .Span) && node(e, at).attr_count == 0 {
			continue
		}
		made, ok := clone_make(e.d, at, false)
		if !check(e, ok) {
			return
		}
		attr_leave(e, made, "id")
		node_add(e, made, into, 0 if into != empty else first_in(e, empty))
		into = made
	}
	if first := next_to(e, first_in(e, empty)); into != empty && first != 0 {
		node_move(e, first, into, 0)
	}
	if into != empty && first_in(e, into) == 0 {
		break_add(e, into, 0)
	}
}

// A space at the end of a line, or at its start, is one that is seen.
@(private = "file")
space_show :: proc "contextless" (e: ^Edit, id: Id, at_end: bool) {
	at := id
	for is_element(e, at) && is_inline(e, at) && step(e) {
		at = last_in(e, at) if at_end else first_in(e, at)
	}
	if !is_text(e, at) || is_pre(white_space(e, up_from(e, at))) {
		return
	}
	if offset := node_length(e.d, at) - 1 if at_end else 0; char_at(e, at, offset) == ' ' {
		text_put(e, at, offset, 1, NO_BREAK)
	}
}

// What is behind the caret in a container goes into another one behind it.
@(private = "file")
line_split :: proc "contextless" (e: ^Edit, container: Id) {
	d := e.d
	mark := e.id_count
	defer e.id_count = mark
	from, to := starts(e), Spot{container, node_length(d, container)}
	for from.offset == 0 && !has_trait(e, from.node, .Apart) && up_from(e, from.node) != 0 && step(e) {
		from = in_front(e, from.node)
	}
	for from.offset == node_length(d, from.node) && !has_trait(e, from.node, .Apart) && up_from(e, from.node) != 0 && step(e) {
		from = in_back(e, from.node)
	}
	inside := contained_list(e, from, to, nil, all = true)
	at_end := len(inside) == 0 || len(inside) == 1 && is_tag(e, inside[0], .Br)
	tag := tag_of(e, container)
	if at_end {
		if has_trait(e, container, .Heading) {
			tag = separator_of(e)
		} else if tag == .Dt {
			tag = .Dd
		} else if tag == .Dd {
			tag = .Dt
		}
	}
	made := node_make(e, tag)
	if e.failed {
		return
	}
	html.attrs_share(d.tree, container, made)
	attr_leave(e, made, "id")
	node_add(e, made, up_from(e, container), next_to(e, container))
	line, held := range_hold(e, from, to)
	if !held || e.failed {
		return
	}
	for id in inside {
		e.marks[id / 64] |= 1 << (id % 64)
	}
	fragment, ok := contents_take(d, line, .Extract)
	if check(e, ok) {
		// An element that is in both containers now has its name only once.
		for at := html.following(d.tree, fragment, fragment); at != 0 && step(e); at = html.following(d.tree, at, fragment) {
			if is_element(e, at) && !bit(e.marks[:], at) {
				attr_leave(e, at, "id")
			}
		}
	}
	for id in inside {
		e.marks[id / 64] = 0
	}
	node_add(e, fragment, made, 0)
	left, right := container, made
	if is_tag(e, first_in(e, made), .Br) || first_in(e, made) == 0 || first_in(e, container) == 0 {
		line_dress(e, left, right)
	}
	space_show(e, last_in(e, left), true)
	space_show(e, first_in(e, right), false)
	for side in ([2]^Id{&left, &right}) {
		for has_trait(e, last_in(e, side^), .Apart) && step(e) {
			side^ = last_in(e, side^)
		}
	}
	for up in ([2]Id{left, right}) {
		if !has_visible_kid(e, up) {
			break_add(e, up, 0)
		}
	}
	select_at(e, {right, 0})
}

@(private = "file")
is_blank_link :: proc "contextless" (e: ^Edit, link: Id) -> bool {
	at := link
	for first_in(e, at) != 0 && first_in(e, at) == last_in(e, at) && step(e) {
		at = first_in(e, at)
	}
	return at != link && first_in(e, at) == 0 && !(is_text(e, at) && text_at(e, at) != "") && !is_tag(e, at, .Img)
}

// Types a text: each white space for itself, and what is between them at once, as that comes to the same
@(private = "file")
text_type :: proc "contextless" (e: ^Edit, text: string) {
	link := starts(e).node
	for link != 0 && !is_tag(e, link, .A) {
		link = up_from(e, link)
	}
	goes := link != 0 && !html.is_within(e.d.tree, ends(e).node, link)
	selection_delete_all(e, {.Keeps_Wrappers})
	if goes && is_editable(e, link) && (first_in(e, link) == 0 || is_blank_link(e, link)) {
		node_unwrap(e, link) // Only a part of what was replaced was in it.
	}
	for at := 0; at < len(text) && can_type(e) && step(e); {
		size := 0
		for at + size < len(text) && !html.is_space(text[at + size]) && !has_prefix(text[at + size:], NO_BREAK) {
			size += 1
		}
		if size == 0 {
			size = 1 if html.is_space(text[at]) else len(NO_BREAK)
		}
		if text[at] == '\n' {
			paragraph_insert(e)
		} else {
			text_type_one(e, text[at:][:size])
		}
		at += size
	}
}

@(private = "file")
text_type_one :: proc "contextless" (e: ^Edit, text: string) {
	d := e.d
	at := starts(e)
	if before := child(e, at.node, at.offset - 1); is_text(e, before) {
		at = {before, node_length(d, before)}
	} else if next := child(e, at.node, at.offset); is_text(e, next) {
		at = {next, 0}
	}
	looks := kept_record(e)
	select_at(e, at)
	space_canonicalize(e, at.node, at.offset)
	at = starts(e)
	if is_text(e, at.node) {
		text_put(e, at.node, at.offset, 0, text)
		select(e, at, {at.node, at.offset + units_in(text)})
	} else {
		if first := first_in(e, at.node); first == last_in(e, at.node) && is_collapsed_break(e, first) {
			node_drop(e, first)
		}
		if e.failed {
			return
		}
		made, ok := text_make(d, text)
		if !check(e, ok) {
			return
		}
		node_put_here(e, made)
		select(e, {made, 0}, {made, units_in(text)})
	}
	looks_restore(e, looks)
	at = starts(e)
	space_canonicalize(e, at.node, at.offset, false)
	at = ends(e)
	space_canonicalize(e, at.node, at.offset, false)
	select_at(e, ends(e))
}

// Does it. False if the value is none for it.
@(private = "file")
command_do :: proc "contextless" (e: ^Edit, c: Command, s: ^js.String) -> bool {
	text := val_text(e, val_from(e, s)) if c != .Insert_Html else ""
	if e.failed {
		return false
	}
	#partial switch c {
	case .Default_Paragraph_Separator:
		if !html.same(text, "p") && !html.same(text, "div") {
			return false
		}
		e.d.editing.makes_p = html.same(text, "p")
		return true
	case .Style_With_Css:
		e.d.editing.with_css = !html.same(text, "false")
		return true
	case .Use_Css:
		e.d.editing.with_css = html.same(text, "false")
		return true
	case .Select_All: return check(e, selection_all(e.d))
	}
	looks: Kept
	keeps := .Keeps_Looks in COMMANDS[c].flags
	if keeps {
		looks = kept_record(e)
	}
	fits := true
	#partial switch c {
	case .Bold, .Italic, .Strikethrough, .Subscript, .Superscript, .Underline: state_switch(e, c)
	case .Back_Color, .Fore_Color, .Hilite_Color: fits = color_set(e, c, val_of(e, text))
	case .Create_Link:
		fits = text != ""
		if fits {
			link_make(e, val_of(e, text))
		}
	case .Font_Name: selection_value_set(e, c, val_of(e, text))
	case .Font_Size:
		index: int
		index, fits = size_read(text)
		if fits {
			selection_value_set(e, c, val_of(e, SIZE_WORDS[index]))
		}
	case .Remove_Format:         format_remove(e)
	case .Unlink:                links_remove(e)
	case .Delete:                delete_back(e)
	case .Forward_Delete:        delete_forward(e)
	case .Format_Block:          fits = block_set(e, text)
	case .Indent:                indent(e)
	case .Outdent:               outdent(e)
	case .Insert_Horizontal_Rule: rule_insert(e)
	case .Insert_Html:           markup_insert(e, s)
	case .Insert_Image:
		fits = text != ""
		if fits {
			image_insert(e, text)
		}
	case .Insert_Line_Break:     line_break_insert(e)
	case .Insert_Paragraph:      paragraph_insert(e)
	case .Insert_Ordered_List, .Insert_Unordered_List:
		lists_toggle(e, .Ol if c == .Insert_Ordered_List else .Ul)
		if at := starts(e); !e.failed && at == ends(e) && is_list(e, at.node) { // no text is typed there
			if item := child(e, at.node, max(at.offset - 1, 0)); is_tag(e, item, .Li) {
				select_at(e, {item, 0 if at.offset == 0 else node_length(e.d, item)})
			}
		}
	case .Insert_Text:           text_type(e, text)
	case .Justify_Center, .Justify_Full, .Justify_Left, .Justify_Right: selection_justify(e, COMMANDS[c].align)
	}
	if keeps && !e.failed && starts(e) == ends(e) {
		looks_restore(e, looks)
	}
	return fits
}

// -- document.execCommand and its like --

@(private = "file")
command_find :: proc "contextless" (s: ^js.String) -> Command {
	buffer: [256]u8
	name, fits := name_take(s, &buffer, true)
	if fits && name != "" {
		for what, c in COMMANDS {
			if what.name == name {
				return c
			}
		}
	}
	return .None
}

// Begins with a document and the name of a command. No node is freed until `edit_end`.
@(private = "file")
edit_begin :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (e: ^Edit, c: Command, was_changing: bool, ok: bool) {
	need(vm, args, 1) or_return
	d, root := this_document(vm, this) or_return
	c = command_find(arg_string(vm, args, 0) or_return)
	e = &g_edit
	e.d, e.range, e.failed, e.changed, e.carried, e.is_asked = d, nil, false, false, false, false
	e.id_count, e.record_count, e.value_count, e.byte_count = 0, 0, 1, 0
	if root == html.ROOT && d.view != nil {
		if h := selection_range(d); h != nil {
			// A comment has places as well, but there is nothing to be edited in it.
			fits :: proc "contextless" (e: ^Edit, id: Id) -> bool {
				return is_text(e, id) || is_element(e, id)
			}
			if fits(e, place_in(d, h, START).node) && fits(e, place_in(d, h, END).node) {
				e.range = h
			}
		}
	}
	was_changing = d.is_changing
	d.is_changing = true
	return e, c, was_changing, true
}

@(private = "file")
edit_end :: proc "contextless" (e: ^Edit, was_changing: bool) -> bool {
	e.d.is_changing = was_changing
	return !e.failed
}

// Whether the selection is in what can be edited
@(private = "file")
is_enabled :: proc "contextless" (e: ^Edit, c: Command) -> bool {
	if c == .None || .Always in COMMANDS[c].flags {
		return c != .None
	}
	if e.range == nil {
		return false
	}
	start, end := starts(e).node, ends(e).node
	if host_around(e, start) == 0 || host_around(e, end) == 0 {
		return false
	}
	for at := common_of(e.d, start, end); at != 0; at = up_from(e, at) {
		if is_host(e, at) {
			return true
		}
	}
	return false
}

@(private)
document_exec_command :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	value := js.string_new(vm, "") if len(args) < 3 else arg_string(vm, args, 2) or_return
	(value != nil) or_return
	js.keep(vm, js.string_value(value))
	e, c, was := edit_begin(vm, this, args) or_return
	d := e.d
	version := d.version
	done, host := false, Id(0)
	if is_enabled(e, c) {
		done = command_do(e, c, value)
		if e.range != nil {
			if e.carried {
				lives_order(d)
			}
			host = host_around(e, starts(e).node)
		}
	}
	edit_end(e, was) or_return
	if e.changed || d.version != version { // From here on, scripts run.
		scripts_start(d, d.tree.html, d.tree.html) or_return
		if done && host != 0 {
			input_tell(d, host, c) or_return
		}
	}
	return js.bool_value(done), true
}

@(private = "file")
input_tell :: proc "contextless" (d: ^Dom, host: Id, c: Command) -> bool {
	vm := &d.vm
	target, _ := js.as_host(wrap(d, host) or_return)
	name := text_value(vm, "input") or_return
	type := text_value(vm, COMMANDS[c].type) or_return
	event := event_make(d, .Input_Event, name, {.Ready, .Trusted, .Bubbles}) or_return
	js.keep(vm, js.object_value(event))
	field_put(event, .Input_Event, "inputType", type)
	_ = dispatch(d, target, event) or_return
	return true
}

@(private)
document_query_enabled :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return command_query(vm, this, args, .Enabled)}
@(private)
document_query_mixed :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return command_query(vm, this, args, .Indeterm)}
@(private)
document_query_state :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return command_query(vm, this, args, .State)}
@(private)
document_query_supported :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return command_query(vm, this, args, .Supported)}
@(private)
document_query_value :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return command_query(vm, this, args, .Value)}

@(private = "file")
command_query :: proc "contextless" (vm: ^VM, this: Value, args: []Value, what: Query) -> (result: Value, ok: bool) {
	e, c, was := edit_begin(vm, this, args) or_return
	result = js.FALSE
	switch what {
	case .Enabled:   result = js.bool_value(is_enabled(e, c))
	case .Supported: result = js.bool_value(c != .None)
	case .Indeterm:
		if e.range != nil {
			result = js.bool_value(is_mixed(e, c))
		}
	case .State:
		if c == .Style_With_Css {
			result = js.bool_value(e.d.editing.with_css)
		} else if e.range != nil {
			result = js.bool_value(is_on(e, c))
		}
	case .Value:
		text := text_of_value(e, c)
		made, is_made := text_value(vm, text)
		check(e, is_made)
		result = made
	}
	return result, edit_end(e, was)
}

@(private = "file")
Query :: enum {
	Enabled,
	Indeterm,
	State,
	Supported,
	Value,
}

// https://html.spec.whatwg.org/multipage/interaction.html#making-entire-documents-editable:-the-designmode-idl-attribute
@(private)
document_get_design :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, root := this_document(vm, this) or_return
	return text_value(vm, "on" if d.editing.design && root == html.ROOT else "off")
}

@(private)
document_set_design :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, root := this_document(vm, this) or_return
	buffer: [256]u8
	name, _ := name_take(arg_string(vm, args, 0) or_return, &buffer, true)
	if root == html.ROOT && (name == "on" || name == "off") {
		d.editing.design = name == "on"
	}
	return js.UNDEFINED, true
}

// https://html.spec.whatwg.org/multipage/interaction.html#dom-contenteditable
@(private)
element_get_editable :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	return text_value(vm, EDITABLE_NAMES[editable_of(d, id)])
}

@(private)
element_set_editable :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	buffer: [256]u8
	name, _ := name_take(arg_string(vm, args, 0) or_return, &buffer, true)
	for one, which in EDITABLE_NAMES {
		if one == name {
			return js.UNDEFINED, attr_drop(d, id, "contenteditable") if which == .Inherit else attr_put(d, id, "contenteditable", one)
		}
	}
	return js.UNDEFINED, throw_dom(d, .Syntax, "This is no value of contentEditable")
}

// https://html.spec.whatwg.org/multipage/interaction.html#dom-iscontenteditable
@(private)
element_is_editable :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	for at := id; at != 0; at = doc(d).nodes[at].parent {
		spend(d, 1)
		if editable := editable_of(d, at); editable != .Inherit && is_html_element(d, at) {
			return js.bool_value(editable != .False), true
		}
	}
	return js.bool_value(d.editing.design && top_of(d, id) == html.ROOT), true
}
