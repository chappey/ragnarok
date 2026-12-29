#+vet !unused-procedures
package dom

import "lib:web/html"
import "lib:web/js"

// Names with a namespace, as scripts give them and ask for them. How they are kept is in lib:web/html, namespace.odin.
// https://dom.spec.whatwg.org/#namespaces

// Our choice: the bytes of a qualified name and of a namespace together, with one between them. A name has up to 256 of them.
@(private)
KEY_BYTES_MOST :: 1024

@(private)
Key_Buffer :: [KEY_BYTES_MOST]u8

// https://dom.spec.whatwg.org/#html-document
@(private)
is_html_document :: proc "contextless" (d: ^Dom, root: Id) -> bool {
	_, has := attr_of(d, root, "type")
	return !has
}

// Whether names of attributes lose their capitals for an element, and its own name gets them
@(private)
is_html_element :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	return doc(d).nodes[id].space == .None && (!d.has_documents || is_html_document(d, owner_of(d, id)))
}

// A namespace from a script, or "" for none. `fits` is false if it is longer than any that is kept here.
@(private)
arg_space :: proc "contextless" (d: ^Dom, args: []Value, index: int, buffer: ^Key_Buffer) -> (uri: string, fits, ok: bool) {
	if js.is_nullish(js.arg(args, index)) {
		return "", true, true
	}
	s := arg_string(&d.vm, args, index) or_return
	if js.string_bytes(s) > len(buffer) {
		return "", false, true
	}
	text := js.string_text(s, buffer[:])
	if len(text) > len(buffer) {
		return "", false, true
	}
	return string(buffer[:copy(buffer[:], text)]), true, true
}

// The name that a script wants to give something, from its namespace and its qualified name. Both are in `buffer`.
// https://dom.spec.whatwg.org/#validate-and-extract
@(private)
name_extract :: proc "contextless" (d: ^Dom, args: []Value, buffer: ^Key_Buffer, for_attribute: bool) -> (name: html.Name, ok: bool) {
	fits, has_room: bool
	name.space, has_room = arg_space(d, args, 0, buffer) or_return
	s := arg_string(&d.vm, args, 1) or_return
	short: [256]u8
	name.qualified, fits = name_take(s, &short, false)
	name.local = name.qualified
	has_prefix := false
	for i in 0 ..< len(name.qualified) {
		if name.qualified[i] == ':' {
			has_prefix = true
			name.local = name.qualified[i + 1:]
			break
		}
	}
	prefix := name.qualified[:len(name.qualified) - len(name.local) - 1] if has_prefix else ""
	fits &&= !has_prefix || prefix != ""
	for c in transmute([]u8)prefix { // https://dom.spec.whatwg.org/#valid-namespace-prefix
		fits &&= !html.is_space(c) && c != 0 && c != '/' && c != '>'
	}
	if !fits || !(is_attr_name(name.local) if for_attribute else is_element_name(name.local)) {
		return {}, throw_dom(d, .Invalid_Character, "Invalid name")
	}
	if !has_room || len(name.space) + 1 + len(name.qualified) > len(buffer) {
		return {}, js.throw_range(&d.vm, "The namespace is too long")
	}
	if has_prefix && name.space == "" {
		return {}, throw_dom(d, .Namespace, "A prefix needs a namespace")
	}
	if prefix == "xml" && name.space != html.XML_SPACE {
		return {}, throw_dom(d, .Namespace, "The prefix xml is for its own namespace")
	}
	if (prefix == "xmlns" || name.qualified == "xmlns") != (name.space == html.XMLNS_SPACE) {
		return {}, throw_dom(d, .Namespace, "The name xmlns is for its own namespace")
	}
	local := len(name.local)
	at := len(name.space)
	name.qualified = string(buffer[at:][:copy(buffer[at:], name.qualified)])
	name.local = name.qualified[len(name.qualified) - local:]
	return name, true
}

@(private)
element_make_named :: proc "contextless" (d: ^Dom, name: html.Name) -> (id: Id, ok: bool) {
	for again in 0 ..< 2 {
		if id = html.element_new_named(doc(d), name); id != 0 {
			if n := &doc(d).nodes[id]; n.tag == .Script && (n.space == .None || n.space == .Svg) {
				fresh_set(d, id)
			}
			return id, true
		}
		if again == 0 {
			room_make(d)
		}
	}
	return 0, no_room(d)
}

// -- Attributes --

// Copies the key of an attribute, as a change can move that of the page.
@(private)
key_copied :: proc "contextless" (d: ^Dom, id: Id, index: int, buffer: ^Key_Buffer) -> string {
	return string(buffer[:copy(buffer[:], html.attr_key(doc(d), id, index))])
}

