package tests

import "base:runtime"
import "core:fmt"
import "core:testing"
import "lib:js"

/*
Modules: https://262.ecma-international.org/16.0/#sec-modules. What the host does for a page is done here with a list of texts, where the
name of each is what others ask for. All of them write what happens into the global `log`.
*/

@(private="file")
vm: js.VM
@(private="file")
memory: [16 << 20]u8

@(private="file")
Page :: struct {
	name, text: string,
}

@(private="file")
start :: proc(t: ^testing.T, bytes := len(memory), loc := #caller_location) {
	testing.expect(t, js.vm_init(&vm, memory[:bytes], 1), loc = loc)
	js.vm_eval(&vm, "var log = []")
}

@(private="file")
eval :: proc(source: string) -> string {
	v, error := js.vm_eval(&vm, source)
	if error != .None {
		return js.vm_error_text(&vm, make([]u8, 256, context.temp_allocator))
	}
	return js.string_text(js.as_string(v), make([]u8, 4096, context.temp_allocator)) if js.is_string(v) else fmt.tprint(js.as_int(v))
}

@(private="file")
connect :: proc(pages: []Page, ids: []js.Module_Id) {
	for id in ids {
		for at in 0 ..< js.vm_module_request_count(&vm, id) {
			buffer: [64]u8
			name := js.string_text(js.as_string(js.vm_module_request(&vm, id, at).specifier), buffer[:])
			for page, i in pages {
				if page.name == name {
					js.vm_module_set_request(&vm, id, at, ids[i])
				}
			}
		}
	}
}

// Reads all of them, and says which one is which where that is known.
@(private="file")
read :: proc(pages: []Page) -> (ids: []js.Module_Id, error: js.Error) {
	ids = make([]js.Module_Id, len(pages), context.temp_allocator)
	for page, i in pages {
		ids[i] = js.vm_module_read(&vm, page.text, page.name) or_return
	}
	connect(pages, ids)
	return
}

// Runs one with all that it needs, and what waits after that. The result is "ok", "pending" or what it was rejected with.
@(private="file")
begin :: proc(id: js.Module_Id) -> string {
	promise, error := js.vm_module_run(&vm, id)
	if error != .None {
		return js.error_text(error)
	}
	slot := js.vm_retain(&vm, promise)
	defer js.vm_release(&vm, slot)
	if error = js.vm_drain_microtasks(&vm); error != .None {
		return js.error_text(error)
	}
	state, value := js.vm_promise_look(&vm, promise)
	switch state {
	case .Pending:   return "pending"
	case .Fulfilled: return "ok"
	case .Rejected:
		js.vm_set_prop(&vm, js.vm_global(&vm), "reason", value)
		return eval("String(reason)")
	}
	return ""
}

// The first page runs with the others, and `log` has what happened. A result that is not "ok" is behind that.
@(private="file")
gives :: proc(t: ^testing.T, expected: string, pages: ..Page, loc := #caller_location) {
	start(t, loc = loc)
	ids, error := read(pages)
	if !testing.expectf(t, error == .None, "%s", js.vm_error_text(&vm, make([]u8, 256, context.temp_allocator)), loc = loc) {
		return
	}
	result := begin(ids[0])
	log := eval("log.join()")
	if result != "ok" {
		log = fmt.tprintf("%s; %s", log, result)
	}
	testing.expect_value(t, log, expected, loc = loc)
}

@(private="file")
wrong :: proc(t: ^testing.T, text: string, loc := #caller_location) {
	start(t, loc = loc)
	_, error := js.vm_module_read(&vm, text)
	why := js.vm_error_text(&vm, make([]u8, 256, context.temp_allocator))
	testing.expectf(t, error == .Thrown && len(why) > 11 && why[:11] == "SyntaxError", "%s\n  gave %v %s", text, error, why, loc = loc)
}

