package conform_js

import "base:runtime"
import "core:bufio"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import "lib:js"

/*
Runs tests of test262 in lib:js, for `meta -- conform js`. The argument is the folder of the suite. Each line of the input is
a path within its test/, and the output has these lines for it:

	run <mode>             before each run, so that whoever waits knows which one crashed or hangs
	pass
	fail <mode>: <why>
	timeout <mode>
	skip <features>        that the engine does not have, separated by commas

What to do with a test is in the suite itself: INTERPRETING.md of https://github.com/tc39/test262. Anything that is no such
line comes from the runtime of Odin, as it ends the program for an index out of range.
*/

MEMORY_BYTES :: 64 << 20 // our choice: no test that an engine can pass needs more than a page would get
FUEL         :: 2 * js.FUEL // our choice: ends an endless loop after a few seconds, at the same step each time

Mode :: enum u8 {
	Sloppy,
	Strict,
	Raw,
	Module,
}

@(rodata)
MODE_NAMES := [Mode]string {
	.Sloppy = "sloppy",
	.Strict = "strict",
	.Raw    = "raw",
	.Module = "module",
}

Phase :: enum u8 {
	None, // the test is to end without an error
	Parse,
	Resolution,
	Runtime,
}

// What the comment at the start of a test says about it
Test :: struct {
	path:     string,
	source:   string,
	features: []string,
	includes: []string,
	flags:    []string,
	phase:    Phase, // of the error that is expected
	type:     string, // the name of its constructor
}

// What a run gives to print()
Printed :: enum u8 {
	Nothing,
	Complete,
	Failure,
}

g_vm: js.VM
g_memory: []u8
g_suite: string
g_printed: Printed
g_print_buffer: [512]u8
g_print_text: string // of a failure
g_harness: map[string]string // files that were read before
g_supported: map[string]bool // features that were looked for before

main :: proc() {
	if len(os.args) != 2 {
		fmt.eprintln("Started by 'odin run meta -- conform js'. It needs the folder of the suite.")
		os.exit(2)
	}
	crash_quietly()
	g_suite = os.args[1]
	memory, memory_err := virtual.reserve_and_commit(MEMORY_BYTES)
	if memory_err != nil {
		fmt.eprintln("No memory for a VM")
		os.exit(2)
	}
	g_memory = memory

	input: bufio.Reader
	bufio.reader_init(&input, os.to_reader(os.stdin))
	for {
		line, err := bufio.reader_read_string(&input, '\n', context.temp_allocator)
		if err != nil {
			return
		}
		fmt.println(test_run(strings.trim_space(line)))
		free_all(context.temp_allocator)
	}
}

// The last line that belongs to a test
test_run :: proc(path: string) -> string {
	data, err := os.read_entire_file(fmt.tprintf("%s/test/%s", g_suite, path), context.temp_allocator)
	if err != nil {
		return fmt.tprintf("fail none: cannot read it: %v", err)
	}
	test, ok := test_parse(string(data))
	if !ok {
		return "fail none: its comment makes no sense"
	}
	test.path = path
	if missing := features_missing(path, test); len(missing) > 0 {
		return fmt.tprintf("skip %s", strings.join(missing, ",", context.temp_allocator))
	}
	modes: bit_set[Mode]
	switch {
	case has(test, "raw"):        modes = {.Raw}
	case has(test, "module"):     modes = {.Module}
	case has(test, "onlyStrict"): modes = {.Strict}
	case has(test, "noStrict"):   modes = {.Sloppy}
	case:                         modes = {.Sloppy, .Strict}
	}
	for mode in modes {
		fmt.printfln("run %s", MODE_NAMES[mode])
		why, timed_out := mode_run(test, mode)
		switch {
		case timed_out: return fmt.tprintf("timeout %s", MODE_NAMES[mode])
		case why != "": return fmt.tprintf("fail %s: %s", MODE_NAMES[mode], one_line(why))
		}
	}
	return "pass"
}

