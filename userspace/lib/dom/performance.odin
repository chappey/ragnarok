package dom

import "lib:js"

/*
`performance`: marks that a script sets, the time between them, and when the page came. https://www.w3.org/TR/user-timing/
https://www.w3.org/TR/navigation-timing-2/ Left out: PerformanceObserver, the parts of a page, and how long the server took,
which is 0 as for what a browser does not want to tell.
*/

@(private)
MARKS_MOST :: 1000 // our choice: later ones are given back to the script, but not kept

@(private)
performance_now :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return js.number_value(now(of(vm))), true
}

// When the page began, in milliseconds since 1970
@(private)
time_origin :: proc "contextless" (d: ^Dom) -> f64 {
	return f64(d.vm.clock(d.vm.clock_user_ptr) if d.vm.clock != nil else 0) - now(d)
}

@(private)
performance_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	switch js.as_int(vm.callee.data[0]) {
	case 0: return js.number_value(time_origin(d)), true
	case 1: // https://www.w3.org/TR/navigation-timing-2/#the-performancetiming-interface
		h := js.vm_new_object(vm)
		(h != nil) or_return
		js.keep(vm, js.object_value(h))
		origin := time_origin(d)
		for name in ([?]string{"navigationStart", "fetchStart", "domainLookupStart", "domainLookupEnd", "connectStart", "connectEnd", "requestStart", "responseStart", "responseEnd", "domLoading"}) {
			prop(vm, h, name, js.number_value(origin)) or_return
		}
		for name, i in ([?]string{"domInteractive", "domContentLoadedEventStart", "domContentLoadedEventEnd", "domComplete", "loadEventStart", "loadEventEnd"}) {
			at := d.times[0 if i < 3 else 1]
			prop(vm, h, name, js.number_value(origin + at if at > 0 else 0)) or_return
		}
		return js.object_value(h), true
	case 2:
		h := js.vm_new_object(vm)
		(h != nil) or_return
		js.keep(vm, js.object_value(h))
		prop(vm, h, "type", js.int_value(0)) or_return
		prop(vm, h, "redirectCount", js.int_value(0)) or_return
		return js.object_value(h), true
	}
	return
}

@(private)
entry_make :: proc "contextless" (vm: ^VM, name, type: Value, start, duration: f64, detail: Value) -> (h: ^js.Host, ok: bool) {
	h = js.vm_new_object(vm)
	(h != nil) or_return
	js.keep(vm, js.object_value(h))
	prop(vm, h, "name", name) or_return
	prop(vm, h, "entryType", type) or_return
	prop(vm, h, "startTime", js.number_value(start)) or_return
	prop(vm, h, "duration", js.number_value(duration)) or_return
	return h, detail == js.UNDEFINED || prop(vm, h, "detail", detail)
}

@(private)
entry_keep :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	if d.marks == nil {
		d.marks = js.array_new(&d.vm)
		(d.marks != nil) or_return
	}
	return d.marks.count >= MARKS_MOST || js.array_push(&d.vm, d.marks, js.object_value(h))
}

@(private)
navigation_entry :: proc "contextless" (d: ^Dom) -> (h: ^js.Host, ok: bool) {
	vm := &d.vm
	name := text_value(vm, d.address) or_return
	js.keep(vm, name)
	type := text_value(vm, "navigation") or_return
	js.keep(vm, type)
	h = entry_make(vm, name, type, 0, d.times[1], js.UNDEFINED) or_return
	how := text_value(vm, "navigate") or_return
	prop(vm, h, "type", how) or_return
	prop(vm, h, "nextHopProtocol", vm.names[.Empty]) or_return
	for zero in ([?]string{"redirectCount", "redirectStart", "redirectEnd", "fetchStart", "domainLookupStart", "domainLookupEnd", "connectStart", "secureConnectionStart",
		"connectEnd", "requestStart", "responseStart", "responseEnd", "unloadEventStart", "unloadEventEnd", "transferSize", "encodedBodySize", "decodedBodySize", "activationStart"}) {
		prop(vm, h, zero, js.int_value(0)) or_return
	}
	for one, i in ([?]string{"domInteractive", "domContentLoadedEventStart", "domContentLoadedEventEnd", "domComplete", "loadEventStart", "loadEventEnd"}) {
		prop(vm, h, one, js.number_value(d.times[0 if i < 3 else 1])) or_return
	}
	return h, true
}

@(private)
entry_text :: proc "contextless" (vm: ^VM, h: Value, name: string) -> (s: ^js.String, ok: bool) {
	v := option_get(vm, h, name) or_return
	if !js.is_string(v) {
		return js.as_string(vm.names[.Empty]), true
	}
	return js.as_string(v), true
}