@(test)
js_module_variables :: proc(t: ^testing.T) { // An import is the variable itself, and not a copy.
	gives(t, "1,2,2,TypeError", {"a", "import {n, more as again} from 'b'; log.push(n); again(); log.push(n, (() => n)()); try { n = 5 } catch (e) { log.push(e.name) }"},
		{"b", "export let n = 1; export function more() { n++ }"})
	gives(t, "1,2,3,4,5,6,7", {"a", "import d, {a, b, c as x, 'a b' as y, default as z} from 'b'; log.push(...a, b(), x, y, new d().v, z.w)"},
		{"b", "export var [...a] = [1, 2], {q: c, ...r} = {q: 4}; export function b() { return 3 } var s = 5; export {s as 'a b'}; export default class { v = 6; static w = 7 }"})
	gives(t, "default,default,default,named,default", {"a", "import a from 'b'; import b from 'c'; import c from 'd'; import d from 'e'; import e from 'f'; log.push(a.name, b.name, c.name, d.name, e.name)"},
		{"b", "export default function () {}"}, {"c", "export default class {}"}, {"d", "export default () => 1"}, {"e", "export default function named() {}"}, {"f", "export default (function () {})"})
	gives(t, ",true,undefined", {"a", "log.push(this, (function () { return !this })()); var hidden = 1; log.push(typeof globalThis.hidden)"})
}

@(test)
js_module_stars :: proc(t: ^testing.T) {
	gives(t, "a,b,1,2,function", {"a", "import * as all from 'b'; log.push(...Object.keys(all), all.a, all.b, typeof all.b.constructor)"},
		{"b", "export * from 'c'; export * from 'd'"}, {"c", "export var a = 1, x = 3; export default 1"}, {"d", "export var b = 2, x = 4"})
	gives(t, "; SyntaxError: The requested module 'b' contains conflicting star exports for name 'x'", {"a", "import {x} from 'b'; log.push(x)"},
		{"b", "export * from 'c'; export * from 'd'"}, {"c", "export var x = 3"}, {"d", "export var x = 4"})
	gives(t, "3,3,true", {"a", "import {x, n, m} from 'b'; log.push(x, n.x, n === m)"}, // the same one by two ways
		{"b", "export * from 'c'; export * from 'd'; export * as n from 'e'; import * as m from 'e'; export {m}"}, {"c", "export * from 'e'"}, {"d", "export {x} from 'e'"}, {"e", "export var x = 3"})
	gives(t, "; SyntaxError: The requested module 'b' does not provide an export named 'x'", {"a", "import {x} from 'b'"},
		{"b", "export * from 'c'"}, {"c", "export * from 'b'; export {x} from 'b'"})
}

@(test)
js_module_namespace :: proc(t: ^testing.T) { // 10.4.6
	gives(t, "$|10|9|b|default|\U0001F600|\uFF00", {"a", "import * as n from 'b'; log.push(Object.keys(n).join('|'))"},
		{"b", "export var b = 1, $ = 2; export {b as '10', b as '9', b as '\\u{1F600}', b as '\\uFF00', b as default}"})
	gives(t, "[object Module],,false,true,TypeError,TypeError,TypeError,true,true,false,1,1", {"a", `
		import * as n from 'b';
		const fails = f => { try { f(); return 'no' } catch (e) { return e.name } };
		log.push(Object.prototype.toString.call(n), Object.getPrototypeOf(n), Object.isExtensible(n), 'x' in n);
		log.push(fails(() => { n.x = 1 }), fails(() => { n.new = 1 }), fails(() => { delete n.x }), delete n.none);
		log.push(Reflect.defineProperty(n, 'x', {value: 1}), Reflect.defineProperty(n, 'x', {value: 2}), n.x, {...n}.x)`},
		{"b", "export var x = 1"})
	gives(t, "true,ReferenceError,ReferenceError,ReferenceError,x", {"a", "import 'b'; export let x = 1"}, {"b", `
		import * as n from 'a';
		const fails = f => { try { f(); return 'no' } catch (e) { return e.name } };
		log.push('x' in n, fails(() => n.x), fails(() => Object.keys(n)), fails(() => ({...n})), Reflect.ownKeys(n)[0])`})
}