has :: proc(test: Test, flag: string) -> bool {
	return slice.contains(test.flags, flag)
}

one_line :: proc(text: string) -> string {
	MOST :: 240 // our choice
	line := make([]u8, min(len(text), MOST), context.temp_allocator)
	for &c, i in line {
		c = text[i] if text[i] >= ' ' else ' '
	}
	return string(line)
}

// -- Metadata --

/*
Reads the YAML between the marks, as far as the suite uses it. A key that counts is at the start of a line, and a list is
[a, b], over several lines at times, or one `- a` on each line.
*/
test_parse :: proc(source: string) -> (test: Test, ok: bool) {
	test.source = source
	begin := strings.index(source, "/*---")
	(begin >= 0) or_return
	length := strings.index(source[begin:], "---*/")
	(length >= 0) or_return
	text, _ := strings.replace_all(source[begin + len("/*---"):begin + length], "\r\n", "\n", context.temp_allocator)
	text, _ = strings.replace_all(text, "\r", "\n", context.temp_allocator)
	lines := strings.split_lines(text, context.temp_allocator)
	for i := 0; i < len(lines); i += 1 {
		key, _, value := strings.partition(comment_cut(lines[i]), ":")
		value = strings.trim_space(value)
		switch key {
		case "features", "includes", "flags":
			list := list_parse(lines, &i, value) or_return
			switch key {
			case "features": test.features = list
			case "includes": test.includes = list
			case "flags":    test.flags = list
			}
		case "negative":
			for i + 1 < len(lines) && (strings.has_prefix(lines[i + 1], " ") || strings.trim_space(lines[i + 1]) == "") {
				i += 1
				name, _, detail := strings.partition(strings.trim_space(comment_cut(lines[i])), ":")
				detail = strings.trim_space(detail)
				switch name {
				case "phase":
					switch detail {
					case "parse":      test.phase = .Parse
					case "resolution": test.phase = .Resolution
					case "runtime":    test.phase = .Runtime
					case:              return
					}
				case "type":
					test.type = detail
				}
			}
			(test.phase != .None && test.type != "") or_return
		}
	}
	return test, true
}

comment_cut :: proc(line: string) -> string {
	at := strings.index(line, " #")
	return line if at < 0 else line[:at]
}

// `at` is the line of the key, and then the last one of the list.
list_parse :: proc(lines: []string, at: ^int, value: string) -> (list: []string, ok: bool) {
	items := make([dynamic]string, context.temp_allocator)
	if strings.has_prefix(value, "[") {
		text := value
		for !strings.contains(text, "]") {
			at^ += 1
			(at^ < len(lines)) or_return
			text = strings.concatenate({text, " ", comment_cut(lines[at^])}, context.temp_allocator)
		}
		text = text[1:strings.index_byte(text, ']')]
		for item in strings.split_iterator(&text, ",") {
			if name := strings.trim_space(item); name != "" {
				append(&items, name)
			}
		}
		return items[:], true
	}
	(value == "") or_return
	for at^ + 1 < len(lines) {
		item := strings.trim_space(comment_cut(lines[at^ + 1]))
		if item != "" {
			strings.has_prefix(item, "- ") or_break
			append(&items, strings.trim_space(item[2:]))
		}
		at^ += 1
	}
	return items[:], true
}

// -- Features --

Probe :: struct {
	feature: string,
	source:  string, // gives true if the engine has it. Without one, it never has
}

