package html

// #parsing-main-inbody. The names behind # here are places on https://html.spec.whatwg.org/multipage/parsing.html
@(private)
in_body :: proc "contextless" (p: ^Parser) -> bool {
	switch p.token.kind {
	case .Text:
		reconstruct(p)
		p.framed |= !is_blank(p)
		insert_text(p, p.token.text)
	case .Doctype, .Comment, .Instruction:
	case .Finish: return in_template(p) if p.template_count > 0 else finish(p)
	case .Start:  return body_start(p)
	case .End:    return body_end(p)
	}
	return false
}

@(private)
body_start :: proc "contextless" (p: ^Parser) -> bool {
	t := &p.token
	#partial switch t.tag {
	case .Html:
		if !is_open(p, .Template) && p.open_count > 0 {
			attrs_merge(p, p.open[0])
		}
	case .Base, .Basefont, .Bgsound, .Link, .Meta, .Noframes, .Script, .Style, .Template, .Title: return in_head(p)
	case .Body:
		if tag_at(p, 1) == .Body && p.open_count > 1 && !is_open(p, .Template) {
			p.framed = true
			attrs_merge(p, p.open[1])
		}
	case .Frameset:
		if p.open_count > 1 && tag_at(p, 1) == .Body && !p.framed {
			unlink(p.d, p.open[1])
			p.d.body = 0
			p.open_count = 1
			insert(p)
			p.mode = .In_Frameset
		}
	case .Address, .Article, .Aside, .Blockquote, .Center, .Details, .Dialog, .Dir, .Div, .Dl, .Fieldset, .Figcaption,
	     .Figure, .Footer, .Header, .Hgroup, .Main, .Menu, .Nav, .Ol, .P, .Search, .Section, .Summary, .Ul:
		p_close(p)
		insert(p)
	case .H1, .H2, .H3, .H4, .H5, .H6:
		p_close(p)
		if .Heading in tag_properties[current_tag(p)] {
			pop(p)
		}
		insert(p)
	case .Pre, .Listing:
		p_close(p)
		insert(p)
		p.line_skip, p.framed = true, true
	case .Form:
		if p.form != 0 && p.template_count == 0 {
			return false
		}
		p_close(p)
		made := insert(p)
		if p.template_count == 0 {
			p.form = made
		}
	case .Li, .Dd, .Dt:
		p.framed = true
		for i := p.open_count - 1; i >= 0; i -= 1 {
			tag := tag_at(p, i)
			if (t.tag == .Li && tag == .Li) || (t.tag != .Li && (tag == .Dd || tag == .Dt)) {
				implied_end(p, tag)
				pop_until(p, tag)
				break
			}
			if .Special in tag_properties[tag] && tag != .Address && tag != .Div && tag != .P {
				break
			}
		}
		p_close(p)
		insert(p)
	case .Plaintext:
		p_close(p)
		insert(p)
		p.raw = .Rest
	case .Button:
		if has(p, .Any, .Button) {
			implied_end(p)
			pop_until(p, .Button)
		}
		reconstruct(p)
		insert(p)
		p.framed = true
	case .A:
		if at := active_named(p, .A); at >= 0 {
			old := p.active[at]
			adopt(p, .A)
			if again := active_find(p, old); again >= 0 {
				active_remove(p, again)
			}
			if again := open_find(p, old); again >= 0 {
				open_remove(p, again)
			}
		}
		reconstruct(p)
		active_push(p, insert(p))
	case .B, .Big, .Code, .Em, .Font, .I, .S, .Small, .Strike, .Strong, .Tt, .U:
		reconstruct(p)
		active_push(p, insert(p))
	case .Nobr:
		reconstruct(p)
		if has(p, .Any, .Nobr) {
			adopt(p, .Nobr)
			reconstruct(p)
		}
		active_push(p, insert(p))
	case .Applet, .Marquee, .Object:
		reconstruct(p)
		insert(p)
		marker_add(p)
		p.framed = true
	case .Table:
		if !p.d.quirks {
			p_close(p)
		}
		insert(p)
		p.framed = true
		p.mode = .In_Table
	case .Area, .Br, .Embed, .Img, .Keygen, .Wbr:
		reconstruct(p)
		insert_void(p)
		p.framed = true
	case .Input:
		if host_tag(p) == .Select {
			return false
		}
		if has(p, .Any, .Select) {
			pop_until(p, .Select)
		}
		reconstruct(p)
		type, _ := attr(p.d, insert_void(p), "type")
		p.framed |= !same(type, "hidden")
	case .Param, .Source, .Track: insert_void(p)
	case .Hr:
		p_close(p)
		if has(p, .Any, .Select) {
			implied_end(p)
		}
		insert_void(p)
		p.framed = true
	case .Image:
		t.tag = .Img
		return true
	case .Textarea:
		insert(p)
		p.line_skip = true
		p.raw, p.raw_name = .References, "textarea"
		p.framed = true
		p.original, p.mode = p.mode, .In_Text
	case .Xmp:
		p_close(p)
		reconstruct(p)
		p.framed = true
		raw_begin(p, .Plain)
	case .Iframe:
		p.framed = true
		raw_begin(p, .Plain)
	case .Noembed: raw_begin(p, .Plain)
	case .Noscript:
		if p.scripts {
			raw_begin(p, .Plain)
			return false
		}
		reconstruct(p)
		insert(p)
	case .Select:
		if host_tag(p) == .Select {
			return false
		}
		if has(p, .Any, .Select) {
			pop_until(p, .Select)
			return false
		}
		reconstruct(p)
		insert(p)
		p.framed = true
	case .Option:
		if has(p, .Any, .Select) {
			implied_end(p, .Optgroup)
		} else if current_tag(p) == .Option {
			pop(p)
		}
		reconstruct(p)
		insert(p)
	case .Optgroup:
		if has(p, .Any, .Select) {
			implied_end(p)
		} else if current_tag(p) == .Option {
			pop(p)
		}
		reconstruct(p)
		insert(p)
	case .Rb, .Rtc:
		if has(p, .Any, .Ruby) {
			implied_end(p)
		}
		insert(p)
	case .Rp, .Rt:
		if has(p, .Any, .Ruby) {
			implied_end(p, .Rtc)
		}
		insert(p)
	case .Math, .Svg:
		reconstruct(p)
		insert(p, .Math if t.tag == .Math else .Svg)
		if t.closes {
			pop(p)
		}
	case .Caption, .Col, .Colgroup, .Frame, .Head, .Tbody, .Td, .Tfoot, .Th, .Thead, .Tr:
	case:
		reconstruct(p)
		insert(p)
	}
	return false
}