@(test)
js_module_order :: proc(t: ^testing.T) { // Each runs once, after those that it asks for.
	gives(t, "d,b,c,a", {"a", "import 'b'; import 'c'; log.push('a')"}, {"b", "import 'd'; log.push('b')"}, {"c", "import 'd'; import 'b'; log.push('c')"}, {"d", "log.push('d')"})
	gives(t, "1,ReferenceError,b,a,2", // in a circle: functions are there before anything runs, and other variables are not
		{"a", "import {b} from 'b'; export function f() { return 1 } export let l = 2; log.push('a', b())"},
		{"b", "import {f, l} from 'a'; log.push(f()); try { l } catch (e) { log.push(e.name) } log.push('b'); export var b = () => l"})
	gives(t, "me", {"a", "import {x as y} from 'a'; import * as n from 'a'; export function x() { return 'me' } log.push(n.x === y && y())"})
}

@(test)
js_module_mistakes :: proc(t: ^testing.T) { // that are found when it is read
	for text in ([]string {
		"export var a; export {a}", "export {none}", "import {a} from 'b'; let a", "import {a, b as a} from 'b'", "import a from 'b'; var a", "import {a as let} from 'b'",
		"import {if} from 'b'", "import {'a'} from 'b'", "export {'a'}", "export {if}", "export {'\\uD800' as b} from 'b'", "{ import 'b' }", "() => { export var a }",
		"with ({}) ;", "var await", "010", "<!-- a", "a\n--> b", "function f() {} function f() {}", "return", "new.target", "export default var a", "export a", "import a, b from 'c'",
		"export default 1; export default 2", "import * from 'a'", "export * from", "import {a} 'b'", "label: export var a", "function f() { await 1 }", "async () => { await: 1 }", "import {eval} from 'b'",
	}) {
		wrong(t, text)
	}
	start(t)
	testing.expect_value(t, eval("import 'a'")[:11], "SyntaxError")
	testing.expect_value(t, eval("export var a")[:11], "SyntaxError")
	testing.expect_value(t, eval("var from = 1, as = 2, async = 3; from + as + async"), "6")
	gives(t, "1,2,3", {"a", "import from, {as as as, async} from 'b'; log.push(from, as, async)"}, {"b", "export default 1; var as = 2, async = 3; export {as, async}"})
}

@(test)
js_module_missing :: proc(t: ^testing.T) { // Nothing runs if something is not there, and the error has its place.
	place :: proc(t: ^testing.T, name: string, line, column: u32, loc := #caller_location) {
		buffer: [64]u8
		reason, _ := js.vm_get_prop(&vm, js.vm_global(&vm), "reason")
		got, at_line, at_column := js.vm_error_place(&vm, reason, buffer[:])
		testing.expectf(t, got == name && at_line == line && at_column == column, "%s:%d:%d", got, at_line, at_column, loc = loc)
	}
	gives(t, "; SyntaxError: The requested module 'c' does not provide an export named 'x'", {"a", "import 'b'; import 'd'; log.push('a')"},
		{"b", "log.push('b')"}, {"c", "log.push('c')"}, {"d", "\nimport {x} from 'c'"})
	place(t, "d", 2, 9)
	pages := []Page{{"a", "import {f} from 'b'; import 'c'; log.push(f())"}, {"b", "import 'd'; export function f() { return 1 } log.push('b')"}, {"d", ""}, {"c", "log.push('c')"}}
	start(t)
	ids, _ := read(pages[:3])
	testing.expect_value(t, begin(ids[0]), "TypeError: Failed to load module 'c'")
	testing.expect_value(t, begin(ids[0]), "TypeError: Failed to load module 'c'")
	place(t, "a", 1, 29)
	testing.expect_value(t, eval("log.length"), "0")
	c, _ := js.vm_module_read(&vm, pages[3].text)
	testing.expect(t, js.vm_module_set_request(&vm, ids[0], 1, c)) // Now it is there.
	testing.expect_value(t, begin(ids[0]), "ok")
	testing.expect_value(t, eval("log.join()"), "b,c,1")
	testing.expect(t, !js.vm_module_set_request(&vm, ids[0], 1, c)) // too late
}