/*
How to see whether the engine has a feature of features.txt in the suite, so that nobody has to keep a list of what it has:
once it learns something, the tests for that run. One that is in neither this list nor covered by `probe_source` counts as
there, and what fails then is a failure.

A test is not run without all its features, as many of them pass for the wrong reason: a parser that does not know a class
field gives the SyntaxError that thousands of tests for wrong class fields expect.
*/
PROBES :: []Probe {
	// The host has no second realm, no agents and nothing like document.all.
	{"cross-realm", ""}, {"IsHTMLDDA", ""}, {"agents", ""},
	{"CanBlockIsTrue", "typeof Atomics == 'object'"},
	// Modules
	{"import-attributes", ""}, {"json-modules", ""}, {"source-phase-imports-module-source", ""},
	{"dynamic-import", "() => import(''); true"},
	{"source-phase-imports", "() => import.source(''); true"},
	{"import-defer", "() => import.defer(''); true"},
	{"import-text", ""}, {"import-bytes", ""}, {"export-defer", ""},
	// Syntax
	{"async-functions", "async function f() { await 1 } true"},
	{"async-iteration", "async function* f() { for await (var x of []); } true"},
	{"class-fields-private", "(class { #a = 1 }); true"},
	{"class-fields-private-in", "(class { #a = 1; static b(x) { return #a in x } }); true"},
	{"class-fields-public", "(class { a = 1 }); true"},
	{"class-methods-private", "(class { #a() {} }); true"},
	{"class-static-block", "(class { static { } }); true"},
	{"class-static-fields-private", "(class { static #a = 1 }); true"},
	{"class-static-fields-public", "(class { static a = 1 }); true"},
	{"class-static-methods-private", "(class { static #a() {} }); true"},
	{"decorators", "(@(x => x) class { }); true"},
	{"explicit-resource-management", "{ using x = null } typeof DisposableStack == 'function'"},
	{"generators", "function* f() { yield 1 } true"},
	{"hashbang", "#!x\ntrue"},
	{"numeric-separator-literal", "1_0 == 10"},
	{"nonextensible-applies-to-private", "(class { #a = 1 }); true"},
	// Regular expressions
	{"regexp-buffer-boundaries", `/\Aa\z/u.test("a")`},
	{"regexp-dotall", `/./s.test("\n")`},
	{"regexp-duplicate-named-groups", "/(?<a>x)|(?<a>y)/.test('y')"},
	{"regexp-lookbehind", "/(?<=a)b/.test('ab')"},
	{"regexp-match-indices", "/a/d.exec('a').indices[0][1] == 1"},
	{"regexp-modifiers", "/(?i:a)/.test('A')"},
	{"regexp-named-groups", "/(?<a>x)/.exec('x').groups.a == 'x'"},
	{"regexp-unicode-property-escapes", `/\p{Lu}/u.test("A")`},
	{"regexp-v-flag", "/[a--b]/v.test('a')"},
	{"legacy-regexp", "'$1' in RegExp"},
	// Libraries whose name in features.txt is not the one in the language
	{"TypedArray", "typeof Int8Array == 'function'"},
	{"TypedArray.prototype.at", "'at' in Int8Array.prototype"},
	{"align-detached-buffer-semantics-with-web-reality", "typeof Int8Array == 'function'"},
	{"array-find-from-last", "'findLast' in []"},
	{"array-grouping", "'groupBy' in Object"},
	{"arraybuffer-transfer", "'transfer' in ArrayBuffer.prototype"},
	{"await-dictionary", "'allKeyed' in Promise"},
	{"canonical-tz", "'DateTimeFormat' in Intl"},
	{"change-array-by-copy", "'toSorted' in []"},
	{"error-cause", "Error('', {cause: 1}).cause == 1"},
	{"error-stack-accessor", "'stack' in Error.prototype"},
	{"immutable-arraybuffer", "'transferToImmutable' in ArrayBuffer.prototype"},
	{"intl-normative-optional", "typeof Intl == 'object'"},
	{"iterator-chunking", "'chunks' in Iterator.prototype"},
	{"iterator-helpers", "typeof Iterator == 'function'"},
	{"iterator-includes", "'includes' in Iterator.prototype"},
	{"iterator-sequencing", "'concat' in Iterator"},
	{"joint-iteration", "'zip' in Iterator"},
	{"json-parse-with-source", "'rawJSON' in JSON"},
	{"promise-try", "'try' in Promise"},
	{"promise-with-resolvers", "'withResolvers' in Promise"},
	{"proxy-missing-checks", "typeof Proxy == 'function'"},
	{"resizable-arraybuffer", "'resize' in ArrayBuffer.prototype"},
	{"set-methods", "'union' in Set.prototype"},
	{"stable-typedarray-sort", "typeof Int8Array == 'function'"},
	{"symbols-as-weakmap-keys", "typeof WeakMap == 'function'"},
	{"uint8array-base64", "'fromBase64' in Uint8Array"},
	{"upsert", "'getOrInsert' in Map.prototype"},
}

