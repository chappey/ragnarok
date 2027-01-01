package dom

import "lib:web/css"
import "lib:web/html"
import "lib:web/js"
import "lib:web/page"

/*
What the controls of forms hold, which one has the keyboard, and what comes of a click. The program keeps all of that, as the
user changes it too: `Hooks.sends` says what a control holds, and `Hooks.act` changes it.
https://html.spec.whatwg.org/multipage/input.html https://html.spec.whatwg.org/multipage/interaction.html#focus-management-apis
Left out: files, numbers and dates as such, and more than one choice of a <select>.
*/

Act :: enum u8 {
	Text, // it holds `text`
	On, // a checkbox, or a radio button, which turns the others of its group off
	Off,
	Choice, // `other` is the <option>, or 0 for none
	Caret, // the bytes from `from` to `to` are picked, if it has the keyboard
	Focus, // it has the keyboard, or with the node 0 none has
	Press, // what a click does here, once the script is over
	Send, // a form, or that of this button by it, then too. The page was asked
	Reset, // a form
	Report, // it says `text` to the user, as what this holds is not right
}

Action :: struct {
	act:      Act,
	text:     string,
	other:    Id,
	from, to: int,
}

@(private)
act :: proc "contextless" (d: ^Dom, id: Id, a: Action) {
	if d.hooks.act != nil {
		d.hooks.act(d.hooks.user_ptr, id, a)
	}
}

// What it holds, which can be the next change of anything away. `is_on` is for those that can be.
@(private)
holds :: proc "contextless" (d: ^Dom, id: Id) -> (text: string, is_on: bool) {
	if html.control_of(doc(d), id) == .Custom {
		return field_sends(d, id)
	}
	if d.hooks.sends != nil {
		return d.hooks.sends(d.hooks.user_ptr, id)
	}
	_, is_on = attr_of(d, id, "checked")
	if t := typed_find(d, id); t != nil && t.items[T_ON] != js.UNDEFINED {
		is_on = t.items[T_ON] == js.TRUE
	}
	has: bool
	if text, has = typed_text(d, id); has {
		return
	}
	if html.control_of(doc(d), id) != .Area {
		text, _ = attr_of(d, id, "value")
	} else if v, ok := text_in(d, id, only_own = true); ok { // https://html.spec.whatwg.org/multipage/form-elements.html#the-textarea-element
		text, _ = js.string_utf8(&d.vm, js.as_string(v))
	}
	return
}

// The same as a form sends it, for `html.form_encode`
@(private)
sends :: proc "contextless" (user_ptr: rawptr, id: Id) -> (value: string, ok: bool) {
	d := (^Dom)(user_ptr)
	value, ok = holds(d, id)
	kind := html.control_of(doc(d), id)
	return value, ok || d.hooks.sends == nil && kind != .Checkbox && kind != .Radio
}

/*
What scripts have done to a control if there is no program that keeps them: its text, in UTF-8 or UNDEFINED if they have set none,
the bytes that are picked, and from which end. Only controls with a text of any kind have this. A number, a date or a color has to be one,
and nobody checks that here, so those hold what their attribute says. The last one is whether a checkbox or radio button is on, or
UNDEFINED as long as its attribute says so.
*/
@(private = "file")
T_TEXT, T_FROM, T_TO, T_WAY, T_ON :: 0, 1, 2, 3, 4

// What is picked in a control: bytes of its text, and the end that moves if the user goes on
@(private = "file")
Picked :: struct {
	from, to: int,
	way:      Way,
}

// https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#selection-direction
@(private = "file")
Way :: enum i32 {
	None,
	Forward,
	Backward,
}

@(private = "file", rodata)
WAY_NAMES := [Way]string{.None = "none", .Forward = "forward", .Backward = "backward"}

@(private = "file")
typed_find :: proc "contextless" (d: ^Dom, id: Id) -> ^js.Array {
	h := d.wrappers[id]
	if h == nil || d.typed == js.UNDEFINED {
		return nil
	}
	v := js.hidden_get(h, d.typed)
	return (^js.Array)(js.as_object(v)) if js.is_object(v) else nil
}

@(private = "file")
typed_text :: proc "contextless" (d: ^Dom, id: Id) -> (text: string, has: bool) {
	if t := typed_find(d, id); t != nil && t.items[T_TEXT] != js.UNDEFINED {
		b := (^js.Buffer)(js.as_object(t.items[T_TEXT]))
		return string(b.bytes[:b.length]), true
	}
	return
}

@(private = "file")
typed_put :: proc "contextless" (d: ^Dom, id: Id, text: Value, p: Picked) -> bool {
	vm := &d.vm
	if d.typed == js.UNDEFINED {
		d.typed = js.hidden_name(vm) or_return
	}
	element := js.keep(vm, wrap(d, id) or_return)
	before := typed_find(d, id)
	is_on := before.items[T_ON] if before != nil else js.UNDEFINED
	list := js.array_of(vm, text, js.int_value(i32(p.from)), js.int_value(i32(p.to)), js.int_value(i32(p.way)), is_on)
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	h, _ := js.as_host(element)
	return js.hidden_set(vm, h, d.typed, js.object_value(list))
}