@(test)
js_module_throws :: proc(t: ^testing.T) { // The same error for all that need it, each time
	pages := []Page{{"a", "import 'b'; import 'c'; log.push('a')"}, {"b", "log.push('b')"}, {"c", "import 'd'; log.push('c')"}, {"d", "log.push('d'); throw {toString() { return 'mine' }}"}, {"e", "import 'c'"}}
	start(t)
	ids, _ := read(pages)
	testing.expect_value(t, begin(ids[0]), "mine")
	js.vm_eval(&vm, "var first = reason")
	testing.expect_value(t, begin(ids[0]), "mine")
	testing.expect_value(t, begin(ids[4]), "mine")
	testing.expect_value(t, begin(ids[1]), "ok")
	testing.expect_value(t, begin(ids[3]), "mine")
	testing.expect_value(t, eval("log.push(first === reason); log.join()"), "b,d,true")
	_, has := js.vm_rejection_next(&vm)
	testing.expect(t, !has)
}

@(test)
js_module_await :: proc(t: ^testing.T) {
	gives(t, "b1,c,b2,a5", {"a", "import {v} from 'b'; import 'c'; log.push('a' + v)"}, {"b", "log.push('b1'); export let v = await 5; log.push('b2')"}, {"c", "log.push('c')"})
	gives(t, "leaf,b,c,d,a", // in the order in which they began to wait
		{"a", "import 'b'; import 'c'; import 'd'; log.push('a')"}, {"b", "import 'leaf'; log.push('b')"}, {"c", "import 'leaf'; log.push('c')"}, {"d", "import 'b'; import 'leaf'; log.push('d')"}, {"leaf", "await 0; log.push('leaf')"})
	gives(t, "1,2,3", {"a", "for await (const x of [1, 2]) log.push(x); { await null } log.push(3)"})
	gives(t, "b; bad", {"a", "import 'b'; import 'c'; log.push('a')"}, {"b", "log.push('b'); await Promise.reject('bad'); log.push('no')"}, {"c", "import 'b'; log.push('c')"})
	gives(t, "b; pending", {"a", "import 'b'; log.push('a')"}, {"b", "log.push('b'); await new Promise(() => {})"})
	gives(t, "b,c,b2,a", {"a", "import 'b'; log.push('a')"}, {"b", "import 'c'; await 0; log.push('b2')"}, {"c", "import 'a'; log.push('b', 'c')"}) // a circle
}

// So many modules, of which `text` writes each
@(private="file")
many :: proc(t: ^testing.T, count: int, text: proc(i, count: int) -> string, loc := #caller_location) -> (ids: []js.Module_Id) {
	start(t, loc = loc)
	ids = make([]js.Module_Id, count, context.temp_allocator)
	for &id, i in ids {
		error: js.Error
		id, error = js.vm_module_read(&vm, text(i, count))
		testing.expect_value(t, error, js.Error.None, loc = loc)
	}
	for id in ids {
		for at in 0 ..< js.vm_module_request_count(&vm, id) {
			buffer: [16]u8
			number := 0
			for c in js.string_text(js.as_string(js.vm_module_request(&vm, id, at).specifier), buffer[:]) {
				number = number * 10 + int(c - '0')
			}
			js.vm_module_set_request(&vm, id, at, ids[number])
		}
	}
	return
}

