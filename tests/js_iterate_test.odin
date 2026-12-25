package tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:js"

// What lib:js has around iterators: their own methods, the ones of Set that take another one, and Array.fromAsync. What is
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

// A Proxy of an iterator is none itself, and each question to a Proxy is a script that can do anything.
@(test)
js_iterator_proxy :: proc(t: ^testing.T) {
	prints(t, "var h = upto(3).map(x => x), p = new Proxy(h, {}); log(fails(() => p.next()), fails(() => [...p]), fails(() => p.drop(1).next()), fails(() => { for (var x of p); }), h.next().value)", "TypeError TypeError TypeError TypeError 1;")
	prints(t, "log([...new Proxy(upto(3), {}).map(x => x * 2)])", "2,4,6;")
	prints(t, "var s = Symbol('s'), seen = [], from = new Proxy({[s]: [1], b: [2], a: [3], c: [4]}, {ownKeys(o) { seen.push('keys'); churn(); return [s, 'b', 'a', 'c'] }, getOwnPropertyDescriptor(o, k) { seen.push('own ' + String(k)); churn(); if (k == 'b') delete o.a; return Reflect.getOwnPropertyDescriptor(o, k) }, get(o, k) { seen.push('get ' + String(k)); churn(); return o[k] }}); var [r] = Iterator.zipKeyed(from); log(seen); log(Reflect.ownKeys(r).map(String), r[s], r.b, r.c)", "keys,own Symbol(s),get Symbol(s),own b,get b,own a,own c,get c;b,c,Symbol(s) 1 2 4;")
	prints(t, "log(fails(() => Iterator.zipKeyed(new Proxy({a: upto(2, 'a'), b: 1}, {getOwnPropertyDescriptor(o, k) { if (k == 'b') throw new RangeError; return Reflect.getOwnPropertyDescriptor(o, k) }}))))", "closed a;RangeError;")
	prints(t, "var seen = [], p = new Proxy({}, {getOwnPropertyDescriptor(o, k) { seen.push('own'); churn(); return Reflect.getOwnPropertyDescriptor(o, k) }, defineProperty(o, k, d) { seen.push('define'); churn(); return Reflect.defineProperty(o, k, d) }}); var {set} = Object.getOwnPropertyDescriptor(Iterator.prototype, Symbol.toStringTag); set.call(p, 'n' + 1); log(seen, p[Symbol.toStringTag])", "own,define n1;")
}
// What only the engine itself refers to while a script runs has to stay.
@(test)
js_iterator_keeps :: proc(t: ^testing.T) {
	prints(t, "var n = 300, it = Iterator.zip([upto(n).map(i => (churn(), 'a' + i)), upto(n).flatMap(i => (churn(), ['b' + i])), upto(n).chunks(1).map(c => (churn(), 'c' + c))]); var bad = 0, i = 0; for (var [a, b, c] of it) { i++; churn(); if (a != 'a' + i || b != 'b' + i || c != 'c' + i) bad++ } log(i, bad)", "closed it;closed it;300 0;")
	prints(t, "log(upto(400).reduce((s, x) => (churn(), 'r' + (s.length + x)), ''), upto(300).windows(3).map(w => (churn(), w.join(''))).toArray()[297], upto(200).map(x => (churn(), {toString: () => (churn(), 'q' + x)})).join('').length)", "r404 298299300 692;")
	prints(t, "var s = new Set(upto(200).map(x => 'k' + x)), o = {size: 1e9, has: x => (s.delete(x), churn(), true), keys: () => upto(200).map(x => (churn(), 'k' + x))}; var i = s.intersection(o); log(s.size, i.size, [...i][199]); s = new Set(['k1', 'z']); o.size = 0; log([...s.union(o)].length, [...s.symmetricDifference(o)].length, [...s.difference(o)], s.isDisjointFrom(o))", "0 200 k200;closed it;201 200 z false;")
	prints(t, "async function f() { var it = upto(300).map(x => (churn(), Promise.resolve('p' + x))); var a = await Array.fromAsync(it, async x => (churn(), x + '!')); log(a.length, a[299], a.every((x, i) => x == 'p' + (i + 1) + '!')) } f()", "300 p300! true;")
}

@(test)
js_set_relations :: proc(t: ^testing.T) {
	prints(t, "var a = new Set([1, 2, 3]), b = new Set([3, 4]); log([...a.union(b)], [...a.intersection(b)], [...a.difference(b)], [...a.symmetricDifference(b)], a.isSubsetOf(b), a.isSupersetOf(new Set([1])), a.isDisjointFrom(b), new Set([3]).isSubsetOf(b))", "1,2,3,4 3 1,2 1,2,4 false true false true;")
	prints(t, "var a = new Set([1, -0]); log(fails(() => a.union([1])), fails(() => a.union({size: -1})), fails(() => a.union({size: 1})), fails(() => Set.prototype.union.call(new Map, a)), Object.is([...a.union(new Map([[2, 3]]))][1], 0), [...a.union(new Map([[2, 3]]))])", "TypeError RangeError TypeError TypeError true 1,0,2;")
	// Ones that change it while it is looked at
	prints(t, "var s = new Set([1, 2, 3]), other = {size: 9, has(x) { if (s.has(2)) { s.clear(); s.add(7).add(1) } return true }, keys() {}}; log([...s.intersection(other)], [...s]); s = new Set([1, 2]); log(s.isSubsetOf({size: 9, has: x => (x < 50 && s.add(x + 1), x < 50), keys() {}}), s.size)", "1,7 7,1;false 50;")
}

@(test)
js_array_from_async :: proc(t: ^testing.T) {
	prints(t, "Array.fromAsync([1, Promise.resolve(2)]).then(a => log('sync', a)); Array.fromAsync({length: 2, 0: Promise.resolve('x'), 1: 'y'}, (v, i) => v + i).then(a => log('like', a)); (async () => log('async', await Array.fromAsync((async function* () { yield 1; yield 2 })(), async x => x * 2)))()", "like x0,y1;sync 1,2;async 2,4;")
	prints(t, "Array.fromAsync(upto(3), () => { throw 'no' }).catch(e => log(e)); Array.fromAsync(null).catch(e => log(e.name)); Array.fromAsync([], 1).catch(e => log(e.name)); Array.fromAsync([Promise.reject('r')]).catch(e => log(e))", "TypeError;TypeError;closed it;r;no;")
}
