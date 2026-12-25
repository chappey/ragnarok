package tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:js"

// BigInt in lib:js, against what V8 gives for the same script. Each line of what a script logs ends with a semicolon.

@(private="file")
vm: js.VM
@(private="file")
memory: [8 << 20]u8
@(private="file")
printed: strings.Builder

@(private="file")
print :: proc "contextless" (user_ptr: rawptr, level: js.Console_Level, text: string) {
	context = runtime.default_context()
	fmt.sbprintf(&printed, "%s;", text)
}

@(private="file")
run :: proc(source: string) -> js.Error {
	strings.builder_reset(&printed)
	vm.console = print
	vm.can_evaluate = true
	_, error := js.vm_eval(&vm, source)
	if error == .Thrown {
		fmt.sbprint(&printed, js.vm_error_text(&vm, make([]u8, 256, context.temp_allocator)))
	}
	return error
}

@(private="file")
prints :: proc(t: ^testing.T, source, expected: string, loc := #caller_location) {
	testing.expect(t, js.vm_init(&vm, memory[:], 1), loc = loc)
	run("var log = (...a) => console.log(a.join(' ')), fails = f => { try { f(); return 'nothing' } catch (e) { return e.name } }, code = s => fails(() => (0, eval)(s))")
	run(source)
	result := strings.to_string(printed)
	testing.expectf(t, result == expected, "%s\n  gave %q\n  not  %q", source, result, expected, loc = loc)
}

@(test)
js_bigint_literals :: proc(t: ^testing.T) {
	prints(t, "log(0n, 0xFFn, 0b101n, 0O17n, 1_000n, 123456789012345678901234567890n, -5n, typeof 1n, typeof Object(1n))", "0 255 5 15 1000 123456789012345678901234567890 -5 bigint object;")
	prints(t, "log(['01n', '1.5n', '1e3n', '.5n', '1_n', '1__0n', '0_1n', '0xn', '0b2n', '1na', '1nn', '1n\\\\u0061', '-1n ** 2n'].map(code).join())", "SyntaxError,SyntaxError,SyntaxError,SyntaxError,SyntaxError,SyntaxError,SyntaxError,SyntaxError,SyntaxError,SyntaxError,SyntaxError,SyntaxError,SyntaxError;")
	prints(t, "class A { 7n() { return 2 } } log(new A()[7](), {0x10n: 'x'}[16], [4, 5][1n], Object.keys({[-1n]: 0})); log([{a: -1n, b: [2n, -3, 0, 4, 5, 6, 7, 8, 9n]}][0].b)", "2 x 5 -1;2,-3,0,4,5,6,7,8,9;")
}

@(test)
js_bigint_operators :: proc(t: ^testing.T) {
	prints(t, "log(7n / 2n, -7n / 2n, -7n % 2n, 7n % -2n, 2n ** 100n, (-3n) ** 3n, 0n ** 0n, -(0n), 5n - 5n)", "3 -3 -1 1 1267650600228229401496703205376 -27 1 0 0;")
	prints(t, "log(1n << 100n, -5n >> 1n, -5n >> 100n, 5n << -1n, 5n >> -1n, -(2n ** 64n) >> 64n, -(2n ** 64n + 1n) >> 64n)", "1267650600228229401496703205376 -3 -1 2 10 -1 -2;")
	prints(t, "log(5n & -2n, -5n | 3n, -5n ^ 3n, 2n ** 64n & -(2n ** 32n), -(2n ** 64n) | -(2n ** 32n), ~5n, ~-1n)", "4 -5 -8 18446744073709551616 -4294967296 -6 0;")
	// Here the guess of a digit is one too high, which is rare.
	prints(t, "log(0x7fffffff800000010000000000000000n / 0x800000008000000200000005n, 0x7fffffff800000010000000000000000n % 0x800000008000000200000005n)", "4294967293 39614081266355540837921718287;")
	prints(t, "let x = 5n, o = {a: 0n}; log(x++, ++x, x--, x); o.a--; log(o.a, --o.a); x += 2n; x **= 2n; log(x)", "5 7 7 6;-1 -2;64;")
	prints(t, "log([() => 1n + 1, () => 1 * 1n, () => 1n >>> 1n, () => 1n >>> 1, () => +1n, () => 1n / 0n, () => 1n % 0n, () => 2n ** -1n, () => Math.max(1n), () => isNaN(1n)].map(fails).join())", "TypeError,TypeError,TypeError,TypeError,TypeError,RangeError,RangeError,RangeError,TypeError,TypeError;")
	prints(t, "log(1n + 'a', 'a' + 1n, `${-1n}`, !0n, 0n ? 1 : 2, 1n && 3)", "1a a1 -1 true 2 3;")
}

