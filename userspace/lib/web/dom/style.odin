#+vet !unused-procedures
package dom

import "lib:web/css"
import "lib:web/html"
import "lib:web/js"

// `style` of an element: the declarations in its attribute. The policy of a page says nothing about what scripts do here,
// only about text that is parsed: https://www.w3.org/TR/CSP3/#directive-style-src
// https://drafts.csswg.org/cssom/#the-cssstyledeclaration-interface

@(private)
STYLE_CLASS := js.Host_Class{find = style_find, put = style_put, keys = style_keys, trace = record_trace}

@(private)
Style_Row :: enum i32 {
	Css_Text,
	Length,
	Parent_Rule,
}

@(private)
STYLE_ROWS := [?]js.Accessor_Row {
	{"cssText", style_get, style_set_text, i32(Style_Row.Css_Text)}, {"length", style_get, nil, i32(Style_Row.Length)},
	{"parentRule", style_get, nil, i32(Style_Row.Parent_Rule)},
}

@(private)
STYLE_METHODS := [?]js.Method {
	{"getPropertyPriority", style_get_priority, 1}, {"getPropertyValue", style_get_value, 1}, {"item", style_item, 1},
	{"removeProperty", style_remove, 1}, {"setProperty", style_set_value, 2},
}

@(private)
element_get_style :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_element(vm, this) or_return
	of_, _ := js.as_host(this)
	h := kin_find(d, of_, KIN_STYLE)
	if h == nil {
		h = record_new(d, .Style_Declaration, .Style, &STYLE_CLASS, this) or_return
		kin_note(d, of_, KIN_STYLE, h)
	}
	return js.object_value(h), true
}

@(private)
element_set_style :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	return js.UNDEFINED, style_from(d, {id = id}, js.arg(args, 0))
}

// Where declarations are: in the attribute of an element, or in a rule of a sheet
@(private)
Style_Place :: struct {
	id:   Id,
	rule: ^js.Host, // or nil
}

// All of it from a text. https://drafts.csswg.org/cssom/#dom-cssstyledeclaration-csstext
@(private)
style_from :: proc "contextless" (d: ^Dom, place: Style_Place, v: Value) -> bool {
	s := js.to_string(&d.vm, v) or_return
	taken := 0
	text := text_take(d, s, &taken) or_return
	b := &d.block
	css.block_open(b, &d.view.c, text)
	return style_write(d, place, b, taken)
}

@(private = "file")
style_open :: proc "contextless" (d: ^Dom, h: ^js.Host, b: ^css.Block) -> (place: Style_Place) {
	place = style_place(d, h)
	text: string
	if place.rule != nil {
		text = rule_body(place.rule)
	} else {
		text, _ = attr_of(d, place.id, "style")
	}
	css.block_open(b, &d.view.c, text)
	return
}

@(private = "file")
style_place :: proc "contextless" (d: ^Dom, h: ^js.Host) -> (place: Style_Place) {
	if rule, is_rule := host_in(slot(h, 0)^, .Rule); is_rule {
		return {rule = rule}
	}
	place.id, _ = node_in(d, slot(h, 0)^)
	return
}

// Gives its memory back, and says what it has cost: much is only known once it was done.
@(private = "file")
style_close :: proc "contextless" (d: ^Dom, b: ^css.Block) {
	spend(d, b.work)
	css.block_close(b)
}

// Closes `b` and puts what is in it into the attribute, if that says something else.
@(private = "file")
style_write :: proc "contextless" (d: ^Dom, place: Style_Place, b: ^css.Block, taken: int) -> bool {
	text := css.block_text(b)
	fits := css.block_fits(b)
	if place.rule != nil {
		ok := fits && rule_body_set(d, place.rule, text)
		style_close(d, b)
		return ok if fits else js.throw_range(&d.vm, "The style is too long")
	}
	id := place.id
	style_close(d, b)
	if !fits {
		return js.throw_range(&d.vm, "The style is too long")
	}
	before, has := attr_of(d, id, "style")
	if before == text && (has || text == "") {
		return true
	}
	attr_put(d, id, "style", text, taken) or_return
	d.styled = html.ref_of(doc(d), id)
	return true
}

// `backgroundColor` or `background-color` as the latter, if there is such a property here.
@(private = "file")
property_of :: proc "contextless" (key: Value, buffer: ^[256]u8) -> (name: string, ok: bool) {
	name = property_name(key, buffer)
	return name, name != "" && css.is_property(name)
}

// The same whether we know it or not, or nothing if no property could have that name.
// https://drafts.csswg.org/cssom/#idl-attribute-to-css-property
@(private)
property_name :: proc "contextless" (key: Value, buffer: ^[256]u8) -> (name: string) {
	if !js.is_string(key) {
		return
	}
	called: [256]u8
	text, fits := name_take(js.as_string(key), &called, false)
	if !fits {
		return
	}
	if text == "cssFloat" {
		return "float"
	}
	count := 0
	if len(text) > 6 && text[:6] == "webkit" && text[6] >= 'A' && text[6] <= 'Z' {
		count = copy(buffer[:], "-")
	}
	dashes := false
	for c in transmute([]u8)text {
		if count + 2 > len(buffer) {
			return
		}
		dashes |= c == '-'
		if c >= 'A' && c <= 'Z' {
			if dashes {
				return
			}
			buffer[count] = '-'
			count += 1
		}
		buffer[count] = html.lower(c)
		count += 1
	}
	return string(buffer[:count])
}

