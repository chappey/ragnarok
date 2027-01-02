#+vet !unused-procedures
package dom

import "lib:web/css"
import "lib:web/html"
import "lib:web/js"
import "lib:web/layout"
import "lib:web/page"

/*
Where things are, for scripts. A script can change the page and ask for a size in the next line, so the page is laid out
in the middle of it if need be: Hooks.look. What a script gets is in CSS pixels, and all in lib:web/page is in those of the
window. https://drafts.csswg.org/cssom-view/
*/

// Brings the places up to date. False if there are none, as in a tab without a window; then all sizes are 0.
@(private)
look_now :: proc "contextless" (d: ^Dom) -> bool {
	if d.hooks.look == nil {
		return false
	}
	if !page.is_laid(d.view) { // our choice: a script that does this again and again has to come to its end
		spend(d, 2000 + 10 * d.view.l.box_count)
	}
	has := d.hooks.look(d.hooks.user_ptr)
	if has && page.lacks_rules(d.view) { // the script has made something that no rule was kept for
		d.sheets_due = true
		has = d.hooks.look(d.hooks.user_ptr)
	}
	transitions_take(d)
	if has && !page.is_laid(d.view) { // some begin in the middle
		has = d.hooks.look(d.hooks.user_ptr)
	}
	return has && d.view.l.box_count > 1
}

@(private)
zoom_of :: #force_inline proc "contextless" (d: ^Dom) -> f32 {
	return max(d.view.c.zoom, 0.01)
}

// The same with the zoom of an element, for what is asked in its own pixels. https://drafts.csswg.org/css-viewport/#dom-element-currentcsszoom
@(private)
zoom_in :: proc "contextless" (d: ^Dom, id: Id) -> f32 {
	s := page.style_of(d.view, id)
	return zoom_of(d) if s == nil || is_for_view(d, id) else max(zoom_of(d) * s.zoom, 1e-3)
}

@(private)
rect_on :: proc "contextless" (d: ^Dom, proto: ^js.Object, x, y, w, h: f64) -> (v: Value, ok: bool) {
	vm := &d.vm
	r := js.vm_new_object(vm, proto)
	(r != nil) or_return
	v = js.keep(vm, js.object_value(r))
	names := [?]string{"x", "y", "width", "height", "top", "right", "bottom", "left"}
	values := [?]f64{x, y, w, h, min(y, y + h), max(x, x + w), max(y, y + h), min(x, x + w)}
	for name, i in names {
		prop(vm, r, name, js.number_value(values[i])) or_return
	}
	return v, true
}

// A rectangle of the page, from the corner of the window
@(private)
rect_value :: proc "contextless" (d: ^Dom, r: layout.Rect, from_page := true) -> (v: Value, ok: bool) {
	proto := proto_of(d, .Dom_Rect) or_return
	z := f64(zoom_of(d))
	x, y := f64(r.x), f64(r.y)
	if from_page {
		x, y = x - f64(d.view.view.x), y - f64(d.view.view.y)
	}
	return rect_on(d, proto, x / z, y / z, f64(r.w) / z, f64(r.h) / z)
}

@(private)
rect_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := proto_for_new(vm) or_return
	n: [4]f64
	for &one, i in n {
		if v := js.arg(args, i); v != js.UNDEFINED {
			one = js.to_number(vm, v) or_return
		}
	}
	return rect_on(of(vm), proto, n[0], n[1], n[2], n[3])
}

@(private)
place_now :: proc "contextless" (d: ^Dom, id: Id, flat := false) -> (r: layout.Rect, ok: bool) {
	if !look_now(d) {
		return
	}
	steps: int
	r, steps, ok = page.place(d.view, id, flat)
	spend(d, steps >> 3)
	return
}

@(private)
element_get_rect :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	r, has := place_now(d, id)
	return rect_value(d, r, from_page = has)
}