features_missing :: proc(path: string, test: Test) -> []string {
	missing := make([dynamic]string, context.temp_allocator)
	for name in test.features {
		if !supported(name) {
			append(&missing, name)
		}
	}
	if has(test, "CanBlockIsTrue") && !supported("CanBlockIsTrue") {
		append(&missing, "CanBlockIsTrue")
	}
	// These start a second thread, and what they need of it has no name in features.txt.
	if strings.contains(test.source, "$262.agent.") && !supported("agents") {
		append(&missing, "agents")
	}
	// INTERPRETING.md, "Implementations without ECMA-402". lib:js gets its services in parts too, of which most files tell only
	// by their folder, and there are more for some methods that ECMA-262 has already.
	if strings.has_prefix(path, "intl402/") || strings.has_prefix(path, "staging/intl402/") {
		if !supported("Intl") {
			append(&missing, "Intl")
		}
		for name in ([]string{"Collator", "DateTimeFormat", "DisplayNames", "DurationFormat", "ListFormat", "Locale", "PluralRules", "RelativeTimeFormat", "Segmenter"}) {
			feature := fmt.tprintf("Intl.%s", name)
			folder := fmt.tprintf("/%s/", name)
			if (strings.contains(path, folder) || strings.contains(test.source, feature)) && !supported(feature) {
				append(&missing, feature)
			}
		}
		for name in ([]string{"Collator", "DateTimeFormat"}) { // testIntl.js goes through these and those that are there besides.
			feature := fmt.tprintf("Intl.%s", name)
			if strings.contains(test.source, "testWithIntlConstructors") && !supported(feature) {
				append(&missing, feature)
			}
		}
		if strings.contains(test.source, "supportedValuesOf") && !supported("Intl.supportedValuesOf") {
			append(&missing, "Intl.supportedValuesOf")
		}
		for part in ([][2]string{{"/Date/", "Intl.DateTimeFormat"}, {"/String/", "Intl.Collator"}, {"/Temporal/", "Intl.DateTimeFormat"}}) {
			if strings.contains(path, part[0]) && !supported(part[1]) && !slice.contains(missing[:], part[1]) {
				append(&missing, part[1])
			}
		}
	}
	return missing[:]
}

supported :: proc(feature: string) -> bool {
	if known, was_there := g_supported[feature]; was_there {
		return known
	}
	source, needed := probe_source(feature)
	there := !needed
	if needed && source != "" && vm_start() {
		result, error := js.vm_eval(&g_vm, source)
		there = error == .None && result == js.TRUE
	}
	g_supported[strings.clone(feature)] = there
	return there
}

// A name such as Array.prototype.at says itself where to look, up to a `-`, as in Intl.Locale-info.
probe_source :: proc(feature: string) -> (source: string, needed: bool) {
	probes := PROBES
	for probe in probes {
		if probe.feature == feature {
			return probe.source, true
		}
	}
	if feature == "" || feature[0] < 'A' || feature[0] > 'Z' {
		return "", false
	}
	path, _, _ := strings.partition(feature, "-")
	at := strings.last_index_byte(path, '.')
	if at < 0 {
		return fmt.tprintf("typeof %s != 'undefined'", path), true
	}
	return fmt.tprintf("'%s' in %s", path[at + 1:], path[:at]), true
}

