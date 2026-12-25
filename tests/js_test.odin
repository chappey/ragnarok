package tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:js"
import "lib:url"

/*
What a script gives, as String() writes it, is what ECMA-262 (https://262.ecma-international.org/11.0/) says and what V8
gives for the same text. What a script must not do to its host is after that.
*/

@(private="file")
vm: js.VM
@(private="file")
memory: [4 << 20]u8
@(private="file")
printed: strings.Builder

@(private="file")
print :: proc "contextless" (user_ptr: rawptr, level: js.Console_Level, text: string) {
	context = runtime.default_context()
	fmt.sbprintf(&printed, "%v:%s;", level, text)
}

@(private="file")
start :: proc(t: ^testing.T, bytes := len(memory), loc := #caller_location) {
	testing.expect(t, js.vm_init(&vm, memory[:bytes], 1), loc = loc)
	vm.can_evaluate = true
}

@(private="file")
text_of :: proc(v: js.Value) -> string {
	f, _ := js.vm_get_prop(&vm, js.vm_global(&vm), "String")
	s, error := js.vm_call(&vm, f, js.UNDEFINED, v)
	if error != .None {
		return js.error_text(error)
	}
	return js.string_text(js.as_string(s), make([]u8, 4096, context.temp_allocator))
}

// Runs a script and what waits for promises then, and gives its result, or what it threw.
@(private="file")
run :: proc(source: string) -> string {
	v, error := js.vm_eval(&vm, source)
	if error != .None {
		text := js.vm_error_text(&vm, make([]u8, 256, context.temp_allocator))
		return text if error == .Thrown else fmt.tprint(error)
	}
	return text_of(v)
}

@(private="file")
is :: proc(t: ^testing.T, source, expected: string, loc := #caller_location) {
	start(t, loc = loc)
	result := run(source)
	testing.expectf(t, result == expected, "%s\n  gave %q\n  not  %q", source, result, expected, loc = loc)
}

// The kind of error that a script ends with
@(private="file")
throws :: proc(t: ^testing.T, source, kind: string, loc := #caller_location) {
	start(t, loc = loc)
	result := run(source)
	testing.expectf(t, vm.error == .Thrown && strings.has_prefix(result, kind), "%s\n  gave %q\n  not  %s", source, result, kind, loc = loc)
}

// `log` has what happened, once every promise is through.
@(private="file")
later :: proc(t: ^testing.T, source, expected: string, loc := #caller_location) {
	start(t, loc = loc)
	run(strings.concatenate({"var log = [];", source}, context.temp_allocator))
	testing.expect_value(t, js.vm_drain_microtasks(&vm), js.Error.None, loc = loc)
	result := run("log.join()")
	testing.expectf(t, result == expected, "%s\n  gave %q\n  not  %q", source, result, expected, loc = loc)
}

// -- Lexical grammar: 11 --

@(test)
js_numbers_written :: proc(t: ^testing.T) {
	is(t, "[0x1F, 0b101, 0o17, 1e3, .5, 5., 1.5e-3, 017, 089].join()", "31,5,15,1000,0.5,5,0.0015,15,89")
	throws(t, "3in []", "SyntaxError")
	throws(t, "0b12", "SyntaxError")
	throws(t, "'use strict'; 017", "SyntaxError")
}

@(test)
js_strings_written :: proc(t: ^testing.T) {
	is(t, `"a\x41\u0042\u{43}\n\t\0\'\"\\".length`, "10")
	is(t, `"\u{1F600}".length + "\u{1F600}"`, "2\U0001F600")
	is(t, "'a\\\nb'", "ab")
	throws(t, "'a\nb'", "SyntaxError")
	throws(t, `"\u{110000}"`, "SyntaxError")
}

@(test)
js_templates :: proc(t: ^testing.T) {
	is(t, "`a${1 + 1}b${`n${[3]}`}`", "a2bn3")
	is(t, "`\\${1}\n$`", "${1}\n$")
	throws(t, "`a${1`", "SyntaxError")
}

@(test)
js_comments_and_spaces :: proc(t: ^testing.T) {
	is(t, "/* a\n* / */ 1 // 2\n+ /**/ 1", "2")
	is(t, "var x\u00A0=\uFEFF1\u2028x", "1")
	throws(t, "/* a", "SyntaxError")
	is(t, "<!-- a\nvar x = 3 <!-- b\n --> c\n/*\n*/ --> d\nx --> 0", "true")
	is(t, "--> a\n1", "1")
}

@(test)
js_semicolons :: proc(t: ^testing.T) { // 11.9
	is(t, "var a = 1\nvar b = a\n++b\nb", "2")
	is(t, "(function () { return\n1 })()", "undefined")
	is(t, "var a = 1, b = [2]\n;[a] = b\na", "2")
	throws(t, "var a = 1 var b", "SyntaxError")
	throws(t, "throw\n1", "SyntaxError")
}

@(test)
js_names :: proc(t: ^testing.T) {
	is(t, `var \u0061b = 1, $_ = 2, \u{63} = 3; ab + $_ + c`, "6")
	is(t, "var \u00fc = 1; \u00fc", "1")
	is(t, "var of = 1, get = 2, async = 3; of + get + async", "6")
	throws(t, "var class", "SyntaxError")
}

// -- Expressions: 12 --

@(test)
js_arithmetic :: proc(t: ^testing.T) {
	is(t, "[1 + 2 * 3, 7 % -3, -7 % 3, 2 ** 3 ** 2, (-2) ** 3, 1 / 3, 0.1 + 0.2].join()", "7,1,-1,512,-8,0.3333333333333333,0.30000000000000004")
	is(t, "[1 / 0, -1 / 0, 0 / 0, 1 / -0, 5 % 0].join()", "Infinity,-Infinity,NaN,-Infinity,NaN")
	throws(t, "-2 ** 2", "SyntaxError")
}

@(test)
js_whole_numbers_overflow :: proc(t: ^testing.T) { // from an int to a double and back
	is(t, "[2147483647 + 1, -2147483648 - 1, 65536 * 65536, 2147483647 * 2147483647, -(-2147483648)].join()", "2147483648,-2147483649,4294967296,4611686014132420600,2147483648")
	is(t, "var i = 2147483647; i++; var j = -2147483648; --j; i + ',' + j", "2147483648,-2147483649")
	is(t, "Object.is(0 * -1, -0) && Object.is(-0 + 0, 0) && Object.is(-(0), -0) && Object.is(-4 % 2, -0)", "true")
}

@(test)
js_bits :: proc(t: ^testing.T) {
	is(t, "[5 & 3, 5 | 3, 5 ^ 3, ~5, 1 << 31, 1 << 32, -1 >> 1, -1 >>> 0, -1 >>> 28, 4294967297 | 0, NaN | 0, 1e21 | 0].join()", "1,7,6,-6,-2147483648,1,-1,4294967295,15,1,0,-559939584")
}

@(test)
js_plus :: proc(t: ^testing.T) {
	is(t, "[1 + '2', '3' - 1, [] + {}, [] + [], null + 1, undefined + 1, true + true, '' + -0].join('|')", "12|2|[object Object]||1|NaN|2|0")
	is(t, "+'0x10' + +' 12 ' + +'' + +[5]", "33")
}

@(test)
js_equality :: proc(t: ^testing.T) { // 7.2.15
	is(t, "[null == undefined, null == 0, '1' == 1, true == '1', [1] == 1, NaN == NaN, '' == 0, ({}) == '[object Object]'].join()", "true,false,true,true,true,false,true,true")
	is(t, "[1 === 1.0, '1' === 1, NaN !== NaN, 0 === -0, 'ab' === 'a' + 'b'].join()", "true,false,true,true,true")
}

@(test)
js_order :: proc(t: ^testing.T) {
	is(t, "['b' > 'a', 'B' < 'a', '10' < '9', '10' < 9, null >= 0, undefined >= 0, NaN < 1, 'a' < 'ab'].join()", "true,true,true,false,true,false,false,true")
}

@(test)
js_logic :: proc(t: ^testing.T) {
	is(t, "[0 || 'a', 0 ?? 'a', null ?? 'b', '' && 1, 1 && 2, !'' && !0].join()", "a,0,b,,2,true")
	is(t, "var n = 0, f = () => ++n; true || f(); false && f(); 1 ?? f(); n", "0")
	throws(t, "1 || 2 ?? 3", "SyntaxError")
}

@(test)
js_assignment :: proc(t: ^testing.T) {
	is(t, "var a = 5; a += 2; a -= 1; a *= 3; a /= 2; a %= 5; a **= 2; a <<= 3; a >>= 1; a >>>= 1; a |= 9; a &= 12; a ^= 5; a", "13")
	is(t, "var a = null, b = 1, c = 0; a ??= 2; b &&= 3; c ||= 4; [a, b, c].join()", "2,3,4")
	is(t, "var o = {n: 1}; o.n++; ++o['n']; o.n += o.n--; o.n", "6")
	throws(t, "1 = 2", "SyntaxError")
	throws(t, "const a = 1; a = 2", "TypeError")
}

@(test)
js_unary :: proc(t: ^testing.T) {
	is(t, "[typeof 1, typeof 'a', typeof null, typeof undefined, typeof {}, typeof (() => 1), typeof Symbol(), typeof missing, typeof true].join()", "number,string,object,undefined,object,function,symbol,undefined,boolean")
	is(t, "var o = {a: 1, b: 2}; [delete o.a, 'a' in o, delete o.c, void 0].join()", "true,false,true,")
}

@(test)
js_optional_chains :: proc(t: ^testing.T) { // 12.3.9
	is(t, "var o = {a: {b() { return this.c }, c: 7}}, n = null; [o?.a?.b(), n?.a.b.c(), o.x?.(), o?.['a'].c, (o?.a.b)?.call({c: 1})].join()", "7,,,7,1")
	is(t, "var o = {v: 4, f() { return this.v }}; (o?.f)()", "4")
	is(t, "var n = 0; null?.[n++]; n", "0")
	throws(t, "var o = {}; o?.a.b", "TypeError")
	throws(t, "var o = {}; o?.a = 1", "SyntaxError")
}

@(test)
js_comma_and_conditional :: proc(t: ^testing.T) {
	is(t, "(1, 2, 3) + (0 ? 1 : '' ? 2 : 3)", "6")
}

@(test)
js_in_and_instanceof :: proc(t: ^testing.T) {
	is(t, "[1 in [5, 6], 2 in [5, 6], 'length' in [], [] instanceof Array, [] instanceof Object, 1 instanceof Number].join()", "true,false,true,true,true,false")
	throws(t, "1 in 1", "TypeError")
	throws(t, "1 instanceof 1", "TypeError")
}

@(test)
js_evaluation_order :: proc(t: ^testing.T) {
	is(t, "var s = '', f = (x) => (s += x, {[x]: x, valueOf() { s += x + '!'; return 1 }}); f('a') + f('b') * f('c'); s", "abcb!c!a!")
	is(t, "var i = 0, a = []; a[i++] = i++; a[i] = i = 5; a.join()", "1,,5")
}

// -- Variables: 13.3 --

@(test)
js_block_scope :: proc(t: ^testing.T) {
	is(t, "let a = 1; { let a = 2; { let a = 3 } a++ } a", "1")
	is(t, "var a = 1; { var a = 2 } a", "2")
	throws(t, "let a; let a", "SyntaxError")
	throws(t, "let a; var a", "SyntaxError")
	throws(t, "const a", "SyntaxError")
}

@(test)
js_dead_zone :: proc(t: ^testing.T) {
	throws(t, "a; let a = 1", "ReferenceError")
	throws(t, "{ f(); let a = 1; function f() { return a } }", "ReferenceError")
	throws(t, "let a = a", "ReferenceError")
	throws(t, "let a = 1; { typeof a; let a }", "ReferenceError")
	throws(t, "missing", "ReferenceError")
}

@(test)
js_hoisting :: proc(t: ^testing.T) {
	is(t, "typeof f + typeof v + f(); function f() { return 1 } var v = 1", "functionundefined1")
	is(t, "var r = typeof g; { function g() {} } r + typeof g", "undefinedfunction") // B.3.3
	// Only if a `var` in its place would be no mistake
	for around in ([]string{
		"{ { function g() {} } let g }", "{ class g {} { { function g() {} } } }", "for (let g of [1]) { function g() {} }",
		"for (let {g} = {}; ; ) { { function g() {} } break }", "for (const g in {a: 1}) switch (1) { case 1: function g() {} }",
		"switch (1) { case 1: { function g() {} } default: let g }", "try { throw {} } catch ({g}) { { function g() {} } }",
		"{ let g; if (1) function g() {} }",
	}) {
		is(t, strings.concatenate({around, " typeof g"}, context.temp_allocator), "undefined")
		is(t, strings.concatenate({"(function () { ", around, " return typeof g })()"}, context.temp_allocator), "undefined")
	}
	is(t, "try { throw 1 } catch (g) { { function g() {} } } typeof g", "function")
	is(t, "{ { function g() {} } let h } typeof g", "function")
	is(t, "{ function g() { return 1 } { function g() { return 2 } } } g()", "1")
	is(t, "function f() { return 1 } function f() { return 2 } f()", "2")
}

@(test)
js_globals :: proc(t: ^testing.T) {
	is(t, "var a = 1; let b = 2; [globalThis.a, globalThis.b, this === globalThis].join()", "1,,true")
	is(t, "(function () { x = 3 })(); x", "3")
	throws(t, "'use strict'; x = 3", "ReferenceError")
	throws(t, "undefined = 1; 'use strict'; (function () { 'use strict'; undefined = 1 })()", "TypeError")
}

@(test)
js_scripts_share :: proc(t: ^testing.T) { // what one declares is there for the next
	start(t)
	run("var a = 1; let b = 2; const c = 3; class D {} function e() { return b++ }")
	testing.expect_value(t, run("[a, b, c, typeof D, e(), b].join()"), "1,2,3,function,2,3")
	testing.expect(t, strings.has_prefix(run("let b = 1"), "SyntaxError"))
	testing.expect(t, strings.has_prefix(run("c = 1"), "TypeError"))
	for source in ([?]string{"var x1; let x2, [x3] = [1], b", "let x1; function x2() {} var b", "class x1 {} function b() {}", "var x1; function undefined() {}"}) {
		run(source)
		testing.expect_value(t, run("typeof x1 + typeof x2 + typeof x3"), "undefinedundefinedundefined") // all or nothing
	}
}

// -- Destructuring and spread: 12.15.5, 13.3.3 --

@(test)
js_destructure_arrays :: proc(t: ^testing.T) {
	is(t, "let [a, , b = 5, [c] = [6], ...d] = [1, 2, undefined, undefined, 7, 8]; [a, b, c, d.length, d].join()", "1,5,6,2,7,8")
	is(t, "let a = 1, b = 2; [a, b] = [b, a]; [a, b].join()", "2,1")
	is(t, "var o = {}; [o.x, o['y']] = 'pq'; o.x + o.y", "pq")
	throws(t, "let [a] = {}", "TypeError")
	throws(t, "let [...a, b] = []", "SyntaxError")
}

@(test)
js_destructure_objects :: proc(t: ^testing.T) {
	is(t, "let {a, b: {c = 3, ...d}, ['e' + 1]: f, ...g} = {a: 1, b: {x: 4, y: 5}, e1: 6, h: 7, i: 8}; JSON.stringify([a, c, d, f, g])", `[1,3,{"x":4,"y":5},6,{"h":7,"i":8}]`)
	is(t, "var a, b; ({a, b = 2} = {a: 1}); a + b", "3")
	is(t, "let {length} = 'abc'; length", "3")
	throws(t, "let {a} = null", "TypeError")
	throws(t, "({a = 1})", "SyntaxError")
}

@(test)
js_destructure_order :: proc(t: ^testing.T) { // where something goes is found before its value
	LOG :: "var log = []; function at(x) { log.push(x); return log }"
	is(t, LOG + "[at(1)[at(2) && 'k'], ...at(3).x] = {[Symbol.iterator]() { var n = 0; return {next() { at('next'); return {done: n++ > 1} }} }}; log.join()", "1,2,next,3,next,next")
	is(t, LOG + "({[at(1) && 'a']: at(2).x = at(4), b: at(5).y} = {get a() { at(3) }, get b() { at(6) }}); log.join()", "1,2,3,4,5,6")
	is(t, LOG + "var n = 0; ({[{toString() { n++; return 'a' }}]: at(1).x, ...at(2).y} = {a: 1, b: 2}); n + JSON.stringify(log.y) + log.x", "1{\"b\":2}1")
	is(t, "class A { set x(v) { this.y = v } } class B extends A { constructor() { super(); [super.x] = [5] } } new B().y", "5")
}

@(test)
js_destructure_closes :: proc(t: ^testing.T) { // the iterator: 7.4.6
	is(t, "var s = ''; var it = {[Symbol.iterator]: () => ({next: () => ({value: 1, done: false}), return() { s += 'r'; return {} }})}; var [a, b] = it; s + a + b", "r11")
	is(t, "var s = ''; var it = {[Symbol.iterator]: () => ({next: () => ({done: false}), return() { s += 'r'; return {} }})}; try { var [a = (() => { throw 'e' })()] = it } catch (e) { s += e } s", "re")
}

@(test)
js_spread :: proc(t: ^testing.T) {
	is(t, "[...'ab', ...[1, , 2], ...new Set([3, 3])].join()", "a,b,1,,2,3")
	is(t, "Math.max(...[1, 5], 3, ...[4])", "5")
	is(t, "JSON.stringify({a: 1, ...{a: 2, b: 3}, ...null, ...'hi', b: 4})", `{"0":"h","1":"i","a":2,"b":4}`)
	throws(t, "[...1]", "TypeError")
}

// -- Statements: 13 --

@(test)
js_loops :: proc(t: ^testing.T) {
	is(t, "var s = 0; for (var i = 0; i < 5; i++) { if (i == 1) continue; if (i == 4) break; s += i } s", "5")
	is(t, "var i = 0; while (i < 3) i++; do { i += 10 } while (i < 20); i", "23")
	is(t, "for (;;) { break } 1", "1")
}

@(test)
js_labels :: proc(t: ^testing.T) {
	is(t, "var s = ''; a: for (var i = 0; i < 3; i++) for (var j = 0; j < 3; j++) { if (j == 1) continue a; if (i == 2) break a; s += i + '' + j + ' ' } s", "00 10 ")
	is(t, "a: { b: { break a } 1 } 2", "2")
	throws(t, "a: { continue a }", "SyntaxError")
	throws(t, "break", "SyntaxError")
}

@(test)
js_loop_closures :: proc(t: ^testing.T) { // one variable for each round: 13.7.4.9
	is(t, "var f = []; for (let i = 0; i < 3; i++) f.push(() => i++); f[0](); f.map(g => g()).join()", "1,1,2")
	is(t, "var f = []; for (var i = 0; i < 3; i++) f.push(() => i); f.map(g => g()).join()", "3,3,3")
	is(t, "var f = []; for (const x of 'abc') f.push(() => x); f.map(g => g()).join('')", "abc")
}

@(test)
js_for_in :: proc(t: ^testing.T) {
	is(t, "var s = ''; for (var k in {b: 1, 2: 1, a: 1, 1: 1, __proto__: {c: 1, a: 2}}) s += k; s", "12bac")
	is(t, "var s = ''; for (let k in 'ab') s += k; for (let k in null) s += '!'; s", "01")
	is(t, "var o = {a: 1, b: 2, c: 3}, s = ''; for (var k in o) { delete o.b; s += k } s", "ac")
}

@(test)
js_for_in_hidden :: proc(t: ^testing.T) { // 13.7.5.15
	is(t, "var r = [], o = Object.create({a: 1, b: 2, 7: 0}, {a: {value: 3}, c: {value: 4, enumerable: true}}); for (var k in o) r.push(k); r.join()", "c,7,b")
	is(t, "var r = [], o = {a: 1, b: 2, c: 3}; for (var k in o) { r.push(k); delete o.b; Object.defineProperty(o, 'c', {enumerable: false}) } r.join()", "a")
}

@(test)
js_for_of :: proc(t: ^testing.T) {
	is(t, "var s = ''; for (const [k, v] of new Map([['a', 1], ['b', 2]])) s += k + v; s", "a1b2")
	is(t, "var s = ''; for (const c of 'a\U0001F600') s += c.length; s", "12")
	is(t, "var s = '', it = {[Symbol.iterator]() { var n = 0; return {next: () => ({value: n, done: n++ > 5}), return() { s += 'r'; return {} }} }}; for (var x of it) { s += x; if (x == 2) break } s", "012r")
	throws(t, "for (var x of {}) ;", "TypeError")
}

@(test)
js_switch :: proc(t: ^testing.T) {
	is(t, "var f = x => { var s = ''; switch (x) { case 1: s += 'a'; default: s += 'd'; case 2: s += 'b'; break; case 3: s += 'c' } return s }; [f(1), f(2), f(3), f(4), f('1')].join()", "adb,b,c,db,db")
	throws(t, "switch (1) { case 1: let a; case 2: let a }", "SyntaxError")
}

@(test)
js_result_of_a_script :: proc(t: ^testing.T) {
	is(t, "1; var a = 2;", "1")
	is(t, "if (1) { 5 }", "5")
}

// -- Exceptions: 13.15 --

@(test)
js_try :: proc(t: ^testing.T) {
	is(t, "var s = ''; try { s += 1; throw 2; s += 3 } catch (e) { s += e } finally { s += 4 } s", "124")
	is(t, "try { throw {a: 1} } catch ({a}) { a }", "1")
	is(t, "try { null.x } catch { 'c' }", "c")
}

