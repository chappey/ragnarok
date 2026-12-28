#+vet !unused-procedures
package dom

import "lib:encoding/hex"
import "lib:net/url"
import "lib:strings"
import "lib:web/csp"
import "lib:web/html"
import "lib:web/js"

// What the user does, as events, and links whose address is a script. All of these return whether nobody canceled it, and
// after them the node can be out of the page. https://www.w3.org/TR/uievents/

Modifier :: enum u8 {
	Control,
	Shift,
	Alt,
}

Modifiers :: bit_set[Modifier]

Mouse :: struct {
	x, y:    f64, // in the window, in pixels of the page
	button:  int, // 0 is the left one, 1 the wheel, 2 the right one
	buttons: int, // those that are down: 1, 2 for the right one, 4 for the wheel
	held:    Modifiers,
}

Press :: struct {
	key, code: string, // https://www.w3.org/TR/uievents-key/ https://www.w3.org/TR/uievents-code/
	number:    int, // https://www.w3.org/TR/uievents/#dom-keyboardevent-keycode
	held:      Modifiers,
	repeats:   bool,
}

@(private)
Sent :: struct {
	id:      Id, // 0 is the window
	which:   Interface,
	type:    string,
	flags:   Event_Flags,
	fill:    proc "contextless" (d: ^Dom, e: ^js.Host, data: rawptr) -> bool,
	data:    rawptr,
	is_fine: bool,
}

@(private)
sent :: proc "contextless" (d: ^Dom, s: Sent) -> bool {
	send :: proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		s := (^Sent)(data)
		target := d.names
		if s.id != 0 {
			v := wrap(d, s.id) or_return
			target, _ = js.as_host(v)
		}
		name := text_value(&d.vm, s.type) or_return
		e := event_make(d, s.which, name, s.flags + {.Ready, .Trusted}) or_return
		if s.fill != nil {
			s.fill(d, e, s.data) or_return
		}
		s.is_fine = dispatch(d, target, e) or_return
		return true
	}
	if d.ended != .None {
		return true
	}
	s := s
	s.is_fine = true
	eval_look(d)
	as_native(d, send, rawptr(&s))
	jobs_run(d)
	return s.is_fine
}

// Sends an event of the page itself to a node, or to the window if that is 0.
event_send :: proc "contextless" (d: ^Dom, id: Id, type: string, flags: Event_Flags) -> (is_fine: bool) {
	return sent(d, {id = id, which = .Event, type = type, flags = flags})
}

// Puts a value into a field of an event that was just made.
@(private)
field_put :: proc "contextless" (e: ^js.Host, of: Interface, name: string, v: Value) {
	for f, i in FIELDS {
		if f.of == of && f.name == name {
			slot(e, int(field_slots[i]))^ = v
			return
		}
	}
}

@(private)
held_put :: proc "contextless" (e: ^js.Host, of: Interface, held: Modifiers) {
	names := [Modifier]string{.Control = "ctrlKey", .Shift = "shiftKey", .Alt = "altKey"}
	for name, one in names {
		field_put(e, of, name, js.bool_value(one in held))
	}
}

mouse_send :: proc "contextless" (d: ^Dom, id: Id, type: string, m: Mouse) -> (is_fine: bool) {
	fill :: proc "contextless" (d: ^Dom, e: ^js.Host, data: rawptr) -> bool {
		m := (^Mouse)(data)
		field_put(e, .Ui_Event, "view", js.vm_global(&d.vm))
		field_put(e, .Ui_Event, "detail", js.int_value(1))
		field_put(e, .Ui_Event, "which", js.int_value(i32(m.button + 1)))
		for name in ([2]string{"screenX", "clientX"}) {
			field_put(e, .Mouse_Event, name, js.number_value(m.x))
		}
		for name in ([2]string{"screenY", "clientY"}) {
			field_put(e, .Mouse_Event, name, js.number_value(m.y))
		}
		field_put(e, .Mouse_Event, "button", js.int_value(i32(m.button)))
		field_put(e, .Mouse_Event, "buttons", js.int_value(i32(m.buttons)))
		held_put(e, .Mouse_Event, m.held)
		return true
	}
	m := m
	return sent(d, {id = id, which = .Mouse_Event, type = type, flags = {.Bubbles, .Cancelable, .Composed}, fill = fill, data = rawptr(&m)})
}

