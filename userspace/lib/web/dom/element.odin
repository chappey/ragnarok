#+vet !unused-procedures
package dom

import "lib:net/url"
import "lib:web/html"
import "lib:web/js"
import "lib:web/page"

// Elements and their attributes. https://dom.spec.whatwg.org/#interface-element

// https://dom.spec.whatwg.org/#element-html-uppercased-qualified-name
@(private)
tag_name :: proc "contextless" (d: ^Dom, id: Id) -> (v: Value, ok: bool) {
	name := html.element_name(doc(d), id).qualified
	if !is_html_element(d, id) {
		return text_value(&d.vm, name)
	}
	buffer: [256]u8
	count := copy(buffer[:], name)
	for &c in buffer[:count] {
		c -= 32 if c >= 'a' && c <= 'z' else 0
	}
	return text_value(&d.vm, string(buffer[:count]))
}

// https://dom.spec.whatwg.org/#valid-element-local-name
@(private)
is_element_name :: proc "contextless" (name: string) -> bool {
	if name == "" {
		return false
	}
	first := name[0]
	if html.is_letter(first) {
		for c in transmute([]u8)name {
			if html.is_space(c) || c == 0 || c == '/' || c == '>' {
				return false
			}
		}
		return true
	}
	if first != ':' && first != '_' && first < 0x80 {
		return false
	}
	for c in transmute([]u8)name {
		if !html.is_letter(c) && !html.is_digit(c) && c != '-' && c != '.' && c != ':' && c != '_' && c < 0x80 {
			return false
		}
	}
	return true
}

// https://dom.spec.whatwg.org/#valid-attribute-local-name
@(private)
is_attr_name :: proc "contextless" (name: string) -> bool {
	for c in transmute([]u8)name {
		if html.is_space(c) || c == 0 || c == '/' || c == '>' || c == '=' {
			return false
		}
	}
	return name != ""
}

// -- Attributes --

// All that follows from a change to an attribute. `name` is its key, so none of another namespace is taken for one that means
// something here. `before` is what it was, or "".
@(private)
attr_told :: proc "contextless" (d: ^Dom, id: Id, name, before: string, had := true) {
	called: html.Name
	if d.is_watched || d.def_count > 0 {
		called = html.key_name(doc(d).nodes[id].space, name)
	}
	change_note(d, {kind = .Attributes, target = id, name = called.local, space = called.space, old = before, has_old = had})
	d.version += 1
	if name == "style" {
		d.styled = {}
	}
	custom_attr_note(d, id, name, called, before, had)
	tag := doc(d).nodes[id].tag
	if doc(d).has_shadows && (name == "slot" || name == "name") {
		host := doc(d).nodes[id].parent if name == "slot" else html.host_of(doc(d), top_of(d, id)) if tag == .Slot else 0
		if host != 0 {
			slots_again(d, host)
		}
	}
	if is_in_page(d, id) {
		work := d.view.c.work
		page.attr_changed(d.view, id, name, before)
		spend(d, d.view.c.work - work)
		if tag == .Link || tag == .Style && name == "media" {
			sheet_moved(d, id)
		}
		if tag == .Link && (name == "href" || name == "rel") {
			sheet_forget(d, id)
		}
	}
	if tag == .Link && (name == "import" || name == "rel" || name == "href" || name == "disabled") {
		sheet_link_note(d, id)
	}
	if len(name) > 2 && name[:2] == "on" {
		handler_forget(d, id, name[2:])
	}
	if d.popover_count > 0 && name == "popover" {
		popover_note(d, id, before, had)
	}
	if d.aimed != js.UNDEFINED && (tag == .Button || tag == .Input) {
		aim_note(d, id, name)
	}
	if tag == .Img || tag == .Source || tag == .Link {
		picture_note(d, id, name)
	} else if tag == .Track && name == "src" {
		track_note(d, id, before)
	} else if tag == .Canvas {
		canvas_note(d, id, name)
	} else if (tag == .Audio || tag == .Video) && name == "src" {
		if has_attr(d, id, "src") { // that it is gone changes nothing
			player_note(d, id)
		}
	} else if (tag == .Audio || tag == .Video) && name == "loading" {
		player_loading_note(d, id)
	} else if d.frame_count > 0 && (name == "src" || name == "srcdoc") && is_frame(&doc(d).nodes[id]) {
		frame_attr_note(d, id)
	} else if tag == .Input && name == "type" {
		typed_note(d, id)
	} else if tag == .Script && name == "src" {
		script_attr_note(d, id)
	} else if tag == .Details && (name == "open" || name == "name") {
		details_note(d, id, name, had)
	}
}

// `name` is the key of the attribute. `taken` is what `value` takes of the end of the page.
@(private)
attr_put :: proc "contextless" (d: ^Dom, id: Id, name, value: string, taken := 0) -> bool {
	spend(d, len(value) / 64)
	for again in 0 ..< 2 {
		before, had := attr_of(d, id, name)
		all := tail_close(d, taken)
		is_set := html.attr_set(doc(d), id, name, value)
		tail_open(d, all)
		if is_set {
			attr_told(d, id, name, before, had)
			return true
		}
		if again == 0 {
			room_make(d)
		}
	}
	return no_room(d)
}

@(private)
attr_drop :: proc "contextless" (d: ^Dom, id: Id, name: string) -> bool {
	for again in 0 ..< 2 {
		before, has := attr_of(d, id, name)
		if !has {
			return true
		}
		if html.attr_remove(doc(d), id, name) {
			attr_left(d, id, name, before) or_return
			attr_told(d, id, name, before)
			return true
		}
		if again == 0 {
			room_make(d)
		}
	}
	return no_room(d)
}

// An attribute from a string that a script gave, of which a value is made
@(private)
attr_from :: proc "contextless" (d: ^Dom, id: Id, name: string, v: Value) -> bool {
	s := js.to_string(&d.vm, v) or_return
	taken := 0
	text := text_take(d, s, &taken) or_return
	return attr_put(d, id, name, text, taken)
}

@(private)
attr_value :: proc "contextless" (d: ^Dom, id: Id, name: string) -> (v: Value, ok: bool) {
	value, has := attr_of(d, id, name)
	if !has {
		return js.NULL, true
	}
	return text_value(&d.vm, value)
}

// The name of an attribute, or false if there cannot be one with it. It loses its capitals if it `folds`.
@(private)
arg_attr_name :: proc "contextless" (d: ^Dom, args: []Value, index: int, buffer: ^[256]u8, folds: bool) -> (name: string, fits, ok: bool) {
	s := arg_string(&d.vm, args, index) or_return
	name, fits = name_take(s, buffer, folds)
	return name, fits, true
}

@(private)
element_get_attribute :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, id := this_element(vm, this) or_return
	buffer: [256]u8
	name, _ := arg_attr_name(d, args, 0, &buffer, is_html_element(d, id)) or_return
	return attr_value_at(d, id, html.attr_find(doc(d), id, name))
}

// The value of the attribute with that index, or null if it is -1
@(private)
attr_value_at :: proc "contextless" (d: ^Dom, id: Id, index: int) -> (v: Value, ok: bool) {
	n := &doc(d).nodes[id]
	spend(d, n.attr_count >> 2) // for what looked for it
	if index < 0 {
		return js.NULL, true
	}
	return text_value(&d.vm, html.text_of(doc(d), doc(d).attrs[int(n.attrs) + index].value))
}

@(private)
element_has_attribute :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, id := this_element(vm, this) or_return
	buffer: [256]u8
	name, _ := arg_attr_name(d, args, 0, &buffer, is_html_element(d, id)) or_return
	spend(d, doc(d).nodes[id].attr_count >> 2)
	return js.bool_value(html.attr_find(doc(d), id, name) >= 0), true
}

