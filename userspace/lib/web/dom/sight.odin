#+vet !unused-procedures
package dom

import "lib:web/html"
import "lib:web/js"
import "lib:web/layout"
import "lib:web/page"

/*
IntersectionObserver, ResizeObserver and `change` of a MediaQueryList: what a script hears when things have got to another
place or size. Pages load their pictures by the first of them, and lists their next part.
https://www.w3.org/TR/intersection-observer/ https://drafts.csswg.org/resize-observer/

The program asks `sights_due` when it has nothing else to do, and the places are up to date. All are compared with what
they were the last time. Left out: a target is kept as long as somebody looks at it, also if it is not in the page any more.
*/

// Slots of both observers. The targets are three values each: the element, and what was told about it the last time.
@(private) S_CALLBACK :: 0
@(private) S_TARGETS :: 1
@(private) S_ENTRIES :: 2
@(private) S_ROOT :: 3 // null, or an element
@(private) S_MARGIN :: 4 // as it was given
@(private) S_LIMITS :: 5

@(private)
SIGHTS_MOST :: 256 // our choice: observers that look at something
@(private)
TARGETS_MOST :: 10_000 // our choice, of one of them

@(private)
sight_make :: proc "contextless" (vm: ^VM, args: []Value, what: What, more: ..Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	if !js.is_callable(js.arg(args, 0)) {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a function")
	}
	targets, entries := js.array_new(vm), js.array_new(vm)
	(targets != nil && entries != nil) or_return
	js.keep(vm, js.object_value(targets))
	js.keep(vm, js.object_value(entries))
	values := [6]Value{args[0], js.object_value(targets), js.object_value(entries), js.NULL, js.NULL, js.NULL}
	copy(values[3:], more)
	h := record_on(d, proto, what, &RECORD_CLASS, ..values[:]) or_return
	return js.object_value(h), true
}

@(private)
resize_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return sight_make(vm, args, .Resizes)
}

@(private)
intersection_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	root, margin := js.NULL, vm.names[.Empty]
	limits := js.array_new(vm)
	(limits != nil) or_return
	js.keep(vm, js.object_value(limits))
	if options := js.arg(args, 1); js.is_object(options) {
		if v := option_get(vm, options, "root") or_return; !js.is_nullish(v) {
			id, is_node := node_in(d, v)
			if !is_node {
				return js.UNDEFINED, js.throw_type(vm, "The root is not an element")
			}
			root = js.keep(vm, v) if doc(d).nodes[id].kind == .Element else js.NULL
		}
		if v := option_get(vm, options, "rootMargin") or_return; v != js.UNDEFINED {
			margin = js.keep(vm, js.string_value(js.to_string(vm, v) or_return))
			buffer: [256]u8
			text, fits := name_take(js.as_string(margin), &buffer, true)
			if _, is_fine := margin_read(text); !fits || !is_fine {
				return js.UNDEFINED, throw_dom(d, .Syntax, "rootMargin is one to four lengths in px or %")
			}
		}
		if v := option_get(vm, options, "threshold") or_return; js.is_object(v) {
			list := js.list_from(vm, v) or_return
			js.keep(vm, js.object_value(list))
			for i := u32(0); i < list.count; i += 1 {
				js.array_push(vm, limits, js.number_value(js.to_number(vm, list.items[i]) or_return)) or_return
			}
		} else if v != js.UNDEFINED {
			js.array_push(vm, limits, js.number_value(js.to_number(vm, v) or_return)) or_return
		}
	}
	if limits.count == 0 {
		js.array_push(vm, limits, js.int_value(0)) or_return
	}
	if limits.count > 1000 {
		return js.UNDEFINED, js.throw_range(vm, "Too many thresholds")
	}
	for i in 0 ..< limits.count {
		one, _ := js.to_number(vm, limits.items[i])
		if !(one >= 0 && one <= 1) {
			return js.UNDEFINED, js.throw_range(vm, "A threshold is from 0 to 1")
		}
		for at := i; at > 0; at -= 1 { // in their order
			if before, _ := js.to_number(vm, limits.items[at - 1]); before <= one {
				break
			}
			limits.items[at], limits.items[at - 1] = limits.items[at - 1], limits.items[at]
		}
		js.burn(vm, int(i)) or_return
	}
	return sight_make(vm, args, .Sees, root, margin, js.object_value(limits))
}

@(private)
Margin :: struct {
	value:   f32,
	is_part: bool, // in percent
}