@(private)
body_end :: proc "contextless" (p: ^Parser) -> bool {
	tag := p.token.tag
	#partial switch tag {
	case .Template: return in_head(p)
	case .Body, .Html:
		if has(p, .Any, .Body) {
			p.mode = .After_Body
			return tag == .Html
		}
	case .Address, .Article, .Aside, .Blockquote, .Button, .Center, .Details, .Dialog, .Dir, .Div, .Dl, .Fieldset, .Figcaption,
	     .Figure, .Footer, .Header, .Hgroup, .Listing, .Main, .Menu, .Nav, .Ol, .Pre, .Search, .Section, .Select, .Summary, .Ul:
		if has(p, .Any, tag) {
			implied_end(p)
			pop_until(p, tag)
		}
	case .Form:
		if p.template_count > 0 {
			if has(p, .Any, .Form) {
				implied_end(p)
				pop_until(p, .Form)
			}
			return false
		}
		form := p.form
		p.form = 0
		at := open_find(p, form) if form != 0 else -1
		if at < 0 || !has(p, .Any, .Form) {
			return false
		}
		implied_end(p)
		if at = open_find(p, form); at >= 0 {
			open_remove(p, at)
		}
	case .P:
		if !has(p, .Button, .P) {
			insert_as(p, .P)
		}
		p_close(p)
	case .Li:
		if has(p, .List, .Li) {
			implied_end(p, .Li)
			pop_until(p, .Li)
		}
	case .Dd, .Dt:
		if has(p, .Any, tag) {
			implied_end(p, tag)
			pop_until(p, tag)
		}
	case .H1, .H2, .H3, .H4, .H5, .H6:
		if has(p, .Any, .H1, .H2, .H3, .H4, .H5, .H6) {
			implied_end(p)
			pop_until(p, .H1, .H2, .H3, .H4, .H5, .H6)
		}
	case .A, .B, .Big, .Code, .Em, .Font, .I, .Nobr, .S, .Small, .Strike, .Strong, .Tt, .U: adopt(p, tag)
	case .Applet, .Marquee, .Object:
		if has(p, .Any, tag) {
			implied_end(p)
			pop_until(p, tag)
			marker_clear(p)
		}
	case .Br:
		reconstruct(p)
		insert_as(p, .Br)
		pop(p)
		p.framed = true
	case: end_other(p)
	}
	return false
}

