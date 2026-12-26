package tests

import "base:runtime"
import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"
import "lib:js"

// Values that go from one VM to another as bytes: pack.odin

@(private="file")
vms: [2]js.VM
@(private="file")
memories: [2][4 << 20]u8
@(private="file")
bytes: [1 << 20]u8
@(private="file")
packed: []u8
@(private="file")
printed: strings.Builder

@(private="file")
send :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	size := js.pack(vm, js.arg(args, 0), nil) or_return
	count := js.pack(vm, js.arg(args, 0), bytes[:]) or_return
	packed = bytes[:count] if count == size else nil
	return js.UNDEFINED, true
}

@(private="file")
receive :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	return js.unpack(vm, packed)
}

@(private="file")
start :: proc(t: ^testing.T) {
	for &vm, i in vms {
		testing.expect(t, js.vm_init(&vm, memories[i][:], 1))
		vm.console = proc "contextless" (user_ptr: rawptr, level: js.Console_Level, text: string) {
			context = runtime.default_context()
			fmt.sbprintf(&printed, "%s;", text)
		}
		js.vm_define_native(&vm, js.as_object(js.vm_global(&vm)), "send", send)
		js.vm_define_native(&vm, js.as_object(js.vm_global(&vm)), "receive", receive)
		run(i, "var log = (...a) => console.log(a.join(' ')), fails = f => { try { f(); return 'nothing' } catch (e) { return e.name } }")
	}
}

@(private="file")
run :: proc(which: int, source: string) -> string {
	strings.builder_reset(&printed)
	if _, error := js.vm_eval(&vms[which], source); error != .None {
		fmt.sbprint(&printed, js.vm_error_text(&vms[which], make([]u8, 256, context.temp_allocator)))
	}
	return strings.clone(strings.to_string(printed), context.temp_allocator)
}

// What the second one says of `v` when the first one has sent `value`
@(private="file")
CASES := [?][3]string {
	{"[undefined, null, false, true, 0, -0, 1.5, NaN, -Infinity, 1e300]", "log(v.map(x => Object.is(x, -0) ? '-0' : String(x)))", "undefined,null,false,true,0,-0,1.5,NaN,-Infinity,1e+300;"},
	{"['', 'abc', 'grüße \\ud800 😀', 12345678901234567890n, -5n, 0n]", "log(v.join('|'), v[2] === 'grüße \\ud800 😀', v[3] === 12345678901234567890n, typeof v[4])", "|abc|grüße � 😀|12345678901234567890|-5|0 true true bigint;"},
	// Parts of a text with other letters, which are kept with two bytes for each letter
	{"['grüße.txt'.slice(4), 'ü12'.slice(1), {['ü12'.slice(1)]: 'x', ['üab'.slice(1)]: 'y'}, 'a longer text and ü'.slice(0, 18)]", "log(v[0] === 'e.txt', v[1] === '12', v[2][12], v[2][v[1]], v[2][v[1]], v[2].ab, v[3] === 'a longer text and ')", "true true x x x y true;"},
	{"(() => { var o = {a: 1, 'b c': {d: [1, 2]}, 7: 'x', __proto__: {no: 1}}; o.self = o; o.again = o['b c']; return o })()",
		"log(Object.keys(v), v.self === v, v.again === v['b c'], v['b c'].d, v[7], v.no)", "7,a,b c,self,again true true 1,2 x ;"},
	{"(() => { var a = [1, , 3]; a.length = 9; a[5] = 'five'; a.named = true; return a })()", "log(v.length, 1 in v, v[2], v[5], 6 in v, v.named, Array.isArray(v), v instanceof Array)", "9 false 3 five false true true true;"},
	{"(() => { var a = []; a[4000000000] = 1; return a })()", "log(v.length, v[4000000000], Object.keys(v))", "4000000001 1 4000000000;"},
	{"new Map([[{k: 1}, new Set([1, 'two', NaN])], ['s', 2]])", "var [k] = v.keys(); log(v.size, k.k, [...v.get(k)], v.get('s'), v instanceof Map)", "2 1 1,two,NaN 2 true;"},
	{"[new Date(86400000), new Date(NaN), Object('s'), Object(5), Object(false), Object(3n)]", "log(v[0].toISOString(), isNaN(v[1]), ...v.slice(2).map(x => typeof x + x.valueOf()), v[0] instanceof Date)", "1970-01-02T00:00:00.000Z true objects object5 objectfalse object3 true;"},
	{"/a(?<n>b+)\\/ü/giu", "log(v.source, v.flags, v.exec('xABB/Ü').groups.n, v instanceof RegExp)", "a(?<n>b+)\\/ü giu BB true;"},
	{"(() => { var e = new TypeError('bad', {cause: {why: 1}}); e.more = 1; return e })()", "log(v instanceof TypeError, v.name, v.message, v.cause.why, v.more, Object.keys(v).length, typeof v.stack)", "true TypeError bad 1  0 string;"},
	{"(() => { var b = new Uint8Array([1, 2, 3, 4, 5, 6, 7, 8]).buffer; return [b, new Uint16Array(b, 2, 2), new DataView(b, 1), new Float64Array(b), new BigInt64Array(1), new Uint8Array(new ArrayBuffer(2, {maxByteLength: 9}))] })()",
		"log(new Uint8Array(v[0]), v[1].buffer === v[0], v[1], v[2].byteLength, v[2].getUint8(0), v[3].length, v[4]); v[5].buffer.resize(5); log(v[5].length)", "1,2,3,4,5,6,7,8 true 1027,1541 7 2 1 0;5;"},
	{"(() => { var deep = []; for (var i = 0; i < 5000; i++) deep = [deep]; return deep })()", "var n = 0; while (v.length) { v = v[0]; n++ } log(n)", "5000;"},
}

