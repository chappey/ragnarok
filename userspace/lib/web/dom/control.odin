package dom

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
	Send, // a form, then too, without asking the page
	Ask_Send, // the same as by its button `other`, if that is not 0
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
	has: bool
	if text, has = typed_text(d, id); !has {
		text, _ = attr_of(d, id, "value")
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
and the bytes that are picked. Only controls with a text of any kind have this. A number, a date or a color has to be one,
and nobody checks that here, so those hold what their attribute says.
*/
@(private = "file")
T_TEXT, T_FROM, T_TO :: 0, 1, 2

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
typed_put :: proc "contextless" (d: ^Dom, id: Id, text: Value, from, to: int) -> bool {
	vm := &d.vm
	if d.typed == js.UNDEFINED {
		d.typed = js.hidden_name(vm) or_return
	}
	element := js.keep(vm, wrap(d, id) or_return)
	list := js.array_of(vm, text, js.int_value(i32(from)), js.int_value(i32(to)))
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	h, _ := js.as_host(element)
	return js.hidden_set(vm, h, d.typed, js.object_value(list))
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
	return typed_put(d, id, js.object_value(b), count, count)
}

// The bytes that are picked in a control, or its end
@(private = "file")
caret_of :: proc "contextless" (d: ^Dom, id: Id, text: string) -> (from, to: int) {
	from, to = len(text), len(text)
	if d.hooks.caret != nil {
		if a, b, has := d.hooks.caret(d.hooks.user_ptr, id); has {
			return a, b
		}
	} else if t := typed_find(d, id); t != nil {
		return int(js.as_int(t.items[T_FROM])), int(js.as_int(t.items[T_TO]))
	}
	return
}

@(private = "file")
caret_set :: proc "contextless" (d: ^Dom, id: Id, from, to: int) -> bool {
	if d.hooks.act != nil {
		act(d, id, {act = .Caret, from = from, to = to})
		return true
	}
	if !takes_text(d, id) {
		return true
	}
	t := typed_find(d, id)
	return typed_put(d, id, t.items[T_TEXT] if t != nil else js.UNDEFINED, from, to)
}

// A control has become another one. https://html.spec.whatwg.org/multipage/input.html#input-type-change
@(private)
typed_note :: proc "contextless" (d: ^Dom, id: Id) {
	text, has := typed_text(d, id)
	if !has && typed_find(d, id) == nil || takes_text(d, id) {
		return
	}
	js.hidden_set(&d.vm, d.wrappers[id], d.typed, js.UNDEFINED)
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
			js.hidden_set(&d.vm, h, d.typed, js.UNDEFINED)
		}
	}
}

// -- Input and textarea --

@(private)
Control_Get :: enum i32 {
	Value, Checked, Start, End, Form, Labels, Label_Control, Label_Form, Type, Select_Value, Select_Index, Select_Length, Option_Value, Option_Selected, Option_Index, Option_Label,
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
	case .Start, .End:
		if !has_caret(d, id) {
			return js.NULL, true
		}
		text, _ := holds(d, id)
		from, to := caret_of(d, id, text)
		return js.int_value(i32(units_in(text[:clamp(from if what == .Start else to, 0, len(text))]))), true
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
	case .Checked: act(d, id, {act = .On if js.to_boolean(v) else .Off})
	case .Start, .End:
		at := js.to_int32(vm, v) or_return
		text, _ := holds(d, id)
		from, to := caret_of(d, id, text)
		place := byte_of(text, int(at))
		if what == .Start {
			return js.UNDEFINED, caret_set(d, id, place, max(place, to))
		}
		return js.UNDEFINED, caret_set(d, id, min(place, from), place)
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

@(private)
has_caret :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	#partial switch html.control_of(doc(d), id) {
	case .Text, .Password, .Area: return true
	}
	return false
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
	text, _ := holds(d, id)
	return js.UNDEFINED, caret_set(d, id, 0, len(text))
}

@(private)
control_select_range :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	from := js.to_int32(vm, js.arg(args, 0)) or_return
	to := js.to_int32(vm, js.arg(args, 1)) or_return
	if !has_caret(d, id) {
		return js.UNDEFINED, throw_dom(d, .Invalid_State, "This control holds no text")
	}
	text, _ := holds(d, id)
	end := byte_of(text, int(to))
	return js.UNDEFINED, caret_set(d, id, min(byte_of(text, int(from)), end), end)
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
	act(d, id, {act = .Ask_Send, other = by})
	return js.UNDEFINED, true
}

@(private)
form_reset :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	h, _ := js.as_host(this)
	type := text_value(vm, "reset") or_return
	e := event_make(d, .Event, type, {.Ready, .Trusted, .Bubbles, .Cancelable}) or_return
	if dispatch(d, h, e) or_return {
		id, _ = node_in(d, this)
		act(d, id, {act = .Reset})
		typed_reset(d, id)
		fields_reset(d, id)
	}
	return js.UNDEFINED, true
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

// Whether a script can give the keyboard to it. https://html.spec.whatwg.org/multipage/interaction.html#focusable-area
@(private)
takes_focus :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	doc := doc(d)
	if !page.is_there(d.view, id) || page.is_inert(d.view, id) {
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

@(private)
element_focus :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	if takes_focus(d, id) {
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
	if from == to || d.hooks.act == nil {
		return true
	}
	refs := [2]html.Ref{html.ref_of(doc(d), from) if from != 0 else {}, html.ref_of(doc(d), to) if to != 0 else {}}
	act(d, to, {act = .Focus})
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
		case .Label, .Summary: return at
		}
	}
	return 0
}

/*
Dispatches a click that a script makes, with what follows. A checkbox has its new state while the listeners run, and gets the
old one back if one of them cancels it; frameworks look at it there. All else waits until the script is over.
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
	if which == 0 || d.hooks.act == nil || kind != .None && html.is_disabled(doc, which) {
		return dispatch(d, target, e)
	}
	whose := html.ref_of(doc, which)
	before: html.Ref // the radio button that was on
	was := false
	if kind == .Checkbox || kind == .Radio {
		was = is_checked(d, which)
		if kind == .Radio {
			spend(d, doc.node_count)
			if other := html.radio_on(doc, which, d.hooks.sends, d.hooks.user_ptr); other != 0 {
				before = html.ref_of(doc, other)
			}
		}
		act(d, which, {act = .Off if kind == .Checkbox && was else .On})
	}
	is_fine = dispatch(d, target, e) or_return
	which = html.find(doc, whose)
	if which == 0 {
		return is_fine, true
	}
	if kind != .Checkbox && kind != .Radio {
		if is_fine {
			act(d, which, {act = .Press})
		}
		return is_fine, true
	}
	if !is_fine {
		act(d, which, {act = .On if was else .Off})
		if other := html.find(doc, before); other != 0 {
			act(d, other, {act = .On})
		}
		return false, true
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
