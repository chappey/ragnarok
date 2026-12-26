package tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:js"

/*
What lib:js gives to a host with objects of its own: userspace/lib/js/host.odin. The host here is a small page. It has boxes
with names, in the order in which a script sees them as `boxes`, and each has notes, as `dataset` is. A box in the script is
a wrapper, made when it is asked for, which the collector may take if nobody could notice.
*/

@(private="file")
Note :: struct {
	key, value: [16]u8,
}

@(private="file")
Box :: struct {
	name:    string,
	is_in:   bool, // in the page. If not, only the script has it
	wrapper: ^js.Host, // or nil
	notes:   [4]Note,
}

@(private="file")
vm: js.VM
@(private="file")
memory: [4 << 20]u8
@(private="file")
printed: strings.Builder
@(private="file")
boxes: [8]Box
@(private="file")
order: [dynamic; 8]int // of the boxes that are in the page
@(private="file")
listener: js.Value // called when a note changes. It is a global variable too, so nothing else has to keep it.
@(private="file")
traced, made: int
@(private="file")
traced_at: u32

@(private="file")
print :: proc "contextless" (user_ptr: rawptr, level: js.Console_Level, text: string) {
	context = runtime.default_context()
	fmt.sbprintf(&printed, "%s;", text)
}

@(private="file")
uncaught :: proc "contextless" (vm: ^js.VM, user_ptr: rawptr, caught: js.Caught) {
	context = runtime.default_context()
	fmt.sbprintf(&printed, "uncaught %s in %d;", js.string_text(js.to_string(vm, caught.value) or_else nil, make([]u8, 64, context.temp_allocator)), caught.line)
	js.vm_eval(vm, "throw 'in telling'") // which nobody hears of
}

@(private="file")
run :: proc(source: string) -> string {
	strings.builder_reset(&printed)
	_, error := js.vm_eval(&vm, source)
	if error == .None {
		error = js.vm_drain_microtasks(&vm)
	}
	if error != .None {
		text := js.vm_error_text(&vm, make([]u8, 256, context.temp_allocator))
		fmt.sbprint(&printed, text)
	}
	return strings.clone(strings.to_string(printed), context.temp_allocator)
}

@(private="file")
start :: proc(t: ^testing.T, size := len(memory)) {
	testing.expect(t, js.vm_init(&vm, memory[:size], 1))
	boxes, order, listener, traced, made, traced_at = {}, {}, js.UNDEFINED, 0, 0, max(u32)
	for name, i in ([4]string{"alpha", "beta", "item", "delta"}) {
		boxes[i] = {name = name, is_in = true}
		append(&order, i)
	}
	vm.console, vm.host_roots, vm.host_sweep = print, page_roots, page_sweep
	// What a name means that is no variable. It is above the global object, as in a browser.
	page := js.vm_new_object(&vm, nil, nil, 0, &PAGE)
	testing.expect(t, page != nil && js.vm_set_proto(&vm, vm.global, page))
	list := js.vm_new_object(&vm, class_proto(&BOXES), nil, 1, &LIST)
	testing.expect(t, js.vm_set_prop(&vm, js.vm_global(&vm), "boxes", js.object_value(list)) == .None)
	for class in ([]^js.Class{&THING, &BOX, &BOXES}) {
		testing.expect(t, js.vm_define_class(&vm, class))
	}
	js.vm_define_native(&vm, nil, "gc", collect)
	js.vm_define_native(&vm, nil, "remove", box_remove)
	js.vm_define_native(&vm, nil, "tell", tell)
	js.vm_define_native(&vm, nil, "later", later)
	strings.builder_reset(&printed)
	js.vm_eval(&vm, "var log = (...a) => console.log(a.map(String).join(' ')), fails = f => { try { f() } catch (e) { return e.name || e } return 'no error' }")
}

@(private="file")
class_proto :: proc "contextless" (class: ^js.Class) -> ^js.Object {
	_, proto, _ := js.vm_class(&vm, class)
	return proto
}

// -- Boxes --

@(private="file")
box_value :: proc "contextless" (index: int) -> (v: js.Value, ok: bool) {
	box := &boxes[index]
	if box.wrapper == nil {
		proto := class_proto(&BOX)
		(proto != nil) or_return
		box.wrapper = js.vm_new_object(&vm, proto, rawptr(uintptr(index)), 2, &BOX_CLASS)
		(box.wrapper != nil) or_return
		made += 1
	}
	return js.object_value(box.wrapper), true
}

