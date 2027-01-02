#+vet !unused-procedures
package html

/*
Names with a namespace: https://dom.spec.whatwg.org/#namespaces and https://www.w3.org/TR/xml-names/

The parser only makes elements of three namespaces, and names in small letters without a prefix, so a Node has no more than
its `space` and `tag` for these. Any other name is written out as a key: the qualified name, and behind a NUL, which no name
can have, the namespace. An attribute without a namespace has its name alone. So whoever looks for `style` or `id` by that name
never finds one of another namespace, as DOM wants it.
*/

XML_SPACE :: "http://www.w3.org/XML/1998/namespace"
XMLNS_SPACE :: "http://www.w3.org/2000/xmlns/"
XLINK_SPACE :: "http://www.w3.org/1999/xlink"

// .Other has none here: each of its elements has its own in its name.
@(rodata)
SPACES := [Space]string {
	.None = "http://www.w3.org/1999/xhtml", .Svg = "http://www.w3.org/2000/svg", .Math = "http://www.w3.org/1998/Math/MathML", .Other = "",
}

Name :: struct {
	qualified: string,
	local:     string, // the end of `qualified`, or all of it if there is no prefix
	space:     string, // or "" for none
}

prefix_of :: proc "contextless" (n: Name) -> (prefix: string, has: bool) {
	has = len(n.qualified) > len(n.local)
	return n.qualified[:len(n.qualified) - len(n.local) - 1] if has else "", has
}

space_of :: proc "contextless" (uri: string) -> Space {
	for one, i in SPACES {
		if i != .Other && one == uri {
			return i
		}
	}
	return .Other
}

@(private)
key_split :: proc "contextless" (key: string) -> (qualified, uri: string) {
	for i in 0 ..< len(key) {
		if key[i] == 0 {
			return key[:i], key[i + 1:]
		}
	}
	return key, ""
}

@(private)
local_of :: proc "contextless" (qualified: string) -> string {
	for i in 0 ..< len(qualified) {
		if qualified[i] == ':' {
			return qualified[i + 1:]
		}
	}
	return qualified
}

// The end of a key that is the local name if it has a namespace
key_local :: proc "contextless" (key: string) -> string {
	qualified, _ := key_split(key)
	return local_of(qualified)
}

// How a name is kept that `capital_name` knows: in small letters. Any other stays as it is. `buffer` has room for it.
@(private)
small_name :: proc "contextless" (space: Space, name: string, buffer: []u8) -> string {
	if known := capital_name(space, name); raw_data(known) == raw_data(name) || len(name) > len(buffer) {
		return name // which comes back as it is if there is no such name
	}
	for i in 0 ..< len(name) {
		buffer[i] = lower(name[i])
	}
	return string(buffer[:len(name)])
}

// -- Elements --

element_name :: proc "contextless" (d: ^Document, id: Id) -> (name: Name) {
	n := &d.nodes[id]
	name.space = SPACES[n.space]
	if .Named not_in n.marks {
		name.qualified = capital_name(n.space, name_of(d, id))
		name.local = name.qualified
		return
	}
	uri: string
	name.qualified, uri = key_split(text_of(d, n.text))
	if n.space == .Other {
		name.space = uri
	}
	name.local = local_of(name.qualified) if .Prefixed in n.marks else name.qualified
	return
}

// An element with any name, which is not in the memory behind `d.used`. 0 if there is no room.
element_new_named :: proc "contextless" (d: ^Document, name: Name) -> Id {
	buffer: [64]u8
	space := space_of(name.space)
	small := small_name(space, name.local, buffer[:])
	n := Node{kind = .Element, space = space}
	is_usual := space != .Other && capital_name(space, small) == name.local // as the parser would have it
	if is_usual || space == .Other {
		n.tag = tag_find(small)
	}
	for c in transmute([]u8)small {
		is_usual &&= c < 'A' || c > 'Z'
	}
	_, has_prefix := prefix_of(name)
	if space == .None && (n.tag == .Template || n.tag == .Slot) { // where a name would stand they have their `content`
		has_prefix = false
	}
	if is_usual && !has_prefix {
		if n.tag == .Unknown {
			ok: bool
			if n.text, ok = span_new(d, small); !ok {
				return 0
			}
		}
		return node_new(d, n)
	}
	n.marks = {.Named, .Prefixed} if has_prefix else {.Named}
	n.text = key_new(d, name.qualified, name.space if space == .Other else "") or_else {}
	return node_new(d, n) if n.text.count > 0 else 0
}