@(private)
element_set_attribute :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, id := this_element(vm, this) or_return
	buffer: [256]u8
	name, fits := arg_attr_name(d, args, 0, &buffer, is_html_element(d, id)) or_return
	value := arg_string(vm, args, 1) or_return
	if !fits || !is_attr_name(name) {
		return js.UNDEFINED, throw_dom(d, .Invalid_Character, "Invalid attribute name")
	}
	room: Key_Buffer
	key, _ := key_named(d, id, name, &room)
	return js.UNDEFINED, attr_from(d, id, key, js.string_value(value))
}

@(private)
element_remove_attribute :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, id := this_element(vm, this) or_return
	buffer: [256]u8
	name, _ := arg_attr_name(d, args, 0, &buffer, is_html_element(d, id)) or_return
	room: Key_Buffer
	key, has := key_named(d, id, name, &room)
	return js.UNDEFINED, !has || attr_drop(d, id, key)
}

@(private)
element_toggle_attribute :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, id := this_element(vm, this) or_return
	buffer: [256]u8
	name, fits := arg_attr_name(d, args, 0, &buffer, is_html_element(d, id)) or_return
	if !fits || !is_attr_name(name) {
		return js.UNDEFINED, throw_dom(d, .Invalid_Character, "Invalid attribute name")
	}
	room: Key_Buffer
	key, has := key_named(d, id, name, &room)
	force := js.arg(args, 1)
	wants := !has if force == js.UNDEFINED else js.to_boolean(force)
	if wants && !has {
		attr_put(d, id, key, "") or_return
	} else if !wants && has {
		attr_drop(d, id, key) or_return
	}
	return js.bool_value(wants), true
}

@(private)
Ns :: enum {
	Get,
	Has,
	Remove,
}

@(private)
element_attribute_ns :: proc "contextless" (vm: ^VM, this: Value, args: []Value, what: Ns) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, id := this_element(vm, this) or_return
	at := attr_asked(d, id, args) or_return
	switch what {
	case .Get: return attr_value_at(d, id, at)
	case .Has: return js.bool_value(at >= 0), true
	case .Remove:
		if at >= 0 {
			buffer: Key_Buffer
			return js.UNDEFINED, attr_drop(d, id, key_copied(d, id, at, &buffer))
		}
	}
	return js.UNDEFINED, true
}

// The index of the attribute with the namespace and the local name in the first two arguments, or -1
@(private)
attr_asked :: proc "contextless" (d: ^Dom, id: Id, args: []Value) -> (index: int, ok: bool) {
	buffer: Key_Buffer
	space, has_room := arg_space(d, args, 0, &buffer) or_return
	short: [256]u8
	local, fits := arg_attr_name(d, args, 1, &short, false) or_return
	spend(d, doc(d).nodes[id].attr_count >> 1)
	return html.attr_find_in(doc(d), id, space, local) if fits && has_room else -1, true
}

@(private)
element_get_attribute_ns :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return element_attribute_ns(vm, this, args, .Get)
}
@(private)
element_has_attribute_ns :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return element_attribute_ns(vm, this, args, .Has)
}
@(private)
element_set_attribute_ns :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 3) or_return
	d, id := this_element(vm, this) or_return
	buffer, room: Key_Buffer
	value := arg_string(vm, args, 2) or_return
	name := name_extract(d, args, &buffer, true) or_return
	key, _ := key_in_space(d, id, name, &room)
	return js.UNDEFINED, attr_from(d, id, key, js.string_value(value))
}
@(private)
element_remove_attribute_ns :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return element_attribute_ns(vm, this, args, .Remove)
}

@(private)
element_has_attributes :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	return js.bool_value(doc(d).nodes[id].attr_count > 0), true
}

@(private)
element_get_attribute_names :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	list := js.array_new(vm)
	(list != nil) or_return
	n := &doc(d).nodes[id]
	temps := vm.temps_count
	for i in 0 ..< int(n.attr_count) {
		name := text_value(vm, html.attr_name(doc(d), id, i).qualified) or_return
		js.array_push(vm, list, name) or_return
		vm.temps_count = temps
	}
	return js.object_value(list), true
}


// -- Properties that are attributes --

// https://html.spec.whatwg.org/multipage/common-dom-interfaces.html#reflecting-content-attributes-in-idl-attributes
@(private)
Reflect :: struct {
	on:    Interface,
	name, attr: string,
	kind:  enum u8 {
		Text,
		Text_Or_Null, // null if the attribute is not there
		Text_Or_Empty, // to which null is written as no text: https://webidl.spec.whatwg.org/#LegacyNullToEmptyString
		Url,
		Url_Or_Page, // the address of the page if there is none
		Flag,
		Number,
		Length, // a number that is not below 0
		Count, // an unsigned number, which is `base` where it would not fit in a signed one
		Count_Not_0, // the same, but it cannot be set to 0
		Count_Or_Base, // the same, but 0 is `base` too
		Count_Within, // the same, but read as the nearest one from `least` to `most`
		Count_Shown, // the same, but read as the size that an <input type=image> has in the page
		Word, // one of `words`, or the first of them
		Word_Or_Null, // null if the attribute is not there, or if the word is empty
	},
	base:  i32, // of a number that is not there
	least, most: i32,
	words: string,
	other: string, // what a word is that is none of `words`, if not the first of them
}

@(private)
ENCTYPES :: "application/x-www-form-urlencoded multipart/form-data text/plain"
@(private)
INPUT_TYPES :: "text button checkbox color date datetime-local email file hidden image month number password radio range reset search submit tel time url week"

@(private)
REFERRERS :: " no-referrer no-referrer-when-downgrade same-origin origin strict-origin origin-when-cross-origin strict-origin-when-cross-origin unsafe-url"
@(private)
CROSS_ORIGINS :: "anonymous use-credentials"
@(private)
LINK_WORDS :: " fetch audio document embed font image manifest object report script sharedworker style track video worker xslt"