@(private="file")
this_box :: proc "contextless" (vm: ^js.VM, this: js.Value) -> (index: int, ok: bool) {
	h, is_host := js.as_host(this)
	if !is_host || h.tag != 2 {
		return 0, js.throw_type(vm, "not a box")
	}
	return int(uintptr(h.user_data)), true
}

@(private="file")
box_get :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	index := this_box(vm, this) or_return
	switch js.as_int(vm.callee.data[0]) {
	case 0:
		s := js.string_new(vm, boxes[index].name)
		return js.string_value(s), s != nil
	case 1:
		return js.int_value(i32(index)), true
	}
	h := js.vm_new_object(vm, nil, rawptr(uintptr(index)), 3, &NOTES)
	return js.object_value(h), h != nil
}

@(private="file")
box_make :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	proto := js.vm_proto_for_new(vm) or_return
	h := js.vm_new_object(vm, proto, rawptr(uintptr(7)), 2, &BOX_CLASS)
	return js.object_value(h), h != nil
}

@(private="file")
box_shout :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	this_box(vm, this) or_return
	return js.arg(args, 0), true
}

@(private="file")
box_remove :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	index := int(js.to_number(vm, js.arg(args, 0)) or_return)
	for at, i in order {
		if at == index {
			context = runtime.default_context()
			ordered_remove(&order, i)
			boxes[index].is_in = false
			break
		}
	}
	return {}, true
}

@(private="file")
collect :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	js.vm_gc(vm)
	return {}, true
}

// Calls each argument, whatever the ones before threw.
@(private="file")
tell :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	threw := 0
	for f, i in args {
		_, caught, has := js.vm_call_guarded(vm, f, this, js.int_value(i32(i))) or_return
		if has {
			threw += 1
			context = runtime.default_context()
			fmt.sbprintf(&printed, "line %d;", caught.line)
		}
	}
	return js.int_value(i32(threw)), js.vm_stack_left(vm) > 0 && js.vm_stack_left(vm) < vm.stack_bytes
}

@(private="file")
later :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	return {}, js.vm_queue_microtask(vm, js.arg(args, 0), ..args[min(1, len(args)):])
}

// -- The classes --

@(private="file")
THING := js.Class{name = "Thing", constants = CONSTANTS[:], methods = THING_METHODS[:]}
@(private="file")
BOX := js.Class{name = "Box", parent = &THING, make = box_make, arity = 2, accessors = BOX_ROWS[:], statics = BOX_STATICS[:]}
@(private="file")
BOXES := js.Class{name = "Boxes", methods = BOXES_METHODS[:], accessors = BOXES_ROWS[:], lists = .All}
@(private="file")
CONSTANTS := [?]js.Constant{{"SMALL", 1}, {"LARGE", 2}}
@(private="file")
THING_METHODS := [?]js.Method{{"shout", box_shout, 1}}
@(private="file")
BOX_STATICS := [?]js.Method{{"collect", collect, 0}}
@(private="file")
BOXES_METHODS := [?]js.Method{{"item", list_item, 1}}
@(private="file")
BOXES_ROWS := [?]js.Accessor_Row{{"length", list_length, nil, 0}}
@(private="file")
BOX_ROWS := [?]js.Accessor_Row{{"name", box_get, nil, 0}, {"index", box_get, nil, 1}, {"notes", box_get, nil, 2}}

// -- What has properties of the host --

@(private="file")
LIST := js.Host_Class{find = list_find, keys = list_keys, names_behind = true}
@(private="file")
NOTES := js.Host_Class{find = note_find, put = note_put, remove = note_remove, keys = note_keys}
@(private="file")
BOX_CLASS := js.Host_Class{trace = box_trace}
@(private="file")
PAGE := js.Host_Class{find = page_find}

@(private="file")
list_find :: proc "contextless" (vm: ^js.VM, h: ^js.Host, key: js.Value) -> (value: js.Value, flags: js.Property_Flags, has, ok: bool) {
	if js.is_int(key) {
		if index := int(js.as_int(key)); index < len(order) {
			value = box_value(order[index]) or_return
			return value, {.Enumerable, .Configurable}, true, true
		}
		return {}, {}, false, true
	}
	buffer: [64]u8
	for index in order {
		if boxes[index].name == js.string_text(js.as_string(key), buffer[:]) {
			value = box_value(index) or_return
			return value, {.Configurable}, true, true
		}
	}
	return {}, {}, false, true
}