// "Any other end tag"
@(private)
end_other :: proc "contextless" (p: ^Parser) {
	d := p.d
	for i := p.open_count - 1; i > 0; i -= 1 {
		n := &d.nodes[p.open[i]]
		if n.space == .None && n.tag == p.token.tag && (n.tag != .Unknown || text_of(d, n.text) == text_of(d, p.token.name)) {
			for p.open_count - 1 > i && (.Implied in tag_properties[current_tag(p)]) {
				pop(p)
			}
			p.open_count = i
			return
		}
		if .Special in tag_properties[tag_at(p, i)] || (n.space != .None && is_integration(d, p.open[i])) {
			return
		}
	}
}

// -- Tables --

// #parsing-main-intable
@(private)
in_table :: proc "contextless" (p: ^Parser) -> bool {
	t := &p.token
	switch t.kind {
	case .Text:
		#partial switch current_tag(p) {
		case .Table, .Tbody, .Template, .Tfoot, .Thead, .Tr:
			if is_blank(p) { // #parsing-main-intabletext
				insert_text(p, t.text)
				return false
			}
		}
	case .Doctype, .Comment, .Instruction: return false
	case .Finish: return in_body(p)
	case .Start:
		#partial switch t.tag {
		case .Caption:
			clear_to(p, .Table)
			marker_add(p)
			insert(p)
			p.mode = .In_Caption
			return false
		case .Colgroup:
			clear_to(p, .Table)
			insert(p)
			p.mode = .In_Column_Group
			return false
		case .Col:
			clear_to(p, .Table)
			insert_as(p, .Colgroup)
			return go(p, .In_Column_Group)
		case .Tbody, .Tfoot, .Thead:
			clear_to(p, .Table)
			insert(p)
			p.mode = .In_Table_Body
			return false
		case .Td, .Th, .Tr:
			clear_to(p, .Table)
			insert_as(p, .Tbody)
			return go(p, .In_Table_Body)
		case .Table:
			if !has(p, .Table, .Table) {
				return false
			}
			pop_until(p, .Table)
			mode_reset(p)
			return true
		case .Style, .Script, .Template: return in_head(p)
		case .Input:
			hidden := false
			for a in p.d.attrs[t.attrs:][:t.attr_count] {
				hidden |= text_of(p.d, a.name) == "type" && same(text_of(p.d, a.value), "hidden")
			}
			if hidden {
				insert_void(p)
				return false
			}
		case .Form:
			if in_template := p.template_count > 0; in_template || p.form == 0 {
				made := insert(p)
				p.form = p.form if in_template else made
				pop(p)
			}
			return false
		}
	case .End:
		#partial switch t.tag {
		case .Table:
			if has(p, .Table, .Table) {
				pop_until(p, .Table)
				mode_reset(p)
			}
			return false
		case .Body, .Caption, .Col, .Colgroup, .Html, .Tbody, .Td, .Tfoot, .Th, .Thead, .Tr: return false
		case .Template: return in_head(p)
		}
	}
	p.foster = true
	again := in_body(p)
	p.foster = false
	return again
}