// Top, right, bottom and left. https://www.w3.org/TR/intersection-observer/#parse-a-root-margin
@(private)
margin_read :: proc "contextless" (text: string) -> (sides: [4]Margin, ok: bool) {
	count, at := 0, 0
	for {
		for at < len(text) && html.is_space(text[at]) {
			at += 1
		}
		if at == len(text) {
			break
		}
		if count == 4 {
			return
		}
		sign := f32(1)
		if text[at] == '-' || text[at] == '+' {
			sign = -1 if text[at] == '-' else 1
			at += 1
		}
		value, unit := f32(0), f32(0)
		digits := 0
		for ; at < len(text) && (html.is_digit(text[at]) || text[at] == '.' && unit == 0); at += 1 {
			if text[at] == '.' {
				unit = 1
				continue
			}
			digits += 1
			if unit == 0 {
				value = min(value * 10 + f32(text[at] - '0'), 1e7)
			} else {
				unit /= 10
				value += f32(text[at] - '0') * unit
			}
		}
		if digits == 0 {
			return
		}
		one := Margin{value = sign * value}
		switch {
		case at < len(text) && text[at] == '%':
			one.is_part = true
			at += 1
		case at + 1 < len(text) && text[at:at + 2] == "px": at += 2
		case value != 0: return
		}
		if at < len(text) && !html.is_space(text[at]) {
			return
		}
		sides[count] = one
		count += 1
	}
	switch count {
	case 1: sides = {sides[0], sides[0], sides[0], sides[0]}
	case 2: sides = {sides[0], sides[1], sides[0], sides[1]}
	case 3: sides[3] = sides[1]
	}
	return sides, true
}

@(private)
this_sight :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, h: ^js.Host, targets: ^js.Array, ok: bool) {
	is_host: bool
	h, is_host = js.as_host(this)
	if !is_host || what_of(h) != .Sees && what_of(h) != .Resizes {
		return of(vm), nil, nil, js.throw_type(vm, "Illegal invocation")
	}
	return of(vm), h, (^js.Array)(js.as_object(slot(h, S_TARGETS)^)), true
}

@(private)
target_find :: proc "contextless" (d: ^Dom, targets: ^js.Array, v: Value) -> int {
	spend(d, targets.count >> 3)
	for i := 0; i + 2 < int(targets.count); i += 3 {
		if targets.items[i] == v {
			return i
		}
	}
	return -1
}

@(private)
sight_observe :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h, targets := this_sight(vm, this) or_return
	_, _ = this_element(vm, js.arg(args, 0)) or_return
	if target_find(d, targets, args[0]) >= 0 {
		return js.UNDEFINED, true
	}
	if targets.count >= 3 * TARGETS_MOST {
		return js.UNDEFINED, js.throw_range(vm, "This observer has too many targets")
	}
	if targets.count == 0 {
		if d.sights == nil {
			d.sights = js.array_new(vm)
			(d.sights != nil) or_return
		}
		if d.sights.count >= SIGHTS_MOST {
			return js.UNDEFINED, js.throw_range(vm, "The page has too many observers")
		}
		js.array_push(vm, d.sights, this) or_return
	}
	first := js.int_value(-1) if what_of(h) == .Sees else js.int_value(0)
	js.array_push_all(vm, targets, args[0], first, js.int_value(0)) or_return
	d.sights_new = true
	return js.UNDEFINED, true
}

@(private)
sight_drop :: proc "contextless" (d: ^Dom, h: ^js.Host) {
	if d.sights == nil {
		return
	}
	for i in 0 ..< d.sights.count {
		if d.sights.items[i] == js.object_value(h) {
			copy(d.sights.items[i:d.sights.count - 1], d.sights.items[i + 1:d.sights.count])
			d.sights.count -= 1
			d.sights.length = d.sights.count
			return
		}
	}
}

@(private)
sight_unobserve :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h, targets := this_sight(vm, this) or_return
	if at := target_find(d, targets, js.arg(args, 0)); at >= 0 {
		copy(targets.items[at:targets.count - 3], targets.items[at + 3:targets.count])
		targets.count -= 3
		targets.length = targets.count
		if targets.count == 0 {
			sight_drop(d, h)
		}
	}
	return js.UNDEFINED, true
}

@(private)
sight_disconnect :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h, targets := this_sight(vm, this) or_return
	entries := (^js.Array)(js.as_object(slot(h, S_ENTRIES)^))
	targets.count, targets.length, entries.count, entries.length = 0, 0, 0, 0
	sight_drop(d, h)
	return js.UNDEFINED, true
}

@(private)
sight_take :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h, _ := this_sight(vm, this) or_return
	fresh := js.array_new(vm)
	(fresh != nil) or_return
	result = js.keep(vm, slot(h, S_ENTRIES)^)
	slot(h, S_ENTRIES)^ = js.object_value(fresh)
	return result, true
}

@(private)
sight_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h, _ := this_sight(vm, this) or_return
	return slot(h, int(js.as_int(vm.callee.data[0])))^, true
}