@(test)
js_declared_twice :: proc(t: ^testing.T) { // A block cannot have what a `var` in it gives to the whole function.
	for source in ([?]string {
		"{ let a; var a }", "{ let a; { var a } }", "{ function a() {} var a }", "{ async function a() {} function a() {} }",
		"{ function a() {} function* a() {} }", "'use strict'; { function a() {} function a() {} }", "for (let a;;) { var a }",
		"for (const [a] of []) var a", "switch (1) { case 1: let a; case 2: var a }", "try {} catch (a) { let a }",
		"try {} catch ([a]) { var a }", "try {} catch ([a, a]) {}", "try {} catch (a) { function a() {} }", "class A {} class A {}",
		"let a; var a", "let a; function a() {}", "() => { { const a = 1; if (1) { var a } } }",
	}) {
		is(t, fmt.tprintf("try {{ (0, eval)(`%s`); 1 }} catch (e) {{ e.name }}", source), "SyntaxError")
	}
	is(t, "{ let a = 1; { let a = 2 } } var a = 3; try { throw 4 } catch (a) { var a = 5 } { function b() {} function b() {} } a", "3")
}

@(test)
js_no_javascript :: proc(t: ^testing.T) { // Nothing of a script runs that has one of these.
	for source in ([?]string {
		"'use strict'; var public", "'use strict'; ({static})", "'use strict'; class static {}", "function package() { 'use strict' }",
		"(private) => { 'use strict' }", "'use strict'; yield = 1", "class A { f(let) {} }",
		"tru\\u0065", "n\\u0065w Date", "({f() { retur\\u006e 1 }})", "var \\u200Ca", "var a\\u2010b", "a \\u2014 b", "\\u201Ca\\u201D",
		"0b_1", "0x1_", "1__0", "1_.0", "1._0", "1.0_e1", "1e_1", "0_1", "01_0", "08_0", "1_n",
		"'use strict'; '\\1'", "'use strict'; '\\8'", "'\\1'; 'use strict'", "function f() { '\\07'; 'use strict' }", "'use strict'; ({010: 1})",
		"({get a(b) {}})", "({set a() {}})", "({set a(b, c) {}})", "({set a(...b) {}})", "class A { get a(b) {} }",
		"({__proto__: 1, '__proto__': 2})", "[...a,] = []", "({...a,} = {})", "[a, ...b,] = []",
		"let let = 1", "const [let] = []", "for (let let of []);", "for (let of []);", "for (a = 0 in {});", "'use strict'; for (var a = 1 in {});",
		"for (let a = 1 in {});", "for (var [a] = 1 in {});",
		"a: let b", "a: class B {}", "a: const b = 1", "'use strict'; a: function f() {}", "a: a: ;", "a: { a: ; }", "a: while (1) { b: a: ; }",
		"/(/", "/a/gg", "/a/x", "/a/uv", "/[a--]/v", "/[b-a]/", "/a**/", "/\\u{110000}/u", "() => { /)/ }",
	}) {
		text, _ := strings.replace_all(source, "\\", "\\\\", context.temp_allocator)
		is(t, strings.concatenate({"try { (0, eval)(`", text, "`); 1 } catch (e) { e.name }"}, context.temp_allocator), "SyntaxError")
	}
	is(t, "var public = 1, static = 2, implements = 3, l\\u0065t = 4; public + static + implements + let", "10")
	is(t, "({tru\\u0065: 1, cl\\u0061ss: 2}).class + ({public: 5}).public", "7")
	is(t, "1_0 + 0x1_f + 0b1_1 + 0o1_7 + 1_0.5_0 + 1_0e1_0 - 1e11", "69.5")
	is(t, "({__proto__: a, __proto__: b} = {__proto__: 1}); var a, b; typeof a", "object")
	is(t, "var s = ''; for (var i = 7 in {}); for (var k = 5 in {a: 1}) s += k; s + i", "a7")
	is(t, "var let = 1; for (let; let < 3;) let++; for (let in {b: 1}); let", "b")
	is(t, "a: { b: { break a } } a: for (;;) { b: for (;;) break a } a: { (() => { a: ; })() } '\\101' + '\\8'", "A8")
	is(t, "var f = []; for (let i = 0, g = f.push(() => i); i < 2; i++) f.push(() => i); f.map(g => g()).join()", "0,0,1")
	is(t, strings.concatenate({"var ok = 1; function f() { return /", strings.repeat("(", 2000, context.temp_allocator), strings.repeat(")", 2000, context.temp_allocator), "/v } try { f() } catch (e) { ok + e.name }"}, context.temp_allocator), "1SyntaxError") // our limit
	is(t, "var café = 1, 名 = 2, ªº = 3; café + 名 + ªº", "6")
}

@(test)
js_names_of_keys :: proc(t: ^testing.T) {
	is(t, "[10, 1.5, 'a'].map(k => ({[k]: function() {}})[k].name + ({[k]: () => 1})[k].name + ({[k]() {}})[k].name + ({[k]: class {}})[k].name).join()", "10101010,1.51.51.51.5,aaaa")
	is(t, "var o = {10: function() {}, 1.5: () => 1, 7() {}, get 8() {}, 9: class {}}; o[10].name + o[1.5].name + o[7].name + o[9].name + Object.getOwnPropertyDescriptor(o, 8).get.name", "101.579get 8")
	is(t, "var s = Symbol('q'), o = {[s]: function() {}, [Symbol()]: 1}; class A { static [s] = class {}; static 5 = () => 1; static [6 + 1] = () => 1 } o[s].name + A[s].name + A[5].name + A[7].name", "[q][q]57")
	is(t, "var k = 'n', o = {[k]: class { static name() { return 1 } }, b: (function() {}), c: 1 ? function() {} : 0, __proto__: function() {}}; [o.n.name(), o.b.name, o.c.name, Object.getPrototypeOf(o).name].join('|')", "1|b||")
	is(t, "var f, g; (f) = function() {}; g = (function() {}); [f.name, g.name].join('|')", "|g")
	is(t, "var v = 'bad', o = {[{toString() { v = 'ok'; return 'p' }}]: v}; o.p", "ok")
	is(t, "class A { static a() {} static ['name']() {} } Reflect.ownKeys(A).join() + Reflect.ownKeys(class {}) + A.prototype.constructor.name.name", "length,name,prototype,alength,name,prototypename")
}

@(test)
js_super_places :: proc(t: ^testing.T) {
	is(t, "var o = {__proto__: null, f() { return super.x }, g() { super.x = 1 }, h() { return delete super.x }}; ['f', 'g', 'h'].map(k => { try { o[k](); return 1 } catch (e) { return e.name } }).join()", "TypeError,TypeError,ReferenceError")
	is(t, "var a = {p: 'ok'}, o = {__proto__: a, f() { return super[{toString() { Object.setPrototypeOf(o, {p: 'bad'}); return 'p' }}] }}; o.f()", "ok")
	is(t, "var n = 0, o = {__proto__: {p: 1}, f() { super[{toString() { n++; return 'p' }}] += 2; super[{toString() { n++; return 'p' }}]++; return n + ',' + this.p } }; o.f()", "2,2")
	is(t, "var o = {__proto__: {p: 1}, f() { [super.a, super['b']] = [1, 2]; ({x: super.c} = {x: 3}); for (super.d of [4]); return this.a + this.b + this.c + this.d }}; o.f()", "10")
	is(t, "var o = Object.freeze({f() { super.y = 1; return 'kept' }}); o.f()", "kept")
	is(t, "Array.prototype[Symbol.iterator] = () => { throw 1 }; class A { constructor(a, b) { this.s = a + b } } class B extends A {} new B(1, 2).s", "3")
	is(t, "class B extends Object { constructor() { try { return 1 } catch (e) { return {} } } } try { new B() } catch (e) { e.name }", "TypeError")
	is(t, "class B extends Object { constructor() { try { return } catch (e) { return {} } } } class C extends B { constructor() { try { super() } catch (e) { return [e.name] } } } new C()[0]", "ReferenceError")
	is(t, "var called = 0; class B extends null { constructor() { super(called++) } } try { new B() } catch (e) { e.name + called }", "TypeError1")
	is(t, "class A { constructor(o) { return o } } class B extends A { #x = 1 } try { new B(Object.freeze({})) } catch (e) { e.name }", "TypeError")
}

@(test)
js_calls_as_places :: proc(t: ^testing.T) {
	is(t, "var n = 0, f = () => n++, g = () => { throw 1 }, r = []; for (var s of [() => { f() = g() }, () => { f()++ }, () => { --f() }, () => { f() += g() }, () => { for (f() of [1]); }, () => { for (f() in {a: 1}); }]) try { s() } catch (e) { r.push(e.name) } r.length + r[5] + n", "6ReferenceError6")
	for source in ([?]string{"'use strict'; f() = 1", "f() &&= 1", "[f()] = []", "f`` = 1", "f?.() = 1", "new f() = 1"}) {
		is(t, strings.concatenate({"try { (0, eval)(\"", source, "\"); 1 } catch (e) { e.name }"}, context.temp_allocator), "SyntaxError")
	}
	is(t, "var o = {a: {b: {c: 1, d: 1}}}, z; [delete o?.a.b.c, 'c' in o.a.b, delete z?.a.b, delete o.a?.b['d'], 'd' in o.a.b, delete o.q?.r.s, delete o?.a, 'a' in o].join()", "true,false,true,true,false,true,true,false")
}

@(test)
js_many_names :: proc(t: ^testing.T) { // More than a few are found in another way.
	is(t, `
		var many = (n, f) => Array.from({length: n}, (_, i) => f(i)), all = (n, p) => many(n, i => p + i).join();
		var good = [];
		for (var n of [15, 16, 17, 18, 33, 100, 1000]) {
			var sum = n * (n - 1) / 2, plus = p => many(n, i => p + i).join('+'), v = many(n, i => 'a' + i + '=' + i).join();
			good.push([
				Function('var ' + v + '; return ' + plus('a'))() == sum,
				Function('let ' + v + '; return (() => ' + plus('a') + ')()')() == sum,
				Function('let ' + v + '; { let ' + v.replaceAll('=', '=1+') + '; var inner = ' + plus('a') + ' } return [inner, ' + plus('a') + ']')().join() == [sum + n, sum].join(),
				Function(all(n, 'a'), 'var a0; { let a1 = 5; var c = () => a0 + a1 } return c() + ' + plus('a'))(...many(n, i => i)) == sum + 5,
				Function('var ' + v + '; var f = () => { var a1 = 7; return () => a1 + ' + plus('a') + ' }; return f()()')() == sum + 13,
				new (Function('return class { ' + many(n, i => '#a' + i + '=' + i).join(';') + '; f() { return ' + many(n, i => 'this.#a' + i).join('+') + ' } }')())().f() == sum,
				Function('{ ' + many(n, i => 'function a' + i + '() { return ' + i + ' }').join('') + ' } return ' + many(n, i => 'a' + i + '()').join('+'))() == sum,
				Function('var ' + v + '; return eval("var b = 0; ' + plus('a') + '")')() == sum,
			].join());
		}
		good.join() == Array(56).fill(true).join() || good.join(';')
	`, "true")
	twice := "var n = 40, names = Array.from({length: n}, (_, i) => '#a' + i).concat('#a%d').join(';'); try { Function('return class { ' + names + ' }'); 1 } catch (e) { e.name }"
	for i in ([?]string{"0", "15", "16", "39"}) {
		source, _ := strings.replace(twice, "%d", i, 1, context.temp_allocator)
		is(t, source, "SyntaxError")
	}
}

@(test)
js_completion_values :: proc(t: ^testing.T) { // of a script, and of what `eval` runs
	is(t, "1; if (true) {}", "undefined")
	is(t, "1; var a; ; {} function f() {}", "1")
	is(t, "1; do { 2; if (true) break; 3 } while (true)", "undefined")
	is(t, "1; do { 2; if (true) { 4; break } 3 } while (true)", "4")
	is(t, "1; for (var i of [2, 3]) { i; continue }", "3")
	is(t, "1; switch (2) { case 2: 5; case 3: break }", "5")
	is(t, "1; try { 2; throw 3 } catch {}", "undefined")
	is(t, "1; try { 2 } finally { 3 }", "2")
	is(t, "1; a: try { 2 } finally { 3; break a }", "3")
	is(t, "1; a: try { 2 } finally { break a }", "undefined")
	is(t, "eval(`1; while (false);`)", "undefined")
	is(t, "eval(`1; a: { 2; break a }`)", "2")
}

@(test)
js_finally_wins :: proc(t: ^testing.T) {
	is(t, "(() => { try { return 1 } finally { return 2 } })()", "2")
	is(t, "(() => { try { throw 1 } finally { return 2 } })()", "2")
	is(t, "(() => { for (;;) { try { return 1 } finally { break } } return 3 })()", "3")
	is(t, "(() => { let a = 1; try { return a } finally { a = 2 } })()", "1")
	is(t, "var s = ''; for (var i = 0; i < 3; i++) { try { if (i == 1) continue; s += i } finally { s += 'f' } } s", "0ff2f")
}

@(test)
js_thrown_through_calls :: proc(t: ^testing.T) {
	is(t, "function f(n) { if (n == 0) throw new RangeError('deep'); f(n - 1) } try { f(50) } catch (e) { e.name + e.message + (e instanceof RangeError) + (e instanceof Error) }", "RangeErrordeeptruetrue")
	is(t, "try { [1].map(() => { throw 'x' }) } catch (e) { e }", "x")
}

@(test)
js_errors :: proc(t: ^testing.T) {
	is(t, "[new Error('a'), TypeError('b'), new URIError, Object.prototype.toString.call(new EvalError)].join()", "Error: a,TypeError: b,URIError,[object Error]")
	is(t, "Object.keys(new Error('a')).length", "0")
	is(t, "class E extends Error { constructor(m) { super(m); this.name = 'E' } } var e = new E('m'); e + (e instanceof E) + (e instanceof Error)", "E: mtruetrue")
	is(t, "Error.prototype.toString.call({name: 'N', message: ''})", "N")
	// A class that is not there is named, as that is what most errors of a page are about
	is(t, "(() => { var o = {}; try { new o.Thing(1) } catch (e) { return e.message } })()", "Thing is not a constructor")
	is(t, "(() => { var o = {a: 1}; try { new o.a } catch (e) { return e.message } })()", "1 is not a constructor")
}

@(test)
js_error_line :: proc(t: ^testing.T) {
	start(t)
	run("var a = 1;\n\nnull.b;")
	testing.expect_value(t, vm.error_line, 3)
	run("var a;\nvar 1;")
	testing.expect_value(t, vm.error_line, 2)
}

// Where errors are, as `window.onerror` and the console tell it. The columns are those of V8.
@(test)
js_error_place :: proc(t: ^testing.T) {
	Case :: struct {
		source:       string,
		line, column: u32,
	}
	for c in ([]Case {
		{"var o = {};\r\n\r\no.a.b()", 7, 5},
		{"/* \u2028 \r */ 'é😀'; missing", 7, 12}, // columns are UTF-16 units
		{"var o = {}; o.f(\n1,\n2)", 5, 15}, // where it is called, not where its arguments end
		{"function f() {\n\tthrow new Error }\n\nf()", 6, 2},
		{"var a;\nlet a;", 6, 5},
		{"var a = `\n\n` + ;", 7, 5},
		{"new Function('a', 'b;\\n}')", 5, 1},
		{"for (;;) {\n\t}", 5, 10},
		// The caller did nothing wrong, and no error before that counts.
		{"class B extends Object {\nconstructor() {\nreturn 1 } }\nnew B", 7, 1},
		{"class B extends Object {\nconstructor() {\nreturn 1 } }\ntry { null.a } catch {}\nReflect.construct(B, [])", 7, 1},
		{"class B extends Object {\nconstructor() {\ntry { return } catch { } } }\nReflect.construct(B, [])", 7, 7},
		{"class B extends Object {\nconstructor() {\nreturn 1 } }\nvar e;\ntry { new B } catch (a) { e = a }\nif (!/:7:1\\)[^]*:9:7/.test(e.stack)) null.a\nthrow e", 11, 1},
	}) {
		start(t)
		vm.fuel = 100_000
		_, error := js.vm_eval(&vm, c.source, "https://a.example/b.js", 5)
		testing.expectf(t, error != .None && vm.error_line == c.line && vm.error_column == c.column, "%s: %v %d:%d", c.source, error, vm.error_line, vm.error_column)
		buffer: [100]u8
		name := js.vm_error_name(&vm, buffer[:])
		js.vm_error_text(&vm, buffer[:])
		testing.expect(t, vm.error_line == c.line && js.vm_error_name(&vm, buffer[:]) == name)
		testing.expect_value(t, name, "" if strings.has_prefix(c.source, "new") else "https://a.example/b.js")
	}
	vm.fuel = 100_000
	// What was caught has not gone wrong.
	js.vm_eval(&vm, "try { null.a } catch {}")
	testing.expect(t, vm.error == .None && vm.error_line == 0 && js.vm_error_name(&vm, nil) == "")
}

// What makes UTF-8 of a long string counts it.
@(test)
js_text_takes_fuel :: proc(t: ^testing.T) {
	start(t, 4 << 20)
	vm.fuel = 100_000
	_, error := js.vm_eval(&vm, "var s = '\u0101'.repeat(3e5); eval(')' + s)")
	testing.expect_value(t, error, js.Error.Timeout)
}

// The place of an error that was caught is no longer that of the next one.
@(test)
js_error_place_after_another :: proc(t: ^testing.T) {
	Case :: struct {
		source: string,
		error:  js.Error,
		line:   u32,
	}
	for c in ([]Case {
		{"try {\nnull.a } catch {}\n\nfor (;;)\n;", .Timeout, 5},
		{"try {\nnull.a } catch {}\n\nvar i = 0;\ndo i++\nwhile (true)", .Timeout, 6},
		{"try {\nnull.a } catch {}\nvar a = [];\nfor (;;)\na = [a, a]", .Out_Of_Memory, 5},
		{"try {\nnull.a } catch {}\nvar s = 'ab'.repeat(1e4), t = s + 1;\ns += 1;\nfor (;;) s ===\nt", .Timeout, 5},
		{"async function f() {\nnull.a }\nf();\nfor (;;)\n;", .Timeout, 5},
		{"(async () => {\ntry { await Promise.reject(1) } catch {}\nfor (;;) ;\n})()", .Timeout, 3},
		{"for (var x of {[Symbol.iterator]() { return {next() { return {} }, return() {\nfor (;;) ; } } }})\nthrow 1", .Timeout, 2},
		{"try {\nthrow 1 } finally {\ntry { throw 2 } catch {} }", .Thrown, 3}, // Nothing knows any more where 1 was thrown.
		{"try {\nthrow 1 } finally {\n5 }", .Thrown, 2},
	}) {
		start(t, 1 << 20)
		vm.fuel = 300_000
		_, error := js.vm_eval(&vm, c.source)
		if error == .None {
			error = js.vm_drain_microtasks(&vm)
		}
		testing.expectf(t, error == c.error && vm.error_line == c.line, "%s: %v %d", c.source, error, vm.error_line)
	}
}

@(test)
js_error_stack :: proc(t: ^testing.T) {
	start(t)
	js.vm_eval(&vm, "function outer() { return [1].map(function inner() { return new TypeError('m') })[0] }\nvar made = outer(), thrown\ntry { missing } catch (e) { thrown = e }", "a.js", 10)
	expect :: proc(t: ^testing.T, source, expected: string, loc := #caller_location) {
		result := run(source)
		testing.expectf(t, result == expected, "%s\n  gave %q\n  not  %q", source, result, expected, loc = loc)
	}
	expect(t, "made.stack", "TypeError: m\n    at inner (a.js:10:61)\n    at outer (a.js:10:31)\n    at a.js:11:12")
	expect(t, "thrown.stack", "ReferenceError: missing is not defined\n    at a.js:12:7")
	expect(t, "try { throw made } catch (e) { e.stack == made.stack }", "true") // that it was thrown again is nothing new
	expect(t, "try { Function('(') } catch (e) { e.stack.split('\\n')[1] }", "    at <anonymous>:4:1")
	expect(t, "(function f(n) { return n ? f(n - 1) : new Error })(50).stack.split('\\n').length", "11")
	expect(t, "class E extends Error { get name() { return 'E' + typeof this.stack } } try { new E(1).stack } catch (e) { e.message }", "Maximum call stack size exceeded")
	expect(t, "['stack' in made, Object.keys(made).length, made.hasOwnProperty('stack'), Error.prototype.stack, ({__proto__: made}).stack].join()", "true,0,false,,")
	expect(t, "made.stack = 5; [made.stack, thrown.stack.length > 9, new Error().stack.length > 5].join()", "5,true,true")
	expect(t, "var e = new Error('a'); e.message = 'b'; e.stack.slice(0, 8) + structuredClone(e).stack.slice(0, 8)", "Error: bError: b")
	expect(t, "try { Error.prototype.stack = 1 } catch (e) { e.name }", "TypeError")
}

