package tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:js"

// The built-in objects of lib:js that came after those in js_test.odin, against what V8 gives for the same script. A script
// says what it found with `log`, and what waits for promises is through before that is looked at.

@(private="file")
vm: js.VM
@(private="file")
memory: [4 << 20]u8
@(private="file")
printed: strings.Builder

@(private="file")
print :: proc "contextless" (user_ptr: rawptr, level: js.Console_Level, text: string) {
	context = runtime.default_context()
	fmt.sbprintf(&printed, "%s;", text)
}

// What a script prints, and what it threw at the end
@(private="file")
run :: proc(source: string) -> string {
	strings.builder_reset(&printed)
	vm.console = print
	_, error := js.vm_eval(&vm, source)
	if error == .None {
		error = js.vm_drain_microtasks(&vm)
	}
	if error != .None {
		text := js.vm_error_text(&vm, make([]u8, 256, context.temp_allocator))
		fmt.sbprint(&printed, text if error == .Thrown else fmt.tprint(error))
	}
	return strings.clone(strings.to_string(printed), context.temp_allocator)
}

@(private="file")
prints :: proc(t: ^testing.T, source, expected: string, loc := #caller_location) {
	testing.expect(t, js.vm_init(&vm, memory[:], 1), loc = loc)
	run("var log = (...a) => console.log(a.join(' ')), fails = f => { try { f(); return 'nothing' } catch (e) { return e.name } }")
	result := run(source)
	testing.expectf(t, result == expected, "%s\n  gave %q\n  not  %q", source, result, expected, loc = loc)
}

// -- Functions of the library, which are only made when something asks for them --

@(test)
js_methods_made_late :: proc(t: ^testing.T) {
	prints(t, "log([].map === [].map, [].map.name, [].map.length, Object.getOwnPropertyDescriptor(Math, 'cos').value === Math.cos, Object.keys(Math).length, 'cos' in Math, delete Math.cos, typeof Math.cos)", "true map 1 true 0 true true undefined;")
	prints(t, "Array.prototype.map = 5; log([].map); Math.sin = 1; log(Math.sin); Object.defineProperty(Math, 'tan', {enumerable: true}); log(Math.tan.name, Object.keys(Math)); Object.prototype.toString = null; log(Object.prototype.toString)", "5;1;tan tan;;")
	prints(t, "'use strict'; Object.freeze(Math); log(Object.isFrozen(Math), fails(() => { Math.exp = 1 }), Math.exp(0)); Object.seal(JSON); log(Object.isSealed(JSON), Object.isFrozen(JSON), fails(() => delete JSON.parse), JSON.parse('1'))", "true TypeError 1;true false TypeError 1;")
	prints(t, "var made = Object.create(Array.prototype); made.push = 1; log(made.push, typeof [].push); function parseInt() { return 'own' } log(parseInt('7'), globalThis.parseInt())", "1 function;own own;")
}

@(test)
js_methods_made_with_little_memory :: proc(t: ^testing.T) {
	for bytes := js.MEMORY_BYTES_LEAST; bytes < js.MEMORY_BYTES_LEAST + 4096; bytes += 128 {
		testing.expect(t, js.vm_init(&vm, memory[:bytes], 1))
		run("var list = []; for (;;) list.push([])")
		run("for (var o of [Math, Date.prototype, String.prototype, Array.prototype]) for (var k of Object.getOwnPropertyNames(o)) try { o[k]() } catch (e) {}")
		js.vm_set_prop(&vm, js.vm_global(&vm), "list", js.NULL)
		js.vm_gc(&vm)
		testing.expect_value(t, run("console.log(Math.max(1, 2), [3].map(x => x + 1).join())"), "2 4;")
	}
}