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
	vm.can_evaluate = true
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
// -- What does not keep its keys: 23.3, 23.4, and 26 of the 12th edition --

@(test)
js_weak_map :: proc(t: ^testing.T) {
	prints(t, "var a = {}, b = Symbol(), m = new WeakMap([[a, 1], [b, 2]]); log(m.get(a), m.get(b), m.has({}), m.get(1), m.delete(a), m.delete(a), m.has(a), m.set(a, 3) === m, m)", "1 2 false  true false false true [object WeakMap];")
	prints(t, "log(fails(() => new WeakMap([[1, 1]])), fails(() => new WeakSet().add('a')), fails(() => new WeakMap().set(Symbol.for('a'), 1)), fails(() => WeakMap()), fails(() => Map.prototype.get.call(new WeakMap, {})))", "TypeError TypeError TypeError TypeError TypeError;")
	prints(t, "var a = {}, s = new WeakSet([a, a]); log(s.has(a), s.delete(a), s.has(a), 'size' in s)", "true true false false;")
}

@(test)
js_weak_map_forgets :: proc(t: ^testing.T) {
	testing.expect(t, js.vm_init(&vm, memory[:], 1))
	run("var m = new WeakMap, s = new WeakSet")
	js.vm_gc(&vm)
	before := vm.used
	// Each value has its own key, so nothing but the entry itself keeps the two.
	run("(() => { for (var i = 0; i < 3000; i++) { var k = {}; m.set(k, {k, text: 'n' + i}); s.add(k) } })()")
	js.vm_gc(&vm)
	testing.expectf(t, vm.used < before + 100, "%d granules became %d", before, vm.used)
	// Every second one goes, and the others can still be found.
	result := run("var keys = []; for (var i = 0; i < 100; i++) { var k = {}; m.set(k, 'v' + i); s.add(k); if (i % 2) keys.push(k) }")
	testing.expect_value(t, result, "")
	js.vm_gc(&vm)
	testing.expect_value(t, run("console.log(keys.every((k, i) => m.get(k) == 'v' + (i * 2 + 1) && s.has(k)))"), "true;")
}

@(test)
js_weak_map_chains :: proc(t: ^testing.T) { // The key of each entry is only there because of the one before, in another map.
	testing.expect(t, js.vm_init(&vm, memory[:], 1))
	run("var first = {}, maps = []; (() => { var k = first; for (var i = 0; i < 500; i++) { var next = {i}, m = new WeakMap([[k, next]]); maps.unshift(m); k = next } })()")
	js.vm_gc(&vm)
	testing.expect_value(t, run("var k = first; for (var i = 499; i >= 0; i--) k = maps[i].get(k); console.log(k.i)"), "499;")
	run("k = null; first = maps[499].get(first)") // the first link is gone, and nothing else
	js.vm_gc(&vm)
	testing.expect_value(t, run("var k = first; for (var i = 498; i >= 0; i--) k = maps[i].get(k); console.log(first.i, k.i)"), "0 499;")
}

@(test)
js_weak_ref :: proc(t: ^testing.T) {
	testing.expect(t, js.vm_init(&vm, memory[:], 1))
	run("var o = {a: 1}, kept = new WeakRef(o), lost = new WeakRef({})")
	js.vm_gc(&vm)
	testing.expect_value(t, run("console.log(kept.deref() === o, lost.deref())"), "true undefined;")
	// Within one job it stays.
	run("lost = new WeakRef({b: 2}); Promise.resolve().then(() => { var a = lost.deref(); for (var i = 0; i < 1e5; i++) [i]; console.log(a === lost.deref()) })")
	js.vm_gc(&vm)
	testing.expect_value(t, run("console.log(lost.deref())"), "undefined;")
}

// When a collection comes is up to the VM, so this only counts on what has to be so whenever it does.
@(test)
js_finalization :: proc(t: ^testing.T) {
	testing.expect(t, js.vm_init(&vm, memory[:], 1))
	run("var r = new FinalizationRegistry(held => console.log(held)), o = {}, a = {}, b = {}, c = {}, token = {}; r.register(o, 'o', token); r.register(a, 'a'); r.register(b, 'b', token); r.register(c, 'c')")
	testing.expect_value(t, run("console.log(r.unregister(token), r.unregister(token))"), "true false;")
	printed := run("a = null; c = null; o = null; b = null")
	js.vm_gc(&vm)
	testing.expect_value(t, strings.concatenate({printed, run("")}, context.temp_allocator), "a;c;")

	// One that throws leaves the rest for the next time.
	errors: [dynamic; 8]string
	error_note :: proc(errors: ^[dynamic; 8]string, text: string) {
		if text != "" {
			append(errors, text)
		}
	}
	error_note(&errors, run("r = new FinalizationRegistry(held => { throw held }); r.register({}, 'x'); r.register({}, 'y')"))
	js.vm_gc(&vm)
	for _ in 0 ..< 3 {
		error_note(&errors, run(""))
	}
	testing.expect_value(t, strings.join(errors[:], ",", context.temp_allocator), "x,y")
}

// A function that causes the next call of itself does not hold up the program.
@(test)
js_finalization_without_end :: proc(t: ^testing.T) {
	testing.expect(t, js.vm_init(&vm, memory[:], 1))
	run("var n = 0, r = new FinalizationRegistry(() => { n++; r.register({}); for (var i = 0; i < 50; i++) new Array(1e4).fill(0) }); r.register({})")
	js.vm_gc(&vm)
	before := vm.fuel
	testing.expect_value(t, run(""), "")
	testing.expect(t, before - vm.fuel < 5_000_000)
	testing.expect_value(t, run("console.log(n < 9)"), "true;")
}
// -- Items of arrays that are not as the others: 9.4.2 --

@(test)
js_array_items_with_attributes :: proc(t: ^testing.T) {
	prints(t, "var a = [1, 2, 3], got; Object.defineProperty(a, 1, {get() { return 7 }, set(v) { got = v }, enumerable: true, configurable: true}); a[1] = 9; log(a, got, a.length, a.map(x => x * 2), Object.keys(a), [...a], a.indexOf(7), JSON.stringify(a))", "1,7,3 9 3 2,14,6 0,1,2 1,7,3 1 [1,7,3];")
	prints(t, "'use strict'; var a = [1, 2, 3]; Object.defineProperty(a, 0, {writable: false}); log(fails(() => { a[0] = 5 }), a[0], fails(() => a.reverse()), a); Object.defineProperty(a, 0, {writable: true}); a[0] = 6; log(a.reverse(), JSON.stringify(Object.getOwnPropertyDescriptor(a, 2)))", "TypeError 1 TypeError 1,2,3;3,2,6 {\"value\":6,\"writable\":true,\"enumerable\":true,\"configurable\":true};")
	prints(t, "'use strict'; var a = [1, 2, 3, 4]; Object.defineProperty(a, 1, {configurable: false}); log(fails(() => { a.length = 0 }), a.length, fails(() => a.shift()), fails(() => delete a[1])); a.push(5); log(a)", "TypeError 2 TypeError TypeError;2,2,5;")
	prints(t, "'use strict'; var a = [1, 2]; Object.defineProperty(a, 'length', {writable: false}); log(fails(() => a.push(3)), fails(() => { a[2] = 1 }), fails(() => a.pop()), fails(() => { a.length = 1 }), a); a[0] = 4; log(a)", "TypeError TypeError TypeError TypeError 1,;4,;")
	prints(t, "'use strict'; var a = Object.seal([1, 2, 3]); a[0] = 5; log(fails(() => delete a[0]), fails(() => a.push(1)), fails(() => { a.length = 1 }), a, Object.isSealed(a), Object.isFrozen(a)); Object.freeze(a); log(fails(() => { a[0] = 1 }), a, Object.isFrozen(a))", "TypeError TypeError TypeError 5,2,3 true false;TypeError 5,2,3 true;")
}

@(test)
js_array_far_items :: proc(t: ^testing.T) {
	prints(t, "var a = [1]; a[4294967293] = 'far'; a[1e6] = 'near'; log(a.length, Object.keys(a), a[1e6], a[4294967293], 1e6 in a); a.length = 1e6; log(a.length, Object.keys(a)); a[4294967295] = 1; log(a.length)", "4294967294 0,1000000,4294967293 near far true;1000000 0;1000000;")
	prints(t, "var a = []; a.length = 4294967295; log(a.length, fails(() => a.push(1)), a.length, a[4294967295], fails(() => { a.length = -1 }), fails(() => { a.length = 1.5 }))", "4294967295 RangeError 4294967295 1 RangeError RangeError;")
	// A length is converted twice, and what that runs may change the array.
	prints(t, "'use strict'; var a = [1, 2, 3], n = 0; log(fails(() => { a.length = {valueOf() { if (n++) Object.freeze(a); return 1 }} }), a, n); a = [1, 2, 3]; a.length = {valueOf() { a.length = 0; a.push(4, 5); return 1 }}; log(a)", "TypeError 1,2,3 2;4;")
}
// -- What makes the result of a method: 22.1.3.26, 9.4.2.3 and 22.1.3.1.1 --

@(test)
js_array_species :: proc(t: ^testing.T) {
	prints(t, "class List extends Array { get last() { return this[this.length - 1] } } var l = List.from([1, 2, 3]); log(l instanceof List, l.last, l.map(x => x * 2).last, l.filter(x => x < 3).last, l.slice(0, 1) instanceof List, l.concat([9]).last, l.splice(1).last, List.of(5).last, l.length)", "true 3 6 2 true 9 3 5 1;")
	prints(t, "var a = [1, 2]; a.constructor = {[Symbol.species]: null}; log(a.map(x => x).constructor === Array); a.constructor = {[Symbol.species]: function(n) { return {n, length: 9} }}; log(JSON.stringify(a.slice(0, 1))); a.constructor = 1; log(fails(() => a.map(x => x)))", "true;{\"0\":1,\"n\":1,\"length\":1};TypeError;")
	prints(t, "log(Array[Symbol.species] === Array, Map[Symbol.species] === Map, Object.getOwnPropertyDescriptor(Promise, Symbol.species).get.name)", "true true get [Symbol.species];")
	prints(t, "var o = {length: 2, 0: 'a', [Symbol.isConcatSpreadable]: true}, a = [1]; a[Symbol.isConcatSpreadable] = false; log([0].concat(o, 7).length, 2 in [0].concat(o), [].concat(a, a).length)", "4 false 2;")
	prints(t, "log(Array.isArray(Array.prototype), Array.prototype.length, Object.prototype.toString.call(Number.prototype), String.prototype.valueOf() === '', [].values(), new Map().keys(), new Set().values(), ''[Symbol.iterator]())", "true 0 [object Number] true [object Array Iterator] [object Map Iterator] [object Set Iterator] [object String Iterator];")
}

@(test)
js_array_methods_that_change_a_copy :: proc(t: ^testing.T) {
	prints(t, "var a = [3, , 1]; log(a.toSorted(), a.toSorted((x, y) => y - x), a.toReversed(), a.toSpliced(1, 1, 8, 9), a.with(-1, 5), 1 in a.toReversed(), a, fails(() => a.with(3, 1)))", "1,3, 3,1, 1,,3 3,8,9,1 3,,5 true 3,,1 RangeError;")
	prints(t, "var a = [1, 2, 3, 4, 5]; log(a.findLast(x => x % 2 == 0), a.findLastIndex(x => x > 9), [...a].copyWithin(0, 3), [...a].copyWithin(1, 0, 3), [...a].copyWithin(-2, -3, -1), [, 1].copyWithin(1, 0).length)", "4 -1 4,5,3,4,5 1,1,2,3,5 1,2,3,3,4 2;")
	prints(t, "var f = {length: 2 ** 53 - 1}; log(fails(() => [].push.call(f, 1)), fails(() => [].unshift.call(f, 1)), fails(() => [].splice.call(f, 0, 0, 1)), fails(() => [].slice.call(f)), fails(() => [].map.call(f, x => x)), fails(() => [].toSorted.call(f)))", "TypeError TypeError TypeError RangeError RangeError RangeError;")
}

@(test)
js_array_changed_by_callbacks :: proc(t: ^testing.T) {
	prints(t, "var a = [1, 2, 3, 4], b = {valueOf() { a.length = 1; return 0 }}; log(a.slice(b)); a = [1, 2, 3, 4]; log(a.splice(b, 3, 'x'), a); a = [1, 2, 3, 4]; log(a.copyWithin(b, 2), a.length); a = [1, 2, 3]; log(a.toSpliced(b, 1), a.fill(7, 0, 3))", "1,,,;1,, x,; 1;, 7;")
	prints(t, "var a = [1, 2, 3, 4], C = function(n) { a.length = 0; return [] }; a.constructor = {[Symbol.species]: C}; log(a.slice(1).length, a.length); var i = [1, 2][Symbol.iterator](), o = {get length() { if (!o.x) { o.x = 1; j.next() } return 3 }, 0: 'a', 1: 'b'}, j = [].values.call(o); log(j.next().value, j.next().value)", "3 0;a b;")
}
// -- What else was missing in Object, Function, Symbol, Map and String --