// Switches a checkbox or a radio button on or off, which turns off the one of its group that was on.
// https://html.spec.whatwg.org/multipage/input.html#concept-fe-checked
@(private = "file")
check_set :: proc "contextless" (d: ^Dom, id: Id, is_on: bool) -> bool {
	note :: proc "contextless" (d: ^Dom, id: Id, is_on: bool) -> bool {
		if typed_find(d, id) == nil {
			typed_put(d, id, js.UNDEFINED, {}) or_return
		}
		typed_find(d, id).items[T_ON] = js.bool_value(is_on)
		page.value_changed(d.view, id)
		return true
	}
	if d.hooks.act != nil {
		act(d, id, {act = .On if is_on else .Off})
		return true
	}
	kind := html.control_of(doc(d), id)
	if kind != .Checkbox && kind != .Radio {
		return true
	}
	if is_on && kind == .Radio {
		spend(d, doc(d).node_count)
		if other := html.radio_on(doc(d), id, sends, d); other != 0 {
			note(d, other, false) or_return
		}
	}
	return note(d, id, is_on)
}

// Whether a control takes any text. https://html.spec.whatwg.org/multipage/input.html#states-of-the-type-attribute
@(private = "file")
takes_text :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	#partial switch html.control_of(doc(d), id) {
	case .Password, .Area: return true
	case .Text:
		type, _ := attr_of(d, id, "type")
		for other in ([?]string{"number", "range", "date", "month", "week", "time", "datetime-local", "color"}) {
			if html.same(type, other) {
				return false
			}
		}
		return true
	}
	return false
}

// https://html.spec.whatwg.org/multipage/input.html#value-sanitization-algorithm, and for a <textarea> its lines as a script reads them
@(private = "file")
typed_set :: proc "contextless" (d: ^Dom, id: Id, text: string) -> bool {
	if !takes_text(d, id) {
		return true
	}
	text := text
	type, _ := attr_of(d, id, "type")
	if doc(d).nodes[id].tag == .Input && (html.same(type, "url") || html.same(type, "email")) {
		for text != "" && html.is_space(text[0]) {
			text = text[1:]
		}
		for text != "" && html.is_space(text[len(text) - 1]) {
			text = text[:len(text) - 1]
		}
	}
	b := js.vm_new_buffer(&d.vm, len(text)) or_return
	js.keep(&d.vm, js.object_value(b))
	is_area := doc(d).nodes[id].tag == .Textarea
	count := 0
	for i in 0 ..< len(text) {
		c := text[i]
		if c == '\r' || c == '\n' {
			if !is_area || c == '\n' && i > 0 && text[i - 1] == '\r' {
				continue
			}
			c = '\n'
		}
		b.bytes[count] = c
		count += 1
	}
	b.length = type_of(b.length)(count)
	picked := Picked{from = count, to = count}
	if before, _ := holds(d, id); before == string(b.bytes[:count]) { // Only another text moves what is picked.
		picked = picked_in(d, id, before)
	}
	return typed_put(d, id, js.object_value(b), picked)
}

// What is picked in a control that holds `text`. (Limit: a program does not say which way.)
@(private = "file")
picked_in :: proc "contextless" (d: ^Dom, id: Id, text: string) -> (p: Picked) {
	if d.hooks.caret != nil {
		has: bool
		if p.from, p.to, has = d.hooks.caret(d.hooks.user_ptr, id); !has {
			p.from, p.to = len(text), len(text)
		}
	} else if t := typed_find(d, id); t != nil {
		p = {int(js.as_int(t.items[T_FROM])), int(js.as_int(t.items[T_TO])), Way(js.as_int(t.items[T_WAY]))}
	}
	p.to = clamp(p.to, 0, len(text))
	p.from = clamp(p.from, 0, p.to)
	return
}

// Picks something, and says so once the script is over if it is not what was picked `before`.
// https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#set-the-selection-range
@(private = "file")
picked_set :: proc "contextless" (d: ^Dom, id: Id, before, p: Picked) -> bool {
	if d.hooks.act != nil {
		act(d, id, {act = .Caret, from = p.from, to = p.to})
	} else {
		t := typed_find(d, id)
		typed_put(d, id, t.items[T_TEXT] if t != nil else js.UNDEFINED, p) or_return
	}
	if text, _ := holds(d, id); picked_in(d, id, text) == before {
		return true
	}
	tell :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		target, _ := js.as_host(args[0])
		type := text_value(vm, "select") or_return
		e := event_make(d, .Event, type, {.Ready, .Trusted, .Bubbles}) or_return
		_ = dispatch(d, target, e) or_return
		return js.UNDEFINED, true
	}
	return later_once(d, id, tell)
}

// A control has become another one. https://html.spec.whatwg.org/multipage/input.html#input-type-change
@(private)
typed_note :: proc "contextless" (d: ^Dom, id: Id) {
	text, has := typed_text(d, id)
	if !has && typed_find(d, id) == nil {
		return
	}
	if takes_text(d, id) {
		if has {
			typed_set(d, id, text)
		}
		return
	}
	t := typed_find(d, id)
	js.keep(&d.vm, t.items[T_TEXT]) // where `text` is
	t.items[T_TEXT], t.items[T_FROM], t.items[T_TO], t.items[T_WAY] = js.UNDEFINED, js.int_value(0), js.int_value(0), js.int_value(0)
	#partial switch html.control_of(doc(d), id) {
	case .Text, .File:
	case: // These hold nothing but their attribute.
		if text != "" {
			if v, ok := text_value(&d.vm, text); ok {
				js.keep(&d.vm, v)
				attr_from(d, id, "value", v)
			}
		}
	}
}