@(private)
element_get_rects :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	list := js.array_new(vm)
	(list != nil) or_return
	result = js.keep(vm, js.object_value(list))
	if !look_now(d) {
		return result, true
	}
	parts := layout.parts_of(&d.view.l, id)
	temps := vm.temps_count
	for r, frame in layout.part_next(&d.view.l, &parts) {
		one := rect_value(d, page.place_in(d.view, frame, r)) or_return
		js.array_push(vm, list, one) or_return
		vm.temps_count = temps
	}
	spend(d, parts.steps >> 3)
	return result, true
}

// -- Numbers of an element --

@(private)
Size_Get :: enum i32 {
	Offset_Left, Offset_Top, Offset_Width, Offset_Height, Offset_Parent,
	Client_Left, Client_Top, Client_Width, Client_Height,
	Scroll_Width, Scroll_Height, Scroll_Left, Scroll_Top,
}

// Whether what is asked of this element is about the window. https://drafts.csswg.org/cssom-view/#dom-element-scrolltop
@(private)
is_for_view :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	doc := doc(d)
	return id == (doc.body if doc.quirks else doc.html)
}

// https://drafts.csswg.org/cssom-view/#dom-htmlelement-offsetparent
@(private)
offset_parent :: proc "contextless" (d: ^Dom, id: Id) -> Id {
	doc := doc(d)
	s := page.style_of(d.view, id)
	if s == nil || id == doc.html || id == doc.body || s.word[.Position] == .Fixed || s.word[.Display] == .None {
		return 0
	}
	columns := Id(0) // what is between a box that spans columns and the one that has them does not hold it
	for up := doc.nodes[id].parent; up != 0; up = doc.nodes[up].parent {
		spend(d, 1)
		if columns != 0 && up != columns && up != doc.body {
			continue
		}
		above := page.style_of(d.view, up)
		if up == doc.body || above != nil && above.word[.Position] != .Static {
			return up
		}
		if tag := doc.nodes[up].tag; s.word[.Position] == .Static && (tag == .Td || tag == .Th || tag == .Table) {
			return up
		}
		columns = 0
		if above != nil && above.word[.Column_Span] == .All {
			steps: int
			columns, steps = layout.columns_around(&d.view.l, up)
			spend(d, steps >> 3)
		}
	}
	return 0
}

@(private)
size_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Size_Get(js.as_int(vm.callee.data[0]))
	d, id := this_element(vm, this) or_return
	if what == .Offset_Parent {
		if !look_now(d) {
			return js.NULL, true
		}
		return wrap(d, offset_parent(d, id))
	}
	value := size_of_element(d, id, what)
	if what == .Scroll_Left || what == .Scroll_Top {
		return js.number_value(f64(value / zoom_in(d, id))), true
	}
	return js.int_value(i32(js_round(value / zoom_in(d, id)))), true
}

@(private)
js_round :: proc "contextless" (v: f32) -> int {
	return int(v + 0.5) if v >= 0 else -int(-v + 0.5)
}