@(test)
js_bigint_comparing :: proc(t: ^testing.T) {
	prints(t, "log(1n < 2, 2 > 1n, 1n < 1.5, -1n > -1.5, 1n < NaN, 1n >= NaN, 1n < Infinity, 1n < '2', 1n < 'x', 1n >= 'x')", "true true true true false false true true false false;")
	prints(t, "log(9007199254740993n > 9007199254740992, 9007199254740993n == 9007199254740992, 2n ** 1024n > Number.MAX_VALUE)", "true false true;")
	prints(t, "log(1n == 1, 1n === 1, 1n === 1n, 1n == '0x1', 0n == '', 1n == true, 1n == Object(1n), 0n == null, Object.is(0n, -0n), [1n, 2n].indexOf(2n))", "true false true true true true true false true 1;")
	prints(t, "let m = new Map([[1n, 'a'], [1, 'b'], [10n ** 40n, 'c']]); for (let i = 0n; i < 50n; i++) m.set(i << 70n, i); log(m.get(1n), m.get(1), m.get(10n ** 40n), m.size, m.get(33n << 70n), m.delete(3n << 70n), m.has(3n << 70n), new Set([1n, 1n, 2n]).size)", "a b c 53 33 true false 2;")
}

@(test)
js_bigint_sets :: proc(t: ^testing.T) {
	prints(t, "let b = i => (BigInt(i) << 70n) + BigInt(i), s = (...a) => new Set(a.map(b)), show = r => typeof r == 'boolean' ? r : [...r].map(x => typeof x == 'bigint' ? x & 63n : 'n' + x).join(); for (let n of ['union', 'intersection', 'difference', 'symmetricDifference', 'isSubsetOf', 'isSupersetOf', 'isDisjointFrom']) log(show(s(1, 2, 3)[n](s(3, 4))), show(s(1, 2)[n](s(2, 1, 5))), show(s(1, 2, 5)[n](s(5, 1))), show(new Set([1n, 2])[n](new Set([1, 2n]))))", "1,2,3,4 1,2,5 1,2,5 1,n2,n1,2;3 1,2 5,1 ;1,2  2 1,n2;1,2,4 5 2 1,n2,n1,2;false true false false;false false true false;false false false true;")
	// The other set takes keys out of this one while it is read, and puts equal ones there.
	prints(t, "let b = i => (BigInt(i) << 70n) + BigInt(i), show = r => typeof r == 'boolean' ? r : [...r].map(x => x & 63n).join(); for (let n of ['union', 'intersection', 'difference', 'symmetricDifference', 'isSubsetOf', 'isSupersetOf', 'isDisjointFrom']) log(...[0, 9].map(size => { let a = new Set([1, 2, 3, 4].map(b)), turns = 0, change = k => { if (turns++ < 9) { a.delete(k); a.add(k + 0n); a.delete(b(3)); a.add(b(3)); a.delete(b(4)) } }; return show(a[n]({size, has(k) { change(k); return k != b(1) }, *keys() { for (let i of [2, 3, 4, 2, 6]) { change(b(i)); yield b(i) } }})) + '/' + show(a) }))", "1,2,3,4,6/1,2,6,3 1,2,3,4,6/1,2,6,3;2,3,6/1,2,6,3 2,3/2,1,3;1/1,2,6,3 1/1,2,3;1,4/1,2,6,3 1,4/1,2,6,3;false/1,2,3,4 false/2,1,3;false/1,2,3 false/1,2,3,4;false/1,2,3 false/1,2,3;")
	prints(t, "let m = Map.groupBy([1n << 80n, 1n, 1n << 80n, 1], x => x + x - x); log(m.size, m.get(1n << 80n).length, m.get(1n), m.get(1))", "3 2 1 1;")
}