// The controls of a form hold again what their attributes say.
@(private = "file")
typed_reset :: proc "contextless" (d: ^Dom, form: Id) {
	if d.typed == js.UNDEFINED {
		return
	}
	for h, i in d.wrappers[:doc(d).node_count] {
		spend(d, 1)
		if h == nil || typed_find(d, Id(i)) == nil {
			continue
		}
		spend(d, doc(d).node_count)
		if html.form_of(doc(d), Id(i)) == form {
			t := typed_find(d, Id(i))
			t.items[T_TEXT], t.items[T_ON] = js.UNDEFINED, js.UNDEFINED
		}
	}
}

// -- Input and textarea --

@(private)
Control_Get :: enum i32 {
	Value, Checked, Start, End, Way, Form, Labels, Label_Control, Label_Form, Type, Select_Value, Select_Index, Select_Length, Option_Value, Option_Selected, Option_Index, Option_Label,
}

@(private)
control_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Control_Get(js.as_int(vm.callee.data[0]))
	d, id := this_element(vm, this) or_return
	switch what {
	case .Value:
		text, _ := holds(d, id)
		if html.control_of(doc(d), id) == .File && text != "" { // https://html.spec.whatwg.org/multipage/input.html#fakepath-srsly
			prefix := text_value(vm, "C:\\fakepath\\") or_return
			name := text_value(vm, text) or_return
			s := js.string_join(vm, js.as_string(prefix), js.as_string(name))
			return js.string_value(s), s != nil
		}
		return text_value(vm, text)
	case .Checked: return js.bool_value(is_checked(d, id)), true
	case .Start, .End, .Way:
		if !has_caret(d, id) {
			return js.NULL, true
		}
		text, _ := holds(d, id)
		p := picked_in(d, id, text)
		if what == .Way {
			return text_value(vm, WAY_NAMES[p.way])
		}
		return js.int_value(i32(units_in(text[:p.from if what == .Start else p.to]))), true
	case .Form:
		spend(d, doc(d).node_count)
		form := html.form_of(doc(d), id)
		return wrap(d, form)
	case .Labels:
		if html.control_of(doc(d), id) == .Hidden {
			return js.NULL, true
		}
		return list_of(d, this, .Labels)
	case .Label_Control: return wrap(d, labeled(d, id))
	case .Label_Form: // https://html.spec.whatwg.org/multipage/forms.html#dom-label-form
		control := labeled(d, id)
		if control == 0 || html.control_of(doc(d), control) == .None {
			return js.NULL, true
		}
		spend(d, doc(d).node_count)
		return wrap(d, html.form_of(doc(d), control))
	case .Type:          return text_value(vm, "textarea" if doc(d).nodes[id].tag == .Textarea else "select-multiple" if has_attr(d, id, "multiple") else "select-one")
	case .Select_Value:
		if option := choice_of(d, id); option != 0 {
			return option_value(d, option)
		}
		return text_value(vm, "")
	case .Select_Index:  return js.int_value(i32(option_index(d, id, choice_of(d, id)))), true
	case .Select_Length:
		count := 0
		for at := option_next(d, id, 0); at != 0; at = option_next(d, id, at) {
			count += 1
		}
		return js.int_value(i32(count)), true
	case .Option_Value: return option_value(d, id)
	case .Option_Label: // https://html.spec.whatwg.org/multipage/form-elements.html#dom-option-label
		if label, _ := attr_of(d, id, "label"); label != "" {
			return text_value(vm, label)
		}
		return option_text(d, id)
	case .Option_Selected:
		list := select_of(d, id)
		return js.bool_value(choice_of(d, list) == id if list != 0 else has_attr(d, id, "selected")), true
	case .Option_Index:
		list := select_of(d, id)
		return js.int_value(i32(max(option_index(d, list, id), 0) if list != 0 else 0)), true
	}
	return
}