@(private, rodata)
REFLECTS := [?]Reflect {
	{on = .Element, name = "id", attr = "id"}, {on = .Element, name = "className", attr = "class"}, {on = .Element, name = "slot", attr = "slot"}, {on = .Slot, name = "name", attr = "name"},
	{on = .Html_Element, name = "title", attr = "title"}, {on = .Html_Element, name = "lang", attr = "lang"},
	{on = .Html_Element, name = "dir", attr = "dir", kind = .Word, words = " ltr rtl auto"},
	{on = .Html_Element, name = "hidden", attr = "hidden", kind = .Flag}, {on = .Html_Element, name = "inert", attr = "inert", kind = .Flag},
	{on = .Html_Element, name = "accessKey", attr = "accesskey"}, {on = .Html_Element, name = "autofocus", attr = "autofocus", kind = .Flag},
	{on = .Html_Element, name = "nonce", attr = "nonce"},
	{on = .Anchor, name = "href", attr = "href", kind = .Url}, {on = .Anchor, name = "target", attr = "target"}, {on = .Anchor, name = "rel", attr = "rel"},
	{on = .Anchor, name = "download", attr = "download"}, {on = .Anchor, name = "type", attr = "type"}, {on = .Anchor, name = "name", attr = "name"},
	{on = .Anchor, name = "hreflang", attr = "hreflang"},
	{on = .Area, name = "href", attr = "href", kind = .Url}, {on = .Area, name = "alt", attr = "alt"}, {on = .Area, name = "coords", attr = "coords"},
	{on = .Area, name = "shape", attr = "shape"}, {on = .Area, name = "target", attr = "target"},
	{on = .Base, name = "href", attr = "href", kind = .Url}, {on = .Base, name = "target", attr = "target"},
	{on = .Button, name = "name", attr = "name"}, {on = .Button, name = "value", attr = "value"}, {on = .Button, name = "disabled", attr = "disabled", kind = .Flag},
	{on = .Button, name = "popoverTargetAction", attr = "popovertargetaction", kind = .Word, words = "toggle show hide"},
	{on = .Input, name = "popoverTargetAction", attr = "popovertargetaction", kind = .Word, words = "toggle show hide"},
	{on = .Button, name = "formAction", attr = "formaction", kind = .Url_Or_Page}, {on = .Button, name = "formTarget", attr = "formtarget"},
	{on = .Button, name = "formEnctype", attr = "formenctype", kind = .Word, words = " " + ENCTYPES, other = "application/x-www-form-urlencoded"},
	{on = .Button, name = "formMethod", attr = "formmethod", kind = .Word, words = " get post dialog", other = "get"},
	{on = .Button, name = "formNoValidate", attr = "formnovalidate", kind = .Flag},
	{on = .Data, name = "value", attr = "value"}, {on = .Details, name = "open", attr = "open", kind = .Flag}, {on = .Details, name = "name", attr = "name"},
	{on = .Dialog, name = "open", attr = "open", kind = .Flag},
	{on = .Embed, name = "src", attr = "src", kind = .Url}, {on = .Embed, name = "type", attr = "type"},
	{on = .Fieldset, name = "name", attr = "name"}, {on = .Fieldset, name = "disabled", attr = "disabled", kind = .Flag},
	{on = .Form, name = "name", attr = "name"}, {on = .Form, name = "action", attr = "action", kind = .Url_Or_Page}, {on = .Form, name = "target", attr = "target"},
	{on = .Form, name = "method", attr = "method", kind = .Word, words = "get post dialog"},
	{on = .Form, name = "enctype", attr = "enctype", kind = .Word, words = ENCTYPES}, {on = .Form, name = "encoding", attr = "enctype", kind = .Word, words = ENCTYPES},
	{on = .Form, name = "acceptCharset", attr = "accept-charset"},
	{on = .Form, name = "autocomplete", attr = "autocomplete", kind = .Word, words = "on off"}, {on = .Form, name = "noValidate", attr = "novalidate", kind = .Flag},
	{on = .Iframe, name = "src", attr = "src", kind = .Url}, {on = .Iframe, name = "srcdoc", attr = "srcdoc"}, {on = .Iframe, name = "name", attr = "name"},
	{on = .Iframe, name = "width", attr = "width"}, {on = .Iframe, name = "height", attr = "height"}, {on = .Iframe, name = "allow", attr = "allow"},
	{on = .Image, name = "src", attr = "src", kind = .Url}, {on = .Image, name = "alt", attr = "alt"}, {on = .Image, name = "srcset", attr = "srcset"},
	{on = .Image, name = "sizes", attr = "sizes"}, {on = .Image, name = "name", attr = "name"}, {on = .Image, name = "useMap", attr = "usemap"},
	{on = .Image, name = "isMap", attr = "ismap", kind = .Flag}, {on = .Image, name = "loading", attr = "loading", kind = .Word, words = "eager lazy"},
	{on = .Input, name = "type", attr = "type", kind = .Word, words = INPUT_TYPES}, {on = .Input, name = "name", attr = "name"},
	{on = .Input, name = "defaultValue", attr = "value"}, {on = .Input, name = "defaultChecked", attr = "checked", kind = .Flag},
	{on = .Input, name = "disabled", attr = "disabled", kind = .Flag}, {on = .Input, name = "placeholder", attr = "placeholder"},
	{on = .Input, name = "readOnly", attr = "readonly", kind = .Flag}, {on = .Input, name = "required", attr = "required", kind = .Flag},
	{on = .Input, name = "multiple", attr = "multiple", kind = .Flag}, {on = .Input, name = "accept", attr = "accept"}, {on = .Input, name = "alt", attr = "alt"},
	{on = .Input, name = "src", attr = "src", kind = .Url}, {on = .Input, name = "min", attr = "min"}, {on = .Input, name = "max", attr = "max"},
	{on = .Input, name = "step", attr = "step"}, {on = .Input, name = "pattern", attr = "pattern"}, {on = .Input, name = "autocomplete", attr = "autocomplete"},
	{on = .Input, name = "maxLength", attr = "maxlength", kind = .Length, base = -1}, {on = .Input, name = "minLength", attr = "minlength", kind = .Length, base = -1},
	{on = .Input, name = "size", attr = "size", kind = .Count_Not_0, base = 20}, {on = .Input, name = "dirName", attr = "dirname"},
	{on = .Input, name = "width", attr = "width", kind = .Count_Shown}, {on = .Input, name = "height", attr = "height", kind = .Count_Shown},
	{on = .Input, name = "formAction", attr = "formaction", kind = .Url_Or_Page}, {on = .Input, name = "formTarget", attr = "formtarget"},
	{on = .Input, name = "formEnctype", attr = "formenctype", kind = .Word, words = " " + ENCTYPES, other = "application/x-www-form-urlencoded"},
	{on = .Input, name = "formMethod", attr = "formmethod", kind = .Word, words = " get post dialog", other = "get"},
	{on = .Input, name = "formNoValidate", attr = "formnovalidate", kind = .Flag},
	{on = .Label, name = "htmlFor", attr = "for"},
	{on = .Li, name = "value", attr = "value", kind = .Number},
	{on = .Link, name = "href", attr = "href", kind = .Url}, {on = .Link, name = "rel", attr = "rel"}, {on = .Link, name = "media", attr = "media"},
	{on = .Link, name = "type", attr = "type"}, {on = .Link, name = "as", attr = "as", kind = .Word, words = LINK_WORDS}, {on = .Link, name = "hreflang", attr = "hreflang"},
	{on = .Link, name = "disabled", attr = "disabled", kind = .Flag}, {on = .Link, name = "crossOrigin", attr = "crossorigin", kind = .Word_Or_Null, words = CROSS_ORIGINS},
	{on = .Link, name = "integrity", attr = "integrity"},
	{on = .Map, name = "name", attr = "name"}, {on = .Media, name = "src", attr = "src", kind = .Url}, {on = .Media, name = "autoplay", attr = "autoplay", kind = .Flag},
	{on = .Media, name = "loop", attr = "loop", kind = .Flag}, {on = .Media, name = "controls", attr = "controls", kind = .Flag},
	{on = .Media, name = "preload", attr = "preload", kind = .Word, words = "metadata none auto", other = "auto"},
	{on = .Media, name = "loading", attr = "loading", kind = .Word, words = "eager lazy"}, {on = .Media, name = "defaultMuted", attr = "muted", kind = .Flag},
	{on = .Canvas, name = "width", attr = "width", kind = .Count, base = 300}, {on = .Canvas, name = "height", attr = "height", kind = .Count, base = 150},
	{on = .Meta, name = "name", attr = "name"}, {on = .Meta, name = "content", attr = "content"}, {on = .Meta, name = "httpEquiv", attr = "http-equiv"},
	{on = .Meta, name = "media", attr = "media"},
	{on = .Mod, name = "cite", attr = "cite", kind = .Url}, {on = .Mod, name = "dateTime", attr = "datetime"},
	{on = .Object, name = "data", attr = "data", kind = .Url}, {on = .Object, name = "type", attr = "type"}, {on = .Object, name = "name", attr = "name"},
	{on = .Ol, name = "start", attr = "start", kind = .Number, base = 1}, {on = .Ol, name = "reversed", attr = "reversed", kind = .Flag},
	{on = .Ol, name = "type", attr = "type"},
	{on = .Optgroup, name = "label", attr = "label"}, {on = .Optgroup, name = "disabled", attr = "disabled", kind = .Flag},
	{on = .Option, name = "disabled", attr = "disabled", kind = .Flag}, {on = .Option, name = "defaultSelected", attr = "selected", kind = .Flag},
	{on = .Output, name = "name", attr = "name"}, {on = .Param, name = "name", attr = "name"}, {on = .Param, name = "value", attr = "value"},
	{on = .Quote, name = "cite", attr = "cite", kind = .Url},
	{on = .Script, name = "src", attr = "src", kind = .Url}, {on = .Script, name = "type", attr = "type"}, {on = .Script, name = "defer", attr = "defer", kind = .Flag},
	{on = .Script, name = "noModule", attr = "nomodule", kind = .Flag}, {on = .Script, name = "crossOrigin", attr = "crossorigin", kind = .Word_Or_Null, words = CROSS_ORIGINS},
	{on = .Script, name = "integrity", attr = "integrity"}, {on = .Script, name = "charset", attr = "charset"},
	{on = .Select, name = "name", attr = "name"}, {on = .Select, name = "disabled", attr = "disabled", kind = .Flag},
	{on = .Select, name = "multiple", attr = "multiple", kind = .Flag}, {on = .Select, name = "required", attr = "required", kind = .Flag},
	{on = .Select, name = "size", attr = "size", kind = .Count}, {on = .Select, name = "autocomplete", attr = "autocomplete"},
	{on = .Slot, name = "name", attr = "name"},
	{on = .Source, name = "src", attr = "src", kind = .Url}, {on = .Source, name = "type", attr = "type"}, {on = .Source, name = "srcset", attr = "srcset"},
	{on = .Source, name = "sizes", attr = "sizes"}, {on = .Source, name = "media", attr = "media"},
	{on = .Style, name = "media", attr = "media"}, {on = .Style, name = "type", attr = "type"},
	{on = .Template, name = "shadowRootMode", attr = "shadowrootmode", kind = .Word, words = " open closed"},
	{on = .Template, name = "shadowRootDelegatesFocus", attr = "shadowrootdelegatesfocus", kind = .Flag},
	{on = .Template, name = "shadowRootClonable", attr = "shadowrootclonable", kind = .Flag},
	{on = .Template, name = "shadowRootSerializable", attr = "shadowrootserializable", kind = .Flag},
	{on = .Table, name = "border", attr = "border"}, {on = .Table, name = "width", attr = "width"},
	{on = .Cell, name = "colSpan", attr = "colspan", kind = .Count_Within, base = 1, least = 1, most = 1000}, // https://html.spec.whatwg.org/multipage/tables.html#dom-tdth-colspan
	{on = .Cell, name = "rowSpan", attr = "rowspan", kind = .Count_Within, base = 1, least = 0, most = 65534},
	{on = .Cell, name = "headers", attr = "headers"}, {on = .Cell, name = "abbr", attr = "abbr"}, {on = .Cell, name = "scope", attr = "scope", kind = .Word, words = " row col rowgroup colgroup"},
	{on = .Col, name = "span", attr = "span", kind = .Count_Within, base = 1, least = 1, most = 1000},
	{on = .Textarea, name = "name", attr = "name"}, {on = .Textarea, name = "placeholder", attr = "placeholder"},
	{on = .Textarea, name = "disabled", attr = "disabled", kind = .Flag}, {on = .Textarea, name = "readOnly", attr = "readonly", kind = .Flag},
	{on = .Textarea, name = "required", attr = "required", kind = .Flag}, {on = .Textarea, name = "rows", attr = "rows", kind = .Count_Or_Base, base = 2},
	{on = .Textarea, name = "cols", attr = "cols", kind = .Count_Or_Base, base = 20}, {on = .Textarea, name = "maxLength", attr = "maxlength", kind = .Length, base = -1},
	{on = .Textarea, name = "minLength", attr = "minlength", kind = .Length, base = -1}, {on = .Textarea, name = "autocomplete", attr = "autocomplete"},
	{on = .Textarea, name = "dirName", attr = "dirname"}, {on = .Textarea, name = "wrap", attr = "wrap"},
	{on = .Time, name = "dateTime", attr = "datetime"},
	{on = .Track, name = "src", attr = "src", kind = .Url}, {on = .Track, name = "kind", attr = "kind", kind = .Word, words = "subtitles captions descriptions chapters metadata", other = "metadata"}, {on = .Track, name = "label", attr = "label"},
	// And those that say how things look, which pages from before CSS have
	{on = .Anchor, name = "charset", attr = "charset"}, {on = .Anchor, name = "coords", attr = "coords"}, {on = .Anchor, name = "ping", attr = "ping"},
	{on = .Anchor, name = "rev", attr = "rev"}, {on = .Anchor, name = "shape", attr = "shape"},
	{on = .Anchor, name = "referrerPolicy", attr = "referrerpolicy", kind = .Word, words = REFERRERS},
	{on = .Area, name = "referrerPolicy", attr = "referrerpolicy", kind = .Word, words = REFERRERS}, {on = .Area, name = "download", attr = "download"},
	{on = .Area, name = "noHref", attr = "nohref", kind = .Flag}, {on = .Area, name = "ping", attr = "ping"}, {on = .Area, name = "rel", attr = "rel"}, {on = .Body, name = "aLink", attr = "alink", kind = .Text_Or_Empty},
	{on = .Body, name = "background", attr = "background"}, {on = .Body, name = "bgColor", attr = "bgcolor", kind = .Text_Or_Empty}, {on = .Body, name = "link", attr = "link", kind = .Text_Or_Empty},
	{on = .Body, name = "text", attr = "text", kind = .Text_Or_Empty}, {on = .Body, name = "vLink", attr = "vlink", kind = .Text_Or_Empty}, {on = .Br, name = "clear", attr = "clear"},
	{on = .Caption, name = "align", attr = "align"}, {on = .Cell, name = "align", attr = "align"}, {on = .Cell, name = "axis", attr = "axis"},
	{on = .Cell, name = "bgColor", attr = "bgcolor", kind = .Text_Or_Empty}, {on = .Cell, name = "ch", attr = "char"}, {on = .Cell, name = "chOff", attr = "charoff"},
	{on = .Cell, name = "height", attr = "height"}, {on = .Cell, name = "vAlign", attr = "valign"}, {on = .Cell, name = "width", attr = "width"},
	{on = .Cell, name = "noWrap", attr = "nowrap", kind = .Flag}, {on = .Col, name = "align", attr = "align"}, {on = .Col, name = "ch", attr = "char"},
	{on = .Col, name = "chOff", attr = "charoff"}, {on = .Col, name = "vAlign", attr = "valign"}, {on = .Col, name = "width", attr = "width"},
	{on = .Div, name = "align", attr = "align"}, {on = .Dlist, name = "compact", attr = "compact", kind = .Flag}, {on = .Embed, name = "align", attr = "align"},
	{on = .Embed, name = "height", attr = "height"}, {on = .Embed, name = "name", attr = "name"}, {on = .Embed, name = "width", attr = "width"},
	{on = .Heading, name = "align", attr = "align"}, {on = .Hr, name = "align", attr = "align"}, {on = .Hr, name = "color", attr = "color"},
	{on = .Hr, name = "size", attr = "size"}, {on = .Hr, name = "width", attr = "width"}, {on = .Hr, name = "noShade", attr = "noshade", kind = .Flag},
	{on = .Directory, name = "compact", attr = "compact", kind = .Flag}, {on = .Font, name = "color", attr = "color", kind = .Text_Or_Empty},
	{on = .Font, name = "face", attr = "face"}, {on = .Font, name = "size", attr = "size"}, {on = .Frame, name = "name", attr = "name"},
	{on = .Frame, name = "scrolling", attr = "scrolling"}, {on = .Frame, name = "src", attr = "src", kind = .Url},
	{on = .Frame, name = "frameBorder", attr = "frameborder"}, {on = .Frame, name = "longDesc", attr = "longdesc", kind = .Url},
	{on = .Frame, name = "noResize", attr = "noresize", kind = .Flag}, {on = .Frame, name = "marginHeight", attr = "marginheight", kind = .Text_Or_Empty},
	{on = .Frame, name = "marginWidth", attr = "marginwidth", kind = .Text_Or_Empty}, {on = .Frameset, name = "cols", attr = "cols"},
	{on = .Frameset, name = "rows", attr = "rows"},
	{on = .Marquee, name = "behavior", attr = "behavior", kind = .Word, words = "scroll slide alternate"}, {on = .Marquee, name = "bgColor", attr = "bgcolor"},
	{on = .Marquee, name = "direction", attr = "direction", kind = .Word, words = "left right up down"}, {on = .Marquee, name = "height", attr = "height"},
	{on = .Marquee, name = "hspace", attr = "hspace", kind = .Count}, {on = .Marquee, name = "scrollAmount", attr = "scrollamount", kind = .Count, base = 6},
	{on = .Marquee, name = "scrollDelay", attr = "scrolldelay", kind = .Count, base = 85}, {on = .Marquee, name = "trueSpeed", attr = "truespeed", kind = .Flag},
	{on = .Marquee, name = "vspace", attr = "vspace", kind = .Count}, {on = .Marquee, name = "width", attr = "width"},
	{on = .Document, name = "dir", attr = "dir", kind = .Word, words = " ltr rtl auto"}, {on = .Document, name = "fgColor", attr = "text", kind = .Text_Or_Empty},
	{on = .Document, name = "linkColor", attr = "link", kind = .Text_Or_Empty}, {on = .Document, name = "vlinkColor", attr = "vlink", kind = .Text_Or_Empty},
	{on = .Document, name = "alinkColor", attr = "alink", kind = .Text_Or_Empty}, {on = .Document, name = "bgColor", attr = "bgcolor", kind = .Text_Or_Empty},
	{on = .Html, name = "version", attr = "version"},
	{on = .Html_Element, name = "enterKeyHint", attr = "enterkeyhint", kind = .Word, words = " enter done go next previous search send"},
	{on = .Html_Element, name = "inputMode", attr = "inputmode", kind = .Word, words = " none text tel url email numeric decimal search"},
	{on = .Iframe, name = "align", attr = "align"}, {on = .Iframe, name = "frameBorder", attr = "frameborder"}, {on = .Iframe, name = "marginHeight", attr = "marginheight", kind = .Text_Or_Empty},
	{on = .Iframe, name = "marginWidth", attr = "marginwidth", kind = .Text_Or_Empty}, {on = .Iframe, name = "scrolling", attr = "scrolling"},
	{on = .Iframe, name = "allowFullscreen", attr = "allowfullscreen", kind = .Flag}, {on = .Iframe, name = "longDesc", attr = "longdesc", kind = .Url},
	{on = .Iframe, name = "referrerPolicy", attr = "referrerpolicy", kind = .Word, words = REFERRERS},
	{on = .Iframe, name = "loading", attr = "loading", kind = .Word, words = "eager lazy"}, {on = .Image, name = "align", attr = "align"},
	{on = .Image, name = "border", attr = "border", kind = .Text_Or_Empty}, {on = .Image, name = "height", attr = "height", kind = .Count},
	{on = .Image, name = "hspace", attr = "hspace", kind = .Count}, {on = .Image, name = "vspace", attr = "vspace", kind = .Count},
	{on = .Image, name = "width", attr = "width", kind = .Count}, {on = .Image, name = "longDesc", attr = "longdesc", kind = .Url},
	{on = .Image, name = "lowsrc", attr = "lowsrc", kind = .Url}, {on = .Image, name = "crossOrigin", attr = "crossorigin", kind = .Word_Or_Null, words = CROSS_ORIGINS},
	{on = .Image, name = "decoding", attr = "decoding", kind = .Word, words = "auto sync async"},
	{on = .Image, name = "referrerPolicy", attr = "referrerpolicy", kind = .Word, words = REFERRERS}, {on = .Input, name = "align", attr = "align"},
	{on = .Input, name = "useMap", attr = "usemap"}, {on = .Legend, name = "align", attr = "align"}, {on = .Li, name = "type", attr = "type"},
	{on = .Link, name = "charset", attr = "charset"}, {on = .Link, name = "rev", attr = "rev"}, {on = .Link, name = "target", attr = "target"},
	{on = .Link, name = "referrerPolicy", attr = "referrerpolicy", kind = .Word, words = REFERRERS},
	{on = .Media, name = "crossOrigin", attr = "crossorigin", kind = .Word_Or_Null, words = CROSS_ORIGINS}, {on = .Menu, name = "compact", attr = "compact", kind = .Flag},
	{on = .Meta, name = "scheme", attr = "scheme"}, {on = .Object, name = "align", attr = "align"}, {on = .Object, name = "archive", attr = "archive"},
	{on = .Object, name = "border", attr = "border", kind = .Text_Or_Empty}, {on = .Object, name = "code", attr = "code"}, {on = .Object, name = "codeType", attr = "codetype"},
	{on = .Object, name = "height", attr = "height"}, {on = .Object, name = "standby", attr = "standby"}, {on = .Object, name = "useMap", attr = "usemap"},
	{on = .Object, name = "codeBase", attr = "codebase", kind = .Url}, {on = .Object, name = "hspace", attr = "hspace", kind = .Count},
	{on = .Object, name = "vspace", attr = "vspace", kind = .Count}, {on = .Param, name = "type", attr = "type"}, {on = .Param, name = "valueType", attr = "valuetype"},
	{on = .Object, name = "width", attr = "width"}, {on = .Object, name = "declare", attr = "declare", kind = .Flag}, {on = .Ol, name = "compact", attr = "compact", kind = .Flag},
	{on = .Paragraph, name = "align", attr = "align"}, {on = .Pre, name = "width", attr = "width", kind = .Number}, {on = .Row, name = "align", attr = "align"},
	{on = .Row, name = "bgColor", attr = "bgcolor", kind = .Text_Or_Empty}, {on = .Row, name = "ch", attr = "char"}, {on = .Row, name = "chOff", attr = "charoff"},
	{on = .Row, name = "vAlign", attr = "valign"}, {on = .Script, name = "referrerPolicy", attr = "referrerpolicy", kind = .Word, words = REFERRERS},
	{on = .Script, name = "event", attr = "event"}, {on = .Script, name = "htmlFor", attr = "for"}, {on = .Section, name = "align", attr = "align"}, {on = .Section, name = "ch", attr = "char"},
	{on = .Section, name = "chOff", attr = "charoff"}, {on = .Section, name = "vAlign", attr = "valign"}, {on = .Table, name = "align", attr = "align"},
	{on = .Table, name = "bgColor", attr = "bgcolor", kind = .Text_Or_Empty}, {on = .Table, name = "cellPadding", attr = "cellpadding", kind = .Text_Or_Empty}, {on = .Table, name = "cellSpacing", attr = "cellspacing", kind = .Text_Or_Empty},
	{on = .Table, name = "frame", attr = "frame"}, {on = .Table, name = "rules", attr = "rules"}, {on = .Table, name = "summary", attr = "summary"},
	{on = .Track, name = "srclang", attr = "srclang"}, {on = .Track, name = "default", attr = "default", kind = .Flag},
	{on = .Ul, name = "compact", attr = "compact", kind = .Flag}, {on = .Ul, name = "type", attr = "type"}, {on = .Video, name = "poster", attr = "poster", kind = .Url},
	{on = .Video, name = "height", attr = "height", kind = .Count}, {on = .Video, name = "width", attr = "width", kind = .Count},
	{on = .Video, name = "playsInline", attr = "playsinline", kind = .Flag},
	// https://w3c.github.io/aria/#ARIAMixin
	// Those with words are as https://github.com/w3c/aria/pull/2484 has them, but one that is not there is null, as in ARIA.
	{on = .Element, name = "role", attr = "role", kind = .Text_Or_Null}, {on = .Element, name = "ariaBrailleLabel", attr = "aria-braillelabel", kind = .Text_Or_Null},
	{on = .Element, name = "ariaBrailleRoleDescription", attr = "aria-brailleroledescription", kind = .Text_Or_Null},
	{on = .Element, name = "ariaColCount", attr = "aria-colcount", kind = .Text_Or_Null},
	{on = .Element, name = "ariaColIndex", attr = "aria-colindex", kind = .Text_Or_Null},
	{on = .Element, name = "ariaColIndexText", attr = "aria-colindextext", kind = .Text_Or_Null},
	{on = .Element, name = "ariaColSpan", attr = "aria-colspan", kind = .Text_Or_Null},
	{on = .Element, name = "ariaDescription", attr = "aria-description", kind = .Text_Or_Null},
	{on = .Element, name = "ariaKeyShortcuts", attr = "aria-keyshortcuts", kind = .Text_Or_Null},
	{on = .Element, name = "ariaLabel", attr = "aria-label", kind = .Text_Or_Null}, {on = .Element, name = "ariaLevel", attr = "aria-level", kind = .Text_Or_Null},
	{on = .Element, name = "ariaPlaceholder", attr = "aria-placeholder", kind = .Text_Or_Null},
	{on = .Element, name = "ariaPosInSet", attr = "aria-posinset", kind = .Text_Or_Null},
	{on = .Element, name = "ariaRelevant", attr = "aria-relevant", kind = .Text_Or_Null},
	{on = .Element, name = "ariaRoleDescription", attr = "aria-roledescription", kind = .Text_Or_Null},
	{on = .Element, name = "ariaRowCount", attr = "aria-rowcount", kind = .Text_Or_Null},
	{on = .Element, name = "ariaRowIndex", attr = "aria-rowindex", kind = .Text_Or_Null},
	{on = .Element, name = "ariaRowIndexText", attr = "aria-rowindextext", kind = .Text_Or_Null},
	{on = .Element, name = "ariaRowSpan", attr = "aria-rowspan", kind = .Text_Or_Null},
	{on = .Element, name = "ariaSetSize", attr = "aria-setsize", kind = .Text_Or_Null},
	{on = .Element, name = "ariaValueMax", attr = "aria-valuemax", kind = .Text_Or_Null},
	{on = .Element, name = "ariaValueMin", attr = "aria-valuemin", kind = .Text_Or_Null},
	{on = .Element, name = "ariaValueNow", attr = "aria-valuenow", kind = .Text_Or_Null},
	{on = .Element, name = "ariaValueText", attr = "aria-valuetext", kind = .Text_Or_Null},
	{on = .Element, name = "ariaAtomic", attr = "aria-atomic", kind = .Word_Or_Null, words = "false true"},
	{on = .Element, name = "ariaAutoComplete", attr = "aria-autocomplete", kind = .Word_Or_Null, words = "none inline list both"},
	{on = .Element, name = "ariaBusy", attr = "aria-busy", kind = .Word_Or_Null, words = "false true"},
	{on = .Element, name = "ariaChecked", attr = "aria-checked", kind = .Word_Or_Null, words = " true false mixed"},
	{on = .Element, name = "ariaCurrent", attr = "aria-current", kind = .Word_Or_Null, words = "true false page step location date time"},
	{on = .Element, name = "ariaDisabled", attr = "aria-disabled", kind = .Word_Or_Null, words = "false true"},
	{on = .Element, name = "ariaExpanded", attr = "aria-expanded", kind = .Word_Or_Null, words = " true false"},
	{on = .Element, name = "ariaHasPopup", attr = "aria-haspopup", kind = .Word_Or_Null, words = "false true menu dialog listbox tree grid"},
	{on = .Element, name = "ariaHidden", attr = "aria-hidden", kind = .Word_Or_Null, words = "false true"},
	{on = .Element, name = "ariaInvalid", attr = "aria-invalid", kind = .Word_Or_Null, words = "true false spelling grammar"},
	{on = .Element, name = "ariaLive", attr = "aria-live", kind = .Word_Or_Null, words = "off polite assertive"},
	{on = .Element, name = "ariaModal", attr = "aria-modal", kind = .Word_Or_Null, words = "false true"},
	{on = .Element, name = "ariaMultiLine", attr = "aria-multiline", kind = .Word_Or_Null, words = "false true"},
	{on = .Element, name = "ariaMultiSelectable", attr = "aria-multiselectable", kind = .Word_Or_Null, words = "false true"},
	{on = .Element, name = "ariaOrientation", attr = "aria-orientation", kind = .Word_Or_Null, words = " horizontal vertical"},
	{on = .Element, name = "ariaPressed", attr = "aria-pressed", kind = .Word_Or_Null, words = " true false mixed"},
	{on = .Element, name = "ariaReadOnly", attr = "aria-readonly", kind = .Word_Or_Null, words = "false true"},
	{on = .Element, name = "ariaRequired", attr = "aria-required", kind = .Word_Or_Null, words = "false true"},
	{on = .Element, name = "ariaSelected", attr = "aria-selected", kind = .Word_Or_Null, words = " true false"},
	{on = .Element, name = "ariaSort", attr = "aria-sort", kind = .Word_Or_Null, words = "none ascending descending other"},
}

