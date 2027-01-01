package browse

import "lib:net/url"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:web/dom"
import "lib:web/html"
import "lib:web/page"

/*
What the user does, told to the scripts of the page. What a script can cancel is told at once, and its caller has to look
for its nodes again after that, as they can be gone. All else waits for the next round, so that no script runs in the middle
of our own work. https://www.w3.org/TR/uievents/
*/

TOLD_MOST    :: 32 // our choice: that wait. More of them are dropped
USAGE_ESCAPE :: 0x29 // HID Usage Tables 1.7, 10

News :: enum u8 {
	Input,
	Change,
	Blur,
	Focus,
	Press, // what a script has clicked is to do what a click does
	Send, // and a form is to be sent, of which scripts have heard
	Scroll,
	Resize,
	Moved,
}

@(private = "file")
Told :: struct {
	node: html.Ref, // {} is the window
	what: News,
}

@(private = "file")
g_told: [TOLD_MOST]Told
@(private = "file")
g_told_count: int
@(private = "file")
g_told_scroll, g_told_size: [2]int // what they know
g_usage: u8 // of the last key that went down
@(private = "file")
g_pressed: keys.Key // what that was

told_clear :: proc "contextless" () {
	g_told_count, g_told_scroll, g_told_size = 0, {}, {}
}

@(private = "file")
is_on :: proc "contextless" () -> bool {
	return g_scripts.state == .On && g_scripts.dom != nil && g_scripts.dom.ended == .None
}

tell :: proc "contextless" (node: html.Ref, what: News) {
	if !is_on() || g_told_count > 0 && g_told[g_told_count - 1] == (Told{node, what}) || g_told_count == TOLD_MOST {
		return
	}
	g_told[g_told_count] = {node, what}
	g_told_count += 1
}

// What a control holds has changed.
tell_control :: proc "contextless" (node: html.Id, kinds: bit_set[News]) {
	for what in kinds {
		tell(html.ref_of(&g_page.d, node), what)
	}
}

// Tells one thing. False if there is none.
told_send :: proc "contextless" () -> bool {
	size := [2]int{g_view.w, g_view.h}
	if g_told_size != size {
		if g_told_size != {} {
			tell({}, .Resize)
		}
		g_told_size = size
	}
	if g_told_scroll != g_scroll {
		g_told_scroll = g_scroll
		tell(html.ref_of(&g_page.d, html.ROOT), .Scroll)
	}
	if g_page.rolled != {} {
		tell(g_page.rolled, .Scroll)
		g_page.rolled = {}
	}
	if g_told_count == 0 {
		return false
	}
	one := g_told[0]
	g_told_count -= 1
	copy(g_told[:g_told_count], g_told[1:])
	id := html.find(&g_page.d, one.node)
	if id == 0 && one.node != {} {
		return true
	}
	names := #partial [News]string{.Input = "input", .Change = "change", .Scroll = "scroll", .Resize = "resize"}
	#partial switch one.what {
	case .Moved:                   place_send()
	case .Blur, .Focus:
		if id != 0 {
			dom.focus_send(g_scripts.dom, id, one.what == .Focus)
		}
	case .Press:
		if node := node_acts(id); node != 0 {
			node_press(node, false)
		}
	case .Send:
		is_form := g_page.d.nodes[id].tag == .Form
		form_send(id if is_form else html.form_of(&g_page.d, id), 0 if is_form else id, asks = false)
	case .Input, .Change: dom.event_send(g_scripts.dom, id, names[one.what], {.Bubbles})
	case .Scroll: dom.event_send(g_scripts.dom, id, names[one.what], {.Bubbles} if id == html.ROOT else {})
	case:                          dom.event_send(g_scripts.dom, id, names[one.what], {})
	}
	return true
}

@(private = "file")
held :: proc "contextless" (alt := false) -> (held: dom.Modifiers) {
	held += {.Control} if app.control_held() else {}
	held += {.Shift} if app.shift_held() else {}
	return held + ({.Alt} if alt else {})
}

// The element that an event about a node is for
@(private = "file")
element_at :: proc "contextless" (node: html.Id) -> html.Id {
	for id := node; id != 0; id = html.flat_parent(&g_page.d, id) {
		if g_page.d.nodes[id].kind == .Element {
			return id
		}
	}
	return g_page.d.body if g_page.d.body != 0 else g_page.d.html
}

// Something the mouse did at a place of the window, or something else that is as good as a click. False if what usually
// follows is not wanted. https://www.w3.org/TR/uievents/#event-type-click
told_mouse :: proc "contextless" (node: html.Id, type: string, at := [2]int{-1, -1}) -> bool {
	id := element_at(node)
	for up := id; up != 0; up = html.flat_parent(&g_page.d, up) {
		if html.control_of(&g_page.d, up) != .None && html.is_disabled(&g_page.d, up) {
			return true
		}
	}
	turned: Turned
	if type == "click" {
		turned = turn(node_acts(node))
	}
	if !is_on() {
		return true
	}
	m := dom.Mouse{held = held(), buttons = 1 if type == "mousedown" else 0}
	if at.x >= 0 {
		m.x, m.y = f64(at.x - g_view.x) * 100 / f64(g_zoom), f64(at.y - g_view.y) * 100 / f64(g_zoom)
	}
	run_begin()
	if !dom.mouse_send(g_scripts.dom, id, type, m) {
		turn_back(turned)
		return false
	}
	return true
}