// -- Runs --

// What a VM left behind is cleared, so that a run does not depend on those before it.
vm_start :: proc() -> bool {
	if g_vm.heap != nil {
		used := int(uintptr(g_vm.heap) - uintptr(raw_data(g_memory))) + js.vm_used(&g_vm)
		slice.zero(g_memory[:min(used, len(g_memory))])
	}
	js.vm_init(&g_vm, g_memory, 1) or_return
	g_vm.fuel, g_vm.can_evaluate = FUEL, true
	g_vm.on_import = import_asked
	g_loaded, g_asked = make([dynamic]Loaded, context.temp_allocator), make([dynamic]Asked, context.temp_allocator)
	return js.vm_define_shared_buffer(&g_vm)
}

// Why the test fails in this mode, or "" if it passes.
mode_run :: proc(test: Test, mode: Mode) -> (why: string, timed_out: bool) {
	if !vm_start() || !host_define() {
		return "no memory for a VM", false
	}
	if has(test, "CanBlockIsTrue") {
		g_vm.on_wait = wait
	}
	if mode != .Raw {
		names := make([dynamic]string, context.temp_allocator)
		append(&names, "assert.js", "sta.js")
		if has(test, "async") {
			append(&names, "doneprintHandle.js")
		}
		append(&names, ..test.includes)
		for name in names {
			source, ok := harness_read(name)
			if !ok {
				return fmt.tprintf("there is no harness/%s", name), false
			}
			if _, error := js.vm_eval(&g_vm, source); error != .None {
				return fmt.tprintf("%s: %s", name, error_text()), error == .Timeout
			}
		}
	}

	source := test.source
	if mode == .Strict {
		source = strings.concatenate({"\"use strict\";\n", source}, context.temp_allocator)
	}
	g_printed = .Nothing
	g_vm.frames[0] = {} // where the script itself goes, if it is right and so begins to run
	error: js.Error
	phase := Phase.Parse
	if mode == .Module {
		error, phase = module_run(test)
	} else {
		_, error = js.vm_eval(&g_vm, source, test.path)
		phase = .Runtime if g_vm.frames[0].function != nil else .Parse
		if error == .None && (has(test, "async") || test.phase == .None) {
			error = jobs_run()
		}
	}
	if error == .Timeout {
		return "", true
	}

	if test.phase != .None {
		if error == .None {
			return fmt.tprintf("no error, not a %s", test.type), false
		}
		text := error_text()
		type := "" if error != .Thrown else exception_type()
		if type != test.type {
			return fmt.tprintf("%s, not a %s", text, test.type), false
		}
		if phase != test.phase {
			return fmt.tprintf("%s, but in the phase %v", text, phase), false
		}
		return "", false
	}
	if error != .None {
		return error_text(), false
	}
	if has(test, "async") {
		switch g_printed {
		case .Nothing:  return "it never completes", false
		case .Failure:  return g_print_text, false
		case .Complete:
		}
	}
	return "", false
}

Loaded :: struct {
	path: string,
	id:   js.Module_Id,
}
g_loaded: [dynamic]Loaded // of the test that runs

// What `import()` has asked for
Asked :: struct {
	path:    string,
	promise: u32, // a slot of vm_retain
}
g_asked: [dynamic]Asked

path_from :: proc(from, specifier: string) -> string {
	folder, _ := os.split_path(from)
	path, _ := os.join_path({folder, specifier}, context.temp_allocator)
	path, _ = strings.replace_all(path, "\\", "/", context.temp_allocator)
	return path
}