// The element that has the attribute. For a document it is one in there, or 0: https://html.spec.whatwg.org/multipage/obsolete.html#dom-document-fgcolor
@(private)
reflect_this :: proc "contextless" (vm: ^VM, this: Value, r: ^Reflect) -> (d: ^Dom, id: Id, ok: bool) {
	if r.on != .Document {
		return this_element(vm, this)
	}
	d, id = this_document(vm, this) or_return
	tag := html.Tag.Html if r.name == "dir" else .Body
	id = document_part(d, id, tag)
	return d, id if doc(d).nodes[id].tag == tag else 0, true // and not a <frameset>
}

@(private)
reflect_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	r := &REFLECTS[js.as_int(vm.callee.data[0])]
	d, id := reflect_this(vm, this, r) or_return
	if id == 0 {
		return vm.names[.Empty], true
	}
	value, has := attr_of(d, id, r.attr)
	switch r.kind {
	case .Text, .Text_Or_Empty:
	case .Text_Or_Null:
		if !has {
			return js.NULL, true
		}
	case .Flag: return js.bool_value(has), true
	case .Url, .Url_Or_Page:
		if value == "" && r.kind == .Url_Or_Page {
			return text_value(vm, d.address)
		}
		if has {
			buffer: [url.BYTES_MOST]u8
			if whole, fine := address_in(d, buffer[:], id, value); fine {
				return text_value(vm, whole)
			}
		}
	case .Number, .Length, .Count, .Count_Not_0, .Count_Or_Base, .Count_Within:
		number, is_one := whole_read(value)
		#partial switch r.kind {
		case .Number:
		case .Count_Not_0, .Count_Or_Base: is_one &&= number > 0
		case .Count_Within:
			is_one = number > 0 || is_one && number == 0 // one that is too large counts
			number = clamp(number, r.least, r.most)
		case: is_one &&= number >= 0
		}
		return js.int_value(number if is_one else r.base), true
	case .Count_Shown: // https://html.spec.whatwg.org/multipage/input.html#dom-input-width
		if html.control_of(doc(d), id) != .Image {
			return js.int_value(0), true
		}
		size := size_of_element(d, id, .Client_Width if r.name == "width" else .Client_Height)
		return js.int_value(i32(js_round(size / zoom_in(d, id)))), true
	case .Word, .Word_Or_Null:
		if !has && r.kind == .Word_Or_Null {
			return js.NULL, true
		}
		word, known := word_of(r.words, value)
		if has && r.other != "" && (!known || word == "") {
			word = r.other
		}
		if word == "" && r.kind == .Word_Or_Null {
			return js.NULL, true
		}
		return text_value(vm, word)
	}
	return text_value(vm, value)
}