@(private)
control_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Control_Get(js.as_int(vm.callee.data[0]))
	d, id := this_element(vm, this) or_return
	v := js.arg(args, 0)
	#partial switch what {
	case .Value:
		kind := html.control_of(doc(d), id)
		#partial switch kind {
		case .Text, .Password, .Area:
			s := text_or_empty(vm, v) or_return
			js.keep(vm, js.string_value(s))
			text := js.string_utf8(vm, s) or_return
			if d.hooks.act == nil {
				return js.UNDEFINED, typed_set(d, id, text)
			}
			act(d, id, {act = .Text, text = text})
		case .File:
			if s := js.to_string(vm, v) or_return; s.length > 0 {
				return js.UNDEFINED, throw_dom(d, .Invalid_State, "A script cannot choose a file")
			}
			act(d, id, {act = .Text})
		case:
			s := text_or_empty(vm, v) or_return
			return js.UNDEFINED, attr_from(d, id, "value", js.string_value(s))
		}
	case .Checked: return js.UNDEFINED, check_set(d, id, js.to_boolean(v))
	case .Start, .End, .Way:
		at: i32
		way: Way
		if what == .Way {
			way = way_in(vm, v) or_return
		} else {
			at = js.to_int32(vm, v) or_return
		}
		caret_check(d, id) or_return
		text, _ := holds(d, id)
		before := picked_in(d, id, text)
		p := before
		#partial switch place := byte_of(text, int(u32(at))); what {
		case .Start: p.from, p.to = place, max(place, p.to)
		case .End:   p.from, p.to = min(place, p.from), place
		case .Way:   p.way = way
		}
		return js.UNDEFINED, picked_set(d, id, before, p)
	case .Select_Value:
		wanted := js.to_string(vm, v) or_return
		js.keep(vm, js.string_value(wanted))
		temps := vm.temps_count
		found := Id(0)
		for at := option_next(d, id, 0); at != 0 && found == 0; at = option_next(d, id, at) {
			js.burn(vm, 1) or_return
			one := option_value(d, at) or_return
			if js.string_equal(vm, js.as_string(one), wanted) {
				found = at
			}
			vm.temps_count = temps
		}
		act(d, id, {act = .Choice, other = found})
	case .Select_Index:
		number := js.to_int32(vm, v) or_return
		at := option_next(d, id, 0) if number >= 0 else 0
		for ; at != 0 && number > 0; number -= 1 {
			at = option_next(d, id, at)
		}
		act(d, id, {act = .Choice, other = at})
	case .Option_Value: return js.UNDEFINED, attr_from(d, id, "value", v)
	case .Option_Label: return js.UNDEFINED, attr_from(d, id, "label", v)
	case .Option_Selected:
		list := select_of(d, id)
		is_on := js.to_boolean(v)
		if list != 0 && (is_on || choice_of(d, list) == id) {
			act(d, list, {act = .Choice, other = id if is_on else 0})
		}
	}
	return js.UNDEFINED, true
}

// null is no text, as for the values of controls
@(private)
text_or_empty :: proc "contextless" (vm: ^VM, v: Value) -> (s: ^js.String, ok: bool) {
	if v == js.NULL {
		return js.as_string(vm.names[.Empty]), true
	}
	s = js.to_string(vm, v) or_return
	js.keep(vm, js.string_value(s))
	return s, true
}

@(private)
has_attr :: proc "contextless" (d: ^Dom, id: Id, name: string) -> bool {
	_, has := attr_of(d, id, name)
	return has
}

@(private)
is_checked :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	#partial switch html.control_of(doc(d), id) {
	case .Checkbox, .Radio:
		_, is_on := holds(d, id)
		return is_on
	}
	return has_attr(d, id, "checked")
}

// Whether scripts may know what is picked in it. https://html.spec.whatwg.org/multipage/input.html#do-not-apply
@(private = "file")
has_caret :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	type, _ := attr_of(d, id, "type")
	return takes_text(d, id) && (doc(d).nodes[id].tag == .Textarea || !html.same(type, "email"))
}

@(private = "file")
caret_check :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	return has_caret(d, id) || throw_dom(d, .Invalid_State, "Nothing can be picked in this control")
}

@(private = "file")
way_in :: proc "contextless" (vm: ^VM, v: Value) -> (way: Way, ok: bool) {
	s := js.to_string(vm, v) or_return
	buffer: [32]u8
	if js.string_bytes(s) <= len(buffer) {
		text := js.string_text(s, buffer[:])
		way = .Forward if text == "forward" else .Backward if text == "backward" else .None
	}
	return way, true
}

// The byte at which that many units of UTF-16 end
@(private)
byte_of :: proc "contextless" (text: string, units: int) -> int {
	left := units
	for c, i in transmute([]u8)text {
		if c & 0xC0 != 0x80 {
			if left <= 0 {
				return i
			}
			left -= 2 if c >= 0xF0 else 1
		}
	}
	return len(text)
}

@(private)
control_select :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	if !takes_text(d, id) {
		return js.UNDEFINED, true
	}
	text, _ := holds(d, id)
	return js.UNDEFINED, picked_set(d, id, picked_in(d, id, text), {to = len(text)})
}

@(private)
control_select_range :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	from := js.to_int32(vm, js.arg(args, 0)) or_return
	to := js.to_int32(vm, js.arg(args, 1)) or_return
	way: Way
	if v := js.arg(args, 2); v != js.UNDEFINED {
		way = way_in(vm, v) or_return
	}
	caret_check(d, id) or_return
	text, _ := holds(d, id)
	end := byte_of(text, int(u32(to)))
	return js.UNDEFINED, picked_set(d, id, picked_in(d, id, text), {min(byte_of(text, int(u32(from))), end), end, way})
}