@(test)
js_module_many :: proc(t: ^testing.T) { // They are not followed on the stack of the program.
	COUNT :: js.MODULES_MOST
	ids := many(t, COUNT, proc(i, count: int) -> string {
		return fmt.tprintf("import {{x as y}} from '%d'; export let x = y + 1", i + 1) if i + 1 < count else "export let x = 1"
	})
	_, error := js.vm_module_read(&vm, "") // one too many
	testing.expect_value(t, error, js.Error.Thrown)
	testing.expect_value(t, js.vm_error_text(&vm, make([]u8, 64, context.temp_allocator)), "RangeError: Too many modules")
	js.vm_module_release(&vm, ids[1]) // The others need it, and the VM has room for one again.
	last: js.Module_Id
	last, error = js.vm_module_read(&vm, "import {x} from 'a'; log.push(x)")
	testing.expect_value(t, error, js.Error.None)
	js.vm_module_set_request(&vm, last, 0, ids[0])
	testing.expect_value(t, begin(last), "ok")
	testing.expect_value(t, eval("log.join()"), fmt.tprint(COUNT))

	ids = many(t, COUNT, proc(i, count: int) -> string { // in a circle, and the first one waits
		return fmt.tprintf("import {{f as g}} from '%d'; export function f(n) {{ return n ? g(n - 1) : %d }} %s", (i + 1) % count, i, "await 0; log.push(f(5))" if i == 0 else "")
	})
	testing.expect_value(t, begin(ids[COUNT / 2]), "ok")
	testing.expect_value(t, eval("log.join()"), "5")

	ids = many(t, COUNT, proc(i, count: int) -> string { // All wait for the last one, and for each other.
		return fmt.tprintf("import '%d'; import '%d'; await 0; log.push(%d)", i + 1, count - 1, i) if i + 1 < count else "await 0; log.push('last')"
	})
	testing.expect_value(t, begin(ids[0]), "ok")
	testing.expect_value(t, eval("log.length + ' ' + log[0] + ' ' + log.slice(1).every((x, i) => x == 2046 - i)"), "2048 last true")

	ids = many(t, COUNT, proc(i, count: int) -> string { // The same, but it throws
		return fmt.tprintf("import '%d'; import '%d'; log.push(%d)", i + 1, count - 1, i) if i + 1 < count else "await 0; throw 'end'"
	})
	testing.expect_value(t, begin(ids[0]), "end")
	testing.expect_value(t, begin(ids[7]), "end")
	testing.expect_value(t, eval("log.length"), "0")
	free_all(context.temp_allocator)
}

@(test)
js_module_handles :: proc(t: ^testing.T) {
	start(t)
	pages := []Page{{"a", "import {f} from 'b'; globalThis.f = f; await 0; log.push('late')"}, {"b", "import * as me from 'b'; export let n = ['kept' + 1]; export function f() { return me.n[0] }"}}
	ids, _ := read(pages)
	old := ids[0]
	js.vm_module_run(&vm, ids[0])
	for id in ids {
		js.vm_module_release(&vm, id)
		js.vm_module_release(&vm, id)
	}
	js.vm_eval(&vm, "0") // Nobody holds the promise from here on.
	js.vm_gc(&vm)
	testing.expect_value(t, js.vm_drain_microtasks(&vm), js.Error.None)
	js.vm_gc(&vm)
	testing.expect_value(t, eval("for (var i = 0; i < 3000; i++) ({a: [i]}); f() + log.join()"), "kept1late")

	// Those that wait are there until all have run, also if nothing else has them.
	js.vm_define_native(&vm, vm.global, "gc", proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (js.Value, bool) {
		js.vm_gc(vm)
		return js.UNDEFINED, true
	})
	ids, _ = read({{"a", "import 'b'; import 'c'; import 'd'; gc(); log.push('a')"}, {"b", "import 'e'; gc(); log.push('b')"}, {"c", "import 'e'; gc(); await 0; log.push('c')"},
		{"d", "import 'e'; gc(); log.push('d')"}, {"e", "await 0; gc(); log = ['e']"}})
	js.vm_module_run(&vm, ids[0])
	for id in ids {
		js.vm_module_release(&vm, id)
	}
	testing.expect_value(t, js.vm_drain_microtasks(&vm), js.Error.None)
	testing.expect_value(t, eval("log.join()"), "e,b,d,c,a")

	other, _ := js.vm_module_read(&vm, "import 'x'")
	testing.expect(t, other != old && js.vm_module_request_count(&vm, old) == 0 && js.vm_module_request_count(&vm, other) == 1)
	testing.expect(t, !js.vm_module_set_request(&vm, other, 1, other) && !js.vm_module_set_request(&vm, other, 0, old) && !js.vm_module_set_request(&vm, 0, 0, other))
	testing.expect_value(t, begin(old), "TypeError: There is no such module")
	testing.expect_value(t, begin(0), "TypeError: There is no such module")
}

