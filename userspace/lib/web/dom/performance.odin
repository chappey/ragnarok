package dom

import "lib:web/js"

/*
`performance`: marks that a script sets, the time between them, and when the page came. https://www.w3.org/TR/user-timing/
https://www.w3.org/TR/navigation-timing-2/ https://www.w3.org/TR/performance-timeline/
Left out: the parts of a page, when something was painted, and how long the server took, which is 0 as for what a browser
does not want to tell.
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
	which := Interface.Performance_Navigation
	switch js.string_text(js.as_string(type), nil) {
	case "mark":    which = .Performance_Mark
	case "measure": which = .Performance_Measure
	}
	h = js.vm_new_object(vm, proto_of(of(vm), which) or_return)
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
	if d.marks.count < MARKS_MOST {
		js.array_push(&d.vm, d.marks, js.object_value(h)) or_return
	}
	return entry_tell(d, js.object_value(h))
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
entries :: proc "contextless" (d: ^Dom, from: ^js.Array, name, type: Value) -> (result: Value, ok: bool) {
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
	temps := vm.temps_count
	for i in 0 ..< int(from.count) {
		one := from.items[i]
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

// All that there are, with the one for the page
@(private)
entries_all :: proc "contextless" (d: ^Dom) -> (list: ^js.Array, ok: bool) {
	page := navigation_entry(d) or_return
	list = js.array_of(&d.vm, js.object_value(page))
	(list != nil) or_return
	js.keep(&d.vm, js.object_value(list))
	if d.marks != nil {
		js.burn(&d.vm, int(d.marks.count) >> 4) or_return
		js.array_push_all(&d.vm, list, ..d.marks.items[:d.marks.count]) or_return
	}
	return list, true
}

@(private)
performance_entries :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return entries(of(vm), entries_all(of(vm)) or_return, js.UNDEFINED, js.UNDEFINED)
}

@(private)
performance_by_name :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	return entries(of(vm), entries_all(of(vm)) or_return, args[0], js.arg(args, 1))
}

@(private)
performance_by_type :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	return entries(of(vm), entries_all(of(vm)) or_return, js.UNDEFINED, args[0])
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

// -- PerformanceObserver --

@(private, rodata)
ENTRY_TYPES := [?]string{"mark", "measure", "navigation"}

// The slots of its record: what to call, a bit for each of ENTRY_TYPES that it wants, and what it was not told yet, or UNDEFINED
@(private)
W_CALLBACK, W_TYPES, W_ENTRIES :: 0, 1, 2

@(private)
watcher_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := proto_for_new(vm) or_return
	if !js.is_callable(js.arg(args, 0)) {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a function")
	}
	h := record_on(of(vm), proto, .Watcher, &RECORD_CLASS, args[0], js.int_value(0), js.UNDEFINED) or_return
	return js.object_value(h), true
}

@(private)
watcher_types :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	list := js.array_new(vm)
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	for name in ENTRY_TYPES {
		js.array_push(vm, list, js.key_of(vm, name) or_return) or_return
	}
	return js.object_value(list), true
}

@(private="file")
type_bit :: proc "contextless" (vm: ^VM, v: Value) -> (bit: i32, ok: bool) {
	s := js.to_string(vm, v) or_return
	js.keep(vm, js.string_value(s))
	text := js.string_utf8(vm, s) or_return
	for name, i in ENTRY_TYPES {
		if name == text {
			return 1 << uint(i), true
		}
	}
	return 0, true
}

// Those that it does not know are passed over. https://www.w3.org/TR/performance-timeline/#dom-performanceobserver-observe
@(private)
watcher_observe :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Watcher) or_return
	options := js.arg(args, 0)
	if !js.is_object(options) {
		return js.UNDEFINED, js.throw_type(vm, "Neither entryTypes nor type is there")
	}
	several, one := option_get(vm, options, "entryTypes") or_return, js.UNDEFINED
	js.keep(vm, several)
	one = option_get(vm, options, "type") or_return
	js.keep(vm, one)
	if (several == js.UNDEFINED) == (one == js.UNDEFINED) {
		return js.UNDEFINED, js.throw_type(vm, "Either entryTypes or type has to be there")
	}
	types: i32
	if several != js.UNDEFINED {
		list := js.list_from(vm, several) or_return
		js.keep(vm, js.object_value(list))
		for i := u32(0); i < list.count; i += 1 {
			types |= type_bit(vm, list.items[i]) or_return
		}
	} else {
		types = type_bit(vm, one) or_return
	}
	if types == 0 {
		return js.UNDEFINED, true
	}
	is_new := int_of(h, W_TYPES) == 0
	slot(h, W_TYPES)^ = js.int_value(types | (i32(int_of(h, W_TYPES)) if one != js.UNDEFINED else 0))
	if is_new {
		if d.watchers == nil {
			d.watchers = js.array_new(vm)
			(d.watchers != nil) or_return
		}
		js.array_push(vm, d.watchers, this) or_return
	}
	if one == js.UNDEFINED || !js.to_boolean(option_get(vm, options, "buffered") or_return) {
		return js.UNDEFINED, true
	}
	all := entries_all(d) or_return
	for i in 0 ..< int(all.count) {
		if i > 0 || d.state == .Complete { // the one for the page comes when all of it is there
			watcher_add(d, h, all.items[i], types) or_return
		}
	}
	return js.UNDEFINED, true
}

@(private="file")
watcher_add :: proc "contextless" (d: ^Dom, h: ^js.Host, entry: Value, types: i32) -> bool {
	vm := &d.vm
	js.burn(vm, 1) or_return
	temps := vm.temps_count
	bit := type_bit(vm, js.string_value(entry_text(vm, entry, "entryType") or_return)) or_return
	vm.temps_count = temps
	if types & bit == 0 {
		return true
	}
	if slot(h, W_ENTRIES)^ == js.UNDEFINED {
		list := js.array_new(vm)
		(list != nil) or_return
		slot(h, W_ENTRIES)^ = js.object_value(list)
		_ = later(d, watcher_run, js.object_value(h)) or_return
	}
	list := (^js.Array)(js.as_object(slot(h, W_ENTRIES)^))
	return list.count >= MARKS_MOST || js.array_push(vm, list, entry)
}

// Tells all that want it of a new one. In a native.
@(private)
entry_tell :: proc "contextless" (d: ^Dom, entry: Value) -> bool {
	for i := 0; d.watchers != nil && i < int(d.watchers.count); i += 1 {
		h, _ := js.as_host(d.watchers.items[i])
		watcher_add(d, h, entry, i32(int_of(h, W_TYPES))) or_return
	}
	return true
}

@(private)
watcher_run :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	h, _ := js.as_host(args[0])
	waiting := slot(h, W_ENTRIES)^
	if waiting == js.UNDEFINED {
		return js.UNDEFINED, true
	}
	js.keep(vm, waiting)
	slot(h, W_ENTRIES)^ = js.UNDEFINED
	list := record_new(d, .Performance_List, .Watched, &RECORD_CLASS, waiting) or_return
	js.keep(vm, js.object_value(list))
	more := js.vm_new_object(vm)
	(more != nil) or_return
	js.keep(vm, js.object_value(more))
	prop(vm, more, "droppedEntriesCount", js.int_value(0)) or_return
	return js.call(vm, slot(h, W_CALLBACK)^, args[0], js.object_value(list), args[0], js.object_value(more))
}

@(private)
watcher_disconnect :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Watcher) or_return
	slot(h, W_TYPES)^, slot(h, W_ENTRIES)^ = js.int_value(0), js.UNDEFINED
	count := u32(0)
	for i := u32(0); d.watchers != nil && i < d.watchers.count; i += 1 {
		if d.watchers.items[i] != this {
			d.watchers.items[count] = d.watchers.items[i]
			count += 1
		}
	}
	if d.watchers != nil {
		d.watchers.count, d.watchers.length = count, count
	}
	return js.UNDEFINED, true
}

@(private)
watcher_take :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Watcher) or_return
	result = slot(h, W_ENTRIES)^
	slot(h, W_ENTRIES)^ = js.UNDEFINED
	if result == js.UNDEFINED {
		list := js.array_new(vm)
		return js.object_value(list), list != nil
	}
	return result, true
}

@(private)
watched_entries :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Watched) or_return
	return entries(d, (^js.Array)(js.as_object(slot(h, 0)^)), js.UNDEFINED, js.UNDEFINED)
}

@(private)
watched_by_name :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Watched) or_return
	need(vm, args, 1) or_return
	return entries(d, (^js.Array)(js.as_object(slot(h, 0)^)), args[0], js.arg(args, 1))
}

@(private)
watched_by_type :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Watched) or_return
	need(vm, args, 1) or_return
	return entries(d, (^js.Array)(js.as_object(slot(h, 0)^)), js.UNDEFINED, args[0])
}

@(private)
entry_json :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	h := js.vm_new_object(vm)
	(h != nil) or_return
	js.keep(vm, js.object_value(h))
	for name in ([4]string{"name", "entryType", "startTime", "duration"}) {
		prop(vm, h, name, option_get(vm, this, name) or_return) or_return
	}
	return js.object_value(h), true
}

@(private, rodata)
WATCHER_METHODS := [?]js.Method{{"disconnect", watcher_disconnect, 0}, {"observe", watcher_observe, 0}, {"takeRecords", watcher_take, 0}}
@(private)
WATCHER_STATICS := [?]js.Accessor_Row{{"supportedEntryTypes", watcher_types, nil, 0}}
@(private, rodata)
WATCHED_METHODS := [?]js.Method{{"getEntries", watched_entries, 0}, {"getEntriesByName", watched_by_name, 1}, {"getEntriesByType", watched_by_type, 1}}
@(private, rodata)
ENTRY_METHODS := [?]js.Method{{"toJSON", entry_json, 0}}