// #parsing-main-incaption
@(private)
in_caption :: proc "contextless" (p: ^Parser) -> bool {
	#partial switch p.token.kind {
	case .Start:
		#partial switch p.token.tag {
		case .Caption, .Col, .Colgroup, .Tbody, .Td, .Tfoot, .Th, .Thead, .Tr: return caption_close(p)
		}
	case .End:
		#partial switch p.token.tag {
		case .Caption:
			caption_close(p)
			return false
		case .Table: return caption_close(p)
		case .Body, .Col, .Colgroup, .Html, .Tbody, .Td, .Tfoot, .Th, .Thead, .Tr: return false
		}
	}
	return in_body(p)
}

@(private)
caption_close :: proc "contextless" (p: ^Parser) -> bool {
	if !has(p, .Table, .Caption) {
		return false
	}
	implied_end(p)
	pop_until(p, .Caption)
	marker_clear(p)
	p.mode = .In_Table
	return true
}

// #parsing-main-incolgroup
@(private)
in_column_group :: proc "contextless" (p: ^Parser) -> bool {
	t := &p.token
	#partial switch t.kind {
	case .Doctype: return false
	case .Finish: return in_body(p)
	case .Text:
		insert_text(p, space_split(p))
		if t.text.count == 0 {
			return false
		}
	case .Start:
		#partial switch t.tag {
		case .Html: return in_body(p)
		case .Col:
			insert_void(p)
			return false
		case .Template: return in_head(p)
		}
	case .End:
		#partial switch t.tag {
		case .Colgroup:
			if current_tag(p) == .Colgroup {
				pop(p)
				p.mode = .In_Table
			}
			return false
		case .Col: return false
		case .Template: return in_head(p)
		}
	}
	if current_tag(p) != .Colgroup {
		return false
	}
	pop(p)
	return go(p, .In_Table)
}

// #parsing-main-intbody
@(private)
in_table_body :: proc "contextless" (p: ^Parser) -> bool {
	t := &p.token
	#partial switch t.kind {
	case .Start:
		#partial switch t.tag {
		case .Tr:
			clear_to(p, .Tbody, .Tfoot, .Thead)
			insert(p)
			p.mode = .In_Row
			return false
		case .Th, .Td:
			clear_to(p, .Tbody, .Tfoot, .Thead)
			insert_as(p, .Tr)
			return go(p, .In_Row)
		case .Caption, .Col, .Colgroup, .Tbody, .Tfoot, .Thead: return rows_close(p)
		}
	case .End:
		#partial switch t.tag {
		case .Tbody, .Tfoot, .Thead:
			if has(p, .Table, t.tag) {
				clear_to(p, .Tbody, .Tfoot, .Thead)
				pop(p)
				p.mode = .In_Table
			}
			return false
		case .Table: return rows_close(p)
		case .Body, .Caption, .Col, .Colgroup, .Html, .Td, .Th, .Tr: return false
		}
	}
	return in_table(p)
}

@(private)
rows_close :: proc "contextless" (p: ^Parser) -> bool {
	if !has(p, .Table, .Tbody, .Thead, .Tfoot) {
		return false
	}
	clear_to(p, .Tbody, .Tfoot, .Thead)
	pop(p)
	return go(p, .In_Table)
}

// #parsing-main-intr
@(private)
in_row :: proc "contextless" (p: ^Parser) -> bool {
	t := &p.token
	#partial switch t.kind {
	case .Start:
		#partial switch t.tag {
		case .Th, .Td:
			clear_to(p, .Tr)
			insert(p)
			p.mode = .In_Cell
			marker_add(p)
			return false
		case .Caption, .Col, .Colgroup, .Tbody, .Tfoot, .Thead, .Tr: return row_close(p)
		}
	case .End:
		#partial switch t.tag {
		case .Tr:
			row_close(p)
			return false
		case .Table: return row_close(p)
		case .Tbody, .Tfoot, .Thead: return has(p, .Table, t.tag) && row_close(p)
		case .Body, .Caption, .Col, .Colgroup, .Html, .Td, .Th: return false
		}
	}
	return in_table(p)
}

@(private)
row_close :: proc "contextless" (p: ^Parser) -> bool {
	if !has(p, .Table, .Tr) {
		return false
	}
	clear_to(p, .Tr)
	pop(p)
	return go(p, .In_Table_Body)
}