// Puts a text in place of what is picked, or of a part: `setRangeText(text, start, end, mode)`.
// https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#dom-textarea/input-setrangetext
@(private)
control_set_range :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, id := this_element(vm, this) or_return
	s := js.to_string(vm, args[0]) or_return
	js.keep(vm, js.string_value(s))
	Mode :: enum {
		Preserve,
		Select,
		Start,
		End,
	}
	mode: Mode
	places: [2]i32
	if len(args) > 1 {
		need(vm, args, 3) or_return
		places = {js.to_int32(vm, args[1]) or_return, js.to_int32(vm, args[2]) or_return}
		if v := js.arg(args, 3); v != js.UNDEFINED {
			called := js.to_string(vm, v) or_return
			buffer: [32]u8
			switch js.string_text(called, buffer[:]) if js.string_bytes(called) <= len(buffer) else "" {
			case "preserve":
			case "select": mode = .Select
			case "start":  mode = .Start
			case "end":    mode = .End
			case:          return js.UNDEFINED, js.throw_type(vm, "Argument 4 is none of select, start, end and preserve")
			}
		}
	}
	caret_check(d, id) or_return
	new := js.string_utf8(vm, s) or_return
	text, _ := holds(d, id)
	before := picked_in(d, id, text)
	from, to := before.from, before.to
	if len(args) > 1 {
		if u32(places[0]) > u32(places[1]) {
			return js.UNDEFINED, throw_dom(d, .Index_Size, "The start is behind the end")
		}
		from, to = byte_of(text, int(u32(places[0]))), byte_of(text, int(u32(places[1])))
	}
	b := js.vm_new_buffer(vm, len(text) - (to - from) + len(new)) or_return
	js.keep(vm, js.object_value(b))
	bytes := b.bytes[:b.length]
	copy(bytes, text[:from])
	copy(bytes[from:], new)
	copy(bytes[from + len(new):], text[to:])
	whole := string(bytes)
	if d.hooks.act != nil {
		act(d, id, {act = .Text, text = whole})
	} else {
		typed_set(d, id, whole) or_return
	}
	end := from + len(new)
	p: Picked
	switch mode {
	case .Select: p = {from = from, to = end}
	case .Start:  p = {from = from, to = from}
	case .End:    p = {from = end, to = end}
	case .Preserve: // what was picked, as far as it is still there
		p.from = before.from + end - to if before.from > to else min(before.from, from)
		p.to = before.to + end - to if before.to > to else end if before.to > from else before.to
	}
	return js.UNDEFINED, picked_set(d, id, before, p)
}

// -- Select and option --

@(private)
option_next :: proc "contextless" (d: ^Dom, list, at: Id) -> Id {
	at := at if at != 0 else list
	for {
		spend(d, 1)
		at = html.following(doc(d), at, list)
		if at == 0 || doc(d).nodes[at].tag == .Option && doc(d).nodes[at].space == .None {
			return at
		}
	}
}

@(private)
option_index :: proc "contextless" (d: ^Dom, list, option: Id) -> int {
	i := 0
	for at := option_next(d, list, 0); at != 0; at = option_next(d, list, at) {
		if at == option {
			return i
		}
		i += 1
	}
	return -1
}

@(private)
select_of :: proc "contextless" (d: ^Dom, option: Id) -> Id {
	for up := doc(d).nodes[option].parent; up != 0; up = doc(d).nodes[up].parent {
		if doc(d).nodes[up].tag == .Select {
			return up
		}
	}
	return 0
}

@(private)
choice_of :: proc "contextless" (d: ^Dom, list: Id) -> Id {
	spend(d, 16)
	return d.hooks.choice(d.hooks.user_ptr, list) if d.hooks.choice != nil else option_next(d, list, 0)
}

@(private)
option_value :: proc "contextless" (d: ^Dom, id: Id) -> (v: Value, ok: bool) {
	if value, has := attr_of(d, id, "value"); has {
		return text_value(&d.vm, value)
	}
	return option_text(d, id)
}

// Its words with one blank between them. https://html.spec.whatwg.org/multipage/form-elements.html#dom-option-text
@(private)
option_text :: proc "contextless" (d: ^Dom, id: Id) -> (v: Value, ok: bool) {
	whole := text_in(d, id) or_return
	js.keep(&d.vm, whole)
	text := js.string_utf8(&d.vm, js.as_string(whole)) or_return
	rest := text
	all := js.as_string(d.vm.names[.Empty])
	for word in word_next(&rest) {
		if len(word) == len(text) {
			return whole, true
		}
		if all.length > 0 {
			blank := text_value(&d.vm, " ") or_return
			all = js.string_join(&d.vm, all, js.as_string(blank))
			(all != nil) or_return
			js.keep(&d.vm, js.string_value(all))
		}
		part := text_value(&d.vm, word) or_return
		all = js.string_join(&d.vm, all, js.as_string(part))
		(all != nil) or_return
		js.keep(&d.vm, js.string_value(all))
	}
	return js.string_value(all), true
}

@(private)
option_get_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	return option_text(d, id)
}

// -- Meter and progress --

@(private)
Gauge_Get :: enum i32 {
	Value, Min, Max, Low, High, Optimum, Position,
}

@(private, rodata)
GAUGE_ATTRS := [Gauge_Get]string{.Value = "value", .Min = "min", .Max = "max", .Low = "low", .High = "high", .Optimum = "optimum", .Position = ""}

// https://html.spec.whatwg.org/multipage/form-elements.html#the-meter-element
@(private)
meter_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Gauge_Get(js.as_int(vm.callee.data[0]))
	d, id := this_element(vm, this) or_return
	least := double_of(d, id, "min", 0)
	most := max(double_of(d, id, "max", 1), least)
	number: f64
	switch what {
	case .Min: number = least
	case .Max: number = most
	case .Value, .Position: number = clamp(double_of(d, id, "value", 0), least, most)
	case .Low, .High:
		number = clamp(double_of(d, id, "low", least), least, most)
		if what == .High {
			number = clamp(double_of(d, id, "high", most), number, most)
		}
	case .Optimum: number = clamp(double_of(d, id, "optimum", least + (most - least) / 2), least, most)
	}
	return js.number_value(number), true
}