@(private)
style_find :: proc "contextless" (vm: ^VM, h: ^js.Host, key: Value) -> (value: Value, flags: js.Property_Flags, has, ok: bool) {
	d := of(vm)
	b := &d.block
	flags = {.Enumerable, .Configurable}
	if js.is_int(key) {
		style_open(d, h, b)
		name := css.block_name(b, int(js.as_int(key)))
		has, ok = name != "", true
		if has {
			value, ok = text_value(vm, name)
		}
		style_close(d, b)
		return
	}
	buffer: [256]u8
	name: string
	name, has = property_of(key, &buffer)
	if !has {
		return value, flags, false, true
	}
	style_open(d, h, b)
	text, _ := css.block_get(b, name)
	value, ok = text_value(vm, text)
	style_close(d, b)
	return value, js.PLAIN, true, ok
}

@(private)
style_put :: proc "contextless" (vm: ^VM, h: ^js.Host, key, value: Value) -> (taken, ok: bool) {
	buffer: [256]u8
	name, known := property_of(key, &buffer)
	if !known {
		return false, true
	}
	return true, style_change(of(vm), h, name, value, false)
}

@(private)
style_keys :: proc "contextless" (vm: ^VM, h: ^js.Host, list: ^js.Array, all: bool) -> bool {
	d := of(vm)
	b := &d.block
	style_open(d, h, b)
	count := b.count
	style_close(d, b)
	for i in 0 ..< count {
		js.array_push(vm, list, js.count_value(i)) or_return
	}
	return true
}

/*
Some sites set a thousand variables of one element, one by one. One that is not there yet goes to the end of the attribute, if
that was written here and so ends where a declaration does. That takes no look at all the others.
*/
@(private = "file")
style_append :: proc "contextless" (d: ^Dom, h: ^js.Host, name, text: string, important: bool, taken: int) -> (done, ok: bool) {
	ok = true
	place := style_place(d, h)
	if place.id == 0 || html.ref_of(doc(d), place.id) != d.styled || len(name) < 3 || name[:2] != "--" {
		return
	}
	before, _ := attr_of(d, place.id, "style")
	size := len(before) + len(name) + len(text) + len(" :  !important;")
	if before == "" || size > css.BLOCK_BYTES_MOST {
		return
	}
	taken := taken
	into: []u8
	if into, ok = bytes_take(d, size, &taken); !ok {
		return
	}
	before, _ = attr_of(d, place.id, "style") // that can move it
	spend(d, len(before) / 32)
	for i in 0 ..< len(before) - len(name) { // as `block_text` writes it
		if before[i] == '-' && before[i + len(name)] == ':' && before[i:][:len(name)] == name {
			return
		}
	}
	b := &d.block
	css.block_open(b, &d.view.c, "")
	is_value := css.block_set(b, name, text, important)
	added := css.block_text(b)
	fits := css.block_fits(b) && len(before) + 1 + len(added) <= size
	n := copy(into, before)
	n += copy(into[n:], " ")
	n += copy(into[n:], added)
	style_close(d, b)
	if is_value && added == "" || !fits { // it is to be removed, or there is no room
		return false, true
	}
	ok = !is_value || attr_put(d, place.id, "style", string(into[:n]), taken)
	d.styled = html.ref_of(doc(d), place.id)
	return true, ok
}

@(private = "file")
style_change :: proc "contextless" (d: ^Dom, h: ^js.Host, name: string, value: Value, important: bool) -> bool {
	taken := 0
	text := ""
	if value != js.NULL { // [LegacyNullToEmptyString]
		s := js.to_string(&d.vm, value) or_return
		text = text_take(d, s, &taken) or_return
	}
	b := &d.block
	if done, ok := style_append(d, h, name, text, important, taken); done || !ok {
		return ok
	}
	place := style_open(d, h, b)
	if !css.block_set(b, name, text, important) {
		style_close(d, b)
		return true
	}
	return style_write(d, place, b, taken)
}

@(private)
style_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Style_Row(js.as_int(vm.callee.data[0]))
	if _, is_computed := host_in(this, .Computed); is_computed {
		return vm.names[.Empty] if what == .Css_Text else js.int_value(0) if what == .Length else js.NULL, true
	}
	d, h := this_record(vm, this, .Style) or_return
	b := &d.block
	switch what {
	case .Css_Text:
		style_open(d, h, b)
		result, ok = text_value(vm, css.block_text(b))
		style_close(d, b)
		return
	case .Length:
		style_open(d, h, b)
		style_close(d, b)
		return js.count_value(b.count), true
	case .Parent_Rule:
		if rule := style_place(d, h).rule; rule != nil {
			return js.object_value(rule), true
		}
	}
	return js.NULL, true
}