@(test)
js_group_by :: proc(t: ^testing.T) {
	prints(t, "var g = Object.groupBy([1, 2, 3, 4], (x, i) => x % 2 ? 'odd' : i); log(Object.keys(g), g.odd, Object.getPrototypeOf(g)); var m = Map.groupBy([1, -0, 0, 'a'], x => x == 0 ? x : 'other'); log([...m.keys()], m.get(0).length, m.get('other'), Object.is([...m.keys()][1], 0))", "1,3,odd 1,3 ;other,0 2 1,a true;")
	prints(t, "var ends = 0, i = {[Symbol.iterator]() { return this }, next() { return {value: 1, done: false} }, return() { ends++; return {} }}; log(fails(() => Object.groupBy(i, () => { throw new RangeError() })), ends, fails(() => Object.groupBy(null, x => x)), fails(() => Object.groupBy([], 1)))", "RangeError 1 TypeError TypeError;")
}

@(test)
js_objects_of_old_code :: proc(t: ^testing.T) {
	prints(t, "var o = {}; o.__defineGetter__('x', () => 5); o.__defineSetter__('x', v => { o.y = v }); o.x = 7; var p = Object.create(o); log(o.x, o.y, p.__lookupGetter__('x')(), typeof p.__lookupSetter__('x'), p.__lookupGetter__('y'))", "5 7 5 function ;")
	prints(t, "function f() {} log(f.caller, f.arguments, fails(() => (() => 1).caller), fails(() => { 'use strict'; return (function() { 'use strict' }).caller }), Object.getOwnPropertyNames(f).length > 2)", "  TypeError TypeError true;")
	prints(t, "log(Function.prototype[Symbol.hasInstance].call(Array, []), [] instanceof Array.bind(), Symbol('a')[Symbol.toPrimitive]().description, 'a'.link('\"b'), 'x'.trimLeft.name, String.raw({raw: ['a', 'b', 'c']}, 1, 2, 3))", "true true a <a href=\"&quot;b\">a</a> trimStart a1b2c;")
	prints(t, "log('a\\ud800b'.isWellFormed(), 'a\\ud83d\\ude00'.isWellFormed(), 'a\\ud800b'.toWellFormed() == 'a\\ufffdb', '\\u0130'.toLowerCase().length, fails(() => 'a'.repeat(-1)), 'ab'.repeat(-0.5) == '')", "false true true 2 RangeError true;")
}

@(test)
js_numbers_converted_once :: proc(t: ^testing.T) {
	prints(t, "var n = 0, x = {valueOf() { n++; return 3 }}; log(Math.hypot(x, 4), n, Math.hypot(), Math.hypot(-0), Math.hypot(NaN, Infinity), Math.hypot(1, NaN))", "5 1 0 0 Infinity NaN;")
	prints(t, "log(JSON.stringify([1], null, Object(2)) == '[\\n  1\\n]', JSON.parse('[1,2]', function(k, v) { if (k == 0) Object.defineProperty(this, 1, {configurable: false}); return k == 1 ? 9 : v }))", "true 1,2;")
	prints(t, "log(((a, b, c) => 1).bind(0, 1).length, fails(() => Object.hasOwn(null, {toString() { throw new RangeError() }})), Object.values({get a() { Object.defineProperty(this, 'b', {enumerable: false}); return 1 }, b: 2}))", "2 TypeError 1;")
}
// -- Promise.any, errors with a cause --

@(test)
js_promise_any :: proc(t: ^testing.T) {
	prints(t, "Promise.any([Promise.reject(1), 2, 3]).then(log); Promise.any([Promise.reject(1), Promise.reject(2)]).catch(e => log(e, e.errors, e instanceof AggregateError, Object.keys(e))); Promise.any([]).catch(e => log(e.errors.length))", "0;2;AggregateError: All promises were rejected 1,2 true ;")
	prints(t, "var w = Promise.withResolvers(); w.promise.then(v => log('with', v)); w.resolve(5); w.reject(6); Promise.try((a, b) => a + b, 1, 2).then(log); Promise.try(() => { throw 7 }).catch(e => log('threw', e))", "with 5;3;threw 7;")
}

@(test)
js_all_settled_counts_an_item_once :: proc(t: ^testing.T) {
	prints(t, "var p = Promise.resolve(1), calls = []; p.then = (yes, no) => { calls.push(yes, no); yes('a'); no('b'); no('c') }; Promise.allSettled([p, 2, 3]).then(v => { log(JSON.stringify(v)); calls[1]('d'); log(v.length, v[0].value) })", "[{\"status\":\"fulfilled\",\"value\":\"a\"},{\"status\":\"fulfilled\",\"value\":2},{\"status\":\"fulfilled\",\"value\":3}];3 a;")
}

@(test)
js_error_cause :: proc(t: ^testing.T) {
	prints(t, "var e = new TypeError('a', {cause: 5}); log(e.cause, Object.keys(e), 'cause' in new Error('a', {}), new Error('a', {cause: undefined}).hasOwnProperty('cause')); var a = new AggregateError([1, 2], 'm', {cause: e}); log(a, a.errors, a.cause === e, a instanceof Error, AggregateError.length, Object.getPrototypeOf(AggregateError) === Error)", "5  false true;AggregateError: m 1,2 true true 2 true;")
}
// -- structuredClone --

@(test)
js_structured_clone :: proc(t: ^testing.T) {
	prints(t, "var o = {a: [1, , 'x'], d: new Date(5), r: /a/gi, m: new Map([[{k: 1}, new Set([1])]]), n: Object(5), u: undefined}; o.self = o; o.a.back = o; var c = structuredClone(o); log(c !== o, c.self === c, c.a.back === c, 1 in c.a, c.a.length, c.d.getTime(), c.r, [...c.m][0][0].k, [...c.m][0][1].has(1), typeof c.n, 'u' in c)", "true true true false 3 5 /a/gi 1 true object true;")
	prints(t, "class P { constructor() { this.x = 1 } get y() { return 2 } } var c = structuredClone(new P); log(c.constructor === Object, c.x, c.y); var e = structuredClone(new RangeError('no', {cause: {z: 1}})); log(e instanceof RangeError, e, e.cause.z); class Q extends Error { name = 'Q' } e = structuredClone(new Q('m')); log(e, e.constructor === Error)", "true 1 ;true RangeError: no 1;Error: m true;")
	prints(t, "log(fails(() => structuredClone(() => 1)), fails(() => structuredClone({a: Symbol()})), fails(() => structuredClone(new WeakMap)), fails(() => structuredClone()), fails(() => structuredClone({get a() { throw new EvalError() }})))", "DataCloneError DataCloneError DataCloneError TypeError EvalError;")
	prints(t, "var deep = []; for (var i = 0; i < 5000; i++) deep = [deep]; var c = structuredClone(deep), n = 0; while (c.length) { c = c[0]; n++ } log(n); var o = {get a() { delete o.b; return 1 }, b: 2, c: 3}; log(JSON.stringify(structuredClone(o)))", "5000;{\"a\":1,\"c\":3};")
}

// A getter of the name of an error empties the Map that is being copied.
@(test)
js_structured_clone_of_what_changes :: proc(t: ^testing.T) {
	// The cause takes itself away as it is copied, and nothing else has it: for a build that collects at every allocation.
	prints(t, "var e, bad = 0, make = i => Object.defineProperty(new Error('in' + i), 'name', {get() { delete e.cause; for (var k = 0, z = []; k < i * 3; k++) z.push({k}, 'q' + k); return 'Type' + (i % 2 ? 'Error' : i) }}); for (var i = 0; i < 40; i++) { e = new Error('out'); (() => { e.cause = make(i) })(); [1, 2].map(x => ({x})); if (structuredClone(e).cause.message !== 'in' + i) bad++ } log(bad)", "0;")
	prints(t, "var m = new Map, e = new Error('x'); for (var i = 0; i < 20; i++) m.set(i, i); m.set('e', e); m.set('last', 1); Object.defineProperty(e, 'name', {get() { m.clear(); for (var i = 0; i < 99; i++) m.set({}, []); return 'Error' }}); var c = structuredClone(m); log(c.size, c.get(3), c.get('last'), m.size)", "22 3 1 99;")
}

// -- The arguments of a function, whose items are tied to its parameters --

@(test)
js_arguments_in_array_methods :: proc(t: ^testing.T) {
	prints(t, "function f(a, b) { var slice = Array.prototype.slice; a = 9; log(slice.call(arguments), Array.from(arguments), [...arguments], Array.prototype.map.call(arguments, x => x * 2)); Array.prototype.reverse.call(arguments); log(a, b); arguments[0] = 7; log(a, Array.prototype.shift.call(arguments), a, arguments.length) } f(1, 2)", "9,2 9,2 9,2 18,4;2 9;7 7 9 1;")
	prints(t, "function f(a, b, c) { Object.defineProperty(arguments, 0, {get() { return 'got' }, configurable: true}); a = 5; log(arguments[0], Array.prototype.join.call(arguments)); delete arguments[1]; b = 6; arguments[1] = 8; log(b, arguments[1]); Object.freeze(arguments); c = 1; arguments[2] = 4; log(c, arguments[2], Object.isFrozen(arguments)); arguments[7] = 1; log(7 in arguments) } f(1, 2, 3)", "got got,2,3;6 8;1 3 true;false;")
	prints(t, "function f(a) { Object.defineProperty(arguments, 0, {writable: false}); a = 2; log(arguments[0]); var o = Object.create(arguments); o[1] = 5; log(o[1], arguments[1], Object.keys(arguments)); Object.preventExtensions(arguments); arguments[3] = 1; log(3 in arguments) } f(1)", "1;5  0;false;")
	prints(t, "function f(a, b) { log([].concat(arguments).length, Array.prototype.splice.call(arguments, 0, 1), a, b, arguments.length); arguments[Symbol.isConcatSpreadable] = true; log([].concat(arguments)) } f(1, 2)", "1 1 2 2 1;2;")
}

// -- Bytes --

@(test)
js_array_buffer :: proc(t: ^testing.T) {
	prints(t, "var b = new ArrayBuffer(8), s = b.slice(2, -2); log(b.byteLength, s.byteLength, b.resizable, b.maxByteLength, ArrayBuffer.isView(b), ArrayBuffer.isView(new DataView(b)), b, ArrayBuffer.length, b instanceof ArrayBuffer)", "8 4 false 8 false true [object ArrayBuffer] 1 true;")
	prints(t, "log(fails(() => ArrayBuffer(1)), fails(() => new ArrayBuffer(-1)), fails(() => new ArrayBuffer(1e15)), fails(() => new ArrayBuffer(8, {maxByteLength: 4})), new ArrayBuffer(-0.5).byteLength, new ArrayBuffer('3.9').byteLength, new ArrayBuffer().byteLength)", "TypeError RangeError RangeError RangeError 0 3 0;")
	prints(t, "var b = new ArrayBuffer(4, {maxByteLength: 8}), v = new Uint8Array(b), f = new Uint8Array(b, 1, 3); v.fill(7); b.resize(8); log(v, v.length, f.length); b.resize(2); log(v, f.length, f.byteOffset, f[0]); b.resize(4); log(v, f); log(fails(() => b.resize(9)), fails(() => s.resize(1)), fails(() => new ArrayBuffer(1).resize(1)))", "7,7,7,7,0,0,0,0 8 3;7,7 0 0 ;7,7,0,0 7,0,0;RangeError ReferenceError TypeError;")
	prints(t, "var b = new ArrayBuffer(4), v = new Uint8Array(b); v[1] = 5; var c = b.transfer(), d = c.transferToFixedLength(2); log(b.detached, b.byteLength, v.length, v[1], c.detached, d.byteLength, new Uint8Array(d), fails(() => b.slice()), fails(() => b.transfer()), fails(() => v.fill(1)), fails(() => new Uint8Array(b)))", "true 0 0  true 2 0,5 TypeError TypeError TypeError TypeError;")
	prints(t, "var b = new Uint8Array([1, 2, 3]).buffer, [c, v] = structuredClone([b, new Uint16Array(b, 0, 1)]); log(new Uint8Array(c), v.buffer === c, v, b.byteLength); var d = structuredClone(b, {transfer: [b]}); log(b.detached, new Uint8Array(d), fails(() => structuredClone(b)), fails(() => structuredClone(1, {transfer: [1]})), fails(() => structuredClone(d, {transfer: [d, d]})), d.byteLength)", "1,2,3 true 513 3;true 1,2,3 DataCloneError DataCloneError DataCloneError 3;")
}

