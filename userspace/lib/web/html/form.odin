#+vet !unused-procedures
package html

import "lib:encoding/hex"

// What a form sends. https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#constructing-the-form-data-set
// Left out: several files of one control, names with _charset_, and dirname.

Control :: enum u8 {
	None,
	Text,
	Password,
	Hidden,
	Checkbox,
	Radio,
	Submit,
	Image, // a picture that submits
	Reset,
	Button, // does nothing without a script
	File,
	Area, // <textarea>
	Select,
	Custom, // an element of a script with .Field. What it holds is as `field_encode` reads it
}

control_of :: proc "contextless" (d: ^Document, id: Id) -> Control {
	n := &d.nodes[id]
	if n.kind != .Element || n.space != .None {
		return .None
	}
	type, _ := attr(d, id, "type")
	#partial switch n.tag {
	case .Unknown:  return .Custom if .Field in n.marks else .None
	case .Textarea: return .Area
	case .Select:   return .Select
	case .Button: // https://html.spec.whatwg.org/multipage/form-elements.html#attr-button-type
		return .Reset if same(type, "reset") else .Button if same(type, "button") else .Submit
	case .Input: // https://html.spec.whatwg.org/multipage/input.html#attr-input-type. Unknown ones are text
		switch {
		case same(type, "password"): return .Password
		case same(type, "hidden"):   return .Hidden
		case same(type, "checkbox"): return .Checkbox
		case same(type, "radio"):    return .Radio
		case same(type, "submit"):   return .Submit
		case same(type, "image"):    return .Image
		case same(type, "reset"):    return .Reset
		case same(type, "button"):   return .Button
		case same(type, "file"):     return .File
		}
		return .Text
	}
	return .None
}

// The form that a control belongs to, or 0. https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#form-owner
// A form in a table can be closed before its controls come, and then it is the last one before them.
form_of :: proc "contextless" (d: ^Document, id: Id) -> Id {
	if name, ok := attr(d, id, "form"); ok && root_of(d, id, whole = true) == ROOT { // out of the page it does not count
		return named(d, name, id)
	}
	for up := d.nodes[id].parent; up != 0; up = d.nodes[up].parent {
		if d.nodes[up].tag == .Form {
			return up
		}
	}
	form, top := Id(0), root_of(d, id)
	for at := top; at != 0 && at != id; at = following(d, at, top) {
		if d.nodes[at].tag == .Form {
			form = at if d.nodes[at].first == 0 else 0
		}
	}
	return form
}

// The first element with an id, or 0. Only the tree that `near` is in has it: another one can have the same names.
named :: proc "contextless" (d: ^Document, name: string, near := ROOT) -> Id {
	if name == "" {
		return 0
	}
	top := root_of(d, near)
	for at := top; at != 0; at = following(d, at, top) {
		if d.nodes[at].kind == .Element {
			if value, _ := attr(d, at, "id"); value == name {
				return at
			}
		}
	}
	return 0
}

// What a control holds now. For a checkbox or a radio button `ok` says whether it is on.
Value :: #type proc "contextless" (user_ptr: rawptr, id: Id) -> (value: string, ok: bool)

// The radio button that is on in the group of this one, if it is another one, or 0. `values` says what is on.
// https://html.spec.whatwg.org/multipage/input.html#radio-button-group
radio_on :: proc "contextless" (d: ^Document, id: Id, values: Value, user_ptr: rawptr) -> Id {
	name, _ := attr(d, id, "name")
	if name == "" {
		return 0
	}
	form, top := form_of(d, id), root_of(d, id)
	for at := top; at != 0; at = following(d, at, top) {
		if at == id || d.nodes[at].tag != .Input || control_of(d, at) != .Radio {
			continue
		}
		other, _ := attr(d, at, "name")
		if other != name {
			continue
		}
		is_on: bool
		if values != nil {
			_, is_on = values(user_ptr, at)
		} else {
			_, is_on = attr(d, at, "checked")
		}
		if is_on && form_of(d, at) == form {
			return at
		}
	}
	return 0
}

// The file that a control has, with what is in it if there is an `into` for that. No name: none was chosen.
File :: #type proc "contextless" (user_ptr: rawptr, id: Id, into: []u8) -> (name, type: string, count: int, ok: bool)

// Writes what a form sends, as application/x-www-form-urlencoded, or with a `boundary` as multipart/form-data. That must
// not be in anything that is sent, so it is to be random. `by` is the button that was pressed, or 0.
form_encode :: proc "contextless" (d: ^Document, form, by: Id, value: Value, user_ptr: rawptr, into: []u8, boundary := "", file: File = nil) -> (count: int, ok: bool) {
	w := Encoder{into = into, ok = true, boundary = boundary}
	own, _ := attr(d, form, "id")
	top := root_of(d, form)
	for id := following(d, top, top); id != 0; id = following(d, id, top) {
		kind := control_of(d, id)
		if name, has := attr(d, id, "form"); has && name != own { // most are told apart without a look through the page
			continue
		}
		if kind == .None || form_of(d, id) != form || is_disabled(d, id) {
			continue
		}
		name, _ := attr(d, id, "name")
		switch kind {
		case .None, .Reset, .Button: continue
		case .File:
			if name != "" && file != nil {
				file_encode(&w, name, id, file, user_ptr)
			}
			continue
		case .Submit:
			if id != by {
				continue
			}
		case .Image: // the place in it that was pressed
			if id == by {
				for part in ([2]string{"x", "y"}) {
					pair_encode(&w, "0", name, "." if name != "" else "", part)
				}
			}
			continue
		case .Text, .Password, .Hidden, .Checkbox, .Radio, .Area, .Select, .Custom:
		}
		content, on := value(user_ptr, id)
		if kind == .Custom {
			if on {
				field_encode(&w, content, name)
			}
			continue
		}
		if name == "" || !on {
			continue
		}
		pair_encode(&w, content, name)
	}
	if boundary != "" {
		plain(&w, "--", boundary, "--\r\n")
	}
	return w.count, w.ok
}