@(private)
style_set_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Style) or_return
	return js.UNDEFINED, style_from(d, style_place(d, h), js.arg(args, 0))
}

@(private = "file")
style_ask :: proc "contextless" (vm: ^VM, this: Value, args: []Value, priority: bool) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	if h, is_computed := host_in(this, .Computed); is_computed {
		called: [256]u8
		into: [1024]u8
		name, _ := name_take(arg_string(vm, args, 0) or_return, &called, false)
		text := ""
		if !priority {
			text, _ = computed_text(of(vm), h, name, into[:])
		}
		return text_value(vm, text)
	}
	d, h := this_record(vm, this, .Style) or_return
	s := arg_string(vm, args, 0) or_return
	buffer: [256]u8
	name, _ := name_take(s, &buffer, false)
	b := &d.block
	style_open(d, h, b)
	text, important := css.block_get(b, name)
	if priority {
		text = "important" if important else ""
	}
	result, ok = text_value(vm, text)
	style_close(d, b)
	return
}

@(private)
style_get_value :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return style_ask(vm, this, args, false)
}

@(private)
style_get_priority :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return style_ask(vm, this, args, true)
}

@(private)
style_item :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_record(vm, this, .Style) or_return
	index := arg_count(vm, args, 0) or_return
	b := &d.block
	style_open(d, h, b)
	result, ok = text_value(vm, css.block_name(b, index))
	style_close(d, b)
	return
}

@(private)
style_set_value :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, h := this_record(vm, this, .Style) or_return
	s := arg_string(vm, args, 0) or_return
	value := js.arg(args, 1)
	if value != js.NULL {
		value = js.string_value(js.to_string(vm, value) or_return)
	}
	important := false
	if len(args) > 2 && args[2] != js.NULL && args[2] != js.UNDEFINED {
		called: [256]u8
		priority, _ := name_take(js.to_string(vm, args[2]) or_return, &called, true)
		if priority != "" && priority != "important" {
			return js.UNDEFINED, true
		}
		important = priority != ""
	}
	buffer: [256]u8
	name, fits := name_take(s, &buffer, false)
	if !fits {
		return js.UNDEFINED, true
	}
	return js.UNDEFINED, style_change(d, h, name, value, important)
}

// Gives back what it was.
@(private)
style_remove :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	result = style_ask(vm, this, args, false) or_return
	d, h := this_record(vm, this, .Style) or_return
	buffer: [256]u8
	name, fits := name_take(arg_string(vm, args, 0) or_return, &buffer, false)
	return result, !fits || style_change(d, h, name, js.NULL, false)
}

// -- `CSS` -- https://drafts.csswg.org/cssom/#namespacedef-css

@(private)
CSS_METHODS := [?]js.Method{{"escape", css_escape, 1}, {"supports", css_supports, 1}}

@(private = "file")
css_supports :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d := of(vm)
	first := arg_string(vm, args, 0) or_return
	taken := 0
	if len(args) == 1 {
		text := text_take(d, first, &taken) or_return
		spend(d, 1 + 8 * min(len(text), css.CONDITION_MOST)) // brackets within each other are read again
		return js.bool_value(css.supports(&d.view.c, text)), true
	}
	second := arg_string(vm, args, 1) or_return
	buffer: [256]u8
	name, fits := name_take(first, &buffer, false)
	text := text_take(d, second, &taken) or_return
	spend(d, 1 + min(len(text), css.BLOCK_BYTES_MOST))
	return js.bool_value(fits && css.supports_value(&d.view.c, name, text)), true
}

// https://drafts.csswg.org/cssom/#serialize-an-identifier
@(private = "file")
css_escape :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d := of(vm)
	s := arg_string(vm, args, 0) or_return
	taken := 0
	size := 4 * max(js.string_bytes(s), int(s.length)) + 4 // string_bytes is 0 for one that needs no copy
	into := bytes_take(d, size, &taken) or_return
	text := text_take(d, s, &taken) or_return
	js.burn(vm, 1 + size / 16) or_return
	count := 0
	for i in 0 ..< len(text) {
		c := text[i]
		switch {
		case c == 0: count += copy(into[count:], "\uFFFD")
		case c < 0x20 || c == 0x7F || html.is_digit(c) && (i == 0 || i == 1 && text[0] == '-'):
			into[count] = '\\'
			count += 1
			if c >= 16 {
				into[count] = '0' + c >> 4
				count += 1
			}
			digits := "0123456789abcdef"
			into[count], into[count + 1] = digits[c & 15], ' '
			count += 2
		case c == '-' && len(text) == 1 || c < 0x80 && !html.is_letter(c) && !html.is_digit(c) && c != '-' && c != '_':
			into[count], into[count + 1] = '\\', c
			count += 2
		case:
			into[count] = c
			count += 1
		}
	}
	return text_value(vm, string(into[:count]))
}