@(test)
js_values_go_as_bytes :: proc(t: ^testing.T) {
	start(t)
	for c in CASES {
		sent := run(0, fmt.tprintf("send(%s)", c[0]))
		testing.expectf(t, sent == "", "%s: %s", c[0], sent)
		told := run(1, fmt.tprintf("var v = receive(); %s", c[1]))
		testing.expectf(t, told == c[2], "%s\n  gave %q\n  not  %q", c[0], told, c[2])
	}
	for source in ([?]string{"() => 1", "Symbol()", "new WeakMap", "[class {}]"}) {
		testing.expect_value(t, run(0, fmt.tprintf("log(fails(() => send(%s)))", source)), "DataCloneError;")
	}
	free_all(context.temp_allocator)
}

// Bytes that are no value, as from a file that is damaged, are refused or give some other value.
@(test)
js_survives_damaged_bytes :: proc(t: ^testing.T) {
	start(t)
	for c in CASES[:len(CASES) - 1] {
		run(0, fmt.tprintf("send(%s)", c[0]))
		whole := strings.clone(string(packed), context.temp_allocator)
		for count in 0 ..< len(whole) {
			packed = bytes[:count]
			testing.expect_value(t, run(1, "log(fails(receive))"), "DataCloneError;")
		}
		for _ in 0 ..< 3000 {
			copy(bytes[:], whole)
			packed = bytes[:len(whole)]
			for _ in 0 ..= rand.int_max(3) {
				at := rand.int_max(len(whole))
				packed[at] = u8(rand.uint32()) if rand.int_max(2) == 0 else packed[at] ~ (1 << uint(rand.int_max(8)))
			}
			run(1, "var look = (v, n) => { if (v && typeof v == 'object' && n) for (var k of Object.keys(v).slice(0, 9)) look(v[k], n - 1); String(typeof v) }; try { look(receive(), 4) } catch (e) {}")
			if rand.int_max(20) == 0 {
				js.vm_gc(&vms[1])
			}
		}
	}
	testing.expect_value(t, run(1, "log(1 + 1)"), "2;")
	free_all(context.temp_allocator)
}