// A checkbox or a radio button has its new state while scripts hear of the click, and the old one again if they do not want it.
// https://html.spec.whatwg.org/multipage/input.html#input-activation-behavior
@(private = "file")
Turned :: struct {
	node, before: html.Ref, // `before` is the radio button that was on
	was:          bool,
}

@(private = "file")
turn :: proc "contextless" (node: html.Id) -> (t: Turned) {
	d := &g_page.d
	if node == 0 {
		return
	}
	kind := html.control_of(d, node)
	if kind != .Checkbox && kind != .Radio {
		return
	}
	t.node = html.ref_of(d, node)
	_, t.was = control_sends(nil, node)
	if kind == .Radio {
		if other := html.radio_on(d, node, control_sends, nil); other != 0 {
			t.before = html.ref_of(d, other)
		}
	}
	check_set(node, kind == .Radio || !t.was)
	return
}

@(private = "file")
turn_back :: proc "contextless" (t: Turned) {
	if id := html.find(&g_page.d, t.node); id != 0 {
		check_set(id, t.was)
	}
	if id := html.find(&g_page.d, t.before); id != 0 {
		check_set(id, true)
	}
}

// A click on a control, by whatever means. False if nothing comes of it.
control_click :: proc "contextless" (node: html.Id, at := [2]int{-1, -1}) -> bool {
	whose := html.ref_of(&g_page.d, node)
	told_mouse(node, "click", at) or_return
	id := html.find(&g_page.d, whose)
	if id == 0 || !page.is_there(g_page, id) {
		return false
	}
	control_press(id)
	return true
}

// A form is about to be sent. False if a script does that itself; otherwise both nodes may have moved.
told_submit :: proc "contextless" (form, by: ^html.Id) -> bool {
	if !is_on() {
		return true
	}
	d := &g_page.d
	refs := [2]html.Ref{html.ref_of(d, form^), html.ref_of(d, by^) if by^ != 0 else {}}
	run_begin()
	dom.submit_send(g_scripts.dom, form^, by^) or_return
	form^ = html.find(d, refs[0])
	by^ = html.find(d, refs[1]) if refs[1] != {} else 0
	return form^ != 0
}

// Sends a form into a frame of the page, if that is where it goes.
told_frame :: proc "contextless" (form, by: html.Id) -> bool {
	if !is_on() {
		return false
	}
	run_begin()
	return dom.submit_frame(g_scripts.dom, form, by)
}

// Whether what a form holds is right, which scripts hear of too. `asked` is false if there are none.
told_check :: proc "contextless" (form, by: ^html.Id) -> (is_fine, asked: bool) {
	if !is_on() {
		return
	}
	d := &g_page.d
	refs := [2]html.Ref{html.ref_of(d, form^), html.ref_of(d, by^) if by^ != 0 else {}}
	run_begin()
	is_fine = dom.form_ask(g_scripts.dom, form^)
	form^ = html.find(d, refs[0])
	by^ = html.find(d, refs[1]) if refs[1] != {} else 0
	return is_fine && form^ != 0, true
}

// Opens or closes a <details>. False if no script runs here that could hear of it.
told_details :: proc "contextless" (node: html.Id) -> bool {
	if !is_on() {
		return false
	}
	run_begin()
	dom.details_send(g_scripts.dom, node)
	return true
}

// A button was clicked that sends and resets nothing, but can be for a popover.
told_button :: proc "contextless" (node: html.Id) {
	if is_on() {
		run_begin()
		dom.button_send(g_scripts.dom, node)
	}
}

// The mouse went down or up, which takes away popovers that it is not in.
told_press :: proc "contextless" (node: html.Id, is_down: bool) {
	if is_on() {
		run_begin()
		dom.popovers_press(g_scripts.dom, node, is_down)
	}
}

// Takes the last popover away. False if there is none.
told_escape :: proc "contextless" () -> bool {
	if !is_on() {
		return false
	}
	run_begin()
	return dom.popover_close(g_scripts.dom)
}

// Follows a link whose address is a script. False if it is none, or if no script runs here.
told_link :: proc "contextless" (href: string) -> bool {
	copied: Address
	if !is_on() || !address_set(&copied, href) {
		return false
	}
	run_begin()
	return dom.link_run(g_scripts.dom, address_text(&copied))
}

// A key that went down in the page. False if a script wants it for itself.
told_key :: proc "contextless" (key: keys.Key, repeats: bool) -> bool {
	g_pressed = key
	return key_send("keydown", g_usage, key, repeats)
}

