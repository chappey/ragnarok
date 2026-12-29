#+vet !unused-procedures
package html

import "lib:encoding/charset"
import "lib:text/utf8"

/*
XML 1.0 with namespaces, read into the same tree as HTML. Unlike that it allows no mistakes.
https://www.w3.org/TR/xml/ and https://www.w3.org/TR/xml-names/

Left out: what a document type declares in brackets, so a reference to an entity from there is a mistake here. A CDATA section
becomes a Text. Elements are of the three namespaces that a Node can have, and one of another is taken for HTML.
*/

@(rodata)
SPACES := [Space]string{.None = "http://www.w3.org/1999/xhtml", .Svg = "http://www.w3.org/2000/svg", .Math = "http://www.w3.org/1998/Math/MathML"}

// -- Characters and names --

// https://www.w3.org/TR/xml/#NT-Char
@(private)
is_xml_char :: proc "contextless" (c: rune) -> bool {
	switch c {
	case '\t', '\n', '\r', 0x20 ..= 0xD7FF, 0xE000 ..= 0xFFFD, 0x10000 ..= 0x10FFFF: return true
	}
	return false
}

is_xml_text :: proc "contextless" (text: string) -> bool {
	for at := 0; at < len(text); {
		c, size := utf8.decode_rune(transmute([]u8)text[at:])
		(size > 0 && is_xml_char(c)) or_return
		at += size
	}
	return true
}

// How much of the start of a text is a name. https://www.w3.org/TR/xml/#NT-Name
@(private)
xml_name :: proc "contextless" (text: string) -> (count: int) {
	for count < len(text) {
		c, size := utf8.decode_rune(transmute([]u8)text[count:])
		if size == 0 {
			return
		}
		switch c {
		case ':', 'A' ..= 'Z', '_', 'a' ..= 'z', 0xC0 ..= 0xD6, 0xD8 ..= 0xF6, 0xF8 ..= 0x2FF, 0x370 ..= 0x37D, 0x37F ..= 0x1FFF,
		     0x200C ..= 0x200D, 0x2070 ..= 0x218F, 0x2C00 ..= 0x2FEF, 0x3001 ..= 0xD7FF, 0xF900 ..= 0xFDCF, 0xFDF0 ..= 0xFFFD, 0x10000 ..= 0xEFFFF:
		case '-', '.', '0' ..= '9', 0xB7, 0x300 ..= 0x36F, 0x203F ..= 0x2040:
			if count == 0 {
				return
			}
		case: return
		}
		count += size
	}
	return
}

is_xml_name :: proc "contextless" (text: string) -> bool {
	return text != "" && xml_name(text) == len(text)
}

// Where the white space ends that begins at a place, if there is any. https://www.w3.org/TR/xml/#NT-S
@(private = "file")
space_end :: proc "contextless" (text: string, from: int) -> (at: int) {
	at = from
	for at < len(text) && (text[at] == ' ' || text[at] == '\t' || text[at] == '\n' || text[at] == '\r') {
		at += 1
	}
	return
}

@(private = "file")
begins :: proc "contextless" (text: string, at: int, with: string) -> bool {
	return at + len(with) <= len(text) && text[at:][:len(with)] == with
}

@(private = "file")
text_find :: proc "contextless" (text: string, from: int, what: string) -> (at: int, ok: bool) {
	for at = from; at + len(what) <= len(text); at += 1 {
		if text[at] == what[0] && begins(text, at, what) {
			return at, true
		}
	}
	return
}

@(private = "file")
Entity :: struct {
	text: string,
	char: rune,
}
@(private = "file", rodata)
ENTITIES := [?]Entity{{"&amp;", '&'}, {"&lt;", '<'}, {"&gt;", '>'}, {"&quot;", '"'}, {"&apos;", '\''}}