@(test)
js_functions_of_text :: proc(t: ^testing.T) {
	is(t, "Function('a, b', 'c', 'return a + b + c')(1, 2, 3)", "6")
	is(t, "[typeof Function('return typeof anonymous')(), Function('return typeof anonymous')(), Function('return () => typeof anonymous')()()].join()", "string,undefined,undefined")
	is(t, "Function('--> a').length", "0") // a comment of old pages
	for source in ([]string {
		"Function('}); hit = 1; (function () {')", "Function('}, hit = 1, function () {')", "Function('a) { }, function (b', '')", "Function('a) { hit = 1 }) (function (b', '')",
		"Function('/*', '*/) {')", "Function('-->', '')", "Function('}')", "Function('{')", "Function('}) //')", "Function('}) /*')", "Function('a = function () {', '}')",
		"Function('a = 1) { hit = 1; } + function (', '')", "Function('} => {')", "(async () => {}).constructor('}); hit = 1; (async function () {')",
	}) {
		throws(t, source, "SyntaxError")
		testing.expect_value(t, run("typeof hit"), "undefined")
	}
	// `eval` sees what is global, and keeps what it declares with `let`.
	is(t, "eval('var a = 1; let b = 2; function c() { return b } class D {}; a + c()') + [typeof a, typeof b, typeof c, typeof D, c(), eval(5), eval()].join()", "3number,undefined,function,undefined,2,5,")
	is(t, "eval('\"use strict\"; var a = 1; function c() { return a } c()') + typeof a + typeof c", "1undefinedundefined")
	// Only if the host allows it
	start(t)
	vm.can_evaluate = false
	for source in ([]string{"Function('a')", "new Function", "eval('1')", "(0, eval)('')", "(function* () {}).constructor('a')", "(async () => {}).constructor('a')"}) {
		testing.expect_value(t, run(source), "EvalError: Evaluating a string as JavaScript is not allowed here")
	}
	testing.expect_value(t, run("try { Function('return this')() } catch (e) { eval(7) }"), "7")
}

// A policy of a page rests on this: with `can_evaluate` off, no text that a script has can become code.
@(test)
js_text_never_becomes_code :: proc(t: ^testing.T) {
	REFUSED :: "EvalError: Evaluating a string as JavaScript is not allowed here"
	start(t)
	vm.can_evaluate = false
	run("var hit = 0, text = 'hit = 1'; class F extends Function { constructor() { super(text) } }")
	for source in ([]string{
		"Function(text)()",
		"new Function(text)()",
		"new Function('a = ' + text, '')()",
		"Function.call(null, text)()",
		"Function.apply(null, [text])()",
		"Function.bind(null, text)()()",
		"[text].map(Function)[0]()",
		"(() => {}).constructor(text)()",
		"Function.prototype.constructor(text)()",
		"Object.getPrototypeOf(function () {}).constructor(text)()",
		"text.at.constructor(text)()",
		"(class {}).constructor(text)()",
		"new F()()",
		"new (class extends (function* () {}).constructor {})(text)().next()",
		"(function* () {}).constructor(text)().next()",
		"(async function () {}).constructor(text)()",
		"(async () => {}).constructor(text)()",
		"(async function* () {}).constructor(text)().next()",
		"(function (a) { return eval('a = 1') })()",
		"(() => eval(...[text]))()",
		"(eval)(text)",
		"new (class { constructor() { eval(text) } })",
		"(function (a = eval(text)) {})()",
		"Reflect.construct(Function, [text])()",
		"Reflect.construct(Function, [text], class {})()",
		"Reflect.apply(Function, null, [text])()",
		"Reflect.apply(eval, null, [text])",
		"new Proxy(Function, {})(text)()",
		"new (new Proxy(Function, {}))(text)()",
		"new Proxy(eval, {})(text)",
		"eval(text)",
		"(0, eval)(text)",
		"eval?.(text)",
		"eval.call(null, text)",
		"[text].forEach(eval)",
		"with ({eval}) eval(text)",
		"text.replace(/.+/, eval)",
		"JSON.parse('[\"hit = 1\"]', (key, v) => typeof v == 'string' ? eval(v) : v)",
		"({toString: Function}).toString(text)()",
		"`${Function`hit = 1`()}`",
	}) {
		testing.expectf(t, run(source) == REFUSED && run("hit") == "0", "%s: %s", source, run(source))
	}
	// A refused `eval` has changed nothing.
	testing.expect_value(t, run("(function (a) { try { eval('var a = 2, b = 3; function c() {} let d') } catch (e) { return [e.name, a, typeof b, typeof c].join() } })(1)"), "EvalError,1,undefined,undefined")
	// These take text and only ever give data, or something that runs no code of a script.
	for source in ([]string{
		"JSON.parse('{\"__proto__\": {\"toString\": \"hit = 1\"}}')",
		"new RegExp('(?{hit = 1})|hit = 1').test(text)",
		"text.replace(/hit/, '$&; hit = 1')",
		"var f = function () { return 1 }; f.toString = () => text; f(); f + ''",
		"Object.defineProperty(f, 'name', {value: text}); f()",
		"({onclick: text}).onclick",
		"Promise.resolve().then(text)",
		"new Error(text).stack",
	}) {
		error := run(source)
		js.vm_drain_microtasks(&vm)
		testing.expectf(t, run("hit") == "0", "%s: %s", source, error)
	}
	// The host is not bound by it, so it has to ask itself.
	f, error := js.vm_function(&vm, "onclick", {}, "hit = 2")
	testing.expect_value(t, error, js.Error.None)
	js.vm_call(&vm, f, js.UNDEFINED)
	testing.expect_value(t, run("hit"), "2")
}

@(test)
js_function_from_the_host :: proc(t: ^testing.T) {
	start(t)
	f, error := js.vm_function(&vm, "onclick", {"event"}, "é = this.a + event; // no end\nif (event > 5)\n\tthrow new Error(typeof onclick)", "a.html", 20)
	testing.expect_value(t, error, js.Error.None)
	slot := js.vm_retain(&vm, f)
	this, _ := js.vm_eval(&vm, "({a: 1})")
	js.vm_retain(&vm, this)
	_, error = js.vm_call(&vm, f, this, js.int_value(2))
	testing.expect(t, error == .None && run("é") == "3")
	js.vm_gc(&vm)
	_, error = js.vm_call(&vm, js.vm_retained(&vm, slot), this, js.int_value(6))
	testing.expectf(t, error == .Thrown && vm.error_line == 22 && vm.error_column == 2, "%v %d:%d", error, vm.error_line, vm.error_column)
	testing.expect_value(t, js.vm_error_text(&vm, make([]u8, 100, context.temp_allocator)), "Error: undefined")
	f, error = js.vm_function(&vm, "onclick", {"event", "b"}, "}); hit = 1; (function () {", "a.html", 20)
	testing.expectf(t, error == .Thrown && f == js.UNDEFINED && vm.error_line == 20, "%v %d:%d", error, vm.error_line, vm.error_column)
	testing.expect_value(t, run("typeof hit"), "undefined")
}

// The names of a handler: its parameters, the element, its form, the document, the global variables
@(test)
js_scopes_of_a_handler :: proc(t: ^testing.T) {
	handler :: proc(t: ^testing.T, body: string, form := true) -> string {
		names := [3]string{"doc", "form", "button"}
		scopes: [3]js.Value
		for name, i in names {
			if form || i != 1 {
				scopes[i], _ = js.vm_eval(&vm, name)
			}
		}
		f, error := js.vm_function(&vm, "onclick", {"event"}, body, "a.html", 20, ..scopes[:])
		if error == .None {
			js.vm_retain(&vm, f)
			js.vm_gc(&vm)
			result: js.Value
			result, error = js.vm_call(&vm, f, scopes[2], js.int_value(7))
			if error == .None {
				js.vm_set_prop(&vm, js.object_value(vm.global), "result", result)
				return run("String(result)")
			}
		}
		return js.vm_error_text(&vm, make([]u8, 200, context.temp_allocator))
	}
	start(t)
	run(`var doc = {where: "doc", inDoc: "d", title: "t", write() { return this === doc }},
		form = {where: "form", inForm: "f", submit() { return this === form }, elements: 3},
		button = {where: "button", value: "v", event: "no", click() { return this === button }, get lost() { delete this.value; return 1 }},
		where = "global", all = "g"`)
	for c in ([][2]string{
		{"return [where, inForm, inDoc, all, event, typeof nothing, this === button].join()", "button,f,d,g,7,undefined,true"},
		{"return [write(), submit(), click()].join()", "true,true,true"},
		{"value = ''; elements++; title += 2; all = 'h'; made = 1; return [button.value, form.elements, doc.title, all, made, 'all' in button].join()", ",4,t2,h,1,false"},
		{"var where = 1; let title = 2; return [where, title, button.where, doc.title].join()", "1,2,button,t2"},
		{"return (() => where + [1].map(function () { return inForm + event })[0])()", "buttonf7"},
		{"form.later = function () { return where + event }; button.where = 'new'; return later()", "new7"},
		{"'use strict'; return where + (() => { try { nothing = 1 } catch (e) { return e.name } })()", "newReferenceError"},
		{"button[Symbol.unscopables] = {where: true}; return where", "form"},
		{"delete elements; return 'elements' in form", "false"},
		{"return where; } function other() {", "SyntaxError: "},
	}) {
		got := handler(t, c[0])
		testing.expectf(t, got == c[1] || c[1] == "SyntaxError: " && strings.has_prefix(got, c[1]), "%s: %s, not %s", c[0], got, c[1])
	}
	testing.expect_value(t, handler(t, "return where + typeof inForm", false), "docundefined")
	testing.expect_value(t, run("where"), "global")
}

// The text of a call by the name `eval` sees and changes what is around the call.
// https://262.ecma-international.org/11.0/#sec-performeval
@(test)
js_direct_eval :: proc(t: ^testing.T) {
	for c in ([][2]string{
		{"function f(a) { let b = 2; const c = 3; eval('a = b + c'); return a + arguments[0] } f(1)", "10"},
		{"function f() { eval('var x = 3; function g() { return x + 1 } let y = 5'); x++; return [x, g(), typeof y, delete x, typeof x].join() } f()", "4,5,undefined,true,undefined"},
		{"function f() { 'use strict'; eval('var x = 3'); return typeof x } f()", "undefined"},
		{"function f() { return (0, eval)('typeof a') + eval('typeof a'); var a = 1 } f()", "undefinedundefined"},
		{"var x = 1; function f() { function g() { return () => x } var h = g(); eval('var x = 2'); return [h(), x, (0, eval)('x')].join() } f()", "2,2,1"},
		{"function f() { eval('eval(\"var x = 9\")'); return x } f()", "9"},
		{"function f() { return (() => eval('this.q + arguments[0] + typeof new.target'))() } f.call({q: 1}, 2)", "3undefined"},
		{"class A { constructor() { this.a = 1 } m() { return 2 } } class B extends A { #p = 3; q = 4; constructor() { eval('super()') } m() { return eval('super.m() + this.#p + this.q + this.a') } } new B().m()", "10"},
		{"class A { constructor() { return () => eval('new.target === A') } } new A()()", "true"},
		{"var r = []; for (let i = 0; i < 3; i++) eval('r.push(() => i)'); r.map(f => f()).join()", "0,1,2"},
		{"function f(a = eval('var b = 1; 2'), c = () => b) { return a + b + c() } f()", "4"},
		{"var f = (a = eval('var b = 42'), c = () => b) => c() + b; f()", "84"},
		{"function* g() { eval('var v = 3'); yield v; yield eval('v + 1') } [...g()].join()", "3,4"},
		{"function f() { var eval = x => x + '!'; return eval('a') } f() + eval(5) + eval(...['1 + 1', 3]) + typeof eval()", "a!52undefined"},
		{"function f() { try { throw 1 } catch (e) { eval('var e = 2'); return e } } f()", "2"},
		{"function f() { eval('{ function k() { return 8 } }'); return k() } f()", "8"},
		{"function f() { { let k = 1; eval('{ function k() {} }'); } return typeof k } f()", "undefined"},
		{"function f() { eval('var g = function () { return this }'); return g() === globalThis && g() !== undefined } f()", "true"},
		{"function f() { eval('function g() { \"use strict\"; return this }'); return g() } f()", "undefined"},
		{"eval('var a = 1; let b = 2; function c() { return b }'); [typeof b, c(), delete a, typeof a].join()", "undefined,2,true,undefined"},
		{"function f() { let a = 1; { let b = 2; return eval('(() => eval(\"a + b\"))()') } } f()", "3"},
		{"var o = {a: 1}; (function () { with (o) { eval('a = 5; var a = 6, z = 7'); return z } })() + o.a", "13"},
		{"function f(n) { return n ? eval('f(n - 1) + n') : 0 } f(20)", "210"},
	}) {
		is(t, c[0], c[1])
	}
	// Nothing of it is declared if one name cannot be.
	for source in ([]string{
		"function f() { let x; eval('var y = 1; var x') } f()", "function f() { { let x; { eval('var x') } } } f()",
		"function f(a = eval('var a')) {} f()", "function f() { eval('let x; var x') } f()", "let x; eval('var x')", "{ let x; eval('var x') }",
		"class C { p = eval('arguments') } new C", "function f() { eval('super.x') } f()", "eval('new.target')", "eval('#p in {}')",
		"'use strict'; (() => { eval('with ({}) ;') })()", "function f() { eval('return 1') } f()",
	}) {
		throws(t, source, "SyntaxError")
	}
	// What each leaves is collected.
	start(t, 1 << 20)
	testing.expect_value(t, run("function f(a) { var s = 0; for (var i = 0; i < 2e4; i++) s += eval('var q = a; i + q'); return s } f(1)"), "200010000")
	testing.expect(t, vm.collections > 0)
}

// https://262.ecma-international.org/11.0/#sec-with-statement
@(test)
js_with :: proc(t: ^testing.T) {
	is(t, "var o = {a: 1, f() { return this === o }}, a = 5, z = 6; with (o) [a, z, f(), typeof a, typeof no, delete a, typeof a, a].join()", "1,6,true,number,undefined,true,number,5")
	is(t, "var o = {a: 1}, a = 5, z = 6; with (o) { a = 2; a++; ++a; a *= 3; z = 7; a &&= a + 1; a ??= 0 } [o.a, a, z, 'z' in o].join()", "13,5,7,false")
	is(t, "var o = {a: 1}; with (o) { var a = 2, b = 3; let c = 4; c++ } [o.a, a, b, typeof c].join()", "2,,3,undefined")
	is(t, "var o = {a: 1}, z; with (o) { [a, z] = [2, 3]; ({x: a, y: z = 4} = {x: 5}); for (a of [6, 7]); for (a in {k: 1}); } o.a + z", "k4")
	is(t, "function f() { with ({a: 1}) with ({b: 2}) return () => [a, b, () => a + b] } var g = f()(); g[0] + g[1] + g[2]()", "6")
	is(t, "function* f() { with ({y: 1}) { yield y; y = 3; yield y } } [...f()].join()", "1,3")
	is(t, "function f(p, q) { with ({p: 3, arguments: 4}) { p = q; return p + arguments } } f(1, 2) + '' + (() => { with ('str') return length + charAt(1) })()", "63t")
	is(t, "with ({undefined: 5}) undefined", "5")
	is(t, "eval('1; with ({}) {}')", "undefined")
	is(t, "function f() { for (var i = 0; ; i++) with ({i}) { if (i < 3) continue; break } return i } f()", "3")
	is(t, "var a = 3; with ({a: 1, [Symbol.unscopables]: {a: true}}) a", "3")
	// What is between finding a name and using it can take it away: V8 looks for it again and writes to the global variable.
	is(t, "var o = {a: 1}, a = 5; with (o) a = (delete o.a, 2); [o.a, a].join()", "2,5")
	is(t, "var o = {a: 1}; with (o) (function () { 'use strict'; try { a = (delete o.a, 2) } catch (e) { return e.name + ('a' in o) } })()", "ReferenceErrorfalse")
	// A Proxy is asked by name, and may do anything meanwhile.
	is(t, `var log = [], p = new Proxy({a: 1}, {
		has(t, k) { log.push("has " + String(k)); if (log.length > 9) junk = Array(9).fill({}); return k in t },
		get(t, k) { log.push("get " + String(k)); return t[k] }}), q = 3, junk;
		with (p) { a; q } log.join()`, "has a,get Symbol(Symbol.unscopables),has a,get a,has q")
	is(t, "var p = new Proxy({a: 1}, {has(t, k) { if (k == 'b') throw 7; return k in t }}); with (p) { a++; try { b } catch (e) { a + e } }", "9")
	is(t, `var target = {a: 1, b: [1, 2], c: 3}, log = "", p, junk
		function drop() { p = null; junk = Array.from({length: 20}, (_, i) => ({i})) }
		p = new Proxy(target, {
			has(t, k) { drop(); return k in t },
			get(t, k) { drop(); return k === Symbol.unscopables ? new Proxy({}, {get() { drop(); return "" }}) : t[k] },
			set(t, k, v) { drop(); t[k] = [v, "s"].join(""); return true },
			deleteProperty(t, k) { drop(); log += k; return delete t[k] }})
		with (p) { a = b + "x"; a += {toString() { drop(); return "y" }}; c++; [b, a] = [a + "z", b]; delete c; (() => { b += a })() }
		[target.a, target.b, "c" in target, log].join("|")`, "1,2s|1,2xsyszs1,2s" + "s|false|c")
	throws(t, "with (null) ;", "TypeError")
	throws(t, "'use strict'; with ({}) ;", "SyntaxError")
	// A class has hidden variables too, which are others.
	is(t, "Function.prototype.a = 'wrong'; with ({a: 'right'}) { class C { #p() {} static m() { return a } } C.m() }", "right")
	throws(t, "with ({}) a: b: function f() {}", "SyntaxError")
	// More than 32 in each other are refused before what is in them is looked at, as every name there would ask all of them.
	names := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 20_000 {
		fmt.sbprintf(&names, "a%d;", i)
	}
	for count in ([]int{32, 33, 40, 300}) {
		start(t, 4 << 20)
		withs := strings.repeat("with ({}) ", count, context.temp_allocator)
		body := "1" if count == 32 else strings.to_string(names)
		source := strings.concatenate({withs, "{ function f() { ", body, " } }"}, context.temp_allocator)
		testing.expect_value(t, run(source), "undefined" if count == 32 else "SyntaxError: Too many 'with' in each other")
		testing.expect(t, count == 32 || vm.error_line == 1 && vm.error_column == 331) // behind the 33rd
	}
	start(t)
	scopes: [33]js.Value
	_, error := js.vm_function(&vm, "f", {}, "", "", 1, ..scopes[:])
	testing.expect_value(t, error, js.Error.Thrown)
	_, error = js.vm_function(&vm, "f", {}, "with ({}) ;", "", 1, ..scopes[:32])
	testing.expect_value(t, error, js.Error.Thrown)
	_, error = js.vm_function(&vm, "f", {}, "with ({}) ;", "", 1, ..scopes[:31])
	testing.expect_value(t, error, js.Error.None)
}

@(test)
js_exceptions_of_loops :: proc(t: ^testing.T) { // An iterator that cannot be closed is a matter of what is around the loop.
	setup := "var it = {[Symbol.iterator]() { return this }, next: () => ({}), return() { throw 7 }}; "
	for rest in ([]string{
		"function f() { for (var x of it) try { return 1 } catch (e) { return 'inside' } } try { f() } catch (e) { 'outside' + e }",
		"function f() { a: for (;;) for (var x of it) try { continue a } catch (e) { return 'inside' } } try { f() } catch (e) { 'outside' + e }",
		"function f() { try { for (var x of it) try { try { return 1 } finally { 2 } } catch (e) { return 'inside' } } catch (e) { return 'outside' + e } } f()",
	}) {
		is(t, strings.concatenate({setup, rest}, context.temp_allocator), "outside7")
	}
}

// -- Functions: 9.2, 14 --

@(test)
js_closures :: proc(t: ^testing.T) {
	is(t, "function c() { let n = 0; return {up: () => ++n, get: () => n} } var a = c(), b = c(); a.up(); a.up(); b.up(); a.get() + ',' + b.get()", "2,1")
	is(t, "var f = a => b => c => a + b + c; f(1)(2)(3)", "6")
	is(t, "(function f(n) { return n < 2 ? n : f(n - 1) + f(n - 2) })(15)", "610")
}

@(test)
js_parameters :: proc(t: ^testing.T) {
	is(t, "function f(a, b = a + 1, {c = 3} = {}, ...d) { return [a, b, c, d.length].join() } f(1) + ';' + f(1, undefined, {c: 4}, 5, 6) + f.length", "1,2,3,0;1,2,4,21")
	is(t, "(function (a, b) { return arguments.length + (b === undefined) })(1)", "2")
	is(t, "(function () { return [].slice.call(arguments, 1).join() })(1, 2, 3)", "2,3")
	// What belongs to an `if` or a loop is no declaration, also behind a label.
	throws(t, "if (1) let a", "SyntaxError")
	throws(t, "for (;;) a: b: function f() {}", "SyntaxError")
	is(t, "var let = 1; if (1) let\n{ let += 1 }", "2")
	throws(t, "'use strict'; function f(a, a) {}", "SyntaxError")
	throws(t, "(a, a) => 1", "SyntaxError")
}

@(test)
js_parameters_scope :: proc(t: ^testing.T) { // 9.2.10: with a value to compute, they come one after the other, and the body has a scope of its own
	throws(t, "(function (a = b, b) {})()", "ReferenceError")
	throws(t, "((a = a) => a)()", "ReferenceError")
	throws(t, "(function ({a = b, b}) {})({b: 1})", "ReferenceError")
	throws(t, "(function (a, b = () => a) { let a })", "SyntaxError")
	is(t, "(function (a = 1, b = a + 1, ...[c = b + a]) { return [a, b, c] })(undefined, 5).join()", "1,5,6")
	is(t, "(function (a, f = () => a) { var a; var b = a; a = 2; return [f(), a, b] })(1).join()", "1,2,1")
	is(t, "(function (f = () => typeof g + typeof x) { var x = 1; function g() {} return f() })()", "undefinedundefined")
	is(t, "(function (a, f = () => b, b = 7) { return f() + a })(1)", "8")
	is(t, "(function (a, x = arguments) { var arguments; return arguments === x && x[0] })(4)", "4")
	is(t, "(function (a, x = arguments[0]) { let arguments = 9; return arguments + x })(4)", "13")
	is(t, "[...(function* (a, f = () => a) { var a; yield a; a = 3; yield f() })(1)].join()", "1,1")
}