@(test)
js_typed_array_numbers :: proc(t: ^testing.T) {
	prints(t, "var n = [0, -0, 1.5, 2.5, -1, 127.5, 128, 254.5, 255.5, 256, 65535, 65536, 2147483648, 4294967296, -4294967297, 1e20, NaN, Infinity, '7', null]; for (var T of [Int8Array, Uint8Array, Uint8ClampedArray, Int16Array, Uint16Array, Int32Array, Uint32Array]) log(new T(n))", "0,0,1,2,-1,127,-128,-2,-1,0,-1,0,0,0,-1,0,0,0,7,0;0,0,1,2,255,127,128,254,255,0,255,0,0,0,255,0,0,0,7,0;0,0,2,2,0,128,128,254,255,255,255,255,255,255,0,255,0,255,7,0;0,0,1,2,-1,127,128,254,255,256,-1,0,0,0,-1,0,0,0,7,0;0,0,1,2,65535,127,128,254,255,256,65535,0,0,0,65535,0,0,0,7,0;0,0,1,2,-1,127,128,254,255,256,65535,65536,-2147483648,0,-1,1661992960,0,0,7,0;0,0,1,2,4294967295,127,128,254,255,256,65535,65536,2147483648,0,4294967295,1661992960,0,0,7,0;")
	prints(t, "log(new Float16Array([1.1, 65519, 65520, 6e-8, 2.9e-8, 3e-8, -0, NaN, 1.00048828125, 1.001464843750000001]).join(), Math.f16round(5.9604644775390625e-8), Math.f16round(0.00006103515625), Math.f16round(1e-9))", "1.099609375,65504,Infinity,5.960464477539063e-8,0,5.960464477539063e-8,0,NaN,1,1.001953125 5.960464477539063e-8 0.00006103515625 0;")
	prints(t, "log(new Float32Array([0.1, 1e40, NaN, -0]).join(), Object.is(new Float32Array([-0])[0], -0), new Float64Array([0.1, 1e-320])); var f = new Float64Array(1), b = new Uint8Array(f.buffer); f[0] = 1; log(b); b.fill(255); log(f[0], typeof f[0], [f[0]].includes(NaN)); b.fill(0); b[6] = 0xF1; b[7] = 0x7F; log(f[0], f[0] === undefined)", "0.10000000149011612,Infinity,NaN,0 true 0.1,1e-320;0,0,0,0,0,0,240,63;NaN number true;NaN false;")
}

// Any bits that a script can write are read as a number: a Value could be made of some.
@(test)
js_typed_array_bits :: proc(t: ^testing.T) {
	prints(t, "var f = new Float64Array(1), u = new Uint16Array(f.buffer), g = new Float32Array(1), w = new Uint16Array(g.buffer), odd = 0; for (var i = 0; i < 65536; i++) { u[3] = i; u[0] = 8; if (typeof f[0] != 'number' || typeof [f[0]][0] != 'number') odd++; w[1] = i; w[0] = 1; if (typeof g[0] != 'number') odd++ } log(odd, new DataView(f.buffer).getFloat64(0))", "0 3.785766995788768e-270;")
}

@(test)
js_typed_array_making :: proc(t: ^testing.T) {
	prints(t, "log(new Uint8Array(3), new Uint8Array([1, 2]), new Uint8Array(new Set([3, 4])), new Uint8Array({length: 2, 1: 5}), new Int16Array(new Uint8Array([200])), new Uint8Array(new Uint8Array([9]).buffer), Uint8Array.from('123', x => x * 2), Uint8Array.of(1, 2), Uint8Array.from({length: 2}, (x, i) => i))", "0,0,0 1,2 3,4 0,5 200 9 2,4,6 1,2 0,1;")
	prints(t, "var b = new ArrayBuffer(8); log(new Uint16Array(b, 2).length, new Uint16Array(b, 2, 1).length, fails(() => new Uint16Array(b, 1)), fails(() => new Uint16Array(b, 10)), fails(() => new Uint16Array(b, 2, 4)), fails(() => new Uint32Array(new ArrayBuffer(3))), fails(() => Uint8Array(1)), fails(() => new Uint8Array(-1)), fails(() => new Uint8Array(1e12)), fails(() => new Uint8Array(Symbol())))", "3 1 RangeError RangeError RangeError RangeError TypeError RangeError RangeError TypeError;")
	prints(t, "var T = Object.getPrototypeOf(Uint8Array); log(T.name, T.length, fails(() => new T), Uint8Array.name, Uint8Array.length, Uint8Array.BYTES_PER_ELEMENT, new Float64Array(0).BYTES_PER_ELEMENT, Object.prototype.toString.call(new Int8Array), T.prototype.toString === Array.prototype.toString, T.prototype.values === T.prototype[Symbol.iterator], T.prototype[Symbol.toStringTag], Object.keys(globalThis).includes('Uint8Array'), 'Uint8Array' in globalThis)", "TypedArray 0 TypeError Uint8Array 3 1 8 [object Int8Array] true true  false true;")
	prints(t, "class V extends Float32Array { get x() { return this[0] } } var v = new V([1, 2, 3]); log(v.x, v.map(a => a * 2) instanceof V, v.subarray(1).x, v.slice(2).x, v.length, v.constructor.name); V[Symbol.species]; class W extends Uint8Array { static get [Symbol.species]() { return Uint16Array } } log(new W([1]).map(x => 300), fails(() => { class X extends Uint8Array { static get [Symbol.species]() { return Array } } new X(1).map(x => x) }))", "1 true 2 3 3 V;300 TypeError;")
	prints(t, "var Uint8Array = 5; log(Uint8Array, typeof Int8Array, new Int8Array(1)); delete globalThis.DataView; log(typeof DataView)", "5 function 0;undefined;")
}

@(test)
js_typed_array_keys :: proc(t: ^testing.T) {
	prints(t, "var v = new Uint8Array([1, 2]); Object.prototype[5] = 'up'; Object.prototype['-0'] = 'up'; log(v[5], v['-0'], v['1.5'], v['01'], 5 in v, 1 in v, '-0' in v, 'NaN' in v, Object.create(v)[5], Object.create(v)[1])", "    false true false false  2;")
	prints(t, "'use strict'; var v = new Uint8Array(2); v[5] = 1; v['-0'] = 1; v['1.0'] = 1; v.x = 2; log(Object.keys(v), delete v[5], fails(() => delete v[0]), v[5]); var o = Object.create(v); o[7] = 1; o[0] = 3; log(Object.keys(o), v[0], o[7])", "0,1,1.0,x true TypeError ;0 0 ;")
	prints(t, "var v = new Uint8Array(2), d = Object.getOwnPropertyDescriptor(v, 0); log(d.value, d.writable, d.enumerable, d.configurable, fails(() => Object.defineProperty(v, 0, {get() {}})), fails(() => Object.defineProperty(v, 0, {value: 1, configurable: false})), fails(() => Object.defineProperty(v, 2, {value: 1}))); Object.defineProperty(v, 0, {value: 260}); log(v[0], fails(() => Object.freeze(v)), fails(() => Object.freeze(new Uint8Array(0))), Object.isFrozen(v), JSON.stringify(v), Object.entries(v))", "0 true true true TypeError TypeError TypeError;4 TypeError nothing false {\"0\":4,\"1\":0} 0,4,1,0;")
	prints(t, "var v = new Uint8Array(new ArrayBuffer(2, {maxByteLength: 4})); log(fails(() => Object.preventExtensions(v)), Object.isExtensible(v)); var seen = []; for (var k in v) { seen.push(k); v.buffer.resize(1) } log(seen)", "TypeError true;0;")
}

@(test)
js_typed_array_methods :: proc(t: ^testing.T) {
	prints(t, "var v = new Int16Array([5, 1, 4]); log(v.at(-1), v.indexOf(4), v.lastIndexOf(9), v.includes(1), v.join('-'), v.find(x => x < 5), v.findLastIndex(x => x > 3), v.every(x => x), v.some(x => x > 5), v.reduce((a, b) => a + b), v.reduceRight((a, b) => a + '' + b), [...v.entries()], [...v.keys()], [...v], v.toLocaleString())", "4 2 -1 true 5-1-4 1 2 true false 10 415 0,5,1,1,2,4 0,1,2 5,1,4 5,1,4;")
	prints(t, "var v = new Uint8Array([3, 1, 2]); log(v.toSorted(), v.toReversed(), v.with(1, 300), v.sort(), v.sort((a, b) => b - a), v.reverse(), v.slice(1), v.subarray(-1), v.filter(x => x > 1), v.fill(7, 1, 2), v.copyWithin(0, 1), v)", "1,2,3 2,1,3 3,44,2 7,3,3 7,3,3 7,3,3 2,3 3 2,3 7,3,3 7,3,3 7,3,3;")
	prints(t, "log(new Float64Array([3, -0, NaN, 0, -Infinity, 1e-300]).sort().map(x => 1 / x), fails(() => new Uint8Array(1).sort(1)), fails(() => new Uint8Array(1).with(1, 1)), fails(() => Uint8Array.prototype.at.call([1], 0)), fails(() => Uint8Array.prototype.length), new Uint8Array([10, 9, 1]).sort())", "0,-Infinity,Infinity,9.999999999999999e+299,0.3333333333333333,NaN TypeError RangeError TypeError TypeError 1,9,10;")
	prints(t, "var v = new Uint8Array(6); v.set([1, 2], 1); v.set(new Uint16Array([300]), 4); log(v, fails(() => v.set([1], 6)), fails(() => v.set([], -1)), fails(() => v.set(1, Infinity))); var w = new Uint16Array(v.buffer, 0, 3); w.set(v.subarray(0, 3)); log(v); v.set(v.subarray(0, 4), 1); log(v)", "0,1,2,0,44,0 RangeError RangeError RangeError;0,0,1,0,2,0;0,0,0,1,0,0;")
}

@(test)
js_data_view :: proc(t: ^testing.T) {
	prints(t, "var d = new DataView(new ArrayBuffer(16), 2); d.setInt16(0, -2); d.setInt16(2, -2, true); d.setFloat32(4, 1.5); d.setUint32(1, 0xDEADBEEF); log(new Uint8Array(d.buffer), d.byteLength, d.byteOffset, d.getUint8(1), d.getInt16(0), d.getUint32(1, true), d.getFloat64(4), d.getInt8(1)); d.setFloat16(0, 1); log(d.getFloat16(0), d.getUint16(0))", "0,0,255,222,173,190,239,192,0,0,0,0,0,0,0,0 14 2 222 -34 4022250974 -1.9406476153758862e+230 -34;1 15360;")
	prints(t, "var b = new ArrayBuffer(4), d = new DataView(b, 1, 2); log(fails(() => d.getUint8(2)), fails(() => d.getUint16(1)), fails(() => d.getUint8(-1)), fails(() => d.setUint8(5)), d.getUint8(), fails(() => new DataView(b, 5)), fails(() => new DataView(b, 1, 4)), fails(() => new DataView({})), fails(() => DataView(b)), fails(() => DataView.prototype.getInt8.call(new Uint8Array(1), 0)), DataView.prototype.setInt16.length, DataView.prototype.getInt16.name)", "RangeError RangeError RangeError RangeError 0 RangeError RangeError TypeError TypeError TypeError 2 getInt16;")
}

// The buffer goes or shrinks in whatever runs in the middle.
@(test)
js_typed_array_changed_in_between :: proc(t: ^testing.T) {
	prints(t, "var make = () => new Uint8Array(new ArrayBuffer(8, {maxByteLength: 16})).fill(1), v, evil = (f, r) => ({valueOf() { f(); return r }}), gone = () => v.buffer.transfer(), cut = () => v.buffer.resize(2), many = () => { for (var i = 0; i < 50; i++) new Uint8Array(100) }; for (var f of [gone, cut]) { log(['fill', 'set', 'with', 'at'].map(m => { v = make(); return m + fails(() => v[m](evil(() => { f(); many() }, 1), 1)) }), (v = make(), fails(() => v.slice(evil(f, 4)))), (v = make(), fails(() => v.copyWithin(evil(f, 0), 4))), (v = make(), v.subarray(0, 1), fails(() => new Uint8Array(v.buffer, evil(f, 4))))) }", "fillTypeError,setnothing,withRangeError,atnothing TypeError TypeError TypeError;fillnothing,setnothing,withnothing,atnothing nothing nothing RangeError;")
	prints(t, "var v = new Uint8Array(new ArrayBuffer(8, {maxByteLength: 16})).fill(2), seen = []; log(v.map((x, i) => { if (i == 2) v.buffer.resize(3); seen.push(x); return i }), seen.length, seen.at(-1)); v.buffer.resize(8); log(v, v.sort((a, b) => { v.buffer.resize(1); return b - a }), v.length); v.buffer.resize(4); v[0] = {valueOf() { v.buffer.transfer(); return 9 }}; log(v.length, v[0])", "0,1,2,3,4,5,6,7 8 ;2 2 1;0 ;")
	prints(t, "class S extends Uint8Array { static get [Symbol.species]() { return function (n) { v.buffer.resize(2); return new Uint8Array(v.buffer) } } } var v = new S(new ArrayBuffer(8, {maxByteLength: 8})).fill(3); log(fails(() => v.slice(0, 4)), v.length); v.buffer.resize(8); log(fails(() => v.map(x => x)), fails(() => v.filter(x => x)), v.length, v.slice(0, 1), v.length)", "TypeError 2;TypeError nothing 2 3,3 2;")
	prints(t, "var v = new Uint8Array(new ArrayBuffer(4, {maxByteLength: 4})), it = v.values(); it.next(); v.buffer.resize(1); log(it.next().done); var w = new Uint8Array(v.buffer, 0, 1), i2 = w.values(); v.buffer.resize(0); log(fails(() => i2.next())); var d = new DataView(new ArrayBuffer(4, {maxByteLength: 4}), 0, 4); log(fails(() => d.setUint32({valueOf() { d.buffer.resize(3); return 0 }}, 1)), fails(() => d.getUint8(0)), fails(() => new DataView(d.buffer, 1, {valueOf() { d.buffer.transfer(); return 1 }})))", "true;TypeError;TypeError TypeError TypeError;")
}