// What the reference means that a text begins with, and how long it is, or 0 if that is none.
// https://www.w3.org/TR/xml/#NT-Reference
@(private = "file")
reference_read :: proc "contextless" (text: string) -> (c: rune, size: int) {
	if !begins(text, 0, "&#") {
		for one in ENTITIES {
			if begins(text, 0, one.text) {
				return one.char, len(one.text)
			}
		}
		return
	}
	is_hex := begins(text, 2, "x")
	first := 3 if is_hex else 2
	at := first
	for ; at < len(text) && text[at] != ';'; at += 1 {
		digit: rune
		switch b := text[at]; {
		case is_digit(b): digit = rune(b - '0')
		case is_hex && lower(b) >= 'a' && lower(b) <= 'f': digit = rune(lower(b) - 'a') + 10
		case: return
		}
		c = min(c * (16 if is_hex else 10) + digit, 0x110000)
	}
	if at == first || at == len(text) || !is_xml_char(c) {
		return 0, 0
	}
	return c, at + 1
}

// Puts a text with its references replaced into `into`, which can be that text itself, as it never gets longer.
// False if something in it is no reference.
xml_decode :: proc "contextless" (text: string, into: []u8) -> (count: int, ok: bool) {
	for at := 0; at < len(text); {
		if text[at] != '&' {
			into[count] = text[at]
			count += 1
			at += 1
			continue
		}
		c, size := reference_read(text[at:])
		(size > 0) or_return
		bytes, wide := utf8.encode_rune(c)
		count += copy(into[count:], bytes[:wide])
		at += size
	}
	return count, true
}

// The value in quotes that begins at a place, still with its references, and where it goes on behind that.
// https://www.w3.org/TR/xml/#NT-AttValue
@(private = "file")
value_read :: proc "contextless" (text: string, from: int) -> (value: Span, next: int, ok: bool) {
	(from < len(text) && (text[from] == '"' || text[from] == '\'')) or_return
	for at := from + 1; at < len(text); {
		if text[at] == text[from] {
			return span(from + 1, at), at + 1, true
		}
		c, size := utf8.decode_rune(transmute([]u8)text[at:])
		if c == '&' {
			_, size = reference_read(text[at:])
		}
		(size > 0 && c != '<' && is_xml_char(c)) or_return
		at += size
	}
	return
}

// A name, an equals sign and a value. https://www.w3.org/TR/xml/#NT-Attribute
@(private = "file")
attr_read :: proc "contextless" (text: string, from: int) -> (a: Attr, next: int, ok: bool) {
	size := xml_name(text[from:])
	(size > 0) or_return
	a.name = span(from, from + size)
	at := space_end(text, from + size)
	begins(text, at, "=") or_return
	a.value, next = value_read(text, space_end(text, at + 1)) or_return
	return a, next, true
}

// -- What looks like attributes in an Instruction --

part_of :: proc "contextless" (text: string, s: Span) -> string {
	return text[s.at:][:s.count]
}

// Finds them in the data. There are none at all if anything else is in it, if a name is there twice, or if they do not
// fit into `into`. The values still have their references. https://www.w3.org/TR/xml-stylesheet/#NT-PseudoAtts
pseudos_read :: proc "contextless" (data: string, into: []Attr) -> (count: int) {
	at := 0
	for {
		from := at
		at = space_end(data, at)
		if at == len(data) {
			return
		}
		a, next, ok := attr_read(data, at)
		if !ok || count > 0 && at == from || count == len(into) {
			return 0
		}
		if _, ends := text_find(part_of(data, a.value), 0, "?>"); ends {
			return 0
		}
		for other in into[:count] {
			if part_of(data, other.name) == part_of(data, a.name) {
				return 0
			}
		}
		into[count] = a
		count += 1
		at = next
	}
}