@(private="file")
g_inner: js.Module_Id

@(test)
js_module_inside :: proc(t: ^testing.T) { // A script calls the host, and that runs a module: it waits for the end of the script.
	start(t)
	inner := proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (js.Value, bool) {
		js.vm_drain_microtasks(vm) // which does nothing while a module runs
		v, error := js.vm_module_run(vm, g_inner)
		return v, error == .None
	}
	js.vm_define_native(&vm, vm.global, "inner", inner)
	g_inner, _ = js.vm_module_read(&vm, "log.push('inner'); await 0; log.push('end')")
	outer, _ := js.vm_module_read(&vm, "Promise.resolve().then(() => log.push('job')); inner().then(() => log.push('then')); log.push('outer')")
	testing.expect_value(t, begin(outer), "ok")
	testing.expect_value(t, eval("log.join()"), "outer,job,inner,end,then")
}

@(private="file")
HARD := []Page {
	{"a", "import * as all from 'b'; import d, {x, y as z} from 'c'; export * from 'c'; globalThis.all = all; log.push(...Object.keys(all), x, z, d()); await all.b; log.push('a')"},
	{"b", "export * from 'c'; export * from 'd'; export const b = Promise.resolve([1, 2, 3]); import {late} from 'd'; import 'e'"},
	{"c", "export let x = {a: [1]}, y = 'y' + 1; export default function () { return [x, y] } import {b} from 'b'; await 0; log.push(() => b)"},
	{"d", "import * as me from 'd'; export var {p, q, r: [s = 5]} = {p: 1, q: 2, r: []}; export function late() { return me }"},
	{"e", "import 'd'; import 'c'; await null; for (let i = 0; i < 20; i++) log.push(() => i); if (globalThis.bad) throw [bad]"},
}

@(test)
js_module_no_room :: proc(t: ^testing.T) { // or no fuel, at any point: it ends, and says so each time.
	ends, tried := 0, 0
	for i in 0 ..< 1500 {
		start(t, js.MEMORY_BYTES_LEAST + (i * 97 if i < 700 else 400_000))
		if i % 3 == 0 {
			js.vm_eval(&vm, "var bad = 1")
		}
		if i >= 700 {
			vm.fuel = i64(i - 700) * 4
		}
		ids, error := read(HARD)
		if error != .None {
			continue
		}
		result := begin(ids[0])
		vm.fuel = js.FUEL
		if result == "ok" {
			ends += 1
			testing.expect(t, i % 3 != 0)
			testing.expect_value(t, eval("log.slice(-1)[0]"), "a")
		}
		began := (^js.Module)(js.as_object(vm.modules.items[0])).state > .Linked // or it was only being put together
		again := begin(ids[0])
		is_cut := result == js.error_text(.Timeout) || result == js.error_text(.Out_Of_Memory)
		switch {
		case !is_cut: testing.expectf(t, again == result, "%d: %q and then %q", i, result, again)
		case began: testing.expectf(t, again != "pending", "%d: %q and then %q", i, result, again)
		case again == js.error_text(.Out_Of_Memory) && i < 700: // It has no more than before.
		case:
			tried += 1
			testing.expectf(t, again == ("1" if i % 3 == 0 else "ok"), "%d: %q and then %q", i, result, again)
		}
		if again == "ok" {
			testing.expect_value(t, eval("Object.keys(all).join() + (all.b instanceof Promise) + all.x.a + all.p"), "b,late,p,q,s,x,ytrue11")
			testing.expect_value(t, eval("log.length"), "32") // so each ran once
		}
		js.vm_gc(&vm)
	}
	testing.expectf(t, ends > 100 && tried > 10, "%d %d", ends, tried)
	free_all(context.temp_allocator)
}

@(private="file")
Asked :: struct {
	from, what: string,
	promise:    u32,
}
@(private="file")
asked: [dynamic]Asked