// #parsing-main-intd
@(private)
in_cell :: proc "contextless" (p: ^Parser) -> bool {
	t := &p.token
	#partial switch t.kind {
	case .Start:
		#partial switch t.tag {
		case .Caption, .Col, .Colgroup, .Tbody, .Td, .Tfoot, .Th, .Thead, .Tr: return cell_close(p)
		}
	case .End:
		#partial switch t.tag {
		case .Td, .Th:
			if has(p, .Table, t.tag) {
				implied_end(p)
				pop_until(p, t.tag)
				marker_clear(p)
				p.mode = .In_Row
			}
			return false
		case .Body, .Caption, .Col, .Colgroup, .Html: return false
		case .Table, .Tbody, .Tfoot, .Thead, .Tr: return has(p, .Table, t.tag) && cell_close(p)
		}
	}
	return in_body(p)
}

// #close-the-cell
@(private)
cell_close :: proc "contextless" (p: ^Parser) -> bool {
	if !has(p, .Table, .Td, .Th) {
		return false
	}
	implied_end(p)
	pop_until(p, .Td, .Th)
	marker_clear(p)
	return go(p, .In_Row)
}

// -- The rest --

// #parsing-main-intemplate
@(private)
in_template :: proc "contextless" (p: ^Parser) -> bool {
	t := &p.token
	switch t.kind {
	case .Text, .Doctype, .Comment, .Instruction: return in_body(p)
	case .Finish:
		if !is_open(p, .Template) {
			return finish(p)
		}
		pop_until(p, .Template)
		marker_clear(p)
		p.template_count = max(p.template_count - 1, 0)
		mode_reset(p)
		return true
	case .End: return in_head(p) if t.tag == .Template else false
	case .Start:
	}
	mode := Mode.In_Body
	#partial switch t.tag {
	case .Base, .Basefont, .Bgsound, .Link, .Meta, .Noframes, .Script, .Style, .Template, .Title: return in_head(p)
	case .Caption, .Colgroup, .Tbody, .Tfoot, .Thead: mode = .In_Table
	case .Col:      mode = .In_Column_Group
	case .Tr:       mode = .In_Table_Body
	case .Td, .Th:  mode = .In_Row
	}
	p.template_count = max(p.template_count - 1, 0)
	template_push(p, mode)
	return go(p, mode)
}

// #parsing-main-afterbody
@(private)
after_body :: proc "contextless" (p: ^Parser) -> bool {
	#partial switch p.token.kind {
	case .Doctype: return false
	case .Finish: return finish(p)
	case .Text:
		if is_blank(p) {
			return in_body(p)
		}
	case .Start:
		if p.token.tag == .Html {
			return in_body(p)
		}
	case .End:
		if p.token.tag == .Html {
			p.mode = .After_After_Body if p.host == 0 else p.mode
			return false
		}
	}
	return go(p, .In_Body)
}

// #parsing-main-inframeset
@(private)
in_frameset :: proc "contextless" (p: ^Parser) -> bool {
	#partial switch p.token.kind {
	case .Text: spaces_insert(p)
	case .Finish: return finish(p)
	case .Start:
		#partial switch p.token.tag {
		case .Html:     return in_body(p)
		case .Frameset: insert(p)
		case .Frame:    insert_void(p)
		case .Noframes: return in_head(p)
		}
	case .End:
		if p.token.tag == .Frameset && p.open_count > 1 {
			pop(p)
			if current_tag(p) != .Frameset && p.host == 0 {
				p.mode = .After_Frameset
			}
		}
	}
	return false
}

// #parsing-main-afterframeset
@(private)
after_frameset :: proc "contextless" (p: ^Parser) -> bool {
	#partial switch p.token.kind {
	case .Text: spaces_insert(p)
	case .Finish: return finish(p)
	case .Start:
		if p.token.tag == .Html {
			return in_body(p)
		}
		return in_head(p) if p.token.tag == .Noframes else false
	case .End:
		if p.token.tag == .Html {
			p.mode = .After_After_Frameset
		}
	}
	return false
}