// https://html.spec.whatwg.org/multipage/form-elements.html#the-progress-element
@(private)
progress_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Gauge_Get(js.as_int(vm.callee.data[0]))
	d, id := this_element(vm, this) or_return
	most := double_of(d, id, "max", 1)
	most = most if most > 0 else 1
	if what == .Max {
		return js.number_value(most), true
	}
	if what == .Position && !has_attr(d, id, "value") { // nobody knows how far it is
		return js.int_value(-1), true
	}
	number := clamp(double_of(d, id, "value", 0), 0, most)
	return js.number_value(number / most if what == .Position else number), true
}

@(private)
gauge_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Gauge_Get(js.as_int(vm.callee.data[0]))
	d, id := this_element(vm, this) or_return
	number := finite_in(vm, js.arg(args, 0)) or_return
	if what == .Max && doc(d).nodes[id].tag == .Progress && number <= 0 {
		return js.UNDEFINED, true
	}
	return js.UNDEFINED, attr_from(d, id, GAUGE_ATTRS[what], js.number_value(number))
}

// -- Forms and labels --

@(private)
form_submit :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	if !is_shown(d, id) { // https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#cannot-navigate
		return js.UNDEFINED, true
	}
	if !(form_into_frame(d, id, 0) or_return) {
		act(d, id, {act = .Send})
	}
	return js.UNDEFINED, true
}

@(private)
form_request_submit :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	by := Id(0)
	if v := js.arg(args, 0); !js.is_nullish(v) {
		by, ok = node_in(d, v)
		if !ok || html.control_of(doc(d), by) != .Submit && html.control_of(doc(d), by) != .Image {
			return js.UNDEFINED, js.throw_type(vm, "That button does not send a form")
		}
		if html.form_of(doc(d), by) != id {
			return js.UNDEFINED, throw_dom(d, .Not_Found, "The button is of another form")
		}
	}
	return js.UNDEFINED, form_ask_send(d, id, by)
}

/*
Sends a form for a script, by a button or 0, if what it holds is right and nobody cancels it. All of that is over when the script
goes on, but for the way to another page. One that is just being asked about is not sent a second time.
https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#form-submission-algorithm
*/
@(private = "file")
form_ask_send :: proc "contextless" (d: ^Dom, form, by: Id) -> bool {
	vm, doc := &d.vm, doc(d)
	for one := d.sending; one != nil; one = one.before {
		if one.id == form {
			return true
		}
	}
	if !is_shown(d, form) { // https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#cannot-navigate
		return true
	}
	own := Held{form, d.sending}
	d.sending = &own
	defer d.sending = own.before
	target := wrap(d, form) or_return
	button := wrap(d, by) or_return
	js.keep(vm, target)
	js.keep(vm, button)
	if !has_attr(d, form, "novalidate") && (by == 0 || !has_attr(d, by, "formnovalidate")) {
		if !(form_check(d, form, true) or_return) {
			return true
		}
	}
	type := text_value(vm, "submit") or_return
	e := event_make(d, .Submit_Event, type, {.Ready, .Trusted, .Bubbles, .Cancelable}) or_return
	field_put(e, .Submit_Event, "submitter", button)
	h, _ := js.as_host(target)
	if !(dispatch(d, h, e) or_return) || !is_shown(d, form) {
		return true
	}
	if !(form_into_frame(d, form, by) or_return) {
		act(d, by if by != 0 && html.form_of(doc, by) == form else form, {act = .Send})
	}
	return true
}

@(private)
form_reset :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	return js.UNDEFINED, form_ask_reset(d, id)
}

// https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#concept-form-reset
@(private = "file")
form_ask_reset :: proc "contextless" (d: ^Dom, form: Id) -> bool {
	target := wrap(d, form) or_return
	js.keep(&d.vm, target)
	h, _ := js.as_host(target)
	type := text_value(&d.vm, "reset") or_return
	e := event_make(d, .Event, type, {.Ready, .Trusted, .Bubbles, .Cancelable}) or_return
	if dispatch(d, h, e) or_return {
		act(d, form, {act = .Reset})
		typed_reset(d, form)
		fields_reset(d, form)
	}
	return true
}

@(private)
labeled :: proc "contextless" (d: ^Dom, label: Id) -> Id {
	doc := doc(d)
	if name, has := attr_of(d, label, "for"); has {
		spend(d, doc.node_count)
		return html.named(doc, name, label)
	}
	for at := html.following(doc, label, label); at != 0; at = html.following(doc, at, label) {
		spend(d, 1)
		if kind := html.control_of(doc, at); kind != .None && kind != .Hidden {
			return at
		}
	}
	return 0
}

// -- The keyboard --

// Whether nothing around an element, nor itself, is out of sight by its styles. That of a <canvas> counts as well, though only the
// canvas is seen. https://html.spec.whatwg.org/multipage/interaction.html#focusable-area
@(private = "file")
is_rendered :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	if d.hooks.look == nil {
		return true
	}
	if d.sheets_due || d.trees_due || !d.view.c.is_made {
		look_now(d)
	}
	spend(d, page.styles_refresh(d.view))
	for at := id; at != 0; at = html.flat_parent(doc(d), at) {
		spend(d, 1)
		if at == html.ROOT {
			return true
		}
		if s := page.style_of(d.view, at); s != nil && (s.word[.Display] == .None || at != id && skips_inside(d, s)) {
			return false
		}
	}
	return false // no slot shows it
}