// A length from a script is no reason to end it, and what is not used any more makes room again.
@(test)
js_buffers_and_memory :: proc(t: ^testing.T) {
	prints(t, "log(fails(() => new ArrayBuffer(1e8)), fails(() => new Uint8Array(5e6)), fails(() => new ArrayBuffer(1, {maxByteLength: 1e8})), fails(() => new Float64Array(2 ** 29))); var n = 0; for (var i = 0; i < 200; i++) n += new Uint8Array(5e5).fill(1)[i]; log(n)", "RangeError RangeError RangeError RangeError;200;")
	testing.expect_value(t, run("var keep = []; for (;;) keep.push(new Uint8Array(1e5))"), "RangeError: Array buffer allocation failed")
	testing.expect_value(t, js.vm_set_prop(&vm, js.vm_global(&vm), "keep", js.NULL), js.Error.None)
	js.vm_gc(&vm)
	testing.expect(t, int(vm.used) * js.GRANULE < 300 << 10)
}

@(private="file")
looks, looks_left: int

@(private="file")
look :: proc "contextless" (user_ptr: rawptr) -> i64 {
	looks += 1
	looks_left -= 1
	return 2000 if looks_left > 0 else 0
}

// The host is asked in the middle of long work on bytes, not only before or after it, and can end it there. Then there is
// time for nothing, though there is room, and the VM goes on with the next script.
@(test)
js_bytes_and_fuel :: proc(t: ^testing.T) {
	WORK := [?]string {
		"f.set(v)", "v.set(f)", "new Float32Array(v)", "v.sort()", "v.toSorted()", "v.toReversed()", "f.slice()", "new TextDecoder().decode(v.fill(200))",
		"new TextEncoder().encode(wide)", "new TextEncoder().encodeInto(wide, v)", "btoa(text + text + text)", "atob(text)", "Uint8Array.from(text)", "v.subarray(0, 5e4).filter(x => 1)",
	}
	for work in WORK {
		testing.expect(t, js.vm_init(&vm, memory[:], 1))
		run("var v = new Uint8Array(2e5), f = new Float32Array(2e5), text = 'YWJj'.repeat(2e4), wide = '\\u20ac'.repeat(6e4); f.constructor = {[Symbol.species]: Float64Array}")
		vm.on_fuel = look
		vm.fuel, looks, looks_left = 2000, 0, 1000
		testing.expectf(t, run(work) == "" && looks >= 4, "%s: %d looks", work, looks)
		for left in 1 ..= 3 {
			vm.fuel, looks_left = 2000, left
			testing.expectf(t, run(work) == "Timeout", "%s goes on", work)
			vm.fuel, looks_left = 2000, 1000
			testing.expect_value(t, run("console.log(new Uint8Array([1, 2]).fill(3))"), "3,3;")
		}
	}
}

@(test)
js_library_errors_have_a_place :: proc(t: ^testing.T) {
	prints(t, "for (var f of [() => structuredClone(f), () => atob('*'), () => new Uint8Array(-1), () => crypto.randomUUID()]) try { f() } catch (e) { log(e.stack.split('\\n').length, e.stack.startsWith(e.name + ': ' + e.message + '\\n    at <anonymous>:1:')) }", "3 true;3 true;3 true;3 true;")
}
@(test)
js_buffers_of_the_host :: proc(t: ^testing.T) {
	testing.expect(t, js.vm_init(&vm, memory[:], 1))
	b, ok := js.vm_new_buffer(&vm, 6)
	testing.expect(t, ok)
	bytes, is_bytes := js.vm_bytes(js.object_value(b))
	testing.expect(t, is_bytes && len(bytes) == 6)
	copy(bytes, "abcdef")
	v, _ := js.vm_new_view(&vm, .Uint8, b, 2, 3)
	js.vm_set_prop(&vm, js.vm_global(&vm), "given", js.object_value(v))
	js.vm_gc(&vm)
	testing.expect_value(t, run("console.log(given + ' ' + new TextDecoder().decode(given)); given[0] = 65"), "99,100,101 cde;")
	bytes, _ = js.vm_bytes(js.object_value(v))
	testing.expect_value(t, string(bytes), "Ade")
	_, ok = js.vm_new_view(&vm, .Uint16, b, 2, 3)
	testing.expect(t, !ok && js.vm_error_text(&vm, make([]u8, 64, context.temp_allocator)) != "")
	_, ok = js.vm_new_buffer(&vm, -1)
	testing.expect(t, !ok)
	vm.error = .None
	testing.expect(t, js.vm_detach(js.object_value(b)) && !js.vm_detach(js.NULL))
	testing.expect_value(t, run("console.log(given.length)"), "0;")
}

@(test)
js_text_encoder :: proc(t: ^testing.T) {
	prints(t, "var e = new TextEncoder; log(e.encode('a\\u00e9\\u20ac\\ud83d\\ude00\\ud800'), e.encode(), e.encoding, e, e.encode('x') instanceof Uint8Array, fails(() => TextEncoder())); var u = new Uint8Array(5), r = e.encodeInto('a\\u20ac\\u20ac', u); log(r.read, r.written, u, fails(() => e.encodeInto('a', [])))", "97,195,169,226,130,172,240,159,152,128,239,191,189  utf-8 [object TextEncoder] true TypeError;2 4 97,226,130,172,0 TypeError;")
	prints(t, "var d = new TextDecoder, show = b => JSON.stringify(d.decode(new Uint8Array(b))); log(show([97, 226, 130, 172]), show([0xEF, 0xBB, 0xBF, 65, 0xEF, 0xBB, 0xBF]).length, show([0xC0, 0x80]).length, show([0xE2, 0x82]).length, show([0xF0, 0x9F, 65]).length, show([0xED, 0xA0, 0x80]).length, show([0xF4, 0x90, 0x80, 0x80]).length, show([0xE2, 0x28, 0xA1]).length, d.decode(), d.encoding, d.fatal, d.ignoreBOM)", "\"a\u20ac\" 4 4 3 4 5 6 5  utf-8 false false;")
	prints(t, "var d = new TextDecoder('utf-16'), out = ''; for (var b of [0xFF, 0xFE, 0x61, 0, 0x3D, 0xD8, 0, 0xDE, 0, 0xDC, 0x3D, 0xD8, 0x62, 0, 0x63]) out += d.decode(new Uint8Array([b]), {stream: true}); log(d.encoding, out + d.decode(), new TextDecoder('unicodefffe').decode(new Uint8Array([0, 65, 0x20, 0xAC]))); log(new TextDecoder('latin1').encoding, new TextDecoder(' KOI8-R').decode(new Uint8Array([0xF0, 0x41])), new TextDecoder('ascii').decode(new Uint8Array([0x80])), fails(() => new TextDecoder('utf-16', {fatal: true}).decode(new Uint8Array([1]))), fails(() => new TextDecoder('\"ascii')))",
		"utf-16le a😀\uFFFD\uFFFDb\uFFFD A€;windows-1252 ПA € TypeError RangeError;")
	prints(t, "var d = new TextDecoder('UTF8 ', {fatal: true, ignoreBOM: true}); log(d.fatal, d.decode(new Uint8Array([0xEF, 0xBB, 0xBF])).length, fails(() => d.decode(new Uint8Array([255]))), fails(() => new TextDecoder('nothing')), fails(() => d.decode('a'))); var s = new TextDecoder, out = ''; for (var b of [0xEF, 0xBB, 0xBF, 0xE2, 0x82, 0xAC, 65]) out += s.decode(new Uint8Array([b]), {stream: true}) + '|'; log(out + s.decode()); s.decode(new Uint8Array([0xE2]), {stream: true}); log(s.decode().length)", "true 1 TypeError RangeError TypeError;|||||\u20ac|A|;1;")
}

@(test)
js_base64 :: proc(t: ^testing.T) {
	prints(t, "log(btoa(''), btoa('a'), btoa('ab'), btoa('abc'), btoa('\\u00ff\\u00fe'), btoa(12), fails(() => btoa('\\u20ac')), fails(() => btoa()))", " YQ== YWI= YWJj //4= MTI= InvalidCharacterError TypeError;")
	prints(t, "log(atob('YQ=='), atob('YQ'), atob(' Y W\\nJj '), atob('//4=').charCodeAt(0), atob('').length, ['YQ=', 'Y', '=', '====', 'YQ===', 'Y=Q=', 'YW-j', 'YWJj=', 'YR=='].map(x => fails(() => atob(x))))", "a a abc 255 0 InvalidCharacterError,InvalidCharacterError,InvalidCharacterError,InvalidCharacterError,InvalidCharacterError,InvalidCharacterError,InvalidCharacterError,InvalidCharacterError,nothing;")
}

@(private="file")
count_up :: proc "contextless" (user_ptr: rawptr, into: []u8) -> bool {
	from := (^u8)(user_ptr)
	for &byte in into {
		byte = from^
		from^ += 17
	}
	return true
}

@(test)
js_random_bytes :: proc(t: ^testing.T) {
	prints(t, "var v = new Uint8Array(4).fill(9); log(fails(() => crypto.getRandomValues(v)), v, fails(() => crypto.randomUUID()))", "OperationError 0,0,0,0 OperationError;")
	from := u8(1)
	vm.random_bytes, vm.random_user_ptr = count_up, &from
	testing.expect_value(t, run("log(crypto.getRandomValues(v) === v, v, crypto.getRandomValues(new Uint16Array(1)), crypto.randomUUID(), crypto)"), "true 1,18,35,52 22085 6778899a-abbc-4dde-af00-112233445566 [object Crypto];")
	testing.expect_value(t, run("log(fails(() => crypto.getRandomValues(new Float32Array(1))), fails(() => crypto.getRandomValues(new Uint8Array(65537))), fails(() => crypto.getRandomValues([1])), new Set([1, 2, 3].map(() => crypto.randomUUID())).size)"), "TypeMismatchError QuotaExceededError TypeError 3;")
}

// -- For a host --

// `address_resolve` says what `new URL` does, with any room, and takes none of it that it was not given.
@(test)
js_address_resolve :: proc(t: ^testing.T) {
	bases := []string {
		"", "http://User:p%40w@Example.com:80/a/b/d?q=1#h", " https://a.b/c/../d/\n", "http://0x7f.1", "file:///C|/a/b", "mailto:x@y z", "data:a b#c", "odd://H/x/y",
		"odd:/x/y", "ws://[::1]:81/", "HT\tTP:\n//\u00fc@a/\u00fc/\u00fc?\u00fc#\u00fc", "/a", "http://a b/", "http://a:99999",
	}
	texts := []string {
		"", " ", "\t\n", "../c?q=1#h", "HTTP://User:pw@Example.com:80/a/b/d", "http://a/b c/\u00fc?\u00fc#x y", "http://0x7f.1/", "//x:81", "http://a/./b/../%2e/c", "/a", "?x='\"<>",
		"#a b`", "http:c", "http:/c", "http:\\\\c\\d", "https:c", "http://a b/", "http://a:80/%7E/../b?q#f", "HTTPS://[::1:0:0]:444", "http://[1:2", "mailto:x@y z", "file:///C|/a/..",
		"file:x", "file://localhost/x", "http://1.2.3/", "http://1.2.3.4.5/", "http://a.09/", "http://256.1.1.1", "data:a b#c d", "javascript:alert('1')", "..", "./.", "a/../../..", "\\\\x\\y", "//", "///",
		"http://", "http://:80", "http://@", "http://u:p@/", "http://a:/", "http://a:x/", "http://%61%2e/", "http://a%/", "x:y:z", "1x:y", "a\tb\nc\r/d", "http://a@b@c/", "\u00fc\U0001F600", ":", "://",
	}
	testing.expect(t, js.vm_init(&vm, memory[:], 1))
	run("var href = (...a) => { try { console.log(new URL(...a).href) } catch (e) { console.log('!' + e.name) } }")
	quoted :: proc(text: string) -> string {
		b := strings.builder_make(context.temp_allocator)
		for r in text {
			fmt.sbprintf(&b, "\\u{{%x}}", int(r))
		}
		return fmt.tprintf("'%s'", strings.to_string(b))
	}
	for base in bases {
		for text in texts {
			wanted := run(fmt.tprintf("href(%s%s)", quoted(text), fmt.tprintf(", %s", quoted(base)) if base != "" else ""))
			buffer: [1024]u8
			most := 6 * len(base) + 4 * len(text) + 64
			href, result := js.address_resolve(text, base, buffer[:most])
			gave := fmt.tprintf("%s;", "!TypeError" if result == .Invalid else href if result == .Valid else "no room")
			testing.expectf(t, gave == wanted, "%q from %q gave %s not %s", text, base, gave, wanted)
			for room in 0 ..< most {
				for &c in buffer {
					c = 0xEE
				}
				less, how := js.address_resolve(text, base, buffer[:room])
				testing.expectf(t, how == .No_Room || how == result && less == href_of(wanted, result), "%q from %q in %d bytes gave %q", text, base, room, less)
				for c in buffer[room:] {
					testing.expect_value(t, c, 0xEE)
				}
			}
		}
	}
	href_of :: proc(wanted: string, result: js.Address_Result) -> string {
		return wanted[:len(wanted) - 1] if result == .Valid else ""
	}
	// Whatever a script did to `URL`
	run("URL = null; Object.prototype.toString = null")
	buffer: [200]u8
	href, result := js.address_resolve("b", "http://a/", buffer[:])
	testing.expect(t, result == .Valid && href == "http://a/b")
}