// Writes the data anew, without the attribute `index`, and with `name` in its place if that is not "", or behind all others if
// there is none with that index. Returns how many bytes it takes, also if that is more than fits.
// https://dom.spec.whatwg.org/#update-data-from-attributes
pseudos_write :: proc "contextless" (into: []u8, data: string, list: []Attr, index: int, name, value: string) -> int {
	one :: proc "contextless" (w: ^Writer, name, value: string, has_references: bool) {
		write(w, " " if w.count > 0 else "", name, "=\"")
		from := 0
		for at := 0; at < len(value); {
			c, size := rune(value[at]), 1
			if c == '&' && has_references {
				c, size = reference_read(value[at:])
			}
			text := ""
			switch c {
			case '&': text = "&amp;"
			case '"': text = "&quot;"
			case '<': text = "&lt;"
			case '>': text = "&gt;"
			}
			if text != "" || size > 1 {
				bytes, wide := utf8.encode_rune(c)
				write(w, value[from:at], text if text != "" else string(bytes[:wide]))
				from = at + size
			}
			at += size
		}
		write(w, value[from:], "\"")
	}
	w := Writer{into = into}
	for a, i in list {
		if i != index {
			one(&w, part_of(data, a.name), part_of(data, a.value), true)
		} else if name != "" {
			one(&w, name, value, false)
		}
	}
	if index < 0 || index >= len(list) {
		one(&w, name, value, false)
	}
	return w.count
}

// -- A document --

/*
Reads a whole document, and gives a Fragment that is to be its Document; or 0 if there is no room for all of it. One with a
mistake has nothing but a <parsererror> in it. What it cost is added to `work`.
https://html.spec.whatwg.org/multipage/dynamic-markup-insertion.html#dom-domparser-parsefromstring
*/
xml_read :: proc "contextless" (d: ^Document, text: string) -> Id {
	was_cut := d.cut
	defer d.cut = was_cut
	top := fragment_new(d)
	from, count := d.used, 0
	count, d.cut = charset.decode(d.bytes[from:], transmute([]u8)text, .Utf8)
	if top == 0 || d.cut {
		tree_free(d, top)
		return 0
	}
	d.used += count
	if document_read(d, top, string(d.bytes[:d.used]), from) {
		return top
	}
	tree_free(d, top)
	if d.cut {
		return 0
	}
	top = fragment_new(d)
	fault, note := element_new(d, "parsererror"), text_new(d, "This is not well-formed XML")
	if top == 0 || fault == 0 || note == 0 {
		for id in ([3]Id{top, fault, note}) {
			tree_free(d, id)
		}
		return 0
	}
	link(d, fault, top, 0)
	link(d, note, fault, 0)
	return top
}