// The one of these words that a value is, or the first one
@(private)
word_of :: proc "contextless" (words, value: string) -> (word: string, known: bool) {
	first := ""
	for from, i := 0, 0; from <= len(words); i += 1 {
		to := from
		for to < len(words) && words[to] != ' ' {
			to += 1
		}
		if i == 0 {
			first = words[from:to]
		}
		if html.same(words[from:to], value) {
			return words[from:to], true
		}
		from = to + 1
	}
	return first, false
}

// One that is too large is not `ok`, but `number` is as near to it as there is.
// https://html.spec.whatwg.org/multipage/common-microsyntaxes.html#rules-for-parsing-integers
@(private)
whole_read :: proc "contextless" (text: string) -> (number: i32, ok: bool) {
	at := 0
	for at < len(text) && html.is_space(text[at]) {
		at += 1
	}
	is_negative := false
	if at < len(text) && (text[at] == '-' || text[at] == '+') {
		is_negative = text[at] == '-'
		at += 1
	}
	value := i64(0)
	for ; at < len(text) && html.is_digit(text[at]); at += 1 {
		value = value * 10 + i64(text[at] - '0')
		if value > i64(max(i32)) + i64(is_negative) {
			return min(i32) if is_negative else max(i32), false
		}
		ok = true
	}
	return i32(-value if is_negative else value), ok
}