@(private)
key_new :: proc "contextless" (d: ^Document, qualified, uri: string) -> (s: Span, ok: bool) {
	if d.used + len(qualified) + 1 + len(uri) > len(d.bytes) {
		return
	}
	s = span_new(d, qualified) or_return
	if uri != "" {
		span_new(d, "\x00") or_return
		span_new(d, uri) or_return
		s.count += u32(1 + len(uri))
	}
	return s, true
}

// -- Attributes --

/*
The namespace of an attribute in SVG or MathML that has its name alone, as the parser gives it one. A script that sets such a
name without a namespace there gets the same attribute.
https://html.spec.whatwg.org/multipage/parsing.html#adjust-foreign-attributes
*/
@(private)
foreign_space :: proc "contextless" (space: Space, name: string) -> string {
	if space != .Svg && space != .Math || len(name) < 5 || name[0] != 'x' {
		return ""
	}
	switch name {
	case "xlink:actuate", "xlink:arcrole", "xlink:href", "xlink:role", "xlink:show", "xlink:title", "xlink:type": return XLINK_SPACE
	case "xml:lang", "xml:space": return XML_SPACE
	case "xmlns", "xmlns:xlink":  return XMLNS_SPACE
	}
	return ""
}

// What a key means in an element of a namespace
key_name :: proc "contextless" (space: Space, key: string) -> (name: Name) {
	name.qualified, name.space = key_split(key)
	if name.space == "" {
		name.space = foreign_space(space, key)
	}
	if name.space != "" {
		name.local = local_of(name.qualified)
	} else {
		name.qualified = capital_name(space, key)
		name.local = name.qualified
	}
	return
}

// The other way. "" if it does not fit into `buffer`.
key_of :: proc "contextless" (space: Space, name: Name, buffer: []u8) -> string {
	if name.space == "" || foreign_space(space, name.qualified) == name.space {
		small := small_name(space, name.qualified, buffer)
		return string(buffer[:copy(buffer, small)]) if len(small) <= len(buffer) else ""
	}
	count := len(name.qualified)
	if count + 1 + len(name.space) > len(buffer) {
		return ""
	}
	copy(buffer, name.qualified)
	buffer[count] = 0
	count += 1 + copy(buffer[count + 1:], name.space)
	return string(buffer[:count])
}

attr_key :: proc "contextless" (d: ^Document, id: Id, index: int) -> string {
	return text_of(d, d.attrs[int(d.nodes[id].attrs) + index].name)
}

attr_name :: proc "contextless" (d: ^Document, id: Id, index: int) -> Name {
	return key_name(d.nodes[id].space, attr_key(d, id, index))
}

// The first attribute with a qualified name, or -1. https://dom.spec.whatwg.org/#concept-element-attributes-get-by-name
attr_find :: proc "contextless" (d: ^Document, id: Id, qualified: string) -> int {
	buffer: [64]u8
	n := &d.nodes[id]
	name := small_name(n.space, qualified, buffer[:])
	for a, i in d.attrs[n.attrs:][:n.attr_count] {
		key := text_of(d, a.name)
		if len(key) >= len(name) && key[:len(name)] == name && (len(key) == len(name) || key[len(name)] == 0) {
			return i
		}
	}
	return -1
}

// The one with a namespace, or "", and a local name, or -1. https://dom.spec.whatwg.org/#concept-element-attributes-get-by-namespace
attr_find_in :: proc "contextless" (d: ^Document, id: Id, uri, local: string) -> int {
	n := &d.nodes[id]
	if uri == "" {
		buffer: [64]u8
		name := small_name(n.space, local, buffer[:])
		if foreign_space(n.space, name) != "" {
			return -1
		}
		for a, i in d.attrs[n.attrs:][:n.attr_count] {
			if text_of(d, a.name) == name {
				return i
			}
		}
		return -1
	}
	for a, i in d.attrs[n.attrs:][:n.attr_count] {
		key := text_of(d, a.name)
		if len(key) < len(local) {
			continue
		}
		qualified, space := key_split(key)
		if space == "" {
			space = foreign_space(n.space, key)
		}
		if space == uri && local_of(qualified) == local {
			return i
		}
	}
	return -1
}

// Gives an attribute another key in its place. False if there is no room.
attr_rename :: proc "contextless" (d: ^Document, id: Id, index: int, key: string) -> bool {
	attrs_own(d, id, false) or_return
	s := span_new(d, key) or_return
	d.attrs[int(d.nodes[id].attrs) + index].name = s
	return true
}