told_key_up :: proc "contextless" (usage: u8) {
	if usage == g_usage && g_pressed != 0 {
		key_send("keyup", usage, g_pressed, false)
	}
}

@(private = "file")
key_send :: proc "contextless" (type: string, usage: u8, key: keys.Key, repeats: bool) -> bool {
	if !is_on() {
		return true
	}
	p := dom.Press{number = key_number(usage), held = held(key & keys.ALT != 0), repeats = repeats}
	letter, code: [8]u8
	p.key, p.code = key_name(key, &letter), key_code(usage, &code)
	run_begin()
	return dom.key_send(g_scripts.dom, element_at(page.focused(g_page)), type, p)
}

// https://www.w3.org/TR/uievents-key/#named-key-attribute-values
@(private = "file")
key_name :: proc "contextless" (key: keys.Key, letter: ^[8]u8) -> string {
	plain := key &~ (keys.CONTROL | keys.ALT | keys.SHIFT)
	switch plain {
	case keys.BACKSPACE: return "Backspace"
	case keys.TAB:       return "Tab"
	case keys.ENTER:     return "Enter"
	case keys.ESCAPE:    return "Escape"
	case keys.HOME:      return "Home"
	case keys.PAGE_UP:   return "PageUp"
	case keys.DELETE:    return "Delete"
	case keys.END:       return "End"
	case keys.PAGE_DOWN: return "PageDown"
	case keys.RIGHT:     return "ArrowRight"
	case keys.LEFT:      return "ArrowLeft"
	case keys.DOWN:      return "ArrowDown"
	case keys.UP:        return "ArrowUp"
	case ' ' ..= '~':
		letter[0] = u8(plain)
		return string(letter[:1])
	case keys.F1 ..= keys.F12: return function_name(int(plain - keys.F1) + 1, letter)
	}
	return "Unidentified"
}

@(private = "file")
function_name :: proc "contextless" (number: int, letter: ^[8]u8) -> string {
	letter[0] = 'F'
	if number < 10 {
		letter[1] = '0' + u8(number)
		return string(letter[:2])
	}
	letter[1], letter[2] = '1', '0' + u8(number - 10)
	return string(letter[:3])
}

@(private = "file")
Known :: struct {
	usage:  u8,
	number: int,
	code:   string,
}

// Those with no rule. https://www.w3.org/TR/uievents-code/#code-value-tables and, for the numbers, which are only there for old
// pages, https://www.w3.org/TR/uievents/#optionally-fixed-virtual-key-codes
@(private = "file", rodata)
g_known := [?]Known {
	{0x28, 13, "Enter"}, {0x29, 27, "Escape"}, {0x2A, 8, "Backspace"}, {0x2B, 9, "Tab"}, {0x2C, 32, "Space"}, {0x2D, 189, "Minus"},
	{0x2E, 187, "Equal"}, {0x2F, 219, "BracketLeft"}, {0x30, 221, "BracketRight"}, {0x31, 220, "Backslash"}, {0x33, 186, "Semicolon"},
	{0x34, 222, "Quote"}, {0x35, 192, "Backquote"}, {0x36, 188, "Comma"}, {0x37, 190, "Period"}, {0x38, 191, "Slash"},
	{0x4A, 36, "Home"}, {0x4B, 33, "PageUp"}, {0x4C, 46, "Delete"}, {0x4D, 35, "End"}, {0x4E, 34, "PageDown"},
	{0x4F, 39, "ArrowRight"}, {0x50, 37, "ArrowLeft"}, {0x51, 40, "ArrowDown"}, {0x52, 38, "ArrowUp"}, {0x58, 13, "NumpadEnter"},
}

@(private = "file")
key_number :: proc "contextless" (usage: u8) -> int {
	switch usage {
	case 0x04 ..= 0x1D: return 'A' + int(usage - 0x04)
	case 0x1E ..= 0x26: return '1' + int(usage - 0x1E)
	case 0x27:          return '0'
	case 0x3A ..= 0x45: return 112 + int(usage - 0x3A)
	}
	for k in g_known {
		if k.usage == usage {
			return k.number
		}
	}
	return 0
}

@(private = "file")
key_code :: proc "contextless" (usage: u8, letter: ^[8]u8) -> string {
	switch usage {
	case 0x04 ..= 0x1D:
		copy(letter[:], "Key")
		letter[3] = 'A' + usage - 0x04
		return string(letter[:4])
	case 0x1E ..= 0x27:
		copy(letter[:], "Digit")
		letter[5] = '0' + (usage - 0x1E + 1) % 10
		return string(letter[:6])
	case 0x3A ..= 0x45: return function_name(int(usage - 0x3A) + 1, letter)
	}
	for k in g_known {
		if k.usage == usage {
			return k.code
		}
	}
	return ""
}

#assert(url.BYTES_MOST == size_of(Address{}.bytes)) // or an address could be a script that was cut