// https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#concept-fe-disabled
is_disabled :: proc "contextless" (d: ^Document, id: Id) -> bool {
	if _, off := attr(d, id, "disabled"); off {
		return true
	}
	from := id
	for up := d.nodes[id].parent; up != 0; up = d.nodes[up].parent {
		if d.nodes[up].tag == .Fieldset {
			if _, off := attr(d, up, "disabled"); off && from != legend_of(d, up) {
				return true
			}
		}
		from = up
	}
	return false
}

/*
What an element of a script holds: '=' and a text, which goes under the name of the element, or '&' and any number of pairs,
each of which is the lengths of its name and its text, in four bytes each, and then these two.
https://html.spec.whatwg.org/multipage/custom-elements.html#dom-elementinternals-setformvalue
*/
@(private)
field_encode :: proc "contextless" (w: ^Encoder, content, name: string) {
	if content == "" {
		return
	}
	rest := content[1:]
	if content[0] == '=' {
		if name != "" {
			pair_encode(w, rest, name)
		}
		return
	}
	for len(rest) >= 8 {
		sizes: [2]int
		for &size, i in sizes {
			for shift in 0 ..< 4 {
				size |= int(rest[i * 4 + shift]) << uint(shift * 8)
			}
		}
		rest = rest[8:]
		if sizes[0] > len(rest) || sizes[1] > len(rest) - sizes[0] {
			return
		}
		pair_encode(w, rest[sizes[0]:][:sizes[1]], rest[:sizes[0]])
		rest = rest[sizes[0] + sizes[1]:]
	}
}

// The first <legend> right in a <fieldset>, or 0. What is in it stays on when all else is off.
@(private)
legend_of :: proc "contextless" (d: ^Document, fieldset: Id) -> Id {
	for at := d.nodes[fieldset].first; at != 0; at = d.nodes[at].next {
		if d.nodes[at].tag == .Legend {
			return at
		}
	}
	return 0
}

@(private)
Encoder :: struct {
	into:     []u8,
	count:    int,
	ok:       bool,
	boundary: string,
}

@(private)
pair_encode :: proc "contextless" (w: ^Encoder, content: string, name: ..string) {
	if w.boundary == "" {
		encode_and(w)
		for part in name {
			encode(w, part)
		}
		encode_byte(w, '=')
		encode(w, content)
		return
	}
	part_begin(w, ..name)
	plain(w, "\r\n\r\n")
	for i in 0 ..< len(content) {
		if content[i] == '\n' && (i == 0 || content[i - 1] != '\r') {
			encode_byte(w, '\r')
		}
		encode_byte(w, content[i])
	}
	plain(w, "\r\n")
}

// https://www.rfc-editor.org/rfc/rfc7578.html#section-4.2
@(private)
part_begin :: proc "contextless" (w: ^Encoder, name: ..string) {
	plain(w, "--", w.boundary, "\r\nContent-Disposition: form-data; name=\"")
	for part in name {
		quoted(w, part)
	}
	plain(w, "\"")
}

// Without multipart only its name is sent. https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#converting-an-entry-list-to-a-list-of-name-value-pairs
@(private)
file_encode :: proc "contextless" (w: ^Encoder, name: string, id: Id, file: File, user_ptr: rawptr) {
	called, type, _, _ := file(user_ptr, id, nil)
	if w.boundary == "" {
		pair_encode(w, called, name)
		return
	}
	part_begin(w, name)
	plain(w, "; filename=\"")
	quoted(w, called)
	plain(w, "\"\r\nContent-Type: ", type if type != "" else "application/octet-stream", "\r\n\r\n")
	if called != "" && w.ok {
		_, _, count, ok := file(user_ptr, id, w.into[w.count:])
		w.count += count
		w.ok &= ok
	}
	plain(w, "\r\n")
}

@(private)
plain :: proc "contextless" (w: ^Encoder, parts: ..string) {
	for part in parts {
		w.ok &= w.count + len(part) <= len(w.into)
		w.count += copy(w.into[w.count:], part)
	}
}

// https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#multipart-form-data
@(private)
quoted :: proc "contextless" (w: ^Encoder, text: string) {
	for i in 0 ..< len(text) {
		switch text[i] {
		case '"': plain(w, "%22")
		case '\r': plain(w, "%0D")
		case '\n': plain(w, "%0A" if i > 0 && text[i - 1] == '\r' else "%0D%0A")
		case: encode_byte(w, text[i])
		}
	}
}

@(private)
encode_byte :: proc "contextless" (w: ^Encoder, c: u8) {
	if w.count == len(w.into) {
		w.ok = false
		return
	}
	w.into[w.count] = c
	w.count += 1
}

@(private)
encode_and :: proc "contextless" (w: ^Encoder) {
	if w.count > 0 {
		encode_byte(w, '&')
	}
}

// https://url.spec.whatwg.org/#concept-urlencoded-serializer, where lines end in \r\n.
@(private)
encode :: proc "contextless" (w: ^Encoder, text: string) {
	for i in 0 ..< len(text) {
		c := text[i]
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '*', '-', '.', '_': encode_byte(w, c)
		case ' ': encode_byte(w, '+')
		case:
			if c == '\n' && (i == 0 || text[i - 1] != '\r') {
				encode(w, "\r")
			}
			encode_byte(w, '%')
			encode_byte(w, hex.digit(c >> 4, true))
			encode_byte(w, hex.digit(c, true))
		}
	}
}