@(test)
js_arguments_mapped :: proc(t: ^testing.T) { // 9.4.4
	is(t, "(function (a, b) { arguments[0] = 5; b = 6; return [a, arguments[1], arguments.length] })(1, 2, 3).join()", "5,6,3")
	is(t, "(function (a, b) { b = 6; return [arguments[1], 1 in arguments] })(1).join()", ",false")
	is(t, "(function (a) { 'use strict'; a = 2; return arguments[0] })(1)", "1")
	is(t, "(function (a, b = 1) { a = 2; return arguments[0] })(1)", "1")
	is(t, "(function (a) { delete arguments[0]; arguments[0] = 7; return a })(1)", "1")
	is(t, "(function (a) { Object.defineProperty(arguments, 0, {value: 3, writable: false}); a = 4; return arguments[0] })(1)", "3")
	is(t, "(function (a) { Object.defineProperty(arguments, 0, {enumerable: false}); a = 4; arguments[5] = 1; return arguments[0] + Object.keys(arguments).join() })(1)", "45")
	is(t, "(function (a) { Object.freeze(arguments); a = 4; return arguments[0] })(1)", "1")
	is(t, "var f = (function (a) { return [arguments, () => a, () => a++] })(1); f[2](); f[0][0] += 5; f[1]()", "7")
	is(t, "function set(o) { o[0] = 9 } (function (a) { set(arguments); return a })(1)", "9")
	is(t, "[...(function* (a) { yield arguments[0]; a = 2; yield arguments[0]; arguments[0] = 3; yield a })(1)].join()", "1,2,3")
	is(t, "(function () { return [arguments.callee.name, delete arguments.length, arguments.length].join() }).call(null, 1)", ",true,")
	throws(t, "(function () { 'use strict'; return arguments.callee })()", "TypeError")
	throws(t, "(function () { 'use strict' }).caller", "TypeError")
	is(t, "(function () { return arguments.callee.caller })()", "undefined")
}

@(test)
js_function_source :: proc(t: ^testing.T) { // 19.2.3.5
	is(t, "function /* a */ f ( x ) { return `é${x}` } // b\nf.toString()", "function /* a */ f ( x ) { return `é${x}` }")
	is(t, "[async  x => x, (a, b) => (a), async (y) => {}, async function* g() {}, class A { b() {} }, class{}].map(String).join('|')",
	   "async  x => x|(a, b) => (a)|async (y) => {}|async function* g() {}|class A { b() {} }|class{}")
	is(t, "var o = {async *a() {}, get  [1] () { return 1 }, set b(x) {}, c: function () {}}; [o.a, Object.getOwnPropertyDescriptor(o, 1).get, Object.getOwnPropertyDescriptor(o, 'b').set, o.c].join('|')", "async *a() {}|get  [1] () { return 1 }|set b(x) {}|function () {}")
	is(t, "class A { static /* a */ async m ( ) { } static { this.n = () => 1 } #p() {} static q(a) { return a.#p } }; A.m + ';' + A.n + ';' + A.q(new A)", "async m ( ) { };() => 1;#p() {}")
	is(t, "Function('a', 'b', 'return a').toString()", "function anonymous(a,b\n) {\nreturn a\n}")
	is(t, "[Math.max, function f() {}.bind()].join()", "function max() { [native code] },function () { [native code] }")
}

@(test)
js_tagged_templates :: proc(t: ^testing.T) { // 12.3.11
	is(t, "((s, ...v) => JSON.stringify([s, s.raw, v]))`a\\n${1}b\r\n${2}`", `[["a\n","b\n",""],["a\\n","b\n",""],[1,2]]`)
	is(t, "var o = {x: 2, f(s) { return this.x + s[0] }}; [o.f`a`, o['f']`b`, (0, o.f).call({x: 3}, ['c']), (() => s => s[0])```d`].join()", "2a,2b,3c,d")
	is(t, "function f(s) { return s } var g = () => f`a${1}`; [g() === g(), f`a` === f`a`, Object.isFrozen(g()), Object.isFrozen(g().raw), 'raw' in Object.keys(g())].join()", "true,false,true,true,false")
	is(t, "((s) => s[0] + s.raw[0] + s[1])`\\u{zz \\xg \\08 \\u${1}\\u0041`", "undefined\\u{zz \\xg \\08 \\uA")
	is(t, "function F() { this.a = 1 } var tag = () => F; new tag`x`().a + (s => s.raw[0])`\\n`", "1\\n")
	is(t, "String.raw`\\n${7}\\u{`+ String.raw({raw: 'abc'}, 1, 2, 3)", "\\n7\\u{a1b2c")
	throws(t, "`\\u{zz`", "SyntaxError")
	throws(t, "a?.b`c`", "SyntaxError")
	throws(t, "'use strict'; (s => { s[0] = 1 })`a`", "TypeError")
}

@(test)
js_this :: proc(t: ^testing.T) {
	is(t, "(function () { return this === globalThis })()", "true")
	is(t, "(function () { 'use strict'; return typeof this })()", "undefined")
	is(t, "var o = {a: 1, f() { return (() => this.a)() }}; o.f()", "1")
	is(t, "(function () { return typeof this }).call(1) + (function () { 'use strict'; return typeof this }).call(1)", "objectnumber")
}

@(test)
js_call_apply_bind :: proc(t: ^testing.T) {
	is(t, "function f(a, b) { return this.x + a + b } var o = {x: 1}; [f.call(o, 2, 3), f.apply(o, [4, 5]), f.bind(o, 6)(7), f.bind(o, 6).length, f.bind(o).name].join()", "6,10,14,1,bound f")
	is(t, "function P(a, b) { this.s = a + b } var B = P.bind(null, 1); var p = new B(2); p.s + ',' + (p instanceof P)", "3,true")
}

@(test)
js_constructors :: proc(t: ^testing.T) {
	is(t, "function P(x) { this.x = x } P.prototype.get = function () { return this.x }; var p = new P(3); [p.get(), p.constructor === P, new P instanceof P].join()", "3,true,true")
	is(t, "function F() { return {a: 1} } function G() { return 1 } [new F().a, typeof new G].join()", "1,object")
	is(t, "function F() { return new.target === F } [F(), new (function () { this.a = new.target !== undefined })().a].join()", "false,true")
	throws(t, "new (() => 1)", "TypeError")
	throws(t, "new ({f() {}}).f", "TypeError")
}

@(test)
js_function_names :: proc(t: ^testing.T) {
	is(t, "var a = function () {}, b = () => 1, c = class {}, o = {d() {}, e: () => 1}; [a.name, b.name, c.name, o.d.name, o.e.name, (function g() {}).name].join()", "a,b,c,d,e,g")
}

// -- Objects and classes: 12.2.6, 14.6 --

@(test)
js_object_literals :: proc(t: ^testing.T) {
	is(t, "var x = 1, o = {x, 'a b': 2, 3: 3, ['c' + x]: 4, f() { return 5 }}; [o.x, o['a b'], o[3], o.c1, o.f()].join()", "1,2,3,4,5")
	is(t, "Object.keys({b: 1, 10: 1, a: 1, 9: 1, '-1': 1, '01': 1}).join()", "9,10,b,a,-1,01")
	is(t, "({__proto__: {a: 1}}).a + ',' + Object.keys({__proto__: null}).length", "1,0")
}

@(test)
js_getters_and_setters :: proc(t: ^testing.T) {
	is(t, "var o = {_a: 1, get a() { return this._a }, set a(v) { this._a = v * 2 }}; o.a = 4; o.a += 1; o.a", "18")
	is(t, "var p = {get a() { return this.b }}, c = Object.create(p, {b: {value: 7}}); c.a", "7")
	throws(t, "'use strict'; ({get a() { return 1 }}).a = 2", "TypeError")
}

@(test)
js_classes :: proc(t: ^testing.T) {
	is(t, "class A { constructor(x) { this.x = x } get d() { return this.x * 2 } static of(x) { return new this(x) } add(y) { return this.x + y } } var a = A.of(4); [a.d, a.add(1), typeof A, Object.keys(A.prototype).length].join()", "8,5,function,0")
	throws(t, "class A {} A()", "TypeError")
	throws(t, "class A { constructor() {} constructor() {} }", "SyntaxError")
	throws(t, "new A; class A {}", "ReferenceError")
}

@(test)
js_inheritance :: proc(t: ^testing.T) {
	is(t, "class A { constructor(n) { this.n = n } f() { return 'A' + this.n } static s() { return 's' } } class B extends A { constructor() { super(5); this.m = 6 } f() { return super.f() + 'B' + this.m } } var b = new B; [b.f(), B.s(), b instanceof A].join()", "A5B6,s,true")
	is(t, "class A { constructor(...a) { this.a = a.length } } class B extends A {} new B(1, 2, 3).a", "3")
	is(t, "class L extends Array { last() { return this[this.length - 1] } } var l = new L; l.push(1, 2); [l.length, l.last(), Array.isArray(l)].join()", "2,2,true")
	throws(t, "class A {} class B extends A { constructor() { this.a = 1 } } new B", "ReferenceError")
	throws(t, "class B extends 1 {}", "TypeError")
}

@(test)
js_class_fields :: proc(t: ^testing.T) { // ES2022, 15.7
	is(t, "class A { x = 1; y; ['z' + 1] = this.x + 1; 3 = 't'; 'a b' = () => this.x; f = function () {} } var a = new A; [Object.keys(a), a.z1, a['a b'](), a.f.name, 'y' in A.prototype].join()", "3,x,y,z1,a b,f,2,1,f,false")
	is(t, "class A { static = 1; get; set = 2\nasync; static static = 3; static get = 4; static async\nx }; Object.keys(new A) + '|' + Object.keys(A)", "static,get,set,async,x|static,get,async")
	is(t, "var l = []; function n(x) { l.push(x); return x } class A { [n(1)] = n(5); static [n(2)] = n(4); [n(3)]() {} constructor(a = this[1]) { n(a + 1) } } new A; l.join()", "1,2,3,4,5,6")
	is(t, "class A { constructor(x) { this.a = x } } class B extends A { b = this.a + 1; constructor() { var f = () => super(5); f(); this.c = this.b + 1 } } class C extends B { d = this.c + super.constructor.name } JSON.stringify(new C)", `{"a":5,"b":6,"c":7,"d":"7B"}`)
	is(t, "class A { static a = 1; static b = this.a + 1; static c = [1, 2].map(x => x + A.b); static name = 'N' } [A.b, A.c, A.name].join()", "2,3,4,N")
	is(t, "var f = []; for (let i = 0; i < 3; i++) f.push(class { v = i; static ['k' + i] = i }); f.map(c => new c().v + Object.keys(c)).join()", "0k0,1k1,2k2")
	is(t, "class A { set x(v) { throw 1 } } class B extends A { x = 2 } new B().x", "2") // They are defined, not set.
	throws(t, "class A { x = y } new A", "ReferenceError")
	throws(t, "class A { static x = null.y }", "TypeError")
	for source in ([]string{"class A { constructor = 1 }", "class A { static prototype = 1 }", "class A { x = arguments }", "class A { x = () => arguments }", "class A { x y }", "class A { get x }", "class A { x = super() }", "class A { static prototype() {} }", "({x = 1})"}) {
		throws(t, source, "SyntaxError")
	}
}

@(test)
js_class_blocks :: proc(t: ^testing.T) {
	is(t, "class A { static a = 1; static { var b = this.a + 1; let c = b + 1; this.d = () => c + super.toString.length } static e = this.d() } [A.e, typeof b].join()", "3,undefined")
	throws(t, "class A { static { return 1 } }", "SyntaxError")
	throws(t, "class A { static { arguments } }", "SyntaxError")
	throws(t, "class A { static { throw new RangeError } }", "RangeError")
}

@(test)
js_private_names :: proc(t: ^testing.T) {
	is(t, "class A { #x = 1; #y; get x() { return this.#x } add(n) { this.#x += n; this.#x++; this.#y ??= 5; [this.#y] = [this.#y * 2]; return this.#x + this.#y } } var a = new A; [a.add(3), a.x, Object.getOwnPropertyNames(a).length, Object.getOwnPropertySymbols(a).length, JSON.stringify(a), a['#x']].join()", "15,5,0,0,{},")
	is(t, "class A { #m() { return this.#g * 2 } get #g() { return this.v } set #g(v) { this.v = v + 1 } r() { this.#g = 4; return this.#m() } } new A().r()", "10")
	is(t, "class A { static #n = 1; static #m() { return ++A.#n } static r() { return this.#m() } static has(o) { return #n in o } } [A.r(), A.r(), A.has(A), A.has({})].join()", "2,3,true,false")
	is(t, "class A { #x; constructor(v) { this.#x = v } eq(o) { return this.#x === o.#x && o?.#x === this?.#x && null?.#x === undefined } } new A(2).eq(new A(2))", "true")
	is(t, "class A { #x = 1; B = class { #x = 2; get(o) { return o.#x } }; get(o) { return o.#x } } var a = new A, b = new a.B; var r = [a.get(a), b.get(b)]; try { b.get(a) } catch (e) { r.push(e.name) } r.join()", "1,2,TypeError")
	is(t, "class A { constructor(o) { return o } } class B extends A { #x = 1; static get(o) { return o.#x } static set(o, v) { o.#x = v } } var o = {}; new B(o); Object.freeze(o); B.set(o, 3); [B.get(o), Object.isFrozen(o)].join()", "3,true")
	throws(t, "class A { constructor(o) { return o } } class B extends A { #x = 1 } var o = {}; new B(o); new B(o)", "TypeError") // It has one.
	throws(t, "class A { #x; static get(o) { return o.#x } } A.get({})", "TypeError")
	throws(t, "class A { #x; static get(o) { return #x in o } } A.get(1)", "TypeError")
	throws(t, "class A { #m() {} f() { this.#m = 1 } } new A().f()", "TypeError")
	throws(t, "class A { get #m() {} f() { this.#m = 1 } } new A().f()", "TypeError")
	throws(t, "class A { set #m(v) {} f() { this.#m } } new A().f()", "TypeError")
	for source in ([]string{"class A { #x; #x }", "class A { #x; get #x() {} }", "class A { get #x() {} static set #x(v) {} }", "class A { get #x() {} set #x(v) {} #x }", "class A { #constructor }", "class A { f() { this.#x } }", "#x in {}", "({#x: 1})", "class A { #x; f() { delete this.#x } }", "class A { #x; f() { delete this?.#x } }", "class A { #x; f() { super.#x } }", "class A { #x; f() { #x } }", "class A { #x; f() { 1 + #x in this } }", "class A { # x }"}) {
		throws(t, source, "SyntaxError")
	}
}

@(test)
js_super_in_objects :: proc(t: ^testing.T) {
	is(t, "var a = {f() { return 'a' }}, b = {__proto__: a, f() { return super.f() + 'b' }}; b.f()", "ab")
	throws(t, "function f() { super.x }", "SyntaxError")
}

@(test)
js_symbols :: proc(t: ^testing.T) {
	is(t, "var s = Symbol('d'), o = {[s]: 1, a: 2}; [o[s], Object.keys(o).length, s.toString(), s.description, Symbol('d') === s, Symbol.for('k') === Symbol.for('k')].join()", "1,1,Symbol(d),d,false,true")
	is(t, "var o = {[Symbol.toPrimitive](h) { return h }}; [`${o}`, o + '', +o].join()", "string,default,NaN")
	is(t, "class E { static [Symbol.hasInstance](x) { return x === 1 } } 1 instanceof E", "true")
	throws(t, "Symbol() + ''", "TypeError")
	throws(t, "new Symbol", "TypeError")
}

@(test)
js_conversions :: proc(t: ^testing.T) { // 7.1.1
	is(t, "var o = {valueOf() { return 1 }, toString() { return 's' }}; [o + 1, `${o}`, o * 2, [o] + ''].join()", "2,s,2,s")
	throws(t, "({valueOf() { return {} }, toString() { return {} }}) + 1", "TypeError")
}

// -- Object: 19.1 --

@(test)
js_object_lists :: proc(t: ^testing.T) {
	is(t, "var o = {a: 1, b: 2}; [Object.keys(o), Object.values(o), Object.entries(o).join(';'), JSON.stringify(Object.fromEntries([['x', 1]]))].join('|')", `a,b|1,2|a,1;b,2|{"x":1}`)
	is(t, "Object.getOwnPropertyNames('ab').join() + Object.getOwnPropertySymbols({[Symbol.iterator]: 1}).length", "0,1,length1")
}

@(test)
js_object_assign :: proc(t: ^testing.T) {
	is(t, "JSON.stringify(Object.assign({a: 1}, null, {b: 2}, 'x', {a: 3}))", `{"0":"x","a":3,"b":2}`)
}

@(test)
js_property_attributes :: proc(t: ^testing.T) {
	is(t, "var o = {}; Object.defineProperty(o, 'a', {value: 1}); o.a = 2; delete o.a; [o.a, Object.keys(o).length, JSON.stringify(Object.getOwnPropertyDescriptor(o, 'a'))].join('|')", `1|0|{"value":1,"writable":false,"enumerable":false,"configurable":false}`)
	throws(t, "'use strict'; var o = Object.defineProperty({}, 'a', {value: 1}); o.a = 2", "TypeError")
	throws(t, "var o = Object.defineProperty({}, 'a', {value: 1}); Object.defineProperty(o, 'a', {value: 2})", "TypeError")
	throws(t, "Object.defineProperty({}, 'a', {get() {}, value: 1})", "TypeError")
}

@(test)
js_frozen :: proc(t: ^testing.T) {
	is(t, "var o = Object.freeze({a: 1, b: {c: 1}}); o.a = 2; o.d = 3; o.b.c = 4; [o.a, o.d, o.b.c, Object.isFrozen(o), Object.isSealed(o), Object.isExtensible(o)].join()", "1,,4,true,true,false")
	is(t, "var a = Object.freeze([1, 2]); try { a.push(3) } catch (e) { e.name + a.length }", "TypeError2")
	is(t, "var o = Object.seal({a: 1}); o.a = 2; delete o.a; o.b = 1; o.a + ',' + o.b", "2,undefined")
	throws(t, "'use strict'; Object.preventExtensions({}).a = 1", "TypeError")
}

@(test)
js_prototypes :: proc(t: ^testing.T) {
	is(t, "var p = {a: 1}, o = Object.create(p); [o.a, Object.getPrototypeOf(o) === p, p.isPrototypeOf(o), o.hasOwnProperty('a'), Object.create(null) instanceof Object].join()", "1,true,true,false,false")
	throws(t, "var a = {}, b = Object.create(a); Object.setPrototypeOf(a, b)", "TypeError")
	throws(t, "Object.create(1)", "TypeError")
}

@(test)
js_keys_once :: proc(t: ^testing.T) { // 12.3.3: the key of `o[k] += 1` is converted before the value is read, and only then.
	is(t, "var n = 0, k = {toString() { n++; return 'a' }}, o = {a: 1}; o[k] += 1; o[k]++; --o[k]; o[k] ||= 9; o[k] &&= 5; o[k] ??= 1; [n, o.a].join()", "6,5")
	is(t, "var l = [], k = {toString() { l.push('key'); return 'a' }}; try { null[k] += 1 } catch (e) { l.push(e.name) } l.join()", "TypeError")
	is(t, "var a = [1, 2]; a[0] += 5; a[1.0]++; a['0']++; a[-1] = 1; a[-1] += 1; [a, a[-1]].join()", "7,3,2")
}

@(test)
js_early_errors :: proc(t: ^testing.T) { // 12.1.1, 13, 14.1.2, 14.2.1
	for source in ([]string{
		"function f({a}) { 'use strict' }", "async (...a) => { 'use strict' }", "'use strict'; function f(a = 1, [b, {c: a}]) {}", "({a}, a) => 1", "function f(a, {a}) {}",
		"'use strict'; function eval() {}", "'use strict'; (arguments) => 1", "'use strict'; [eval] = []", "'use strict'; arguments++", "function f(eval) { 'use strict' }", "class A { f(arguments) {} }",
		"class A extends async () => {} {}", "1 + x => 1", "async (...a,) => 1", "[...a = 1] = []", "while (0) function f() {}", "for (;0;) class A {}", "do let a; while (0)", "a: async function f() {}",
	}) {
		throws(t, source, "SyntaxError")
	}
	is(t, "function f(a, a) { return a } var {eval: x, arguments: y} = {eval: 1, arguments: 2}; [f(1, 2), x, y, (1, z => z)(3)].join() + (() => 1 + (() => 2)())()", "2,1,2,33")
}

// -- Generators: 25.4 --