@(private="file")
list_keys :: proc "contextless" (vm: ^js.VM, h: ^js.Host, list: ^js.Array, all: bool) -> bool {
	for i in 0 ..< len(order) {
		js.array_push(vm, list, js.int_value(i32(i))) or_return
	}
	for i in 0 ..< (len(order) if all else 0) {
		s := js.string_new(vm, boxes[order[i]].name)
		(s != nil && js.array_push(vm, list, js.string_value(s))) or_return
	}
	return true
}

@(private="file")
list_length :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	return js.int_value(i32(len(order))), true
}

@(private="file")
list_item :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	index := int(js.to_number(vm, js.arg(args, 0)) or_return)
	if index < 0 || index >= len(order) {
		return js.NULL, true
	}
	return box_value(order[index])
}

@(private="file")
text_copy :: proc "contextless" (to: ^[16]u8, s: ^js.String) {
	buffer: [64]u8
	copy(to[:], js.string_text(s, buffer[:]))
}

@(private="file")
note_at :: proc "contextless" (h: ^js.Host, key: js.Value) -> ^Note {
	buffer: [16]u8
	if js.is_string(key) {
		text_copy(&buffer, js.as_string(key))
	}
	for &note in boxes[int(uintptr(h.user_data))].notes {
		if note.key == buffer && buffer != {} {
			return &note
		}
	}
	return nil
}

@(private="file")
note_find :: proc "contextless" (vm: ^js.VM, h: ^js.Host, key: js.Value) -> (value: js.Value, flags: js.Property_Flags, has, ok: bool) {
	note := note_at(h, key)
	if note == nil {
		return {}, {}, false, true
	}
	s := js.string_new(vm, strings.truncate_to_byte(string(note.value[:]), 0))
	return js.string_value(s), js.PLAIN, true, s != nil
}

@(private="file")
note_put :: proc "contextless" (vm: ^js.VM, h: ^js.Host, key, value: js.Value) -> (taken, ok: bool) {
	if !js.is_string(key) {
		return false, true
	}
	text := js.to_string(vm, value) or_return // may run a script, so the note is looked for after it
	note := note_at(h, key)
	if note == nil {
		for &free in boxes[int(uintptr(h.user_data))].notes {
			if free.key == {} {
				note = &free
				text_copy(&note.key, js.as_string(key))
				break
			}
		}
	}
	if note == nil {
		return false, js.throw_range(vm, "too many notes")
	}
	note.value = {}
	text_copy(&note.value, text)
	if listener != js.UNDEFINED {
		_, _, _ = js.vm_call_guarded(vm, listener, js.UNDEFINED) or_return
	}
	return true, true
}

@(private="file")
note_remove :: proc "contextless" (vm: ^js.VM, h: ^js.Host, key: js.Value) -> (taken, deleted, ok: bool) {
	note := note_at(h, key)
	if note == nil {
		return false, false, true
	}
	note^ = {}
	return true, true, true
}

@(private="file")
note_keys :: proc "contextless" (vm: ^js.VM, h: ^js.Host, list: ^js.Array, all: bool) -> bool {
	for &note in boxes[int(uintptr(h.user_data))].notes {
		if note.key != {} {
			s := js.string_new(vm, strings.truncate_to_byte(string(note.key[:]), 0))
			(s != nil && js.array_push(vm, list, js.string_value(s))) or_return
		}
	}
	return true
}

@(private="file")
page_find :: proc "contextless" (vm: ^js.VM, h: ^js.Host, key: js.Value) -> (value: js.Value, flags: js.Property_Flags, has, ok: bool) {
	if !js.is_string(key) {
		return {}, {}, false, true
	}
	value, _, has, ok = list_find(vm, h, key)
	return value, {.Writable, .Configurable}, has, ok
}

// -- What is kept: a box in the page as long as a script could notice that it is another one --

@(private="file")
page_roots :: proc "contextless" (vm: ^js.VM, user_ptr: rawptr) {
	page_mark(vm)
}