@(private)
size_of_element :: proc "contextless" (d: ^Dom, id: Id, what: Size_Get) -> f32 {
	if !look_now(d) {
		return 0
	}
	p := d.view
	#partial switch what {
	case .Offset_Width, .Offset_Height:
		r, _ := place_now(d, id, flat = true)
		return r.w if what == .Offset_Width else r.h
	case .Offset_Left, .Offset_Top:
		r, has := place_now(d, id, flat = true)
		if !has || id == doc(d).body {
			return 0
		}
		up := offset_parent(d, id)
		if s := page.style_of(p, up); s != nil && (up != doc(d).body || s.word[.Position] != .Static) {
			around, _ := place_now(d, up, flat = true)
			r.x -= around.x + s.length[.Border_Left_Width].px
			r.y -= around.y + s.length[.Border_Top_Width].px
		}
		return r.x if what == .Offset_Left else r.y
	}
	if is_for_view(d, id) {
		#partial switch what {
		case .Client_Width:  return p.l.width
		case .Client_Height: return p.l.height
		case .Scroll_Width:  return max(p.l.page_width, p.l.width) - p.l.page_from.x
		case .Scroll_Height: return max(p.l.page_height, p.l.height) - p.l.page_from.y
		case .Scroll_Left:   return p.view.x
		case .Scroll_Top:    return p.view.y
		}
	}
	box, steps := layout.box_of(&p.l, id)
	spend(d, steps >> 3)
	if box == 0 {
		return 0
	}
	b, s := &p.boxes[box], &p.styles[p.boxes[box].style]
	left, top := s.length[.Border_Left_Width].px, s.length[.Border_Top_Width].px
	#partial switch what {
	case .Client_Left:   return left
	case .Client_Top:    return top
	case .Client_Width:  return max(b.w - left - s.length[.Border_Right_Width].px, 0)
	case .Client_Height: return max(b.h - top - s.length[.Border_Bottom_Width].px, 0)
	case .Scroll_Left, .Scroll_Top:
		at, _, _ := page.scrolled(p, box)
		return at.x if what == .Scroll_Left else at.y
	}
	w, h, more := layout.extent_of(&p.l, box)
	spend(d, more >> 3)
	if what == .Scroll_Width {
		return w
	}
	if high := page.text_high(p, box); high > 0 {
		h = max(h, high + b.pad[.Top] - top + b.pad[.Bottom] - s.length[.Border_Bottom_Width].px)
	}
	return h
}

// -- Scrolling --

@(private)
scroll_put :: proc "contextless" (d: ^Dom, id: Id, to: [2]f32) {
	if d.hooks.scroll != nil {
		d.hooks.scroll(d.hooks.user_ptr, id, to)
	}
}

@(private)
number_in :: proc "contextless" (vm: ^VM, v: Value) -> (number: f32, ok: bool) {
	n := js.to_number(vm, v) or_return
	return f32(clamp(n, -1e9, 1e9)) if n == n else 0, true
}

@(private)
size_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Size_Get(js.as_int(vm.callee.data[0]))
	d, id := this_element(vm, this) or_return
	to := (number_in(vm, js.arg(args, 0)) or_return) * zoom_in(d, id)
	at := scroll_place(d, id)
	at[0 if what == .Scroll_Left else 1] = to
	scroll_put(d, 0 if is_for_view(d, id) else id, at)
	return js.UNDEFINED, true
}

@(private)
scroll_place :: proc "contextless" (d: ^Dom, id: Id) -> [2]f32 {
	if id == 0 {
		look_now(d)
		return {d.view.view.x, d.view.view.y}
	}
	return {size_of_element(d, id, .Scroll_Left), size_of_element(d, id, .Scroll_Top)}
}

// Of `scrollTo`, `scroll` and `scrollBy`, for the window and an element: two numbers, or an object. How smooth it wants
// that to be is not looked at.
@(private)
scroll_ask :: proc "contextless" (d: ^Dom, id: Id, args: []Value, adds: bool) -> bool {
	vm := &d.vm
	at := scroll_place(d, id)
	for i in 0 ..< 2 {
		v := js.arg(args, i)
		if len(args) < 2 {
			v = js.UNDEFINED
			if js.is_object(js.arg(args, 0)) {
				v = option_get(vm, args[0], "left" if i == 0 else "top") or_return
			}
		}
		if v != js.UNDEFINED {
			to := (number_in(vm, v) or_return) * (zoom_in(d, id) if id != 0 else zoom_of(d))
			at[i] = at[i] + to if adds else to
		}
	}
	scroll_put(d, 0 if id != 0 && is_for_view(d, id) else id, at)
	return true
}

@(private)
element_scroll_to :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	return js.UNDEFINED, scroll_ask(d, id, args, false)
}

@(private)
element_scroll_by :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	return js.UNDEFINED, scroll_ask(d, id, args, true)
}