// Whether nothing of what is in an element is shown, though it is itself. In a line, and for what a table is made of, the
// property says nothing. https://www.w3.org/TR/css-contain-2/#skips-its-contents
@(private = "file")
skips_inside :: proc "contextless" (d: ^Dom, s: ^css.Style) -> bool {
	#partial switch s.word[.Display] {
	case .Inline, .Contents, .Table, .Inline_Table, .Table_Row, .Table_Cell, .Table_Row_Group, .Table_Header_Group, .Table_Footer_Group:
		return false
	}
	return css.rare_of(&d.view.c, s).seen == .Hidden
}

// Whether a script can give the keyboard to it. https://html.spec.whatwg.org/multipage/interaction.html#focusable-area
@(private)
takes_focus :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	doc := doc(d)
	if !page.is_there(d.view, id) || page.is_inert(d.view, id) || !is_rendered(d, id) {
		return false
	}
	#partial switch html.control_of(doc, id) {
	case .None:
	case .Hidden: return false
	case .Custom:
		if html.is_disabled(doc, id) {
			return false
		}
	case: return !html.is_disabled(doc, id)
	}
	n := &doc.nodes[id]
	return has_attr(d, id, "tabindex") || has_attr(d, id, "contenteditable") || n.tag == .A && has_attr(d, id, "href") || n.tag == .Summary
}

// Whether a <label> gets the keyboard itself, and does not give it on to its control: with a number as its `tabindex`, if it is shown
// https://html.spec.whatwg.org/multipage/forms.html#the-label-element
@(private = "file")
label_keeps_focus :: proc "contextless" (d: ^Dom, label: Id) -> bool {
	value, _ := attr_of(d, label, "tabindex")
	if _, is_number := whole_read(value); !is_number {
		return has_attr(d, label, "contenteditable")
	}
	return is_rendered(d, label)
}

@(private)
element_focus :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	if n := &doc(d).nodes[id]; n.tag == .Label && n.space == .None && !label_keeps_focus(d, id) {
		id = labeled(d, id)
	}
	if id != 0 && takes_focus(d, id) {
		focus_move(d, id) or_return
	}
	return js.UNDEFINED, true
}

@(private)
element_blur :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	if page.focused(d.view) == id {
		focus_move(d, 0) or_return
	}
	return js.UNDEFINED, true
}

@(private)
focus_move :: proc "contextless" (d: ^Dom, to: Id) -> bool {
	from := page.focused(d.view)
	if from == to {
		return true
	}
	refs := [2]html.Ref{html.ref_of(doc(d), from) if from != 0 else {}, html.ref_of(doc(d), to) if to != 0 else {}}
	if d.hooks.act != nil {
		act(d, to, {act = .Focus})
	} else {
		page.point(d.view, to, .Focus)
	}
	for name in ([2]string{"blur", "focusout"}) {
		focus_tell(d, refs[0], refs[1], name) or_return
	}
	for name in ([2]string{"focus", "focusin"}) {
		if page.focused(d.view) == html.find(doc(d), refs[1]) { // or a script that heard of it has moved it on
			focus_tell(d, refs[1], refs[0], name) or_return
		}
	}
	return true
}

@(private)
focus_tell :: proc "contextless" (d: ^Dom, whom, other: html.Ref, name: string) -> bool {
	id, beside := html.find(doc(d), whom), html.find(doc(d), other)
	if id == 0 {
		return true
	}
	target := wrap(d, id) or_return
	js.keep(&d.vm, target)
	type := text_value(&d.vm, name) or_return
	js.keep(&d.vm, type)
	e := event_make(d, .Focus_Event, type, {.Ready, .Trusted, .Composed} + ({.Bubbles} if len(name) > 5 else {})) or_return
	js.keep(&d.vm, js.object_value(e))
	field_put(e, .Focus_Event, "relatedTarget", wrap(d, beside) or_return)
	h, _ := js.as_host(target)
	_ = dispatch(d, h, e) or_return
	return true
}

// The user has moved the keyboard to a node, or away from it if it does not `gain` it.
focus_send :: proc "contextless" (d: ^Dom, id: Id, gains: bool) {
	Move :: struct {
		whom:  html.Ref,
		gains: bool,
	}
	send :: proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		m := (^Move)(data)
		focus_tell(d, m.whom, {}, "focus" if m.gains else "blur") or_return
		return focus_tell(d, m.whom, {}, "focusin" if m.gains else "focusout")
	}
	if d.ended != .None {
		return
	}
	m := Move{html.ref_of(doc(d), id), gains}
	eval_look(d)
	as_native(d, send, rawptr(&m))
	jobs_run(d)
}

// -- Clicks by scripts --

// The element that a click on `id` is for, or 0. https://dom.spec.whatwg.org/#eventtarget-activation-behavior
@(private)
acts_for :: proc "contextless" (d: ^Dom, id: Id) -> Id {
	for at := id; at != 0; at = event_above(d, at, 0, true) {
		n := &doc(d).nodes[at]
		if n.kind == .Element && n.space == .Svg && n.tag == .A && has_attr(d, at, "href") {
			return at
		}
		if n.kind != .Element || n.space != .None {
			continue
		}
		if kind := html.control_of(doc(d), at); kind != .None && kind != .Hidden && kind != .Custom {
			return at
		}
		#partial switch n.tag {
		case .A:
			if has_attr(d, at, "href") {
				return at
			}
		case .Label: return at
		case .Summary:
			if details_of(d, at) != 0 {
				return at
			}
		}
	}
	return 0
}