// Only the white space of a text
@(private)
spaces_insert :: proc "contextless" (p: ^Parser) {
	for p.token.text.count > 0 {
		insert_text(p, space_split(p))
		for p.token.text.count > 0 && !is_space(p.d.bytes[p.token.text.at]) {
			p.token.text.at += 1
			p.token.text.count -= 1
		}
	}
}

// -- Drawings and formulas --

// #html-integration-point and #mathml-text-integration-point: what is in it can be HTML again.
@(private)
is_integration :: proc "contextless" (d: ^Document, id: Id) -> bool {
	return is_math_text(d, id) || is_html_point(d, id)
}

@(private)
is_math_text :: proc "contextless" (d: ^Document, id: Id) -> bool {
	n := &d.nodes[id]
	return n.space == .Math && (n.tag == .Mi || n.tag == .Mo || n.tag == .Mn || n.tag == .Ms || n.tag == .Mtext)
}

@(private)
is_html_point :: proc "contextless" (d: ^Document, id: Id) -> bool {
	n := &d.nodes[id]
	if n.space == .Svg {
		return n.tag == .Foreignobject || n.tag == .Desc || n.tag == .Title
	}
	if n.space == .Math && n.tag == .Annotation_Xml {
		encoding, _ := attr(d, id, "encoding")
		return same(encoding, "text/html") || same(encoding, "application/xhtml+xml")
	}
	return false
}

// #tree-construction-dispatcher
@(private)
is_foreign_token :: proc "contextless" (p: ^Parser) -> bool {
	id := adjusted(p)
	t := &p.token
	if t.kind == .Finish {
		return false
	}
	if is_math_text(p.d, id) && (t.kind == .Text || (t.kind == .Start && t.tag != .Mglyph && text_of(p.d, t.name) != "malignmark")) {
		return false
	}
	if n := &p.d.nodes[id]; n.space == .Math && n.tag == .Annotation_Xml && t.kind == .Start && t.tag == .Svg {
		return false
	}
	return !(is_html_point(p.d, id) && (t.kind == .Text || t.kind == .Start))
}

// #parsing-main-inforeign
@(private)
in_foreign :: proc "contextless" (p: ^Parser) -> bool {
	d, t := p.d, &p.token
	#partial switch t.kind {
	case .Text:
		p.framed |= !is_blank(p)
		insert_text(p, t.text)
	case .Start:
		breaks := false
		#partial switch t.tag {
		case .B, .Big, .Blockquote, .Body, .Br, .Center, .Code, .Dd, .Div, .Dl, .Dt, .Em, .Embed, .H1, .H2, .H3, .H4, .H5, .H6,
		     .Head, .Hr, .I, .Img, .Li, .Listing, .Menu, .Meta, .Nobr, .Ol, .P, .Pre, .Ruby, .S, .Small, .Span, .Strong,
		     .Strike, .Sub, .Sup, .Table, .Tt, .U, .Ul, .Var: breaks = true
		case .Font:
			for a in d.attrs[t.attrs:][:t.attr_count] {
				name := text_of(d, a.name)
				breaks |= name == "color" || name == "face" || name == "size"
			}
		}
		if breaks {
			foreign_leave(p)
			return mode_do(p, p.mode)
		}
		insert(p, d.nodes[adjusted(p)].space)
		if t.closes {
			pop(p)
		}
	case .End:
		if t.tag == .Br || t.tag == .P {
			foreign_leave(p)
			return mode_do(p, p.mode)
		}
		for i := p.open_count - 1; i > 0; i -= 1 {
			id := p.open[i]
			if d.nodes[id].space == .None {
				return mode_do(p, p.mode)
			}
			if same(name_of(d, id), text_of(d, t.name)) {
				p.open_count = i
				return false
			}
		}
	}
	return false
}

@(private)
foreign_leave :: proc "contextless" (p: ^Parser) {
	for p.open_count > 1 && p.d.nodes[current(p)].space != .None && !is_integration(p.d, current(p)) {
		pop(p)
	}
}