@(test)
js_generators :: proc(t: ^testing.T) {
	is(t, "function* f(n) { for (var i = 0; i < n; i++) yield i; return 'r' } var g = f(2); JSON.stringify([g.next(), g.next(), g.next(), g.next()]) + [...f(3)] + (g[Symbol.iterator]() === g) + g", `[{"value":0,"done":false},{"value":1,"done":false},{"value":"r","done":true},{"done":true}]0,1,2true[object Generator]`)
	is(t, "function* f() { return `${yield 'a'}${1 + (yield 'b') * (yield 'c')}` } var g = f(); g.next(); g.next(5); g.next(3); g.next(4).value", "513")
	is(t, "function* f(a, b = a + 1, ...c) { yield arguments.length; yield this.k + a + b + c } [...f.call({k: 1}, 1, undefined, 3, 4)].join()", "4,43,4")
	is(t, "function* f() { for (let i = 0; i < 3; i++) yield () => i++ * 10 } var all = [...f()]; all.map(g => g() + g()).join()", "10,30,50") // The variables are where they were.
	is(t, "var o = {*a() { yield super.toString === Object.prototype.toString }, *['b' + 1]() { yield 2 }}; class A { static *s() { yield 3 } *#p() { yield 4 } *q() { yield* this.#p() } } [...o.a(), ...o.b1(), ...A.s(), ...new A().q()].join()", "true,2,3,4")
	is(t, "function* f() {} [Object.getPrototypeOf(f()) === f.prototype, f() instanceof f, Object.getOwnPropertyNames(f.prototype).length, typeof (function* () {}).prototype].join()", "true,true,0,object")
	is(t, "var G = (function* () {}).constructor; [...new G('a', 'yield a; yield a * 2')(4)].join() + G.name", "4,8GeneratorFunction")
	is(t, "function* f() { try { g.next() } catch (e) { yield e.name } } var g = f(); g.next().value + g.next().done", "TypeErrortrue") // It is running.
	is(t, "function f() { function* yield_() { yield 1 } var yield = 2; return [...yield_(), yield] } f().join()", "1,2")
	throws(t, "function* f() {} new f", "TypeError")
	throws(t, "function* f({a}) {} f()", "TypeError") // before anything of it runs
	throws(t, "(function* () {})().next.call({})", "TypeError")
	for source in ([]string{"function* g() { function yield() {} }", "function* g(x = yield) {}", "function* g() { (x = yield) => 1 }", "(function* yield() {})", "function* g() { var yield }", "if (1) function* g() {}", "({*x: 1})", "({*x})", "class A { *constructor() {} }", "function* g() { yield\n* 2 }", "function* g() { void yield }", "function* g() { yi\\u0065ld 1 }", "'use strict'; yield"}) {
		throws(t, source, "SyntaxError")
	}
}

@(test)
js_generators_end :: proc(t: ^testing.T) { // by throw and return
	setup := "var l = []; function* f() { try { l.push(yield 1); yield 2 } catch (e) { l.push('c' + e); yield 3 } finally { l.push('f'); yield 4; l.push('g') } return 5 } var g = f(), show = (...a) => JSON.stringify(a.map(r => [r.value, r.done])) + l; "
	with :: proc(setup, rest: string) -> string { return strings.concatenate({setup, rest}, context.temp_allocator) }
	is(t, with(setup, "show(g.next(), g.throw(6), g.next(), g.next(), g.next())"), "[[1,false],[3,false],[4,false],[5,true],[null,true]]c6,f,g")
	is(t, with(setup, "show(g.next(), g.return(7), g.next(), g.next())"), "[[1,false],[4,false],[7,true],[null,true]]f,g")
	is(t, with(setup, "show(g.return(7), g.next())"), "[[7,true],[null,true]]") // It had not begun.
	throws(t, with(setup, "g.throw(new RangeError)"), "RangeError")
	is(t, with(setup, "for (var x of g) { l.push(x); if (x == 2) break } l.join()"), "1,,2,f")
	is(t, with(setup, "var [a, b] = f(); [a, b, l].join()"), "1,2,,f")
	is(t, with(setup, "try { for (var x of g) throw 8 } catch (e) { l.push(e) } l.join()"), "f,8")
	is(t, with(setup, "o: for (var x of [1, 2]) for (var y of f()) continue o; l.join()"), "f,f")
	is(t, "function* f() { x: try { yield 1; break x } finally { yield 2 } for (var i of [3, 4]) try { if (i == 3) continue; return i } finally { yield i } } [...f()].join()", "1,2,3,4")
	is(t, with(setup, "var [a, b, c, d, e] = g; [l, e, Array.from(g).length, [...g].length, new Set(g).size].join()"), ",f,g,,0,0,0") // It is over.
	is(t, "function* f() { try { return 1 } finally { yield 2 } } var g = f(); [g.next().value, g.next().value].join()", "2,1")
	// A return leads out of a pattern, whose iterator has to be closed.
	is(t, "var l = [], it = {[Symbol.iterator]() { return {next: () => ({done: false}), return: () => { l.push('closed'); return {} }} }}; function* f() { var [a = yield] = it } var g = f(); g.next(); g.return(3).value + l", "3closed")
}

@(test)
js_generators_inside :: proc(t: ^testing.T) { // yield*: 14.4.14
	is(t, "function* f() { return 1 + (yield* g()) } function* g() { yield 2; yield* 'ab'; yield* [3]; return 4 } var r = [], i = f(), x; while (!(x = i.next()).done) r.push(x.value); r.join() + x.value", "2,a,b,35")
	is(t, "function* tree(n) { if (n) { yield* tree(n - 1); yield n; yield* tree(n - 1) } } [...tree(3)].join('') + Math.max(...tree(5)) + new Set(tree(3)).size", "121312153")
	is(t, "var l = []; var it = {[Symbol.iterator]() { return this }, next(v) { l.push('n' + v); return {value: 1} }, return(v) { l.push('r' + v); return {value: 2, done: true} }, throw(v) { l.push('t' + v); return {value: 3, done: true} }}; function* f() { l.push(yield* it); yield* it } var g = f(); g.next(4); g.next(5); g.throw(6); l.push(g.return(7).value); l.join()", "nundefined,n5,t6,3,nundefined,r7,2")
	is(t, "var l = []; var it = {[Symbol.iterator]() { return this }, next: () => ({}), return() { l.push('closed'); return {} }}; function* f() { try { yield* it } catch (e) { l.push(e.name) } } var g = f(); g.next(); g.throw(1); l.join()", "closed,TypeError") // It has no throw.
	is(t, "var inner = {value: 1, done: false, more: 2}; function* f() { yield* {[Symbol.iterator]: () => ({next: () => inner})} } var r = f().next() === inner; for (var x of f()) break; [r, x].join()", "true,1")
	throws(t, "function* f() { yield* 5 } f().next()", "TypeError")
	throws(t, "function* f() { yield* {[Symbol.iterator]: () => ({})} } f().next()", "TypeError")
}

@(test)
js_generators_limits :: proc(t: ^testing.T) {
	start(t, js.MEMORY_BYTES_LEAST)
	// Thousands that nobody finishes, some with variables that closures have for longer
	testing.expect_value(t, run("var kept = []; function* f(i) { var o = {i}; if (i % 500 == 0) kept.push(() => o.i++ + i); try { yield o } finally { kept = 0 } } for (var i = 0; i < 20000; i++) f(i).next(); kept.map(g => { g(); return g() }).slice(0, 3).join()"), "1,1001,2001")
	testing.expect_value(t, run("function* deep(n) { yield* deep(n + 1) } deep(0).next()"), "RangeError: Maximum call stack size exceeded")
	testing.expect_value(t, run("function* f() { for (;;) yield } for (var x of f());"), "Timeout")
	vm.fuel = 1000
	testing.expect_value(t, run("function* loop() { yield 1; for (;;); } var g = loop(); g.next(); g.next()"), "Timeout")
	vm.fuel = 1000
	testing.expect_value(t, run("g.next().done + g.return(3).value"), "4") // It is over, and does not hang.
	run(strings.concatenate({"function* f() {", strings.repeat("yield ", 50_000, context.temp_allocator), "}"}, context.temp_allocator))
	testing.expect(t, vm.error != .None)
	vm.fuel = js.FUEL
	testing.expect_value(t, run("var a = []; function* f() { var b = [1, 2, 3]; yield b } for (;;) { var g = f(); g.next(); a.push(g) }"), "Out_Of_Memory")
}

// -- Async functions: 25.7 --

@(test)
js_async :: proc(t: ^testing.T) {
	later(t, "async function f(x) { log.push('in'); x += await 1; log.push(x); return x + await {then(f) { f(2) }} } f(5).then(v => log.push(v)); log.push('out')", "in,out,6,8")
	later(t, "async function f() { try { await Promise.reject(1) } catch (e) { log.push('c' + e) } finally { log.push(await 'f') } throw 2 } f().catch(e => log.push(e))", "c1,f,2")
	later(t, "var o = {k: 1, async m(a) { await 0; return this.k + a + arguments.length }, async: 2, await: 3}; class A { #p = 4; async get() { return this.#p } static async s() { return super.toString === Function.prototype.toString } async #q() { return 5 } q() { return this.#q() } } o.m(1, 2).then(v => log.push(v, o.async, o.await)); new A().get().then(v => log.push(v)); A.s().then(v => log.push(v)); new A().q().then(v => log.push(v))", "4,true,5,4,2,3")
	later(t, "var f = async (x, {y} = {y: 2}, ...z) => x + y + z.length, g = async x => { await 0; return x }, h = async async => async; f(1, undefined, 3).then(v => log.push(v)); g(5).then(v => log.push(v)); h(6).then(v => log.push(v))", "4,6,5")
	later(t, "var async = x => x; log.push(async(1), async (2)); async = 3; var {async} = {async}; log.push(async); async\nfunction f() { return 4 } log.push(f())", "1,2,3,4")
	later(t, "function N() { return (async () => { await 0; return [new.target === N, this instanceof N, arguments[0]].join() })() } class B {} class D extends B { constructor() { (async () => { await super(); log.push(this instanceof D) })() } } new D; N.call = 0; new N(7).then(v => log.push(v))", "true,true,true,7")
	later(t, "async function f({x}) {} f().catch(e => log.push(e.name)); async function g() { await null; nothing() } g().catch(e => log.push(e.name))", "TypeError,ReferenceError") // nothing is thrown at the caller
	later(t, "async function f() { let all = []; for (let i = 0; i < 3; i++) { all.push(() => i++); await all[i % 1]() } return all.map(g => g()) } f().then(v => log.push(...v))", "2,2")
	is(t, "async function f() {} [typeof f.prototype, f.constructor.name, Object.prototype.toString.call(f), f() instanceof Promise, new f.constructor('a', 'await a').length].join()", "undefined,AsyncFunction,[object AsyncFunction],true,1")
	throws(t, "async function f() {} new f", "TypeError")
	for source in ([]string{"async function f() { var await }", "async function f(x = await 1) {}", "async (x = await 1) => 1", "async (x = await) => 1", "async await => 1", "(async function await() {})", "async function f() { (x = await 1) => 1 }", "async function f() { aw\\u0061it 1 }", "\\u0061sync function f() {}", "if (1) async function f() {}", "a: async function f() {}", "async (x)\n=> 1", "class A { async constructor() {} }", "({async x: 1})", "({async get x() {}})", "async function f() { await 1 ** 2 }", "function f() { await 1 }", "async function f() { () => await 1 }", "async function f() { ++await 1 }", "async (x, x) => 1", "async (...x, y) => 1", "async ({a = 1})", "class A { static { await } }", "for (async of []);"}) {
		throws(t, source, "SyntaxError")
	}
	is(t, "'use strict'; var await = 1; async function f() { return (await 1) ** 2 + -await 1 } class A { static { () => await; async () => await 1 } } for (async of => 1; 0;); await: await", "1")
}

@(test)
js_async_order :: proc(t: ^testing.T) { // 6.2.3.1: an await takes one turn, and a promise that is returned takes three.
	ticks := "var n = 0; (function tick() { if (n < 8) { log.push(n++); Promise.resolve().then(tick) } })(); "
	with :: proc(setup, rest: string) -> string { return strings.concatenate({setup, rest}, context.temp_allocator) }
	later(t, with(ticks, "(async () => { await 0; log.push('a'); await Promise.resolve(); log.push('b'); await {then(f) { f() }}; log.push('c') })()"), "0,1,a,2,b,3,4,c,5,6,7")
	later(t, with(ticks, "(async () => 1)().then(() => log.push('a')); (async () => Promise.resolve())().then(() => log.push('b'))"), "0,1,a,2,3,b,4,5,6,7")
	later(t, "var p = Promise.resolve(); Object.defineProperty(p, 'constructor', {get() { log.push('asked'); throw 1 }}); (async () => { try { await p } catch (e) { log.push(e) } })()", "asked,1") // 25.6.4.6.1
	later(t, "class P extends Promise {} var p = new P(f => f(1)); log.push(P.resolve(p) === p, Promise.resolve(p) === p)", "true,false")
}

@(test)
js_async_generators :: proc(t: ^testing.T) { // 25.5
	calls := "var tell = (n, p) => p.then(r => log.push(n + JSON.stringify(r)), e => log.push(n + '!' + (e && e.name || e))); "
	with :: proc(setup, rest: string) -> string { return strings.concatenate({setup, rest}, context.temp_allocator) }
	later(t, with(calls, "async function* f() { var x = yield Promise.resolve(1); log.push(x); try { yield 2 } catch (e) { log.push('c' + e) } finally { yield await 3 } return Promise.resolve(4) } var g = f(); tell('a', g.next()); tell('b', g.next('x')); tell('c', g.throw('T')); tell('d', g.next()); tell('e', g.next())"), `x,a{"value":1,"done":false},cT,b{"value":2,"done":false},c{"value":3,"done":false},d{"value":4,"done":true},e{"done":true}`)
	later(t, with(calls, "async function* f() { yield 1 } var g = f(); tell('a', g.return(Promise.resolve(5))); tell('b', g.return(Promise.reject(6))); tell('c', g.throw(7)); tell('d', f().next.call({}))"), `d!TypeError,a{"value":5,"done":true},b!6,c!7`)
	later(t, with(calls, "async function* f() { yield Promise.reject(1) } var g = f(); tell('a', g.next()); tell('b', g.next()); async function* h({x}) {} try { h() } catch (e) { log.push(e.name) }"), `TypeError,a!1,b{"done":true}`)
	later(t, "var o = {async *m() { yield this === o }, async *[Symbol.asyncIterator]() { yield 2 }}; class A { static async *s() { yield 3 } async *#p() { yield 4 } async *q() { yield* this.#p() } } (async () => { for (var i of [o.m(), o, A.s(), new A().q()]) for await (var x of i) log.push(x) })()", "true,2,3,4")
	later(t, "async function* f() { log.push(yield* g()); yield* [Promise.resolve(3), 4]; yield* function* () { yield 5 }() } async function* g() { yield 1; return 2 } (async () => { for await (var x of f()) log.push(x) })()", "1,2,3,4,5")
	later(t, with(calls, "var it = {[Symbol.asyncIterator]() { return this }, next: v => ({value: v}), return(v) { log.push('r' + v); return {value: v, done: true} }}; async function* f() { yield* it } var g = f(); g.next(); tell('a', g.next(1)); tell('b', g.return(Promise.resolve(2))); g = f(); g.next(); tell('c', g.throw(3))"), `rundefined,a{"value":1,"done":false},r2,c!TypeError,b{"value":2,"done":true}`)
	is(t, "async function* f() {} [f.constructor.name, Object.getPrototypeOf(f.prototype).constructor === Object.getPrototypeOf(f), Object.prototype.toString.call(f()), f()[Symbol.asyncIterator]() !== f(), new f.constructor('yield 1').name].join()", "AsyncGeneratorFunction,true,[object AsyncGenerator],true,anonymous")
	for source in ([]string{"async function* f(x = yield) {}", "async function* f(x = await 1) {}", "(async function* await() {})", "(async function* yield() {})", "class A { async *constructor() {} }", "({async\n*x() {}})", "for await (x of []);", "async function f() { for await (x in []); }", "async function f() { for await (;;); }", "async function f() { for await (var x = 1 of []); }", "if (1) async function* f() {}"}) {
		throws(t, source, "SyntaxError")
	}
}

@(test)
js_for_await :: proc(t: ^testing.T) { // 13.7.5
	setup := "var it = close => ({[Symbol.asyncIterator]() { return this }, next: async () => ({value: Promise}), return() { log.push('closed'); return close() }}), good = () => ({}), bad = () => Promise.reject('bad'); async function f() { "
	with :: proc(setup, rest: string) -> string { return strings.concatenate({setup, rest}, context.temp_allocator) }
	later(t, with(setup, "for await (var x of [1, Promise.resolve(2), {then(f) { f(3) }}]) log.push(x); for await (let {length: n} of ['abc']) log.push(n) } f()"), "1,2,3,3")
	later(t, with(setup, "for await (var x of it(good)) break; for await (var x of it(good)) return x === Promise } f().then(v => log.push(v))"), "closed,closed,true") // It is not awaited again.
	later(t, with(setup, "try { for await (var x of it(bad)) try { return 1 } catch (e) { log.push('inside') } } catch (e) { log.push(e) } try { for await (var x of it(() => 5)) break } catch (e) { log.push(e.name) } } f()"), "closed,bad,closed,TypeError")
	later(t, with(setup, "try { for await (var x of it(bad)) throw 'body' } catch (e) { log.push(e) } try { for await (var x of it(() => 5)) throw 'body' } catch (e) { log.push(e) } } f()"), "closed,body,closed,body")
	later(t, with(setup, "a: for (var i of [1, 2]) for await (var x of it(good)) continue a; try { for await (var x of {}); } catch (e) { log.push(e.name) } } f()"), "closed,closed,TypeError")
	later(t, with(setup, "try { for await (var x of function* () { try { yield Promise.reject(1) } finally { log.push('end') } }()); } catch (e) { log.push(e) } } f()"), "end,1") // since the 16th edition
}

@(test)
js_rejections :: proc(t: ^testing.T) { // that nobody handles
	rejections :: proc(t: ^testing.T, source, expected: string, loc := #caller_location) {
		run(source)
		testing.expect_value(t, js.vm_drain_microtasks(&vm), js.Error.None, loc = loc)
		told: strings.Builder
		strings.builder_init(&told, context.temp_allocator)
		for r in js.vm_rejection_next(&vm) {
			fmt.sbprintf(&told, "%s%s ", text_of(r.reason), "+" if r.is_handled else "")
		}
		testing.expect_value(t, strings.to_string(told), expected, loc = loc)
	}
	start(t)
	rejections(t, "Promise.reject(1); Promise.reject(2).catch(() => 0); var p = Promise.reject(3), q = Promise.reject(4); q.then(() => 0)", "1 3 4 ")
	rejections(t, "p.catch(() => 0); p.catch(() => 0)", "3+ ")
	rejections(t, "(async () => { throw 5 })(); (async () => { try { await Promise.reject(6) } catch {} })(); new Promise((_, no) => no(7)); Promise.all([Promise.reject(8)])", "5 7 8 ")
	rejections(t, "var late = Promise.reject(9); Promise.resolve().then(() => late.catch(() => 0))", "")
	rejections(t, "for (var i = 0; i < 5000; i++) Promise.reject(1).catch(() => 0); Promise.reject(10)", "10 ")
	run("for (var i = 0; i < 5000; i++) Promise.reject([i])")
	js.vm_gc(&vm)
	count := 0
	for r in js.vm_rejection_next(&vm) {
		count += 1
		testing.expect(t, !r.is_handled)
	}
	testing.expect_value(t, count, 256)
}

@(test)
js_async_limits :: proc(t: ^testing.T) {
	start(t, js.MEMORY_BYTES_LEAST)
	// Thousands that wait for what never comes
	run("var kept = [], never = () => new Promise(() => {}); async function f(i) { var o = {i}; if (i % 500 == 0) kept.push(() => o.i++ + i); await never(); kept = 0 } for (var i = 0; i < 20000; i++) f(i)")
	testing.expect_value(t, vm.error, js.Error.None)
	testing.expect_value(t, run("kept.map(g => { g(); return g() }).slice(0, 3).join()"), "1,1001,2001")
	run("var why; async function deep(n) { await deep(n + 1) } deep(0).catch(e => why = e.name)")
	testing.expect_value(t, js.vm_drain_microtasks(&vm), js.Error.None)
	testing.expect_value(t, run("why"), "RangeError")
	run("var n = 0; goes_on = true; async function forever() { while (goes_on) { await 0; n++ } } forever()")
	testing.expect_value(t, vm.error, js.Error.None)
	vm.fuel = 100_000
	testing.expect_value(t, js.vm_drain_microtasks(&vm), js.Error.Timeout)
	vm.fuel = js.FUEL
	testing.expect_value(t, run("goes_on = false; n > 1000"), "true") // It goes on if the fuel was gone between two jobs.
	run("async function* down() { yield* down() } down().next().catch(e => why = e.message)")
	testing.expect_value(t, js.vm_drain_microtasks(&vm), js.Error.None)
	testing.expect_value(t, run("why"), "Maximum call stack size exceeded")
	run("var all = []; async function hold() { var b = [1, 2, 3]; await never(); b } for (;;) all.push(hold())")
	testing.expect_value(t, vm.error, js.Error.Out_Of_Memory)
	start(t)
	run("var got = 0; async function* gen() { for (;;) yield 1 } var g = gen(); for (var i = 0; i < 1000; i++) g.next().then(() => got++)")
	testing.expect_value(t, js.vm_drain_microtasks(&vm), js.Error.None)
	testing.expect_value(t, run("got"), "1000")
}

// -- Array: 22.1 --

@(test)
js_array_length :: proc(t: ^testing.T) {
	is(t, "var a = [1, 2, 3]; a.length = 1; a[3] = 4; [a.length, 1 in a, a.join('-'), new Array(3).length, Array(1, 2).length].join()", "4,false,1---4,3,2")
	throws(t, "new Array(-1)", "RangeError")
	throws(t, "[].length = 1.5", "RangeError")
}