// -- Proxy, Reflect and classes that extend Promise --

@(test)
js_proxy_traps :: proc(t: ^testing.T) {
	prints(t, "var said = [], h = {}; for (let k of Reflect.ownKeys(Reflect).filter(k => typeof k == 'string')) h[k] = (...a) => { said.push(k); return Reflect[k](...a) }; var p = new Proxy({a: 1}, h), show = f => { said = []; var r = f(); log(said, '=', r) }; show(() => p.a); show(() => p.b = 2); show(() => 'a' in p); show(() => delete p.b); show(() => Object.keys(p)); show(() => { var r = []; for (var k in p) r.push(k); return r }); show(() => Object.getPrototypeOf(p) === Object.prototype); show(() => Object.isFrozen(Object.freeze(p)))", "get = 1;set,getOwnPropertyDescriptor,defineProperty = 2;has = true;deleteProperty = true;ownKeys,getOwnPropertyDescriptor = a;ownKeys,getPrototypeOf,getOwnPropertyDescriptor = a;getPrototypeOf = true;preventExtensions,ownKeys,getOwnPropertyDescriptor,defineProperty,isExtensible,ownKeys,getOwnPropertyDescriptor = true;")
	prints(t, "var f = new Proxy(function (a) { this.a = a }, {apply: (t, self, args) => [self, ...args].join(), construct: (t, args, n) => ({made: args.length, same: n === f})}); log(typeof f, f.call(1, 2, 3), new f(1, 2).made, new f().same, f.name, f instanceof Function); var plain = new Proxy(class A { constructor(a) { this.a = a } }, {}); log(new plain(4).a, new plain(1) instanceof plain, new (class extends plain {})(5).a, fails(() => plain()), typeof new Proxy({}, {}), fails(() => new Proxy({}, {})()), fails(() => new (new Proxy(() => 1, {}))))", "function 1,2,3 2 true  true;4 true 5 TypeError object TypeError TypeError;")
	prints(t, "var a = new Proxy([1, 2, 3], {}); a.push(4); a.length = 3; log(Array.isArray(a), JSON.stringify(a), JSON.stringify({a}), [0].concat(a), [[a]].flat(2), a.map(x => x * 2), Array.isArray(a.slice()), Object.prototype.toString.call(a), [...a], a.sort((x, y) => y - x))", "true [1,2,3] {\"a\":[1,2,3]} 0,1,2,3 1,2,3 2,4,6 true [object Array] 1,2,3 3,2,1;")
	prints(t, "var up = new Proxy({}, {get: (t, k, r) => typeof k == 'string' ? k + (r === o) : 0, set: (t, k, v, r) => { log('set', k, v, r === o); return true }, has: (t, k) => k == 'x'}), o = Object.create(up); log(o.q, 'x' in o, 'y' in o, Object.keys(o)); o.z = 1; o[7] = 2; log(o[3], Object.keys(o))", "qtrue true false ;set z 1 true;set 7 2 true;3true ;")
	prints(t, "class B { #x = 1; static has(o) { return #x in o } } class C extends function (o) { return o } { #y = 2; static y(o) { return o.#y } } var p = new Proxy(new B, {get: () => 9}); log(B.has(p)); new C(p); log(C.y(p), Reflect.ownKeys(p))", "false;2 ;")
}

// What a trap may not say: https://262.ecma-international.org/16.0/#sec-proxy-object-internal-methods-and-internal-slots
@(test)
js_proxy_invariants :: proc(t: ^testing.T) {
	prints(t, "var fixed = Object.freeze({a: 1}), p = h => new Proxy(fixed, h), no = () => false, yes = () => true; log([() => p({get: () => 2}).a, () => p({get: () => 1}).a, () => { 'use strict'; p({set: yes}).a = 2 }, () => 'a' in p({has: no}), () => 'b' in p({has: no}), () => delete p({deleteProperty: yes}).a, () => Object.defineProperty(p({defineProperty: yes}), 'b', {value: 1}), () => Reflect.ownKeys(p({ownKeys: () => []})), () => Reflect.ownKeys(p({ownKeys: () => ['a', 'b']})), () => Reflect.ownKeys(p({ownKeys: () => ['a', 'a']})), () => Reflect.ownKeys(p({ownKeys: () => [1]})), () => Object.getPrototypeOf(p({getPrototypeOf: () => null})), () => Object.isExtensible(p({isExtensible: yes})), () => Object.setPrototypeOf(p({setPrototypeOf: yes}), null)].map(fails))", "TypeError,nothing,TypeError,TypeError,nothing,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError;")
	prints(t, "var p = h => new Proxy({a: 1}, h), d = v => () => Object.getOwnPropertyDescriptor(p({getOwnPropertyDescriptor: () => v}), 'a'); log([d(1), d({value: 1}), d({value: 1, configurable: true}), d(undefined), () => Object.preventExtensions(p({preventExtensions: () => true})), () => Object.preventExtensions(p({preventExtensions: () => false})), () => p({get: 1}).a, () => p({get: null}).a, () => new (new Proxy(class {}, {construct: () => 1})), () => { 'use strict'; p({set: () => false}).a = 1 }, () => { p({set: () => false}).a = 1 }].map(fails), Reflect.set(p({set: () => false}), 'a', 1), JSON.stringify(d({get: undefined, configurable: true})()))", "TypeError,TypeError,nothing,nothing,TypeError,TypeError,TypeError,nothing,TypeError,TypeError,nothing false {\"enumerable\":false,\"configurable\":true};")
	prints(t, "var {proxy, revoke} = Proxy.revocable({}, {}), f = Proxy.revocable(class {}, {}); proxy.a = 1; log(proxy.a, revoke(), revoke()); f.revoke(); log([() => proxy.a, () => proxy.a = 1, () => 'a' in proxy, () => delete proxy.a, () => Object.keys(proxy), () => Array.isArray(proxy), () => f.proxy(), () => new f.proxy, () => new Proxy(proxy, {}).a, () => JSON.stringify(proxy), () => { for (var k in proxy); }].map(fails), typeof proxy, typeof f.proxy, fails(() => new Proxy(proxy, {})), fails(() => Proxy({}, {})), fails(() => new Proxy(1, {})))", "1  ;TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError object function nothing TypeError TypeError;")
	prints(t, "var h = {get(t, k, r) { revoke(); for (var i = 0; i < 100; i++) [i]; return Reflect.get(t, k, r) }, ownKeys: t => { revoke(); return Reflect.ownKeys(t) }}, proxy, revoke; ({proxy, revoke} = Proxy.revocable({a: 'kept'}, h)); log(proxy.a, fails(() => proxy.a)); ({proxy, revoke} = Proxy.revocable({a: 1}, h)); log(Reflect.ownKeys(proxy), fails(() => Reflect.ownKeys(proxy)))", "kept TypeError;a TypeError;")
}

// Neither a chain of proxies nor one that leads back to itself takes the stack of the program.
@(test)
js_proxy_chains :: proc(t: ^testing.T) {
	prints(t, "var o = {}, f = () => 7; for (var i = 0; i < 5000; i++) { o = new Proxy(o, {}); f = new Proxy(f, {}) } o.x = 1; log(o.x, 'x' in o, Object.keys(o), delete o.x, Object.isExtensible(o), Object.getPrototypeOf(o) === Object.prototype, f(), Array.isArray(o), JSON.stringify(o)); for (i = 0; i < 5000; i++) o = new Proxy(o, {get: Reflect.get, ownKeys: Reflect.ownKeys, getPrototypeOf: Reflect.getPrototypeOf}); log(fails(() => o.x), fails(() => Object.keys(o)), fails(() => o instanceof Object)); o = {}; for (i = 0; i < 5000; i++) o = new Proxy({}, o); log(fails(() => o.x), 1)", "1 true x true true true 7 false {};RangeError RangeError RangeError;RangeError 1;")
	// Each takes itself out of the chain in its own trap, and nothing else has it: for a build that collects at every allocation.
	prints(t, "var x, free = trap => { x = Object.setPrototypeOf({own: 1}, new Proxy(Object.setPrototypeOf({mid: 1}, {get far() { return 1 }}), {[trap](...a) { Object.setPrototypeOf(x, null); for (var i = 0; i < 9; i++) 'q'.repeat(i); return Reflect[trap](...a) }})); return x }; for (var trap of ['getOwnPropertyDescriptor', 'ownKeys', 'getPrototypeOf', 'has', 'get']) { var s = ''; for (var k in free(trap)) s += k; log(s, typeof free(trap).__lookupGetter__('far'), 'far' in free(trap), free(trap).far, free(trap) instanceof Object) }", "ownmid function true 1 true;own function true 1 true;own function true 1 true;ownmidfar function true 1 true;ownmidfar undefined true 1 true;")
	for source in ([]string{"o.x", "'x' in o", "o.x = 1", "for (var k in o);", "o instanceof Map"}) {
		testing.expect(t, js.vm_init(&vm, memory[:], 1))
		run("var o = {}; Object.setPrototypeOf(o, new Proxy(o, {}))")
		vm.fuel = 100_000
		testing.expect_value(t, run(source), "Timeout")
		vm.fuel = 100_000
		testing.expect_value(t, run("console.log(1)"), "1;")
	}
}

@(test)
js_reflect :: proc(t: ^testing.T) {
	prints(t, "var o = {get a() { return this.b }, b: 1, set c(v) { this.d = v }, 2: 0, [Symbol.iterator]: 0}; log(Reflect.get(o, 'a', {b: 5}), Reflect.set(o, 'c', 3, o), o.d, Reflect.ownKeys(o).map(String), Reflect.has(o, 'toString'), Reflect.apply(Math.max, null, [1, 3]), Reflect.construct(Date, [0], Array) instanceof Array, Reflect, Object.keys(Reflect).length)", "5 true 3 2,a,b,c,d,Symbol(Symbol.iterator) true 3 true [object Reflect] 0;")
	prints(t, "var o = Object.freeze({a: 1}), r = {}; Object.defineProperty(r, 'q', {value: 1, configurable: true}); log(Reflect.set(o, 'a', 2), Reflect.set(o, 'b', 2), Reflect.defineProperty(o, 'b', {value: 1}), Reflect.deleteProperty(o, 'a'), Reflect.setPrototypeOf(o, null), Reflect.preventExtensions(o), Reflect.isExtensible({}), Reflect.set({}, 'q', 2, r), Reflect.set({}, 'n', 2, r), r.n, Reflect.set({}, 'n', 2, 1), Object.keys(r)); log(fails(() => Reflect.get(1, 'a')), fails(() => Reflect.apply(1)), fails(() => Reflect.construct(() => 1, [])), fails(() => Reflect.setPrototypeOf({}, 1)), fails(() => Reflect.defineProperty({}, 'a', 1)))", "false false false false false true true false true 2 false n;TypeError TypeError TypeError TypeError TypeError;")
	prints(t, "class A { set(k, v) { super[k] = v; return Object.keys(this).join() } } var a = new A; a.x = 1; log(a.set('x', 2), a.x, a.set('y', 3)); class B extends A { static s() {} } log(Object.getPrototypeOf(B.bind()) === A); Object.defineProperties(a, {get p() { a.first = Object.keys(a).length; return {value: 1} }, z: {value: 2}})", "x 2 x,y;true;")
}

@(test)
js_promise_classes :: proc(t: ^testing.T) {
	prints(t, "class P extends Promise {} var p = P.resolve(1); log(p instanceof P, p.then() instanceof P, p.catch() instanceof P, p.finally(() => 1) instanceof P, P.all([]) instanceof P, P.reject(1).catch(() => 1) instanceof P, P.resolve(p) === p, Promise.resolve(p) === p, P.withResolvers().promise instanceof P); P.all([p, 2, P.resolve(3)]).then(v => log(v)); P.any([P.reject(1)]).catch(e => log(e.name, e.errors)); (async () => { log(await p, await p.then(v => { throw v + 1 }).catch(v => v + 1), await p.finally(() => 9)) })()", "true true true true true true true false true;1,2,3;AggregateError 1;1 3 1;")
	prints(t, "class Q extends Promise { static get [Symbol.species]() { return Promise } } log(Q.resolve(1).then() instanceof Q, Q.resolve(1) instanceof Q); var count = 0; class T { constructor(f) { count++; f(v => log('got', v), v => log('not', v)) } } Promise.resolve.call(T, 5); Promise.reject.call(T, 6); var p = Promise.resolve(7); p.constructor = {[Symbol.species]: T}; p.then(v => v + 1); p.then(() => { throw 8 }); log(count, fails(() => Promise.resolve.call(1, 1)), fails(() => Promise.all.call(undefined, [])), fails(() => Promise.reject.call(function (f) { f(1, 1) })), fails(() => Promise.reject.call(function (f) { f(() => 1, () => 1); f(1, 1) })))", "false true;got 5;not 6;4 TypeError TypeError TypeError TypeError;got 8;not 8;")
}

