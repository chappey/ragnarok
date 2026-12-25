package conform_web

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:time"
import "lib:dom"
import "lib:html"
import "lib:js"
import "lib:page"

/*
Files with scripts that judge themselves: resources/testharness.js of the suite runs in lib:js, with lib:dom around it, and
says at its end how each test went. Time is ours: if nothing is to do, the next timer is due at once.
*/

SCRIPT_HEAP  :: 96 << 20 // our choice, and more than a page has: testharness.js keeps all of each test, and a file can have 10,000
SCRIPT_LIMIT :: 8 * time.Second // our choice, for one file; what still runs then is ended
FUEL_PORTION :: 200_000

// In place of resources/testharnessreport.js, which the suite has for this
REPORT :: `
setup({output: false});
add_completion_callback((tests, status) => {
	var right = 0, wrong = status.status ? [status.message || 'the harness failed'] : [];
	for (var t of tests)
		if (t.status == 0) right++; else if (wrong.length < 1000) wrong.push((t.name + ': ' + t.message).slice(0, 300));
	__report(right, tests.length, wrong.join('\x01'));
});`

g_dom: ^dom.Dom
g_heap: []u8
g_clock: f64
g_began: time.Tick
g_asked: [dynamic]html.Ref // scripts with an address that were put into the page
g_right, g_whole: int
g_is_reported: bool
g_said: string // by the report, or the first thing that went wrong
g_script_page: ^page.Page

script_test :: proc(name: string) -> Outcome {
	text: string
	if strings.has_suffix(name, ".js") {
		made, reason := page_around_script(name)
		if reason != "" {
			return {.Skip, reason}
		}
		text = made
	} else {
		data, _ := file_read(name)
		text = string(data)
		if !strings.contains(text, "testharness.js") {
			return {.None, ""}
		}
	}
	if strings.contains(name, ".sub.") || strings.contains(name, ".https.") {
		return {.Skip, "needs a server"}
	}
	if strings.contains(name, "-manual.") {
		return {.Skip, "needs a person"}
	}
	if strings.contains(text, "testdriver.js") {
		return {.Skip, "needs a driver"}
	}
	page_run(name, text)
	if !g_is_reported {
		return {.Fail, fmt.tprintf("0 0 %s", line_of(g_said if g_said != "" else "it did not end"))}
	}
	return {.Pass if g_right == g_whole && g_said == "" else .Fail, fmt.tprintf("%d %d %s", g_right, g_whole, line_of(g_said))}
}

line_of :: proc(text: string) -> string {
	line, _ := strings.replace_all(text, "\n", " ", context.temp_allocator)
	line, _ = strings.replace_all(line, "\t", " ", context.temp_allocator)
	line, _ = strings.replace_all(line, "\r", " ", context.temp_allocator)
	return line
}

// A page for a file that has only a script. https://web-platform-tests.org/writing-tests/testharness.html#window-tests
page_around_script :: proc(name: string) -> (text, reason: string) {
	data, _ := file_read(name)
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprint(&b, "<!DOCTYPE html><meta charset=utf-8>\n")
	source := string(data)
	scripts: [dynamic]string
	scripts.allocator = context.temp_allocator
	for line in strings.split_lines_iterator(&source) {
		if !strings.has_prefix(line, "// META: ") {
			break
		}
		key, _, value := strings.partition(line[len("// META: "):], "=")
		switch key {
		case "title":  fmt.sbprintf(&b, "<title>%s</title>\n", value)
		case "script": append(&scripts, value)
		case "global":
			if !strings.contains(value, "window") {
				return "", "is for a worker"
			}
		}
	}
	fmt.sbprint(&b, "<script src=/resources/testharness.js></script><script src=/resources/testharnessreport.js></script>\n")
	for s in scripts {
		fmt.sbprintf(&b, "<script src=\"%s\"></script>\n", s)
	}
	fmt.sbprintf(&b, "<div id=log></div><script src=\"/%s\"></script>", name)
	return strings.to_string(b), ""
}

