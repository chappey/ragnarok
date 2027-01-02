#+vet !unused-procedures
package html

import "lib:encoding/charset"

// A part of a page: read into the tree of that page, and written as text again.

/*
Reads a text as if it stood in `context`, which is an element, and gives a Fragment that is nowhere yet; or 0 if there is no
room for all of it. Nothing in it is found from the page. `p` is not the parser of a page that was not read to its end.
With `shadows` it can bring shadow trees with it, and `marks` are those that a <template for> in it can be for.
https://html.spec.whatwg.org/multipage/parsing.html#parsing-html-fragments

Without a `host` the text is a whole page, and what this gives is to be its Document. `quirks` is as for the page then.
*/
fragment_read :: proc "contextless" (p: ^Parser, d: ^Document, host: Id, text: string, shadows := false, quirks: ^bool = nil, marks := ~Mark_Kinds{}) -> Id {
	Kept :: struct {
		html, head, body: Id,
		cut, quirks:      bool,
	}
	kept := Kept{d.html, d.head, d.body, d.cut, d.quirks}
	d.head, d.cut = 0, false
	defer {
		d.html, d.head, d.body, d.cut, d.quirks = kept.html, kept.head, kept.body, kept.cut, kept.quirks
	}
	fragment := fragment_new(d)
	root := element_new(d, "html") if host != 0 else 0
	from := d.used
	count: int
	count, d.cut = charset.decode(d.bytes[from:], transmute([]u8)text, .Utf8)
	if fragment == 0 || host != 0 && root == 0 || d.cut {
		tree_free(d, fragment)
		tree_free(d, root)
		return 0
	}
	d.used += count
	names := p.names // which take longer to find than most of what scripts read here
	p^ = {}
	p.d, p.at, p.end, p.names = d, from, d.used, names
	p.host, p.shadows, p.marks = host, shadows, marks
	p.top = ROOT if host != 0 else fragment
	if host != 0 {
		host_enter(p, root)
	}
	parse_all(p)
	if quirks != nil {
		quirks^ = d.quirks
	}
	for root != 0 && d.nodes[root].first != 0 {
		link(d, d.nodes[root].first, fragment, 0)
	}
	tree_free(d, root)
	if d.cut {
		tree_free(d, fragment)
		return 0
	}
	return fragment
}

// The parser as it is within its `host`, for which `root` stands
@(private="file")
host_enter :: proc "contextless" (p: ^Parser, root: Id) {
	d, host := p.d, p.host
	push(p, root)
	n := &d.nodes[host]
	if n.space == .None {
		#partial switch n.tag {
		case .Title, .Textarea: p.raw = .References
		case .Style, .Xmp, .Iframe, .Noembed, .Noframes: p.raw = .Plain
		case .Script: p.raw = .Script
		case .Plaintext: p.raw = .Rest
		case .Template: template_push(p, .In_Template)
		}
	}
	mode_reset(p)
	for at := host; at != 0 && p.form == 0; at = d.nodes[at].parent {
		p.form = at if d.nodes[at].kind == .Element && d.nodes[at].tag == .Form else 0
	}
}

@(private)
Writer :: struct {
	into:  []u8,
	count: int, // also of what had no room
}

@(private)
write :: proc "contextless" (w: ^Writer, texts: ..string) {
	for text in texts {
		if w.count < len(w.into) {
			copy(w.into[w.count:], text)
		}
		w.count += len(text)
	}
}

// https://html.spec.whatwg.org/multipage/parsing.html#escapingString
@(private="file")
write_escaped :: proc "contextless" (w: ^Writer, text: string, in_attribute: bool) {
	from := 0
	for at := 0; at < len(text); at += 1 {
		name := ""
		switch text[at] {
		case '&': name = "&amp;"
		case '<': name = "&lt;"
		case '>': name = "&gt;"
		case '"': name = "&quot;" if in_attribute else ""
		case 0xC2: name = "&nbsp;" if at + 1 < len(text) && text[at + 1] == 0xA0 else ""
		}
		if name != "" {
			write(w, text[from:at], name)
			at += 1 if text[at] == 0xC2 else 0
			from = at + 1
		}
	}
	write(w, text[from:])
}