@(test)
js_array_ends :: proc(t: ^testing.T) {
	is(t, "var a = [2]; [a.push(3, 4), a.unshift(0, 1), a.pop(), a.shift(), a.join('')].join()", "3,5,4,0,123")
	is(t, "[[].pop(), [].shift()].join()", ",")
}

@(test)
js_array_splice :: proc(t: ^testing.T) {
	is(t, "var a = [1, 2, 3, 4, 5]; var r = a.splice(1, 2, 'x', 'y', 'z'); [r, a].join('|')", "2,3|1,x,y,z,4,5")
	is(t, "var a = [1, 2, 3, 4]; [a.splice(-2), a, a.splice(0, 1), a].join('|')", "3,4|2|1|2")
	is(t, "[1, 2, 3, 4].slice(1, -1) + '|' + [1, 2].slice(5) + '|' + [1, 2, 3].slice(-2)", "2,3||2,3")
}

@(test)
js_array_find :: proc(t: ^testing.T) {
	is(t, "var a = [1, NaN, 3, 1]; [a.indexOf(1, 1), a.lastIndexOf(1), a.indexOf(NaN), a.includes(NaN), a.find(x => x > 1), a.findIndex(x => x > 5)].join()", "3,3,-1,true,3,-1")
	is(t, "[[1, 2].some(x => x > 1), [1, 2].every(x => x > 1), [].every(x => 0), [].some(x => 1)].join()", "true,false,true,false")
}

@(test)
js_array_functional :: proc(t: ^testing.T) {
	is(t, "[1, 2, 3, 4].filter(x => x % 2).map((x, i, a) => x * i + a.length).join() + [1, 2, 3].reduce((a, x) => a + x) + [1, 2, 3].reduceRight((a, x) => a + x, '')", "2,56321")
	is(t, "var n = 0; [1, , 3].forEach(() => n++); n + [1, , 3].map(x => x).length", "5")
	throws(t, "[].reduce((a, b) => a)", "TypeError")
	throws(t, "[1].map(1)", "TypeError")
}

@(test)
js_array_flat :: proc(t: ^testing.T) {
	is(t, "JSON.stringify([[1, [2, [3]]].flat(), [1, [2, [3]]].flat(Infinity), [1, 2].flatMap(x => [x, [x]])])", "[[1,2,[3]],[1,2,3],[1,[1],2,[2]]]")
	is(t, "[1].concat(2, [3, [4]]).length + [0, 0, 0].fill(7, 1, 2).join('') + [1, 2, 3].reverse().join('')", "4070321")
}

@(test)
js_array_sort :: proc(t: ^testing.T) {
	is(t, "[10, 9, 1, undefined, 'b', , 'a'].sort().join('|')", "1|10|9|a|b||")
	is(t, "[3, 1, 2].sort((a, b) => b - a).join()", "3,2,1")
	// Equal ones stay in order.
	is(t, "var a = []; for (var i = 0; i < 200; i++) a.push({k: i * 7 % 5, i}); a.sort((x, y) => x.k - y.k); a.every((x, i) => !i || a[i - 1].k < x.k || a[i - 1].k == x.k && a[i - 1].i < x.i)", "true")
	is(t, "var a = [3, 1, 2]; a.sort(() => { a.length = 0; return 1 }); typeof a.length", "number")
}

@(test)
js_array_from :: proc(t: ^testing.T) {
	is(t, "[Array.from('abc'), Array.from({length: 3}, (_, i) => i * i), Array.of(7).length, Array.from(new Set([1, 1, 2]))].join('|')", "a,b,c|0,1,4|1|1,2")
	is(t, "[...['a', 'b'].entries()].join('|') + [...['a', 'b'].keys()]", "0,a|1,b0,1")
}

@(test)
js_array_like :: proc(t: ^testing.T) { // the methods work on other objects too
	is(t, "var o = {0: 'a', 1: 'b', length: 2}; Array.prototype.push.call(o, 'c'); [o.length, o[2], Array.prototype.map.call('ab', x => x + x)].join()", "3,c,aa,bb")
	is(t, "var a = [1]; a[0] = a; a.push(2); a.join()", ",2")
}

// What a script changes while a method works on it: the length was read before.
@(test)
js_array_changed_meanwhile :: proc(t: ^testing.T) {
	is(t, "var a = [1, 2, 3, 4, 5, 6, 7, 8], r = a.splice(0, {valueOf() { a.length = 1; return 8 }}); r.length + '|' + r + '|' + a.length", "8|1,,,,,,,|0")
	is(t, "var a = [1, 2, 3, 4], r = a.splice(1, {valueOf() { a.push(5, 6, 7, 8, 9, 10); return 2 }}, 'x'); r + '|' + a", "2,3|1,x,4")
	is(t, "var a = [1, 2, 3, 4], r = a.splice({valueOf() { a.length = 0; return 1 }}, 2, 'x', 'y', 'z'); r.length + '|' + a.length + '|' + a", "2|5|,x,y,z,")
	is(t, "var a = [1, 2, 3, 4], r = a.splice(1, {valueOf() { a[9] = 9; delete a[2]; return 2 }}); r.length + '|' + (1 in r) + '|' + a.length + '|' + a", "2|false|2|1,4")
	is(t, "var a = [1, 2, 3, 4], e; try { a.splice(1, {valueOf() { Object.freeze(a); return 2 }}) } catch (x) { e = x.name } e + a", "TypeError1,2,3,4")
	is(t, "Object.defineProperty(Array.prototype, 7, {get() { a.length = 0; return 'p' }}); var a = [1]; a.length = 8; a.pop() + a.length", "p7")
	is(t, "Object.defineProperty(Array.prototype, 0, {get() { a.length = 0; return 'p' }, set() {}}); var a = [, 2]; a.shift() + a.length", "p1")
	is(t, "Object.defineProperty(Array.prototype, 1, {get() { a.length = 1; return 'p' }}); var a = [1, , 3], r = a.splice(0, 2, 'x'); r + '|' + a.length + a[0]", "1,p|2x")
	is(t, "var a = [3, 1, 2]; a.sort((x, y) => { a.length = 0; return x - y }); a.join()", "1,2,3")
	is(t, "var a = [1, 2, 3, 4], n = 0; a.forEach(() => { a.length = 2; n++ }); a.map(x => { a.length = 1; return x }).length + '|' + n", "2|2")
}

// -- String: 21.1 --

@(test)
js_string_parts :: proc(t: ^testing.T) {
	is(t, "var s = 'abcdef'; [s.slice(1, -1), s.slice(-2), s.substring(4, 1), s.substr(-3, 2), s.charAt(9), s[1], s.charCodeAt(0), s.at === undefined || s.at(-1) == 'f'].join('|')", "bcde|ef|bcd|de||b|97|true")
	is(t, "['a,b,c'.split(','), 'abc'.split('').length, 'a,b,c'.split(',', 2).length, ''.split(',').length, ''.split('').length].join('|')", "a,b,c|3|2|1|0")
}

@(test)
js_string_search :: proc(t: ^testing.T) {
	is(t, "var s = 'abcabc'; [s.indexOf('c'), s.indexOf('c', 3), s.lastIndexOf('a'), s.indexOf('x'), s.indexOf(''), s.includes('ca'), s.startsWith('b', 1), s.endsWith('b', 2)].join()", "2,5,3,-1,0,true,true,true")
	throws(t, "'a'.includes(/a/)", "TypeError")
}

@(test)
js_string_change :: proc(t: ^testing.T) {
	is(t, "[' \\u00a0a\\n'.trim(), ' a '.trimStart().length, ' a '.trimEnd().length, '5'.padStart(3, 'ab'), '5'.padEnd(4, 'ab'), 'ab'.repeat(3), 'x'.concat(1, null)].join('|')", "a|2|2|ab5|5aba|ababab|x1null")
	throws(t, "'a'.repeat(-1)", "RangeError")
}

@(test)
js_string_case :: proc(t: ^testing.T) {
	is(t, "'Stra\u00dfe \u00c4\u03a3'.toUpperCase() + '\u00c4\u0416X\u039f\u03a3'.toLowerCase()", "STRASSE \u00c4\u03a3\u00e4\u0436x\u03bf\u03c2")
}

@(test)
js_string_units :: proc(t: ^testing.T) {
	is(t, "var s = 'a\U0001F600'; [s.length, s.codePointAt(1), s.charCodeAt(1), [...s].length, String.fromCodePoint(128512) === s.slice(1), String.fromCharCode(65, 65601)].join()", "3,128512,55357,2,true,AA")
	throws(t, "String.fromCodePoint(-1)", "RangeError")
}

@(test)
js_string_joining :: proc(t: ^testing.T) { // long ones are put together only when they are read
	is(t, "var s = ''; for (var i = 0; i < 20000; i++) s += i % 10; s.length + s[19999] + s.slice(5000, 5003)", "200009012")
	is(t, "var s = 'ab'; for (var i = 0; i < 12; i++) s = s + '\u0100' + s; [s.length, s.charCodeAt(2), s.lastIndexOf('b')].join()", "12287,256,12286")
}

// -- Number and Math: 20 --

@(test)
js_number_text :: proc(t: ^testing.T) { // 6.1.6.1.20
	is(t, "[1e21, 123456789012345680000, 1e-6, 1e-7, 0.1, 1.7976931348623157e308, 5e-324, -1.5, 100].join()", "1e+21,123456789012345680000,0.000001,1e-7,0.1,1.7976931348623157e+308,5e-324,-1.5,100")
	// Halfway between two of as many digits, powers of two, and numbers that have fewer bits than others
	is(t, "[192.239166259765625, 2 ** -24, 2 ** -1018, 2 ** -1023, 1.112536929253601e-308 / 5e-324, 2.2250738585072011e-308 / 5e-324].join()", "192.23916625976562,5.960464477539063e-8,3.5601181736115222e-307,1.1125369292536007e-308,2251799813685249,4503599627370495")
	// Digits behind the 19th decide when a number is close to the middle of two.
	is(t, "[8692288669465520373761, 8692288669465520373760, 8692288669465520373759.99].join()", "8.692288669465521e+21,8.69228866946552e+21,8.69228866946552e+21")
	is(t, "['9007199254740993.00000000000000000000', '9007199254740993.00000000000000000001', '9007199254740995.0000000000000000000000'].map(Number).join()", "9007199254740992,9007199254740994,9007199254740996")
	is(t, "[1.797693134862315807937289714053034150799341327100378269361737789804449682927647e308, 1.797693134862315807937289714053034150799341327100378269361737789804449682927648e308, 2.47032822920623272088284396434110686182e-324, 2.47032822920623272088284396434110686183e-324].join()", "1.7976931348623157e+308,Infinity,0,5e-324")
	is(t, "[(255).toString(16), (-255).toString(2), (0.5).toString(2), (35).toString(36)].join()", "ff,-11111111,0.1,z")
	throws(t, "(1).toString(1)", "RangeError")
}

@(test)
js_number_digits :: proc(t: ^testing.T) {
	is(t, "[(1.005).toFixed(2), (1e21).toFixed(2), (-1.5).toFixed(0), (0.000001).toFixed(7), (1234.5678).toExponential(2), (1234.5678).toPrecision(2), (0.00001).toPrecision(1), (123.456).toPrecision(4)].join()", "1.00,1e+21,-2,0.0000010,1.23e+3,1.2e+3,0.00001,123.5")
	throws(t, "(1).toFixed(101)", "RangeError")
}

@(test)
js_number_parse :: proc(t: ^testing.T) {
	is(t, "[parseInt('12px'), parseInt('0x1f'), parseInt('11', 2), parseInt('z', 36), parseInt(''), parseFloat('3.14abc'), parseFloat('.5'), parseFloat('-Infinityx'), Number('1_0'), Number(' \\n'), Number('0b11')].join()", "12,31,3,35,NaN,3.14,0.5,-Infinity,NaN,0,3")
}

@(test)
js_number_kinds :: proc(t: ^testing.T) {
	is(t, "[Number.isInteger(5.0), Number.isSafeInteger(2 ** 53), Number.isNaN('a'), isNaN('a'), isFinite('5'), Number.isFinite('5'), Number.EPSILON > 0, Number.MAX_SAFE_INTEGER].join()", "true,false,false,true,true,false,true,9007199254740991")
}

@(test)
js_math :: proc(t: ^testing.T) {
	is(t, "[Math.max(), Math.min(1, NaN), Math.round(-0.5), Math.round(2.5), Math.trunc(-1.5), Math.sign(-3), Math.hypot(3, 4), Math.cbrt(27), Math.clz32(1), Math.imul(65535, 65537), Math.fround(5.5), Math.abs(-1)].join()", "-Infinity,NaN,0,3,-1,-1,5,3,31,-1,5.5,1")
	is(t, "[Math.sin(0), Math.cos(0), Math.atan2(1, 1).toFixed(10), Math.log2(8), Math.log10(1000), Math.sqrt(2), Math.exp(0), Math.pow(2, 0.5)].join()", "0,1,0.7853981634,3,3,1.4142135623730951,1,1.4142135623730951")
	is(t, "var ok = true; for (var i = 0; i < 1000; i++) { var r = Math.random(); ok = ok && r >= 0 && r < 1 } ok", "true")
}

// -- RegExp: 21.2 --

@(test)
js_regexp_match :: proc(t: ^testing.T) {
	is(t, `var m = /(\d+)-(\w)?(x)?/.exec("ab 12-c"); [m.index, m.length, m[0], m[1], m[2], m[3], m.input].join("|")`, "3|4|12-c|12|c||ab 12-c")
	is(t, `[/^a.c$/.test("abc"), /^a.c$/.test("a\nc"), /^a.c$/s.test("a\nc"), /^b/m.test("a\nb"), /ABC/i.test("xabc")].join()`, "true,false,true,true,true")
}

@(test)
js_regexp_quantifiers :: proc(t: ^testing.T) {
	is(t, `["aaaa".match(/a{2,3}/)[0], "aaaa".match(/a+?/)[0], "<a><b>".match(/<.*?>/)[0], "aaa".match(/a{5}|a{3}/)[0], "ab".match(/(?:a|ab)(?:c|b)?/)[0]].join()`, "aaa,a,<a>,aaa,ab")
	is(t, `"aaba".replace(/(a*)*/, "[$1]") + JSON.stringify(/(z)((a+)?(b+)?(c))*/.exec("zaacbbbcac"))`, `[aa]ba["zaacbbbcac","z","ac","a",null,"c"]`) // the note in 21.2.2.5.1
	throws(t, `new RegExp("a{2,1}")`, "SyntaxError")
	throws(t, `new RegExp("*")`, "SyntaxError")
	throws(t, `new RegExp("(")`, "SyntaxError")
}

@(test)
js_regexp_groups :: proc(t: ^testing.T) {
	is(t, `var m = /(?<y>\d{4})-(?<m>\d\d)/.exec("2024-05"); m.groups.y + m.groups.m + "2024-05".replace(/(?<y>\d{4})-(?<m>\d\d)/, "$<m>/$<y>")`, "20240505/2024")
	is(t, `[/(a)\1/.test("aa"), /(?<n>a|b)\k<n>/.test("ab"), /a(?=b)/.exec("acab").index, /a(?!b)/.exec("abac").index].join()`, "true,false,2,2")
}

@(test)
js_regexp_classes :: proc(t: ^testing.T) {
	is(t, `["a-b_c".replace(/[^\w-]/g, "."), "x]y".match(/[\]]/)[0], /[a-c\d]+/.exec("zzb2a!")[0], /\bfoo\b/.test("a foo b"), /\Boo/.test("foo"), /[^]/.test("\n"), /\s/.test("\u00a0")].join()`, "a-b_c,],b2a,true,true,true,true")
}

@(test)
js_regexp_unicode :: proc(t: ^testing.T) {
	is(t, "[/^.$/.test('\U0001F600'), /^.$/u.test('\U0001F600'), /\\u{1F600}/u.test('\U0001F600'), /[\U0001F600-\U0001F610]/u.test('\U0001F605'), /\u00c4/i.test('\u00e4')].join()", "false,true,true,true,true")
}

@(test)
js_regexp_state :: proc(t: ^testing.T) { // lastIndex
	is(t, `var r = /a/g, s = []; while (r.exec("banana")) s.push(r.lastIndex); s.join() + r.lastIndex`, "2,4,60")
	is(t, `var r = /a/y; r.lastIndex = 1; [r.test("ba"), r.lastIndex, r.test("ba"), r.lastIndex].join()`, "true,2,false,0")
	is(t, `var r = new RegExp("a/b", "gi"); [r, r.source, r.flags, r.global, r.sticky].join()`, `/a\/b/gi,a\/b,gi,true,false`)
}

@(test)
js_regexp_replace :: proc(t: ^testing.T) {
	is(t, `["aXbX".replace(/X/g, "-"), "abc".replace(/(b)/, "[$1$&$$]"), "a1b2".replace(/\d/g, d => d * 2), "abc".replace("b", "$$"), "aaa".replace(/a/g, (m, at) => at), "a.b".split(/(\.)/).join("|")].join()`, "a-b-,a[bb$]c,a2b4,a$c,012,a|.|b")
	is(t, `["a1b22".match(/\d+/g), "abc".match(/x/g), [..."a1b2".matchAll(/[a-z](\d)/g)].map(m => m[1]).join(""), "abc".search(/c/)].join()`, "1,22,,12,2")
}

@(test)
js_regexp_that_backtracks :: proc(t: ^testing.T) { // for hours, if nobody stops it
	start(t)
	vm.fuel = 1_000_000
	testing.expect_value(t, run(`/^(a+)+$/.test("a".repeat(40) + "b")`), "Timeout")
	vm.fuel = 1_000_000
	testing.expect_value(t, run(`/(.*)*\1x/.test("ab".repeat(400))`), "Timeout")
}

// -- Map and Set: 23 --

@(test)
js_map :: proc(t: ^testing.T) {
	is(t, "var k = {}, m = new Map([[1, 'a'], [k, 'b'], [NaN, 'c'], [-0, 'd']]); m.set('1', 'e').delete(1); [m.size, m.get(1), m.get('1'), m.get(k), m.get(NaN), m.get(0), m.has({}), [...m.values()].join('')].join()", "4,,e,b,c,d,false,bcde")
	is(t, "var m = new Map([['a', 1]]), s = ''; m.forEach((v, k) => { s += k + v; if (v < 3) { m.delete(k); m.set(k + 'x', v + 1) } }); s", "a1ax2axx3")
	throws(t, "Map()", "TypeError")
	throws(t, "new Map([1])", "TypeError")
}

@(test)
js_set :: proc(t: ^testing.T) {
	is(t, "var s = new Set([3, 1, 3, '1']); s.add(2); s.delete(1); [s.size, [...s].join(), s.has('1'), Object.prototype.toString.call(s)].join('|')", "3|3,1,2|true|[object Set]")
	is(t, "var s = new Set; for (var i = 0; i < 1000; i++) s.add('k' + i % 300).add(i / 2); s.size", "1300")
}

// -- JSON: 24.5 --

@(test)
js_json_parse :: proc(t: ^testing.T) {
	is(t, `var o = JSON.parse(' {"a": [1, -2.5e1, true, null, "\\u0041\\n"], "b": {}} '); [o.a.length, o.a[1], o.a[4], typeof o.b].join("|")`, "5|-25|A\n|object")
	is(t, `JSON.stringify(JSON.parse('{"a":1,"b":[2]}', (k, v) => typeof v == "number" ? v + 1 : v))`, `{"a":2,"b":[3]}`)
	for bad in ([]string{"", "{", "[1,]", "{a:1}", "01", "'a'", "nul", "1 2", "\\\"\\n"}) {
		throws(t, fmt.tprintf(`JSON.parse("%s")`, bad), "SyntaxError")
	}
}

@(test)
js_json_write :: proc(t: ^testing.T) {
	is(t, `JSON.stringify({a: [1, undefined, () => 1, NaN], b: undefined, c: "\u2028\n\"", d: {toJSON() { return 5 }}, e: null})`, "{\"a\":[1,null,null,null],\"c\":\"\u2028\\n\\\"\",\"d\":5,\"e\":null}")
	is(t, `JSON.stringify({a: [1, {}], b: []}, null, 2)`, "{\n  \"a\": [\n    1,\n    {}\n  ],\n  \"b\": []\n}")
	is(t, `JSON.stringify({a: 1, b: 2, c: {a: 3, d: 4}}, ["a", "c"]) + JSON.stringify("\ud800") + JSON.stringify(undefined)`, `{"a":1,"c":{"a":3}}"\ud800"undefined`)
	throws(t, "var a = []; a[0] = a; JSON.stringify(a)", "TypeError")
}

// -- Date: 20.4 --

// What a script gives where clocks show so many minutes more than UTC
@(private="file")
is_there :: proc(t: ^testing.T, offset: int, source, expected: string, loc := #caller_location) {
	start(t, loc = loc)
	vm.utc_offset = offset
	result := run(source)
	testing.expectf(t, result == expected, "%s\n  gave %q\n  not  %q", source, result, expected, loc = loc)
}

@(test)
js_date_clock :: proc(t: ^testing.T) {
	is(t, "Date.now() + new Date().getTime() + Date()", "0Thu Jan 01 1970 00:00:00 GMT+0000") // The host has none.
	start(t)
	vm.clock = proc "contextless" (user_ptr: rawptr) -> i64 { return (^i64)(user_ptr)^ }
	now := i64(1608833516789)
	vm.clock_user_ptr, vm.utc_offset = &now, -300
	testing.expect_value(t, run("[Date.now(), +new Date, Date()].join()"), "1608833516789,1608833516789,Thu Dec 24 2020 13:11:56 GMT-0500")
	now = max(i64)
	testing.expect_value(t, run("Date.now()"), "NaN")
}