page_run :: proc(name, text: string) {
	if g_dom == nil {
		page_open(false)
		g_script_page = g_page
		g_dom, g_heap = new(dom.Dom), make([]u8, SCRIPT_HEAP)
		g_asked = make([dynamic]html.Ref)
	}
	p := g_script_page
	clear(&g_asked)
	g_right, g_whole, g_is_reported, g_said, g_clock, g_began = 0, 0, false, "", 0, time.tick_now()
	page.load(p, transmute([]u8)text, scripts = true)
	page.style_begin(p, WIDTH, HEIGHT)
	hooks := dom.Hooks {
		agent    = "conform",
		now      = proc "contextless" (_: rawptr) -> f64 {return g_clock},
		fetch    = proc "contextless" (_: rawptr, script: html.Ref) {
			context = g_context
			append(&g_asked, script)
		},
		complain = proc "contextless" (_: rawptr, text: string) {
			context = runtime.default_context()
			if g_said == "" {
				g_said = strings.clone(text)
			}
		},
	}
	if !dom.open(g_dom, p, g_heap, fmt.tprintf("%s%s", SITE, name), hooks, 1) {
		g_said = "no room for the engine"
		return
	}
	vm := &g_dom.vm
	vm.fuel, vm.on_fuel = FUEL_PORTION, proc "contextless" (_: rawptr) -> i64 {
		return FUEL_PORTION if time.tick_since(g_began) < SCRIPT_LIMIT else 0
	}
	vm.random_bytes = proc "contextless" (_: rawptr, into: []u8) -> bool {
		for &b in into { // only for tests: the same each time
			g_random = g_random * 0x5851_F42D_4C95_7F2D + 1
			b = u8(g_random >> 56)
		}
		return true
	}
	js.vm_define_native(vm, vm.global, "__report", report)

	base := name[:strings.last_index_byte(name, '/') + 1]
	for {
		script, waits := dom.read_on(g_dom)
		if !waits {
			break
		}
		file_run(script, base)
		asked_run(base)
	}
	asked_run(base)
	dom.read_end(g_dom)
	dom.load_end(g_dom)
	for !g_is_reported && g_dom.ended == .None {
		asked_run(base)
		due, has := dom.timer_due(g_dom)
		if !has {
			break
		}
		g_clock = max(g_clock, due)
		dom.timer_run(g_dom)
		page.restyle(p, 0)
	}
	if g_dom.ended != .None {
		g_said = js.error_text(g_dom.ended)
	}
}

g_random: u64

report :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	context = g_context
	if len(args) < 3 || g_is_reported {
		return js.UNDEFINED, true
	}
	right, whole := js.to_number(vm, args[0]) or_return, js.to_number(vm, args[1]) or_return
	said := js.to_string(vm, args[2]) or_return
	g_right, g_whole, g_is_reported = int(right), int(whole), true
	g_said = strings.clone(js.string_text(said, make([]u8, js.string_bytes(said) + int(said.length) + 1, context.temp_allocator)))
	return js.UNDEFINED, true
}

asked_run :: proc(base: string) {
	for len(g_asked) > 0 {
		script := g_asked[0]
		ordered_remove(&g_asked, 0)
		file_run(script, base)
	}
}

file_run :: proc(script: html.Ref, base: string) {
	id := html.find(&g_script_page.d, script)
	if id == 0 {
		return
	}
	src, _ := html.attr(&g_script_page.d, id, "src")
	path, _, _ := strings.partition(src, "?")
	path = strings.clone(path_from(base, path), context.temp_allocator)
	if path == "resources/testharnessreport.js" {
		dom.script_run(g_dom, script, REPORT, "report")
		return
	}
	if data, ok := file_read(path); ok {
		dom.script_run(g_dom, script, string(data), path)
	} else {
		dom.script_fail(g_dom, script)
	}
}