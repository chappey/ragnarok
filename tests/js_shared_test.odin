package tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:js"

// SharedArrayBuffer of lib:js, and what a host decides about it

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
SETUP :: `var log = (...a) => console.log(a.join(' ')), fails = f => { try { f(); return 'nothing' } catch (e) { return e.name } };
var churn = () => { for (var i = 0; i < 40; i++) [{i}, 'n' + i] };`

@(private="file")
start :: proc(t: ^testing.T, has_shared: bool, loc := #caller_location) {
	testing.expect(t, js.vm_init(&vm, memory[:], 1), loc = loc)
	testing.expect(t, !has_shared || js.vm_define_shared_buffer(&vm), loc = loc)
	vm.console = print
	_, error := js.vm_eval(&vm, SETUP)
	testing.expect_value(t, error, js.Error.None, loc = loc)
}

// What a script prints, and what it threw at the end, in the VM that `start` made
@(private="file")
goes_on :: proc(t: ^testing.T, source, expected: string, loc := #caller_location) {
	strings.builder_reset(&printed)
	_, error := js.vm_eval(&vm, source)
	if error == .None {
		error = js.vm_drain_microtasks(&vm)
	}
	if error != .None {
		text := js.vm_error_text(&vm, make([]u8, 256, context.temp_allocator))
		fmt.sbprint(&printed, text if error == .Thrown else fmt.tprint(error))
	}
	testing.expectf(t, strings.to_string(printed) == expected, "%s\n  gave %q\n  not  %q", source, strings.to_string(printed), expected, loc = loc)
}

@(private="file")
prints :: proc(t: ^testing.T, source, expected: string, loc := #caller_location) {
	start(t, true, loc)
	goes_on(t, source, expected, loc)
}

// A page that nobody allowed it to has no shared bytes, by no way.
@(test)
js_shared_only_if_allowed :: proc(t: ^testing.T) {
	start(t, false)
	goes_on(t, "log(typeof SharedArrayBuffer, 'SharedArrayBuffer' in globalThis, Object.getOwnPropertyNames(globalThis).filter(x => /Shared/.test(x)).length)", "undefined false 0;")
}

@(test)
js_shared_buffer :: proc(t: ^testing.T) {
	prints(t, "var b = new SharedArrayBuffer(4, {maxByteLength: 8}), v = new Uint8Array(b), f = new Uint8Array(b, 0, 4), d = new DataView(b); v.fill(3); b.grow(6); log(v, f, d.byteLength, b.byteLength, b.growable, b.maxByteLength, String(b)); log(fails(() => b.grow(5)), fails(() => b.grow(9)), fails(() => new SharedArrayBuffer(1).grow(1)), fails(() => SharedArrayBuffer(1)), fails(() => new SharedArrayBuffer(2, {maxByteLength: 1})))", "3,3,3,3,0,0 3,3,3,3 6 6 true 8 [object SharedArrayBuffer];RangeError RangeError TypeError TypeError RangeError;")
	// The two classes do not take each other's objects.
	prints(t, "var b = new SharedArrayBuffer(4), a = new ArrayBuffer(4), get = (c, n) => Object.getOwnPropertyDescriptor(c.prototype, n).get; log(fails(() => get(ArrayBuffer, 'byteLength').call(b)), fails(() => get(SharedArrayBuffer, 'byteLength').call(a)), fails(() => a.slice.call(b)), fails(() => b.slice.call(a)), fails(() => a.transfer.call(b)), fails(() => structuredClone(b, {transfer: [b]})), fails(() => crypto.getRandomValues(new Uint8Array(b))))", "TypeError TypeError TypeError TypeError TypeError DataCloneError TypeError;")
	prints(t, "var b = new SharedArrayBuffer(4), v = new Uint8Array(b); v.set([1, 2, 3, 4]); log(new Uint8Array(b.slice(1, -1))); class S extends SharedArrayBuffer { static get [Symbol.species]() { return function () { return made } } } var made = b, s = new S(4); log(s instanceof S, new Uint8Array(s.slice(0, 2)).length, made = s, fails(() => s.slice(0, 2)), (made = new ArrayBuffer(4), fails(() => s.slice(0, 2))), (made = new SharedArrayBuffer(1), fails(() => s.slice(0, 2))))", "2,3;true 4 [object SharedArrayBuffer] TypeError TypeError TypeError;")
	// A clone has the same bytes.
	prints(t, "var b = new SharedArrayBuffer(4), v = new Uint8Array(b), c = structuredClone({v, b}); v[1] = 7; b = v = null; churn(); log(c.b === c.v.buffer, c.v, fails(() => c.b.slice.call(c.b, 0)), fails(() => structuredClone(new SharedArrayBuffer(1, {maxByteLength: 2}))))", "true 0,7,0,0 nothing DataCloneError;")
}