@(private="file")
page_mark :: proc "contextless" (vm: ^js.VM) {
	if traced_at == vm.collections {
		return
	}
	traced_at = vm.collections
	for box in boxes {
		if box.is_in && box.wrapper != nil && js.vm_would_miss(box.wrapper, box.wrapper.proto) {
			js.vm_mark(vm, js.object_value(box.wrapper))
		}
	}
}

@(private="file")
box_trace :: proc "contextless" (vm: ^js.VM, h: ^js.Host) {
	traced += 1
	page_mark(vm)
}

@(private="file")
page_sweep :: proc "contextless" (vm: ^js.VM, user_ptr: rawptr) {
	for &box in boxes {
		if box.wrapper != nil && !js.vm_is_marked(vm, js.object_value(box.wrapper)) {
			box.wrapper = nil
		}
	}
}

@(private="file")
prints :: proc(t: ^testing.T, source, expected: string, loc := #caller_location) {
	start(t)
	got := run(source)
	testing.expectf(t, got == expected, "%s\n  gave %q\n  not  %q", source, got, expected, loc = loc)
}

// -- Tests --

@(test)
js_host_lists :: proc(t: ^testing.T) {
	prints(t, "log(boxes[1].name, boxes[9], 1 in boxes, 9 in boxes, boxes.beta === boxes[1], boxes.hasOwnProperty('beta'), typeof boxes.item, 'item' in boxes, boxes.nothing)", "beta undefined true false true true function true undefined;")
	prints(t, "var seen = []; for (var k in boxes) seen.push(k); log(seen, Object.keys(boxes), Object.getOwnPropertyNames(boxes)); log([...boxes].map(b => b.name), Array.prototype.slice.call(boxes).length)", "0,1,2,3,item,length,entries,forEach,keys,values 0,1,2,3 0,1,2,3,alpha,beta,delta;alpha,beta,item,delta 4;")
	prints(t, "var d = Object.getOwnPropertyDescriptor(boxes, 0); log(d.value === boxes[0], d.writable, d.enumerable, d.configurable); boxes[0] = 5; boxes.beta = 6; log(boxes[0].name, boxes.beta.name, fails(() => { 'use strict'; boxes[0] = 5 }), fails(() => Object.defineProperty(boxes, 0, {value: 1})))", "true false true true;alpha beta TypeError TypeError;")
	prints(t, "log(delete boxes[0], delete boxes.beta, delete boxes[7], fails(() => { 'use strict'; delete boxes[0] }), fails(() => Object.freeze(boxes)), fails(() => Object.preventExtensions(boxes)), Object.isFrozen(boxes))", "false false true TypeError TypeError TypeError false;")
	prints(t, "boxes.own = 1; boxes[20] = 2; Boxes.prototype.delta = 'above'; log(boxes.own, boxes[20], boxes.delta, Object.keys(boxes), JSON.stringify({...boxes}).length > 10, boxes.hasOwnProperty('delta'))", "1 2 above 0,1,2,3,20,own true false;")
}

@(test)
js_host_puts :: proc(t: ^testing.T) {
	prints(t, "var n = boxes[0].notes; n.a = 1; n['b'] = {toString() { return 'two' }}; log(n.a === '1', boxes[0].notes.b, Object.keys(n), JSON.stringify(n), 'a' in n, delete n.a, 'a' in n, n.a); Object.defineProperty(n, 'c', {value: 3, writable: true, enumerable: true, configurable: true}); log(boxes[0].notes.c, JSON.stringify({...n}))", "true two a,b {\"a\":\"1\",\"b\":\"two\"} true true false undefined;3 {\"c\":\"3\",\"b\":\"two\"};")
	prints(t, "var n = boxes[0].notes; n[Symbol.iterator] = 1; n[3] = 4; log(n[3], boxes[0].notes[3], n[Symbol.iterator], fails(() => { for (var i = 0; i < 9; i++) n['k' + i] = i }), fails(() => { n.x = {toString() { throw 'own' }} }), Object.create(n).k0)", "4 undefined 1 RangeError own 0;")
	prints(t, "Object.setPrototypeOf(boxes, boxes[0].notes); boxes[0].notes.up = 1; log(boxes.up, fails(() => Object.setPrototypeOf(boxes[0].notes, null))); var o = Object.create(boxes[0].notes); o.up = 2; log(o.up, boxes[0].notes.up)", "1 no error;2 1;")
}

