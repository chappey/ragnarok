package tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:js"

// SharedArrayBuffer and Atomics of lib:js, and what a host decides about them

@(private="file")
vm: js.VM
@(private="file")
memory: [4 << 20]u8
@(private="file")
printed: strings.Builder
@(private="file")
now: i64
@(private="file")
waited: f64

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
	now, waited = 1000, 0
	vm.console = print
	vm.clock = proc "contextless" (user_ptr: rawptr) -> i64 { return now }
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

// A page that nobody allowed it to has no shared bytes, by no way, and cannot stop its program.
@(test)
js_shared_only_if_allowed :: proc(t: ^testing.T) {
	start(t, false)
	goes_on(t, "log(typeof SharedArrayBuffer, 'SharedArrayBuffer' in globalThis, Object.getOwnPropertyNames(globalThis).filter(x => /Shared/.test(x)).length, typeof Atomics, String(Atomics))", "undefined false 0 object [object Atomics];")
	goes_on(t, "var a = new Int32Array(2); log(Atomics.add(a, 0, 5), Atomics.load(a, 0), Atomics.notify(a, 0), fails(() => Atomics.wait(a, 0, 5, 0)), fails(() => Atomics.waitAsync(a, 0, 5, 0)))", "0 5 0 TypeError TypeError;")
	start(t, true)
	goes_on(t, "var s = new Int32Array(new SharedArrayBuffer(8)); log(fails(() => Atomics.wait(s, 0, 0, 0)), fails(() => Atomics.wait(s, 0, 1)))", "TypeError TypeError;")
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

@(test)
js_atomics :: proc(t: ^testing.T) {
	prints(t, "var ops = ['add', 'sub', 'and', 'or', 'xor', 'exchange', 'store']; for (var C of [Int8Array, Uint16Array, Uint32Array]) { var v = new C(new SharedArrayBuffer(8)); v[1] = -2; log(ops.map(op => Atomics[op](v, 1, 3.9) + ':' + v[1]).join()) }", "-2:1,1:-2,-2:2,2:3,3:0,0:3,3:3;65534:1,1:65534,65534:2,2:3,3:0,0:3,3:3;4294967294:1,1:4294967294,4294967294:2,2:3,3:0,0:3,3:3;")
	prints(t, "var v = new Uint8Array([255, 0]); log(Atomics.compareExchange(v, 0, -1, 256 + 9), v[0], Atomics.compareExchange(v, 0, 1, 5), v[0], Atomics.store(v, 1, -Infinity), v[1], Object.is(Atomics.store(v, 1, -0.5), 0), Atomics.isLockFree(4), Atomics.isLockFree(3), Atomics.pause(1), fails(() => Atomics.pause(1.5)))", "255 9 9 9 -Infinity 0 true true false  TypeError;")
	prints(t, "log([new Float64Array(1), new Uint8ClampedArray(1), new DataView(new ArrayBuffer(1)), [1]].map(v => fails(() => Atomics.load(v, 0))), fails(() => Atomics.load(new Int8Array(1), 1)), fails(() => Atomics.load(new Int8Array(1), -1)), fails(() => Atomics.notify(new Int16Array(1), 0)))", "TypeError,TypeError,TypeError,TypeError RangeError RangeError TypeError;")
	// An argument that takes the bytes away, or some of them
	prints(t, "var many = () => { for (var i = 0; i < 50; i++) new Uint8Array(100) }, v, tracked; for (var f of [() => v.buffer.transfer(), () => v.buffer.resize(4)]) log(['add', 'store', 'exchange', 'compareExchange'].map(op => [new Int32Array(new ArrayBuffer(16, {maxByteLength: 16}), 0, 4), new Int32Array(new ArrayBuffer(16, {maxByteLength: 16}))].map(x => (v = x, fails(() => Atomics[op](v, 3, {valueOf() { f(); many(); return 1 }}, 1))))), fails(() => { v = new Int32Array(new ArrayBuffer(16, {maxByteLength: 16})); Atomics.load(v, {valueOf() { f(); many(); return 3 }}) }))", "TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError TypeError;TypeError,RangeError,TypeError,RangeError,TypeError,RangeError,TypeError,RangeError RangeError;")
}

// All 64 bits count, where a number would have lost some, and what goes beyond them is cut off.
@(test)
js_atomics_big :: proc(t: ^testing.T) {
	prints(t, "for (var C of [BigInt64Array, BigUint64Array]) { var v = new C(new SharedArrayBuffer(16)); v[1] = 2n ** 63n - 1n; log(Atomics.add(v, 1, 1n), v[1], Atomics.sub(v, 1, 2n ** 64n + 1n), v[1], Atomics.exchange(v, 1, 2n ** 53n + 1n), Atomics.compareExchange(v, 1, 2n ** 53n, 0n), Atomics.compareExchange(v, 1, 2n ** 64n + 2n ** 53n + 1n, -1n), Atomics.load(v, 1), Atomics.xor(v, 1, 1n), Atomics.and(v, 1, 6n), Atomics.or(v, 1, 1n), Atomics.store(v, 1, 2n ** 64n + 3n), v[1], v[0]) }", "9223372036854775807 -9223372036854775808 -9223372036854775808 9223372036854775807 9223372036854775807 9007199254740993 9007199254740993 -1 -1 -2 6 18446744073709551619 3 0;9223372036854775807 9223372036854775808 9223372036854775808 9223372036854775807 9223372036854775807 9007199254740993 9007199254740993 18446744073709551615 18446744073709551615 18446744073709551614 6 18446744073709551619 3 0;")
	prints(t, "var v = new BigInt64Array(2); log(fails(() => Atomics.add(v, 0, 1)), fails(() => Atomics.add(new Int8Array(1), 0, 1n)), fails(() => Atomics.add(v, 0, 'x')), Atomics.add(v, 0, '0x10'), v[0], fails(() => { var r = new BigInt64Array(new ArrayBuffer(8, {maxByteLength: 8})); Atomics.store(r, 0, {valueOf() { r.buffer.resize(0); churn(); return 1n }}) }))", "TypeError TypeError SyntaxError 0 16 RangeError;")
	prints(t, "var b = new SharedArrayBuffer(16), v = new BigInt64Array(b), i = new Int32Array(b), u = new BigUint64Array(b); v[1] = 2n ** 53n + 1n; log(Atomics.waitAsync(v, 1, 2n ** 53n).value, Atomics.waitAsync(v, 1, 2n ** 64n + 2n ** 53n + 1n, 0).value, fails(() => Atomics.waitAsync(v, 1, 1)), fails(() => Atomics.waitAsync(u, 1, 0n)), fails(() => Atomics.notify(u, 1))); Atomics.waitAsync(v, 1, 2n ** 53n + 1n).value.then(x => log('woken', x)); log(Atomics.notify(v, 0), Atomics.notify(i, 2))", "not-equal timed-out TypeError TypeError TypeError;0 1;woken ok;")
}

@(test)
js_atomics_wait_async :: proc(t: ^testing.T) {
	// In the order in which they came, only those of that item, and by any view and any clone
	prints(t, "var b = new SharedArrayBuffer(16), v = new Int32Array(b), w = new Int32Array(b, 4); var on = (n, i, ...a) => { var r = Atomics.waitAsync(v, i, 0, ...a); log(n, r.async, r.async ? '' : r.value); if (r.async) r.value.then(x => log(n, x)) }; on('a', 1); on('b', 2); on('c', 1, 9); on('d', 1, 0); on('e', 1, NaN); v[3] = 1; on('f', 3); log(Atomics.notify(w, 0, 2), Atomics.notify(new Int32Array(structuredClone(b)), 1), Atomics.notify(v, 1), Atomics.notify(v, 2, -1), Atomics.notify(v, 2))", "a true ;b true ;c true ;d false timed-out;e true ;f false not-equal;2 1 0 0 1;a ok;c ok;e ok;b ok;")
	// The time is that of the host, which asks when to come back.
	start(t, true)
	goes_on(t, "var v = new Int32Array(new SharedArrayBuffer(8)); for (var [n, ms] of [['late', 50], ['soon', 20], ['never', Infinity]]) (n => Atomics.waitAsync(v, 0, 0, ms).value.then(x => log(n, x)))(n)", "")
	time, has := js.vm_wait_next(&vm)
	testing.expect(t, has && time == 1020)
	now = 1019
	goes_on(t, "", "")
	now = 1020
	goes_on(t, "", "soon timed-out;")
	time, has = js.vm_wait_next(&vm)
	testing.expect(t, has && time == 1050)
	now = 9999
	goes_on(t, "log(Atomics.notify(v, 0, 1))", "1;late ok;")
	_, has = js.vm_wait_next(&vm)
	testing.expect(t, !has)
	goes_on(t, "log(Atomics.notify(v, 0))", "1;never ok;")
	// Only the list itself has these.
	prints(t, "var v = new Int32Array(new SharedArrayBuffer(4)), n = 0; for (var i = 0; i < 300; i++) { (i => Atomics.waitAsync(new Int32Array(v.buffer), 0, 0).value.then(x => { churn(); if (x == 'ok' && n == i) n++ }))(i); churn() } log(Atomics.notify(v, 0, 100), Atomics.notify(v, 0));", "100 200;")
	goes_on(t, "log(n)", "300;")
}

// With a host that can wait
@(test)
js_atomics_wait :: proc(t: ^testing.T) {
	start(t, true)
	vm.on_wait = proc "contextless" (user_ptr: rawptr, milliseconds: f64) -> bool {
		waited += milliseconds
		return milliseconds < 1000
	}
	goes_on(t, "var v = new Int32Array(new SharedArrayBuffer(4)); log(Atomics.wait(v, 0, 0, 30), Atomics.wait(v, 0, 1), Atomics.wait(v, 0, 0, -5), fails(() => Atomics.wait(v, 1, 0, 0)), fails(() => Atomics.wait(new Int32Array(1), 0, 0, 0)))", "timed-out not-equal timed-out RangeError TypeError;")
	testing.expect(t, waited == 30)
	goes_on(t, "try { Atomics.wait(v, 0, 0, 5000) } catch { log('caught') }", "Timeout")
	goes_on(t, "try { Atomics.wait(v, 0, 0) } catch { log('caught') }", "Timeout")
	testing.expect(t, waited == 5030)
}