@(private)
window_scroll_to :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return js.UNDEFINED, scroll_ask(of(vm), 0, args, false)
}

@(private)
window_scroll_by :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return js.UNDEFINED, scroll_ask(of(vm), 0, args, true)
}

@(private)
window_get_scroll :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	return js.number_value(f64(scroll_place(d, 0)[js.as_int(vm.callee.data[0])] / zoom_of(d))), true
}

// https://drafts.csswg.org/cssom-view/#dom-element-scrollintoview
@(private)
element_scroll_into_view :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	where_ := "start"
	buffer: [256]u8
	if v := js.arg(args, 0); js.is_object(v) {
		if block := option_get(vm, v, "block") or_return; block != js.UNDEFINED {
			where_, _ = name_take(js.to_string(vm, block) or_return, &buffer, false)
		}
	} else if v != js.UNDEFINED && !js.to_boolean(v) {
		where_ = "end"
	}
	if !look_now(d) {
		return js.UNDEFINED, true
	}
	p := d.view
	parts := layout.parts_of(&p.l, id)
	r, frame, has := layout.part_next(&p.l, &parts)
	if !has {
		return js.UNDEFINED, true
	}
	if parts.alone && !parts.over { // all of it, not only what is in the first column
		r, frame = layout.box_place(&p.l, parts.box)
	}
	r = page.reveal(p, frame, r)
	to := [2]f32{p.view.x, p.view.y}
	switch {
	case where_ == "center": to.y = r.y + r.h / 2 - p.view.h / 2
	case where_ == "end", where_ == "nearest" && r.y + r.h > p.view.y + p.view.h: to.y = r.y + r.h - p.view.h
	case where_ != "nearest" || r.y < p.view.y: to.y = r.y
	}
	if r.x + r.w > p.view.x + p.view.w {
		to.x = r.x + r.w - p.view.w
	}
	if r.x < to.x {
		to.x = r.x
	}
	scroll_put(d, 0, to)
	return js.UNDEFINED, true
}

// https://drafts.csswg.org/cssom-view/#dom-document-elementfrompoint
@(private)
document_from_point :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, top := this_node(vm, this) or_return
	x := (number_in(vm, args[0]) or_return) * zoom_of(d)
	y := (number_in(vm, args[1]) or_return) * zoom_of(d)
	if !look_now(d) || x < 0 || y < 0 || x >= d.view.view.w || y >= d.view.view.h {
		return js.NULL, true
	}
	doc := doc(d)
	id := doc.html
	spend(d, d.view.l.out_count >> 3)
	// Our choice, against https://www.w3.org/TR/css-transforms-2/#backface-visibility-property: unlike a click, this finds a hidden
	// back too, as it always has. Two tests of the suite want opposite things for the same boxes.
	if at, has := page.out_at(d.view, d.view.view.x + x, d.view.view.y + y, backs = true); has {
		id = page.outs(d.view)[at].node
		if part, steps := page.drawing_at(d.view, at, d.view.view.x + x, d.view.view.y + y, backs = true); steps > 0 {
			spend(d, steps >> 2)
			id = part if part != 0 else id
		}
		for ; id != 0 && doc.nodes[id].kind != .Element; id = html.flat_parent(doc, id) {}
	}
	if id = seen_from(d, id, top); id != 0 || top != html.ROOT {
		return wrap(d, id)
	}
	return wrap(d, doc.html)
}

// -- getComputedStyle -- https://drafts.csswg.org/cssom/#dom-window-getcomputedstyle

// Slots: the element, and 0, or 1 and 2 for what comes before and after it
@(private)
COMPUTED_CLASS := js.Host_Class{find = computed_find, put = computed_put, trace = record_trace}