// What a Proxy stands for is none of the host: only the script sees through it.
@(test)
js_host_behind_a_proxy :: proc(t: ^testing.T) {
	prints(t, "var p = new Proxy(boxes[0], {}), n = new Proxy(boxes[0].notes, {}), l = new Proxy(boxes, {}); log(fails(() => p.name), fails(() => p.shout('x')), fails(() => Object.getOwnPropertyDescriptor(Box.prototype, 'index').get.call(p)), p instanceof Box, Reflect.get(boxes[0], 'name', boxes[1]), new Proxy(boxes[0], {get: (t, k) => t[k]}).name); n.a = 1; log(n.a === '1', boxes[0].notes.a, 'a' in n, Object.keys(n), delete n.a, boxes[0].notes.a); log(l[1].name, 9 in l, l.beta === boxes[1], Object.keys(l), fails(() => { 'use strict'; l[0] = 1 }), Reflect.set(boxes, 0, 1), Reflect.defineProperty(boxes, 0, {value: 1}), Reflect.deleteProperty(boxes, 0), Reflect.preventExtensions(boxes), fails(() => Object.freeze(l)))", "TypeError TypeError TypeError true beta alpha;true 1 true a true undefined;beta false true 0,1,2,3 TypeError false false false false TypeError;")
	prints(t, "Object.setPrototypeOf(boxes, new Proxy({}, {has: () => { throw 'asked' }, getOwnPropertyDescriptor: () => { throw 'asked' }, get: (t, k) => 'up ' + String(k)})); log(boxes.beta.name, boxes[0].name, boxes.other, Object.keys(boxes))", "beta alpha up other 0,1,2,3;")
	prints(t, "class Mine extends new Proxy(Box, {}) {} log(new Mine().index, new Mine instanceof Box, Object.getPrototypeOf(new Mine) === Mine.prototype)", "7 true true;")
}

@(test)
js_host_names_of_the_page :: proc(t: ^testing.T) {
	prints(t, "log(typeof beta, beta.name, window = 1, typeof nothing, fails(() => nothing), globalThis.beta === beta, 'beta' in globalThis, globalThis.hasOwnProperty('beta')); beta = 5; log(beta, boxes.beta.name); var alpha; log(alpha)", "object beta 1 undefined ReferenceError true true false;5 beta;undefined;")
}

@(test)
js_host_classes :: proc(t: ^testing.T) {
	prints(t, "log(typeof Box, Box.name, Box.length, Object.getPrototypeOf(Box) === Thing, Object.getPrototypeOf(Box.prototype) === Thing.prototype, Box.prototype.constructor === Box, Thing.SMALL, Box.LARGE, Box.prototype.LARGE, boxes[0] instanceof Thing, String(boxes[0]))", "function Box 2 true true true 1 2 2 true [object Box];")
	prints(t, "log(fails(() => new Thing), fails(() => Thing()), fails(() => Box()), fails(() => Box.prototype.name), fails(() => { 'use strict'; Box.prototype = 1 }), fails(() => { 'use strict'; boxes[0].name = 1 }), Object.keys(Box.prototype), Object.keys(Thing.prototype))", "TypeError TypeError TypeError TypeError TypeError TypeError name,index,notes shout,SMALL,LARGE;")
	prints(t, "class Mine extends Box { constructor() { super(); this.own = 1 } get twice() { return this.index * 2 } } var m = new Mine; log(m instanceof Mine, m instanceof Box, m.index, m.twice, m.own, m.shout('x'), Object.getPrototypeOf(m) === Mine.prototype, new Box().index)", "true true 7 14 1 x true 7;")
	prints(t, "var d = Object.getOwnPropertyDescriptor(Box.prototype, 'name'); log(d.get.name, d.set, d.enumerable, d.get.call(boxes[2])); Box = 5; log(Box, typeof boxes[0].name); log(Object.getOwnPropertyDescriptor(globalThis, 'Thing').enumerable, Boxes.prototype.forEach === Array.prototype.forEach, Boxes.prototype[Symbol.iterator] === [].values)", "get name undefined true item;5 string;false true true;")
}