// https://html.spec.whatwg.org/multipage/common-microsyntaxes.html#rules-for-parsing-floating-point-number-values
@(private)
double_read :: proc "contextless" (text: string) -> (number: f64, ok: bool) {
	at := 0
	for at < len(text) && html.is_space(text[at]) {
		at += 1
	}
	size: int
	number, size = js.decimal_parse(text[at:])
	return number, size > 0 && number - number == 0 // which it is not for "Infinity" and what is too large
}

@(private)
double_of :: proc "contextless" (d: ^Dom, id: Id, name: string, missing: f64) -> f64 {
	text, has := attr_of(d, id, name)
	if !has {
		return missing
	}
	spend(d, 4 + len(text) / 16)
	number, ok := double_read(text)
	return number if ok else missing
}

@(private)
reflect_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	r := &REFLECTS[js.as_int(vm.callee.data[0])]
	d, id := reflect_this(vm, this, r) or_return
	if id == 0 {
		return js.UNDEFINED, true
	}
	v := js.arg(args, 0)
	#partial switch r.kind {
	case .Flag:
		if js.to_boolean(v) {
			return js.UNDEFINED, attr_put(d, id, r.attr, "")
		}
		return js.UNDEFINED, attr_drop(d, id, r.attr)
	case .Number: v = js.int_value(js.to_int32(vm, v) or_return)
	case .Length:
		number := js.to_int32(vm, v) or_return
		if number < 0 {
			return js.UNDEFINED, throw_dom(d, .Index_Size, "A length cannot be below 0")
		}
		v = js.int_value(number)
	case .Count, .Count_Not_0, .Count_Or_Base, .Count_Within, .Count_Shown:
		number := js.to_int32(vm, v) or_return
		if number == 0 && r.kind == .Count_Not_0 {
			return js.UNDEFINED, throw_dom(d, .Index_Size, "This cannot be 0")
		}
		if number < 0 || number == 0 && r.kind == .Count_Or_Base { // below 0 is what is over 2147483647 as an unsigned one
			number = r.base
		}
		v = js.int_value(number)
	case .Text_Or_Empty:
		if v == js.NULL {
			v = vm.names[.Empty]
		}
	case .Text_Or_Null, .Word_Or_Null:
		if js.is_nullish(v) {
			return js.UNDEFINED, attr_drop(d, id, r.attr)
		}
	}
	return js.UNDEFINED, attr_from(d, id, r.attr, v)
}