@(test)
js_date_parts :: proc(t: ^testing.T) {
	is(t, "var d = new Date(951868799999); [d.getFullYear(), d.getMonth(), d.getDate(), d.getDay(), d.getHours(), d.getMinutes(), d.getSeconds(), d.getMilliseconds()].join()", "2000,1,29,2,23,59,59,999")
	is(t, "var d = new Date(-62198755200000); [d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate(), d.getUTCDay()].join()", "-1,0,1,5")
	is(t, "[8.64e15, -8.64e15, 8.64e15 + 1].map(x => new Date(x)).map(d => isNaN(d) || d.toISOString()).join()", "+275760-09-13T00:00:00.000Z,-271821-04-20T00:00:00.000Z,true")
	is_there(t, 330, "var d = new Date(2020, 0, 31, 1, 2, 3, 4); [d.getTime(), d.getUTCDate(), d.getUTCHours(), d.getDate(), d.getHours(), d.getTimezoneOffset()].join()", "1580412723004,30,19,31,1,-330")
	is(t, "[new Date(99, 0).getFullYear(), new Date(100, 0).getFullYear(), new Date(2020, 12).getMonth(), new Date(2020, 0, 0).getDate(), new Date(2020).getTime(), Date.UTC(2020), Date.UTC()].join()", "1999,100,0,31,2020,1577836800000,NaN")
	is(t, "new Date(new Date(5)).getTime() + new Date('1970-01-01').getTime() + new Date({valueOf() { return 7 }}).getTime()", "12")
	throws(t, "Date.prototype.getTime.call({})", "TypeError")
}

@(test)
js_date_set :: proc(t: ^testing.T) {
	is(t, "var d = new Date(Date.UTC(2020, 0, 31)); d.setUTCMonth(1); d.toISOString()", "2020-03-02T00:00:00.000Z")
	is(t, "var d = new Date(0); [d.setFullYear(2020, 1, 29), d.setHours(1, 2, 3, 4), d.setMinutes(-1), d.setSeconds(60), d.setMilliseconds(1000), d.setDate(0), d.setTime(1.9)].join()", "1582934400000,1582938123004,1582937943004,1582938000004,1582938001000,1580432401000,1")
	is(t, "var d = new Date(NaN); [d.setHours(1), d.setFullYear(1971), d.setMonth(), +d].join()", "NaN,31536000000,NaN,NaN")
	is(t, "var d = new Date(0); [d.setYear(99), d.getYear(), d.setYear(NaN)].join()", "915148800000,99,NaN")
	is_there(t, -300, "var d = new Date(0); d.setHours(0); d.toISOString()", "1969-12-31T05:00:00.000Z")
}

@(test)
js_date_text :: proc(t: ^testing.T) {
	is_there(t, 330, "var d = new Date(0); [d, d.toDateString(), d.toTimeString(), d.toUTCString(), JSON.stringify(d)].join()", "Thu Jan 01 1970 05:30:00 GMT+0530,Thu Jan 01 1970,05:30:00 GMT+0530,Thu, 01 Jan 1970 00:00:00 GMT,\"1970-01-01T00:00:00.000Z\"")
	is_there(t, -300, "var d = new Date(2020, 11, 5, 13, 4, 5); [d.toLocaleString(), d.toLocaleDateString(), d.toLocaleTimeString()].join('|')", "12/5/2020, 1:04:05 PM|12/5/2020|1:04:05 PM")
	is(t, "new Date(-62198755200000).toString() + new Date(NaN) + JSON.stringify([new Date(NaN)])", "Fri Jan 01 -0001 00:00:00 GMT+0000Invalid Date[null]")
	is(t, "var d = new Date(5); [d + 1, d - 1, d > new Date(4), `${d}` === d.toString(), d[Symbol.toPrimitive]('number')].join()", "Thu Jan 01 1970 00:00:00 GMT+00001,4,true,true,5")
	is(t, "Object.prototype.toString.call(new Date) + (Date.prototype.toGMTString === Date.prototype.toUTCString)", "[object Date]true")
	throws(t, "new Date(NaN).toISOString()", "RangeError")
	throws(t, "new Date()[Symbol.toPrimitive](1)", "TypeError")
}

@(test)
js_date_parse :: proc(t: ^testing.T) {
	is_there(t, -300, "['2020', '2020-02', '2020-02-03', '2020-02-03T04:05', '2020-02-03T04:05:06.789', '2020-02-03T04:05Z', '2020-02-03T04:05+01:30', '2020-01-01T24:00Z'].map(Date.parse).join()",
		"1577836800000,1580515200000,1580688000000,1580720700000,1580720706789,1580702700000,1580697300000,1577923200000")
	is(t, "['+002020-01-01', '-000001-01-01T00:00Z', '-000000-01-01T00:00Z', '2020-13-01', '2020-01-32', '2020-01-01T25:00', '2020-01-01T10', '+275760-09-13T00:00:00.001Z', ''].map(Date.parse).join()",
		"1577836800000,-62198755200000,NaN,NaN,NaN,NaN,NaN,NaN,NaN")
	is_there(t, -300, "[0, 1608833516000, -62198755200000, -5760565322489000, -59011459200000].every(x => [String(new Date(x)), new Date(x).toUTCString()].every(s => Date.parse(s) === x))", "true")
	// What else is common, as V8 and JavaScriptCore read it
	is_there(t, -300, "['1/2/2020', '1/2/99', '2020/1/2 3:04', 'Jan 5, 2020', '5 January 2020 10:00 PM', '12:00 AM Jan 5 2020', 'Tue, 05-Jan-2021 10:00:00 GMT', 'Jan 5 2020 10:00 +0130', 'Jan 5 2020 10:00 EST (New York)', 'Jan 2020'].map(Date.parse).join()",
		"1577941200000,915253200000,1577952240000,1578200400000,1578279600000,1578200400000,1609840800000,1578213000000,1578236400000,1577854800000")
	is_there(t, -300, "['1:30:05 PM 1/2/2020', '10:00 2020-1-2', 'Jan-02-2020', 'Sept. 2, 2020', '2020.1.2', '+2020', 'heute 2.1.2020', 'Jan 2 2020 (\u00e9) 10:00:00.5 GMT-01:30', '1/2/2020\u202f10:00 AM', '1/2/2020 10:00 AM PM', 'Wed Jan 01 10:00:00 PST 2020', '20200102', '32', '0', 'Jan 5 6 2020'].map(Date.parse).join()",
		"1577989805000,1577977200000,1577941200000,1599022800000,1577941200000,1577854800000,1580533200000,1577964600500,1577977200000,1578020400000,1577901600000,NaN,1956546000000,946702800000,1136437200000")
	is(t, "['1/2/2020 1:30PM', '1/2/2020 10:30.5', 'Jan 2nd, 2020', '1/2/2020 at 10:00', '2020_01_02', '1/2/2020)', '1/2/-20', 'foo1/2/2020', '020-01-01', '1/2/2020 10:00, x', '1'.repeat(400), '('.repeat(400)].every(s => isNaN(Date.parse(s)))", "true")
	is(t, "['foo', 'Jan', '13/2/2020', 'Jan 32 2020', 'Jan 5 2020 10:00 foo', 'Jan 5 2020 13:00 PM', '1 2 3 4', '1/2/2020 +1'].every(s => isNaN(Date.parse(s)))", "true")
}

@(test)
js_date_class :: proc(t: ^testing.T) {
	is(t, "class D extends Date { twice() { return this.getTime() * 2 } } var d = new D(5); d.twice() + String(d instanceof Date)", "10true")
}

// -- Promise: 25.6 --

@(test)
js_promise_order :: proc(t: ^testing.T) {
	later(t, "Promise.resolve(1).then(x => { log.push(x); return x + 1 }).then(x => log.push(x)); Promise.resolve().then(() => log.push('b')); log.push('a')", "a,1,b,2")
	later(t, "new Promise(r => { log.push(1); r(new Promise(q => q(3))); log.push(2) }).then(x => log.push(x)); Promise.resolve().then(() => log.push('x')).then(() => log.push('y')).then(() => log.push('z'))", "1,2,x,y,3,z")
}

@(test)
js_promise_errors :: proc(t: ^testing.T) {
	later(t, "Promise.reject(1).then(() => log.push('no')).catch(e => { log.push(e); throw 2 }).finally(() => log.push('f')).catch(e => log.push(e))", "1,f,2")
	later(t, "new Promise(() => { throw new TypeError('t') }).catch(e => log.push(e.message)); var p = new Promise((r, j) => { r(1); j(2); throw 3 }); p.then(v => log.push(v))", "t,1")
	later(t, "var p = Promise.resolve().then(() => p); p.catch(e => log.push(e.name))", "TypeError")
}

@(test)
js_promise_thenable :: proc(t: ^testing.T) {
	later(t, "Promise.resolve({then(r) { log.push('t'); r('v') }}).then(v => log.push(v)); log.push('s')", "s,t,v")
}

@(test)
js_promise_many :: proc(t: ^testing.T) {
	later(t, "Promise.all([1, Promise.resolve(2), {then(r) { r(3) }}]).then(v => log.push(v.join('+'))); Promise.all([]).then(v => log.push(v.length)); Promise.all([1, Promise.reject('e')]).catch(e => log.push(e))", "0,e,1+2+3")
	later(t, "Promise.race([new Promise(() => 1), Promise.resolve(5)]).then(v => log.push(v)); Promise.allSettled([1, Promise.reject(2)]).then(v => log.push(JSON.stringify(v)))", `5,[{"status":"fulfilled","value":1},{"status":"rejected","reason":2}]`)
}

@(test)
js_promise_resolve_of_a_script :: proc(t: ^testing.T) { // 25.6.4.1.1: it is asked for each item, and can end an iterator that never ends.
	later(t, "Promise.resolve = () => { throw 1 }; var it = {[Symbol.iterator]() { return this }, next: () => ({}), return() { log.push('closed'); return {} }}; for (var how of ['all', 'allSettled', 'race']) Promise[how](it).catch(e => log.push(e))", "closed,closed,closed,1,1,1")
	later(t, "Promise.resolve = 0; Promise.all([]).catch(e => log.push(e.name)); Promise.resolve = v => { log.push(v); return {then(f) { f(v * 2) }} }; Promise.all([1, 2]).then(v => log.push(...v))", "1,2,TypeError,2,4")
}

@(test)
js_promise_then_of_a_script :: proc(t: ^testing.T) { // It can call both functions of an item, one of them late.
	later(t, `
		var keep, p = Promise.resolve(1);
		p.then = (a, b) => { a(1); keep = b };
		Promise.allSettled([p, 2]).then(r => { log.push(r.length); r.length = 0; keep(5); log.push(r.length) })`, "2,0")
}

// -- What a page has besides --

@(test)
js_uri :: proc(t: ^testing.T) { // 18.2.6
	is(t, "[encodeURIComponent('a b&\u00fc\U0001F600'), encodeURI('http://a/?b=c d#e'), decodeURIComponent('%C3%BC%20'), decodeURI('%23%41')].join()", "a%20b%26%C3%BC%F0%9F%98%80,http://a/?b=c%20d#e,\u00fc ,%23A")
	is(t, "escape('a \u00fc\u0100') + unescape('%u0041%41%zz')", "a%20%FC%u0100AA%zz") // B.2.1
	throws(t, "decodeURIComponent('%C3')", "URIError")
	throws(t, "encodeURIComponent('\\ud800')", "URIError")
}

@(test)
js_url :: proc(t: ^testing.T) { // https://url.spec.whatwg.org/
	is(t, "var u = new URL('../c?q=1#h', 'HTTP://User:pw@Example.com:80/a/b/d'); [u.href, u.origin, u.port, u.pathname, u.search, u.hash, u.host].join('|')", "http://User:pw@example.com/a/c?q=1#h|http://example.com||/a/c|?q=1|#h|example.com")
	is(t, "[new URL('http://a/b c/\u00fc?\u00fc#x y').href, new URL('http://0x7f.1/').host, new URL('//x:81', 'https://a').href, new URL('http://a/./b/../%2e/c').pathname].join('|')", "http://a/b%20c/%C3%BC?%C3%BC#x%20y|127.0.0.1|https://x:81/|/c")
	is(t, "var u = new URL('http://a/b'); u.pathname = '/x y'; u.search = 'z=1'; u.port = '99'; u.hash = 'q'; u.host = 'c.d'; u + ''", "http://c.d:99/x%20y?z=1#q")
	throws(t, "new URL('/a')", "TypeError")
	throws(t, "new URL('http://a b/')", "TypeError")
}

// What a script makes of a host goes to the network as text, and lib:url has to see the same address in it.
@(test)
js_url_hosts :: proc(t: ^testing.T) {
	start(t)
	for c in ([][2]string {
			{"127.0.0.1", "127.0.0.1"}, {"0x7f.1", "127.0.0.1"}, {"010.0.0.1", "8.0.0.1"}, {"2130706433", "127.0.0.1"}, {"127.0.0.1.", "127.0.0.1"},
			{"%30x7f.1", "127.0.0.1"}, {"192.168.257", "192.168.1.1"}, {"a.0x7g", "a.0x7g"}, {"A.example.", "a.example."}, {"[::1]", "[::1]"},
			{"1.2.3.256", ""}, {"1.2.3.4.5", ""}, {"a.1", ""}, {"a.09", ""}, {"1.2.3.09", ""}, {"a.0x", ""}, {"1..2", ""}, {"4294967296", ""}, {"[1.2.3.4]", ""},
		}) {
		host := strings.clone(run(fmt.tprintf("try {{ new URL('http://%s/').hostname }} catch (e) {{ '' }}", c[0])), context.temp_allocator)
		testing.expectf(t, host == c[1], "%s is %q and not %q", c[0], host, c[1])
		if host != "" {
			at, ok := url.parse(fmt.tprintf("http://%s/", host))
			testing.expectf(t, ok && at.host == strings.trim(host, "[]"), "%q is %q to lib:url", host, at.host)
		}
	}
}

@(test)
js_url_params :: proc(t: ^testing.T) {
	is(t, "var p = new URLSearchParams('?a=1&b=2+3&a=%C3%BC&c'); p.append('d', '&='); p.set('b', 'x y'); [p.get('a'), p.getAll('a').length, p.has('c'), p.get('z'), p].join('|')", "1|2|true||a=1&b=x+y&a=%C3%BC&c=&d=%26%3D")
	is(t, "var u = new URL('http://a/?x=1'); u.searchParams.append('y', '2'); u.searchParams.delete('x'); u.href + [...new URLSearchParams({k: 'v', l: 2})].join(';')", "http://a/?y=2k,v;l,2")
}

@(test)
js_url_keeps :: proc(t: ^testing.T) { // An address that was read once is the same when it is read again.
	start(t)
	testing.expect_value(t, run("['http://a:80/%7E/../b?q#f', 'HTTPS://[::1:0:0]:444', 'mailto:x@y z', 'file:///C|/a/..', 'http://1.2.3/', 'data:a b#c d'].every(a => { var h = new URL(a).href; return new URL(h).href === h })"), "true")
}

// -- What the host sees --

@(test)
js_console :: proc(t: ^testing.T) {
	start(t)
	vm.console = print
	strings.builder_reset(&printed)
	run("console.log('a', 1, null); console.warn('w'); console.error('e')")
	testing.expect_value(t, strings.to_string(printed), "Log:a 1 null;Warn:w;Error:e;")
}

@(private="file")
add :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	sum := (^f64)(vm.callee.user_ptr)
	for v in args {
		sum^ += js.to_number(vm, v) or_return
	}
	return js.number_value(sum^), true
}

@(test)
js_host_functions :: proc(t: ^testing.T) {
	start(t)
	sum: f64
	f, ok := js.vm_define_native(&vm, nil, "add", add, 2, rawptr(&sum))
	testing.expect(t, ok && f != nil)
	testing.expect_value(t, run("add(1, 2); add('3', {valueOf: () => 4}) + add.name + add.length"), "10add2")
	testing.expect_value(t, sum, 10)
	testing.expect_value(t, run("try { add({valueOf() { throw 'own' }}) } catch (e) { e }"), "own")
	testing.expect_value(t, run("[1, 2].map(add).join()"), "NaN,NaN") // with the index, and the array, which is no number
}

@(private="file")
title_get :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	h, is_host := js.as_host(this)
	if !is_host || h.tag != 7 {
		return {}, js.throw_type(vm, "not a page")
	}
	return js.number_value((^f64)(h.user_data)^), true
}

@(private="file")
title_set :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	h, is_host := js.as_host(this)
	if !is_host || h.tag != 7 {
		return {}, js.throw_type(vm, "not a page")
	}
	(^f64)(h.user_data)^ = js.to_number(vm, js.arg(args, 0)) or_return
	return {}, true
}

@(test)
js_host_objects :: proc(t: ^testing.T) {
	start(t)
	data := f64(5)
	h := js.vm_new_object(&vm, nil, rawptr(&data), 7)
	testing.expect(t, js.vm_define_accessor(&vm, h, "title", title_get, title_set))
	testing.expect_value(t, js.vm_set_prop(&vm, js.vm_global(&vm), "page", js.object_value(h)), js.Error.None)
	testing.expect_value(t, run("page.title += 2; page.extra = 'x'; page.title + page.extra"), "7x")
	testing.expect_value(t, data, 7)
	testing.expect_value(t, run("try { Object.create(page).title } catch (e) { e.message }"), "not a page")
}

@(test)
js_host_calls :: proc(t: ^testing.T) {
	start(t)
	run("function f(a) { return this.k + a } var o = {k: 'k'}")
	f, _ := js.vm_get_prop(&vm, js.vm_global(&vm), "f")
	o, _ := js.vm_get_prop(&vm, js.vm_global(&vm), "o")
	v, error := js.vm_call(&vm, f, o, js.number_value(3))
	testing.expect_value(t, error, js.Error.None)
	testing.expect_value(t, text_of(v), "k3")
	_, error = js.vm_call(&vm, o, o)
	testing.expect_value(t, error, js.Error.Thrown)
	_, error = js.vm_get_prop(&vm, js.UNDEFINED, "x")
	testing.expect_value(t, error, js.Error.Thrown)
}

@(test)
js_host_promises :: proc(t: ^testing.T) {
	start(t)
	run("var got = ''")
	p := js.promise_pending(&vm)
	js.vm_set_prop(&vm, js.vm_global(&vm), "p", js.object_value(p))
	run("p.then(v => { got += v })")
	testing.expect_value(t, js.vm_drain_microtasks(&vm), js.Error.None)
	testing.expect_value(t, run("got"), "")
	testing.expect(t, js.promise_resolve(&vm, p, js.number_value(4)))
	testing.expect_value(t, js.vm_drain_microtasks(&vm), js.Error.None)
	testing.expect_value(t, run("got"), "4")
}

@(test)
js_retained :: proc(t: ^testing.T) {
	start(t)
	v, _ := js.vm_eval(&vm, "({a: [1, 2, 3]})")
	slot := js.vm_retain(&vm, v)
	testing.expect(t, slot != 0)
	run("var junk = []; for (var i = 0; i < 1e4; i++) junk = [junk.length, {}]")
	js.vm_gc(&vm)
	a, error := js.vm_get_prop(&vm, js.vm_retained(&vm, slot), "a")
	testing.expect_value(t, error, js.Error.None)
	testing.expect_value(t, text_of(a), "1,2,3")
	js.vm_release(&vm, slot)
	testing.expect_value(t, js.vm_retained(&vm, slot), js.HOLE)
}

// -- Limits: Security 4.1 --

@(private="file")
still_works :: proc(t: ^testing.T, loc := #caller_location) {
	vm.fuel = 1_000_000
	testing.expect_value(t, run("[1, 2].map(x => x * 2).join() + (() => { try { null.a } catch (e) { return e.name } })()"), "2,4TypeError", loc = loc)
}

@(test)
js_fuel_runs_out :: proc(t: ^testing.T) {
	for source in ([]string {
		"for (;;) ;",
		"while (true) { try { throw 1 } catch (e) {} finally { continue } }",
		"function f() { try { for (;;) ; } catch (e) { f() } finally { f() } } f()",
		"var f = () => Promise.resolve().then(f); f(); for (;;) [1].map(x => x)",
		"[].forEach.call({length: 4e9}, x => x)",
		"'a'.repeat(1e5).split('').sort(() => { for (;;) ; })",
		"for (var x of {[Symbol.iterator]: () => ({next: () => ({done: false})})}) ;",
		"[...{[Symbol.iterator]: () => ({next: () => ({done: false})})}]",
		"JSON.parse('[1]', () => { for (;;) ; })",
		"({toString() { for (;;) ; }}) + ''",
		"var s = 'ab'.repeat(5e4); for (;;) s.indexOf('ba'.repeat(4e4) + 'x')",
		"for (;;) 'a'.replace(/a/g, 'b')",
		"var a = []; a[0] = a; a[1] = 1; a.flat(Infinity)",
	}) {
		start(t)
		vm.fuel = 200_000
		error := run(source)
		// Some fill the memory first.
		testing.expectf(t, error == "Timeout" || error == "Out_Of_Memory", "%s gave %s", source, error)
		still_works(t)
	}
}

@(test)
js_microtasks_run_out :: proc(t: ^testing.T) {
	start(t)
	run("var f = () => { Promise.resolve().then(f) }; f()")
	vm.fuel = 100_000
	testing.expect_value(t, js.vm_drain_microtasks(&vm), js.Error.Timeout)
	still_works(t)
}