import_asked :: proc "contextless" (vm: ^js.VM, user_ptr: rawptr, from: js.Value, _: u32, specifier, promise: js.Value) -> bool {
	context = runtime.default_context()
	buffers := make([]u8, 1024, context.temp_allocator)
	path := path_from(js.string_text(js.as_string(from), buffers[:512]), js.string_text(js.as_string(specifier), buffers[512:]))
	append(&g_asked, Asked{path, js.vm_retain(vm, promise)})
	return true
}

// Runs jobs and loads what they ask for, until there is no more of either.
jobs_run :: proc() -> js.Error {
	for {
		js.vm_drain_microtasks(&g_vm) or_return
		if len(g_asked) == 0 {
			return .None
		}
		asked := pop_front(&g_asked)
		promise := js.vm_retained(&g_vm, asked.promise)
		id, error := module_load(asked.path)
		#partial switch error {
		case .None:   error = js.vm_import_run(&g_vm, id, promise)
		case .Thrown:
			reason, _ := js.exception_take(&g_vm)
			error = js.vm_import_fail(&g_vm, promise, reason)
		}
		js.vm_release(&g_vm, asked.promise)
		if error != .None {
			return error
		}
	}
}

// Reads a module and all that it asks for, if they are not there yet: files, by their path from the one that does.
module_load :: proc(path: string, text := "") -> (id: js.Module_Id, error: js.Error) {
	find :: proc(path: string) -> js.Module_Id {
		for each in g_loaded {
			if each.path == path {
				return each.id
			}
		}
		return 0
	}
	if id = find(path); id != 0 {
		return
	}
	text := text
	if text == "" {
		data, err := os.read_entire_file(fmt.tprintf("%s/test/%s", g_suite, path), context.temp_allocator)
		if err != nil {
			js.throw_type(&g_vm, "There is no such file")
			return 0, .Thrown
		}
		text = string(data)
	}
	begin := len(g_loaded)
	id = js.vm_module_read(&g_vm, text, path) or_return
	append(&g_loaded, Loaded{path, id})
	for i := begin; i < len(g_loaded); i += 1 {
		from := g_loaded[i]
		for at in 0 ..< js.vm_module_request_count(&g_vm, from.id) {
			buffer: [512]u8
			request := js.vm_module_request(&g_vm, from.id, at)
			next := path_from(from.path, js.string_text(js.as_string(request.specifier), buffer[:]))
			other := find(next)
			if other == 0 {
				data, err := os.read_entire_file(fmt.tprintf("%s/test/%s", g_suite, next), context.temp_allocator)
				if err != nil {
					continue // which the engine notices
				}
				if other, error = js.vm_module_read(&g_vm, string(data), next); error != .None {
					resize(&g_loaded, begin) // so that they are not taken for good ones
					return 0, error
				}
				append(&g_loaded, Loaded{next, other})
			}
			js.vm_module_set_request(&g_vm, from.id, at, other)
		}
	}
	return
}

module_run :: proc(test: Test) -> (error: js.Error, phase: Phase) {
	first: js.Module_Id
	if first, error = js.vm_module_read(&g_vm, test.source, test.path); error != .None {
		return error, .Parse
	}
	js.vm_module_release(&g_vm, first)
	if first, error = module_load(test.path, test.source); error != .None {
		return error, .Resolution
	}
	promise: js.Value
	if promise, error = js.vm_module_run(&g_vm, first); error != .None {
		return error, .Runtime
	}
	js.vm_retain(&g_vm, promise)
	error = jobs_run()
	phase = .Runtime if g_vm.frames[0].function != nil else .Resolution
	if state, value := js.vm_promise_look(&g_vm, promise); state == .Rejected && error == .None {
		g_vm.error, g_vm.exception = .Thrown, value
		error = .Thrown
	} else if state == .Pending && error == .None && !has(test, "async") {
		js.throw_type(&g_vm, "the promise of the module stays as it is")
		error = .Thrown
	}
	return
}
harness_read :: proc(name: string) -> (source: string, ok: bool) {
	if source, ok = g_harness[name]; ok {
		return
	}
	data, err := os.read_entire_file(fmt.tprintf("%s/harness/%s", g_suite, name), context.allocator)
	if err != nil {
		return "", false
	}
	g_harness[strings.clone(name)] = string(data)
	return string(data), true
}