/*
Writes what is in a node, and with `itself` that too, as HTML. Returns how many bytes that are, or some number above that of
`into` if that is too small. Shadow trees with one of the flags in `shown` come too, each in front of the children of its host.
https://html.spec.whatwg.org/multipage/parsing.html#serialising-html-fragments
*/
serialize :: proc "contextless" (d: ^Document, top: Id, into: []u8, itself := false, shown := Shadow_Flags{}) -> int {
	// The first node in this one, or 0
	enter :: proc "contextless" (d: ^Document, w: ^Writer, id: Id, shown: Shadow_Flags) -> Id {
		if is_void(d, id) {
			return 0
		}
		if root := d.nodes[id].shadow; root != 0 && shadow_flags(d, root)^ & shown != {} {
			shadow_tag(d, w, root)
			if first := d.nodes[root].first; first != 0 {
				return first
			}
			write(w, "</template>")
		}
		return d.nodes[inside(d, id)].first
	}
	w := Writer{into = into}
	if itself {
		node_write(d, &w, top)
	}
	for at := enter(d, &w, top, shown); at != 0 && w.count <= len(into); {
		node_write(d, &w, at)
		if first := enter(d, &w, at, shown); first != 0 {
			at = first
			continue
		}
		end_write(d, &w, at)
		next := d.nodes[at].next
		for next == 0 {
			root := d.nodes[at].parent
			at = around_in(d, at, top)
			if root != top && host_of(d, root) != 0 { // the children of the host are behind its shadow tree
				write(&w, "</template>")
				if next = d.nodes[at].first; next != 0 {
					break
				}
			}
			if at == top {
				break
			}
			end_write(d, &w, at)
			next = d.nodes[at].next
		}
		at = next
	}
	if itself {
		end_write(d, &w, top)
	}
	return w.count
}

// An element that has no end tag. https://html.spec.whatwg.org/multipage/parsing.html#serializes-as-void
@(private="file")
is_void :: proc "contextless" (d: ^Document, id: Id) -> bool {
	n := &d.nodes[id]
	if n.kind != .Element || n.space != .None {
		return false
	}
	#partial switch n.tag {
	case .Area, .Base, .Basefont, .Bgsound, .Br, .Col, .Embed, .Frame, .Hr, .Img, .Input, .Keygen, .Link, .Meta, .Param, .Source, .Track, .Wbr: return true
	}
	return false
}

@(private="file")
tag_shown :: proc "contextless" (d: ^Document, id: Id) -> string {
	name := element_name(d, id)
	return name.qualified if d.nodes[id].space == .Other else name.local
}

@(private="file")
end_write :: proc "contextless" (d: ^Document, w: ^Writer, id: Id) {
	if n := &d.nodes[id]; n.kind == .Element && !is_void(d, id) {
		write(w, "</", tag_shown(d, id), ">")
	}
}

@(private="file")
node_write :: proc "contextless" (d: ^Document, w: ^Writer, id: Id) {
	n := &d.nodes[id]
	switch n.kind {
	case .Document, .Fragment, .Free:
	case .Comment: write(w, "<!--", text_of(d, n.text), "-->")
	case .Doctype: write(w, "<!DOCTYPE ", text_of(d, n.text), ">")
	case .Instruction:
		target, data := pair_of(d, id)
		write(w, "<?", target, " ", data, "?>")
	case .Text:
		if up := &d.nodes[n.parent]; up.kind == .Element && up.space == .None {
			#partial switch up.tag {
			case .Style, .Script, .Xmp, .Iframe, .Noembed, .Noframes, .Plaintext:
				write(w, text_of(d, n.text))
				return
			}
		}
		write_escaped(w, text_of(d, n.text), false)
	case .Element:
		write(w, "<", tag_shown(d, id))
		for a in d.attrs[n.attrs:][:n.attr_count] {
			if w.count > len(w.into) {
				break
			}
			name := key_name(n.space, text_of(d, a.name))
			prefix, called := "", name.qualified
			switch name.space { // one of these has its own prefix here, whatever a script gave it
			case XML_SPACE:   prefix, called = "xml:", name.local
			case XLINK_SPACE: prefix, called = "xlink:", name.local
			case XMLNS_SPACE: prefix, called = "" if name.local == "xmlns" else "xmlns:", name.local
			}
			write(w, " ", prefix, called, "=\"")
			write_escaped(w, text_of(d, a.value), true)
			write(w, "\"")
		}
		write(w, ">")
	}
}

// What the reference means that begins behind an &, in a text that belongs to no page, as UTF-8, and how much of the text it was: 0 if
// it is none. `p` only keeps where the names are, which take long to find.
reference_of :: proc "contextless" (p: ^Parser, text: string) -> (meant: [8]u8, count, used: int) {
	return reference_take(&p.tokens, transmute([]u8)text, false)
}
