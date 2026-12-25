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