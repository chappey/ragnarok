package tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:js"

// What lib:js does with whole texts by the tables of Unicode, against what V8 gives for the same script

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
	testing.expect(t, js.vm_init(&vm, memory[:], 1), loc = loc)
	printed = strings.builder_make(context.temp_allocator)
	vm.console = print
	_, error := js.vm_eval(&vm, source)
	if error != .None {
		text := js.vm_error_text(&vm, make([]u8, 256, context.temp_allocator))
		fmt.sbprint(&printed, text if error == .Thrown else fmt.tprint(error))
	}
	result := strings.to_string(printed)
	testing.expectf(t, result == expected, "%s\n  gave %q\n  not  %q", source, result, expected, loc = loc)
}

@(test)
js_unicode_normalize :: proc(t: ^testing.T) {
	SHOW :: "var show = t => ['NFC', 'NFD', 'NFKC', 'NFKD'].map(f => escape(t.normalize(f))).join(' '); "
	prints(t, SHOW + "console.log(show('\\u00e9')); console.log(show('e\\u0301')); console.log(show('\\ufb01\\u2126')); console.log(show('\\u1e9b\\u0323'))",
		"%E9 e%u0301 %E9 e%u0301;%E9 e%u0301 %E9 e%u0301;%uFB01%u03A9 %uFB01%u03A9 fi%u03A9 fi%u03A9;%u1E9B%u0323 %u017F%u0323%u0307 %u1E69 s%u0323%u0307;")
	// Marks in another order, a mark that is in the way of another, what is never put together, Hangul, and lone surrogates
	prints(t, SHOW + "console.log(show('a\\u0301\\u0323')); console.log(show('a\\u0305\\u0301')); console.log(show('\\u0958')); console.log(show('\\u1112\\u1161\\u11ab\\uac00\\u11a8')); console.log(show('\\ud800\\u0301\\udc00'))",
		"%u1EA1%u0301 a%u0323%u0301 %u1EA1%u0301 a%u0323%u0301;a%u0305%u0301 a%u0305%u0301 a%u0305%u0301 a%u0305%u0301;%u0915%u093C %u0915%u093C %u0915%u093C %u0915%u093C;%uD55C%uAC01 %u1112%u1161%u11AB%u1100%u1161%u11A8 %uD55C%uAC01 %u1112%u1161%u11AB%u1100%u1161%u11A8;%uD800%u0301%uDC00 %uD800%u0301%uDC00 %uD800%u0301%uDC00 %uD800%u0301%uDC00;")
	prints(t, "var e = f => { try { return f() } catch (e) { return e.name } }; console.log(e(() => 'a'.normalize('nfc')), e(() => 'a'.normalize('NFKDX')), e(() => ''.normalize.call(null)), 'a'.normalize(undefined), ''.normalize.length, 'e\\u0301'.localeCompare('\\u00e9'), '\\ufdfa'.normalize('NFKC').length)",
		"RangeError RangeError TypeError a 0 0 18;")
}

@(test)
js_unicode_longer_case :: proc(t: ^testing.T) {
	prints(t, "console.log(escape('\\u00df\\ufb03\\u0390\\u1f80'.toUpperCase()), escape('\\u0130I'.toLowerCase()), escape('\\u1f88'.toLowerCase()))", "SSFFI%u0399%u0308%u0301%u1F08%u0399 i%u0307i %u1F80;")
	// The sigma at the end of a word, also behind marks and before what is no letter
	prints(t, "console.log(['A\\u03a3', '\\u03a3', 'A\\u03a3B', 'A.\\u03a3', 'A\\u03a3.B', 'A\\u03a3 B', 'A\\u00ad\\u03a3', '\\u0345\\u03a3', '\\ud835\\udca2\\u03a3', '1\\u03a3'].map(t => t.toLowerCase().includes('\\u03c2')).join())", "true,false,false,true,false,true,true,false,true,false;")
}

// Marks that all have to change places cost what they take.
@(test)
js_unicode_limits :: proc(t: ^testing.T) {
	prints(t, "var t = 'a' + '\\u0301'.repeat(150000) + '\\u0323'.repeat(150000); t.normalize()", "Timeout")
	prints(t, "var t = '\\ufdfa'.repeat(400000); t.normalize('NFKD')", "Out_Of_Memory")
	prints(t, "console.log(('a' + '\\u0301'.repeat(300) + '\\u0323'.repeat(300)).normalize('NFD').indexOf('\\u0301'), ('\\u03a3' + '\\''.repeat(9)).repeat(500).toLowerCase().length)", "301 5000;")
}