// Which slot of an entry each has
@(private)
SEEN_ROWS := [?]js.Accessor_Row {
	{"time", entry_get, nil, 0}, {"rootBounds", entry_get, nil, 1}, {"boundingClientRect", entry_get, nil, 2}, {"intersectionRect", entry_get, nil, 3},
	{"isIntersecting", entry_get, nil, 4}, {"intersectionRatio", entry_get, nil, 5}, {"target", entry_get, nil, 6},
}
@(private)
RESIZED_ROWS := [?]js.Accessor_Row {
	{"target", entry_get, nil, 0}, {"contentRect", entry_get, nil, 1}, {"borderBoxSize", entry_get, nil, 2}, {"contentBoxSize", entry_get, nil, 3},
	{"devicePixelContentBoxSize", entry_get, nil, 4},
}

@(private)
entry_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Entry) or_return
	return slot(h, int(js.as_int(vm.callee.data[0])))^, true
}

// -- Looking --

// Whether something can have changed for one who looks. The places have to be up to date to tell what it is.
sights_due :: proc "contextless" (d: ^Dom) -> bool {
	return d.ended == .None && (d.sights_new || d.looks != d.view.looks)
}

// Tells all who look what has changed since the last time. Not in the middle of a script. True if some script ran.
sights_tell :: proc "contextless" (d: ^Dom) -> (told: bool) {
	vm := &d.vm
	d.sights_new, d.looks = false, d.view.looks
	layout.sizes_keep(&d.view.l)
	if size := ([3]f32{d.view.c.width, d.view.c.height, d.view.c.zoom}); size != d.size {
		is_first := d.size == {}
		d.size = size
		for i := 1; i < d.listener_count && d.ended == .None && !is_first; i += 1 {
			if h := d.listeners[i].host; h != nil && what_of(h) == .Media {
				as_native(d, media_tell, h)
				jobs_run(d)
				told = true
			}
		}
	}
	for i := 0; d.sights != nil && i < int(d.sights.count) && d.ended == .None; i += 1 {
		h, _ := js.as_host(d.sights.items[i])
		if !as_native(d, sight_look, h) {
			jobs_run(d) // which notes that there is no memory
			continue
		}
		entries := slot(h, S_ENTRIES)^
		if (^js.Array)(js.as_object(entries)).count == 0 {
			continue
		}
		told = true
		eval_look(d)
		if _, caught, threw, ok := js.vm_call_guarded(vm, d.sights_run, js.object_value(h)); ok && threw {
			complain(d, caught)
		}
		jobs_run(d)
	}
	if players_look(d) {
		jobs_run(d)
		told = true
	}
	return
}

// Calls the function of the observer that is `this` with what it has not heard yet.
@(private)
sight_run :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	h, _ := js.as_host(this)
	entries := sight_take(vm, this, {}) or_return
	return js.call(vm, slot(h, S_CALLBACK)^, this, entries, this)
}

@(private)
media_tell :: proc "contextless" (d: ^Dom, data: rawptr) -> bool {
	vm, h := &d.vm, (^js.Host)(data)
	js.keep(vm, js.object_value(h))
	matches := media_fits(d, h) or_return
	if matches == slot(h, 1)^ {
		return true
	}
	slot(h, 1)^ = matches
	type := text_value(vm, "change") or_return
	js.keep(vm, type)
	e := event_make(d, .Event, type, {.Ready, .Trusted}) or_return
	js.keep(vm, js.object_value(e))
	prop(vm, e, "matches", matches) or_return
	prop(vm, e, "media", slot(h, 0)^) or_return
	_ = dispatch(d, h, e) or_return
	return true
}