@(private)
element_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := js.as_int(vm.callee.data[0])
	d, id := this_element(vm, this) or_return
	n := &doc(d).nodes[id]
	switch what {
	case 0: return tag_name(d, id)
	case 1: return text_value(vm, html.element_name(doc(d), id).local)
	case 2:
		space := html.element_name(doc(d), id).space
		return text_or_null(vm, space, space != "")
	case 3: // of a <script>: https://html.spec.whatwg.org/multipage/scripting.html#dom-script-async
		_, has := attr_of(d, id, "async")
		return js.bool_value(has || bit(d.fresh[:], id)), true
	case 4: // tabIndex
		value, _ := attr_of(d, id, "tabindex")
		if number, is_one := whole_read(value); is_one {
			return js.int_value(number), true
		}
		#partial switch n.tag {
		case .A, .Area, .Button, .Frame, .Iframe, .Input, .Object, .Select, .Textarea: return js.int_value(0), true
		}
		return js.int_value(-1), true
	}
	prefix, has := html.prefix_of(html.element_name(doc(d), id))
	return text_or_null(vm, prefix, has)
}

@(private)
element_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := js.as_int(vm.callee.data[0])
	d, id := this_element(vm, this) or_return
	if what == 3 {
		if js.to_boolean(js.arg(args, 0)) {
			return js.UNDEFINED, attr_put(d, id, "async", "")
		}
		return js.UNDEFINED, attr_drop(d, id, "async")
	}
	number := js.to_int32(vm, js.arg(args, 0)) or_return
	return js.UNDEFINED, attr_from(d, id, "tabindex", js.int_value(number))
}

// -- As text --

// https://html.spec.whatwg.org/multipage/dynamic-markup-insertion.html#fragment-serializing-algorithm-steps
@(private)
markup_of :: proc "contextless" (d: ^Dom, id: Id, itself: bool, shown := html.Shadow_Flags{}) -> (v: Value, ok: bool) {
	doc := doc(d)
	load_of(d, id) // for what it costs
	size := html.serialize(doc, id, doc.bytes[doc.used:], itself, shown)
	js.burn(&d.vm, size / 4) or_return
	if doc.used + size > len(doc.bytes) {
		room_make(d)
		size = html.serialize(doc, id, doc.bytes[doc.used:], itself, shown)
		js.burn(&d.vm, size / 4) or_return
		if doc.used + size > len(doc.bytes) {
			return js.UNDEFINED, no_room(d)
		}
	}
	return text_value(&d.vm, string(doc.bytes[doc.used:][:size]))
}