// 80 classes with 1,000 members, as a page has
@(test)
js_host_classes_cost_little :: proc(t: ^testing.T) {
	@(static) classes: [80]js.Class
	@(static) methods: [80][8]js.Method
	@(static) rows: [80][5]js.Accessor_Row
	@(static) names: [80 * 13][12]u8
	testing.expect(t, js.vm_init(&vm, memory[:], 1))
	js.vm_gc(&vm)
	before := vm.used
	for &class, i in classes {
		for &m, j in methods[i] {
			m = {fmt.bprintf(names[i * 13 + j][:], "method%d", i * 13 + j), box_shout, 1}
		}
		for &row, j in rows[i] {
			row = {fmt.bprintf(names[i * 13 + 8 + j][:], "row%d", i * 13 + j), box_get, box_get, 0}
		}
		class = {name = fmt.aprintf("Class%d", i, allocator = context.temp_allocator), parent = &classes[i - 1] if i % 8 != 0 else nil, methods = methods[i][:], accessors = rows[i][:]}
		testing.expect(t, js.vm_define_class(&vm, &class))
	}
	js.vm_gc(&vm)
	idle := int(vm.used - before) * js.GRANULE
	for &class in classes {
		_, _, ok := js.vm_class(&vm, &class)
		testing.expect(t, ok)
	}
	js.vm_gc(&vm)
	used := int(vm.used - before) * js.GRANULE
	testing.expectf(t, idle < 16 << 10, "80 classes that nobody uses take %d bytes", idle)
	testing.expectf(t, used < 200 << 10, "80 classes that are all used take %d bytes", used)
}

@(test)
js_host_wrappers :: proc(t: ^testing.T) {
	start(t)
	run("boxes[0]; boxes[1].own = 5; var weak = new WeakMap([[boxes[2], 'data']]); Object.setPrototypeOf(boxes[3], Box.prototype)")
	js.vm_gc(&vm)
	testing.expect(t, boxes[0].wrapper == nil && boxes[1].wrapper != nil && boxes[2].wrapper != nil && boxes[3].wrapper == nil)
	testing.expect_value(t, run("log(boxes[1].own, weak.get(boxes[2]), boxes[0].own)"), "5 data undefined;")
	// Out of the page nothing but the script keeps it.
	run("var held = boxes[1]; remove(1); remove(1); remove(2)")
	js.vm_gc(&vm)
	testing.expect(t, boxes[1].wrapper != nil && boxes[2].wrapper == nil)
	run("held = null")
	js.vm_gc(&vm)
	testing.expect(t, boxes[1].wrapper == nil)
	// One box that is held leads to the others, each looked at once.
	run("var all = [...boxes]; all[0].next = all[1]")
	traced = 0
	js.vm_gc(&vm)
	testing.expect_value(t, traced, 2)
}

// What is looked at goes, comes and is collected while it is.
@(test)
js_host_changed_by_callbacks :: proc(t: ^testing.T) {
	prints(t, "var seen = []; for (var b of boxes) { seen.push(b.name); remove(b.index); gc() } log(seen, boxes[0].name)", "alpha,item beta;")
	prints(t, "var seen = []; for (var k in boxes) { seen.push(k); if (k == 1) { remove(3); remove(2); gc() } } log(seen); log(Array.prototype.map.call(boxes, (b, i) => { remove(1); gc(); return b.name }))", "0,1,item,length,entries,forEach,keys,values;alpha,;")
	prints(t, "log(JSON.stringify(boxes, (k, v) => { if (k === '0') { remove(1); remove(2); gc() } return k ? v && v.name : v }))", "{\"0\":\"alpha\",\"1\":\"delta\"};")
	start(t)
	run("var n = boxes[0].notes, times = 0; function changed() { times++; delete n.a; for (var i = 0; i < 99; i++) [i]; gc(); if (times == 2) throw 1 }")
	listener, _ = js.vm_get_prop(&vm, js.vm_global(&vm), "changed")
	testing.expect_value(t, run("n.a = {toString() { gc(); delete n.a; return 'x' }}; n.a = 2; n.b = 3; log(times, n.a, n.b, Object.keys(boxes[0].notes)); Object.assign(n, {a: 1, c: {toString() { delete n.b; gc(); return 'c' }}}); log(times, Object.keys(n))"), "3 undefined 3 b;5 c;")
}