error_text :: proc() -> string {
	return js.vm_error_text(&g_vm, make([]u8, 512, context.temp_allocator))
}

// The name of the constructor of what was thrown. After error_text, which needs what this forgets.
exception_type :: proc() -> string {
	exception := g_vm.exception
	if !js.is_object(exception) {
		return ""
	}
	constructor, error := js.vm_get_prop(&g_vm, exception, "constructor")
	if error != .None || !js.is_object(constructor) {
		return ""
	}
	name: js.Value
	name, error = js.vm_get_prop(&g_vm, constructor, "name")
	if error != .None || !js.is_string(name) {
		return ""
	}
	return js.string_text(js.as_string(name), make([]u8, 128, context.temp_allocator))
}

// -- Host-defined functions --

wait :: proc "contextless" (user_ptr: rawptr, milliseconds: f64) -> bool {
	context = runtime.default_context()
	MOST :: 5000 // our choice: well below what a file may take
	if milliseconds > MOST {
		return false
	}
	time.sleep(time.Duration(milliseconds * f64(time.Millisecond)))
	return true
}

// INTERPRETING.md, "Host-Defined Functions"
host_define :: proc() -> bool {
	vm := &g_vm
	js.vm_define_native(vm, nil, "print", print, 1) or_return
	host := js.vm_new_object(vm)
	(host != nil) or_return
	js.define(vm, vm.global, js.key_of(vm, "$262") or_return, js.object_value(host), js.HIDDEN) or_return
	js.vm_define_native(vm, host, "evalScript", eval_script, 1) or_return
	js.vm_define_native(vm, host, "gc", collect_garbage) or_return
	js.vm_define_native(vm, host, "createRealm", unavailable) or_return
	js.vm_define_native(vm, host, "detachArrayBuffer", detach, 1) or_return
	js.define(vm, host, js.key_of(vm, "global") or_return, js.vm_global(vm), js.HIDDEN) or_return
	agent := js.vm_new_object(vm)
	(agent != nil) or_return
	js.define(vm, host, js.key_of(vm, "agent") or_return, js.object_value(agent), js.HIDDEN) or_return
	for name in ([]string{"start", "broadcast", "getReport", "sleep", "monotonicNow"}) {
		js.vm_define_native(vm, agent, name, unavailable) or_return
	}
	return true
}

print :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	COMPLETE :: "Test262:AsyncTestComplete"
	s := js.to_string(vm, js.arg(args, 0)) or_return
	text := js.string_text(s, g_print_buffer[:])
	switch {
	case g_printed == .Failure:
	case text == COMPLETE && g_printed == .Nothing:
		g_printed = .Complete
	case:
		g_printed = .Failure // the prefix for that, or something that makes no sense, such as a second end
		g_print_text = string(g_print_buffer[:copy(g_print_buffer[:], text)])
	}
	return js.UNDEFINED, true
}

eval_script :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	context = runtime.default_context()
	s := js.to_string(vm, js.arg(args, 0)) or_return
	BYTES_PER_UNIT :: 3 // at most, in UTF-8
	buffer := make([]u8, int(s.length) * BYTES_PER_UNIT, context.temp_allocator)
	error: js.Error
	result, error = js.vm_eval(vm, js.string_text(s, buffer))
	return result, error == .None
}

collect_garbage :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	js.vm_gc(vm)
	return js.UNDEFINED, true
}

detach :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	return js.NULL, js.vm_detach(js.arg(args, 0)) || js.throw_type(vm, "no ArrayBuffer")
}

unavailable :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	return js.UNDEFINED, js.throw_type(vm, "the test runner cannot do that")
}