// What a pattern does is asked for by symbols: https://262.ecma-international.org/16.0/#sec-regexpexec
@(test)
js_pattern_symbols :: proc(t: ^testing.T) {
	prints(t, "var p = {[Symbol.match]: s => 'm' + s, [Symbol.matchAll]: s => 'a' + s, [Symbol.replace]: (s, w) => 'r' + s + w, [Symbol.search]: s => 's' + s, [Symbol.split]: (s, n) => 'p' + s + n}; log('x'.match(p), fails(() => 'x'.matchAll(p)), 'x'.replace(p, 1), 'x'.search(p), 'x'.split(p, 2)); p[Symbol.match] = false; log('x'.matchAll(p), 'x'.replaceAll(p, 3), 'afalse'.includes(p))", "mx TypeError rx1 sx px2;ax rx3 false;")
	prints(t, "class R extends RegExp { exec(s) { log('exec', this.lastIndex); return super.exec(s) } } var r = new R('b', 'g'); log('abab'.replace(r, x => x + '!'), 'ab'.split(new R('b')).length, 'ab'.search(r), r.test('ab'), r.lastIndex)", "exec 0;exec 2;exec 4;exec 0;exec 1;exec 0;exec 0;ab!ab! 2 1 true 2;")
	prints(t, "var n = 0, r = /a/; r.exec = () => n++ ? null : {index: 1, 0: 'bc', 1: undefined, 2: 5, length: 3, groups: {k: 'K'}}; log('abcd'.replace(r, '<$1$2$<k>$&>')); r.exec = () => 1; log(fails(() => r.test('a'))); r.exec = 1; log(r.test('a'))", "a<5Kbc>d;TypeError;true;")
	prints(t, "var i = 'a1b2'.matchAll(/[a-z](\\d)/g); log(i, i.next().value[1], [...i].length, i.next().done, i[Symbol.iterator]() === i); log(RegExp.prototype[Symbol.split].name, RegExp[Symbol.species] === RegExp, RegExp.prototype[Symbol.replace].length)", "[object RegExp String Iterator] 1 1 true true;[Symbol.split] true 2;")
	prints(t, "log(new RegExp({[Symbol.match]: 1, source: 'q', flags: 'g', constructor: 1}), RegExp.prototype.toString.call({source: 1, flags: 2}), RegExp('\\u2028').source); var g = Object.getOwnPropertyDescriptor(RegExp.prototype, 'flags').get; log(g.call({global: 1, sticky: 'a'}), /a/y.flags, RegExp.prototype.flags === '')", "/q/g /1/2 \\u2028;gy y true;")
	prints(t, "var r = /a/g; log(r.compile('b', 'i') === r, r, r.test('B'), fails(() => r.compile(/a/, 'g')), r.compile(/c/y), r.lastIndex); log(/\\ude00/u.test('\\ud83d\\ude00'), /./gu.exec('\\u{1F600}').index); r = /^|\\udf06/gu; r.lastIndex = 1; log(r.exec('\\ud834\\udf06').index)", "true /c/y true TypeError /c/y 0;false 0;0;")
}

// The way at one go is only taken while a script changed nothing, and does not go on with what is not there any more.
@(test)
js_pattern_changes :: proc(t: ^testing.T) {
	prints(t, "var r = /a/g; log('aaa'.replace(r, () => { r.compile('(b)(c)(d)|', ''); r.lastIndex = 9; return 'x' }), r); r = /(?<n>a)/g; log('aba'.replace(r, (...a) => { r.exec = null; return a[4].n + a[2] }))", "xxx /(b)(c)(d)|/;a0ba2;")
	prints(t, "var p = RegExp.prototype, old = Object.getOwnPropertyDescriptor(p, 'flags'); delete p.flags; log(fails(() => 'a'.replaceAll(/a/g, 1)), 'aa'.replace(/a/g, 1)); Object.defineProperty(p, 'flags', {get: () => 'g', configurable: true}); log('ab'.replace(/x/g, 1)); Object.defineProperty(p, 'flags', old); log('aa'.replace(/a/g, 1))", "TypeError 1a;ab;11;")
	prints(t, "var p = RegExp.prototype; for (var k of Object.getOwnPropertyNames(p)) if (k !== 'constructor') delete p[k]; for (var i = 0, a; i < 3e4; i++) a = {i}; log('aba'.replace(/b/g, 1), 'aba'.search(/b/), fails(() => 'aba'.split(/b/)))", "a1a 1 SyntaxError;")
	prints(t, "var i = 'aa'.matchAll(/a/g), r; r = Object.getPrototypeOf(i); var o = {[Symbol.match]: undefined}, x = /a/g; x.constructor = {[Symbol.species]: function() { return {set lastIndex(v) {}, get lastIndex() { return 0 }, exec() { try { j.next() } catch (e) { log(e.name) } return null }} }}; var j = 'aa'.matchAll(x); log(j.next().done, j.next().done)", "TypeError;true true;")
	prints(t, "var r = /a/; r.lastIndex = {valueOf() { r.compile('(((((((((b)))))))))|a'); return 0 }}; log(r.exec('a').length)", "10;")
	for source in ([]string{"r.exec = () => ({0: ''}); 'a'.match(r)", "r.exec = () => ({0: ''}); 'a'.replace(r, '')", "r.exec = () => ({length: 1 / 0, 0: 'a'}); r.constructor = {[Symbol.species]: function() { return {exec: r.exec, lastIndex: 1} }}; 'ab'.split(r)"}) {
		testing.expect(t, js.vm_init(&vm, memory[:], 1))
		run("var r = /a/g")
		vm.fuel = 20_000
		testing.expect_value(t, run(source), "Timeout")
	}
}

@(test)
js_regexp_escape :: proc(t: ^testing.T) {
	prints(t, "var t = '^$.*+?()[]{}|/\\\\,-=<>#&!%:;@~\\'`\" \\n\\t\\v\\f\\r\\u00a0\\u2028\\u3000_\\u00e9\\ud83d\\ude00\\ud800'; log(RegExp.escape(t)); log(new RegExp('^' + RegExp.escape(t) + '$', 'u').test(t), ['a1', '1a', '_a', 'Z', '-', ''].map(RegExp.escape), fails(() => RegExp.escape(1)), RegExp.escape.length)", "\\^\\$\\.\\*\\+\\?\\(\\)\\[\\]\\{\\}\\|\\/\\\\\\x2c\\x2d\\x3d\\x3c\\x3e\\x23\\x26\\x21\\x25\\x3a\\x3b\\x40\\x7e\\x27\\x60\\x22\\x20\\n\\t\\v\\f\\r\\xa0\\u2028\\u3000_é😀\\ud800;true \\x611,\\x31a,_a,\\x5a,\\x2d, TypeError 1;")
}

@(test)
js_library_order :: proc(t: ^testing.T) {
	prints(t, "var a = []; Object.defineProperty(Array.prototype, 0, {set(v) { log('set', v); Object.freeze(a) }, configurable: true}); log(fails(() => a.push(1)), a.length); log([].unshift(2), [].splice(0, 0, 3).length); delete Array.prototype[0]; log([].push(1), Object.keys([].concat(5)))", "set 1;TypeError 0;set 2;set 3;1 0;1 0;")
	prints(t, "log([].sort.call({length: 1, get 0() { log('read') }}).length, fails(() => Object.setPrototypeOf(Object.prototype, {})), Reflect.setPrototypeOf(Object.prototype, null))", "1 TypeError true;")
	prints(t, "var o = {b: 1, 4294967295: 1, 4294967294: 1, 7: 1, 2147483648: 1, 3000000000: 1, a: 1}, x = []; x[4294967294] = 1; x[2147483648] = 2; x[3] = 3; log(Object.keys(o), Object.keys({...o}).length); log(Object.keys(x))", "7,2147483648,3000000000,4294967294,b,4294967295,a 7;3,2147483648,4294967294;")
	prints(t, "var r = new Int32Array(4), p = Object.create(r), n = 0, v = {valueOf() { n++; return 7 }}; log(Reflect.set(p, 9, v, r), n, Reflect.set(p, 1, v, r), r, Reflect.set(p, 9, v, p), n, Object.keys(p).length); log(fails(() => Object.seal(r)), Object.isExtensible(r), Object.isSealed(r))", "true 1 true 0,7,0,0 true 2 0;TypeError false false;")
}

@(test)
js_hyperbolic :: proc(t: ^testing.T) {
	prints(t, "log(Math.acosh(1.0000014305114746), Math.atanh(-0.9999983310699463), Math.atanh(-1), Math.atanh(2), Math.acosh(-1), Math.acosh(-Infinity), Math.acosh(-20), Object.is(Math.atanh(-0), -0), Math.acosh(1e200))", "0.0016914556651292944 -6.998237084679027 -Infinity NaN NaN NaN NaN true 461.2101657793691;")
}

@(test)
js_pattern_properties :: proc(t: ^testing.T) {
	prints(t, `log('aB1 \u03b1\u0416\u4e2d'.match(/\p{L}/gu).join(''), 'aB1\u0416'.replace(/\p{Lu}/gu, '-'), 'aB1\u0416'.replace(/\P{Lu}/gu, '-'), 'a\u03b1\u0416'.replace(/\p{Script=Greek}/gu, '-'), 'a\u03b1\u0416'.replace(/\p{sc=Cyrl}|\p{Alphabetic}/gu, '-'))`, "aB\u03b1\u0416\u4e2d a-1- -B-\u0416 a-\u0416 ---;")
	prints(t, `log(/^\p{Emoji_Presentation}$/u.test('\u{1F600}'), /\p{Any}/u.test('\ud800'), /\p{Cs}/u.test('\u{1F600}'), /^[^\p{ASCII}\d]+$/u.test('\u00e9\u0661'), /[\p{Nd}\-x]/u.test('\u0661'), /\p{scx=Deva}/u.test('\u0964'), /\p{sc=Deva}/u.test('\u0964'), /\P{Assigned}/u.test('\u0378'))`, "true true false true true true false true;")
	prints(t, `log('aB\u01c5'.replace(/\p{Lu}/giu, '-'), 'aB1'.replace(/\P{Lu}/giu, '-'), 'aB1'.replace(/[^\P{Lu}]/giu, '-'), /\u{10428}/iu.test('\u{10400}'), /[\u{10400}]/iu.test('\u{10428}'), /\u1e9e/iu.test('\u00df'), /\u1e9e/i.test('\u00df'), /[^x]/iu.test('X'))`, "--- --- aB1 true true true false false;")
	prints(t, `log(['\\p', '\\p{}', '\\p{lu}', '\\p{Script}', '\\p{Script=}', '\\p{gc=Greek}', '\\p{IsGreek}', '\\p{ L}', '\\p{Block=Thai}', '\\p{InThai}', '\\pL', '\\p{L', '[\\p{L}-z]', '\\p{ASCII=Yes}'].map(p => fails(() => new RegExp(p, 'u'))).join(' ').replace(/SyntaxError/g, 'S'), /\p{Lu}/.test('p{Lu}'))`, "S S S S S S S S S S S S S S true;")
	prints(t, `log(/^\p{space}$/u.test('\u2003'), /^\p{White_Space}$/u.test('\u2003'), fails(() => new RegExp('\\p{WSpace}', 'u')))`, "true true SyntaxError;")

	// Many large sets in one expression end for want of memory, of words or of fuel.
	testing.expect(t, js.vm_init(&vm, memory[:], 1))
	result := run("try { new RegExp('[\\\\p{L}\\\\P{Lu}]'.repeat(20000), 'iu'); console.log('made') } catch (e) { console.log(e.name) }")
	testing.expect(t, result == "SyntaxError;" || result == "Timeout" || result == "Out of memory", result)
}

@(test)
js_error_is_error :: proc(t: ^testing.T) {
	prints(t, "class E extends TypeError {} log([new Error, new E, new AggregateError([]), Object.create(Error.prototype), {stack: ''}, 1, undefined, Error].map(Error.isError), Error.isError.length); try { null.x } catch (e) { log(Error.isError(e)) }", "true,true,true,false,false,false,false,false 1;true;")
}

@(test)
js_sum_precise :: proc(t: ^testing.T) {
	prints(t, "log(Math.sumPrecise([1e20, 0.1, -1e20]), Math.sumPrecise([1e308, 1e308, -1e308]), Math.sumPrecise([1e308, 1e308]), Math.sumPrecise([5e-324, 5e-324]), Math.sumPrecise([1, 2 ** -53]), Math.sumPrecise([1, 2 ** -53, 5e-324]), Math.sumPrecise([-1, 1e-320, 1]))", "0.1 1e+308 Infinity 1e-323 1 1.0000000000000002 1e-320;")
	prints(t, "log([[], [-0], [-0, 0], [1, -1], [Infinity, 1], [Infinity, -Infinity], [NaN, 1]].map(l => 1 / Math.sumPrecise(l))); var closed = 0; log(fails(() => Math.sumPrecise({[Symbol.iterator]: () => ({next: () => ({value: '1'}), return() { closed++; return {} }})})), closed, fails(() => Math.sumPrecise()), fails(() => Math.sumPrecise([1n])), Math.sumPrecise((function*() { yield 1; yield 2 })()))", "-Infinity,-Infinity,Infinity,Infinity,0,NaN,NaN;TypeError 1 TypeError TypeError 3;")
}

