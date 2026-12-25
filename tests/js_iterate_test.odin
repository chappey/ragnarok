package tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:js"

// What lib:js has around iterators: their own methods. What is
// expected follows the steps of ECMA-262, 17th edition, and of the proposals that iterator.odin names.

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
prints :: proc(t: ^testing.T, source, expected: string, loc := #caller_location) {
	SETUP :: `var log = (...a) => console.log(a.join(' ')), fails = f => { try { f(); return 'nothing' } catch (e) { return e.name } };
	// An iterator from 1 to n that tells when it is closed
	var upto = (n, name = 'it') => ({__proto__: Iterator.prototype, i: 0, next() { return this.i < n ? {value: ++this.i, done: false} : {value: undefined, done: true} },
		return() { log('closed', name); return {} }});
	// Fills the memory with what nothing refers to, so that a collection finds what was forgotten
	var churn = () => { for (var i = 0; i < 40; i++) [{i}, 'n' + i] };`
	strings.builder_reset(&printed)
	testing.expect(t, js.vm_init(&vm, memory[:], 1), loc = loc)
	vm.console = print
	_, error := js.vm_eval(&vm, SETUP)
	testing.expect_value(t, error, js.Error.None, loc = loc)
	_, error = js.vm_eval(&vm, source)
	if error == .None {
		error = js.vm_drain_microtasks(&vm)
	}
	if error != .None {
		fmt.sbprint(&printed, js.vm_error_text(&vm, make([]u8, 256, context.temp_allocator)) if error == .Thrown else fmt.tprint(error))
	}
	result := strings.to_string(printed)
	testing.expectf(t, result == expected, "%s\n  gave %q\n  not  %q", source, result, expected, loc = loc)
}

@(test)
js_iterator_class :: proc(t: ^testing.T) {
	prints(t, "log(fails(() => Iterator()), fails(() => new Iterator), new (class extends Iterator {}) instanceof Iterator, [].values() instanceof Iterator, (function* () {})() instanceof Iterator, new Set().keys().map(x => x))", "TypeError TypeError true true true [object Iterator Helper];")
	prints(t, "var p = Iterator.prototype; log(p.constructor === Iterator, p[Symbol.toStringTag], fails(() => { p.constructor = 1 }), fails(() => { p[Symbol.toStringTag] = '' })); var o = {__proto__: p}; o.constructor = 5; o[Symbol.toStringTag] = 'mine'; log(o.constructor, o, Object.keys(o))", "true Iterator TypeError TypeError;5 [object mine] constructor;")
	prints(t, "var it = Iterator.from({next() { return {done: this.n > 2, value: this.n++} }, n: 0}); log([...it], it.return().done, fails(() => Iterator.from(5)), [...Iterator.from('aä')], Iterator.from([1].values()).toArray())", "0,1,2 true TypeError a,ä 1;")
}

@(test)
js_iterator_lazy :: proc(t: ^testing.T) {
	prints(t, "log([...upto(6).filter(x => x % 2).map((x, i) => x * 10 + i)], [...upto(9).drop(2).take(3)], [...upto(3).flatMap(x => Array(x).fill(x))])", "closed it;10,31,52 3,4,5 1,2,2,3,3,3;")
	prints(t, "for (var x of upto(9).map(x => x + 1)) if (x > 2) break; log(x, upto(5).some(x => x == 2), upto(3).every(x => x), upto(5).find(x => x > 2), upto(4).reduce((a, b) => a + b), upto(4).reduce((a, b) => a + b, 'x'), upto(3).includes(3), upto(3).includes(1, 1), upto(3).join('-'))", "closed it;closed it;closed it;closed it;3 true true 3 10 x1234 true false 1-2-3;")
	prints(t, "log(fails(() => upto(3).map()), fails(() => upto(3).take(-1)), fails(() => upto(3).drop(NaN)), fails(() => upto(3).chunks('1')), fails(() => upto(3).windows(0)), fails(() => upto(0).reduce(() => 1)))", "closed it;closed it;closed it;closed it;closed it;TypeError RangeError RangeError TypeError RangeError TypeError;")
	prints(t, "log(JSON.stringify([...upto(5).chunks(2)]), JSON.stringify([...upto(4).windows(3)]), JSON.stringify([...upto(2).windows(3)]), JSON.stringify([...upto(2).windows(3, 'allow-partial')]))", "[[1,2],[3,4],[5]] [[1,2,3],[2,3,4]] [] [[1,2]];")
	// One that runs cannot go on, and one that is done stays so.
	prints(t, "var h = upto(3).map(() => h.next()); log(fails(() => h.next()), h.next().done, h.return().done); h = upto(3).map(x => x); log(h.return().done, h.next().done, h.return().done)", "closed it;TypeError true true;closed it;true true true;")
	// Each of them goes through the one before.
	prints(t, "var it = upto(1); for (var i = 0; i < 1e4; i++) it = it.map(x => x); log(fails(() => it.next()), it.next().done)", "RangeError true;")
}

@(test)
js_iterator_several :: proc(t: ^testing.T) {
	prints(t, "log([...Iterator.concat([1, 2], new Set([3]), upto(2))], fails(() => Iterator.concat(1)), fails(() => Iterator.concat({}))); var c = Iterator.concat(upto(2)); c.next(); c.return()", "1,2,3,1,2 TypeError TypeError;closed it;")
	prints(t, "var z = (...a) => JSON.stringify([...Iterator.zip(...a)]); log(z([[1, 2, 3], 'ab'.split('')]), z([[1, 2], ['a']], {mode: 'longest', padding: [0, 'z']}), z([]), fails(() => z([[1], [2, 3]], {mode: 'strict'})), z([[1], [2]], {mode: 'strict'}), fails(() => z([], {mode: 'x'})))", `[[1,"a"],[2,"b"]] [[1,"a"],[2,"z"]] [] TypeError [[1,2]] TypeError;`)
	prints(t, "var z = Iterator.zipKeyed({a: upto(2, 'a'), b: upto(1, 'b'), c: upto(3, 'c')}); log(JSON.stringify(z.next().value), Object.getPrototypeOf(z.next())); log(fails(() => Iterator.zip([upto(1, 'x'), upto(1, 'y'), 5])))", `closed c;closed a;{"a":1,"b":1,"c":1} [object Object];closed y;closed x;TypeError;`)
}

// What only the engine itself refers to while a script runs has to stay.
@(test)
js_iterator_keeps :: proc(t: ^testing.T) {
	prints(t, "var n = 300, it = Iterator.zip([upto(n).map(i => (churn(), 'a' + i)), upto(n).flatMap(i => (churn(), ['b' + i])), upto(n).chunks(1).map(c => (churn(), 'c' + c))]); var bad = 0, i = 0; for (var [a, b, c] of it) { i++; churn(); if (a != 'a' + i || b != 'b' + i || c != 'c' + i) bad++ } log(i, bad)", "closed it;closed it;300 0;")
	prints(t, "log(upto(400).reduce((s, x) => (churn(), 'r' + (s.length + x)), ''), upto(300).windows(3).map(w => (churn(), w.join(''))).toArray()[297], upto(200).map(x => (churn(), {toString: () => (churn(), 'q' + x)})).join('').length)", "r404 298299300 692;")
}