@(private)
entries :: proc "contextless" (d: ^Dom, name, type: Value) -> (result: Value, ok: bool) {
	vm := &d.vm
	list := js.array_new(vm)
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	wants: [2]^js.String
	for v, i in ([2]Value{name, type}) {
		if v != js.UNDEFINED {
			wants[i] = js.to_string(vm, v) or_return
			js.keep(vm, js.string_value(wants[i]))
		}
	}
	page := navigation_entry(d) or_return
	temps := vm.temps_count
	count := int(d.marks.count) if d.marks != nil else 0
	for i in -1 ..< count {
		one := js.object_value(page) if i < 0 else d.marks.items[i]
		fits := true
		for want, j in wants {
			if want != nil {
				s := entry_text(vm, one, "name" if j == 0 else "entryType") or_return
				fits &&= js.string_equal(vm, s, want)
			}
		}
		if fits {
			js.array_push(vm, list, one) or_return
		}
		vm.temps_count = temps
		js.burn(vm, 1) or_return
	}
	return js.object_value(list), true
}

@(private)
performance_entries :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return entries(of(vm), js.UNDEFINED, js.UNDEFINED)
}

@(private)
performance_by_name :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	return entries(of(vm), args[0], js.arg(args, 1))
}

@(private)
performance_by_type :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	return entries(of(vm), js.UNDEFINED, args[0])
}

@(private)
performance_mark :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d := of(vm)
	name := js.string_value(arg_string(vm, args, 0) or_return)
	start, detail := now(d), js.NULL
	if options := js.arg(args, 1); js.is_object(options) {
		if v := option_get(vm, options, "startTime") or_return; v != js.UNDEFINED {
			start = js.to_number(vm, v) or_return
		}
		if v := option_get(vm, options, "detail") or_return; v != js.UNDEFINED {
			detail = v
		}
	}
	type := text_value(vm, "mark") or_return
	js.keep(vm, type)
	h := entry_make(vm, name, type, start, 0, detail) or_return
	return js.object_value(h), entry_keep(d, h)
}

// A time, or the last mark with that name
@(private)
mark_time :: proc "contextless" (d: ^Dom, v: Value) -> (at: f64, ok: bool) {
	vm := &d.vm
	if js.is_number(v) {
		return js.to_number(vm, v)
	}
	name := js.to_string(vm, v) or_return
	js.keep(vm, js.string_value(name))
	for i := int(d.marks.count) - 1 if d.marks != nil else -1; i >= 0; i -= 1 {
		one := d.marks.items[i]
		s := entry_text(vm, one, "name") or_return
		type := entry_text(vm, one, "entryType") or_return
		js.burn(vm, 1) or_return
		if js.string_equal(vm, s, name) && js.string_text(type, nil) == "mark" {
			return js.to_number(vm, option_get(vm, one, "startTime") or_return)
		}
	}
	if text := js.string_utf8(vm, name) or_return; text == "navigationStart" || text == "fetchStart" {
		return 0, true
	}
	return 0, throw_dom(d, .Syntax, "There is no mark with that name")
}

@(private)
performance_measure :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d := of(vm)
	name := js.string_value(arg_string(vm, args, 0) or_return)
	from, to, duration, detail := js.arg(args, 1), js.arg(args, 2), js.UNDEFINED, js.NULL
	if options := from; js.is_object(options) {
		from = option_get(vm, options, "start") or_return
		to = option_get(vm, options, "end") or_return
		duration = option_get(vm, options, "duration") or_return
		if v := option_get(vm, options, "detail") or_return; v != js.UNDEFINED {
			detail = v
		}
	}
	start, end, long: f64
	if duration != js.UNDEFINED {
		long = js.to_number(vm, duration) or_return
	}
	switch {
	case to != js.UNDEFINED: end = mark_time(d, to) or_return
	case from != js.UNDEFINED && duration != js.UNDEFINED: end = (mark_time(d, from) or_return) + long
	case: end = now(d)
	}
	switch {
	case from != js.UNDEFINED: start = mark_time(d, from) or_return
	case duration != js.UNDEFINED: start = end - long
	}
	type := text_value(vm, "measure") or_return
	js.keep(vm, type)
	h := entry_make(vm, name, type, start, end - start, detail) or_return
	return js.object_value(h), entry_keep(d, h)
}

@(private)
entries_clear :: proc "contextless" (vm: ^VM, args: []Value, type: string) -> (result: Value, ok: bool) {
	d := of(vm)
	if d.marks == nil {
		return js.UNDEFINED, true
	}
	name: ^js.String
	if v := js.arg(args, 0); v != js.UNDEFINED {
		name = arg_string(vm, args, 0) or_return
	}
	count := u32(0)
	temps := vm.temps_count
	for i in 0 ..< d.marks.count {
		one := d.marks.items[i]
		s := entry_text(vm, one, "name") or_return
		kind := entry_text(vm, one, "entryType") or_return
		if js.string_text(kind, nil) != type || name != nil && !js.string_equal(vm, s, name) {
			d.marks.items[count] = one
			count += 1
		}
		vm.temps_count = temps
	}
	d.marks.count, d.marks.length = count, count
	return js.UNDEFINED, true
}

@(private)
performance_clear_marks :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return entries_clear(vm, args, "mark")
}

@(private)
performance_clear_measures :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return entries_clear(vm, args, "measure")
}
