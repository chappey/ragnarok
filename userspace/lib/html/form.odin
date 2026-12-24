#+vet !unused-procedures
package html

// What a form sends. https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#constructing-the-form-data-set
// Left out: files, multipart/form-data, names with _charset_, and dirname.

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
}

control_of :: proc "contextless" (d: ^Document, id: Id) -> Control {
	n := &d.nodes[id]
	if n.kind != .Element || n.space != .None {
		return .None
	}
	type, _ := attr(d, id, "type")
	#partial switch n.tag {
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
	if name, ok := attr(d, id, "form"); ok {
		return named(d, name)
	}
	for up := d.nodes[id].parent; up != 0; up = d.nodes[up].parent {
		if d.nodes[up].tag == .Form {
			return up
		}
	}
	form := Id(0)
	for at := ROOT; at != 0 && at != id; at = following(d, at) {
		if d.nodes[at].tag == .Form {
			form = at if d.nodes[at].first == 0 else 0
		}
	}
	return form
}

// The first element with an id, or 0.
named :: proc "contextless" (d: ^Document, name: string) -> Id {
	if name == "" {
		return 0
	}
	for at := ROOT; at != 0; at = following(d, at) {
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

// Writes what a form sends, as application/x-www-form-urlencoded. `by` is the button that was pressed, or 0.
form_encode :: proc "contextless" (d: ^Document, form, by: Id, value: Value, user_ptr: rawptr, into: []u8) -> (count: int, ok: bool) {
	w := Encoder{into = into, ok = true}
	own, _ := attr(d, form, "id")
	for id := html_next(d, ROOT); id != 0; id = html_next(d, id) {
		kind := control_of(d, id)
		if name, has := attr(d, id, "form"); has && name != own { // most are told apart without a look through the page
			continue
		}
		if kind == .None || form_of(d, id) != form || is_disabled(d, id) {
			continue
		}
		name, _ := attr(d, id, "name")
		switch kind {
		case .None, .Reset, .Button, .File: continue
		case .Submit:
			if id != by {
				continue
			}
		case .Image: // the place in it that was pressed
			if id == by {
				for part in ([2]string{"x", "y"}) {
					encode_and(&w)
					encode(&w, name)
					encode(&w, "." if name != "" else "")
					encode(&w, part)
					encode_byte(&w, '=')
					encode_byte(&w, '0')
				}
			}
			continue
		case .Text, .Password, .Hidden, .Checkbox, .Radio, .Area, .Select:
		}
		content, on := value(user_ptr, id)
		if name == "" || !on {
			continue
		}
		encode_and(&w)
		encode(&w, name)
		encode_byte(&w, '=')
		encode(&w, content)
	}
	return w.count, w.ok
}

@(private)
html_next :: proc "contextless" (d: ^Document, id: Id) -> Id {
	return following(d, id, skip = d.nodes[id].tag == .Template)
}

// https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#concept-fe-disabled
is_disabled :: proc "contextless" (d: ^Document, id: Id) -> bool {
	if _, off := attr(d, id, "disabled"); off {
		return true
	}
	for up := d.nodes[id].parent; up != 0; up = d.nodes[up].parent {
		if d.nodes[up].tag == .Fieldset {
			if _, off := attr(d, up, "disabled"); off {
				return true
			}
		}
	}
	return false
}

@(private)
Encoder :: struct {
	into:  []u8,
	count: int,
	ok:    bool,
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
	hex := "0123456789ABCDEF"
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
			encode_byte(w, hex[c >> 4])
			encode_byte(w, hex[c & 15])
		}
	}
}