@(test)
js_get_or_insert :: proc(t: ^testing.T) {
	prints(t, "var m = new Map([['a', 1]]); log(m.getOrInsert('a', 2), m.getOrInsert('b', 2), m.getOrInsertComputed('a', () => 9), m.getOrInsertComputed('c' + 1, k => k + '!'), [...m], fails(() => m.getOrInsertComputed('a', 1)))", "1 2 1 c1! a,1,b,2,c1,c1! TypeError;")
	prints(t, "var m = new Map(); log(m.getOrInsertComputed(-0, k => Object.is(k, 0)), m.getOrInsertComputed('x', k => { m.set('x', 1); m.set('y', 2); return 3 }), [...m], m.getOrInsertComputed(5n, k => { m.clear(); m.set(5n, 0); return k }), [...m], fails(() => m.getOrInsertComputed(1, () => { throw new RangeError })), m.size)", "true 3 0,true,x,3,y,2 5 5,5 RangeError 1;")
	prints(t, "var w = new WeakMap, o = {}; log(w.getOrInsert(o, 1), w.getOrInsert(o, 2), w.getOrInsertComputed({}, k => typeof k), fails(() => w.getOrInsert(1, 1)), fails(() => w.getOrInsertComputed('', () => log('no'))), fails(() => Map.prototype.getOrInsert.call(w, o, 1)), typeof Set.prototype.getOrInsert)", "1 1 object TypeError TypeError TypeError undefined;")
}

@(test)
js_bytes_as_text :: proc(t: ^testing.T) {
	prints(t, "var b = new Uint8Array([0, 251, 255, 254]); log(b.toBase64(), b.toBase64({alphabet: 'base64url', omitPadding: true}), b.toHex(), Uint8Array.fromBase64(' APv/\\n/g== '), Uint8Array.fromBase64('APv_', {alphabet: 'base64url'}), Uint8Array.fromHex('00fbFF'), Uint8Array.fromBase64('').length)", "APv//g== APv__g 00fbfffe 0,251,255,254 0,251,255 0,251,255 0;")
	prints(t, "log(['A', 'AA=', 'AAA==', 'AA==A', '====', 'A-_A', '\u00e9AAA', 'AB', 'AB=='].map(t => fails(() => Uint8Array.fromBase64(t))), ['AA', 'AB==', 'AA=='].map(t => fails(() => Uint8Array.fromBase64(t, {lastChunkHandling: 'strict'}))), Uint8Array.fromBase64('AAAAAA=', {lastChunkHandling: 'stop-before-partial'}), ['0', '0g', '\u0130\u0130'].map(t => fails(() => Uint8Array.fromHex(t))))", "SyntaxError,SyntaxError,SyntaxError,SyntaxError,SyntaxError,SyntaxError,SyntaxError,nothing,nothing SyntaxError,SyntaxError,nothing 0,0,0 SyntaxError,SyntaxError,SyntaxError;")
	prints(t, "var u = new Uint8Array(4), r = u.setFromBase64('AQIDBAUG'); log(r.read, r.written, u); log(fails(() => u.setFromBase64('CQkJ*')), u); r = u.setFromHex('0102030405'); log(r.read, r.written, u, fails(() => u.setFromHex('07xx')), u, fails(() => new Int8Array(1).toHex()), fails(() => u.toBase64({alphabet: Object('base64')})), fails(() => Uint8Array.fromBase64('', null)))", "4 3 1,2,3,0;SyntaxError 9,9,9,0;8 4 7,2,3,4 SyntaxError 7,2,3,4 TypeError TypeError TypeError;")
}

@(test)
js_json_raw :: proc(t: ^testing.T) {
	prints(t, "log(JSON.stringify({a: JSON.rawJSON('12345678901234567890'), b: [JSON.rawJSON('null')]}), JSON.stringify(JSON.rawJSON('-1.0'))); var r = JSON.rawJSON(2); log(JSON.isRawJSON(r), Object.isFrozen(r), Object.getPrototypeOf(r), r.rawJSON, JSON.isRawJSON({rawJSON: 1}), JSON.isRawJSON(1), ['', ' 1', '1 ', '{}', '[1]', '1 2', 'x'].map(t => fails(() => JSON.rawJSON(t))))", "{\"a\":12345678901234567890,\"b\":[null]} -1.0;true true  2 false false SyntaxError,SyntaxError,SyntaxError,SyntaxError,SyntaxError,SyntaxError,SyntaxError;")
	prints(t, "var l = []; JSON.parse(' [1.0, [2, 3], {\"x\": 4e0, \"y\": \"\\\\u0061\"}, 5, 9007199254740993, true] ', function (k, v, c) { if (k == '0' && this.length == 6) { this[1] = [2, 3]; this[3] = 6 } l.push(k + ':' + c.source); return v }); log(l)", "0:1.0,0:undefined,1:undefined,1:undefined,x:4e0,y:\"\\u0061\",2:undefined,3:undefined,4:9007199254740993,5:true,:undefined;")
	prints(t, "var l = []; JSON.parse('{\"a\": 1, \"b\": {\"c\": 1}, \"d\": [7, 8], \"d\": [8, 7]}', function (k, v, c) { if (k == 'a') { this.b.c = 2; this.d.length = 1; this.d.push(7, 9) } l.push(k + ':' + JSON.stringify(c)); return v }); log(l)", "a:{\"source\":\"1\"},c:{},b:{},0:{\"source\":\"8\"},1:{\"source\":\"7\"},2:{},d:{},:{};")
	// It is only made for functions that can see it, in whatever way that is.
	prints(t, "var l = [], p = c => { l.push(c && c.source); return 0 }; for (var f of [(k, v, c) => p(c), (k, v, c = 5) => p(c), (k, ...r) => p(r[1]), function () { return p(arguments[2]) }, function (k, v) { return (() => p(arguments[2]))() }, ((k, v, c) => p(c)).bind(null), new Proxy((k, v) => v, {apply: (t, h, a) => p(a[2])}), (k, v) => p(v)]) JSON.parse('[1.0]', f); log(l)", "1.0,,1.0,,1.0,,1.0,,1.0,,1.0,,1.0,,,;")
}

@(test)
js_pattern_word_edges :: proc(t: ^testing.T) {
	prints(t, `log(/\b\u017f/iu.test('\u017f'), /\b\u017f/i.test('\u017f'), /\b\u017f/u.test('\u017f'), 's\u017f k\u212a'.replace(/\b/giu, '|'), 's\u017f'.replace(/\B/giu, '-'))`, "true false false |s\u017f| |k\u212a| s-\u017f;")
}

@(test)
js_pattern_modifiers :: proc(t: ^testing.T) {
	prints(t, `log(/a(?i:b)c/.test('aBc'), /a(?i:b)c/.test('aBC'), /a(?-i:b)c/i.test('AbC'), /a(?-i:b)c/i.test('ABC'), /(?s:.)./.test('\n\n'), /(?s:.)./.test('\nx'), /a(?m:$)\n(?m:^)b$/.test('a\nb'), /(?m-i:^b)/i.exec('a\nB\nb').index)`, "true false true false false true true 4;")
	prints(t, `log(['(?-:a)', '(?ii:a)', '(?i-i:a)', '(?g:a)', '(?i)', '(?i', '(?i--s:a)', '(?u:a)', '(?I:a)'].map(p => fails(() => new RegExp(p))).join(' ').replace(/SyntaxError/g, 'S'), fails(() => new RegExp('(?i-:a)')), fails(() => new RegExp('(?ims:a)')))`, "S S S S S S S S S nothing nothing;")
	prints(t, `log(/(?i:\b)\u017f/u.test('\u017f'), /(?-i:\b)\u017f/iu.test('\u017f'))`, "true false;")
}

@(test)
js_pattern_behind :: proc(t: ^testing.T) {
	prints(t, `log('$10 e20 30'.match(/(?<=\$)\d+/)[0], '$10 e20 30'.match(/(?<![\$e\d])\d+/)[0], 'abcdef'.match(/(?<=(\w){3})f/).join(), 'abb'.match(/(?<=(a.*?)(b*))$/).join(), '1053'.match(/(?<=(\d+)(\d+))$/).join(), 'abab'.match(/(?<=\1(ab))$/) + '')`, "10 30 f,c ,a,bb ,1,053 ,ab;")
	prints(t, `log(/(?<=a(?=b)b)c/.test('abc'), /(?=a(?<=a)b)ab/.test('ab'), /(?<=^ab)c/.test('abc'), /(?<!^ab)c/.test('abc'), /(?<=\u{1F600})x/u.exec('\u{1F600}x').index, /(?<=[^x])x/u.exec('\u{1F600}x').index, 'aXbx'.replace(/(?<=x)/gi, '-'), 'a\nb'.replace(/(?<=^)/gm, '-'))`, "true true true false 2 2 aX-bx- -a\n-b;")
	prints(t, `log(['(?<=a)*', '(?<=a){2}', '(?<!a)?', '(?<=a', '(?<a'].map(p => fails(() => new RegExp(p))).join(), fails(() => new RegExp('(?=a)*')), fails(() => new RegExp('(?=a)*', 'u')))`, "SyntaxError,SyntaxError,SyntaxError,SyntaxError,SyntaxError nothing SyntaxError;")
	testing.expect(t, js.vm_init(&vm, memory[:], 1))
	vm.fuel = 200_000
	testing.expect_value(t, run("/(?<=(a|aa)*b(a|aa)*)$/.test('a'.repeat(5000))"), "Timeout")
}

@(test)
js_pattern_names :: proc(t: ^testing.T) {
	prints(t, `var r = /(?<y>\d{4})-(?<m>\d\d)|(?<m>\d\d)\/(?<y>\d{4})/; var a = r.exec('2024-05').groups, b = r.exec('05/2024').groups; log(a.y, a.m, b.y, b.m, Object.keys(b), '05/2024'.replace(r, '$<y>.$<m>'), /(?:(?<a>x)|(?<a>y))\k<a>/.test('xx'), /(?:(?<a>x)|(?<a>y))\k<a>/.test('yy'), /^(?:(?<a>x)|(?<a>y))\k<a>$/.test('xy'))`, "2024 05 2024 05 y,m 2024.05 true true false;")
	prints(t, `log(/(?<\u{61}\u0062>x)/.exec('x').groups.ab, /(?<\u03c0>x)\k<\u03c0>/u.exec('xx').groups['\u03c0'], /(?<$_1>x)/.exec('x').groups.$_1, /(?<\ud835\udc9c>x)/.exec('x').groups['\u{1d49c}'], /(?<\u{1d49c}>x)/u.exec('x').groups['\u{1d49c}'])`, "x x x x x;")
	prints(t, `log(['(?<a>x)(?<a>y)', '(?<a>x|(?<a>y))', '(?:(?<a>x)|y)(?<a>z)', '(?<1>x)', '(?<>x)', '(?<a b>x)', '(?<\\u0020>x)', '(?<a>x)\\k<b>', '(?<a>x)\\k'].map(p => fails(() => new RegExp(p))).join(' ').replace(/SyntaxError/g, 'S'), /\k<a>/.test('k<a>'))`, "S S S S S S S S S true;")
}

@(test)
js_pattern_literals :: proc(t: ^testing.T) {
	for source in ([]string{"if (0) /(/", "if (0) /a/gg", "if (0) /a/x", "if (0) /[b-a]/", "() => /\\1(?<a>)\\k<b>/", "if (0) /a**/", "if (0) /\\u{110000}/u", "if (0) /a\\\n/"}) {
		testing.expect(t, js.vm_init(&vm, memory[:], 1))
		result := run(source)
		testing.expectf(t, strings.has_prefix(result, "SyntaxError"), "%s gave %q", source, result)
	}
	prints(t, `log(fails(() => { eval }), /[/\]]+/.exec('a/]')[0], (() => /a/gimsuy.flags)(), /\//.source, 4 / 2 / 1)`, "nothing /] gimsuy \\/ 2;")
}

// https://tc39.es/proposal-await-dictionary/
@(test)
js_promise_keyed :: proc(t: ^testing.T) {
	prints(t, "var y = Symbol('y'), o = {b: Promise.resolve(1), a: 2, 7: 3, [y]: 4}; Object.defineProperty(o, 'hidden', {value: 5}); Promise.allKeyed(o).then(r => log(JSON.stringify(r), r[y], Object.getPrototypeOf(r), 'hidden' in r)); Promise.allKeyed({}).then(r => log(JSON.stringify(r)))",
		"{};{\"7\":3,\"b\":1,\"a\":2} 4  false;")
	prints(t, "Promise.allSettledKeyed({a: Promise.reject(1), ['__proto__']: 2}).then(r => log(JSON.stringify(r))); Promise.allKeyed({a: Promise.reject(3), b: 4}).catch(e => log(e)); Promise.allKeyed('ab').catch(e => log(e.name)); Promise.allKeyed({get a() { throw 5 }}).catch(e => log(e))",
		"TypeError;5;{\"a\":{\"status\":\"rejected\",\"reason\":1},\"__proto__\":{\"status\":\"fulfilled\",\"value\":2}};3;")
	// What is taken away on the way is not there, and one that answers twice only counts once.
	prints(t, "var o = {get a() { delete this.b; return 1 }, b: 2, c: 3}, twice = {then(yes) { yes(1); yes(2) }}; twice.constructor = Promise; Promise.allKeyed(o).then(r => log(JSON.stringify(r))); Promise.allKeyed({x: twice, y: 3}).then(r => log(JSON.stringify(r)))",
		"{\"a\":1,\"c\":3};{\"x\":1,\"y\":3};")
}

