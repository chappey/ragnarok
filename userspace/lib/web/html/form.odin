#+vet !unused-procedures
package html

import "lib:encoding/charset"
import "lib:encoding/hex"
import "lib:text/utf8"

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
		if same(type, "reset") {
			return .Reset
		}
		if !same(type, "submit") { // one with a command for another element sends nothing unless it says so
			_, commands := attr(d, id, "command")
			_, aims := attr(d, id, "commandfor")
			if commands || aims || same(type, "button") {
				return .Button
			}
		}
		return .Submit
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

// The encoding that a form sends its texts in, if its document has this one.
// https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#picking-an-encoding-for-the-form
form_encoding :: proc "contextless" (d: ^Document, form: Id, own: charset.Encoding) -> charset.Encoding {
	labels, has := attr(d, form, "accept-charset")
	if !has {
		return charset.for_output(own)
	}
	for at := 0; at < len(labels); at += 1 {
		from := at
		for at < len(labels) && !is_space(labels[at]) {
			at += 1
		}
		if found := charset.encoding_find(labels[from:at], .Unknown); found != .Unknown {
			return charset.for_output(found)
		}
	}
	return .Utf8
}

// Writes what a form sends, as application/x-www-form-urlencoded, or with a `boundary` as multipart/form-data. That must
// not be in anything that is sent, so it is to be random. `by` is the button that was pressed, or 0.
form_encode :: proc "contextless" (d: ^Document, form, by: Id, value: Value, user_ptr: rawptr, into: []u8, boundary := "", file: File = nil, encoding := charset.Encoding.Utf8) -> (count: int, ok: bool) {
	w := Encoder{into = into, ok = true, boundary = boundary, encoding = encoding}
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
	encoding: charset.Encoding, // of what is sent
	state:    charset.State, // of the text that is being written
}

// What stands for the bytes of a text
@(private)
How :: enum u8 {
	Address, // https://url.spec.whatwg.org/#concept-urlencoded-serializer
	Plain, // a value in multipart/form-data
	Quoted, // a name there: https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#multipart-form-data
}

@(private)
pair_encode :: proc "contextless" (w: ^Encoder, content: string, name: ..string) {
	if w.boundary == "" {
		encode_and(w)
		encode(w, .Address, ..name)
		encode_byte(w, '=')
		encode(w, .Address, content)
		return
	}
	part_begin(w, ..name)
	plain(w, "\r\n\r\n")
	encode(w, .Plain, content)
	plain(w, "\r\n")
}

// https://www.rfc-editor.org/rfc/rfc7578.html#section-4.2
@(private)
part_begin :: proc "contextless" (w: ^Encoder, name: ..string) {
	plain(w, "--", w.boundary, "\r\nContent-Disposition: form-data; name=\"")
	encode(w, .Quoted, ..name)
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
	encode(w, .Quoted, called)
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

// Writes one text, which can be in parts. Its lines end in \r\n.
@(private)
encode :: proc "contextless" (w: ^Encoder, how: How, parts: ..string) {
	w.state = {}
	for text in parts {
		for i := 0; i < len(text); {
			if text[i] == '\n' && (i == 0 || text[i - 1] != '\r') {
				letter_encode(w, how, "\r")
			}
			i += letter_encode(w, how, text[i:])
		}
	}
	end: [3]u8
	bytes_encode(w, how, end[:charset.end_put(end[:], &w.state)])
}

// Writes the next letter of a text, or the next byte of it if that is what is sent. Returns how much of it that was.
@(private)
letter_encode :: proc "contextless" (w: ^Encoder, how: How, text: string) -> int {
	if w.encoding == .Utf8 || text[0] < 0x80 && w.encoding != .Iso_2022_Jp {
		bytes_encode(w, how, {text[0]})
		return 1
	}
	c, size := utf8.decode_rune(transmute([]u8)text)
	if size == 0 {
		c, size = 0xFFFD, 1
	}
	bytes, count, _ := charset.put_html(c, w.encoding, &w.state)
	bytes_encode(w, how, bytes[:count])
	return size
}

@(private)
bytes_encode :: proc "contextless" (w: ^Encoder, how: How, bytes: []u8) {
	for c in bytes {
		is_plain: bool
		switch how {
		case .Plain:  is_plain = true
		case .Quoted: is_plain = c != '"' && c != '\r' && c != '\n'
		case .Address:
			switch c {
			case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '*', '-', '.', '_': is_plain = true
			case ' ':
				encode_byte(w, '+')
				continue
			}
		}
		if is_plain {
			encode_byte(w, c)
		} else {
			code := hex.percent_encode(c)
			plain(w, string(code[:]))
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