// Reads text as it would be read in `host`. What comes out has nothing that keeps it yet.
@(private)
markup_read :: proc "contextless" (d: ^Dom, host: Id, s: ^js.String, shadows := false, quirks: ^bool = nil, is_xml := false, marks := ~html.Mark_Kinds{}) -> (fragment: Id, ok: bool) {
	js.burn(&d.vm, int(s.length) / 4) or_return
	for again in 0 ..< 2 {
		taken := 0
		text := text_take(d, s, &taken) or_return
		// The parser puts what it reads in front of `text`, and needs room for more than that.
		doc := doc(d)
		if doc.used + 4 * len(text) + 256 <= len(doc.bytes) {
			bytes := doc.bytes
			doc.bytes = bytes[:len(bytes) - taken]
			work := doc.work
			if is_xml {
				fragment = html.xml_read(doc, text)
			} else {
				fragment = html.fragment_read(&d.parser, doc, host, text, shadows, quirks, marks)
			}
			spend(d, doc.work - work)
			doc.bytes = bytes
			if fragment != 0 {
				for at := fragment; at != 0; at = following_deep(doc, at, fragment) {
					details_came(d, at)
				}
				return fragment, true
			}
		}
		if again == 0 {
			room_make(d)
		}
	}
	return 0, no_room(d)
}

@(private)
arg_markup :: proc "contextless" (vm: ^VM, args: []Value, index: int) -> (s: ^js.String, ok: bool) {
	if js.arg(args, index) == js.NULL { // LegacyNullToEmptyString
		s = js.string_new(vm, "")
		return s, s != nil
	}
	return arg_string(vm, args, index)
}

@(private)
element_get_inner :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	return markup_of(d, id, false)
}

@(private)
element_set_inner :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	fragment := markup_read(d, id, arg_markup(vm, args, 0) or_return) or_return
	return js.UNDEFINED, fragment_put(d, fragment, html.inside(doc(d), id), 0, true)
}

// Puts what was just read into the page, in place of `old` or, if it `replaces`, of all that is in `up`. It can be deeper there
// than a page can be, and then it stays out.
@(private)
fragment_put :: proc "contextless" (d: ^Dom, fragment, up, next: Id, replaces := false, old := Id(0)) -> bool {
	own := Held{fragment, d.held}
	d.held = &own
	defer d.held = own.before
	if depth_of(d, up) + load_of(d, fragment).height - 1 > DEPTH_MOST {
		return throw_dom(d, .Hierarchy_Request, "The page is too deep")
	}
	if replaces {
		return replace_all(d, up, fragment)
	}
	if old != 0 {
		return swap(d, fragment, up, old)
	}
	n := &doc(d).nodes[fragment]
	first, last := n.first, n.last
	put_in(d, fragment, up, next)
	return scripts_start(d, first, last)
}

@(private)
element_get_outer :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	return markup_of(d, id, true)
}

@(private)
element_set_outer :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	s := arg_markup(vm, args, 0) or_return
	up := doc(d).nodes[id].parent
	switch {
	case up == 0: return js.UNDEFINED, true
	case doc(d).nodes[up].kind == .Document: return js.UNDEFINED, throw_dom(d, .No_Modification_Allowed, "This is the element of the document")
	}
	fragment := markup_read(d, host_for(d, up), s) or_return
	return js.UNDEFINED, fragment_put(d, fragment, up, 0, old = id)
}

// An element in which text is read that is for `up`
@(private)
host_for :: proc "contextless" (d: ^Dom, up: Id) -> Id {
	if doc(d).nodes[up].kind == .Element && up != doc(d).html {
		return up
	}
	return doc(d).body if doc(d).body != 0 else up
}

// https://html.spec.whatwg.org/multipage/dynamic-markup-insertion.html#dom-element-insertadjacenthtml
@(private)
Beside :: enum {
	Before_Begin,
	After_Begin,
	Before_End,
	After_End,
}

@(private)
arg_beside :: proc "contextless" (d: ^Dom, args: []Value) -> (where_: Beside, ok: bool) {
	s := arg_string(&d.vm, args, 0) or_return
	buffer: [256]u8
	name, _ := name_take(s, &buffer, true)
	switch name {
	case "beforebegin": return .Before_Begin, true
	case "afterbegin":  return .After_Begin, true
	case "beforeend":   return .Before_End, true
	case "afterend":    return .After_End, true
	}
	return .Before_Begin, throw_dom(d, .Syntax, "Invalid position")
}

@(private)
place_beside :: proc "contextless" (doc: ^html.Document, id: Id, where_: Beside) -> (up, next: Id) {
	n := &doc.nodes[id]
	switch where_ {
	case .Before_Begin: return n.parent, id
	case .After_Begin:  return id, n.first
	case .Before_End:   return id, 0
	case .After_End:    return n.parent, n.next
	}
	return
}

@(private)
element_insert_html :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, id := this_element(vm, this) or_return
	where_ := arg_beside(d, args) or_return
	s := arg_string(vm, args, 1) or_return
	up, _ := place_beside(doc(d), id, where_)
	if up == 0 || doc(d).nodes[up].kind == .Document {
		return js.UNDEFINED, throw_dom(d, .No_Modification_Allowed, "There is no element around this one")
	}
	fragment := markup_read(d, host_for(d, up), s) or_return
	next: Id
	up, next = place_beside(doc(d), id, where_)
	return js.UNDEFINED, fragment_put(d, fragment, up, next)
}

@(private)
element_insert_beside :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, id := this_element(vm, this) or_return
	where_ := arg_beside(d, args) or_return
	other := arg_node(vm, args, 1) or_return
	if doc(d).nodes[other].kind != .Element {
		return js.UNDEFINED, js.throw_type(vm, "Argument 2 is not an Element")
	}
	up, next := place_beside(doc(d), id, where_)
	if up == 0 {
		return js.NULL, true
	}
	return args[1], insert(d, other, up, next)
}

@(private)
element_insert_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, id := this_element(vm, this) or_return
	where_ := arg_beside(d, args) or_return
	s := arg_string(vm, args, 1) or_return
	taken := 0
	made := text_make(d, text_take(d, s, &taken) or_return) or_return
	up, next := place_beside(doc(d), id, where_)
	return js.UNDEFINED, up == 0 || insert(d, made, up, next)
}

// Without a layout, this is the text as it is. https://html.spec.whatwg.org/multipage/dom.html#the-innertext-idl-attribute
@(private)
element_get_inner_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	return text_in(d, id)
}

@(private)
element_set_inner_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	s := arg_markup(vm, args, 0) or_return
	taken := 0
	text := text_take(d, s, &taken) or_return
	js.burn(vm, len(text) / 8) or_return
	fragment := fragment_make(d) or_return
	own := Held{fragment, d.held}
	d.held = &own
	defer d.held = own.before
	for from := 0; from < len(text); {
		to := from
		for to < len(text) && text[to] != '\n' && text[to] != '\r' {
			to += 1
		}
		if to > from {
			html.link(doc(d), text_make(d, text[from:to]) or_return, fragment, 0)
		}
		if to < len(text) {
			js.burn(vm, 4) or_return
			html.link(doc(d), element_make(d, "br") or_return, fragment, 0)
			to += 1 if text[to] == '\r' && to + 1 < len(text) && text[to + 1] == '\n' else 0
		}
		from = to + 1
	}
	return js.UNDEFINED, replace_all(d, id, fragment)
}

// -- <template> --

@(private)
template_content :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	content := html.inside(doc(d), id)
	if content == id {
		return js.NULL, true
	}
	root, _ := owner_around(d, id)
	inert_of(d, root) or_return // now, as no script gets to the content without this
	return wrap(d, content)
}