@(test)
js_pattern_indices :: proc(t: ^testing.T) {
	prints(t, `var m = /a(?<n>b)?(c)/d.exec('xacabc'); log(m.indices.join('|'), 'n' in m.indices.groups, m.indices.groups.n, Object.getPrototypeOf(m.indices.groups), /(b)/d.exec('ab').indices[1], /b/d.exec('b').indices.groups, 'indices' in /b/.exec('b'), Array.isArray(m.indices))`, "1,3||2,3 true   1,2  false true;")
	prints(t, `log(/a/dgimsuy.flags, /a/d.hasIndices, /a/.hasIndices, RegExp.prototype.hasIndices, fails(() => new RegExp('a', 'dd')), Object.getOwnPropertyDescriptor(RegExp.prototype, 'hasIndices').get.name); var r = /(?<a>.)/dg; log([...'xy'.matchAll(r)].map(m => m.indices.groups.a).join('|'), Object.keys(/a/d.exec('a')))`, "dgimsuy true false  SyntaxError get hasIndices;0,1|1,2 0,index,input,groups,indices;")
	prints(t, `var m = /\u{1F600}(.)/du.exec('a\u{1F600}b'); log(m.indices.join('|')); Object.defineProperty(Array.prototype, 0, {set() { log('asked') }, configurable: true}); log(/a/d.exec('a').indices[0].length); delete Array.prototype[0]`, "1,4|3,4;2;")
}

@(test)
js_pattern_sets :: proc(t: ^testing.T) {
	prints(t, `log('a1b2'.replace(/[\w--\d]/gv, '-'), 'a1b2'.replace(/[\w&&\d]/gv, '-'), 'abc'.replace(/[[a-c]--[b]]/gv, '-'), 'abc'.replace(/[^[a-c]--b]/gv, '-'), 'xabcab'.match(/[\q{ab|abc|x}]/gv), /^[\q{a|}b]$/v.test(''), /[\p{L}--[a-z]]/v.exec('ab\u00e9')[0], /a/v.flags, /a/v.unicodeSets, /a/v.unicode, /a/u.unicodeSets)`, "-1-2 a-b- -b- a-c x,abc,ab true \u00e9 v true false false;")
	prints(t, `log('x\u{1F1E9}\u{1F1EA}y'.replace(/\p{RGI_Emoji}/gv, '-'), /^\p{RGI_Emoji}$/v.test('\u{1F469}\u{1F3FB}\u200d\u{1F91D}\u200d\u{1F469}\u{1F3FF}'), /^\p{Emoji_Keycap_Sequence}$/v.test('1\ufe0f\u20e3'), /(?<=[\q{ab|b}])$/v.exec('ab').index, /[\q{AB}]/iv.exec('xaB')[0], '\u{1F600}'.match(/./gv).length, 'aB'.replace(/[^\P{Lu}]/giv, '-'), 'aB'.replace(/\P{Lu}/giv, '-'))`, "x-y true true 2 aB 1 -- aB;")
	prints(t, `log(['[a--b&&c]', '[a&&&b]', '[(]', '[a-z--b]', '[^\\q{ab}]', '\\P{RGI_Emoji}', '[^\\p{RGI_Emoji}]', '[a&&]', '[a-]', '[!!]', '[[a]', '\\q{a}', '[\\q{a]'].map(p => fails(() => new RegExp(p, 'v'))).join(' ').replace(/SyntaxError/g, 'S'), fails(() => new RegExp('a', 'uv')), fails(() => new RegExp('\\p{RGI_Emoji}', 'u')), fails(() => new RegExp('[^\\q{ab}&&a]', 'v')))`, "S S S S S S S S S S S S S SyntaxError SyntaxError nothing;")
	testing.expect(t, js.vm_init(&vm, memory[:], 1))
	result := run("try { new RegExp('['.repeat(1e5), 'v') } catch (e) { console.log(e.name) }")
	testing.expect(t, result == "RangeError;", result)
}

// What a match can begin with, and with it which places of a text are passed over
@(test)
js_pattern_firsts :: proc(t: ^testing.T) {
	prints(t, `log(['-a', 'x-b', '\u212a', '\u017f', '', '\u0436', 'zz9'].map(s => [/a|b/, /k/iu, /s/i, /s/iu, /(?:q|)$/, /[^\x00-\x7f]/, /(?<=z)\d/, /(?:x{0,2}-)+/, /(?!-)\W/, /\b[b-y]?9?$/].map(r => s.search(r)).join()).join('|'))`,
		"1,-1,-1,-1,2,-1,-1,0,-1,2|2,-1,-1,-1,3,-1,-1,0,-1,2|-1,0,-1,-1,1,0,-1,-1,0,-1|-1,-1,-1,0,1,0,-1,-1,0,-1|-1,-1,-1,-1,0,-1,-1,-1,-1,-1|-1,-1,-1,-1,1,0,-1,-1,0,-1|-1,-1,-1,-1,3,-1,2,-1,-1,3;")
	prints(t, `log('a\u{1F600}b'.search(/[^a]/u), 'a\u{1F600}b'.search(/\udE00/u), 'a\u{1F600}b'.search(/\ude00/), 'ab\u{1F600}'.replace(/[b\u{1F600}]/gu, '-'), 'aXbx'.replace(/x|\d/gi, '-'), 'abab'.replace(/(?=b)/g, '-'), 'ab'.search(/\1(b)/), 'b.a'.match(/[\q{a|}]/v)[0].length)`, "1 -1 2 a-- a-b- a-ba-b 1 0;")
}

@(test)
js_error_capture :: proc(t: ^testing.T) {
	prints(t, `function outer(limit) { return inner(limit) } function inner(limit) { var o = {name: 'N', message: 'm'}; Error.captureStackTrace(o, limit); return o.stack.split('\n').length } log(outer(), outer(inner), outer(outer), outer(log), outer(1), Error.captureStackTrace.length)`, "4 3 2 1 4 2;")
	prints(t, `class E extends Error { constructor(m) { super(m); this.name = 'E'; Error.captureStackTrace(this, E) } } var e = new E('x'); log(e.stack.split('\n').length, e.stack.startsWith('E: x\n'), Object.keys(e)); e.stack = 'mine'; Error.captureStackTrace(e); log(e.stack.split('\n')[0]); var d = Object.getOwnPropertyDescriptor((Error.captureStackTrace(d = {}), d), 'stack'); log(typeof d.value, d.writable, d.enumerable, d.configurable)`, "2 true name;E: x;string true false true;")
	prints(t, `log([() => Error.captureStackTrace(), () => Error.captureStackTrace(Object.freeze({})), () => Error.captureStackTrace(Object.freeze(new Error)), () => Error.captureStackTrace({get name() { throw new RangeError }})].map(fails))`, "TypeError,TypeError,TypeError,RangeError;")
}

// The function is called as all browsers do it, which shows where it is no real order, and whatever it does ends well.
@(test)
js_sort_steps :: proc(t: ^testing.T) {
	prints(t, `var l = [], f = (a, b) => { l.push(a + '<' + b); return a - b }; [1, 2, 3, 4].sort(f); [3, 2, 1].sort(f); log(l); log([3, 1, 2, 5, 4].sort((a, b) => a > b), [1, 2, 3, 4].sort(() => -1), [1, 2, 3].sort(() => NaN))`, "2<1,3<2,4<2,4<3,2<3,1<3,1<2;3,1,2,5,4 4,3,2,1 1,2,3;")
	prints(t, `var n = 0, up = Array.from({length: 1000}, (_, i) => i), f = (a, b) => { n++; return a - b }; up.slice().sort(f); log(n); n = 0; up.slice().reverse().sort(f); log(n); var bad = 0; for (var length of [2, 15, 16, 17, 33, 100, 1000]) for (var most of [2, 7, 1e9]) { n = 0; var a = Array.from({length}, (_, i) => ({v: Math.floor(Math.sin(i * most) * most), i})), b = a.slice().sort((x, y) => f(x.v, y.v)); bad += b.some((x, i) => i && (b[i - 1].v > x.v || b[i - 1].v == x.v && b[i - 1].i > x.i)) || new Set(b).size != length || n > length * Math.log2(length) * 1.1 + length } log(bad)`, "999;999;0;")
	prints(t, `var a = Array.from({length: 100}, (_, i) => (i * 37) % 100), k = 0; a.sort((x, y) => { a.length = 0; k++; return x - y }); log(a.length, a[99]); log(fails(() => [3, 2, 1].sort(() => { throw new RangeError }))); log(Array.from({length: 40}, (_, i) => i * 7 % 40).sort().slice(0, 5))`, "100 99;RangeError;0,1,10,11,12;")
}

@(test)
js_pattern_last :: proc(t: ^testing.T) {
	prints(t, `var R = RegExp, all = () => [R.$1, R.$2, R.$3, R.$9, R.lastMatch, R["$&"], R.lastParen, R["$+"], R.leftContext, R["$\x60"], R.rightContext, R["$'"], R.input, R.$_].join("|"); log(all()); /a(b)?(c)(x)?/.test("zzacyy"); log(all()); /no/.test("abc"); log(R.$2); R.input = 5; log(R.input === "5", R.$_, R.lastMatch); "xay".replace(/a/, () => { log(R.leftContext, R.input); return "" }); /(1)(2)(3)(4)(5)(6)(7)(8)(9)(q)/.exec("123456789q"); log(R.$9, R.lastParen)`, "|||||||||||||;|c|||ac|ac|||zz|zz|yy|yy|zzacyy|zzacyy;c;true 5 ac;x xay;9 q;")
	prints(t, `class S extends RegExp {} log(fails(() => S.$1), fails(() => S.input = 1), fails(() => Reflect.set(RegExp, "input", 1, {})), Object.keys(RegExp).length, Object.getOwnPropertyDescriptor(RegExp, "$1").set, fails(() => RegExp.input = {toString() { throw new RangeError }})); var s = "k" + "a".repeat(3); /(a+)/.test(s); s = null; for (var i = 0; i < 1e4; i++) [i]; log(RegExp.$1, RegExp.input)`, "TypeError TypeError TypeError 0  RangeError;aaa kaaa;")
}

@(test)
js_error_limit :: proc(t: ^testing.T) {
	prints(t, `var f = n => n ? f(n - 1) : new Error("q").stack.split("\n").length - 1; log(Error.stackTraceLimit, f(50)); for (var most of [3, 0, 30, -1, NaN, 2.9, "5", undefined]) { Error.stackTraceLimit = most; log(String(most), f(40)) } Error.stackTraceLimit = 1e9; log(f(300)); delete Error.stackTraceLimit; log(f(5), "stackTraceLimit" in Error); Object.defineProperty(Error, "stackTraceLimit", {get() { log("asked") }}); log(f(5))`, "10 10;3 3;0 0;30 30;-1 0;NaN 0;2.9 2;5 0;undefined 0;200;0 false;0;")
	prints(t, `var o = {}; Error.stackTraceLimit = 1; (function outer() { (function inner() { Error.captureStackTrace(o) })() })(); log(o.stack.split("\n").length); Error.stackTraceLimit = 0; var e = new Error("m"); log(e.stack); try { throw e } catch (x) { log(x.stack) } try { null.x } catch (x) { log(x.stack.split("\n").length) }`, "2;Error: m;Error: m;1;")
}

// Half a pair of surrogates stays what it is in a text that a script evaluates.
@(test)
js_source_halves :: proc(t: ^testing.T) {
	prints(t, `var half = '\ud800', low = '\udc00', q = String.fromCharCode(96), hex = s => [...Array(s.length).keys()].map(i => s.charCodeAt(i).toString(16)).join(); log([eval("'" + half + "'"), eval('"a\\n' + low + 'b"'), eval("'\\" + half + "'"), eval(q + half + '${1}' + low + q), eval('/' + half + 'a/').source, eval('/[\\' + half + ']/').source, eval('String.raw' + q + low + q), Function('return "' + half + '"')(), eval('(function () { "' + half + '" })').toString().slice(15, -3), eval("'\ud83d\ude00'")].map(hex).join('|')); log(eval('({"' + half + '": 1})')[half], (0, eval)('"' + low + '"') == low)`, "d800|61,a,dc00,62|d800|d800,31,dc00|d800,61|5b,5c,d800,5d|dc00|d800|d800|d83d,de00;1 true;")
	prints(t, `log(['\ud800', 'var a\udc00', 'a.\ud800', '\\ud800'].map(s => fails(() => eval(s))).join(), eval('/^[\ud83d\ude00]$/u').test('\u{1F600}'), eval('/^\ud83d$/').test('\ud83d'), eval('/* \ud800 */ 5 // \udc00'))`, "SyntaxError,SyntaxError,SyntaxError,SyntaxError true true 5;")
}