// `text` is all of d.bytes, so places in it are those of a Span, and the document begins at `from`. False if there is a mistake, or
// no room, and then `cut` is set. Until an element is closed, its `user` is where its name stands.
// https://www.w3.org/TR/xml/#NT-document
@(private = "file")
document_read :: proc "contextless" (d: ^Document, top: Id, text: string, from: int) -> bool {
	put :: proc "contextless" (d: ^Document, open: Id, n: Node) -> bool {
		id := node_new(d, n)
		(id != 0) or_return
		link(d, id, inside(d, open), 0)
		return true
	}
	at := from
	if begins(text, at, "\uFEFF") {
		at += len("\uFEFF")
	}
	if begins(text, at, "<?xml") && space_end(text, at + 5) > at + 5 { // https://www.w3.org/TR/xml/#NT-XMLDecl
		end := text_find(text, at, "?>") or_return
		said := text[at + 5:end]
		list: [3]Attr
		(pseudos_read(said, list[:]) > 0 && part_of(said, list[0].name) == "version") or_return
		at = end + 2
	}
	open, depth := top, 0
	has_root, has_doctype := false, false
	for at < len(text) {
		start := at
		switch {
		case text[at] != '<':
			for at < len(text) && text[at] != '<' {
				at += 1
			}
			if open == top {
				(space_end(text, start) == at) or_return
				continue
			}
			some := text[start:at]
			_, ends := text_find(some, 0, "]]>")
			(!ends && is_xml_text(some)) or_return
			size := xml_decode(some, d.bytes[start:at]) or_return
			put(d, open, {kind = .Text, text = span(start, start + size)}) or_return
		case begins(text, at, "<!--"):
			end := text_find(text, at + 4, "--") or_return
			(begins(text, end, "-->") && is_xml_text(text[at + 4:end])) or_return
			put(d, open, {kind = .Comment, text = span(at + 4, end)}) or_return
			at = end + 3
		case begins(text, at, "<![CDATA["):
			end := text_find(text, at + 9, "]]>") or_return
			(open != top && is_xml_text(text[at + 9:end])) or_return
			put(d, open, {kind = .Text, text = span(at + 9, end)}) or_return
			at = end + 3
		case begins(text, at, "<?"):
			at += 2
			name_end := at + xml_name(text[at:])
			end := text_find(text, name_end, "?>") or_return
			data := space_end(text, name_end)
			(name_end > at && !same(text[at:name_end], "xml") && (data > name_end || data == end) && is_xml_text(text[data:end])) or_return
			put(d, open, {kind = .Instruction, text = span(data, end), attrs = pair_add(d, span(at, name_end), {})}) or_return
			at = end + 2
		case begins(text, at, "<!DOCTYPE"):
			(!has_doctype && !has_root) or_return
			has_doctype = true
			n: Node
			n, at = doctype_read(d, text, at + 9) or_return
			put(d, open, n) or_return
		case begins(text, at, "</"):
			(open != top) or_return
			at += 2
			name_at := int(d.nodes[open].user)
			name_end := at + xml_name(text[at:])
			(text[at:name_end] == text[name_at:][:xml_name(text[name_at:])]) or_return
			at = space_end(text, name_end)
			begins(text, at, ">") or_return
			at += 1
			d.nodes[open].user = 0
			open = around(d, open)
			depth -= 1
		case:
			(open != top || !has_root) or_return
			has_root = true
			n: Node
			is_empty: bool
			n, at, is_empty = element_read(d, open, text, at + 1) or_return
			id := node_new(d, n)
			(id != 0) or_return
			link(d, id, inside(d, open), 0)
			if !is_empty {
				(depth < DEPTH_MOST) or_return
				d.nodes[id].user = u32(start + 1)
				open = id
				depth += 1
			}
		}
		if d.cut {
			return false
		}
	}
	return open == top && has_root
}

// https://www.w3.org/TR/xml/#NT-doctypedecl, from behind its first word
@(private = "file")
doctype_read :: proc "contextless" (d: ^Document, text: string, from: int) -> (n: Node, next: int, ok: bool) {
	at := space_end(text, from)
	name_end := at + xml_name(text[at:])
	(at > from && name_end > at) or_return
	n = {kind = .Doctype, text = span(at, name_end)}
	at = space_end(text, name_end)
	ids: [2]Span
	is_public := begins(text, at, "PUBLIC")
	if is_public || begins(text, at, "SYSTEM") {
		(at > name_end) or_return
		at += 6
		for i in (0 if is_public else 1) ..< len(ids) {
			quote := space_end(text, at)
			(quote > at && (begins(text, quote, "\"") || begins(text, quote, "'"))) or_return
			end := text_find(text, quote + 1, text[quote:][:1]) or_return
			ids[i] = span(quote + 1, end)
			at = end + 1
		}
		at = space_end(text, at)
	}
	if begins(text, at, "[") {
		at += 1
		for !begins(text, at, "]") {
			(at < len(text)) or_return
			if begins(text, at, "<!--") {
				at = text_find(text, at + 4, "-->") or_return
			} else if text[at] == '"' || text[at] == '\'' {
				at = text_find(text, at + 1, text[at:][:1]) or_return
			}
			at += 1
		}
		at = space_end(text, at + 1)
	}
	(begins(text, at, ">") && is_xml_text(text[from:at])) or_return
	n.attrs = pair_add(d, ids[0], ids[1])
	return n, at + 1, true
}

