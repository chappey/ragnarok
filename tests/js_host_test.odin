package tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:js"

// What lib:js gives to a host with objects of its own: userspace/lib/js/host.odin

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
start :: proc(t: ^testing.T) {
	testing.expect(t, js.vm_init(&vm, memory[:], 1))
	vm.console = print
	js.vm_define_native(&vm, nil, "tell", tell)
	js.vm_define_native(&vm, nil, "later", later)
	strings.builder_reset(&printed)
	js.vm_eval(&vm, "var log = (...a) => console.log(a.map(String).join(' ')), fails = f => { try { f() } catch (e) { return e.name || e } return 'no error' }")
}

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

@(private="file")
prints :: proc(t: ^testing.T, source, expected: string, loc := #caller_location) {
	start(t)
	got := run(source)
	testing.expectf(t, got == expected, "%s\n  gave %q\n  not  %q", source, got, expected, loc = loc)
}

@(private="file")
nothing_much :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	return js.UNDEFINED, true
}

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
			m = {fmt.bprintf(names[i * 13 + j][:], "method%d", i * 13 + j), nothing_much, 1}
		}
		for &row, j in rows[i] {
			row = {fmt.bprintf(names[i * 13 + 8 + j][:], "row%d", i * 13 + j), nothing_much, nothing_much, 0}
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