@(test)
js_bigint_converting :: proc(t: ^testing.T) {
	prints(t, "log(BigInt(10), BigInt(' -12\\n'), BigInt('0xff'), BigInt(''), BigInt(true), BigInt(1e22), BigInt(-0), BigInt({valueOf() { return 3n }}))", "10 -12 255 0 1 10000000000000000000000 0 3;")
	prints(t, "log([() => BigInt(1.5), () => BigInt(NaN), () => BigInt('-0x1'), () => BigInt('1n'), () => BigInt('1_0'), () => BigInt(), () => BigInt(null), () => BigInt(Symbol()), () => new BigInt(1)].map(fails).join())", "RangeError,RangeError,SyntaxError,SyntaxError,SyntaxError,TypeError,TypeError,TypeError,TypeError;")
	prints(t, "log(Number(12345678901234567890n), Number(2n ** 53n + 1n), Number(2n ** 53n + 3n), Number(2n ** 1024n - 2n ** 970n), Number(2n ** 1024n - 2n ** 970n - 1n), Number(-(2n ** 1024n)), parseInt('12n'))", "12345678901234567000 9007199254740992 9007199254740996 Infinity 1.7976931348623157e+308 -Infinity 12;")
	prints(t, "log(BigInt.asIntN(8, 255n), BigInt.asIntN(8, 128n), BigInt.asIntN(8, -129n), BigInt.asIntN(0, 5n), BigInt.asUintN(8, -1n), BigInt.asUintN(65, 2n ** 65n + 3n), BigInt.asIntN(2 ** 53 - 1, -5n), fails(() => BigInt.asIntN(-1, 0n)), fails(() => BigInt.asIntN(1, 1)))", "-1 -128 127 0 255 3 -5 RangeError TypeError;")
	prints(t, "log((-255n).toString(2), (123456789012345678901234567890n).toString(36), (2n ** 100n).toString(8), (-1234567n).toLocaleString(), fails(() => 1n.toString(1)), fails(() => BigInt.prototype.toString.call(5)), Object.prototype.toString.call(1n))", "-11111111 byw97um9s91dlz68tsi 2000000000000000000000000000000000 -1,234,567 RangeError TypeError [object BigInt];")
	prints(t, "log(fails(() => JSON.stringify([1n])), structuredClone(5n), structuredClone(Object(5n)) + 1n); BigInt.prototype.toJSON = function () { return this + 'n' }; log(JSON.stringify([1n, Object(2n)]))", "TypeError 5 6;[\"1n\",\"2n\"];")
}

// The largest has 2^20 bits.
@(test)
js_bigint_limit :: proc(t: ^testing.T) {
	prints(t, "let m = (1n << 1048575n) - 1n + (1n << 1048575n); log(m.toString(16).length, [() => m + 1n, () => -m - 1n, () => ~m, () => m * m, () => m * 2n, () => m ** m, () => 1n << 1048576n, () => 1n << m, () => BigInt('0x1' + '0'.repeat(262144)), () => BigInt('9'.repeat(315653)), () => BigInt.asUintN(1048577, -1n)].map(fails).join(), 1n >> m, -1n >> m, 1n ** m, (-1n) ** m)", "262144 RangeError,RangeError,RangeError,RangeError,RangeError,RangeError,RangeError,RangeError,RangeError,RangeError,RangeError 0 -1 1 -1;")
	prints(t, "log(code('0x1' + '0'.repeat(262144) + 'n'))", "RangeError;")
}