// https://www.w3.org/TR/xml/#NT-STag, from its name on, and https://www.w3.org/TR/xml/#NT-EmptyElemTag
@(private = "file")
element_read :: proc "contextless" (d: ^Document, up: Id, text: string, from: int) -> (n: Node, next: int, is_empty, ok: bool) {
	name_end := from + xml_name(text[from:])
	(name_end > from) or_return
	first := d.attr_count
	at := name_end
	for {
		before := at
		at = space_end(text, at)
		if begins(text, at, ">") || begins(text, at, "/>") {
			break
		}
		(at > before) or_return
		a: Attr
		a, at = attr_read(text, at) or_return
		for other in d.attrs[first:d.attr_count] {
			(text_of(d, other.name) != text_of(d, a.name)) or_return
		}
		(d.attr_count - first < ATTRS_EACH_MOST) or_return
		if d.attr_count == len(d.attrs) {
			d.cut = true
			return
		}
		value := d.bytes[a.value.at:][:a.value.count]
		for &c in value { // https://www.w3.org/TR/xml/#AVNormalize
			c = ' ' if c == '\t' || c == '\n' else c
		}
		size := xml_decode(string(value), value) or_return
		a.value.count = u32(size)
		d.attrs[d.attr_count] = a
		d.attr_count += 1
	}
	is_empty = text[at] == '/'
	next = at + (2 if is_empty else 1)
	own := d.attrs[first:d.attr_count]

	prefix, local := name_split(text[from:name_end]) or_return
	space := space_find(d, own, up, prefix) or_return
	for a in own {
		if prefix, _ = name_split(text_of(d, a.name)) or_return; prefix != "" && prefix != "xmlns" {
			space_find(d, own, up, prefix) or_return
		}
	}
	for a in own { // They are asked for in small letters, as in HTML.
		for &c in d.bytes[a.name.at:][:a.name.count] {
			c = lower(c)
		}
	}
	name := span(name_end - len(local), name_end)
	if space != .None { // The same, but its end tag is still to be compared with the name as it is.
		has_room: bool
		if name, has_room = span_new(d, local); !has_room {
			d.cut = true
			return
		}
		for &c in d.bytes[name.at:][:name.count] {
			c = lower(c)
		}
	}
	tag := tag_find(text_of(d, name))
	n = {kind = .Element, tag = tag, space = space, text = name if tag == .Unknown else {}, attrs = u32(first), attr_count = u16(len(own))}
	return n, next, is_empty, true
}

// https://www.w3.org/TR/xml-names/#NT-QName
@(private = "file")
name_split :: proc "contextless" (name: string) -> (prefix, local: string, ok: bool) {
	at, has := text_find(name, 0, ":")
	if !has {
		return "", name, true
	}
	prefix, local = name[:at], name[at + 1:]
	return prefix, local, prefix != "" && is_xml_name(local) && local[0] != ':'
}

// The namespace that a prefix stands for in an element with these attributes that is about to go into `up`. False if there is none.
// https://www.w3.org/TR/xml-names/#scoping
@(private = "file")
space_find :: proc "contextless" (d: ^Document, own: []Attr, up: Id, prefix: string) -> (space: Space, ok: bool) {
	if prefix == "xml" {
		return .None, true
	}
	attrs := own
	for at := up; ; at = around(d, at) {
		d.work += 1 + len(attrs) / 4
		for a in attrs {
			name := text_of(d, a.name)
			is_it := name == "xmlns" if prefix == "" else begins(name, 0, "xmlns:") && same(name[6:], prefix)
			if !is_it {
				continue
			}
			value := text_of(d, a.value)
			for one, i in SPACES {
				if one == value {
					return i, true
				}
			}
			return .None, prefix == "" || value != ""
		}
		if at == 0 {
			return .None, prefix == ""
		}
		attrs = d.attrs[d.nodes[at].attrs:][:d.nodes[at].attr_count]
	}
}