// The key of the first attribute with a qualified name, or the one that it would get
@(private)
key_named :: proc "contextless" (d: ^Dom, id: Id, name: string, buffer: ^Key_Buffer) -> (key: string, has: bool) {
	spend(d, doc(d).nodes[id].attr_count >> 2)
	if at := html.attr_find(doc(d), id, name); at >= 0 {
		return key_copied(d, id, at, buffer), true
	}
	return html.key_of(doc(d).nodes[id].space, {name, name, ""}, buffer[:]), false
}

// The same for the attribute with a namespace and a local name
@(private)
key_in_space :: proc "contextless" (d: ^Dom, id: Id, name: html.Name, buffer: ^Key_Buffer) -> (key: string, has: bool) {
	spend(d, doc(d).nodes[id].attr_count >> 1)
	if at := html.attr_find_in(doc(d), id, name.space, name.local); at >= 0 {
		return key_copied(d, id, at, buffer), true
	}
	return html.key_of(doc(d).nodes[id].space, name, buffer[:]), false
}

// A name as an Attr keeps it, which does not depend on the element
@(private)
key_whole :: proc "contextless" (name: html.Name, buffer: ^Key_Buffer) -> string {
	return html.key_of(.Other, name, buffer[:])
}

// -- What a prefix stands for --

// The element whose namespaces count for a node, or 0. https://dom.spec.whatwg.org/#locate-a-namespace
@(private = "file")
space_from :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, id: Id, ok: bool) {
	if h, is_host := js.as_host(this); is_host && what_of(h) == .Attr {
		d = of(vm)
		buffer: Key_Buffer
		id, _ = attr_owner(d, h, &buffer)
		return d, id, true
	}
	d, id = this_node(vm, this) or_return
	#partial switch n := &doc(d).nodes[id]; n.kind {
	case .Element:
	case .Document: id = element_first(d, id)
	case .Doctype, .Fragment: id = 0
	case: id = n.parent if doc(d).nodes[n.parent].kind == .Element else 0
	}
	return d, id, true
}

// Or "" if it stands for nothing. No prefix is "" as well.
@(private = "file")
space_named :: proc "contextless" (d: ^Dom, id: Id, prefix: string) -> string {
	doc := doc(d)
	switch {
	case id == 0:           return ""
	case prefix == "xml":   return html.XML_SPACE
	case prefix == "xmlns": return html.XMLNS_SPACE
	}
	for at := id; at != 0 && doc.nodes[at].kind == .Element; at = doc.nodes[at].parent {
		spend(d, 1 + doc.nodes[at].attr_count / 2)
		name := html.element_name(doc, at)
		if own, _ := html.prefix_of(name); own == prefix && name.space != "" {
			return name.space
		}
		if said := html.attr_find_in(doc, at, html.XMLNS_SPACE, prefix if prefix != "" else "xmlns"); said >= 0 {
			_, has := html.prefix_of(html.attr_name(doc, at, said))
			if has == (prefix != "") {
				return html.text_of(doc, doc.attrs[int(doc.nodes[at].attrs) + said].value)
			}
		}
	}
	return ""
}

@(private)
node_lookup_space :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, _ := space_from(vm, this) or_return
	buffer: Key_Buffer
	prefix, fits := arg_space(d, args, 0, &buffer) or_return
	_, id := space_from(vm, this) or_return // only now, as reading the argument can run a script
	space := space_named(d, id, prefix) if fits else ""
	return text_or_null(vm, space, space != "")
}

@(private)
node_is_default_space :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, _ := space_from(vm, this) or_return
	buffer: Key_Buffer
	space, fits := arg_space(d, args, 0, &buffer) or_return
	_, id := space_from(vm, this) or_return
	return js.bool_value(fits && space_named(d, id, "") == space), true
}

// https://dom.spec.whatwg.org/#locate-a-namespace-prefix
@(private)
node_lookup_prefix :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, _ := space_from(vm, this) or_return
	buffer: Key_Buffer
	space, fits := arg_space(d, args, 0, &buffer) or_return
	_, id := space_from(vm, this) or_return
	if space == "" || !fits {
		return js.NULL, true
	}
	doc := doc(d)
	for at := id; at != 0 && doc.nodes[at].kind == .Element; at = doc.nodes[at].parent {
		spend(d, 1 + doc.nodes[at].attr_count / 2)
		name := html.element_name(doc, at)
		if prefix, has := html.prefix_of(name); has && name.space == space {
			return text_value(vm, prefix)
		}
		for i in 0 ..< int(doc.nodes[at].attr_count) {
			said := html.attr_name(doc, at, i)
			if prefix, _ := html.prefix_of(said); prefix == "xmlns" && html.text_of(doc, doc.attrs[int(doc.nodes[at].attrs) + i].value) == space {
				return text_value(vm, said.local)
			}
		}
	}
	return js.NULL, true
}