// Runs a script, or the first page as a module, and gives it the others by import(), after which `log` has what happened.
@(private="file")
gives_later :: proc(t: ^testing.T, script, expected: string, pages: ..Page, loc := #caller_location) {
	start(t, loc = loc)
	asked = make([dynamic]Asked, context.temp_allocator)
	vm.on_import = proc "contextless" (vm: ^js.VM, user_ptr: rawptr, from: js.Value, owner: u32, specifier, promise: js.Value) -> bool {
		context = the_context
		text :: proc(v: js.Value) -> string {
			return js.string_text(js.as_string(v), make([]u8, 256, context.temp_allocator))
		}
		append(&asked, Asked{text(from), text(specifier), js.vm_retain(vm, promise)})
		return true
	}
	the_context = context
	ids, error := read(pages)
	testing.expect_value(t, error, js.Error.None, loc = loc)
	if script == "" {
		js.vm_module_run(&vm, ids[0])
	} else if _, error = js.vm_eval(&vm, script, "main"); error != .None {
		testing.expectf(t, false, "%s", js.vm_error_text(&vm, make([]u8, 256, context.temp_allocator)), loc = loc)
	}
	js.vm_drain_microtasks(&vm)
	for len(asked) > 0 {
		one := pop_front(&asked)
		promise := js.vm_retained(&vm, one.promise)
		found := false
		for page, i in pages {
			if page.name == one.what {
				found = true
				js.vm_import_run(&vm, ids[i], promise)
			}
		}
		if !found {
			js.vm_import_fail(&vm, promise)
		}
		js.vm_release(&vm, one.promise)
		js.vm_gc(&vm)
		js.vm_drain_microtasks(&vm)
	}
	testing.expect_value(t, eval("log.join()"), expected, loc = loc)
}
@(private="file")
the_context: runtime.Context

@(test)
js_import_call :: proc(t: ^testing.T) {
	gives_later(t, "import('b').then(n => log.push(n.x, Object.keys(n).join('+'))); log.push('first')", "first,b,1,default+x", {"b", "log.push('b'); export let x = 1; export default 2"})
	gives_later(t, "(async () => { try { await import('none') } catch (e) { log.push(e.name) } let a = await import('b'), b = await import('b'); log.push(a === b) })()", "TypeError,b,true", {"b", "log.push('b')"})
	gives_later(t, "import('b').catch(e => log.push('caught ' + e))", "caught 5", {"b", "throw 5"})
	gives_later(t, "import('b').catch(e => log.push(e.name))", "SyntaxError", {"b", "import {no} from 'c'"}, {"c", ""})
	gives_later(t, "import('b').then(n => log.push(n.v))", "7", {"b", "export let v = await 7"})
	gives_later(t, "import({toString() { throw 1 }}).catch(e => log.push(e)); import('b', 5).catch(e => log.push(e.name)); import('b', {with: {type: 'json'}}).catch(e => log.push(e.name)); import('b', {},).then(() => log.push('ok'))", "1,TypeError,TypeError,ok", {"b", ""})
	gives_later(t, "var f = () => import('b'); if (0) import('c'); f().then(n => log.push(n.default()))", "in b", {"b", "export default () => 'in b'"}, {"c", "log.push('c')"})
	gives_later(t, "", "a,b,2", {"a", "import('b').then(n => log.push(n.x)); log.push('a')"}, {"b", "log.push('b'); export const x = 2"})
	gives_later(t, "", "a,true,c", {"a", "log.push(import.meta.url, import.meta === (() => import.meta)()); import 'c'"}, {"c", "Promise.resolve().then(() => log.push(import.meta.url))"})

	start(t)
	testing.expect_value(t, eval("var r = 0; import('x').catch(e => { r = e.message }); 1"), "1") // no host for it
	js.vm_drain_microtasks(&vm)
	testing.expect_value(t, eval("r"), "import() is not possible here")
	for text in ([]string{"import.meta", "new import('a')", "import()", "import(...a)", "import('a', 'b', 'c')", "import('a') = 1", "import.other", "import 'a'", "() => { import 'a' }"}) {
		testing.expectf(t, eval(text)[:min(len(eval(text)), 11)] == "SyntaxError", "%s", text)
	}
	wrong(t, "import.meta = 1")
	wrong(t, "eval; import.meta.x; import.no")
}