/*
Dispatches a click that a script makes, with what follows. A checkbox has its new state while the listeners run, and gets the
old one back if one of them cancels it; frameworks look at it there. A form is asked and a <details> opens at once. All else waits
until the script is over.
*/
@(private)
click :: proc "contextless" (d: ^Dom, target: ^js.Host, id: Id, e: ^js.Host) -> (is_fine: bool, ok: bool) {
	doc := doc(d)
	which := acts_for(d, id)
	kind := html.control_of(doc, which) if which != 0 else .None
	if which != 0 && doc.nodes[which].tag == .A {
		link := html.ref_of(doc, which)
		is_fine = dispatch(d, target, e) or_return
		if which = html.find(doc, link); is_fine && which != 0 && !(link_into_frame(d, which) or_return) && doc.nodes[which].space == .None {
			act(d, which, {act = .Press})
		}
		return is_fine, true
	}
	if which == 0 || kind != .None && html.is_disabled(doc, which) {
		return dispatch(d, target, e)
	}
	js.keep(&d.vm, wrap(d, which) or_return)
	whose := html.ref_of(doc, which)
	if kind == .None {
		inner := html.ref_of(doc, id)
		is_fine = dispatch(d, target, e) or_return
		if which = html.find(doc, whose); !is_fine || which == 0 {
			return is_fine, true
		}
		if doc.nodes[which].tag == .Label {
			return true, label_click(d, which, html.find(doc, inner))
		}
		details := details_of(d, which)
		return true, details == 0 || details_turn(d, details)
	}
	before: html.Ref // the radio button that was on
	was := false
	has_state := kind == .Checkbox || kind == .Radio
	if has_state {
		was = is_checked(d, which)
		if kind == .Radio {
			spend(d, doc.node_count)
			if other := html.radio_on(doc, which, sends, d); other != 0 {
				before = html.ref_of(doc, other)
			}
		}
		check_set(d, which, !(kind == .Checkbox && was)) or_return
	}
	is_fine = dispatch(d, target, e) or_return
	which = html.find(doc, whose)
	if which == 0 {
		return is_fine, true
	}
	from, _ := node_in(d, js.object_value(target))
	if !is_fine {
		if has_state {
			check_set(d, which, was) or_return
			if other := html.find(doc, before); other != 0 {
				check_set(d, other, true) or_return
			}
		}
		return false, true
	}
	// What follows is up to what it is by now, as a listener can have made it another one.
	#partial switch now := html.control_of(doc, which); now {
	case .Submit, .Image, .Reset:
		spend(d, doc.node_count)
		form := html.form_of(doc, which)
		if html.is_disabled(doc, which) {
			return true, true
		}
		if form == 0 {
			return true, button_act(d, which, from)
		}
		return true, form_ask_reset(d, form) if now == .Reset else form_ask_send(d, form, which)
	case .Checkbox, .Radio:
		if now != kind {
			return true, true
		}
	case .Button: return true, button_act(d, which, from)
	case:
		act(d, which, {act = .Press})
		return true, true
	}
	if page.is_there(d.view, which) && !(kind == .Radio && was) {
		for name in ([2]string{"input", "change"}) {
			at := html.find(doc, whose)
			if at == 0 {
				break
			}
			v := wrap(d, at) or_return
			js.keep(&d.vm, v)
			h, _ := js.as_host(v)
			type := text_value(&d.vm, name) or_return
			told := event_make(d, .Event, type, {.Ready, .Trusted, .Bubbles}) or_return
			_ = dispatch(d, h, told) or_return
		}
	}
	return true, true
}

// An element is clicked by a script, or by its <label>.
@(private)
click_make :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	v := wrap(d, id) or_return
	js.keep(&d.vm, v)
	h, _ := js.as_host(v)
	type := text_value(&d.vm, "click") or_return
	e := event_make(d, .Mouse_Event, type, {.Ready, .Bubbles, .Cancelable, .Composed}) or_return
	_ = click(d, h, id, e) or_return
	return true
}

// https://html.spec.whatwg.org/multipage/dom.html#interactive-content
@(private = "file")
is_interactive :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	n := &doc(d).nodes[id]
	if n.kind != .Element || n.space != .None {
		return false
	}
	#partial switch n.tag {
	case .A:             return has_attr(d, id, "href")
	case .Audio, .Video: return has_attr(d, id, "controls")
	case .Img:           return has_attr(d, id, "usemap")
	case .Input:         return html.control_of(doc(d), id) != .Hidden
	case .Button, .Details, .Embed, .Iframe, .Label, .Select, .Textarea: return true
	}
	return false
}

// Gives a click on a <label> on to its control, unless that or something else in it takes clicks for itself: `inner` is what was
// clicked, or 0 if that is gone.
// https://html.spec.whatwg.org/multipage/forms.html#the-label-element
@(private = "file")
label_click :: proc "contextless" (d: ^Dom, label, inner: Id) -> bool {
	doc := doc(d)
	control := labeled(d, label)
	if control == 0 {
		return true
	}
	for at := inner; at != 0 && at != label; at = event_above(d, at, 0, true) {
		spend(d, 1)
		if at == control || is_interactive(d, at) {
			return true
		}
	}
	if kind := html.control_of(doc, control); kind == .None || kind == .Hidden || html.is_disabled(doc, control) {
		return true
	}
	return click_make(d, control)
}