@(private)
window_get_computed :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, _ := this_element(vm, args[0]) or_return
	which := 0
	if v := js.arg(args, 1); js.is_string(v) {
		buffer: [256]u8
		name, _ := name_take(js.as_string(v), &buffer, true)
		switch name {
		case "::before", ":before": which = 1
		case "::after", ":after":   which = 2
		}
	}
	h := record_new(d, .Style_Declaration, .Computed, &COMPUTED_CLASS, args[0], js.count_value(which)) or_return
	return js.object_value(h), true
}

@(private)
computed_text :: proc "contextless" (d: ^Dom, h: ^js.Host, name: string, into: []u8) -> (text: string, known: bool) {
	id, _ := node_in(d, slot(h, 0)^)
	look_now(d)
	c, s := style_seen(d, id)
	if s == nil {
		return "", css.is_property(name)
	}
	which := int_of(h, 1)
	if which != 0 {
		at := s.before if which == 1 else s.after
		if at == 0 {
			return "none" if name == "content" else "", css.is_property(name)
		}
		s = &c.styles[at]
	}
	spend(d, 8)
	if which == 0 && css.is_inset(name) {
		insets, steps, ok := layout.insets_of(&d.view.l, id)
		spend(d, steps >> 3)
		if ok {
			used := s^
			for v, side in insets {
				used.length[css.Lengths(int(css.Lengths.Top) + int(side))] = v
			}
			return css.computed(c, &used, name, 0, 0, into)
		}
	}
	w, h_: f32
	if which == 0 {
		if box, steps := layout.box_of(&d.view.l, id); box != 0 {
			spend(d, steps >> 3)
			b := &d.view.boxes[box]
			w, h_ = b.w, b.h
			// What they are now, and not what the sheet asks for: https://drafts.csswg.org/cssom/#resolved-value
			value: f32
			is_known := true
			outer := s.word[.Box_Sizing] == .Border_Box
			switch name {
			case "width", "inline-size":  value = b.w if outer else max(b.w - b.pad[.Left] - b.pad[.Right], 0)
			case "height", "block-size":  value = b.h if outer else max(b.h - b.pad[.Top] - b.pad[.Bottom], 0)
			case "margin-top":     value = b.margin[.Top]
			case "margin-right":   value = b.margin[.Right]
			case "margin-bottom":  value = b.margin[.Bottom]
			case "margin-left":    value = b.margin[.Left]
			case "padding-top":    value = b.pad[.Top] - s.length[.Border_Top_Width].px
			case "padding-right":  value = b.pad[.Right] - s.length[.Border_Right_Width].px
			case "padding-bottom": value = b.pad[.Bottom] - s.length[.Border_Bottom_Width].px
			case "padding-left":   value = b.pad[.Left] - s.length[.Border_Left_Width].px
			case: is_known = false
			}
			if is_known {
				return css.pixels_text(c, s, value, into), true
			}
		}
	}
	text, known = css.computed(c, s, name, w, h_, into)
	if c != &d.view.c && needs_layout(name, text) {
		text = ""
	}
	return
}

@(private)
computed_find :: proc "contextless" (vm: ^VM, h: ^js.Host, key: Value) -> (value: Value, flags: js.Property_Flags, has, ok: bool) {
	flags = {.Enumerable, .Configurable}
	called: [256]u8
	name := property_name(key, &called)
	if name == "" {
		return value, flags, false, true
	}
	buffer: [2048]u8
	text: string
	text, has = computed_text(of(vm), h, name, buffer[:])
	if !has {
		return value, flags, false, true
	}
	value, ok = text_value(vm, text)
	return value, flags, true, ok
}

// Nothing can be set here. https://drafts.csswg.org/cssom/#dom-cssstyledeclaration-setproperty
@(private)
computed_put :: proc "contextless" (vm: ^VM, h: ^js.Host, key, value: Value) -> (taken, ok: bool) {
	called: [256]u8
	if name := property_name(key, &called); name == "" || !css.is_property(name) {
		return false, true
	}
	return true, throw_dom(of(vm), .No_Modification_Allowed, "These styles are only for reading")
}