@(private)
sight_look :: proc "contextless" (d: ^Dom, data: rawptr) -> bool {
	vm, h := &d.vm, (^js.Host)(data)
	js.keep(vm, js.object_value(h))
	if d.sights_run == js.UNDEFINED {
		d.sights_run = native_make(d, sight_run) or_return
	}
	if what_of(h) == .Resizes {
		return sizes_look(d, h)
	}
	p := d.view
	root := p.view
	root_id := Id(0)
	if v := slot(h, S_ROOT)^; v != js.NULL {
		root_id, _ = node_in(d, v)
		has: bool
		root, _, has = page.place(p, root_id)
		if !has {
			return true
		}
	}
	buffer: [256]u8
	text, _ := name_take(js.as_string(slot(h, S_MARGIN)^), &buffer, true)
	sides, _ := margin_read(text)
	by: [4]f32
	for m, i in sides {
		by[i] = m.value / 100 * (root.h if i % 2 == 0 else root.w) if m.is_part else m.value * zoom_of(d)
	}
	root = {root.x - by[3], root.y - by[0], max(root.w + by[1] + by[3], 0), max(root.h + by[0] + by[2], 0)}

	targets, limits := (^js.Array)(js.as_object(slot(h, S_TARGETS)^)), (^js.Array)(js.as_object(slot(h, S_LIMITS)^))
	temps := vm.temps_count
	for i := 0; i + 2 < int(targets.count); i += 3 {
		vm.temps_count = temps
		id, _ := node_in(d, targets.items[i])
		r, steps, has := page.place(p, id)
		js.burn(vm, 4 + steps >> 3) or_return
		seen: layout.Rect
		touches := false
		if has {
			seen, touches = both(r, root)
			if touches && root_id == 0 {
				seen, touches = both(seen, page.clip_of(p, id))
			}
		}
		ratio := f64(0)
		if touches {
			ratio = min(f64(seen.w * seen.h) / f64(r.w * r.h), 1) if r.w * r.h > 0 else 1
		} else {
			seen = {}
		}
		index := 0
		if touches {
			for index < int(limits.count) {
				if one, _ := js.to_number(vm, limits.items[index]); one > ratio {
					break
				}
				index += 1
			}
		}
		is_in := touches && (index > 0 || limits.items[0] == js.int_value(0))
		now_ := js.count_value(2 * index + int(is_in))
		if targets.items[i + 1] == now_ {
			continue
		}
		targets.items[i + 1] = now_
		around := rect_value(d, root) or_return
		own := rect_value(d, r, has) or_return
		part := rect_value(d, seen, touches) or_return
		entry := record_new(d, .Seen_Entry, .Entry, &RECORD_CLASS, js.number_value(now(d)), around, own, part, js.bool_value(is_in), js.number_value(ratio), targets.items[i]) or_return
		js.array_push(vm, (^js.Array)(js.as_object(slot(h, S_ENTRIES)^)), js.object_value(entry)) or_return
	}
	return true
}

// What two rectangles have in common. They also touch if they only share an edge.
@(private)
both :: proc "contextless" (a, b: layout.Rect) -> (r: layout.Rect, touches: bool) {
	x, y := max(a.x, b.x), max(a.y, b.y)
	right, bottom := min(a.x + a.w, b.x + b.w), min(a.y + a.h, b.y + b.h)
	return {x, y, max(right - x, 0), max(bottom - y, 0)}, right >= x && bottom >= y
}

@(private)
sizes_look :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	vm, l := &d.vm, &d.view.l
	z := f64(zoom_of(d))
	pair :: proc "contextless" (vm: ^VM, w, h: f64) -> (v: Value, ok: bool) { // a list with one size in it
		one := js.vm_new_object(vm)
		(one != nil) or_return
		js.keep(vm, js.object_value(one))
		prop(vm, one, "inlineSize", js.number_value(w)) or_return
		prop(vm, one, "blockSize", js.number_value(h)) or_return
		list := js.array_of(vm, js.object_value(one))
		return js.keep(vm, js.object_value(list)) if list != nil else js.UNDEFINED, list != nil
	}
	targets := (^js.Array)(js.as_object(slot(h, S_TARGETS)^))
	temps := vm.temps_count
	for i := 0; i + 2 < int(targets.count); i += 3 {
		vm.temps_count = temps
		id, _ := node_in(d, targets.items[i])
		box, steps := layout.box_of(l, id)
		js.burn(vm, 4 + steps >> 3) or_return
		x, y, w, high, outer_w, outer_h: f64
		if box != 0 {
			b := &l.boxes[box]
			s := &l.c.styles[b.style]
			x, y = f64(b.pad[.Left] - s.length[.Border_Left_Width].px) / z, f64(b.pad[.Top] - s.length[.Border_Top_Width].px) / z
			outer_w, outer_h = f64(b.w) / z, f64(b.h) / z
			w, high = max(outer_w - f64(b.pad[.Left] + b.pad[.Right]) / z, 0), max(outer_h - f64(b.pad[.Top] + b.pad[.Bottom]) / z, 0)
		}
		if targets.items[i + 1] == js.number_value(w) && targets.items[i + 2] == js.number_value(high) {
			continue
		}
		targets.items[i + 1], targets.items[i + 2] = js.number_value(w), js.number_value(high)
		proto := proto_of(d, .Dom_Rect) or_return
		content := rect_on(d, proto, x, y, w, high) or_return
		outer := pair(vm, outer_w, outer_h) or_return
		inner := pair(vm, w, high) or_return
		fine := pair(vm, w * z, high * z) or_return
		entry := record_new(d, .Resized_Entry, .Entry, &RECORD_CLASS, targets.items[i], content, outer, inner, fine) or_return
		js.array_push(vm, (^js.Array)(js.as_object(slot(h, S_ENTRIES)^)), js.object_value(entry)) or_return
	}
	return true
}