key_send :: proc "contextless" (d: ^Dom, id: Id, type: string, p: Press) -> (is_fine: bool) {
	fill :: proc "contextless" (d: ^Dom, e: ^js.Host, data: rawptr) -> bool {
		p := (^Press)(data)
		field_put(e, .Ui_Event, "view", js.vm_global(&d.vm))
		field_put(e, .Ui_Event, "which", js.int_value(i32(p.number)))
		key := text_value(&d.vm, p.key) or_return
		field_put(e, .Keyboard_Event, "key", key) // which keeps it
		code := text_value(&d.vm, p.code) or_return
		field_put(e, .Keyboard_Event, "code", code)
		field_put(e, .Keyboard_Event, "keyCode", js.int_value(i32(p.number)))
		field_put(e, .Keyboard_Event, "repeat", js.bool_value(p.repeats))
		held_put(e, .Keyboard_Event, p.held)
		return true
	}
	p := p
	return sent(d, {id = id, which = .Keyboard_Event, type = type, flags = {.Bubbles, .Cancelable, .Composed}, fill = fill, data = rawptr(&p)})
}

// A form is about to be sent, by a button or, with 0, by Enter.
// https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#form-submission-algorithm
submit_send :: proc "contextless" (d: ^Dom, form, by: Id) -> (is_fine: bool) {
	fill :: proc "contextless" (d: ^Dom, e: ^js.Host, data: rawptr) -> bool {
		if by := (^Id)(data)^; by != 0 {
			v := wrap(d, by) or_return
			field_put(e, .Submit_Event, "submitter", v)
		}
		return true
	}
	by := by
	return sent(d, {id = form, which = .Submit_Event, type = "submit", flags = {.Bubbles, .Cancelable}, fill = fill, data = rawptr(&by)})
}

// Before each script that the page starts, as a <meta> with a policy may have come since the last one.
@(private)
eval_look :: proc "contextless" (d: ^Dom) {
	d.vm.can_evaluate = is_allowed(d, .Eval, 0, "")
}

// What `Hooks.allows` says, or yes without it
@(private)
is_allowed :: proc "contextless" (d: ^Dom, kind: csp.Kind, id: Id, text: string) -> bool {
	return d.hooks.allows == nil || d.hooks.allows(d.hooks.user_ptr, kind, html.ref_of(doc(d), id) if id != 0 else {}, text)
}

/*
Runs what stands behind `javascript:` in the address of a link that was followed. False if that is not how it begins. It
must not be a string in the page, as that can move. A text that comes out of it does not become the page.
https://html.spec.whatwg.org/multipage/browsing-the-web.html#the-javascript:-url-special-case
*/
link_run :: proc "contextless" (d: ^Dom, address: string) -> bool {
	SCHEME :: "javascript:"
	whole := address
	for whole != "" && whole[0] <= ' ' {
		whole = whole[1:]
	}
	if !strings.starts_fold(whole, SCHEME) {
		return false
	}
	buffer: [url.BYTES_MOST]u8
	text := whole[len(SCHEME):]
	if d.ended != .None || len(text) > len(buffer) || !is_allowed(d, .Link, 0, whole) {
		return true
	}
	count := 0
	for i := 0; i < len(text); i += 1 {
		c := text[i]
		if c == '%' && i + 2 < len(text) {
			if high, low := hex.digit_value(text[i + 1]), hex.digit_value(text[i + 2]); high < 16 && low < 16 {
				c = high << 4 | low
				i += 2
			}
		}
		buffer[count] = c
		count += 1
	}
	script_do(d, 0, string(buffer[:count]), d.address)
	jobs_run(d)
	return true
}