@(test)
js_fuel_from_the_host :: proc(t: ^testing.T) {
	Looks :: struct {
		left, count: int,
	}
	look :: proc "contextless" (user_ptr: rawptr) -> i64 {
		looks := (^Looks)(user_ptr)
		looks.count += 1
		looks.left -= 1
		return 1000 if looks.left > 0 else 0
	}
	// What ends goes on as if nothing had been, and what does not is ended, wherever it is.
	for source, i in ([]string {
		"var n = 0; for (var i = 0; i < 1e4; i++) n += i; n",
		"for (;;) ;",
		"/(a+)+c/.test('a'.repeat(40))",
		"/^a*$/.test('a'.repeat(1e6)); for (;;) /b$/.test('a'.repeat(1e5))",
		"var a = []; for (var i = 0; i < 1e4; i++) a.push(i * 7919 % 10007); for (;;) a.slice().sort()",
		"var s = 'a'.repeat(1e5); for (;;) s.indexOf('a'.repeat(5e4) + 'b')",
		"for (;;) JSON.parse('[' + '1,'.repeat(1000) + '1]')",
		"var s = 'a'.repeat(1e5), t = s + 1; for (;;) s + 2 < t",
		"var f = Function('return function () {' + 'a = b + c;'.repeat(3000) + '}'); for (;;) try { f()() } catch (e) {}",
		"var o = {}; for (var i = 0; i < 1e4; i++) o = Object.create(o); for (;;) o.a",
	}) {
		start(t)
		looks := Looks{left = 200}
		vm.fuel, vm.on_fuel, vm.fuel_user_ptr = 1000, look, &looks
		result := run(source)
		testing.expectf(t, result == ("49995000" if i == 0 else "Timeout"), "%s: %s", source, result)
		testing.expectf(t, looks.count > 5 && (i == 0 || looks.count == 200), "%s: %d", source, looks.count)
		vm.on_fuel = nil
		still_works(t)
	}
}

@(test)
js_no_fuel_while_collecting :: proc(t: ^testing.T) {
	@(static) asked_then: bool
	start(t)
	vm.on_fuel = proc "contextless" (user_ptr: rawptr) -> i64 {
		asked_then |= vm.phase != .None
		return 1000
	}
	vm.host_roots = proc "contextless" (vm: ^js.VM, user_ptr: rawptr) {
		js.burn(vm, 5000)
	}
	vm.host_sweep = vm.host_roots
	vm.fuel = 1000
	testing.expect_value(t, run("var a = []; for (var i = 0; i < 1e5; i++) a = [i, a[0]]; a.length"), "2")
	js.vm_gc(&vm)
	testing.expect(t, vm.collections > 1 && !asked_then && vm.error == .None)
	still_works(t)
}

@(test)
js_any_fuel :: proc(t: ^testing.T) { // It can end anywhere, and what is there then still holds.
	for fuel in 0 ..< i64(400) {
		start(t, 300_000)
		vm.fuel = fuel * 3
		run("var m = new Map, a = []; for (var i = 0; i < 40; i++) { m.set('k' + i, [i]); a.push(...a.slice(-2), i) } a.sort(); JSON.stringify([...m]).replace(/\\d/g, x => x + 1)")
		js.vm_gc(&vm)
		still_works(t)
	}
}

@(test)
js_fuel_ends_at_a_native :: proc(t: ^testing.T) { // that nothing else refers to
	start(t, js.MEMORY_BYTES_LEAST)
	for fuel in 0 ..< i64(200) {
		vm.fuel = fuel
		run("for (;;) (function (a, b) { return [a, b] }).bind({}, 2)(3)")
		vm.fuel = 1_000_000
		// The memory is used again, and collected while a native runs.
		run("var keep = []; for (var i = 0; i < 120; i++) keep.push((function (a, b) { return [this.z, a, b] }).bind({z: 1}, 2)(3), i); keep = null")
		js.vm_gc(&vm)
		still_works(t)
	}
}

@(test)
js_recursion_ends :: proc(t: ^testing.T) {
	for source in ([]string {
		"function f() { f() } f()",
		"function f() { try { return f() } catch (e) { return e } } throw f()",
		"var f = () => [1].map(f); f()",
		"var o = {toString() { return '' + this }}; o + ''",
		"var o = {get a() { return this.a }}; o.a",
		"class A { constructor() { new A } } new A",
		"var f = () => 'a'.replace(/a/, f); f()",
		"var f = () => JSON.stringify({toJSON: f}); f()",
		"var f = () => [2, 1].sort(f); f()",
		"var f = function () {}; for (var i = 0; i < 600; i++) f = f.bind(); f()",
		"var a = []; for (var i = 0; i < 1e4; i++) a = [a]; JSON.stringify(a)",
		"var a = []; for (var i = 0; i < 1e4; i++) a = [a]; String(a)",
		"JSON.parse('['.repeat(1e5))",
	}) {
		start(t)
		error := run(source)
		testing.expectf(t, strings.has_prefix(error, "RangeError") || strings.has_prefix(error, "SyntaxError"), "%s gave %s", source, error)
		still_works(t)
	}
}

@(test)
js_deep_source :: proc(t: ^testing.T) {
	for parts in ([][3]string {
		{"(", "1", ")"}, {"[", "", "]"}, {"{", "", "}"}, {"({a:", "1", "})"}, {"-", "1", ""}, {"a=>", "1", ""}, {"if(1)", ";", ""}, {"`${", "1", "}`"},
		{"function f(){", "", "}"}, {"[a=", "1", "]=[]"}, {"a?", "1", ":2"}, {"f(", "", ")"}, {"1**", "1", ""}, {"new ", "f", ""}, {"class A extends ", "f", "{}"},
		{"a:", ";", ""}, {"", "a", ".b"}, {"", "1", "+1"}, {"", "a", "()"}, {"", "a", "?.b"}, {"(", "1", ""}, {"for(;;)", "break", ""}, {"try{", "", "}catch{}"}, {"{for(", "", ""},
		{"function*f(){yield ", "", "}"}, {"(function*(){yield yield* yield ", "1", "})"},
		{"async function f(){await ", "", "}"}, {"async()=>", "1", ""}, {"async(", "", ")"}, {"async(a=", "1", ")=>1"},
	}) {
		for count in ([]int{20, 50_000}) {
			start(t)
			vm.fuel = 100_000
			source := strings.concatenate({strings.repeat(parts[0], count, context.temp_allocator), parts[1], strings.repeat(parts[2], count, context.temp_allocator)}, context.temp_allocator)
			run(source)
			still_works(t)
		}
		free_all(context.temp_allocator)
	}
	// As deep as programs are written, it has to work.
	is(t, strings.concatenate({strings.repeat("(function () { return ", 40, context.temp_allocator), "7", strings.repeat(" })()", 40, context.temp_allocator)}, context.temp_allocator), "7")
}

@(test)
js_functions_later :: proc(t: ^testing.T) { // Each is compiled when it is called, from the source as it was.
	start(t)
	// What is around it is as it would have been.
	is(t, "function f(x) { (function () { x = 5 })(); var g = function () { x = 6 }; g(); return arguments[0] } f(1)", "6")
	is(t, "function f(x) { var g = () => { arguments[0] = 7 }; g(); return x } f(1)", "7")
	is(t, "function f(x) { function h() { return () => { x++ } } h()(); return arguments[0] } f(1)", "2")
	is(t, "var q = function q() { q = 1; return typeof q }; q()", "function")
	is(t, "var e; var q = function q() { 'use strict'; q = 1 }; try { q() } catch (x) { e = x.name } e", "TypeError")
	is(t, "class A { #v = 1; get() { return () => this.#v } } class B extends A { constructor() { var f = () => { super() }; f(); this.m = () => super.get()() } } new B().m()", "1")
	is(t, "function N() { this.f = () => new.target === N } new N().f()", "true")
	is(t, "function f() { return z } var e; try { f() } catch (x) { e = x.name } let z = 3; e + f()", "ReferenceError3")
	is(t, "var f = []; for (let i = 0; i < 3; i++) f.push(() => i); f.map(g => g()).join()", "0,1,2")
	is(t, "function f(a, b = () => a) { var a = 2; return b() } f(1)", "1")
	is(t, "function* g(a) { yield a; yield* (() => [2, 3])() } [...g(1)].join()", "1,2,3")
	// What can be seen of it before
	is(t, "function f(a, b, c = 1) {} [f.length, f.name, String(f)].join()", "2,f,function f(a, b, c = 1) {}")
	is(t, "var f = async (  a ) =>\n a; f.length + String(f)", "1async (  a ) =>\n a")
	// Its mistakes are those of the script, which does nothing then.
	for source in ([]string{"let x; let x", "break", "return this.#a", "super()", "a => { let a }", "'use strict'; delete a", "for (const a;;);", "function g() { let y; var y }"}) {
		throws(t, fmt.tprintf("throw 1; function f() {{ %s }}", source), "SyntaxError")
	}
	// There may be no room for it then, or no stack, and later there is.
	is(t, "function late() { return 'it' } function deep() { try { deep() } catch (e) { try { late() } catch (e) {} } } deep(); late()", "it")
	still_works(t)
}

@(test)
js_constant_literals :: proc(t: ^testing.T) { // They are put together while they are read.
	is(t, "JSON.stringify([1, -2, 0.5, 'a', null, true, !0, !1, [], {}, [[1], {a: {b: [2, 3]}}], {a: 1, 'b c': 2, 3: 4, 1.5: 5, a: 6}])", `[1,-2,0.5,"a",null,true,true,false,[],{},[[1],{"a":{"b":[2,3]}}],{"3":4,"a":6,"b c":2,"1.5":5}]`)
	is(t, "var x = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, , void 0, -0]; [x.length, 13 in x, 14 in x, 1 / x[15]].join()", "16,false,true,-Infinity")
	// Each time they are new ones, with what comes in between in its place.
	is(t, "function f(x) { return {a: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12], b: x, c: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, x, 13], get d() { return 1 }, e: 2} } var y = f(1); y.a[0] = 9; y.c.push(3); JSON.stringify(f(2)) + (f().a !== f().a)", `{"a":[1,2,3,4,5,6,7,8,9,10,11,12],"b":2,"c":[1,2,3,4,5,6,7,8,9,10,11,12,2,13],"d":1,"e":2}true`)
	is(t, "var o = {a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, __proto__: null, h: 8}; Object.getPrototypeOf(o) === null && Object.keys(o).join()", "a,b,c,d,e,f,g,h")
	is(t, "Object.prototype.__defineSetter__ && 0; Object.defineProperty(Object.prototype, 'a', {set() { throw 1 }}); ({a: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]}).a.length", "12")
	// A pattern can have empty ones, but no constants.
	is(t, "[[], [], [], [], [], [], [], [], {}, {}, {}, {}, [[]]] = [[], [], [], [], [], [], [], [], 1, 1, 1, 1, [[]]]; 7", "7")
	throws(t, "[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14] = []", "SyntaxError")
	throws(t, "({a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: [7, 8, 9]}) => 1", "SyntaxError")
	// Many, and deep
	for part in ([][2]string{{"[1,", "]"}, {"{a:1,b:", "}"}, {"[", ",2]"}, {"[[],", "]"}}) {
		for count in ([]int{30, 20_000}) {
			start(t)
			result := run(strings.concatenate({"var x = ", strings.repeat(part[0], count, context.temp_allocator), "0", strings.repeat(part[1], count, context.temp_allocator), "; 5"}, context.temp_allocator))
			testing.expect(t, result == "5" || count > 30)
			still_works(t)
		}
		free_all(context.temp_allocator)
	}
	is(t, strings.concatenate({"var x = [", strings.repeat("{a: 1, b: [2, 'c']}, ", 3000, context.temp_allocator), "]; x.length + x[2999].b[1] + x[1500].a"}, context.temp_allocator), "3000c1")
}

@(test)
js_deep_patterns :: proc(t: ^testing.T) { // of regular expressions
	start(t)
	run(`new RegExp("(".repeat(1e5) + ")".repeat(1e5))`)
	still_works(t)
	run(`/(?:a|b)*c/.test("ab".repeat(1e5))`)
	still_works(t)
}

@(test)
js_memory_runs_out :: proc(t: ^testing.T) {
	for source in ([]string {
		"var a = []; for (;;) a.push({a})",
		"var s = 'x'; for (;;) s += s",
		"var o = {}; for (var i = 0;; i++) o['k' + i] = i",
		"var m = new Map; for (var i = 0;; i++) m.set(i, i)",
		"var a = []; for (;;) a.push('x'.padEnd(a.length))",
		"'x'.repeat(2 ** 30)",
		"new Array(1e9).fill(0)",
		"var f; for (;;) f = (g => () => g)(f)",
		"var a = [1]; for (;;) a = a.concat(a)",
		"var s = 'a,'; for (;;) { s += s; s.split(',') }",
		"JSON.stringify(new Array(1e8))",
		"Array.from({length: 1e9})",
	}) {
		start(t, 1 << 20)
		error := run(source)
		// 2 ** 30 is more than a string can have, which a script may catch.
		testing.expectf(t, error == "Out_Of_Memory" || strings.has_prefix(error, "RangeError"), "%s gave %s", source, error)
		// It has what the script keeps in variables, so there may be no room for more, but it must be safe to try.
		js.vm_gc(&vm)
		run("a = s = o = m = f = null")
		js.vm_gc(&vm)
		run("[1, 2].map(x => x * 2).join()")
	}
}

@(test)
js_any_memory :: proc(t: ^testing.T) { // It can be full at any step.
	SOURCE := "class A { constructor(a) { this.a = a } get b() { return `${this.a}!` } } var keep = [], m = new Map; for (let i = 0; i < 300; i++) { keep.push(new A(i), () => i, 'k' + i); Promise.resolve(i).then(() => i).then(keep[i]); m.set('m' + i, {...keep[i], x: /(\\d+)/.exec('a' + i)}) } JSON.stringify(keep).length + m.size + keep.map(x => x.b || x).join().length"
	full := 0
	for bytes := js.MEMORY_BYTES_LEAST; bytes < js.MEMORY_BYTES_LEAST + 280_000; bytes += 1999 {
		start(t, bytes)
		result := run(SOURCE)
		full += int(result == "Out_Of_Memory")
		if result != "Out_Of_Memory" {
			testing.expect_value(t, result, SOURCE_RESULT)
		}
		js.vm_drain_microtasks(&vm)
		// Only a host can still do this, as a script needs memory for it.
		for name in ([]string{"keep", "m"}) {
			js.vm_set_prop(&vm, js.vm_global(&vm), name, js.NULL)
		}
		js.vm_gc(&vm)
		if vm.jobs.count == 0 { // or those that are left have it
			still_works(t)
		} else {
			run("1 + 1")
		}
	}
	testing.expect(t, full > 0)
	SOURCE_RESULT :: "11860" // as V8 has it
}

@(test)
js_memory_too_small :: proc(t: ^testing.T) {
	testing.expect(t, !js.vm_init(&vm, memory[:js.MEMORY_BYTES_LEAST - 1]))
	testing.expect(t, !js.vm_init(&vm, nil))
}

@(test)
js_collects :: proc(t: ^testing.T) { // hundreds of times what fits
	start(t, js.MEMORY_BYTES_LEAST)
	testing.expect_value(t, run("var last; for (var i = 0; i < 20000; i++) { var o = {i, s: 'n' + i, f: () => i, a: [i, [i]]}; o.self = o; last = o } last.s + last.self.a[1][0] + last.f()"), "n199991999920000")
	testing.expect(t, vm.collections > 10)
	js.vm_gc(&vm)
	used := vm.used
	run("for (var i = 0; i < 20000; i++) last = {i, s: 'n' + i, f: () => i, a: [i, [i]]}")
	js.vm_gc(&vm)
	testing.expectf(t, vm.used < used + 100, "%d grew to %d", used, vm.used)
}

@(test)
js_collects_keep :: proc(t: ^testing.T) { // What is only reached in odd ways stays.
	start(t, js.MEMORY_BYTES_LEAST)
	run("function junk() { for (var i = 0; i < 3000; i++) ({a: [i], s: 'q' + i}) }")
	testing.expect_value(t, run("var f = (() => { var x = {v: 1}; return () => x.v })(); var b = ((...a) => a.join()).bind(null, 'b' + 1); var m = new Map([[{}, 'm' + 1]]); var s = Symbol('s' + 1), o = {[s]: 'y' + 1, get g() { return 'g' + 1 }}; junk(); [f(), b('c'), [...m.values()][0], o[s], s.description, o.g].join()"), "1,b1,c,m1,y1,s1,g1")
	testing.expect_value(t, run("[3, 1, 2].map(x => { junk(); return 'v' + x }).sort((a, b) => { junk(); return a < b ? -1 : 1 }).join()"), "v1,v2,v3")
	testing.expect_value(t, run("var got = ''; Promise.resolve('p' + 1).then(v => { junk(); got = v + JSON.stringify({a: {toJSON() { junk(); return 'j' + 1 }}}) }); junk(); 'abc'.replace(/./g, c => { junk(); return c + 1 })"), "a1b1c1")
	testing.expect_value(t, js.vm_drain_microtasks(&vm), js.Error.None)
	testing.expect_value(t, run("got"), `p1{"a":"j1"}`)
}

@(private="file")
PROGRAM :: `
class Queue extends Array { #top = 0; constructor(...a) { super(); this.push(...a) } get first() { return this[this.#top] } }
const words = "the quick brown fox jumps over the lazy dog the end".split(/\s+/), counts = new Map();
for (const word of words) counts.set(word, (counts.get(word) ?? 0) + 1);
let {a, b: [c, ...d], ...rest} = {a: 1, b: [2, 3, 4], e: 5, f: {g: 6}};
function fib(n) { return n < 2 ? n : fib(n - 1) + fib(n - 2) }
function* walk(n) { if (!n) return; try { yield* walk(n - 1); yield n } finally { walked ??= yield; walked += n } }
var walked = 0, walking = walk(3); for (const x of walk(4)) if (x == 2) break;
walking.next(); walking.return(7);
outer: for (let i = 0; i < 5; i++) { for (let j = 0; j < 5; j++) { if (j == 3) continue outer; if (i == 3) break outer } }
var made = (x => { switch (x) { case 1: return "one"; default: return ` + "`${x} many ${fib(8)}`" + ` } })(d.length);
try { null.x } catch ({name}) { made += name } finally { made += rest?.f?.g }
Promise.all([1, 2]).then(v => { made += v });
var waits = async ({n}, ...rest) => { try { for (const x of walk(n)) made += await x; await Promise.reject(rest) } catch (e) { return await e } finally { await null } };
waits({n: 3}, 5).then(v => { made += v });
async function* flows(from) { try { for await (const x of from) yield x } finally { made += await 1 } }
flows(flows([1, Promise.resolve(2)])).next().then(({value}) => { made += value });
var q = new Queue(3, 1, 2); q.sort((x, y) => x - y);
var sorted = [...counts].sort(([x, m], [y, n]) => n - m || (x < y ? -1 : 1)).map(([w, n]) => w + n);
JSON.stringify({sorted, c, d, q: q.first, u: new URL("../x?y#z", "http://a/b/c/").href, r: made.replace(/(\d+)/g, "<$1>")})
`

@(test)
js_program :: proc(t: ^testing.T) {
	is(t, PROGRAM, `{"sorted":["the3","brown1","dog1","end1","fox1","jumps1","lazy1","over1","quick1"],"c":2,"d":[3,4],"q":1,"u":"http://a/b/x?y#z","r":"<2> many <21>TypeError<6>"}`)
}

@(test)
js_damaged_source :: proc(t: ^testing.T) { // Whatever the text is, it ends, and the next one works.
	d: Dice
	PIECES := []string{"(", ")", "[", "]", "{", "}", "=>", "...", "`", "${", "/", "'", "\"", "\\", "class ", "super", "return ", "let ", "function ", "?.", "\xff", "\x00", "for(", "try{", "}finally{", "function*", "yield ", "yield*", "async ", "await ", "async function*", "for await(", "new ", "=", ","}
	for _ in 0 ..< 1500 {
		source := make([dynamic]u8, context.temp_allocator)
		append(&source, PROGRAM)
		for _ in 0 ..< 1 + roll(&d, 4) {
			at := roll(&d, len(source))
			switch roll(&d, 4) {
			case 0: damage(&d, source[:])
			case 1: remove_range(&source, at, min(at + roll(&d, 40), len(source)))
			case 2: inject_at(&source, at, PIECES[roll(&d, len(PIECES))])
			case 3: resize(&source, max(at, 1))
			}
		}
		start(t, js.MEMORY_BYTES_LEAST + roll(&d, 200_000))
		vm.fuel = i64(roll(&d, 100_000))
		run(string(source[:]))
		vm.fuel = 10_000
		js.vm_drain_microtasks(&vm)
		js.vm_gc(&vm)
		vm.fuel = 10_000
		run("1 + 1")
		free_all(context.temp_allocator)
	}
}

@(test)
js_random_source :: proc(t: ^testing.T) {
	d: Dice
	characters := " (){}[]=>+-*/.,;:?`$'\"\\ab01\n"
	for _ in 0 ..< 1000 {
		bytes := roll_bytes(&d, 1 + roll(&d, 200))
		if roll(&d, 2) == 0 {
			for &b in bytes {
				b = characters[roll(&d, len(characters))]
			}
		}
		start(t, js.MEMORY_BYTES_LEAST)
		vm.fuel = 10_000
		run(string(bytes))
		free_all(context.temp_allocator)
	}
}