// Each of these is one operation that takes long, and has to end when the host gives no more fuel.
@(test)
js_bigint_fuel :: proc(t: ^testing.T) {
	for source in ([?]string{"n * n", "m / n", "m % n", "3n ** 600000n", "String(m)", "m.toString(3)", "BigInt(s)", "m.toLocaleString()", "for (;;) m === k", "for (;;) m == k", "for (;;) m & n", "for (;;) keys.get(m)"}) {
		testing.expect(t, js.vm_init(&vm, memory[:], 1))
		testing.expect_value(t, run("var n = (1n << 520000n) - 3n, m = (1n << 1048000n) - 9n, k = m + 0n, s = '7'.repeat(300000), keys = new Map([[k, 1]])"), js.Error.None)
		vm.fuel, vm.on_fuel = 100_000, nil
		error := run(source)
		testing.expectf(t, error == .Timeout, "%s gave %v", source, error)
	}
	// What such work had made is collected when the host lets the same VM go on.
	for _ in 0 ..< 40 {
		vm.fuel = 100_000
		testing.expect_value(t, run("String(m)"), js.Error.Timeout)
	}
	vm.fuel = 1 << 40
	testing.expect_value(t, run("if (String(n).length != 156536) throw 1"), js.Error.None)
}

// -- Arrays and DataView --

@(test)
js_bigint_arrays :: proc(t: ^testing.T) {
	prints(t, "let a = new BigInt64Array([1n, 2n ** 63n, -1n, '7', true]), b = new BigUint64Array(a); log(a); log(b); log(a.toSorted()); log(b.toSorted()); log(a.toSorted((x, y) => x > y ? -1 : 1))", "1,-9223372036854775808,-1,7,1;1,9223372036854775808,18446744073709551615,7,1;-9223372036854775808,-1,1,1,7;1,1,7,9223372036854775808,18446744073709551615;7,1,1,-1,-9223372036854775808;")
	prints(t, "let a = BigInt64Array.of(5n, 6n, 7n); a[0]++; a[1] = 2n ** 64n + 3n; log(a, a.map(x => x * 2n), a.filter(x => x > 3n), a.slice(1), a.toReversed(), a.with(1, 9n), a.includes(3n), a.indexOf(3), a.at(9), a[7], a.reduce((x, y) => x + y)); a.fill(-4n, 1); a.copyWithin(0, 2); a.set([8n], 1); log(a)", "6,3,7 12,6,14 6,7 3,7 7,3,6 6,9,7 true -1   16;-4,8,-4;")
	prints(t, "let a = new BigInt64Array(2), u = new Uint8Array(2); log([() => { a[0] = 1 }, () => { u[0] = 1n }, () => a.fill(1), () => a.set(u), () => u.set(a), () => new Uint8Array(a), () => new BigInt64Array(u), () => a.with(0, 1), () => a.map(x => 1), () => { class X extends BigInt64Array { static get [Symbol.species]() { return Uint8Array } } new X(2).slice() }].map(fails).join())", "TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError;")
	prints(t, "let d = new DataView(new ArrayBuffer(16)); d.setBigInt64(0, -2n); d.setBigUint64(8, 0x0102030405060708n, true); log(d.getBigInt64(0), d.getBigUint64(0), d.getUint8(8), d.getBigInt64(8), d.getBigUint64(8, true)); log(fails(() => d.setBigInt64(0, 1)), fails(() => d.getBigInt64(9)))", "-2 18446744073709551614 8 578437695752307201 72623859790382856;TypeError RangeError;")
	// Items move as bits, of which a NaN can have a sign, and these BigInts those of a NaN.
	prints(t, "let u = new BigUint64Array([0xFFF8000000000000n, 5n, 0x7FF8000000000001n]), f = new Float64Array(u.buffer); log(u.toSorted()); f[1] = -1; log(f.toSorted(), f.toReversed()); let h = new Uint16Array([0xFE00, 0x3C00, 0xFC00]); log(new Float16Array(h.buffer).sort())", "5,9221120237041090561,18444492273895866368;-1,NaN,NaN NaN,-1,NaN;-Infinity,1,NaN;")
	// An array that becomes shorter while it is copied: there is no BigInt for what is missing.
	prints(t, "let b = new ArrayBuffer(32, {maxByteLength: 64}), a = new BigInt64Array(b); log(fails(() => a.with(0, {valueOf() { b.resize(16); return 1n }})), a.length)", "TypeError 2;")
}