@(test)
js_host_calls_that_throw :: proc(t: ^testing.T) {
	prints(t, "log(tell(i => log('a', i), () => {\n throw 1 }, i => log('c', i), () => { nothing() }), fails(() => tell(5)))", "a 0;line 2;c 2;line 2;line 0;2 no error;")
	prints(t, "tell(() => { tell(() => { throw 1 }); log('on') }); (function deep() { try { deep() } finally { } })", "line 1;on;")
	start(t)
	vm.fuel = 100_000
	testing.expect_value(t, run("tell(() => { for (;;); }); log('never')"), "Script ran for too long")
	start(t)
	vm.on_uncaught = uncaught
	testing.expect_value(t, run("Promise.resolve().then(() => log(1)); later((a, b) => log(a, b, this === globalThis), 2, 3); later(() => {\n throw 'x' }); later(() => log(4)); Promise.resolve().then(() => log(5)); log(0, fails(() => later(1)))"), "0 TypeError;1;2 3 true;uncaught x in 2;4;5;")
	start(t) // Without anybody to tell, it ends the run, and the rest is done in the next one.
	testing.expect_value(t, run("later(() => { throw 'x' }); later(() => log(4))"), "x")
	testing.expect_value(t, run(""), "4;")
}

// A script that has little memory never leaves the page with something that is gone.
@(test)
js_host_little_memory :: proc(t: ^testing.T) {
	for size := js.MEMORY_BYTES_LEAST; size < 400 << 10; size += 4 << 10 {
		start(t, size)
		run("var all = []; for (var i = 0; ; i++) { all.push({...boxes}, Object.getOwnPropertyNames(boxes), new Box); boxes[i % 4].notes.a = i; boxes[i % 4]['own' + (i % 4)] = [i % 4] }")
		testing.expect_value(t, vm.error, js.Error.Out_Of_Memory)
		testing.expect_value(t, js.vm_set_prop(&vm, js.vm_global(&vm), "all", js.NULL), js.Error.None)
		js.vm_gc(&vm)
		testing.expect_value(t, run("log(boxes[0].name, boxes[0].own0, boxes.length)"), "alpha 0 4;")
	}
}

// A heap that begins small gets more from its host while scripts run and while they are compiled, and ends as any other once
// there is no more.
@(test)
js_heap_grows :: proc(t: ^testing.T) {
	Host :: struct {
		bytes, most, asked: int,
	}
	memory := make([]u8, 64 << 20)
	defer delete(memory)
	vm := new(js.VM)
	defer free(vm)
	host := Host{1 << 20, 48 << 20, 0}
	testing.expect(t, js.vm_init(vm, memory[:host.bytes], 1))
	vm.host_user_ptr = &host
	vm.on_more = proc "contextless" (vm: ^js.VM, user_ptr: rawptr, bytes: int) -> int {
		h := (^Host)(user_ptr)
		part := max((bytes + 0xFFFF) &~ 0xFFFF, 1 << 20)
		h.asked += 1
		if bytes > h.most - h.bytes || part > h.most - h.bytes {
			return 0
		}
		h.bytes += part
		return part
	}
	run :: proc(vm: ^js.VM, source: string) -> (js.Value, js.Error) {
		vm.fuel = 1 << 40
		return js.vm_eval(vm, source)
	}
	v, error := run(vm, "var all = []; for (let i = 0; i < 100000; i++) all.push({i, text: 'n' + i}); let sum = 0; for (const x of all) sum += x.i + x.text.length; sum")
	testing.expect_value(t, error, js.Error.None)
	testing.expect_value(t, js.as_number(v), f64(4999950000 + 588890))
	testing.expect(t, host.bytes > 10 << 20 && host.bytes < host.most, "the heap did not grow, or did not stop")

	before := host.bytes // what is thrown away needs no more
	_, error = run(vm, "for (let i = 0; i < 3000000; i++) ({i}); 0")
	testing.expect_value(t, error, js.Error.None)
	testing.expect(t, host.bytes <= before + 40 << 20)

	_, error = run(vm, "let threw = 0; try { new ArrayBuffer(1 << 30) } catch (e) { threw = 1 } if (!threw) throw 1; for (;;) all.push([1, 2, 3])")
	testing.expect_value(t, error, js.Error.Out_Of_Memory)
	testing.expect(t, host.bytes <= host.most)
	testing.expect(t, int(vm.granules) * js.GRANULE <= host.bytes)
}
