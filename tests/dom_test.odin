package tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import "lib:csp"
import "lib:css"
import "lib:dom"
import "lib:html"
import "lib:js"
import "lib:layout"
import "lib:page"
import "lib:url"

// lib:dom with a page and the engine as `browse` has them. What a script says with console.log is compared.

@(private="file")
the_page: ^page.Page
@(private="file")
the_dom: ^dom.Dom
@(private="file")
memory: [6 << 20]u8
@(private="file")
said: strings.Builder
@(private="file")
clock: f64
@(private="file")
asked: [dynamic; 16]html.Ref // scripts with an address, in the order in which they were asked for

@(private="file")
stores: [2]dom.Store
@(private="file")
store_bytes: [2][256]u8
@(private="file")
base: dom.Base
@(private="file")
base_most: int // bytes that it can grow to
@(private="file")
cookie_text: [64]u8

@(private="file")
policy: string // of the page, for lib:csp

@(private="file")
place: u32

@(private="file")
scrolled_to: [2]f32

@(private="file")
place_text: [512]u8

@(private="file")
calls: [dynamic; 16]u32 // what scripts have asked servers for

@(private="file")
Sent :: struct { // between a page and its worker, or 0 for the page
	serial: u32,
	data:   string,
}
@(private="file")
sent: [dynamic; 32]Sent
@(private="file")
the_worker: ^dom.Dom
@(private="file")
worker_memory: [1 << 20]u8 // the least that `browse` gives one

@(private="file")
log :: proc "contextless" (user_ptr: rawptr, level: js.Console_Level, text: string) {
	context = runtime.default_context()
	fmt.sbprintf(&said, "%s;", text)
}

@(private="file")
base_of :: proc "contextless" (user_ptr: rawptr, room: int) -> ^dom.Base {
	context = runtime.default_context()
	if policy == "no store" {
		return nil
	}
	if wanted := base.used + 4 * base.count + room; room > 0 && wanted > len(base.bytes) && wanted <= base_most {
		old := base.bytes
		dom.base_move(&base, make([]u8, min(max(2 * len(old), wanted + 3 &~ 3), base_most), runtime.heap_allocator()))
		delete(old, runtime.heap_allocator())
	}
	return &base
}

@(private="file")
open :: proc(text: string, seed := u64(1), size := len(memory)) {
	if the_page == nil {
		context.allocator = runtime.heap_allocator() // for all tests here, so not that of the first
		the_page, the_dom = page_new(), new(dom.Dom)
	}
	hooks := dom.Hooks {
		agent    = "test",
		now      = proc "contextless" (user_ptr: rawptr) -> f64 {return clock},
		fetch    = proc "contextless" (user_ptr: rawptr, script: html.Ref) {
			context = runtime.default_context()
			append(&asked, script)
		},
		module   = proc "contextless" (user_ptr: rawptr, module: int, address, nonce: string, by_parser, shares: bool) -> dom.Module_Answer {
			context = runtime.default_context()
			if nonce != "" {
				fmt.sbprintf(&said, "nonce %s;", nonce)
			}
			if url.is_data(address) {
				return .Here
			}
			append(&wanted, Wanted{module, strings.clone(address, context.temp_allocator)})
			return .Asked
		},
		socket_open = proc "contextless" (user_ptr: rawptr, serial: u32, address, protocols: string) -> bool {
			context = runtime.default_context()
			fmt.sbprintf(&said, "socket %d %s [%s];", serial, address, protocols)
			return !strings.contains(address, "full")
		},
		socket_send = proc "contextless" (user_ptr: rawptr, serial: u32, is_text: bool, data: []u8) {
			context = runtime.default_context()
			fmt.sbprintf(&said, "send %d %v %x;", serial, is_text, data)
		},
		socket_close = proc "contextless" (user_ptr: rawptr, serial: u32, code: u16, reason: string) {
			context = runtime.default_context()
			fmt.sbprintf(&said, "close %d %d %s;", serial, code, reason)
		},
		worker_open = proc "contextless" (user_ptr: rawptr, call: ^dom.Worker_Call) -> bool {
			context = runtime.default_context()
			fmt.sbprintf(&said, "worker %d %s [%s] %v %v %q;", call.serial, call.address, call.name, call.kind, call.shares, string(call.text) if call.has_text else "none")
			return !strings.contains(call.address, "full")
		},
		worker_send = proc "contextless" (user_ptr: rawptr, serial: u32, data: []u8) -> bool {
			context = runtime.default_context()
			append(&sent, Sent{serial, strings.clone(string(data), context.temp_allocator)})
			return true
		},
		worker_end = proc "contextless" (user_ptr: rawptr, serial: u32) {
			context = runtime.default_context()
			fmt.sbprintf(&said, "end %d;", serial)
		},
		go       = proc "contextless" (user_ptr: rawptr, address: string) {
			context = runtime.default_context()
			fmt.sbprintf(&said, "go %s;", address)
		},
		move     = proc "contextless" (user_ptr: rawptr, address: string, push: bool) -> u32 {
			place += 1 if push else 0
			the_dom.address = string(place_text[:copy(place_text[:], address)])
			return place
		},
		walk     = proc "contextless" (user_ptr: rawptr, by: int) {
			context = runtime.default_context()
			fmt.sbprintf(&said, "walk %d;", by)
		},
		places   = proc "contextless" (user_ptr: rawptr) -> int {return int(place)},
		picture  = proc "contextless" (user_ptr: rawptr, img: html.Ref, asks: bool) -> (p: dom.Picture) {
			node := html.find(&the_page.d, img)
			src, _ := html.attr(&the_page.d, node, "href" if the_page.d.nodes[node].tag == .Link else "src")
			switch src {
			case "":     return
			case "bad":  return {state = .Broken}
			case "far":  return {state = .There if asks else .None, width = 5, height = 6}
			case "slow": return {state = .There if clock > 0 else .Waits, width = 7, height = 8}
			}
			return {state = .There, width = 3, height = 4}
		},
		store    = proc "contextless" (user_ptr: rawptr, lasts: bool) -> ^dom.Store {
			return &stores[int(lasts)] if policy != "no store" else nil
		},
		base     = base_of,
		cookies  = proc "contextless" (user_ptr: rawptr, into: []u8) -> string {
			return string(into[:copy(into, string(cstring(&cookie_text[0])))])
		},
		cookie_set = proc "contextless" (user_ptr: rawptr, text: string) {
			cookie_text = {}
			copy(cookie_text[:len(cookie_text) - 1], text)
		},
		allows   = proc "contextless" (user_ptr: rawptr, kind: csp.Kind, node: html.Ref, text: string) -> bool {
			nonce, _ := html.attr(&the_page.d, html.find(&the_page.d, node), "nonce")
			return csp.allows(policy, {kind = kind, page = the_dom.address, text = text, nonce = nonce})
		},
		ask      = proc "contextless" (user_ptr: rawptr, c: ^dom.Call) -> bool {
			context = runtime.default_context()
			append(&calls, c.serial)
			fmt.sbprintf(&said, "ask %s %s %v %v %v %q %q;", c.method, c.address, c.mode, c.credentials, c.redirect, c.fields, string(c.body) if c.has_body else "none")
			return !strings.has_suffix(c.address, "/refused")
		},
		look     = proc "contextless" (user_ptr: rawptr) -> bool {
			if the_page.c.is_made && the_dom.trees_due && !the_dom.sheets_due {
				the_dom.sheets_due = !page.trees_give(the_page, adds = false)
			}
			the_dom.trees_due = false
			if !the_page.c.is_made || the_dom.sheets_due {
				the_dom.sheets_due = false
				page.style_begin(the_page, 800, 600)
				for id := html.ROOT; id != 0; id = html.following(&the_page.d, id) {
					if the_page.d.nodes[id].tag == .Style && !dom.sheet_give(the_dom, id) {
						css.sheet_add(&the_page.c, html.text_of(&the_page.d, the_page.d.nodes[the_page.d.nodes[id].first].text))
					}
				}
				dom.adopted_give(the_dom)
				page.trees_give(the_page, adds = true)
				page.restyle(the_page, 0)
			}
			if !page.is_laid(the_page) {
				page.restyle(the_page, 0)
			}
			page.look(the_page, {scrolled_to.x, scrolled_to.y, 800, 600})
			return true
		},
		scroll   = proc "contextless" (user_ptr: rawptr, id: html.Id, to: [2]f32) {
			if id == 0 {
				scrolled_to = {clamp(to.x, 0, max(the_page.l.page_width - 800, 0)), clamp(to.y, 0, max(the_page.l.page_height - 600, 0))}
			} else if box, _ := layout.box_of(&the_page.l, id); box != 0 {
				page.scroll_box(the_page, box, to)
			}
		},
		ask_stop = proc "contextless" (user_ptr: rawptr, serial: u32) {
			context = runtime.default_context()
			fmt.sbprintf(&said, "stop %d;", serial)
		},
		sends    = control_holds,
		choice   = proc "contextless" (user_ptr: rawptr, list: html.Id) -> html.Id {return chosen},
		act      = control_acts,
		complain = proc "contextless" (user_ptr: rawptr, text: string) {
			context = runtime.default_context()
			fmt.sbprintf(&said, "%s;", text)
		},
	}
	strings.builder_reset(&said)
	clock, place, scrolled_to = 0, 1, {}
	clear(&asked)
	clear(&wanted)
	clear(&calls)
	clear(&sent)
	page.load(the_page, transmute([]u8)text, scripts = true)
	the_page.sends = control_holds
	is_open := dom.open(the_dom, the_page, memory[:size], "https://example.com:8080/a/b.html?q=1#here", hooks, seed)
	assert(is_open)
	the_dom.vm.console = log
	the_dom.vm.random_bytes = proc "contextless" (_: rawptr, into: []u8) -> bool {
		for &b, i in into {
			b = u8(i)
		}
		return true
	}
	for &s, i in stores {
		s = {bytes = store_bytes[i][:]}
	}
	delete(base.bytes, runtime.heap_allocator())
	base, base_most = {}, 1 << 20
	cookie_text = {}
}

// Reads the page to its end. A script with an address is found to say its address.
@(private="file")
read :: proc() {
	for {
		script, waits := dom.read_on(the_dom)
		if !waits {
			break
		}
		src, _ := html.attr(&the_page.d, html.find(&the_page.d, script), "src")
		if dom.script_kind(the_dom, html.find(&the_page.d, script)) == .Module {
			append(&asked, script)
			continue
		}
		dom.script_run(the_dom, script, fmt.tprintf("console.log('%s')", src), src)
	}
	dom.read_end(the_dom)
	dom.load_end(the_dom)
}

@(private="file")
run :: proc(source: string) -> string {
	strings.builder_reset(&said)
	dom.script_run(the_dom, {}, source, "test")
	return strings.clone(strings.to_string(said), context.temp_allocator)
}

@(private="file")
Case :: struct {
	source, says: string,
}

@(private="file")
all :: proc(t: ^testing.T, cases: []Case, text := `<!DOCTYPE html><title>T</title><body><div id=a class="x y"><p>one</p><p id=b>two</p></div>`, loc := #caller_location) {
	open(text)
	read()
	for c in cases {
		got := run(c.source)
		testing.expectf(t, got == c.says, "%s\n  says %q\n  not  %q", c.source, got, c.says, loc = loc)
	}
	free_all(context.temp_allocator)
}

@(test)
dom_has_nodes :: proc(t: ^testing.T) {
	all(t, {
		{`console.log(document.nodeType, document.documentElement.tagName, document.body.firstChild.id)`, "9 HTML a;"},
		{`var a = document.getElementById('a'); console.log(a === document.querySelector('#a'), a instanceof HTMLDivElement, a instanceof Node, String(a))`,
			"true true true [object HTMLDivElement];"},
		{`console.log(a.childNodes.length, a.children[1].textContent, a.lastElementChild.previousSibling.nodeName)`, "2 two P;"},
		{`var kids = a.children; var p = document.createElement('P'); p.textContent = 'x<y'; a.append(p, 'z'); console.log(kids.length, a.innerHTML)`,
			"3 <p>one</p><p id=\"b\">two</p><p>x&lt;y</p>z;"},
		{`a.removeChild(p); a.lastChild.remove(); console.log(kids.length, p.parentNode, p.isConnected)`, "2 null false;"},
		{`try { p.appendChild(p) } catch (e) { console.log(e.name, e.code, e instanceof DOMException, e instanceof Error) }`, "HierarchyRequestError 3 true true;"},
		{`try { a.insertBefore(p, document.body) } catch (e) { console.log(e.name) }`, "NotFoundError;"},
		{`try { document.querySelector('a[') } catch (e) { console.log(e.name) }`, "SyntaxError;"},
		{`console.log(a.classList.contains('x'), a.classList.toggle('x'), a.className, [...a.classList].join())`, "true false y y;"},
		{`a.dataset.someName = 5; console.log(a.getAttribute('data-some-name'), 'someName' in a.dataset, Object.keys(a.dataset).join())`, "5 true someName;"},
		{`a.innerHTML = '<ul><li>1<li>2</ul><script>console.log("never")<\/script>'; console.log(a.querySelectorAll('li').length, a.querySelector('ul > :last-child').textContent)`, "2 2;"},
		{`var c = a.cloneNode(true); console.log(c.isEqualNode(a), c === a, c.parentNode)`, "true false null;"},
		{`console.log(document.title, document.URL, location.port, location.search, document.readyState)`,
			"T https://example.com:8080/a/b.html?q=1#here 8080 ?q=1 complete;"},
		{`document.title = 'new'; console.log(document.querySelector('title').text === undefined, document.title)`, "true new;"},
		{`location.href = '../c'; `, "go https://example.com:8080/c;"},
		{`console.log(document.querySelector('li').matches('ul li'), document.querySelector('li').closest('div') === a)`, "true true;"},
		{`console.log(typeof window.a, window === self, a === window['a'])`, "object true true;"},
	})
}

@(test)
dom_changes_options :: proc(t: ^testing.T) {
	open(`<!DOCTYPE html><select id=s><option>a<optgroup id=g><option id=b>b</optgroup><option>c</select><select id=z></select>`)
	read()
	for c in ([][2]string {
		{`all = () => [...s.options].map(o => o.text).join(''); var o = s.options; console.log(o instanceof HTMLOptionsCollection, o instanceof HTMLCollection, o === s.options, s.item(1).id, s.namedItem('b') === s.item(1), s.item(9))`,
			"true true true b true null;"},
		{`s.add(new Option('d')); s.add(new Option('e'), 0); s.add(new Option('f'), b); s.add(new Option('h'), null); s.add(new Option('i'), 99); console.log(all(), g.children.length)`,
			"eafbcdhi 2;"},
		{`s.remove(0); o.remove(-1); o.remove(1); console.log(all(), s.length); o[0] = new Option('A'); o[1] = null; console.log(all())`, "abcdhi 6;Acdhi;"},
		{`o.length = 2; console.log(all(), o.length); o[3] = new Option('x', 'v'); console.log(o.length, o[3].value, o[2].text === ''); s.length = 0; console.log(all() === '', s.selectedOptions.length)`, "Ac 2;4 v true;true 0;"},
		{`try { s.add(document.body) } catch (e) { console.log(e.name) } try { s.add(new Option, document.body) } catch (e) { console.log(e.name) } try { 'use strict'; o[0] = 5 } catch (e) { console.log(e.name) }`,
			"TypeError;NotFoundError;TypeError;"},
		{`z.remove(); console.log(document.getElementById('z'), document.forms.add, o.length = 1e9, o.length)`, "null undefined 1000000000 0;"},
	}) {
		got := run(c[0])
		testing.expectf(t, got == c[1], "%s\n  says %q\n  not  %q", c[0], got, c[1])
	}
	free_all(context.temp_allocator)
}

@(test)
dom_tells_of_pictures :: proc(t: ^testing.T) {
	tell :: proc() -> string {
		strings.builder_reset(&said)
		for dom.pictures_tell(the_dom) {}
		return strings.clone(strings.to_string(said), context.temp_allocator)
	}
	open(`<!DOCTYPE html><body><img id=a src=x onload="console.log('a', this.complete)"><img id=b src=bad onerror="console.log('b')"><img id=c src=slow>
<img id=d src=far><img id=e src=far onload="console.log('e')"><img id=f><template><img src=x onload="console.log('no')"></template>`)
	read()
	testing.expect_value(t, tell(), "a true;b;e;")
	testing.expect_value(t, tell(), "")
	testing.expect_value(t, run(`console.log([...document.images].map(i => [i.complete, i.naturalWidth, i.naturalHeight].join()).join(' '))`),
		"true,3,4 true,0,0 false,0,0 false,0,0 false,0,0 true,0,0;")
	run(`c.onload = e => console.log('c', e.bubbles, c.naturalWidth)`)
	testing.expect_value(t, tell(), "")
	clock = 1
	dom.pictures_came(the_dom)
	testing.expect_value(t, tell(), "c false 7;")
	// Again, with the same address; one that is only in a script; and one that goes into the page
	testing.expect_value(t, run(`a.src = 'x'; a.onload = () => console.log('again');
var i = new Image(9, '8'); i.onload = () => console.log('i', i.width, i.height, i instanceof HTMLImageElement, i instanceof Image, i.parentNode); i.src = 'far';
var p = document.createElement('p'); p.innerHTML = '<img src=bad onerror="console.log(1)">'; document.body.append(p)`), "")
	testing.expect_value(t, tell(), "again;i 9 8 true true null;1;")
	// Nothing holds these but what waits for them
	run(`for (let x of ['slow', 'far']) (n => { n.src = x; n.onload = () => console.log('kept', x) })(new Image())`)
	js.vm_gc(&the_dom.vm)
	clock = 0
	testing.expect_value(t, tell(), "kept far;")
	js.vm_gc(&the_dom.vm)
	clock = 1
	dom.pictures_came(the_dom)
	testing.expect_value(t, tell(), "kept slow;")
	// One that goes away while the others are told
	run(`a.src = 'x'; a.onload = () => { b.remove(); console.log('gone') }; b.src = 'bad'; b.onerror = () => console.log('late')`)
	testing.expect_value(t, tell(), "gone;late;")
	testing.expect_value(t, tell(), "")
	// A <link> hears of its sheet, also in a shadow tree. A usual trick lets the page be shown before a sheet is there.
	run(`link = (rel, href, to = document.head) => { var l = document.createElement('link'); l.rel = rel; l.href = href; l.onload = () => console.log('has', href); l.onerror = () => console.log('no', href); to.append(l); return l };
link('stylesheet', 'x'); link('stylesheet', 'bad'); link('stylesheet', 'slow'); link('icon', 'x2'); link('alternate stylesheet', 'x3'); link('preload', 'x4');
link('stylesheet', 'x5', document.body.appendChild(document.createElement('div')).attachShadow({mode: 'open'}));
document.createElement('link').onload = () => console.log('never');
link('stylesheet', 'x6').media = 'print'; document.head.lastChild.onload = function() { this.media = 'all'; console.log('late', this.media) }`)
	clock = 0
	testing.expect_value(t, tell(), "has x;no bad;has x4;has x5;late all;")
	clock = 1
	dom.pictures_came(the_dom)
	testing.expect_value(t, tell(), "has slow;")
	run(`var l = document.querySelector('link'); l.href = 'x7'`)
	testing.expect_value(t, tell(), "has x;")
	// and pictures in a shadow tree of theirs
	run(`document.body.appendChild(document.createElement('p')).attachShadow({mode: 'open'}).innerHTML = '<img src=x onload="console.log(5)">'`)
	testing.expect_value(t, tell(), "5;")
	free_all(context.temp_allocator)
}

// A page can write a style that is long, and ask for it again and again. No question may take long, and each has to cost
// as much as its time is worth, or a script would not be ended.
@(test)
dom_pays_for_long_styles :: proc(t: ^testing.T) {
	open(`<!DOCTYPE html><p id=a></p>`)
	read()
	measure :: proc(source: string) -> (us: f64, fuel: i64) {
		best := time.Duration(max(i64))
		for _ in 0 ..< 5 {
			the_dom.vm.fuel = 1 << 40
			at := time.tick_now()
			dom.script_run(the_dom, {}, source, "test")
			best = min(best, time.tick_since(at))
			fuel = 1 << 40 - the_dom.vm.fuel
		}
		return time.duration_microseconds(best), fuel
	}
	run(`var s = a.style, own = '', x; for (var i = 0; i < 2000; i++) own += '--p' + i + ':1;'; function f() { for (var i = 0; i < 100000; i++) {} }`)
	loop_us, loop_fuel := measure("f()")
	step := loop_us / f64(loop_fuel)
	for c in ([][2]string{
		{"''", "width:inherit;height:inherit;top:inherit;float:inherit;color:inherit;"}, {"own", "border:1px solid red;"}, {"''", "all:inherit;"},
		{"''", "width:calc(1px + 2px);"}, {"''", ";"}, {"''", "(("}, {"own", "border-top-width:1px;border-right-color:red;margin-top:1px;"},
	}) {
		for size in ([]int{16 << 10, 250 << 10, 512 << 10}) {
			testing.expect_value(t, run(fmt.tprintf("x = %s + '%s'.repeat(%d); a.setAttribute('style', x)", c[0], c[1], size / len(c[1]))), "")
			for ask in ([]string{"s.length", "s.border", "s.cssText", "CSS.supports(x)", "CSS.supports('width', x)"}) {
				us, fuel := measure(ask)
				testing.expectf(t, fuel < 1_200_000 && (us < 100 || us / f64(fuel) < 60 * step), "%s of %d x %s: %.0f us for %d steps, and one is %.4f us", ask, size, c[1], us, fuel, step)
			}
		}
	}
	// What is too long can be read up to there, but not changed.
	TRY :: `try { s.width = '1px'; console.log(s.length, s.width) } catch (e) { console.log(e.name, s.length) }`
	testing.expect_value(t, run(`a.setAttribute('style', 'color:red;'.repeat(1025));` + TRY), "RangeError 1;")
	testing.expect_value(t, run(`a.setAttribute('style', 'color:red;'.repeat(30000));` + TRY), "RangeError 0;")
	testing.expect_value(t, run(`s.cssText = ''; s.backgroundImage = 'url(data:' + 'A'.repeat(200000) + ')';` + TRY), "2 1px;")
	testing.expect_value(t, run(`s.cssText = 'color: red'; try { s.backgroundImage = 'url(data:' + 'A'.repeat(300000) + ')' } catch (e) { console.log(e.name, s.cssText) }`), "RangeError color: red;;")
	free_all(context.temp_allocator)
}

// https://drafts.csswg.org/cssom/#the-cssstyledeclaration-interface
@(test)
dom_changes_styles :: proc(t: ^testing.T) {
	all(t, {
		{`var a = document.getElementById('a'), s = a.style; console.log(s === a.style, String(s), s.length, 'color' in s, 'WebkitMask' in s, 'nothing' in s, s.color === '')`,
			"true [object CSSStyleDeclaration] 0 true true false true;"},
		{`s.color = 'RED'; s.backgroundColor = '#0f08'; s.width = '.50E1PX'; console.log(a.getAttribute('style'))`,
			"color: red; background-color: rgba(0, 255, 0, 0.533); width: 5px;;"},
		{`s.cssText = 'content: "a\\d b\\1f c\\7f d\\a \\"\\\\"'; console.log(s.cssText === 'content: "a\\d b\\1f c\\7f d\\a \\"\\\\";'); s.cssText = s.cssText; console.log(s.length); s.cssText = "color: red; background-color: rgba(0, 255, 0, 0.533); width: 5px;"`,
			"true;1;"},
		{`s.width = 'much'; s.color = 'blue !important'; s.color = 'red; width: 1px'; console.log(s.width, s.color, s.length, s[1], [...'012'].map(i => s.item(i)).join())`,
			"5px red 3 background-color color,background-color,width;"},
		{`s.color = ''; s.backgroundColor = null; delete s.width; console.log(s.cssText, s.removeProperty('width'), a.getAttribute('style') === '')`, "width: 5px; 5px true;"},
		{`s.margin = '0 1em'; console.log(s.marginTop, s.marginLeft, s.margin); s.marginLeft = '2px'; console.log(s.margin, s.cssText)`,
			"0px 1em 0px 1em;0px 1em 0px 2px margin: 0px 1em 0px 2px;;"},
		{`s.margin = '3px'; console.log(s.cssText); s.marginTop = ''; console.log(s.cssText, '|' + s.margin)`,
			"margin: 3px;;margin-right: 3px; margin-bottom: 3px; margin-left: 3px; |;"},
		{`s.cssText = 'color: red; nonsense; color:blue; what: ever; width: 1px !important; width: 2px'; console.log(s.cssText, s.getPropertyPriority('width'))`,
			"color: blue; width: 1px !important; important;"},
		{`s.setProperty('width', '3px'); s.setProperty('--My-one', ' a  b '); s.setProperty('height', '1px', 'IMPORTANT'); s.setProperty('height', '2px', 'very');
			console.log(s.cssText, s.getPropertyValue('--My-one'), s.getPropertyValue('--my-one') === '')`,
			"color: blue; width: 3px; --My-one: a  b; height: 1px !important; a  b true;"},
		{`s.cssText = 'border: 1px solid; padding: 1px 2px !important'; s.paddingTop = '5px'; s.borderLeft = ''; console.log(s.cssText, '|' + s.borderTop + '|' + s.border + '|')`,
			"border-top-width: 1px; border-top-style: solid; border-top-color: currentcolor; border-right-width: 1px; border-right-style: solid; border-right-color: currentcolor; " +
			"border-bottom-width: 1px; border-bottom-style: solid; border-bottom-color: currentcolor; padding-top: 5px; padding-right: 2px !important; " +
			"padding-bottom: 1px !important; padding-left: 2px !important; |1px solid||;"},
		{`a.style = 'width: calc(1px + 2%); background: URL(a\\"b.png) no-repeat; font-family: Fira Sans, "x"'; console.log(s.cssText, s.cssFloat === '', s.parentRule)`,
			`width: calc(1px + 2%); background: url("a\"b.png") no-repeat; font-family: Fira Sans, "x"; true null;`},
		{`s.width = 'var(--x, 1px)'; s.height = 'calc(1 +)'; s.float = 'left'; console.log(s.width, s.height === '', s.cssFloat, s.float)`, "var(--x, 1px) true left left;"},
		{`s.other = 5; console.log(s.other, a.style.other, Object.keys(s).join(), a.cloneNode().style.cssFloat)`, "5 5 0,1,2,3,other left;"},
		{`console.log(CSS.supports('color', 'red'), CSS.supports('color', 'loud'), CSS.supports('colour', 'red'), CSS.supports('(display: grid) and (not (a: b))'), CSS.supports('width: 1px'), CSS.supports('width', ''))`,
			"true false false true true false;"},
		{`console.log(CSS.escape('1a b-c\u0001é'), CSS.escape('-'), CSS.escape('-2'), CSS.escape('a.b#c'))`, `\31 a\ b-c\1 é \- -\32  a\.b\#c;`},
		{`try { CSSStyleDeclaration.prototype.getPropertyValue.call({}, 'color') } catch (e) { console.log(e.name) }`, "TypeError;"},
	})
}

// What is gone was in front of others, which a rule in a :where() can be about.
@(test)
dom_restyles_after_what_is_gone :: proc(t: ^testing.T) {
	all(t, {
		{`var i = document.querySelector('i'), b = document.querySelector('b'), color = e => getComputedStyle(e).color; console.log(color(i), color(b)); document.querySelector('u').remove(); console.log(color(i), color(b))`,
			"rgb(255, 0, 0) rgb(0, 0, 255);rgb(0, 0, 0) rgb(0, 0, 0);"},
	}, `<!DOCTYPE html><style>i:where(u ~ i) { color: red } b:is(u + b) { color: blue }</style><p><u></u><b></b><i></i></p>`)
}

// https://dom.spec.whatwg.org/#shadow-trees
@(test)
dom_has_shadow_trees :: proc(t: ^testing.T) {
	PAGE :: `<!DOCTYPE html><style>p { color: red } #a { color: green }</style><body><div id=a><p id=p>one</p><b id=b slot=x>two</b>text</div><section id=s><template shadowrootmode=open><i>in</i><slot></slot></template>light</section>`
	all(t, {
		{`var $ = i => document.getElementById(i), a = $('a'), h = a.attachShadow({mode: 'open'}), css = (e, n) => getComputedStyle(e)[n];
			console.log(h === a.shadowRoot, h.host === a, h.mode, h instanceof ShadowRoot, h instanceof DocumentFragment, String(h), h.nodeType, h.parentNode)`,
			"true true open true true [object ShadowRoot] 11 null;"},
		{`h.innerHTML = '<style>p { color: blue } :host { width: 50px } ::slotted(b) { color: rgb(1, 2, 3) }</style><p id=p>shade</p><slot name=x id=sx></slot><slot id=sd>none</slot>';
			console.log(document.querySelectorAll('p').length, h.querySelector('p').textContent, $('p').textContent, a.innerHTML)`,
			"1 shade one <p id=\"p\">one</p><b id=\"b\" slot=\"x\">two</b>text;"},
		{`console.log(css($('p'), 'color'), css(h.getElementById('p'), 'color'), css(a, 'width'), css($('b'), 'color'))`, "rgb(255, 0, 0) rgb(0, 0, 255) 50px rgb(1, 2, 3);"},
		{`var sx = h.getElementById('sx'), sd = h.getElementById('sd'); console.log($('b').assignedSlot === sx, sd.assignedNodes().length, sd.assignedElements()[0].id, sx.name)`, "true 2 p x;"},
		{`sx.addEventListener('slotchange', e => console.log('sx', sx.assignedNodes().length)); sd.addEventListener('slotchange', e => console.log('sd', sd.assignedNodes().length)); $('b').slot = ''; console.log('now')`,
			"now;sx 0;sd 3;"},
		{`$('b').slot = 'x'; h.addEventListener('t', e => console.log('in', e.target.id, e.eventPhase, e.composedPath().length)); a.addEventListener('t', e => console.log('host', e.target.id, e.eventPhase));
			document.addEventListener('t', e => console.log('page', e.target.id)); h.getElementById('p').dispatchEvent(new Event('t', {bubbles: true}))`, "in p 3 2;sx 1;sd 2;"},
		{`var e = new Event('t', {composed: true}); h.getElementById('p').dispatchEvent(e); console.log(e.target.id)`, "host a 2;a;"},
		{`h.getElementById('p').dispatchEvent(new Event('t', {composed: true, bubbles: true}))`, "in p 3 7;host a 2;page a;"},
		{`$('b').dispatchEvent(new Event('t', {bubbles: true}))`, "in b 3 8;host b 3;page b;"},
		{`console.log(h.isConnected, h.firstChild.getRootNode() === h, h.firstChild.getRootNode({composed: true}) === document); try { a.attachShadow({mode: 'open'}) } catch (e) { console.log(e.name) }`, "true true true;NotSupportedError;"},
		{`try { document.createElement('img').attachShadow({mode: 'open'}) } catch (e) { console.log(e.name) } try { document.createElement('p').attachShadow({}) } catch (e) { console.log(e.name) }`, "NotSupportedError;TypeError;"},
		{`var c = document.createElement('x-c'); var k = c.attachShadow({mode: 'closed'}); k.innerHTML = '<u></u>'; console.log(c.shadowRoot, k.mode); a.append(c);
			c.addEventListener('t', e => console.log(e.target === c, e.composedPath()[0] === c)); k.firstChild.dispatchEvent(new Event('t', {composed: true}))`, "null closed;true true;sd 3;"},
		{`c.remove(); var o = new CSSStyleSheet; o.replaceSync('p { color: rgb(9, 9, 9) !important } :host { height: 7px }'); h.adoptedStyleSheets = [o]; console.log(css(h.getElementById('p'), 'color'), css(a, 'height'), css($('p'), 'color'))`,
			"rgb(9, 9, 9) 7px rgb(255, 0, 0);sd 2;"},
		{`o.replaceSync('p { color: rgb(8, 8, 8) }'); console.log(css(h.getElementById('p'), 'color'), css(a, 'width')); h.adoptedStyleSheets = []; console.log(css(h.getElementById('p'), 'color'))`, "rgb(8, 8, 8) 50px;rgb(0, 0, 255);"},
		{`console.log(css(a, 'color')); h.firstChild.textContent = ':host { color: blue !important }'; console.log(css(a, 'color'))`, "rgb(0, 128, 0);rgb(0, 0, 255);"},
		{`var s = $('s'); console.log(s.shadowRoot.innerHTML, s.innerHTML, s.shadowRoot.lastChild.assignedNodes()[0].data)`, "<i>in</i><slot></slot> light light;"},
		{`s.innerHTML = '<div><template shadowrootmode=open>x</template></div>'; console.log(s.firstChild.shadowRoot); s.setHTMLUnsafe('<div><template shadowrootmode=open>x</template></div>'); console.log(s.firstChild.shadowRoot.innerHTML)`, "null;x;"},
		{`customElements.define('x-d', class extends HTMLElement { constructor() { super(); this.attachShadow({mode: 'open'}).innerHTML = '<x-e></x-e>' } connectedCallback() { console.log('d') } });
			customElements.define('x-e', class extends HTMLElement { connectedCallback() { console.log('e', this.isConnected) } disconnectedCallback() { console.log('gone') } });
			var x = document.createElement('x-d'); document.body.append(x); x.remove()`, "d;e true;gone;"},
	}, PAGE)
}

@(test)
dom_sends_events :: proc(t: ^testing.T) {
	all(t, {
		{`var a = document.getElementById('a'), b = document.getElementById('b'), s = [];
			for (const [n, x] of [['w', window], ['d', document], ['a', a], ['b', b]]) for (const c of [true, false])
				x.addEventListener('t', e => s.push(n + (c ? 'c' : 'b') + e.eventPhase), c);
			console.log(b.dispatchEvent(new Event('t', {bubbles: true})), s.join(' '))`, "true wc1 dc1 ac1 bc2 bb2 ab3 db3 wb3;"},
		{`s = []; b.dispatchEvent(new Event('t')); console.log(s.join(' '))`, "wc1 dc1 ac1 bc2 bb2;"},
		{`a.onclick = e => { e.preventDefault(); console.log(e.target.id, e.currentTarget.id, e.clientX) }; b.click()`, "b a 0;"},
		{`b.setAttribute('onclick', 'console.log(this.id, event.type); return false'); a.onclick = null;
			console.log(b.dispatchEvent(new MouseEvent('click', {cancelable: true})), typeof b.onclick)`, "b click;false function;"},
		{`b.addEventListener('u', function f() { b.removeEventListener('u', f); b.addEventListener('u', () => console.log('late')); console.log('first') });
			b.addEventListener('u', {handleEvent() { console.log('object') }}); b.dispatchEvent(new Event('u'))`, "first;object;"},
		{`b.addEventListener('o', () => console.log('once'), {once: true}); b.dispatchEvent(new Event('o')); b.dispatchEvent(new Event('o'))`, "once;"},
		{`var c = new AbortController; b.addEventListener('q', () => console.log('no'), {signal: c.signal}); c.abort(); b.dispatchEvent(new Event('q'));
			console.log(c.signal.aborted, c.signal.reason.name)`, "true AbortError;"},
		{`b.addEventListener('bad', () => { throw new Error('oops') }); b.addEventListener('bad', () => console.log('goes on')); b.dispatchEvent(new Event('bad'))`,
			"Uncaught Error: oops (test:1);goes on;"},
		{`onerror = (m, f, l, c, e) => { console.log(m, l, e.message); return true }; b.dispatchEvent(new Event('bad')); onerror = null`, "Uncaught Error: oops 1 oops;goes on;"},
		{`addEventListener('unhandledrejection', e => { console.log(e.reason); e.preventDefault() }); Promise.reject('why')`, "why;"},
		{`console.log(new CustomEvent('x', {detail: 5}).detail, new KeyboardEvent('k', {key: 'a'}).key, Event.AT_TARGET)`, "5 a 2;"},
		{`var t = new EventTarget; t.addEventListener('x', e => console.log(e.target === t)); t.dispatchEvent(new Event('x'))`, "true;"},
	})
}

// https://dom.spec.whatwg.org/#dom-document-characterset
@(test)
dom_names_the_encoding :: proc(t: ^testing.T) {
	SOURCE :: "console.log(document.characterSet, document.charset, document.implementation.createHTMLDocument('x').characterSet)"
	for c in ([]Case{{"<meta charset=koi8-r><p>", "KOI8-R KOI8-R UTF-8;"}, {"<meta charset=latin1><p>", "windows-1252 windows-1252 UTF-8;"}, {"<meta charset=utf-8><p>", "UTF-8 UTF-8 UTF-8;"}}) {
		open(c.source)
		read()
		got := run(SOURCE)
		testing.expectf(t, got == c.says, "%s: %q", c.source, got)
	}
	free_all(context.temp_allocator)
}

@(test)
dom_runs_scripts_in_order :: proc(t: ^testing.T) {
	open(`<body><script>console.log(document.body.lastChild.nodeName, document.currentScript.id)</script><p>1</p><script src=one></script>
		<script id=s>console.log(document.querySelectorAll('p').length, document.currentScript.id, document.readyState);
		document.addEventListener('DOMContentLoaded', () => console.log('content')); onload = () => console.log('load', document.readyState);
		Promise.resolve().then(() => console.log('micro'))</script><script type=module>no</script><script type=text/plain>no</script><p>2</p>`)
	read()
	got := strings.to_string(said)
	testing.expectf(t, got == "SCRIPT ;one;1 s loading;micro;content;load complete;", "%q", got)
	got = run(`var s = document.createElement('script'); s.textContent = 'console.log("now", document.currentScript === s)'; document.body.append(s); console.log('after');
		document.body.append(s); var x = document.createElement('script'); x.src = 'far'; document.body.append(x)`)
	testing.expectf(t, got == "now true;after;" && len(asked) == 2, "%q", got) // the module and this one
}

// Those in a <template> wait until a copy of them is put into the page, and what `innerHTML` makes never runs.
@(test)
dom_runs_copies_of_scripts :: proc(t: ^testing.T) {
	open(`<body><template><script>console.log('copy')</script></template>`)
	read()
	testing.expect(t, strings.to_string(said) == "")
	got := run(`var c = document.querySelector('template').content; document.body.append(c.cloneNode(true)); document.body.append(document.importNode(c, true))`)
	testing.expectf(t, got == "copy;copy;", "%q", got)
	got = run(`var d = document.createElement('div'); document.body.append(d); d.innerHTML = '<script>console.log(1)<\/script>'; document.body.append(d.cloneNode(true)); console.log(2)`)
	testing.expectf(t, got == "2;", "%q", got)
}

// After a script that never ends, or takes all memory, nothing of the page runs any more.
@(test)
dom_ends_with_a_bad_script :: proc(t: ^testing.T) {
	for source in ([?]string{"for (;;) {}", "var a = []; for (;;) a.push('x'.repeat(1000) + a.length)", "document.addEventListener('x', () => { for (;;) {} }); document.dispatchEvent(new Event('x'))"}) {
		open(`<body onload="console.log('never')">`)
		run("setTimeout(() => console.log('never'))")
		read_on := run(source)
		testing.expectf(t, the_dom.ended > .Thrown && read_on == "", "%v %q", the_dom.ended, read_on)
		read()
		clock = 100
		testing.expect(t, !dom.timer_run(the_dom) && run("console.log(1)") == "")
	}
}

@(test)
dom_has_timers :: proc(t: ^testing.T) {
	open(`<p>`)
	read()
	run(`setTimeout(() => console.log('b'), 20); setTimeout(x => console.log(x), 10, 'a'); var n = 0, i = setInterval(() => { console.log(++n); if (n == 3) clearInterval(i) }, 30);
		var no = setTimeout(() => console.log('never'), 5); clearTimeout(no); setTimeout(() => { Promise.resolve().then(() => console.log('job')); throw 1 }, 40)`)
	for clock < 200 {
		for dom.timer_run(the_dom) {}
		clock += 5
	}
	got := strings.to_string(said)
	testing.expectf(t, got == "a;b;1;Uncaught 1 (test:2);job;2;3;", "%q", got)
	_, has := dom.timer_due(the_dom)
	testing.expect(t, !has)
}
// The prototype of an event is what a script wants it to be, and says nothing about its fields.
@(test)
dom_tells_errors_apart :: proc(t: ^testing.T) {
	all(t, {
		{`onerror = function () { console.log(arguments.length, arguments[0] instanceof Event) }; class E extends ErrorEvent {} dispatchEvent(new E('error'))`, "5 false;"},
		{`dispatchEvent(Reflect.construct(Event, ['error'], ErrorEvent))`, "1 true;"},
		{`var e = new Event('error'); Object.setPrototypeOf(e, ErrorEvent.prototype); dispatchEvent(e)`, "1 true;"},
		{`try { console.log(e.message) } catch (x) { console.log(x.name) }`, "TypeError;"},
		{`e = new MouseEvent('error'); Object.setPrototypeOf(e, ErrorEvent.prototype); try { console.log(e.message) } catch (x) { console.log(x.name) }`, "TypeError;"},
		{`e = new ErrorEvent('error', {message: 'm', lineno: 3}); Object.setPrototypeOf(e, null); dispatchEvent(e)`, "5 false;"},
	})
}

/*
Objects that only lib:dom has for a moment stay while it has them: wrappers that were there before, and that no script has
any more. Each case is done with the collection at each place that there is in it.
*/
@(test)
dom_keeps_what_it_holds :: proc(t: ^testing.T) {
	TEXT :: `<!DOCTYPE html><body><div id=o><div id=n><div><div><div><i id=p0></i><p id=p1></p><p id=p2></p><p id=p3></p><p id=p4 long-name=long-value>x</p></div></div></div></div></div>`
	ready :: `function seen() { document.querySelectorAll('*').length; for (var x of document.querySelectorAll('*')) x.attributes.length && x.attributes[0].name }
		function id(x) { return document.getElementById(x) }`
	cases := [?]string {
		// The path of an event
		`var got; function f(e) { got = e.composedPath() } id('p2').onx = 0; id('p2').addEventListener('x', f); seen(); var e = new Event('x', {bubbles: true}), b = id('p2'); soon(N); b.dispatchEvent(e);
			var at = b; for (var x of got) { if (x !== (at || window)) throw new Error('path'); at = at && at.parentNode }`,
		// A list
		`seen(); soon(N); var all = document.querySelectorAll('p'), i = 1; for (var x of all) if (!(x instanceof Node) || x.id !== 'p' + i++) throw new Error('list')`,
		// What is beside a node while a script says what comes there
		`seen(); id('p2').before({toString() { soon(N); return 't' }}, 'u', 'v'); if (id('p2').parentNode.childNodes.length !== 8 || id('p1').nextSibling.data !== 't') throw new Error('before')`,
		`seen(); id('p2').after({toString() { soon(N); return 't' }}, 'u', 'v'); if (id('p3').previousSibling.data !== 'v') throw new Error('after')`,
		`seen(); id('p2').replaceWith({toString() { soon(N); return 't' }}, 'u', 'v'); if (id('p3').previousSibling.data !== 'v') throw new Error('replace')`,
		// An attribute
		`seen(); id('p4').getAttributeNode('long-name'); var l = id('p4').attributes; soon(N); var a = l.removeNamedItem('long-name'); if (a.name !== 'long-name' || a.value !== 'long-value') throw new Error('attribute')`,
		`seen(); var a = document.createAttribute('long-name'), p = id('p4'); a.value = 'w'; p.getAttributeNode('long-name'); soon(N); var o = p.setAttributeNode(a); if (o.value !== 'long-value' || o.name !== 'long-name' || p.getAttribute('long-name') !== 'w') throw new Error('attributes')`,
		// The prototype for something new
		`function F() {} F.prototype = Object.create(Event.prototype); F.prototype.q = 7; var e = Reflect.construct(Event, [{toString() { F.prototype = {}; soon(N); return 'x' }}], F); [{}, {}, {}, {}].length; if (e.q !== 7) throw new Error('proto')`,
		`var get = (t, k) => { soon(N); return k === 'signal' ? new AbortController().signal : k === 'once' }; seen(); var n = 0, b = id('p2'); b.addEventListener('x', () => n++, new Proxy({}, {get})); seen(); b.dispatchEvent(new Event('x')); b.dispatchEvent(new Event('x')); if (n !== 1) throw new Error('options')`,
		// Scripts that are put in
		`seen(); var s = document.createElement('div'); s.innerHTML = '<p></p>'; for (var i = 0; i < 3; i++) { var x = document.createElement('script'); x.textContent = 'i += 10'; s.append(x) } x = null; seen(); i = 0; soon(N); document.body.append(s); if (i !== 30) throw new Error('scripts')`,
	}
	for source in cases {
		for n in 0 ..< 40 {
			open_spoilt(TEXT)
			read()
			run(ready)
			text, _ := strings.replace_all(source, "soon(N)", fmt.tprintf("soon(%d)", n), context.temp_allocator)
			got := run(text)
			testing.expectf(t, got == "", "at %d: %s\n%s", n, got, source)
			if got != "" {
				break
			}
		}
	}
	// An event that the program sends, with no script around it
	for n in 0 ..< 60 {
		open_spoilt(TEXT)
		read()
		run(`for (var x of document.querySelectorAll("#n div")) x.setAttribute("onx", "soon(8);" + " ".repeat(150))`) // to be made between two listeners
		run(fmt.tprintf(`%s
			var n = 0; id('p2').addEventListener('x', e => {{ n++; soon(%d); id('n').setAttribute('onx', 'n += 100; soon(3)') }}); id('o').addEventListener('x', e => {{ n += 10; if (e.target.id !== 'p2' || e.type !== 'x') throw 1; soon(1) }}); seen()`, ready, n))
		id := html.Id(0)
		for at := html.ROOT; at != 0; at = html.following(&the_page.d, at) {
			if name, _ := html.attr(&the_page.d, at, "id"); name == "p2" {
				id = at
			}
		}
		strings.builder_reset(&said)
		dom.event_send(the_dom, id, "x", {.Bubbles})
		testing.expect(t, strings.to_string(said) == "")
		got := run("console.log(n)")
		testing.expectf(t, got == "111;", "at %d: %s", n, got)
	}
	free_all(context.temp_allocator)
}

// What goes through the whole page costs fuel by how much it looks at, or a script could stop the window with a short loop.
@(test)
dom_counts_its_steps :: proc(t: ^testing.T) {
	MANY :: 50_000
	text := strings.builder_make(context.temp_allocator)
	strings.write_string(&text, "<!DOCTYPE html><body><div id=a>")
	for _ in 0 ..< MANY {
		strings.write_string(&text, "<!---->")
	}
	strings.write_string(&text, "</div><div id=b k=l><input form=f></div>")
	open(strings.to_string(text))
	read()
	run(`var a = document.querySelector('#a'), b = document.querySelector('#b'), first = a.firstChild, last = a.lastChild, f = () => {}, deep = b.firstChild;
		var w = document.createTreeWalker(a, 1), other = document.implementation.createHTMLDocument(), form = document.createElement('form'); b.append(form);
		document.body.after(document.createComment('')); var e = new Event('x', {bubbles: true}), copy = a.cloneNode(true);`)
	Priced :: struct {
		source: string,
		least:  int,
	}
	for p in ([?]Priced {
		{"document.title", MANY}, {"a.firstElementChild", MANY}, {"a.lastElementChild", MANY}, {"first.nextElementSibling", MANY}, {"last.previousElementSibling", MANY},
		{"first.compareDocumentPosition(last)", MANY}, {"w.nextNode()", MANY}, {"a.children.length", MANY},
		{"a.childNodes.length", MANY}, {"document.getElementById('none')", MANY}, {"typeof nothing", MANY}, {"form.elements.length", MANY},
		{"a.textContent", MANY}, {"document.querySelector('p')", MANY}, {"document.querySelectorAll('p')", MANY}, 
		{"b.append(a)", MANY}, {"b.append(copy)", MANY}, {"copy.remove()", MANY}, {"copy.innerHTML", MANY}, {"copy.innerHTML = ''", MANY}, {"a.normalize()", MANY},
		{"document.documentElement.append('')", 1},
		{"for (var i = 0; i < 1000; i++) setTimeout(f)", 100_000}, {"clearTimeout(5)", 100},
		{"for (var i = 0; i < 4000; i++) b.addEventListener('x', () => {})", 1_000_000}, {"b.addEventListener('x', f)", 1000}, {"b.removeEventListener('x', f)", 1000},
		{"b.dispatchEvent(e)", 4000},
		{"var s = 'x'.repeat(100000), x = document.createElement('p'); x.append(s, s, s)", 1}, {"x.normalize()", 300_000 / 64}, {"x.firstChild.splitText(200000)", 200_000 / 64},
	}) {
		before := the_dom.vm.fuel
		got := run(p.source)
		spent := int(before - the_dom.vm.fuel)
		testing.expectf(t, got == "" && the_dom.ended == .None && spent >= p.least, "%s: %d of %d %s", p.source, spent, p.least, got)
	}
	free_all(context.temp_allocator)
}

// When the page is nearly full, a text is either right or not there.
@(test)
dom_keeps_texts_apart :: proc(t: ^testing.T) {
	texts := the_page
	for room in 0 ..< 420 {
		open(`<!DOCTYPE html><p id=p class=a>`)
		read()
		run("var p = document.getElementById('p'), i = document.implementation")
		texts = the_page
		all_bytes := texts.d.bytes
		texts.d.bytes = all_bytes[:texts.d.used + room]
		got := run(`function tell(f) { try { f() } catch (e) { if (e.name != 'RangeError') console.log(e) } }
			function same(a, b) { if (a !== b) console.log(a, b) }
			var one = 'ä'.repeat(20), two = 'ö'.repeat(30), three = 'ü'.repeat(25);
			tell(() => { var t = i.createDocumentType(one, two, three); same(t.name, one); same(t.publicId, two); same(t.systemId, three) });
			tell(() => { var t = i.createDocumentType('abc'.repeat(20), two, three); same(t.name, 'abc'.repeat(20)); same(t.publicId, two); same(t.systemId, three) });
			tell(() => { var t = document.createProcessingInstruction(one, two); same(t.target, one); same(t.data, two) });
			tell(() => { p.setAttribute('a-long-name-for-an-attribute', two); same(p.getAttribute('a-long-name-for-an-attribute'), two) });
			tell(() => { p.classList.add(one, two); same(p.className, 'a ' + one + ' ' + two) });
			tell(() => { p.classList.contains(one) && p.classList.replace(one, three) && same(p.className, 'a ' + three + ' ' + two) });
			tell(() => { p.dataset.someOtherName = three; same(p.dataset.someOtherName, three) });
			tell(() => { p.innerText = one + '\n' + two; same(p.textContent, one + two) });
			tell(() => { p.replaceChildren(one, two, three); same(p.textContent, one + two + three) });
			tell(() => { if (!p.firstChild || p.firstChild.data !== one) return; p.firstChild.replaceData(3, 5, two); same(p.firstChild.data, one.slice(0, 3) + two + one.slice(8)) })`)
		texts.d.bytes = all_bytes
		testing.expectf(t, got == "", "%d bytes: %s", room, got)
		if got != "" {
			break
		}
	}
	free_all(context.temp_allocator)
}

// A Proxy of a node is no node.
@(test)
dom_takes_no_proxy :: proc(t: ^testing.T) {
	all(t, {
		{`var a = document.getElementById('a'), p = new Proxy(a, {}); function name(f) { try { f(); return 'nothing' } catch (e) { return e.name } }
			console.log(name(() => p.firstChild), name(() => a.appendChild(p)), name(() => Reflect.get(a, 'id', p)), name(() => new Proxy(new Event('x'), {}).type), name(() => a.dispatchEvent(new Proxy(new Event('x'), {}))))`, "TypeError TypeError TypeError TypeError TypeError;"},
	})
}

// What scripts are told of an address is what `new URL` says of it.
@(test)
dom_resolves_as_scripts_do :: proc(t: ^testing.T) {
	all(t, {
		{`var a = document.createElement('a'), b = document.createElement('base'); function on(h, base) { a.href = h; b.remove(); if (base !== undefined) { b.href = base; document.head.append(b) } return a.href }
			for (var h of ['//0x7f.1/x', 'HTTP://EXAMPLE.org:80/a b?ü#ö', '../../q', 'http://u:p@h.org:8/x', '?', '#', 'mailto:a@b.c', '\\\\h.org\\x', ' a\tb ', '%zz', 'data:,x', 'https:x', 'file:///c/../d'])
				if (on(h) !== new URL(h, document.URL).href) console.log(h, a.href)`, ""},
		{`for (var base of ['/x/y/', 'http://[::1]:80/a/b', 'http://1.2.3.999/']) { var from; try { from = new URL(base, document.URL).href } catch (e) { from = document.URL } if (on('c', base) !== new URL('c', from).href) console.log(base, a.href) }`, ""},
		{`b.remove(); a.href = 'http://u:p@h.org:8/x'; console.log(a.host, a.hostname, a.port, a.origin, a.pathname, a.protocol)`, "h.org:8 h.org 8 http://h.org:8 /x http:;"},
		{`a.href = 'http://a b/'; console.log(a.href, a.host, a.protocol)`, "http://a b/  :;"},
		{`a.href = 'mailto:x@y.z'; console.log(a.origin, a.host, a.pathname)`, "null  x@y.z;"},
		{`a.href = 'x'.repeat(9000); console.log(a.href.length)`, "9000;"},
		{`location = '//0x7f.1:443/'; location = '//0x7f.1:80/'`, "go https://127.0.0.1/;go https://127.0.0.1:80/;"},
	})
}

// What is in the content of a <template> counts for how deep the page is.
@(test)
dom_is_not_too_deep :: proc(t: ^testing.T) {
	all(t, {
		{`var t = document.createElement('template'), n = 1; try { for (; n < 2000; n++) { var u = document.createElement('template'); u.content.append(t); t = u } } catch (e) { console.log(e.name, n) }`,
			"HierarchyRequestError 256;"},
		{`t = document.createElement('p'), n = 1; try { for (; n < 2000; n++) { u = document.createElement('p'); u.append(t); t = u } } catch (e) { console.log(e.name, n) }`,
			"HierarchyRequestError 512;"},
	})
}

// -- Chance --

/*
What a page can do to the tree, in an order that no person would think of, and most of all while something of ours goes on:
in listeners, in filters of a TreeWalker, in handlers and in scripts that are put into the page. Each node that was made has a
mark, as an attribute or as its text, and the same as a property of its wrapper: a freed node whose place another one got
would have the wrong one.
*/
@(private="file")
CHANCE :: `
var seed = SEED, held = [], count = 0, depth = 0, steps = 0;
function r(n) { seed = Math.imul(seed ^ seed >>> 15, 0x2c1b3c6d) + 0x1b873593 | 0; return (seed >>> 8) % n }
function pick(a) { return a[r(a.length)] }
var tags = ['div', 'p', 'b', 'i', 'li', 'ul', 'span', 'section', 'template', 'table', 'td', 'svg', 'x-y', 'select', 'option', 'slot', 'slot'];
var classes = ['a', 'b', 'c', 'd', 'a b', 'b c d', ''];
function mark(n) {
	var m = ++count;
	n.m = m;
	if (n.nodeType == 1) n.setAttribute('m', m); else if (n.nodeType == 3 || n.nodeType == 8) n.data = 't' + m;
	return n;
}
function check(n) {
	if (!n || n.m === undefined) return;
	var is = n.nodeType == 1 ? n.getAttribute('m') : n.nodeType == 11 ? n.m : parseInt(n.data.slice(1)); // as normalize() joins texts
	if (is != n.m) throw new Error('mark ' + n.m + ' has ' + is);
}
function make() {
	var n, k = r(9);
	if (k < 5) n = document.createElement(pick(tags));
	else if (k < 7) n = document.createTextNode('');
	else if (k == 7) n = document.createComment('');
	else n = document.createDocumentFragment();
	mark(n);
	if (r(3) == 0) n.addEventListener(pick(['x', 'y']), listen, r(2) == 0);
	if (r(6) == 0 && n.nodeType == 1) n.setAttribute('onx', 'act(); return false');
	keep(n);
	return n;
}
function keep(n) { if (n) { if (held.length < 40) held.push(n); else held[r(40)] = n } }
function listen(e) { act(); check(e.target); check(e.currentTarget); act(); if (r(5) == 0) e.stopPropagation(); if (r(4) == 0) e.currentTarget.removeEventListener(e.type, listen) }
function any() {
	if (r(3) == 0 && document.body) {
		var all = document.getElementsByTagName('*');
		return all[r(all.length)];
	}
	return held.length ? pick(held) : document.body;
}
function markup(d) {
	var s = '', n = r(4) + 1;
	for (var i = 0; i < n; i++) {
		var t = pick(tags);
		s += '<' + t + ' m=' + (++count) + ' class="' + pick(classes) + '"' + (r(5) ? '' : ' onx=act()') + '>' + (r(2) ? 'w' : '') + (d ? markup(d - 1) : '') + (r(4) ? '</' + t + '>' : '');
	}
	return s;
}
var shades = [':host { color: red } ::slotted(.a) { color: blue } .b { width: 30px }', ':host(.a) { display: block; --v: blue } slot { font-size: 20px } b { color: var(--v) }',
	':host-context(.b) .a { color: green } ::slotted(*) { padding: 1px !important } div > slot::slotted(b) { margin: 2px }', ':host > * { border: 1px solid } i + slot::slotted(:not(.c)) { color: red } :host b { display: none }',
	'slot[name=a]::slotted(li) { display: block } :first-child { color: blue } :host(:first-child) .c { width: 9px }', ''];
function shade() { return '<style>' + pick(shades) + '</style>' + markup(1) + (r(3) ? '<slot m=' + (++count) + '>w</slot>' : '') + (r(3) ? '<p m=' + (++count) + '><slot name=a m=' + (++count) + '></slot></p>' : '') }
function act() {
	if (depth > 3 || ++steps > 3000) return;
	depth++;
	try { step(any(), any()) } catch (e) { if (!(e instanceof DOMException) && !(e instanceof TypeError) && !(e instanceof RangeError)) { depth = 0; throw e } }
	depth--;
}
function step(a, b) {
	check(a); check(b);
	if (r(6) == 0) { for (var x of document.querySelectorAll('*')) x.attributes.length && x.attributes[0]; x = null } // wrappers that nobody has any more
	if (r(3) == 0) soon(r(r(2) ? 12 : 200));
	switch (r(50)) {
	case 0: case 1: case 2: a.appendChild(make()); break;
	case 3: case 4: a.appendChild(b); break;
	case 5: a.insertBefore(b, a.childNodes[r(4)] || null); break;
	case 6: case 7: a.remove(); break;
	case 8: if (a != document.documentElement && a != document.body) a.innerHTML = markup(2); break;
	case 9: a.insertAdjacentHTML(pick(['beforebegin', 'afterbegin', 'beforeend', 'afterend']), markup(1)); break;
	case 10: case 11: keep(a.cloneNode(r(2) == 0)); held[held.length - 1].m = undefined; break;
	case 12: a.replaceWith(make(), b, 'q'); break;
	case 13: a.replaceChildren(...[b, make()].slice(r(2))); break;
	case 14: a.className = pick(classes); break;
	case 15: a.classList.toggle(pick(['a', 'b', 'c'])); break;
	case 16: a.setAttribute(pick(['class', 'title', 'id', 'data-k', 'style']), pick(['a', 'u', 'x', 'color: red', 'display: none'])); break;
	case 17: a.removeAttribute(pick(['class', 'title', 'id', 'onx'])); break;
	case 18: case 19: case 20: a.dispatchEvent(new Event(pick(['x', 'y']), {bubbles: r(4) != 0, cancelable: true})); break;
	case 21: gc(); break;
	case 22: held.splice(r(held.length), 1 + r(8)); break;
	case 23: for (var n of a.querySelectorAll(pick(['.a', 'b + *', ':not(.b)', 'li:first-child', '#x, div > p', ':has(b)']))) { check(n); if (r(5) == 0) act() } break;
	case 24:
		var w = document.createTreeWalker(a, -1, n => { check(n); if (r(4) == 0) act(); return 1 + r(3) }), k = 0;
		while (k++ < 12 && check(w[pick(['nextNode', 'nextNode', 'nextNode', 'previousNode', 'parentNode', 'firstChild', 'lastChild', 'nextSibling', 'previousSibling'])]()));
		break;
	case 25: var s = document.createElement('script'); s.textContent = 'act(); act()'; a.appendChild(s); break;
	case 26: for (var n = a.firstChild, k = 0; n && k++ < 20; n = n.nextSibling) { check(n); if (r(3) == 0) act() } break;
	case 27: if (a != document.documentElement && a != document.body) a.outerHTML = markup(0); break;
	case 28: a.normalize(); break;
	case 29: if (a.content) a.content.appendChild(b); break;
	case 30: a.addEventListener('x', act, {once: true}); break;
	case 31: if (a.nodeType == 1) a.textContent = r(2) ? 'text' : ''; break;
	case 32: var l = a.children; for (var i = 0; i < l.length && i < 20; i++) { check(l[i]); if (r(4) == 0) act() } break;
	case 33: a.setAttribute('onx', pick(['act()', 'this.remove()', 'gc(); act()', '}{'])); a.onx && a.onx(); break;
	case 34: a[pick(['before', 'after', 'replaceWith', 'append', 'prepend'])]({toString() { act(); soon(r(12)); return 'w' }}, 'v', b); break;
	case 35: if (a.nodeType == 1) { var o = a.attributes[r(a.attributes.length)], g = o.name, v = o.value; if (g == 'm') break; soon(r(12)); if (a.removeAttributeNode(o) != o || o.value !== v || o.name !== g) throw new Error('mark: attribute'); if (b.nodeType == 1) { soon(r(12)); b.setAttributeNode(o); if (b.getAttribute(g) !== v) throw new Error('mark: moved') } } break;
	case 36: var at = a.getRootNode(), p = [], e = new Event('z'), f = e => p = e.composedPath(); a.addEventListener('z', f); soon(r(20)); try { a.dispatchEvent(e) } finally { a.removeEventListener('z', f) } for (var top = at, at = a; at; at = at.assignedSlot || at.parentNode || at != top && at.host) if (p.shift() !== at) throw new Error('mark: path'); break;
	case 37: if (a.nodeType == 1) { var l = a.closest('*'), q = a.matches('.a'); if (l !== a || q !== a.classList.contains('a')) throw new Error('mark: closest') } break;
	case 38: var u = document.createElement('template'); mark(u); u.content.append(b); keep(u); if (r(2)) a.appendChild(u); break;
	case 41: case 42: case 43: var h = mark(a.attachShadow({mode: 'open'})); keep(h); h.innerHTML = shade(); break;
	case 44: case 45: if (a.shadowRoot) { keep(a.shadowRoot); if (r(3)) a.shadowRoot.appendChild(r(2) ? b : make()); else a.shadowRoot.innerHTML = shade() } break;
	case 46: a.slot = pick(['', 'a', 'b']); break;
	case 47: a.name = pick(['', 'a', 'b']); if (a.assignedNodes) for (var n of a.assignedNodes({flatten: r(2) == 0})) check(n); break;
	case 48: for (var s of document.querySelectorAll('*')) if (s.shadowRoot) { a = s.shadowRoot.firstElementChild; if (a && r(2)) { a.textContent = pick(shades); break } } break;
	case 49: a.addEventListener('slotchange', e => { check(e.target); if (r(3) == 0) act() }); break;
	case 40: var g = pick([new Image(r(9)), a]); g.src = pick(['x', 'bad', 'slow']); g.onload = g.onerror = () => { if (r(2)) act() }; g.complete; break;
	case 39: a.style[pick(['color', 'display', 'margin', 'marginLeft'])] = {toString() { if (r(3) == 0) act(); soon(r(12)); return pick(['', 'none', 'red', '1px', '1px 2px']) }}; break;
	}
}
function look() {
	var w = document.createTreeWalker(document), n;
	while (n = w.nextNode()) check(n);
	held.forEach(check);
}
`

// Overwrites what is about to be freed, so that whoever still has it notices. Then the collector goes on as always.
@(private="file")
spoil :: proc "contextless" (vm: ^js.VM, user_ptr: rawptr) {
	dom_sweep(vm, user_ptr)
	for at := u32(1); at < vm.frontier; {
		h := (^js.Header)(vm.heap[int(at) * js.GRANULE:])
		if .Marked not_in h.flags && (h.kind == .Host || h.kind == .Array || h.kind == .Object) {
			for &byte in ([^]u8)(h)[size_of(js.Header):int(h.size) * js.GRANULE] {
				byte = 0xDD
			}
		}
		at += h.size
	}
}

@(private="file")
dom_sweep: proc "contextless" (vm: ^js.VM, user_ptr: rawptr)

// soon(n): the next collection comes when n more pieces of memory are in use, so in the middle of what is called next.
@(private="file")
soon :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	n := js.to_int32(vm, js.arg(args, 0)) or_return
	vm.bins, vm.bins_used = {}, 0
	vm.limit = min(vm.frontier + u32(max(n, 0)), vm.granules)
	return js.UNDEFINED, true
}

@(private="file")
open_spoilt :: proc(text: string, seed := u64(1), size := len(memory)) {
	open(text, seed, size)
	dom_sweep = the_dom.vm.host_sweep
	the_dom.vm.host_sweep = spoil
	js.vm_define_native(&the_dom.vm, the_dom.vm.global, "gc", gc)
	js.vm_define_native(&the_dom.vm, the_dom.vm.global, "soon", soon)
}

@(private="file")
gc :: proc "contextless" (vm: ^js.VM, this: js.Value, args: []js.Value) -> (result: js.Value, ok: bool) {
	js.vm_gc(vm)
	return js.UNDEFINED, true
}

// The links between nodes fit, and no wrapper is of a node that is gone.
@(private="file")
tree_is_whole :: proc(d: ^html.Document) -> string {
	for id := html.Id(1); int(id) < d.node_count; id += 1 {
		n := &d.nodes[id]
		if n.kind == .Free {
			if the_dom.wrappers[id] != nil {
				return fmt.tprintf("%d is free and has a wrapper", id)
			}
			continue
		}
		if n.shadow != 0 && html.host_of(d, n.shadow) != id {
			return fmt.tprintf("the shadow tree %d is not that of %d", n.shadow, id)
		}
		if slot := &d.nodes[n.slot]; n.slot != 0 && (!html.is_slot(slot) || slot.content == 0 || d.nodes[slot.content].slot != n.slot || html.host_of(d, html.root_of(d, n.slot)) != n.parent) {
			return fmt.tprintf("%d is in %d, which is no slot for it", id, n.slot)
		}
		if html.is_slot(n) && n.content != 0 && d.nodes[n.content].slot != id {
			return fmt.tprintf("the slot %d has %d, which is not in it", id, n.content)
		}
		before := html.Id(0)
		for at := n.first; at != 0; at = d.nodes[at].next {
			if one := &d.nodes[at]; one.kind == .Free || one.parent != id || one.before != before {
				return fmt.tprintf("%d in %d is %v, in %d, after %d", at, id, one.kind, one.parent, one.before)
			}
			before = at
		}
		if n.last != before {
			return fmt.tprintf("the last of %d is %d, not %d", id, n.last, before)
		}
	}
	return ""
}

// The same tree in another page, which makes all of its looks from the start
@(private="file")
page_copy :: proc(to, from: ^page.Page) {
	nodes, attrs, bytes := to.d.nodes, to.d.attrs, to.d.bytes
	to.d = from.d
	to.d.nodes, to.d.attrs, to.d.bytes = nodes, attrs, bytes
	copy(nodes, from.d.nodes[:from.d.node_count])
	copy(attrs, from.d.attrs[:from.d.attr_count])
	copy(bytes, from.d.bytes[:from.d.used])
	to.has_page, to.parser.over = true, from.parser.over
	to.c.scripts = from.c.scripts
	to.pointed = from.pointed
}

@(private="file")
DOM_ROUNDS :: #config(DOM_ROUNDS, 60)
@(private="file")
DOM_FIRST :: #config(DOM_FIRST, 0)

@(test)
dom_survives_chance :: proc(t: ^testing.T) {
	other := page_new()
	defer free(other)
	counts: [css.Changed]int
	ended := 0
	for round in DOM_FIRST ..< DOM_FIRST + DOM_ROUNDS {
		free_all(context.temp_allocator)
		dice := Dice{u64(round) * 0x9E37_79B9 + 1} // so that one round can be done alone
		text := strings.builder_make(context.temp_allocator)
		strings.write_string(&text, "<!DOCTYPE html><body>")
		for _ in 0 ..< 1 + roll(&dice, 6) { // so that much happens while the parser is not through
			fmt.sbprintf(&text, "%s<script>act(); act(); act()</script>", tree_make(&dice, 1 + roll(&dice, 8)))
		}
		sheet := style_sheet_make(&dice, 4 + roll(&dice, 30), round % 2 == 0, round % 4 > 1)
		// With little memory, collections come by themselves in the middle of anything, and some scripts end early.
		open_spoilt(strings.to_string(text), u64(round), (260 + round % 64) << 10 if round % 4 == 1 else len(memory))
		p := the_page
		page.style_begin(p, PAGE_WIDE, PAGE_HIGH)
		css.sheet_add(&p.c, sheet)
		all_nodes := p.d.nodes
		if round % 3 == 0 {
			p.d.nodes = p.d.nodes[:200 + roll(&dice, 200)] // which are soon full
		}
		defer p.d.nodes = all_nodes
		source, _ := strings.replace(CHANCE, "SEED", fmt.tprint(round * 7919 + 1), 1, context.temp_allocator)
		dom.script_run(the_dom, {}, source, "chance")
		fine := proc(t: ^testing.T, round, step: int) -> bool {
			said := strings.to_string(said)
			broken := tree_is_whole(&the_page.d)
			testing.expectf(t, broken == "" && !strings.contains(said, "mark"), "round %d, step %d: %s %s", round, step, broken, said)
			return broken == "" && !strings.contains(said, "mark")
		}
		for step := 0; ; step += 1 {
			_, waits := dom.read_on(the_dom)
			if !fine(t, round, step) {
				return
			}
			if !waits {
				break
			}
		}
		dom.read_end(the_dom)
		page.trees_give(p, adds = true)
		page.lay(p)
		for step in 0 ..< 25 {
			dom.pictures_tell(the_dom)
			dom.script_run(the_dom, {}, "steps = 0; for (var i = 0; i < 3; i++) act(); look()", "step")
			if the_dom.vm.error != .None {
				ended += 1
				break
			}
			if !fine(t, round, step) {
				return
			}
			page.room_make(p)
			page_copy(other, p)
			if the_dom.trees_due && !page.trees_give(p, adds = false) {
				page.style_begin(p, PAGE_WIDE, PAGE_HIGH)
				css.sheet_add(&p.c, sheet)
				page.trees_give(p, adds = true)
			}
			the_dom.trees_due = false
			counts[page.restyle(p, 0)] += 1
			page.style_begin(other, PAGE_WIDE, PAGE_HIGH)
			css.sheet_add(&other.c, sheet)
			page.trees_give(other, adds = true)
			page.lay(other)
			if what := page_differs(p, other); what != "" {
				testing.expectf(t, false, "round %d, step %d: %s\n%s\n%s", round, step, what, strings.to_string(text), sheet)
				return
			}
		}
		// Nothing holds what is not in the page any more, so all of that has to go.
		if the_dom.vm.error == .None {
			clock = 1
			dom.script_run(the_dom, {}, "act = () => {}", "end")
			dom.pictures_came(the_dom)
			for dom.pictures_tell(the_dom) {}
			dom.script_run(the_dom, {}, "held = []; gc()", "end")
			js.vm_gc(&the_dom.vm)
			left := 0
			for id := html.Id(1); int(id) < p.d.node_count; id += 1 {
				top := id
				for {
					n := &p.d.nodes[top]
					up := n.content if n.kind == .Fragment else n.parent // out of a <template>
					if up == 0 {
						break
					}
					top = up
				}
				left += int(p.d.nodes[id].kind != .Free && top != html.ROOT)
			}
			testing.expectf(t, left == 0, "round %d: %d nodes are left over", round, left)
		}
	}
	testing.expectf(t, ended < DOM_ROUNDS / 2 && counts[.Places] > DOM_ROUNDS, "%d of %d ended early, %v", ended, DOM_ROUNDS, counts)
	when DOM_ROUNDS > 100 {fmt.eprintln(ended, counts)}
}

// Names in a handler are those of the element, its form and the document before those of the page.
// https://html.spec.whatwg.org/multipage/webappapis.html#getting-the-current-value-of-the-event-handler
@(test)
dom_handlers_have_scopes :: proc(t: ^testing.T) {
	all(t, {
		{`var title = 'page', b = document.getElementById('b'), name = 'n', id = 'page';
			b.setAttribute('onclick', "console.log(id, tagName, title === document.title, typeof querySelector, typeof appendChild)"); b.click()`, "b BUTTON false function function;"},
		{`b.setAttribute('onclick', "id = 'c'; title = 'here'; var action = 1; console.log(this === event.target, event.type)"); b.click(); console.log(id, b.id, title, b.title)`,
			"true click;page c page here;"},
		{`document.body.setAttribute('onresize', "console.log(typeof tagName, id, this === window)"); window.dispatchEvent(new Event('resize'))`, "undefined page true;"},
		{`var p = document.getElementById('p'); p.setAttribute('onclick', "console.log(nodeName, createElement('a').nodeName)"); p.click()`, "P A;"},
		{`b.id = 'b'; b.setAttribute('onclick', "with ({id: 'inner'}) { console.log(id) }"); b.click()`, "inner;"},
		{`f.mark = 'form'; b.setAttribute('onclick', "console.log(mark)"); b.click(); b.mark = 'own'; b.click()`, "form;own;"},
	}, `<!DOCTYPE html><title>T</title><form id=f><button id=b>x</button></form><p id=p></p>`)
}

// Each way in which a text of the page becomes a script, with a policy that allows none of them, and with one that does.
@(test)
dom_follows_the_policy :: proc(t: ^testing.T) {
	defer policy = ""
	PAGE :: `<!DOCTYPE html><title>T</title><body onclick="console.log('body')"><script>console.log('inline')</script><script nonce=n>var a = document.createElement('p'),
		b = document.createElement('script'), c = document.createElement('div');
		a.setAttribute('onclick', "console.log('attribute')"); document.body.append(a); a.click();
		b.textContent = "console.log('made')"; document.body.append(b);
		c.innerHTML = "<p onclick=\"console.log('inner')\"></p>"; document.body.append(c); c.firstChild.click();
		console.log(document.body.onclick === null); a.click(); setTimeout("console.log('text')", 0);
		try { console.log(eval('1 + 1'), new Function('return 3')()) } catch (e) { console.log(e.name) }</script>`
	REFUSED :: "The site does not allow a script that stands in this page;"
	HANDLER :: "The site does not allow a handler in an attribute;"
	TIMER :: "The site does not allow a timer with a text as its script;EvalError;"
	for c in ([][2]string{
		{"", "inline;attribute;body;made;inner;body;false;attribute;body;2 3;text;link;"},
		{"script-src 'nonce-n'", REFUSED + HANDLER + HANDLER + REFUSED + HANDLER + "true;" + TIMER},
		{"script-src 'nonce-n' 'unsafe-eval'", REFUSED + HANDLER + HANDLER + REFUSED + HANDLER + "true;2 3;text;"},
		{"script-src-attr 'none'", "inline;" + HANDLER + HANDLER + "made;" + HANDLER + "true;2 3;text;link;"},
		{"script-src 'none'", REFUSED + REFUSED},
	}) {
		policy = c[0]
		open(PAGE)
		read()
		clock += 10
		for dom.timer_run(the_dom) {}
		testing.expect(t, dom.link_run(the_dom, " JavaScript:console.log(%27link%27)"))
		testing.expect(t, !dom.link_run(the_dom, "https://example.com/"))
		testing.expectf(t, strings.to_string(said) == c[1], "%q\n  says %q\n  not  %q", c[0], strings.to_string(said), c[1])
	}
	free_all(context.temp_allocator)
}

@(test)
dom_tells_what_the_user_does :: proc(t: ^testing.T) {
	open(`<!DOCTYPE html><form id=f><input id=i><button id=b>x</button></form>`)
	read()
	run(`var f = document.getElementById('f'), b = document.getElementById('b'), i = document.getElementById('i');
		b.addEventListener('click', e => { console.log(e instanceof MouseEvent, e.isTrusted, e.clientX, e.clientY, e.button, e.ctrlKey, e.shiftKey, e.view === window); e.preventDefault() });
		i.addEventListener('keydown', e => console.log(e.key, e.code, e.keyCode, e.altKey, e.repeat, e.bubbles));
		f.onsubmit = e => { console.log(e.submitter === b, e.constructor.name); return false }`)
	node :: proc(name: string) -> html.Id {return html.named(&the_page.d, name)}
	strings.builder_reset(&said)
	is_fine := dom.mouse_send(the_dom, node("b"), "click", {x = 3, y = 4.5, held = {.Control}})
	testing.expect(t, !is_fine && strings.to_string(said) == "true true 3 4.5 0 true false true;", strings.to_string(said))
	strings.builder_reset(&said)
	is_fine = dom.key_send(the_dom, node("i"), "keydown", {key = "Enter", code = "NumpadEnter", number = 13, held = {.Alt}, repeats = true})
	testing.expect(t, is_fine && strings.to_string(said) == "Enter NumpadEnter 13 true true true;", strings.to_string(said))
	strings.builder_reset(&said)
	is_fine = dom.submit_send(the_dom, node("f"), node("b"))
	testing.expect(t, !is_fine && strings.to_string(said) == "true SubmitEvent;", strings.to_string(said))
	free_all(context.temp_allocator)
}

// https://html.spec.whatwg.org/multipage/imagebitmap-and-animations.html#run-the-animation-frame-callbacks
@(test)
dom_has_frames :: proc(t: ^testing.T) {
	open(`<!DOCTYPE html>`)
	read()
	clock = 100
	run(`var a = requestAnimationFrame(at => { console.log('a', at > 100); requestAnimationFrame(() => console.log('next')) });
		var b = requestAnimationFrame(() => console.log('b')); requestAnimationFrame(() => console.log('c')); cancelAnimationFrame(b)`)
	strings.builder_reset(&said)
	testing.expect(t, !dom.timer_run(the_dom))
	due, has := dom.timer_due(the_dom)
	testing.expect(t, has && due > 100 && due <= 117)
	clock = due
	for dom.timer_run(the_dom) {}
	testing.expect(t, strings.to_string(said) == "a true;c;", strings.to_string(said))
	clock += 17
	for dom.timer_run(the_dom) {}
	testing.expect(t, strings.to_string(said) == "a true;c;next;", strings.to_string(said))

	// None while nobody can see the page
	run(`requestAnimationFrame(() => console.log('frame')); setTimeout(() => console.log('timer'), 20)`)
	strings.builder_reset(&said)
	due, has = dom.timer_due(the_dom, frames = false)
	testing.expect(t, has && due == clock + 20)
	clock += 100
	for dom.timer_run(the_dom, frames = false) {}
	testing.expect(t, strings.to_string(said) == "timer;", strings.to_string(said))
	for dom.timer_run(the_dom) {}
	testing.expect(t, strings.to_string(said) == "timer;frame;", strings.to_string(said))
	free_all(context.temp_allocator)
}

// An error of a script from another server says nothing of it to the page.
// https://html.spec.whatwg.org/multipage/webappapis.html#muted-errors
@(test)
dom_mutes_strangers :: proc(t: ^testing.T) {
	open(`<!DOCTYPE html>`)
	read()
	run(`onerror = (text, from, line, column, error) => { console.log(text, from === '', line, error === null); return true }`)
	for c in ([][2]string{
		{"https://example.com:8080/x.js", "Uncaught 7 false 1 false;"},
		{"https://example.com/x.js", "Script error. true 0 true;"},
		{"http://example.com:8080/x.js", "Script error. true 0 true;"},
	}) {
		strings.builder_reset(&said)
		dom.script_run(the_dom, {}, "throw 7", c[0])
		testing.expectf(t, strings.to_string(said) == c[1], "%s says %q", c[0], strings.to_string(said))
	}
	free_all(context.temp_allocator)
}

@(test)
dom_storage :: proc(t: ^testing.T) { // https://html.spec.whatwg.org/multipage/webstorage.html
	cases := [?]Case {
		{"localStorage.setItem('a', 1); console.log(localStorage.getItem('a'), typeof localStorage.a, localStorage.length)", "1 string 1;"},
		{"console.log(sessionStorage.getItem('a'), sessionStorage.length, localStorage === localStorage, localStorage === sessionStorage)", "null 0 true false;"},
		{"localStorage.b = {}; localStorage[7] = 'x'; console.log(Object.keys(localStorage).join(), localStorage.key(1), localStorage.key(3))", "7,a,b b null;"},
		{"console.log('b' in localStorage, 'c' in localStorage, localStorage.c, localStorage.b, JSON.stringify(localStorage))", "true false undefined [object Object] {\"7\":\"x\",\"a\":\"1\",\"b\":\"[object Object]\"};"},
		{"localStorage.a = 'longer than it was'; localStorage.setItem('b', ''); console.log(localStorage.a, localStorage.b === '', localStorage[7])", "longer than it was true x;"},
		{"localStorage.setItem('getItem', 'k'); console.log(typeof localStorage.getItem, localStorage.getItem('getItem')); localStorage.removeItem('getItem')", "function k;"},
		{"delete localStorage.b; localStorage.removeItem('none'); console.log(localStorage.length, localStorage.getItem('b'))", "2 null;"},
		{"localStorage.setItem('ключ', 'é€😀'); console.log(localStorage.getItem('ключ'), localStorage['ключ'].length)", "é€😀 4;"},
		{"try {localStorage.setItem('a', 'x'.repeat(300))} catch (e) {console.log(e.name, e instanceof DOMException, localStorage.a)}", "QuotaExceededError true longer than it was;"},
		{"localStorage.clear(); console.log(localStorage.length, localStorage.key(0), localStorage instanceof Storage, String(localStorage))", "0 null true [object Storage];"},
		{"try {localStorage.setItem('a')} catch (e) {console.log(e.name)}; try {new Storage()} catch (e) {console.log(e.name)}", "TypeError;TypeError;"},
	}
	open("<p>")
	read()
	for c in cases {
		testing.expect_value(t, run(c.source), c.says)
	}
	policy = "no store"
	defer policy = ""
	testing.expect_value(t, run("try {localStorage} catch (e) {console.log(e.name)}"), "SecurityError;")
}

// A script, and all that comes after it
@(private="file")
run_on :: proc(source: string) -> string {
	run(source)
	for dom.timer_run(the_dom) {}
	return strings.clone(strings.to_string(said), context.temp_allocator)
}

@(test)
dom_promises_after_listeners :: proc(t: ^testing.T) { // https://html.spec.whatwg.org/multipage/webappapis.html#clean-up-after-running-script
	open("<p>")
	read()
	testing.expect_value(t, run_on(`var log = console.log, n = document.createElement('p'), m = new MessageChannel(), y = new Uint8Array(4); m.port1.postMessage(y, [y.buffer]); log(y.length);
		m.port2.onmessage = e => { log(e.data.length); Promise.resolve().then(() => log('between')) }; m.port2.addEventListener('message', () => log('second'));
		n.addEventListener('two', () => Promise.resolve().then(() => log('after both'))); n.addEventListener('two', () => log('both')); n.dispatchEvent(new Event('two'));
		try { structuredClone(() => 1) } catch (e) { log(e.name, e.code, e instanceof DOMException) }`), "0;both;DataCloneError 25 true;after both;4;between;second;")
	free_all(context.temp_allocator)
}

@(test)
dom_indexed_db :: proc(t: ^testing.T) { // https://w3c.github.io/IndexedDB/
	open("<p>")
	read()
	for c in ([]Case {
		{`log = (...a) => console.log(...a.map(v => typeof v == 'object' && v && !(v instanceof Date) ? JSON.stringify(v) : v));
			done = r => new Promise((y, n) => { r.onsuccess = () => y(r.result); r.onerror = e => { e.preventDefault(); n(r.error) } });
			over = t => new Promise(y => { t.oncomplete = () => y('complete'); t.onabort = () => y('abort ' + t.error?.name) });
			var r = indexedDB.open('a', 3), db; r.onupgradeneeded = e => { log(e.oldVersion, e.newVersion, r.transaction.mode, r.readyState); db = r.result;
				var s = db.createObjectStore('people', {keyPath: 'id', autoIncrement: true}); s.createIndex('name', 'name.last'); s.createIndex('tags', 'tags', {multiEntry: true});
				s.createIndex('mail', 'mail', {unique: true}); db.createObjectStore('b'); log(db.objectStoreNames, db.objectStoreNames.contains('b'), s.indexNames.length) };
			r.onsuccess = () => log('open', db === r.result, db.version, db.name, r.transaction)`,
			`0 3 versionchange done;{"0":"b","1":"people"} true 3;open true 3 a null;`},
		{`(async () => { var t = db.transaction('people', 'readwrite'), s = t.objectStore('people');
			log(await done(s.add({name: {last: 'Z'}, tags: ['x', 'y', 'x'], mail: 1})), await done(s.add({name: {last: 'B'}, tags: ['y'], mail: 2})), await done(s.put({id: 10, name: {last: 'M'}, mail: 3})), await done(s.put({name: {last: 'B'}, when: new Date(5)})));
			log((await done(s.index('name').getAll())).map(p => p.id).join(), await done(s.index('tags').getAllKeys('y')), await done(s.index('tags').count()), await done(s.count(IDBKeyRange.bound(2, 10, true))));
			log((await done(s.get(11))).when.getTime(), await done(s.get(5)), await done(s.getKey(IDBKeyRange.lowerBound(2, true))), await done(s.index('mail').getKey(3)));
			log(await over(t)); try { s.get(1) } catch (e) { log(e.name) } })()`,
			"1 2 10 11;2,11,10,1 [1,2] 3 1;5 undefined 10 10;complete;TransactionInactiveError;"},
		{`(async () => { var t = db.transaction('people', 'readwrite'), s = t.objectStore('people');
			try { await done(s.add({id: 2})) } catch (e) { log(e.name) } try { await done(s.put({id: 1, mail: 2})) } catch (e) { log(e.name) }
			await done(s.put({id: 1, tags: ['z']})); log(await done(s.index('tags').getAllKeys()), await done(s.index('name').count()), await done(s.index('mail').count()));
			await done(s.delete(IDBKeyRange.upperBound(2))); log(await done(s.getAllKeys()), await done(s.index('tags').count())); t.abort(); log(await over(t));
			t = db.transaction(['people']); s = t.objectStore('people'); log(await done(s.getAllKeys()), await done(s.index('tags').getAllKeys()), await done(s.index('mail').getAllKeys()));
			try { s.clear() } catch (e) { log(e.name) } })()`,
			"ConstraintError;ConstraintError;[2,1] 3 2;[10,11] 0;abort undefined;[1,2,10,11] [1,1,2] [1,2,10];ReadOnlyError;"},
		{`walk = (source, range, way, step) => new Promise(y => { var out = []; source.openCursor(range, way).onsuccess = e => { var c = e.target.result; if (!c) return y(out.join());
				out.push(JSON.stringify(c.key) + ':' + c.primaryKey); step ? step(c, out.length) : c.continue() } });
			(async () => { var t = db.transaction('b', 'readwrite'), s = t.objectStore('b'); for (var k of [3, 'b', [1, 'x'], new Date(7), 'a', 1, new Uint8Array([9]), -2, [], 'aa', Infinity]) await done(s.put(0, k));
			log(await walk(s)); log(await walk(s, IDBKeyRange.bound('a', 'b', true, false), 'prev')); log(await walk(s, null, 'next', (c, n) => n < 3 ? c.advance(3) : n == 3 ? c.continue('b') : c.continue()));
			log(await walk(db.transaction('people').objectStore('people').index('tags'), null, 'nextunique')) })();
			(async () => { var i = db.transaction('people').objectStore('people').index('tags'); log(await walk(i, null, 'prevunique'), await walk(i, null, 'prev'), await walk(i, 'y', 'next', c => c.primaryKey < 2 ? c.continuePrimaryKey('y', 2) : c.continue())) })()`,
			`"y":1,"x":1 "y":2,"y":1,"x":1 "y":1,"y":2;-2:-2,1:1,3:3,null:Infinity,"1970-01-01T00:00:00.007Z":Thu Jan 01 1970 00:00:00 GMT+0000,"a":a,"aa":aa,"b":b,{}:[object ArrayBuffer],[]:,[1,"x"]:1,x;"b":b,"aa":aa;-2:-2,null:Infinity,"aa":aa,"b":b,{}:[object ArrayBuffer],[]:,[1,"x"]:1,x;"x":1,"y":1;`},
		{`(async () => { var t = db.transaction('people', 'readwrite'), s = t.objectStore('people'); await new Promise(y => s.openCursor().onsuccess = e => { var c = e.target.result; if (!c) return y();
				if (c.key == 10) c.delete(); else { var v = c.value; v.n = c.key * 2; c.update(v) } c.continue() });
			log((await done(s.getAll())).map(v => v.n), (await done(s.getAll(null, 2))).length); s.getAll().onsuccess = () => { throw new Error('mine') }; log(await over(t)); })()`,
			"[2,4,22] 2;Uncaught Error: mine (test:3);abort AbortError;"},
		{`var o = indexedDB.open('a', 4); db.onversionchange = e => { log('asked', e.oldVersion, e.newVersion) }; o.onblocked = () => { log('blocked'); db.close() };
			o.onupgradeneeded = e => { var s = o.transaction.objectStore('people'); s.name = 'folk'; s.deleteIndex('mail'); s.createIndex('two', ['id', 'n']); o.result.deleteObjectStore('b'); o.transaction.abort() };
			o.onerror = e => { log(o.error.name, o.result); var p = indexedDB.open('a'); p.onsuccess = () => { db = p.result; log(db.version, db.objectStoreNames, db.transaction('people').objectStore('people').indexNames.length) } }`,
			`asked 3 4;blocked;AbortError undefined;3 {"0":"b","1":"people"} 3;`},
		{`db.close(); (async () => { var o = indexedDB.open('a', 5); o.onupgradeneeded = e => o.transaction.objectStore('people').createIndex('one', 'n', {unique: true}); db = await done(o); log(await done(db.transaction('people').objectStore('people').index('one').getAllKeys()));
			log(await indexedDB.databases()); try { await done(indexedDB.open('a', 2)) } catch (e) { log(e.name) } db.close(); var x = indexedDB.deleteDatabase('a'); x.onsuccess = e => log(e.oldVersion, e.newVersion, x.result) })()`,
			`[];[{"name":"a","version":5}];VersionError;5 null undefined;`},
		{`var u = indexedDB.open('u'); u.onupgradeneeded = () => { u.result.createObjectStore('1'); u.result.createObjectStore('2') }; u.onsuccess = () => { var waits = true, n = 0, a = u.result.transaction('1').objectStore('1');
			(function go() { a.count().onsuccess = () => { if (waits && n++ < 50) go(); else { log('through', waits); u.result.close(); indexedDB.deleteDatabase('u') } } })();
			indexedDB.open('v').onsuccess = e => { e.target.result.close(); indexedDB.deleteDatabase('v'); u.result.transaction('2').objectStore('2').get(1).onsuccess = () => waits = false } }`, "through false;"},
		{`var f = indexedDB.open('f'); f.onupgradeneeded = () => { var s = f.result.createObjectStore('s', {autoIncrement: true}); s.add({p: 1}); s.add({p: 2}); s.createIndex('i', 'p', {unique: true}); s.add({p: 2}).onerror = e => { e.preventDefault(); log(e.target.error.name) }; s.add({p: 3}).onsuccess = e => log(e.target.result) };
			f.onsuccess = async () => { var s = f.result.transaction('s', 'readwrite').objectStore('s'); log(await done(s.index('i').getAllKeys())); f.result.close(); log(await done(indexedDB.deleteDatabase('f'))) }`, "ConstraintError;3;[1,2,3];undefined;"},
		{`log(indexedDB.cmp([1, 'a'], [1]), indexedDB.cmp('a', 5), indexedDB.cmp(-0, 0), IDBKeyRange.only(3).includes(3), IDBKeyRange.lowerBound(3, true).includes(3));
			for (var f of [() => indexedDB.cmp({}, 1), () => indexedDB.cmp(NaN, 1), () => indexedDB.cmp([, 1], 1), () => IDBKeyRange.bound(2, 1), () => indexedDB.open('x', 0), () => new IDBRequest, () => indexedDB.cmp('x'.repeat(5000), 1)]) try { f() } catch (e) { log(e.name) }`,
			"1 1 0 true false;DataError;DataError;DataError;DataError;TypeError;TypeError;DataError;"},
	}) {
		got := run_on(c.source)
		testing.expectf(t, got == c.says, "%s\n  says %q\n  not  %q", c.source, got, c.says)
	}
	testing.expect_value(t, base.live, 0)
	testing.expect_value(t, base.open, 0)
	testing.expect_value(t, base.count, 1) // the last id
	testing.expect_value(t, run_on(`var q = indexedDB.open('q'); q.onupgradeneeded = () => q.result.createObjectStore('s', {autoIncrement: true}); q.onsuccess = () => { var t = q.result.transaction('s', 'readwrite'), s = t.objectStore('s');
		for (var i = 0; i < 9; i++) s.put('x'.repeat(2e5)); t.onabort = () => log(t.error.name) }`), "QuotaExceededError;")
	testing.expect_value(t, base.open, 0)

	// The page goes in the middle of a transaction, and the next one finds what was there before.
	testing.expect_value(t, run_on(`q.result.transaction('s', 'readwrite').objectStore('s').put('kept').onsuccess = e => log(e.target.result)`), "1;")
	run(`var t = q.result.transaction('s', 'readwrite'), s = t.objectStore('s'); s.clear(); s.put('lost'); s.count().onsuccess = e => log(e.target.result)`)
	for dom.timer_run(the_dom) && !strings.contains(strings.to_string(said), "1;") {}
	testing.expect_value(t, base.open, 1)
	dom.close(the_dom)
	testing.expect_value(t, base.open, 0)
	testing.expect_value(t, base.live, 0)
	old := base
	base = {}
	open("<p>")
	base = old
	read()
	testing.expect_value(t, run_on(`var q = indexedDB.open('q'); q.onsuccess = () => q.result.transaction('s').objectStore('s').getAll().onsuccess = e => console.log(e.target.result.join())`), "kept;")
	free_all(context.temp_allocator)
}

// A page and its worker have the same databases, and wait for each other.
@(test)
dom_databases_in_workers :: proc(t: ^testing.T) {
	open("<p>")
	read()
	worker_begin("https://example.com:8080/w.js", "")
	run(`var log = console.log, o = indexedDB.open("a"), n = 0; o.onupgradeneeded = () => o.result.createObjectStore("s");
		o.onsuccess = () => { var t = o.result.transaction("s", "readwrite"), s = t.objectStore("s"); t.oncomplete = () => log("page is through"); (function go() { s.put(n, 1).onsuccess = () => n++ < 9 ? go() : 0 })() }`)
	for dom.timer_run(the_dom) && base.owner == nil {}
	dom.worker_run(the_worker, `var w = indexedDB.open("a"); w.onsuccess = () => { var t = w.result.transaction("s", "readwrite"), s = t.objectStore("s"); s.get(1).onsuccess = e => console.log("worker has", e.target.result); s.put("w", 2); t.oncomplete = () => console.log("worker is through") }`, "w.js")
	for _ in 0 ..< 200 {
		dom.timer_run(the_worker)
		dom.timer_run(the_dom)
		clock += 1
	}
	says(t, strings.to_string(said), "page is through;worker has 9;worker is through;")
	says(t, run_on(`o.result.transaction("s").objectStore("s").getAll().onsuccess = e => log(e.target.result)`), "9,w;")
	// One that is ended in the middle lets go.
	dom.worker_run(the_worker, `var l = w.result.transaction("s", "readwrite").objectStore("s"); l.clear(); (function go() { l.count().onsuccess = go })()`, "w.js")
	for _ in 0 ..< 9 {
		dom.timer_run(the_worker)
	}
	testing.expect(t, base.owner == the_worker && base.open == 1)
	dom.close(the_worker)
	testing.expect(t, base.owner == nil && base.open == 0 && base.live == 0)
	says(t, run_on(`o.result.transaction("s").objectStore("s").getAll().onsuccess = e => log(e.target.result)`), "9,w;")
	free_all(context.temp_allocator)
}

/*
https://w3c.github.io/webcrypto/, with the examples of https://www.rfc-editor.org/rfc/rfc4231#section-4.3 for HMAC,
https://www.rfc-editor.org/rfc/rfc5869#appendix-A.1 for HKDF, https://www.rfc-editor.org/rfc/rfc7914#section-11 for PBKDF2,
https://www.rfc-editor.org/rfc/rfc6979#appendix-A.2.5 for ECDSA and https://www.rfc-editor.org/rfc/rfc5903#section-8.1 for ECDH
*/
@(test)
dom_encrypts :: proc(t: ^testing.T) {
	open(``)
	read()
	run(`var log = console.log, S = crypto.subtle, hex = b => new Uint8Array(b).toHex(), un = Uint8Array.fromHex, text = s => new TextEncoder().encode(s), no = e => log(e.name)`)
	says(t, run(`log(isSecureContext, S === crypto.subtle, S instanceof SubtleCrypto); S.digest('sha-1', text('abc')).then(b => log(hex(b)));
		S.digest({name: 'SHA-256'}, text('abc').buffer).then(b => log(hex(b))); S.digest('MD5', text('a')).catch(no); S.digest('SHA-1', 'a').catch(no)`),
		"true true true;a9993e364706816aba3e25717850c26c9cd0d89d;ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad;NotSupportedError;TypeError;")
	says(t, run(`(async () => { var k = await S.importKey('raw', text('Jefe'), {name: 'hmac', hash: 'SHA-256'}, true, ['verify', 'sign']), d = text('what do ya want for nothing?');
		log(k.type, k.extractable, JSON.stringify(k.algorithm), k.usages.join(), k.algorithm === k.algorithm); var m = await S.sign('HMAC', k, d); log(hex(m));
		log(await S.verify('HMAC', k, m, d), await S.verify('HMAC', k, m, text('x')), JSON.stringify(await S.exportKey('jwk', k))) })().catch(e => log(e.message))`),
		"secret true {\"name\":\"HMAC\",\"hash\":{\"name\":\"SHA-256\"},\"length\":32} sign,verify true;" +
		"5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843;" +
		"true false {\"kty\":\"oct\",\"k\":\"SmVmZQ\",\"alg\":\"HS256\",\"key_ops\":[\"sign\",\"verify\"],\"ext\":true};")
	says(t, run(`(async () => { var k = await S.importKey('raw', un('0b'.repeat(22)), 'HKDF', false, ['deriveBits']);
		log(hex(await S.deriveBits({name: 'HKDF', hash: 'SHA-256', salt: un('000102030405060708090a0b0c'), info: un('f0f1f2f3f4f5f6f7f8f9')}, k, 336)));
		k = await S.importKey('raw', text('passwd'), 'PBKDF2', false, ['deriveBits', 'deriveKey']); var p = {name: 'PBKDF2', hash: 'SHA-256', salt: text('salt'), iterations: 1};
		log(hex(await S.deriveBits(p, k, 256))); var a = await S.deriveKey(p, k, {name: 'AES-GCM', length: 128}, true, ['encrypt']); log(hex(await S.exportKey('raw', a)), a.usages.join());
		await S.deriveBits(p, k, 7).catch(no); await S.deriveBits({...p, iterations: 0}, k, 8).catch(no); await S.exportKey('raw', k).catch(no) })().catch(e => log(e.message))`),
		"3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865;" +
		"55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc;55ac046e56e3089fec1691c22544b605 encrypt;OperationError;OperationError;NotSupportedError;")
	says(t, run(`(async () => { for (var name of ['AES-GCM', 'AES-CBC', 'AES-CTR']) { var k = await S.generateKey({name, length: 256}, false, ['encrypt', 'decrypt']);
			var p = {name, iv: new Uint8Array(name === 'AES-GCM' ? 12 : 16), counter: new Uint8Array(16), length: 64, additionalData: text('x')};
			for (var n of [0, 15, 16, 40]) { var d = new Uint8Array(n).fill(7), c = await S.encrypt(p, k, d), e = await S.decrypt(p, k, c); log(c.byteLength, hex(e) === hex(d)) }
			new Uint8Array(c)[c.byteLength - 1] ^= 1; await S.decrypt(p, k, c).then(b => log(b.byteLength), no); await S.exportKey('raw', k).catch(no) }
		})().catch(e => log(e.message))`),
		"16 true;31 true;32 true;56 true;OperationError;InvalidAccessError;16 true;16 true;32 true;48 true;OperationError;InvalidAccessError;0 true;15 true;16 true;40 true;40;InvalidAccessError;")
	says(t, run(`(async () => { var b64 = h => un(h).toBase64({alphabet: 'base64url', omitPadding: true}), E = {name: 'ECDSA', namedCurve: 'P-256'}, jwk = {kty: 'EC', crv: 'P-256',
			x: b64('60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6'), y: b64('7903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299'),
			d: b64('C9AFA9D845BA75166B5C215767B1D6934E50C3DB36E89B127B8A622B120F6721')};
		var k = await S.importKey('jwk', jwk, E, true, ['sign']), s = await S.sign({name: 'ECDSA', hash: 'SHA-256'}, k, text('sample')); log(hex(s));
		var p8 = await S.exportKey('pkcs8', k), again = await S.importKey('pkcs8', p8, E, true, ['sign']); log(p8.byteLength, (await S.exportKey('jwk', again)).d === jwk.d);
		delete jwk.d; var pub = await S.importKey('jwk', jwk, E, true, ['verify']), der = await S.exportKey('spki', pub), other = await S.importKey('spki', der, E, true, ['verify']);
		log(hex(der).slice(0, 54), await S.verify({name: 'ECDSA', hash: 'SHA-256'}, other, s, text('sample')), await S.verify({name: 'ECDSA', hash: 'SHA-256'}, other, s, text('test')));
		jwk.x = jwk.y; await S.importKey('jwk', jwk, E, true, ['verify']).catch(no); await S.sign({name: 'ECDSA', hash: 'SHA-256'}, pub, s).catch(no);
		await S.importKey('spki', der.slice(0, 90), E, true, []).catch(no); await S.importKey('raw', new Uint8Array(16), 'AES-GCM', true, ['sign']).catch(no) })().catch(e => log(e.message))`),
		"efd48b2aacb6a8fd1140dd9cd45e81d69d2c877b56aaf991c34d0ea84eaf3716f7cb1c942d657c41d436c7a1b6e29f65f3e900dbb9aff4064dc4ab2f843acda8;" +
		"138 true;3059301306072a8648ce3d020106082a8648ce3d03010703420004 true false;DataError;InvalidAccessError;DataError;SyntaxError;")
	says(t, run(`(async () => { for (var namedCurve of ['P-256', 'P-384']) { var E = {name: 'ECDH', namedCurve}, a = await S.generateKey(E, false, ['deriveBits', 'deriveKey']), b = await S.generateKey(E, true, ['deriveBits']);
			var one = await S.deriveBits({name: 'ECDH', public: b.publicKey}, a.privateKey, null), two = await S.deriveBits({name: 'ECDH', public: a.publicKey}, b.privateKey, 256);
			log(one.byteLength, hex(one).startsWith(hex(two)), a.publicKey.extractable, a.privateKey.extractable, a.publicKey.usages.length); await S.exportKey('pkcs8', a.privateKey).catch(no) }
		})().catch(e => log(e.message)); try { new CryptoKey() } catch (e) { no(e) }`),
		"TypeError;32 true true false 0;InvalidAccessError;48 true true false 0;InvalidAccessError;")
}

// https://www.w3.org/TR/web-animations-1/
@(test)
dom_animates :: proc(t: ^testing.T) {
	wait :: proc(source: string, ms: f64) -> string {
		run(source)
		for left := ms; left > 0; left -= 10 {
			clock += 10
			for dom.timer_run(the_dom) {}
		}
		return strings.clone(strings.to_string(said), context.temp_allocator)
	}
	open(`<style>#b { opacity: 0 }</style><p id=a><p id=b style="color: red">`)
	read()
	says(t, run(`var log = console.log, a = document.getElementById('a'), b = document.getElementById('b'), op = e => getComputedStyle(e).opacity;
		var x = b.animate([{opacity: 0}, {opacity: 0.5, offset: .5}, {opacity: 1}], {duration: 100, fill: 'forwards', id: 'me'});
		x.onfinish = e => log(e.type, e instanceof AnimationPlaybackEvent, e.currentTime, e.target === x); x.finished.then(y => log('finished', y === x, x.playState));
		log(x instanceof Animation, x.id, x.playState, op(b), b.getAttribute('style'), b.getAnimations()[0] === x, document.getAnimations().length, a.getAnimations().length)`),
		"true me running 1 color: red true 1 0;")
	says(t, wait("", 90), "")
	says(t, wait("", 20), "finished true finished;finish true 100 true;")
	says(t, run(`log(op(b), x.currentTime); x.oncancel = () => log('cancel'); x.cancel(); log(op(b), x.playState, x.currentTime, document.getAnimations().length)`), "1 100;0 idle null 0;")
	says(t, wait(`x.play(); x.finished.catch(e => log(e.name)); x.cancel()`, 10), "AbortError;cancel;cancel;")
	// Without a fill it is over as if it had never been. commitStyles keeps what was seen.
	says(t, wait(`b.animate({opacity: [0, 1]}, 30).finished.then(y => log('over', op(b))); log(op(b))`, 40), "0;over 0;")
	says(t, wait(`x = b.animate({opacity: [0, .25], '--x': ['a', 'b']}, {duration: 30, fill: 'both'}); x.finished.then(() => { x.commitStyles(); x.cancel(); log(b.getAttribute('style'), op(b)) })`, 40),
		"color: red; opacity: 0.25; --x: b; 0.25;")
	says(t, run(`b.removeAttribute('style'); x = b.animate({opacity: [.1, .2]}, {duration: 10, fill: 'both', direction: 'reverse'}); log(op(b)); var y = b.animate({opacity: .7}, {duration: 10, fill: 'both'}); log(op(b)); y.cancel(); log(op(b));
		x.effect.updateTiming({direction: 'alternate', iterations: 3}); log(op(b)); x.effect.target = a; log(op(b), op(a)); x.effect.setKeyframes([{opacity: .3}]); log(op(a)); x.effect = null; log(op(a), x.playState)`),
		"0.1;0.7;0.1;0.2;0 0.2;0.3;1 finished;")
	says(t, run(`x = b.animate([{opacity: .1}, {opacity: .9}], {duration: 100, iterations: Infinity}); log(op(b), x.effect.getComputedTiming().endTime); try { x.finish() } catch (e) { log(e.name) } x.pause(); x.currentTime = 80; log(x.playState, op(b)); x.currentTime = 120; log(op(b), x.effect.getComputedTiming().currentIteration); x.cancel()`),
		"0 Infinity;InvalidStateError;paused 0.9;0.1 1;")
	says(t, run(`log(JSON.stringify(new KeyframeEffect(a, {opacity: [0, 1, 0], left: '3px', easing: 'ease'}, 5).getKeyframes()));
		log(new KeyframeEffect(a, [{}, {}, {}, {offset: .9}, {}], {}).getKeyframes().map(k => k.computedOffset));
		for (var bad of [[{offset: 2}], 'x', [{offset: .5}, {offset: .1}]]) try { a.animate(bad) } catch (e) { log(e.name) }
		for (var bad of [{duration: -1}, {duration: 'x'}, {fill: 'x'}, {iterations: NaN}]) try { a.animate(null, bad) } catch (e) { log(e.name) }
		log(document.timeline === a.animate(null).timeline, typeof document.timeline.currentTime)`),
		`[{"offset":null,"computedOffset":0,"easing":"ease","composite":"auto","opacity":"0"},{"offset":null,"computedOffset":0.5,"easing":"ease","composite":"auto","opacity":"1"},{"offset":null,"computedOffset":1,"easing":"ease","composite":"auto","opacity":"0","left":"3px"}];0,0.3,0.6,0.9,1;TypeError;TypeError;TypeError;TypeError;TypeError;TypeError;TypeError;true number;`)
	// More than there is room for, of elements that are gone
	for _ in 0 ..< 10 {
		says(t, wait(`for (var i = 0; i < 100; i++) { var e = document.createElement('i'); a.append(e); e.animate({opacity: 0}, {fill: 'forwards'}); e.remove() } log(document.getAnimations().length < 300)`, 20), "true;")
	}
	free_all(context.temp_allocator)
}
// Against a plain list, with little room so that gaps are closed often.
@(test)
dom_base_by_chance :: proc(t: ^testing.T) {
	bytes: [2048]u8
	b := dom.Base{bytes = bytes[:]}
	is_there: [64]bool
	values: [64][40]u8
	sizes: [64]int
	state := u32(7)
	next :: proc(state: ^u32, most: int) -> int {
		state^ = state^ * 1664525 + 1013904223
		return int(state^ >> 8) % most
	}
	for round in 0 ..< 60_000 {
		k := next(&state, 64)
		key := [3]u8{u8(k / 9), u8(k * 7), 5}
		used := key[:2 + k % 2]
		for other in 0 ..< k { // some have the same bytes
			if string(used) == string([]u8{u8(other / 9), u8(other * 7), 5}[:2 + other % 2]) {
				k = other
			}
		}
		switch what := next(&state, 10); {
		case what < 6:
			value: [40]u8
			size := next(&state, 41)
			for &byte in value[:size] {
				byte = u8(next(&state, 256))
			}
			if dom.base_put(&b, used, value[:size]) {
				is_there[k], values[k], sizes[k] = true, value, size
			}
		case what < 9:
			if at, found := dom.base_find(&b, used); found {
				dom.base_remove(&b, at, at + 1)
				is_there[k] = false
			}
		case next(&state, 40) == 0:
			from := next(&state, b.count + 1)
			to := min(from + 5, b.count)
			for other in 0 ..< 64 {
				name := [3]u8{u8(other / 9), u8(other * 7), 5}
				at, found := dom.base_find(&b, name[:2 + other % 2])
				is_there[other] &&= !(found && at >= from && at < to)
			}
			dom.base_remove(&b, from, to)
		}
		count := 0
		for has, i in is_there {
			name := [3]u8{u8(i / 9), u8(i * 7), 5}
			if has {
				count += 1
				at, found := dom.base_find(&b, name[:2 + i % 2])
				if !testing.expectf(t, found, "%d is lost in round %d", i, round) {
					return
				}
				_, value := dom.base_entry(&b, at)
				if !testing.expectf(t, string(value) == string(values[i][:sizes[i]]), "%d is wrong in round %d", i, round) {
					return
				}
			}
		}
		if !testing.expectf(t, count == b.count, "%d and not %d in round %d", b.count, count, round) {
			return
		}
	}
	// As a file, whole and cut and with each bit wrong
	file: [4096]u8
	size := 0
	for i in 0 ..< b.count {
		size += copy(file[size:], dom.base_raw(&b, i))
	}
	again: [4096]u8
	copy(again[:], file[:size])
	r := dom.Base{bytes = again[:]}
	testing.expect(t, dom.base_open(&r, size) && r.count == b.count)
	for cut in 0 ..< size {
		copy(again[:], file[:size])
		dom.base_open(&r, cut)
	}
	for bit in 0 ..< size * 8 {
		copy(again[:], file[:size])
		again[bit / 8] ~= 1 << uint(bit % 8)
		if dom.base_open(&r, size) {
			for i in 0 ..< r.count {
				dom.base_entry(&r, i)
			}
		}
	}
}

// What a file has can be anything.
@(test)
dom_store_from_a_file :: proc(t: ^testing.T) {
	bytes: [64]u8
	s := dom.Store{bytes = bytes[:]}
	testing.expect(t, dom.store_put(&s, "key", "value"))
	testing.expect(t, dom.store_put(&s, "", ""))
	testing.expect(t, dom.store_is_whole(&s))
	whole := s.used
	for used in 1 ..< whole {
		s.used = used
		testing.expect_value(t, dom.store_is_whole(&s), used == 16)
	}
	s.used = whole
	for at in 0 ..< 8 {
		was := bytes[at]
		bytes[at] = 0xFF
		testing.expect(t, !dom.store_is_whole(&s))
		_, _, found := dom.store_find(&s, "")
		testing.expect(t, !found)
		bytes[at] = was
	}
	testing.expect(t, dom.store_remove(&s, "key"))
	testing.expect_value(t, s.used, 8)
}

@(test)
dom_cookie :: proc(t: ^testing.T) {
	open("<p>")
	read()
	testing.expect_value(t, run("console.log(document.cookie === '', navigator.cookieEnabled); document.cookie = 'a=b; Path=/'; console.log(document.cookie)"), "true true;a=b; Path=/;")
	testing.expect_value(t, run("console.log(document.implementation.createHTMLDocument('').cookie === '')"), "true;")
}
@(test)
dom_history :: proc(t: ^testing.T) {
	open(`<!DOCTYPE html><title>T</title><body>`)
	read()
	for c in ([]Case{
		{`console.log(history.length, history.state, history.scrollRestoration, history === window.history, history instanceof History)`, "1 null auto true true;"},
		{`var s = {a: [1]}; history.pushState(s, '', 'c?d#e'); s.a[0] = 2; console.log(location.href, history.length, history.state.a[0], history.state === history.state)`,
			"https://example.com:8080/a/c?d#e 2 1 true;"},
		{`history.replaceState(3, ''); console.log(location.pathname, history.length, history.state); history.pushState(4, '', null); console.log(location.hash, history.length)`,
			"/a/c 2 3;#e 3;"},
		{`for (var a of ['https://example.com/', 'http://example.com:8080/', '//other.example:8080/', 'https://a@example.com:8080/', 'data:,x', 'https://['])
			try { history.pushState(0, '', a); console.log('taken', a) } catch (e) { console.log(e.name) }`, strings.repeat("SecurityError;", 6, context.temp_allocator)},
		{`try { history.pushState(() => 1, '', '/no') } catch (e) { console.log(e.name, location.pathname, history.state) }`, "DataCloneError /a/c 4;"},
		{`try { history.pushState(1) } catch (e) { console.log(e.name) }`, "TypeError;"},
		{`history.back(); history.forward(); history.go(-2); history.go()`, "walk -1;walk 1;walk -2;walk 0;"},
		{`history.scrollRestoration = 'manual'; history.scrollRestoration = 'x'; console.log(history.scrollRestoration)`, "manual;"},
		{`onpopstate = e => console.log('pop', e.state, history.state, location.hash); addEventListener('hashchange', e => console.log(e.oldURL, e.newURL))`, ""},
	}) {
		said := run(c.source)
		testing.expectf(t, said == c.says, "%s\n  says %q\n  not  %q", c.source, said, c.says)
	}
	strings.builder_reset(&said)
	was := strings.clone(the_dom.address, context.temp_allocator)
	dom.moved(the_dom, was, 2)
	the_dom.address = "https://example.com:8080/a/c?d#f"
	js.vm_gc(&the_dom.vm)
	dom.moved(the_dom, was, 9)
	testing.expect_value(t, strings.to_string(said), "pop 3 3 #e;pop null null #f;https://example.com:8080/a/c?d#e https://example.com:8080/a/c?d#f;")
	// More of them than are kept
	testing.expect_value(t, run(`for (var i = 0; i < 40; i++) history.pushState(i, ''); console.log(history.state)`), "39;")
}
@(test)
dom_has_ranges :: proc(t: ^testing.T) {
	SAY :: `var a = document.getElementById('a'), b = document.getElementById('b'), i = a.querySelector('i'), r = document.createRange(), s = getSelection();
		var at = r => (r.startContainer.id || r.startContainer.nodeName) + r.startOffset + ' ' + (r.endContainer.id || r.endContainer.nodeName) + r.endOffset;`
	HOME :: `<!DOCTYPE html><title>T</title><body><div id=a>one<b id=b>täo<i>three</i>😀x</b>four</div><p id=p>last</p>`
	for c in ([]Case{
		{`console.log(at(r), r.collapsed, r instanceof AbstractRange)`, `#document0 #document0 true true;`},
		{`r.setStart(b.firstChild, 1); r.setEnd(b.lastChild, 2); console.log(r, at(r), r.commonAncestorContainer.id)`, `äothree😀 #text1 #text2 b;`},
		{`r.setStart(b.firstChild, 1); r.setEnd(a.lastChild, 2); var f = r.extractContents(), d = document.createElement('div'); d.append(f); console.log(a.innerHTML, d.innerHTML, at(r))`,
			`one<b id="b">t</b>ur <b id="b">äo<i>three</i>😀x</b>fo a2 a2;`},
		{`r.setStart(i.firstChild, 2); r.setEnd(a, 3); var f = r.cloneContents(); console.log(a.textContent, f.textContent, f.firstChild.outerHTML)`,
			`onetäothree😀xfour ree😀xfour <b id="b"><i>ree</i>😀x</b>;`},
		{`r.setStart(a.firstChild, 1); r.setEnd(i.firstChild, 1); r.deleteContents(); console.log(a.innerHTML, at(r))`, `o<b id="b"><i>hree</i>😀x</b>four a1 a1;`},
		{`r.selectNodeContents(i); r.surroundContents(document.createElement('u')); console.log(b.innerHTML, at(r)); r.setStart(a.firstChild, 1); r.insertNode(document.createElement('hr')); console.log(a.innerHTML.slice(0, 9))`,
			`täo<i><u>three</u></i>😀x I0 I1;o<hr>ne<b;`},
		// It goes along with the page.
		{`r.setStart(b.firstChild, 1); r.setEnd(a, 3); a.prepend('x', 'y'); b.firstChild.insertData(0, 'zz'); console.log(at(r)); b.firstChild.splitText(1); console.log(at(r)); a.normalize(); console.log(at(r)); b.remove(); console.log(at(r))`,
			`#text3 a5;#text2 a5;#text3 a3;a1 a2;`},
		{`r.selectNode(i); a.textContent = ''; console.log(at(r))`, `a0 a0;`},
		{`for (var f of [() => r.setStart(i, 9), () => r.setStart(document.doctype, 0), () => r.selectNode(document), () => r.compareBoundaryPoints(4, r), () => new StaticRange({}), () => s.getRangeAt(0)]) try { f(); console.log('no') } catch (e) { console.log(e.name) }`,
			`IndexSizeError;InvalidNodeTypeError;InvalidNodeTypeError;NotSupportedError;TypeError;IndexSizeError;`},
		{`s.selectAllChildren(i); console.log(s, s.type, s.rangeCount); s.setBaseAndExtent(a.lastChild, 2, i.firstChild, 3); console.log(s, s.direction, s.anchorOffset, s.focusOffset, s.containsNode(b, true), s.containsNode(b)); s.collapseToStart(); console.log(s.type, s.anchorOffset); s.empty(); console.log(s.rangeCount, s.anchorNode)`,
			`three Range 1;ee😀xfo backward 2 3 true false;Caret 3;0 null;`},
		{`var n = document.createNodeIterator(a, NodeFilter.SHOW_TEXT), o = ''; n.nextNode(); n.nextNode(); b.firstChild.remove(); while (n.nextNode()) o += n.referenceNode.data + ' '; n.previousNode(); console.log(o + n.referenceNode.data, n.pointerBeforeReferenceNode)`,
			`three 😀x four four true;`},
		{`var f = r.createContextualFragment('<script>console.log("ran")<\/script><b>x</b>'); console.log(f.childNodes.length); a.append(f)`, `2;ran;`},
	}) {
		open(HOME)
		read()
		run(SAY)
		said := run(c.source)
		testing.expectf(t, said == c.says, `%s\n  says %q\n  not  %q`, c.source, said, c.says)
	}
	// More than there is room for, and none of them in use
	testing.expect_value(t, run(`for (var i = 0; i < 5000; i++) document.createRange(); console.log('done')`), `done;`)
}

@(test)
dom_observes_changes :: proc(t: ^testing.T) {
	SAY :: `var say = l => console.log(l.map(r => r.type[0] + ' ' + (r.target.id || r.target.nodeName) + ' +' + [...r.addedNodes].map(n => n.nodeName) +
		' -' + [...r.removedNodes].map(n => n.nodeName) + ' ' + (r.previousSibling && r.previousSibling.nodeName) + ' ' + (r.nextSibling && r.nextSibling.nodeName) +
		(r.attributeName ? ' ' + r.attributeName : '') + ' ' + r.oldValue).join('|')), a = document.getElementById('a'), b = document.getElementById('b'), o = new MutationObserver(say);`
	open(`<!DOCTYPE html><title>T</title><body><div id=a class="x y"><p>one</p><p id=b>two</p></div>`)
	read()
	run(SAY)
	for c in ([]Case{
		{`o.observe(a, {childList: true}); a.append('x'); console.log('after'); b.append('not seen')`, "after;c a +#text - P null null;"},
		{`a.insertBefore(document.createElement('i'), b); a.lastChild.remove()`, "c a +I - P P null|c a + -#text P null null;"},
		{`a.append(b, 'z')`, "c a + -P I null null|c a +P,#text - I null null;"},
		{`a.append(a.lastChild)`, "c a + -#text P null null|c a +#text - P null null;"},
		{`a.innerHTML = '<b></b><u></u>'; console.log(a.childNodes.length)`, "2;c a + -P,I,P,#text null null null|c a +B,U - null null null;"},
		{`a.textContent = ''; a.textContent = ''; `, "c a + -B,U null null null;"},
		{`a.replaceChildren('q'); a.firstChild.replaceWith('r', 's')`, "c a +#text - null null null|c a + -#text null null null|c a +#text,#text - null null null;"},
		{`a.normalize(); console.log(a.childNodes.length)`, "1;c a + -#text #text null null;"},
		{`a.append('n'); console.log(o.takeRecords().length, o.takeRecords().length)`, "1 0;"},
		{`a.append('n'); o.disconnect(); a.append('n')`, ""},
		{`o.observe(a, {attributes: true, attributeOldValue: true}); a.id = 'a'; a.title = 't'; a.classList.add('z'); a.removeAttribute('title'); a.removeAttribute('title')`,
			"a a + - null null id a|a a + - null null title null|a a + - null null class x y|a a + - null null title t;"},
		{`o.observe(a, {attributeFilter: ['title']}); a.title = 'u'; a.lang = 'x'`, "a a + - null null title null;"},
		{`o.observe(document, {characterData: true, subtree: true, characterDataOldValue: true}); a.firstChild.data = 'new'; a.title = 'v'`,
			"c #text + - null null rs|a a + - null null title null;"},
		// Seen from two places, with one that wants the old value: one record
		{`o.disconnect(); o.observe(a, {attributes: true}); o.observe(document, {attributes: true, subtree: true, attributeOldValue: true}); a.title = 'w'`,
			"a a + - null null title v;"},
		// What an observer changes comes in the next round, and one that throws does not stop the others.
		{`o.disconnect(); var n = 0, p = new MutationObserver(() => { throw new Error('mine') }), q = new MutationObserver((l, me) => { console.log(me === q, l.length); if (n++ < 2) a.title = n });
			q.observe(a, {attributes: true}); p.observe(a, {attributes: true}); a.title = 's'; a.title = 's'`,
			"Uncaught Error: mine (test:1);true 2;Uncaught Error: mine (test:1);true 1;Uncaught Error: mine (test:1);true 1;"},
		{`p.disconnect(); q.disconnect(); for (var x of [undefined, {}, {subtree: true}, {attributes: false, attributeOldValue: true}, {characterData: false, characterDataOldValue: true, childList: true}, 3])
			try { o.observe(a, x); console.log('taken') } catch (e) { console.log(e.name) }`, strings.repeat("TypeError;", 6, context.temp_allocator)},
		{`try { new MutationObserver() } catch (e) { console.log(e.name) }; try { o.observe({}, {childList: true}) } catch (e) { console.log(e.name) }`, "TypeError;TypeError;"},
	}) {
		said := run(c.source)
		testing.expectf(t, said == c.says, "%s\n  says %q\n  not  %q", c.source, said, c.says)
	}
	// Collections in the middle of all that, which is when a node hangs on nothing
	open(`<!DOCTYPE html><title>T</title><body><div id=a></div>`, size = 3 << 20)
	read()
	run(SAY + `o = new MutationObserver(l => n += l.length); var n = 0; o.observe(document, {childList: true, subtree: true})`)
	testing.expect_value(t, run(`for (var i = 0; i < 3000; i++) { a.innerHTML = '<p>' + i + '<b>x</b></p>'; a.firstChild.replaceWith('t' + i, document.createElement('u')); a.prepend(a.lastChild);
		if (a.textContent != 't' + i || a.childNodes.length != 2) throw new Error('wrong at ' + i); if (i % 50 == 0) o.takeRecords() }; console.log('done')`), "done;")
	// An observer that nobody holds but its watch
	run(`(() => { new MutationObserver(() => console.log('still here')).observe(a, {attributes: true}) })()`)
	js.vm_gc(&the_dom.vm)
	testing.expect_value(t, run(`a.title = 1`), "still here;")
	run(`for (var i = 0; i < 1000; i++) new MutationObserver(() => 0).observe(document.createElement('p'), {attributes: true}); console.log('many')`)
}

// What a script says once a server has answered the call of that number
@(private="file")
answer :: proc(call: int, a: dom.Answer) -> string {
	strings.builder_reset(&said)
	a := a
	dom.answered(the_dom, calls[call], &a)
	return strings.clone(strings.to_string(said), context.temp_allocator)
}

@(private="file")
says :: proc(t: ^testing.T, got, wanted: string, loc := #caller_location) {
	testing.expectf(t, got == wanted, "\n  says %q\n  not  %q", got, wanted, loc = loc)
}

// https://streams.spec.whatwg.org/ has no examples with results, and web-platform-tests have all cases, so these are the
// usual ways to use a stream.
@(test)
dom_reads_streams :: proc(t: ^testing.T) {
	all(t, {
		{`var log = [], c, s = new ReadableStream({start(x) { c = x; x.enqueue('a'); console.log(this.pull !== undefined, x.desiredSize) }, pull() { console.log('pull') }, cancel(r) { console.log('cancel', r) }}, {highWaterMark: 2}); console.log(s.locked, String(s), String(c))`,
			"true 1;false [object ReadableStream] [object ReadableStreamDefaultController];pull;"},
		{`var r = s.getReader(); console.log(s.locked, r instanceof ReadableStreamDefaultReader); try { s.getReader() } catch (e) { console.log(e.name) } r.read().then(x => console.log(JSON.stringify(x))); r.read().then(x => console.log(JSON.stringify(x))); c.enqueue({b: 1})`,
			"true true;TypeError;pull;pull;{\"value\":\"a\",\"done\":false};{\"value\":{\"b\":1},\"done\":false};"},
		{`r.read().catch(e => console.log(e.name)); r.releaseLock(); r.closed.catch(e => console.log('closed', e.name)); s.cancel('why').then(x => console.log(x)); s.getReader().read().then(x => console.log(x.done))`,
			"pull;cancel why;TypeError;closed TypeError;true;undefined;"},
		{`(async () => { for await (var x of ReadableStream.from([1, Promise.resolve(2)])) console.log(x); var s = new ReadableStream({start(c) { c.enqueue(1); c.enqueue(2) }, cancel() { console.log('ends') }}); for await (var x of s.values({preventCancel: true})) break; console.log(s.locked); for await (var x of s) { console.log(x); break } console.log(s.locked) })()`,
			"1;2;false;2;ends;false;"},
		{`var c, s = new ReadableStream({start(x) { c = x }, cancel(r) { console.log('cancel', r.join()) }}), [a, b] = s.tee(); c.enqueue('x'); console.log(s.locked); a.getReader().read().then(x => { console.log(x.value); return b.getReader().read() }).then(x => console.log(x.value))`,
			"true;x;x;"},
		{`var [a, b] = ReadableStream.from('xy'.split('')).tee(); a.cancel(1).then(() => console.log('all')); (async () => { for await (var x of b) console.log(x) })()`, "x;y;all;"},
		{`c.error(new RangeError('no')); s = new ReadableStream({pull() { throw new RangeError('pull') }}); s.getReader().read().catch(e => console.log(e.message)); try { new ReadableStream({start() { throw 5 }}) } catch (e) { console.log(e) }`, "5;pull;"},
		{`var q = new ByteLengthQueuingStrategy({highWaterMark: 5}), n = new CountQueuingStrategy({highWaterMark: 1}); console.log(q.highWaterMark, q.size(new Uint8Array(3)), n.size(), n.size === new CountQueuingStrategy({highWaterMark: 2}).size); new ReadableStream({start(c) { c.enqueue(new Uint8Array(3)); console.log(c.desiredSize) }}, q)`,
			"5 3 1 true;2;"},
		{`for (const f of [() => new ReadableStream(null), () => new ReadableStream({pull: 1}), () => new ReadableStream({}, {highWaterMark: -1}), () => new CountQueuingStrategy({}), () => ReadableStream(), () => new ReadableStreamDefaultController, () => s.getReader({mode: 'byob'}), () => new ReadableStream({type: 'bytes'})]) try { f(); console.log('taken') } catch (e) { console.log(e.name) }`,
			"TypeError;TypeError;RangeError;TypeError;TypeError;TypeError;TypeError;TypeError;"},
		{`var sum = 0, i = 0; (async () => { for await (var x of new ReadableStream({pull(c) { i < 3000 ? c.enqueue([i++]) : c.close() }}, {highWaterMark: 200})) sum += x[0]; console.log(sum) })()`, "4498500;"},
	})
}

@(test)
dom_writes_streams :: proc(t: ^testing.T) {
	all(t, {
		{`var c, s = new WritableStream({start(x) { c = x }, write(x) { console.log('write', x) }, close() { console.log('close') }, abort(r) { console.log('abort', r) }}), w = s.getWriter(); console.log(s.locked, w.desiredSize, String(w), String(c), c.signal.aborted); w.write(1).then(() => console.log('written')); console.log(w.desiredSize); w.close().then(() => console.log('closed')); w.write(2).catch(e => console.log(e.name))`,
			"true 1 [object WritableStreamDefaultWriter] [object WritableStreamDefaultController] false;0;write 1;TypeError;close;written;closed;"},
		{`s = new WritableStream({start(x) { c = x; x.signal.onabort = () => console.log('signal', x.signal.reason) }, write() { return new Promise(() => {}) }, abort(r) { console.log('abort', r) }}); s.abort('why').then(() => console.log('done')); w = s.getWriter(); w.closed.catch(e => console.log('closed', e)); w.write(1).catch(e => console.log('write', e))`,
			"signal why;abort why;write why;done;closed why;"},
		{`ReadableStream.from(['a', 'b']).pipeThrough(new TransformStream({transform(x, c) { c.enqueue(x + x) }, flush(c) { c.enqueue('end') }})).pipeTo(new WritableStream({write(x) { console.log(x) }, close() { console.log('close') }})).then(() => console.log('piped'))`,
			"aa;bb;end;close;piped;"},
		{`var a = new AbortController; ReadableStream.from([1]).pipeTo(new WritableStream({write() { a.abort('stop') }, abort(r) { console.log('abort', r) }}), {signal: a.signal}).catch(e => console.log('failed', e))`, "abort stop;failed stop;"},
		{`(async () => { var t = new TextEncoderStream, w = t.writable.getWriter(); w.write('a\uD83D'); w.write(''); w.write('\uDE00'); w.write(5); w.write('\uD800'); w.close(); for await (var x of t.readable) console.log(x instanceof Uint8Array, x.join()) })()`,
			"true 97;true 240,159,152,128;true 53;true 239,191,189;"},
		{`(async () => { var t = new TextDecoderStream('UTF8', {fatal: false}), w = t.writable.getWriter(); console.log(t.encoding, t.fatal, t.ignoreBOM, String(t)); w.write(new Uint8Array([239, 187, 191, 65, 195])); w.write(new Uint8Array([169]).buffer); w.write(new Uint8Array([226, 130])); w.close(); for await (var x of t.readable) console.log(JSON.stringify(x)) })()`,
			"utf-8 false false [object TextDecoderStream];\"A\";\"é\";\"\uFFFD\";"},
		{`new Response; var t = new TextDecoderStream('utf-8', {fatal: true}), w = t.writable.getWriter(); w.write(new Uint8Array([255])).catch(e => console.log(e.name)); w.closed.catch(() => 0); t.readable.getReader().read().catch(e => console.log(e.name)); try { new TextDecoderStream('x') } catch (e) { console.log(e.name) }`,
			"RangeError;TypeError;TypeError;"},
		{`var n = 0; ReadableStream.from(function*() { for (var i = 0; i < 2000; i++) yield i }()).pipeThrough(new TransformStream).pipeTo(new WritableStream({write(x) { n += x }})).then(() => console.log(n))`, "1999000;"},
	})
}

@(test)
dom_fetches :: proc(t: ^testing.T) {
	all(t, {
		{`var h = new Headers({'X-B': ' 2 ', 'x-a': 1}); h.append('X-b', 3); console.log([...h].join('|'), h.get('x-B'), h.has('c'), h.get('c'), String(h))`,
			"x-a,1|x-b,2, 3 2, 3 false null [object Headers];"},
		{`h.delete('X-A'); h.set('x-b', 'é'); h.forEach((v, k, all) => console.log(k, v, all === h)); console.log([...new Headers([['a', 'b']]).keys()].join())`, "x-b é true;a;"},
		{`for (const [k, v] of [['a b', 1], ['a', 'x\ny'], ['', 1], ['a', '\u0100']]) try { h.append(k, v) } catch (e) { console.log(e.name) }`,
			"TypeError;TypeError;TypeError;TypeError;"},
		{`var r = new Request('x?y#z', {method: 'post', body: 'hi', headers: {Cookie: 'a', 'X-A': 'b'}}); console.log(r.url, r.method, [...r.headers].join('|'), r.mode, r.credentials, r.signal.aborted)`,
			"https://example.com:8080/a/x?y#z POST content-type,text/plain;charset=UTF-8|x-a,b cors same-origin false;"},
		{`try { new Request('x', {body: 'a'}) } catch (e) { console.log(e.name) } try { new Request('https://a:b@c/') } catch (e) { console.log(e.name) } try { new Request('x', {mode: 'navigate'}) } catch (e) { console.log(e.name) }`,
			"TypeError;TypeError;TypeError;"},
		{`var s = r.clone(); r.text().then(x => { console.log(x, r.bodyUsed, s.bodyUsed); return r.text() }).catch(e => { console.log(e.name); return s.arrayBuffer() }).then(b => console.log(b.byteLength))`,
			"hi true false;TypeError;2;"},
		{`var p = new Response('{"a":[1]}', {status: 201, headers: {A: 'b'}}); console.log(p.status, p.ok, p.type, p.headers.get('content-type')); p.json().then(v => console.log(v.a[0]))`,
			"201 true default text/plain;charset=UTF-8;1;"},
		{`new Response('x').json().catch(e => console.log(e.name)); console.log(Response.json({a: 1}).headers.get('content-type'), Response.error().type); try { new Response('', {status: 99}) } catch (e) { console.log(e.name) }`,
			"application/json error;RangeError;SyntaxError;"},
		{`var f = new FormData; f.append('a', 1); f.append('b"', '2\n3'); f.append('a', 4); console.log(f.get('a'), f.getAll('a').join(), f.get('c'), [...f].length); f.set('a', 5); console.log([...f.keys()].join())`,
			"1 1,4 null 3;a,b\";"},
		{`new Response(f).text().then(x => { var b = x.split('\r\n')[0]; console.log(b.length > 20, x.replaceAll(b, 'B').replaceAll('\r\n', '~')) })`,
			"true B~Content-Disposition: form-data; name=\"a\"~~5~B~Content-Disposition: form-data; name=\"b%22\"~~2~3~B--~;"},
		{`document.body.innerHTML = '<form><input name=q value="a b&"><input name=no disabled value=1><input type=checkbox name=c><button name=go value=1>'; var form = document.querySelector('form'); console.log(JSON.stringify([...new FormData(form)]), JSON.stringify([...new FormData(form, form.lastChild)]))`,
			"[[\"q\",\"a b&\"]] [[\"q\",\"a b&\"],[\"go\",\"1\"]];"},
	})

	all(t, {
		{`var b = new Blob(['grün', new Uint8Array([65, 66, 67]).subarray(1), new Blob([1]), new ArrayBuffer(1)], {type: 'Text/PLAIN'}); console.log(b.size, b.type, String(b), b.name, b instanceof File); b.text().then(x => console.log(JSON.stringify(x)))`,
			"9 text/plain [object Blob] undefined false;\"grünBC1\\u0000\";"},
		{`var c = b.slice(-4, -1, 'é'); console.log(c.size, c.type === ''); c.arrayBuffer().then(x => console.log(new Uint8Array(x).join())); console.log(b.slice(3, 1).size, b.slice(NaN, 1e99).size, b.slice(0, -100).size)`,
			"3 true;0 9 0;66,67,49;"},
		{`var f = new File([b], 'a"b.txt', {type: 'a/b', lastModified: 5.7}); console.log(f.name, f.size, f.type, f.lastModified, f instanceof Blob, new File([], 'x').lastModified <= Date.now())`, "a\"b.txt 9 a/b 5 true true;"},
		{`for (const g of [() => new Blob('abc'), () => new Blob([], 1), () => new File([]), () => Blob([]), () => new FormData().append('a', 'b', 'c')]) try { g(); console.log('taken') } catch (e) { console.log(e.name) }`,
			"TypeError;TypeError;TypeError;TypeError;TypeError;"},
		{`var o = new FormData; o.append('f', new File(['x\ny'], 'q"')); o.append('g', new Blob(['z'], {type: 't/u'})); o.append('h', o.get('f'), 'n'); console.log(o.get('f').name, o.get('g').name, o.get('h').name, o.get('f') === o.get('f'))
			new Response(o).text().then(x => { var b = x.split('\r\n')[0]; console.log(x.replaceAll(b, 'B').replaceAll('\r\n', '~').replaceAll('\n', '^')) })`,
			"q\" blob n true;B~Content-Disposition: form-data; name=\"f\"; filename=\"q%22\"~Content-Type: application/octet-stream~~x^y~B~Content-Disposition: form-data; name=\"g\"; filename=\"blob\"~Content-Type: t/u~~z~B~Content-Disposition: form-data; name=\"h\"; filename=\"n\"~Content-Type: application/octet-stream~~x^y~B--~;"},
		{`var r = new Response(b); console.log(r.headers.get('content-type')); r.blob().then(x => { console.log(x.size, x.type, r.bodyUsed); return r.blob() }).catch(e => console.log(e.name)); new Response().blob().then(x => console.log(x.size, x.type === ''))`,
			"text/plain;9 text/plain true;0 true;TypeError;"},
		{`var parts = [new Uint8Array(4), {toString() { parts[0] = null; return 't' }}]; console.log(new Blob(parts).size)`, "5;"},
	})

	open(`<!DOCTYPE html><base href="/b/"><body>`)
	read()
	says(t, run(`fetch('c', {method: 'PUT', body: new URLSearchParams({a: 'b c'}), credentials: 'include', headers: {'X-e': 'é'}}).then(r => { console.log(r.status, r.ok, r.url, r.redirected, r.type, [...r.headers].join('|')); return r.text() }).then(x => console.log(x)); console.log('on')`),
		"ask PUT https://example.com:8080/b/c Cors Include Follow \"x-e: \\xe9\\r\\ncontent-type: application/x-www-form-urlencoded;charset=UTF-8\\r\\n\" \"a=b+c\";on;")
	body := "\xEF\xBB\xBFgrün"
	says(t, answer(0, {is_there = true, status = 404, address = "https://example.com:8080/d", moved = true, fields = "Content-Type: a\r\nX-A: 1\r\nx-a: 2\r\n", body = transmute([]u8)body}),
		"404 false https://example.com:8080/d true basic content-type,a|x-a,1, 2;grün;")
	says(t, answer(0, {is_there = true, status = 200}), "") // nobody waits for it any more
	says(t, run(`fetch('/x').catch(e => console.log(e.name, e.message)); fetch('/refused').catch(e => console.log('no')); fetch('http://[').catch(e => console.log('bad'))`),
		"ask GET https://example.com:8080/x Cors Same_Origin Follow \"\" \"none\";ask GET https://example.com:8080/refused Cors Same_Origin Follow \"\" \"none\";no;bad;")
	says(t, answer(1, {}), "TypeError Failed to fetch;")
	says(t, run(`var c = new AbortController; fetch('/y', {signal: c.signal}).catch(e => console.log(e.name)); c.abort(); fetch('/z', {signal: c.signal}).catch(e => console.log(e.name, 2))`),
		"ask GET https://example.com:8080/y Cors Same_Origin Follow \"\" \"none\";stop 4;AbortError;AbortError 2;")
	says(t, run(`fetch('https://o.example/', {mode: 'no-cors', headers: {'X-A': 1, Accept: 'a'}}).then(r => console.log(r.type, r.status, r.url === '', [...r.headers].length)); fetch(new Request('/r', {redirect: 'manual'}))`),
		"ask GET https://o.example/ No_Cors Same_Origin Follow \"accept: a\\r\\n\" \"none\";ask GET https://example.com:8080/r Cors Same_Origin Manual \"\" \"none\";")
	says(t, answer(4, {is_there = true, kind = .Opaque, status = 200, address = "https://o.example/", fields = "A: b\r\n", body = transmute([]u8)body}), "opaque 0 true 0;")
	free_all(context.temp_allocator)
}

@(test)
dom_reads_bodies_as_streams :: proc(t: ^testing.T) {
	all(t, {
		{`var r = new Response('grün'); console.log(r.body === r.body, String(r.body), r.bodyUsed, r.body.locked); (async () => { var text = ''; for await (var x of r.body.pipeThrough(new TextDecoderStream)) text += x; console.log(text, r.bodyUsed); await r.text().catch(e => console.log(e.name)) })()`,
			"true [object ReadableStream] false false;grün true;TypeError;"},
		{`var c, s = new Response(new ReadableStream({start(x) { c = x; x.enqueue(new Uint8Array([123, 125])) }}), {headers: {'Content-Type': 'a/b'}}); console.log(s.headers.get('content-type')); var d = s.clone(); s.json().then(x => console.log(JSON.stringify(x), s.bodyUsed)); console.log(s.bodyUsed, s.body.locked, d.bodyUsed); c.close(); d.blob().then(x => console.log(x.size, x.type))`,
			"a/b;true true false;{} true;2 a/b;"},
		{`console.log(new Response().body, new Request('x').body, new Response('').body !== null, new Request('x').duplex); new Response().text().then(x => console.log(x === '')); var e = new Response('ab'); e.body; e.text().then(x => console.log(x)); var f = new Response('ab'); f.text(); console.log(f.body.locked, f.bodyUsed)`,
			"null null true half;false true;true;ab;"},
		{`new Response(new ReadableStream({start(c) { c.enqueue('text') }})).text().catch(e => console.log(e.name)); new Response(new ReadableStream({start(c) { c.error(7) }})).arrayBuffer().catch(e => console.log(e)); var g = new Response('x'), h = g.body.getReader(); g.text().catch(e => console.log(e.name, g.bodyUsed)); try { g.clone() } catch (e) { console.log(e.name) } try { new Response(g.body) } catch (e) { console.log(e.name) }`,
			"TypeError;TypeError;TypeError;7;TypeError false;"},
		{`try { new Request('x', {method: 'POST', body: new ReadableStream}) } catch (e) { console.log(e.name) } var q = new Request('x', {method: 'POST', duplex: 'half', body: new Blob(['abc']).stream()}); var p = new Request(q); console.log(q.bodyUsed, p.bodyUsed); p.bytes().then(x => console.log(x.join()))`,
			"TypeError;true false;97,98,99;"},
		{`var i = 0; new Response(new ReadableStream({pull(c) { i < 3000 ? c.enqueue(new Uint8Array([i++])) : c.close() }}, {highWaterMark: 5000})).arrayBuffer().then(b => console.log(b.byteLength, new Uint8Array(b)[2999]))`, "3000 183;"},
	})

	open(`<!DOCTYPE html>`)
	read()
	says(t, run(`fetch('/a', {method: 'POST', duplex: 'half', body: ReadableStream.from([new Uint8Array([65]), new Uint8Array([66])])}).then(async r => { console.log(r.status); for await (var x of r.body) console.log(x.length); console.log(r.bodyUsed) })`),
		"ask POST https://example.com:8080/a Cors Same_Origin Follow \"\" \"AB\";")
	body := "12345"
	says(t, answer(0, {is_there = true, status = 200, body = transmute([]u8)body}), "200;5;true;")
	says(t, run(`fetch('/b').then(r => console.log(r.status, r.body))`), "ask GET https://example.com:8080/b Cors Same_Origin Follow \"\" \"none\";")
	says(t, answer(1, {is_there = true, status = 204}), "204 null;")
	says(t, run(`var a = new AbortController; fetch('/c', {method: 'POST', signal: a.signal, duplex: 'half', body: new ReadableStream({pull(c) { a.abort('no'); c.close() }})}).catch(e => console.log(e))`), "no;")
	free_all(context.temp_allocator)
}

@(test)
dom_has_xml_http_requests :: proc(t: ^testing.T) {
	open(`<!DOCTYPE html><body>`)
	read()
	says(t, run(`
		var x = new XMLHttpRequest, log = n => e => console.log(n, x.readyState, e.loaded);
		for (const n of ['loadstart', 'readystatechange', 'progress', 'load', 'error', 'abort', 'timeout', 'loadend']) x['on' + n] = log(n);
		console.log(x instanceof EventTarget, x.readyState, XMLHttpRequest.DONE, 'onreadystatechange' in document.createElement('script'));
		x.open('get', '/a'); x.setRequestHeader('X-A', 1); x.setRequestHeader('x-a', 2); x.setRequestHeader('Host', 'b'); x.withCredentials = true; x.send('ignored')`),
		"true 0 4 false;readystatechange 1 undefined;ask GET https://example.com:8080/a Cors Include Follow \"x-a: 1, 2\\r\\n\" \"none\";loadstart 1 0;")
	body := "{\"a\": \"\xE9\"}"
	says(t, answer(0, {is_there = true, status = 200, address = "https://example.com:8080/a", fields = "B: 2\r\nContent-Type: text/plain; charset=iso-8859-1\r\n", body = transmute([]u8)body}),
		"readystatechange 2 undefined;readystatechange 3 undefined;progress 3 10;readystatechange 4 undefined;load 4 10;loadend 4 10;")
	says(t, run(`console.log(x.status, x.responseText, x.response === x.responseText, x.responseURL, x.getResponseHeader('b'), x.getResponseHeader('c'), JSON.stringify(x.getAllResponseHeaders()))`),
		"200 {\"a\": \"é\"} true https://example.com:8080/a 2 null \"b: 2\\r\\ncontent-type: text/plain; charset=iso-8859-1\\r\\n\";")
	says(t, run(`x = new XMLHttpRequest; x.open('POST', '/j'); x.responseType = 'json'; x.responseType = 'document'; x.timeout = 50; x.onload = () => console.log(x.responseType, x.response.a, x.response === x.response); x.onloadend = () => { try { x.responseText } catch (e) { console.log(e.name) } }; x.send(new Uint8Array([65, 66]))`),
		"ask POST https://example.com:8080/j Cors Same_Origin Follow \"\" \"AB\";")
	json := `{"a": 7}`
	says(t, answer(1, {is_there = true, status = 200, body = transmute([]u8)json}), "json 7 true;InvalidStateError;")
	says(t, run(`x = new XMLHttpRequest; x.open('GET', '/t'); x.send(); x.ontimeout = x.onerror = x.onabort = e => console.log(e.type, x.status, x.readyState); x.abort(); console.log(x.readyState)`),
		"ask GET https://example.com:8080/t Cors Same_Origin Follow \"\" \"none\";stop 3;abort 0 4;0;")
	says(t, run(`x.open('GET', '/t'); x.send()`), "ask GET https://example.com:8080/t Cors Same_Origin Follow \"\" \"none\";")
	says(t, answer(3, {timed_out = true}), "timeout 0 4;")
	says(t, run(`x.open('GET', '/refused'); x.send(); console.log('after')`), "ask GET https://example.com:8080/refused Cors Same_Origin Follow \"\" \"none\";error 0 4;after;")
	says(t, run(`x.open('GET', '/u', false); try { x.send() } catch (e) { console.log(e.name) } try { x.open('TRACE', '/') } catch (e) { console.log(e.name) } try { new XMLHttpRequest().send() } catch (e) { console.log(e.name) }`),
		"NetworkError;SecurityError;InvalidStateError;")
	free_all(context.temp_allocator)
}

// What the user and scripts have left in controls, as a browser would keep it
@(private="file")
Kept :: struct {
	text:   [64]u8,
	count:  int,
	is_set: bool,
	on:     bool,
}
@(private="file")
kept: [256]Kept
@(private="file")
chosen: html.Id
@(private="file")
logs_acts: bool

@(private="file")
control_holds :: proc "contextless" (user_ptr: rawptr, id: html.Id) -> (value: string, ok: bool) {
	k := &kept[int(id) % len(kept)]
	kind := html.control_of(&the_page.d, id)
	if kind == .Checkbox || kind == .Radio {
		value, ok = html.attr(&the_page.d, id, "value")
		value = value if ok else "on"
		_, ok = html.attr(&the_page.d, id, "checked")
		return value, k.on if k.is_set else ok
	}
	if kind == .Select {
		value, _ = html.attr(&the_page.d, chosen, "value")
		return value, chosen != 0
	}
	if k.is_set {
		return string(k.text[:k.count]), true
	}
	return html.attr(&the_page.d, id, "value")
}

@(private="file")
control_acts :: proc "contextless" (user_ptr: rawptr, id: html.Id, a: dom.Action) {
	context = runtime.default_context()
	k := &kept[int(id) % len(kept)]
	#partial switch a.act {
	case .Text:  k.is_set, k.count = true, copy(k.text[:], a.text)
	case .On, .Off:
		if other := html.radio_on(&the_page.d, id, control_holds, nil); other != 0 && a.act == .On && html.control_of(&the_page.d, id) == .Radio {
			kept[int(other) % len(kept)] = {is_set = true}
		}
		k.is_set, k.on = true, a.act == .On
	case .Choice: chosen = a.other
	case .Focus:  page.point(the_page, id, .Focus)
	case: if logs_acts do fmt.sbprintf(&said, "%v %v %d %d;", a.act, the_page.d.nodes[id].tag, a.from, a.to)
	}
}

@(test)
dom_has_internals :: proc(t: ^testing.T) {
	open(`<!DOCTYPE html><style>x-a { width: 10px; display: block } x-a:state(big) { width: 90px } x-a:state(--b):disabled { width: 50px }</style><body><form id=f><fieldset id=s><label id=l for=a>L</label><x-a id=a name=n></x-a></fieldset><input name=i value=1></form><form id=g></form>`)
	read()
	says(t, run(`class A extends HTMLElement { static formAssociated = true; constructor() { super(); this.i = this.attachInternals() } connectedCallback() { console.log('in') }
		formAssociatedCallback(f) { console.log('form', f && f.id) } formDisabledCallback(is) { console.log('off', is) } formResetCallback() { console.log('reset') } }
		customElements.define('x-a', A); var a = document.getElementById('a'); console.log(a.i.form === f, f.elements.length, f.elements[1] === a, a.i.labels.length, a.i.labels[0] === l, l.control === a, a.i.shadowRoot)`),
		"in;form f;true 3 true 1 true true null;")
	says(t, run(`a.i.setFormValue('é&='); console.log(new URLSearchParams(new FormData(f)).toString()); let d = new FormData; d.append('p', '1 2'); d.append('', 'é'); a.i.setFormValue(d); console.log([...new FormData(f)].join('|')); a.i.setFormValue(null); console.log([...new FormData(f)].join('|'))`),
		"n=%C3%A9%26%3D&i=1;p,1 2|,é|i,1;i,1;")
	says(t, run(`s.disabled = true; s.disabled = false`), "off true;off false;")
	says(t, run(`g.append(a); console.log(a.i.form === g); a.remove(); console.log(a.i.form); f.append(a); f.reset()`), "form g;in;true;form null;null;in;form f;reset;")
	says(t, run(`let v = a.i.validity; a.oninvalid = e => console.log(e.type, e.bubbles); console.log(v.valid, a.i.checkValidity()); a.i.setValidity({tooLong: 1}, 'no'); console.log(v === a.i.validity, v.valid, v.tooLong, v.customError, a.i.validationMessage, a.i.checkValidity()); a.i.setValidity({}); console.log(v.valid, a.i.validationMessage === '')`),
		"true true;invalid false;true false true false no false;true true;")
	says(t, run(`try { a.i.setValidity({badInput: 1}) } catch (e) { console.log(e.name) } try { a.i.setValidity({badInput: 1}, 'x', f) } catch (e) { console.log(e.name) } try { a.attachInternals() } catch (e) { console.log(e.name) } try { f.attachInternals() } catch (e) { console.log(e.name) }`),
		"TypeError;NotFoundError;NotSupportedError;NotSupportedError;")
	says(t, run(`let w = () => getComputedStyle(a).width; let st = a.i.states; console.log(w()); st.add('big'); console.log(w(), a.matches(':state(big)'), [...st].join(), st.size, st instanceof CustomStateSet); st.delete('big'); st.add('--b'); console.log(w()); a.setAttribute('disabled', ''); console.log(w()); st.clear(); console.log(w(), a.i.willValidate); try { CustomStateSet.prototype.add.call(new Set, 'x') } catch (e) { console.log(e.name) }`),
		"10px;90px true big 1 true;10px;off true;50px;10px false;TypeError;")
	says(t, run(`customElements.define('x-n', class extends HTMLElement { static disabledFeatures = ['internals', 'shadow'] }); for (let f of ['attachInternals', 'attachShadow']) try { document.createElement('x-n')[f]({mode: 'open'}) } catch (e) { console.log(e.name) }
		customElements.define('x-o', class extends HTMLElement { constructor() { super(); this.i = this.attachInternals() } }); let o = document.createElement('x-o'); console.log(o.i.states.size); try { o.i.setFormValue('') } catch (e) { console.log(e.name) }`),
		"NotSupportedError;NotSupportedError;0;NotSupportedError;")
}
@(test)
dom_checks_forms :: proc(t: ^testing.T) {
	kept, chosen, logs_acts = {}, 0, true
	defer logs_acts = false
	open(`<!DOCTYPE html><style>input { width: 10px } input:invalid { width: 20px } input:required:valid { width: 30px }</style><body><form id=f><input id=a required><input id=m type=email><input id=n type=number min=2 max=9 step=2><input id=p pattern="[a-z]+|\d"><input id=c type=checkbox required checked><input type=radio name=r id=r1><input type=radio name=r id=r2 required><select id=s required><option value=''>Pick<option value=1>One</select><button id=b>Go</button><input id=h type=hidden required></form>`)
	read()
	says(t, run(`let on = x => Object.keys(ValidityState.prototype).filter(k => x.validity[k]).join(); let set = (x, v) => { x.value = v; return on(x) };
		console.log(on(a), a.checkValidity(), a.willValidate, h.willValidate, b.willValidate, a.validationMessage !== '', set(a, ' '), a.validity === a.validity, a.validationMessage === '')`),
		"valueMissing false true false true true valid true true;")
	says(t, run(`console.log(['', 'x', 'a@b', 'a@b.c', 'a@-b', 'a@b.', 'é@b'].map(v => set(m, v)).join(' '))`),
		"valid typeMismatch valid valid typeMismatch typeMismatch typeMismatch;")
	says(t, run(`console.log(['', '1', '3', '4', '10', '4.5', '1e1', 'x'].map(v => set(n, v)).join(' ')); n.min = '0'; n.step = '0.1'; console.log(set(n, '0.3'), set(n, '0.35')); n.step = 'any'; console.log(set(n, '0.35'))`),
		"valid rangeUnderflow,stepMismatch stepMismatch valid rangeOverflow stepMismatch rangeOverflow badInput;valid stepMismatch;valid;")
	says(t, run(`console.log(['', 'abc', '7', 'a7', '77'].map(v => set(p, v)).join(' ')); p.pattern = '('; console.log(on(p)); p.value = ''`), "valid valid valid patternMismatch patternMismatch;valid;")
	says(t, run(`console.log(on(c), on(r1), on(r2), on(s)); c.checked = false; r1.checked = true; s.value = '1'; console.log(on(c), on(r1), on(r2), on(s)); c.checked = true`),
		"valid valueMissing valueMissing valueMissing;valueMissing valid valid valid;")
	says(t, run(`m.value = ''; let w = () => [a, m].map(x => getComputedStyle(x).width).join(); console.log(w()); m.setCustomValidity('Taken'); console.log(w(), on(m), m.validationMessage, f.checkValidity()); m.oninvalid = e => console.log('m', e.cancelable); console.log(f.reportValidity()); m.oninvalid = e => e.preventDefault(); f.reportValidity(); m.setCustomValidity(''); console.log(w(), f.checkValidity())`),
		"30px,10px;30px,20px customError Taken false;m true;Report Input 0 0;false;30px,10px true;")
	says(t, run(`a.disabled = true; a.value = ''; console.log(a.checkValidity(), a.matches(':invalid'), a.matches(':read-only'), m.matches(':read-write'), m.matches(':optional')); a.disabled = false; console.log(document.querySelectorAll('input:invalid').length)`),
		"true false true true true;1;")
	testing.expect(t, !dom.form_ask(the_dom, html.named(&the_page.d, "f")))
}
@(test)
dom_has_controls :: proc(t: ^testing.T) {
	kept, chosen, logs_acts = {}, 0, true
	defer logs_acts = false
	open(`<!DOCTYPE html><body><form id=f><input id=a value=x><input type=checkbox id=c><input type=radio name=r id=r1 checked><input type=radio name=r id=r2><select id=s><option value=1>One<option id=o> Two  words <option disabled>3</select><textarea id=t></textarea><button id=b>Go</button></form><label for=a id=l>L</label><a id=k href=/x><i id=i>go</i></a><div id=d></div><div id=e tabindex=-1></div>`)
	read()
	says(t, run(`console.log(a.value, a.defaultValue, a.form === f, b.form === f, l.control === a, t.type, s.type, a.type); a.value = 'né😀'; console.log(a.value, a.getAttribute('value')); a.value = null; console.log(a.value === '')`),
		"x x true true true textarea select-one text;né😀 x;true;")
	says(t, run(`a.value = 'né😀z'; console.log(a.selectionStart); a.setSelectionRange(1, 4); a.select(); console.log(c.selectionStart); b.value = 'q'; console.log(b.getAttribute('value'))`),
		"5;Caret Input 1 7;Caret Input 0 8;null;q;")
	says(t, run(`var set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set; Object.defineProperty(a, 'value', {set(v) { console.log('seen', v) }, configurable: true}); a.value = 1; set.call(a, 2); delete a.value; console.log(a.value)`),
		"seen 1;2;")
	says(t, run(`console.log(a.labels.length, a.labels[0] === l, a.labels === a.labels, l.form === f, b.labels.length); d.innerHTML = '<fieldset disabled id=fs><legend><input id=x1></legend><legend><input id=x2></legend><input id=x3><p><output></output></p></fieldset>'; console.log([x1, x2, x3].map(x => x.matches(':disabled')).join(), fs.elements.length, fs.elements[2] === x3); d.innerHTML = ''`),
		"1 true true true 0;false,true,true 4 true;")
	// A listener sees the new state, and a cancelled click takes it back.
	says(t, run(`c.onclick = () => console.log('now', c.checked); c.oninput = c.onchange = e => console.log(e.type, e.bubbles); c.click(); c.onclick = e => { console.log('no', c.checked); e.preventDefault() }; c.click(); console.log(c.checked)`),
		"now true;input true;change true;no false;true;")
	says(t, run(`r2.onclick = e => { console.log(r1.checked, r2.checked); e.preventDefault() }; r2.click(); console.log(r1.checked, r2.checked); r2.onclick = null; r2.dispatchEvent(new MouseEvent('click')); console.log(r1.checked, r2.checked)`),
		"false true;true false;false true;")
	says(t, run(`s.value = 'Two words'; console.log(s.value, s.selectedIndex, s.length, o.selected, o.index, o.text); s.selectedIndex = 0; console.log(s.value, o.selected); o.selected = true; console.log(s.value); s.selectedIndex = -1; console.log(s.value === '', s.selectedIndex)`),
		"Two words 1 3 true 1 Two words;1 false;Two words;true -1;")
	says(t, run(`for (const x of [a, e]) for (const n of ['focus', 'blur', 'focusin', 'focusout']) x.addEventListener(n, v => console.log(n, x.id, v.bubbles, v.relatedTarget && v.relatedTarget.id)); console.log(document.activeElement === document.body); a.focus(); a.focus(); d.focus(); console.log(document.activeElement.id); e.focus(); e.blur(); a.blur(); b.disabled = true; b.focus(); console.log(document.activeElement.tagName)`),
		"true;focus a false null;focusin a true null;a;blur a false e;focusout a true e;focus e false a;focusin e true a;blur e false null;focusout e true null;BODY;")
	says(t, run(`b.disabled = false; f.onsubmit = () => console.log('no'); f.submit(); f.requestSubmit(); f.requestSubmit(b); try { f.requestSubmit(d) } catch (x) { console.log(x.name) } f.onreset = () => false; f.reset(); f.onreset = null; f.reset(); i.click(); k.onclick = () => false; i.click(); l.click(); d.click()`),
		"Send Form 0 0;Ask_Send Form 0 0;Ask_Send Form 0 0;TypeError;Reset Form 0 0;Press A 0 0;Press Label 0 0;")
	free_all(context.temp_allocator)
}

@(private="file")
timers :: proc() -> string {
	strings.builder_reset(&said)
	for i := 0; i < 100 && dom.timer_run(the_dom); i += 1 {}
	return strings.clone(strings.to_string(said), context.temp_allocator)
}

@(test)
dom_reads_blobs :: proc(t: ^testing.T) {
	open(`<!DOCTYPE html><body>`)
	read()
	says(t, run(`var b = new Blob(['h\u00e4', new Uint8Array([255])], {type: 'Text/X'}), at = URL.createObjectURL(b), f = new FileReader; console.log(at, at !== URL.createObjectURL(b), f.readyState, f instanceof EventTarget);
		fetch(at).then(async r => console.log(r.status, r.url === at, r.headers.get('content-type'), (await r.arrayBuffer()).byteLength)); fetch(at + 'x').catch(e => console.log(e.name)); fetch(at, {method: 'POST'}).catch(e => console.log(e.name))`),
		"blob:https://example.com:8080/00000000-0000-4000-8000-000000000001 true 0 true;TypeError;TypeError;")
	says(t, timers(), "200 true text/x 4;")
	says(t, run(`var x = new XMLHttpRequest; x.open('GET', at); x.onload = () => console.log(x.status, x.responseText.length); x.send(); URL.revokeObjectURL(at); fetch(at).catch(e => console.log(e.name)); URL.revokeObjectURL('no')`), "TypeError;")
	says(t, timers(), "200 3;")
	says(t, run(`f.onloadstart = f.onprogress = f.onload = f.onloadend = f.onabort = e => console.log(e.type, e.loaded, f.readyState, f.result); f.readAsDataURL(b); try { f.readAsText(b) } catch (e) { console.log(e.name) }`), "InvalidStateError;")
	says(t, timers(), "loadstart 0 1 null;progress 4 1 null;load 4 2 data:text/x;base64,aMOk/w==;loadend 4 2 data:text/x;base64,aMOk/w==;")
	says(t, run(`f.onloadstart = f.onprogress = f.onloadend = null; f.readAsBinaryString(b)`), "")
	says(t, timers(), "load 4 2 hÃ¤ÿ;")
	// One that is given up says so at once, and nothing after that. A listener can begin the next one.
	says(t, run(`f.readAsText(b); f.abort(); console.log(f.error.name)`), "abort 0 2 null;AbortError;")
	says(t, timers(), "")
	says(t, run(`f.onload = () => { console.log('first'); f.onload = () => console.log(f.result.byteLength); f.onloadend = () => console.log('end'); f.readAsArrayBuffer(b) }; f.readAsText(new Blob([]))`), "")
	says(t, timers(), "first;4;end;")
	says(t, run(`for (var g of [() => URL.createObjectURL({}), () => f.readAsText('x'), () => FileReader()]) try { g(); console.log('no') } catch (e) { console.log(e.name) }`), "TypeError;TypeError;TypeError;")
}

@(test)
dom_watches_performance :: proc(t: ^testing.T) {
	open(`<!DOCTYPE html><body>`)
	read()
	says(t, run(`var p = new PerformanceObserver((l, me, more) => console.log(me === p, more.droppedEntriesCount, l.getEntries().map(e => e.entryType + e.name).join())); console.log(PerformanceObserver.supportedEntryTypes);
		performance.mark('early'); p.observe({type: 'mark', buffered: true}); p.observe({type: 'paint', buffered: true}); performance.mark('a'); performance.measure('m', 'a'); p.observe({type: 'measure'}); performance.measure('n', 'a')`),
		"mark,measure,navigation;")
	says(t, timers(), "true 0 markearly,marka,measuren;")
	says(t, run(`performance.mark('b'); console.log(p.takeRecords()[0] instanceof PerformanceMark); performance.mark('c'); p.disconnect(); performance.mark('d'); p.observe({entryTypes: ['mark', 'x']}); performance.mark('e')`), "true;")
	says(t, timers(), "true 0 marke;")
	says(t, run(`p.disconnect(); for (var o of [undefined, {}, {type: 'mark', entryTypes: ['mark']}]) try { p.observe(o) } catch (e) { console.log(e.name) }; new PerformanceObserver(l => console.log(l.getEntriesByType('navigation')[0].name)).observe({type: 'navigation', buffered: true})`), "TypeError;TypeError;TypeError;")
	says(t, timers(), "https://example.com:8080/a/b.html?q=1#here;")
}

// Each thing that belongs to an element is another object, and the same one each time.
@(test)
dom_keeps_kin_apart :: proc(t: ^testing.T) {
	open(`<!DOCTYPE html><body><p id=p class=c>`)
	read()
	says(t, run(`var e = document.getElementById('p'), all = () => [e.attributes, e.style, e.dataset, e.classList, e.childNodes, e.children, e.getAttributeNode('id'), e.getAttributeNode('class')], a = all(), b = all();
		console.log(new Set(a).size, a.every((x, i) => x === b[i]), a.map(x => x.constructor.name).join())`),
		"8 true NamedNodeMap,CSSStyleDeclaration,DOMStringMap,DOMTokenList,NodeList,HTMLCollection,Attr,Attr;")
}

@(test)
dom_has_no_player :: proc(t: ^testing.T) {
	all(t, {
		{`var a = new Audio('x.mp3'); console.log(a.outerHTML, a instanceof HTMLAudioElement, a.src, a.paused, a.duration, a.networkState, JSON.stringify(a.canPlayType('audio/mpeg')), a.buffered.length); a.play().catch(e => console.log(e.name))`,
			`<audio preload="auto" src="x.mp3"></audio> true https://example.com:8080/a/x.mp3 true NaN 3 "" 0;NotSupportedError;`},
		{`a.volume = '0.5'; a.muted = 1; console.log(a.volume, a.muted, a.currentTime); for (var v of [2, NaN]) try { a.volume = v } catch (e) { console.log(e.name) }; a.pause(); a.load(); console.log(Object.keys(a).length, a.volume, new Audio().volume)`, "0.5 true 0;IndexSizeError;TypeError;0 0.5 1;"},
		{`var c = document.createElement('canvas'); c.width = 7; console.log(c.width, c.height, c.getContext('webgl')); try { a.play.call(c).catch(e => console.log(e.name)); c.getContext.call(a) } catch (e) { console.log(e.name) }`, "7 150 null;TypeError;TypeError;"},
		{`var o = new Option('one <', 'v', true); console.log(o.outerHTML, o.selected, new Option().value === '', new Option('t').value)`, `<option value="v" selected="">one &lt;</option> true true t;`},
		{`var e = new StorageEvent('storage', {key: 'k'}); console.log(e.key, e.newValue, new CloseEvent('c', {code: 1000, wasClean: true}).code, new DragEvent('d', {clientX: 3}).clientX, new TransitionEvent('t', {propertyName: 'x'}).propertyName)`, "k null 1000 3 x;"},
	})
}

// What is drawn on a <canvas> is there in its pixels.
@(test)
dom_draws :: proc(t: ^testing.T) {
	all(t, {
		{`var c = document.createElement('canvas'); c.width = 20; c.height = 10; var x = c.getContext('2d'), at = (a, b) => x.getImageData(a, b, 1, 1).data.join(); console.log(x === c.getContext('2d'), x.canvas === c, x.fillStyle, x.font, x.lineWidth, at(3, 3))`,
			"true true #000000 10px sans-serif 1 0,0,0,0;"},
		{`x.fillStyle = 'red'; x.fillRect(2, 2, 4, 4); x.fillStyle = 'nonsense'; console.log(x.fillStyle, at(2, 2), at(5, 5), at(6, 5), at(1, 2)); x.clearRect(3, 3, 1, 1); console.log(at(3, 3), at(4, 3))`, "#ff0000 255,0,0,255 255,0,0,255 0,0,0,0 0,0,0,0;0,0,0,0 255,0,0,255;"},
		{`x.globalAlpha = 0.5; x.fillStyle = 'rgba(0, 0, 255, 0.5)'; console.log(x.fillStyle); x.globalAlpha = 1; x.fillRect(4, 4, 9, 1); console.log(at(4, 4), at(8, 4))`, "rgba(0, 0, 255, 0.502);127,0,128,255 0,0,255,128;"},
		{`x.reset(); console.log(at(4, 4)); x.translate(5, 1); x.scale(2, 2); x.save(); x.fillStyle = '#0f0'; x.beginPath(); x.moveTo(0, 0); x.lineTo(2, 0); x.lineTo(2, 2); x.lineTo(0, 2); x.fill(); x.restore(); console.log(at(5, 1), at(8, 4), at(9, 4), x.fillStyle, x.isPointInPath(6, 2), x.isPointInPath(12, 2))`,
			"0,0,0,0;0,255,0,255 0,255,0,255 0,0,0,0 #000000 true false;"},
		{`x.reset(); x.lineWidth = 2; x.beginPath(); x.moveTo(0, 5); x.lineTo(20, 5); x.stroke(); console.log(at(0, 4), at(19, 5), at(4, 3), at(4, 6)); x.reset(); x.arc(5, 5, 4, 0, 7); x.fill(); console.log(at(5, 5), at(1, 1), at(8, 5).split(',')[3] > 200)`, "0,0,0,255 0,0,0,255 0,0,0,0 0,0,0,0;0,0,0,255 0,0,0,0 true;"},
		{`x.reset(); x.beginPath(); x.arc(5, 5, 4, 0, 7); x.save(); x.clip(); x.fillRect(0, 0, 20, 10); x.restore(); console.log(at(5, 5), at(0, 0), at(12, 5)); x.globalCompositeOperation = 'copy'; x.fillRect(12, 5, 1, 1); console.log(at(5, 5), at(12, 5)); x.globalCompositeOperation = 'destination-out'; x.fillRect(12, 5, 1, 1); console.log(at(12, 5))`,
			"0,0,0,255 0,0,0,0 0,0,0,0;0,0,0,0 0,0,0,255;0,0,0,0;"},
		{`x.reset(); var g = x.createLinearGradient(0, 0, 20, 0); g.addColorStop(1, 'white'); g.addColorStop(0, 'black'); x.fillStyle = g; x.fillRect(0, 0, 20, 10); var a = +at(0, 5).split(',')[0], b = +at(10, 5).split(',')[0], e = +at(19, 5).split(',')[0]; console.log(x.fillStyle === g, a < 10, b > 128 && b < 140, e > 245)`, "true true true true;"},
		{`x.reset(); var i = x.createImageData(2, 1); i.data.set([1, 2, 3, 255, 4, 5, 6, 255]); x.putImageData(i, 3, 3); console.log(at(3, 3), at(4, 3), i.width, i.height, i.data.constructor.name); var o = document.createElement('canvas'); o.width = 8; o.height = 4; var y = o.getContext('2d'); y.imageSmoothingEnabled = false; y.drawImage(c, 3, 3, 2, 1, 0, 0, 8, 4); console.log(y.getImageData(3, 3, 2, 1).data.join())`,
			"1,2,3,255 4,5,6,255 2 1 Uint8ClampedArray;1,2,3,255,4,5,6,255;"},
		{`x.drawImage(c, 1, 0); console.log(at(3, 3), at(4, 3), at(5, 3)); x.reset(); x.fillStyle = x.createPattern(o, 'repeat-x'); x.fillRect(0, 0, 20, 10); console.log(at(9, 1), at(13, 3), at(9, 5))`, "1,2,3,255 1,2,3,255 4,5,6,255;1,2,3,255 4,5,6,255 0,0,0,0;"},
		{`x.reset(); x.font = 'bold 8px sans-serif'; x.fillText('M', 1, 8); var d = x.getImageData(0, 0, 20, 10).data, sum = 0; for (var k = 3; k < d.length; k += 4) sum += d[k]; var w = x.measureText('MM').width; console.log(sum > 1000, x.font, w > 8 && w < 20, w === 2 * x.measureText('M').width); x.font = 'none'; console.log(x.font)`, "true bold 8px sans-serif true true;bold 8px sans-serif;"},
		{`x.fillRect(0, 0, 20, 10); c.width = 20; console.log(at(3, 3)); c.width = 2; c.height = 2; console.log(c.toDataURL().slice(0, 34), c.toDataURL().length > 60); c.width = 0; console.log(c.toDataURL()); try { y.drawImage(c, 0, 0) } catch (e) { console.log(e.name) }`, "0,0,0,0;data:image/png;base64,iVBORw0KGgoA true;data:,;InvalidStateError;"},
		{`var p = new Path2D('M1 1h4v4h-4z'), q = new Path2D(p); q.rect(6, 1, 1, 1); y.reset(); y.fill(q); console.log(y.getImageData(2, 2, 1, 1).data[3], y.getImageData(6, 1, 1, 1).data[3], y.getImageData(5, 1, 1, 1).data[3]); try { y.arc(1, 1, -1, 0, 1) } catch (e) { console.log(e.name) }; try { y.drawImage({}, 0, 0) } catch (e) { console.log(e.name) }; try { y.fill('odd') } catch (e) { console.log(e.name) }`, "255 255 0;IndexSizeError;TypeError;TypeError;"},
		{`c.width = c.height = 4; for (var k = 0; k < 90; k++) x.save(); for (k = 0; k < 100; k++) x.restore(); x.moveTo(NaN, 1); x.lineTo(1e300, -1e300); x.stroke(); x.setTransform(0, 0, 0, 0, 0, 0); x.fillRect(0, 0, 4, 4); x.strokeRect(0, 0, 4, 4); x.drawImage(o, 0, 0); console.log(at(1, 1)); c.width = 1e9; x.fillRect(0, 0, 1, 1); console.log(at(0, 0))`, "0,0,0,0;0,0,0,0;"},
	})
	says(t, run(`o.toBlob(b => console.log(b.type, b.size > 50)); console.log('later')`), "later;")
	says(t, timers(), "image/png true;")
}

@(test)
dom_sends_messages :: proc(t: ^testing.T) {
	open(`<!DOCTYPE html><body>`)
	read()
	says(t, run(`var c = new MessageChannel, q = {a: [1]}; c.port2.onmessage = e => console.log(e.data.a[0], e.type, e.target === c.port2, e.ports.length); c.port1.postMessage(q); q.a[0] = 2; c.port1.postMessage(q); setTimeout(() => console.log('timer')); console.log('sent')`), "sent;")
	says(t, timers(), "1 message true 0;2 message true 0;timer;")
	says(t, run(`c.port1.addEventListener('message', e => console.log('one', e.data)); c.port2.postMessage(1); console.log('waits')`), "waits;")
	says(t, timers(), "")
	says(t, run(`c.port1.start(); c.port2.postMessage(2)`), "")
	says(t, timers(), "one 1;one 2;")
	says(t, run(`c.port1.close(); c.port2.postMessage(3); var d = new MessageChannel; onmessage = e => { console.log(e.data, e.origin, e.source === window, e.ports[0] === d.port2) }; postMessage('w', '*', [d.port2]); postMessage('no', 'https://o.example'); postMessage('yes', location.origin); try { postMessage(1, 'x:') } catch (e) { console.log(e.name) } try { postMessage(() => 1) } catch (e) { console.log(e.name) }`),
		"DataCloneError;")
	says(t, timers(), "w https://example.com:8080 true true;yes https://example.com:8080 true false;")
	says(t, run(`requestIdleCallback(d => console.log(d.didTimeout, d.timeRemaining() > 0)); cancelIdleCallback(requestIdleCallback(() => console.log('no'))); console.log(typeof screen.width, screen.colorDepth)`), "number 24;")
	says(t, timers(), "false true;")
	says(t, run(`var a = new AbortController, s = AbortSignal.any([a.signal, AbortSignal.timeout(1e6)]); s.onabort = () => console.log('any', s.reason); console.log(s.aborted); a.abort('why'); console.log(AbortSignal.any([s]).reason); AbortSignal.timeout(0).onabort = e => console.log(e.target.reason.name)`),
		"false;any why;why;")
	says(t, timers(), "TimeoutError;")
	says(t, run(`console.log(navigator.sendBeacon('/b', 'x'), navigator.sendBeacon('/refused'))`),
		"ask POST https://example.com:8080/b No_Cors Include Follow \"content-type: text/plain;charset=UTF-8\\r\\n\" \"x\";ask POST https://example.com:8080/refused No_Cors Include Follow \"\" \"none\";true false;")
	says(t, answer(0, {is_there = true, status = 200}), "")
	free_all(context.temp_allocator)
}

@(test)
dom_measures_time :: proc(t: ^testing.T) {
	all(t, {
		{`var p = performance, m = p.mark('a', {startTime: 5, detail: 'd'}); p.mark('b', {startTime: 9}); var x = p.measure('m', 'a', 'b'); console.log(m.entryType, m.startTime, m.detail, x.startTime, x.duration, p.measure('n', {start: 2, duration: 3}).duration)`, "mark 5 d 5 4 3;"},
		{`console.log(p.getEntriesByType('mark').length, p.getEntriesByName('m').length, p.getEntriesByName('m', 'mark').length, p.getEntriesByType('resource').length, p.getEntries().length)`, "2 1 0 0 5;"},
		{`var n = p.getEntriesByType('navigation')[0]; console.log(n.type, n.name, n.responseStart, p.timing.navigationStart === p.timing.responseStart, typeof p.timeOrigin)`, "navigate https://example.com:8080/a/b.html?q=1#here 0 true number;"},
		{`try { p.measure('m', 'zz') } catch (e) { console.log(e.name) } p.clearMarks('a'); console.log(p.getEntriesByType('mark').length); p.clearMarks(); p.clearMeasures(); console.log(p.getEntries().length)`, "SyntaxError;1;1;"},
	})
}

@(private="file")
SIZES :: `<!DOCTYPE html><style>body { margin: 8px; font: 16px/20px serif } #a { width: 200px; height: 50px; padding: 5px 10px; border: 3px solid red; margin: 0 0 12px }
#r { position: relative; left: 7px; border: 2px solid; width: 100px } #i { position: absolute; top: 4px; left: 6px; width: 10px; height: 10px }
#s { width: 100px; height: 40px; overflow: auto } #s div { height: 300px } #f { height: 0; overflow: hidden } #f p { height: 70px; margin: 10px 0 }
#z { opacity: 0; width: 30px; height: 30px } #n { display: none } #t { transform: scale(2); width: 10px; height: 10px; transform-origin: 0 0 }
#w { height: 2000px; --gap: 4px }</style><body><div id=a></div><div id=r><div id=i></div>x</div><div id=s><div id=d></div></div><div id=f><p>1</p><p>2</p></div><div id=z></div><div id=n></div><div id=t></div><p id=l><b id=b>bold <i id=j>both</i></b> rest</p><div id=w></div>`

@(test)
dom_tells_sizes :: proc(t: ^testing.T) {
	all(t, {
		{`var $ = i => document.getElementById(i), R = i => { var r = $(i).getBoundingClientRect(); return [r.x, r.y, r.width, r.height].join(' ') }; console.log(R('a'), R('i'), R('z'), R('n'), R('t'))`,
			"8 8 226 66 23 92 10 10 8 150 30 30 0 0 0 0 8 180 20 20;"},
		{`var a = $('a'); console.log(a.offsetWidth, a.offsetHeight, a.clientWidth, a.clientHeight, a.clientLeft, a.offsetTop, a.offsetParent.tagName)`, "226 66 220 60 3 8 BODY;"},
		{`console.log($('i').offsetTop, $('i').offsetLeft, $('i').offsetParent.id, $('t').offsetWidth, $('n').offsetParent, $('n').offsetWidth)`, "4 6 r 10 null 0;"},
		{`console.log($('s').scrollHeight, $('s').clientHeight, $('f').scrollHeight, $('f').offsetHeight)`, "300 40 170 0;"},
		{`$('s').scrollTop = 1000; console.log($('s').scrollTop, $('d').getBoundingClientRect().y - $('s').getBoundingClientRect().y); $('s').scrollTo(0, 10); $('s').scrollBy({top: 5}); console.log($('s').scrollTop)`, "260 -260;15;"},
		{`a.style.height = '100px'; console.log(a.offsetHeight); a.style.display = 'none'; console.log(a.offsetHeight, R('r')); a.style.cssText = ''`, "116;0 15 8 104 24;"},
		{`var b = $('b').getBoundingClientRect(), j = $('j').getBoundingClientRect(); console.log(b.x, b.width > j.width, Math.abs(b.right - j.right) < 1, b.height > 15 && b.height < 22, $('b').getClientRects().length, $('b').clientWidth)`,
			"8 true true true 1 0;"},
		{`scrollTo(0, 50); console.log(scrollY, pageYOffset, document.scrollingElement.scrollTop, R('a')); scrollBy(0, 1e9); console.log(scrollY + innerHeight === document.documentElement.scrollHeight); $('w').scrollIntoView(); console.log($('w').getBoundingClientRect().top); scrollTo({top: 0}); console.log(scrollY)`,
			"50 50 50 8 -42 226 66;true;0;0;"},
		{`console.log(document.elementFromPoint(20, 20).id, document.elementFromPoint(-1, 0), document.documentElement.clientHeight, new DOMRect(1, 2, 3, 4).bottom)`, "a null 600 6;"},
	}, SIZES)
}

@(test)
dom_tells_styles :: proc(t: ^testing.T) {
	all(t, {
		{`var $ = i => document.getElementById(i), g = getComputedStyle($('a')); console.log(g.width, g.height, g.paddingLeft, g.margin, g.borderTopWidth, g.borderColor, g.display, g.color)`,
			"200px 50px 10px 0px 0px 12px 3px rgb(255, 0, 0) block rgb(0, 0, 0);"},
		{`console.log(g.getPropertyValue('font-size'), g.lineHeight, g.transitionDuration, g.opacity, g.zIndex, g.overflow, g.position, g.backgroundColor)`, "16px 20px 0s 1 auto visible static rgba(0, 0, 0, 0);"},
		{`console.log(getComputedStyle($('w')).getPropertyValue('--gap'), g.nothing, 'width' in g, getComputedStyle($('n')).display, getComputedStyle($('n')).width, getComputedStyle($('t')).transform)`, "4px undefined true none auto matrix(2, 0, 0, 2, 0, 0);"},
		{`$('a').style.color = 'rgba(1, 2, 3, .5)'; console.log(g.color); try { g.color = 'red' } catch (e) { console.log(e.name) } console.log(getComputedStyle(document.createElement('p')).color === '')`, "rgba(1, 2, 3, 0.5);NoModificationAllowedError;true;"},
	}, strings.concatenate({SIZES[:len(SIZES)]}, context.temp_allocator))
}

@(test)
dom_sees_places :: proc(t: ^testing.T) {
	open(SIZES)
	read()
	told :: proc() -> string {
		strings.builder_reset(&said)
		the_dom.hooks.look(nil)
		if dom.sights_due(the_dom) {
			dom.sights_tell(the_dom)
		}
		return strings.clone(strings.to_string(said), context.temp_allocator)
	}
	says(t, run(`var $ = i => document.getElementById(i), o = new IntersectionObserver((l, o) => l.forEach(e => console.log(e.target.id, e.isIntersecting, e.intersectionRatio)), {threshold: [1, 0]}); o.observe($('a')); o.observe($('n')); o.observe($('d'));
		var z = new ResizeObserver(l => l.forEach(e => console.log(e.target.id, e.contentRect.width, e.contentRect.x, e.borderBoxSize[0].blockSize))); z.observe($('a')); console.log(o.thresholds.join(), o.root)`), "0,1 null;")
	says(t, told(), "a true 1;n false 0;d true 0.13333333333333333;a 200 10 66;")
	says(t, told(), "")
	says(t, run(`scrollTo(0, 41)`), "")
	says(t, told(), "a true 0.5;")
	says(t, run(`scrollTo(0, 900); $('a').style.width = '90px'`), "")
	says(t, told(), "a false 0;d false 0;a 90 10 66;")
	says(t, run(`o.unobserve($('a')); z.disconnect(); scrollTo(0, 0); $('a').style.width = ''`), "")
	says(t, told(), "d true 0.13333333333333333;")
	says(t, run(`o.disconnect(); new IntersectionObserver(l => console.log('far', l[0].isIntersecting), {rootMargin: '100px 0px 9000px'}).observe($('w')); try { new IntersectionObserver(() => 0, {rootMargin: '1em'}) } catch (e) { console.log(e.name) } matchMedia('(max-width: 500px)').addEventListener('change', e => console.log(e.matches, e.media))`), "SyntaxError;")
	says(t, told(), "far true;")
	page.resize(the_page, 400, 600)
	page.lay(the_page)
	dom.sights_tell(the_dom)
	says(t, strings.to_string(said), "far true;true (max-width: 500px);")
	free_all(context.temp_allocator)
}

@(private="file")
Wanted :: struct {
	module:  int,
	address: string,
}
@(private="file")
wanted: [dynamic; 64]Wanted

@(private="file")
File :: struct {
	path, text: string, // of https://example.com:8080
}

// Does for modules what a program does, until nothing is left. The first letter of what was fetched goes to `said`.
@(private="file")
load :: proc(files: []File) -> string {
	strings.builder_reset(&said)
	roots: [dynamic; 16]int
	for script in asked {
		append(&roots, dom.module_begin(the_dom, script, true))
	}
	clear(&asked)
	for round := 0; round < 100; round += 1 {
		did := dom.modules_step(the_dom)
		for len(wanted) > 0 {
			one := pop(&wanted)
			found := false
			for f in files {
				if strings.concatenate({"https://example.com:8080", f.path}, context.temp_allocator) == one.address {
					found = true
					dom.module_came(the_dom, one.module, f.text, one.address, true)
				}
			}
			if !found {
				dom.module_came(the_dom, one.module, "", "", false)
			}
			did = true
		}
		if len(roots) > 0 && dom.module_ready(the_dom, roots[0]) {
			dom.module_run(the_dom, roots[0])
			ordered_remove(&roots, 0)
			did = true
		}
		if !did {
			break
		}
	}
	return strings.clone(strings.to_string(said), context.temp_allocator)
}

@(test)
dom_runs_modules :: proc(t: ^testing.T) {
	open(`<!DOCTYPE html><script type=importmap>{"imports": {"lib": "/lib.js", "dir/": "./d/", "gone": null, "/moved.js": "/lib.js"}, "scopes": {"/deep/": {"lib": "/other.js"}}}</script>
		<script type=module id=m>import {x} from './x.js'; import l from 'lib'; import d from 'dir/y.js'; console.log(x, l, d, import.meta.url, document.currentScript, this)</script>
		<script nomodule>console.log('old')</script><script>console.log('first')</script><script type=module src=/deep/z.js onload="console.log('load')" onerror="console.log('error')"></script>
		<script type=module src=none.js onerror="console.log('none')"></script><script type=module src=bad.js onerror="console.log('no')" onload="console.log('ran')"></script><script type=module src=/deep/z.js></script>`)
	strings.builder_reset(&said)
	read()
	says(t, strings.to_string(said), "first;")
	says(t, load({{"/a/x.js", "import './../a/x.js'; export let x = 'x'; console.log('once')"}, {"/lib.js", "export default 'lib'"}, {"/other.js", "export default 'other'"},
		{"/a/d/y.js", "export default 'y'"}, {"/deep/z.js", "import a from 'lib'; import b from '/moved.js'; console.log(a, b, import.meta.url)"}, {"/a/bad.js", "\nlet a = ;"}}),
		"once;x lib y https://example.com:8080/a/b.html?q=1#here null undefined;other lib https://example.com:8080/deep/z.js;load;none;Uncaught SyntaxError: Unexpected token ';' (https://example.com:8080/a/bad.js:2);ran;")
	files := []File{{"/a/m.js", "console.log('m'); export let v = await 3; export const u = import.meta.url"}, {"/a/n.js", "import {q} from './m.js'"}, {"/a/c1.js", "import './c2.js'; export default 1"}, {"/a/c2.js", "import './c1.js'; console.log('c2')"}, {"/a/t.js", "throw new Error('t')"}}
	says(t, run(`import('./m.js').then(m => console.log(m.v, m.u)); import('./m.js').then(m => console.log('again')); import('./no.js').catch(e => console.log(e.name)); import('bare').catch(e => console.log(e.name)); import('gone').catch(e => console.log(e.name)); console.log('sync')`), "sync;")
	got := load(files)
	for part in ([]string{"m;3 https://example.com:8080/a/m.js;", "again;", "TypeError;"}) {
		testing.expectf(t, strings.contains(got, part), "%q has no %q", got, part)
	}
	testing.expect_value(t, strings.count(got, "TypeError;"), 3)
	testing.expect_value(t, strings.count(got, "m;"), 1)
	says(t, run(`import('./c1.js').then(m => console.log(m.default)); import('./n.js').catch(e => console.log(e.name)); import('./t.js').catch(e => console.log(e.message))`), "")
	got = load(files)
	for part in ([]string{"c2;", "1;", "SyntaxError;", "t;"}) {
		testing.expectf(t, strings.contains(got, part), "%q has no %q", got, part)
	}
	says(t, run(`var s = document.createElement('script'); s.type = 'module'; s.textContent = 'console.log("late"); throw 5'; document.body.append(s); console.log('before')`), "before;")
	says(t, load(files), "late;Uncaught 5 (https://example.com:8080/a/b.html?q=1#here:0);")
	// Those that their address holds, also a long one
	run(`var pad = '/*' + 'x'.repeat(5000) + '*/';
		import('data:text/javascript,import%20l%20from%20"https://example.com:8080/lib.js";export%20default%20l+"%C3%A9"#x').then(m => console.log(m.default));
		import('data:text/javascript;charset=utf-8;base64,' + btoa(pad + 'export default 7')).then(m => console.log(m.default));
		import('data:text/javascript,' + pad + 'globalThis.once = (globalThis.once || 0) + 1'); import('data:text/javascript,' + pad + 'globalThis.once = (globalThis.once || 0) + 1').then(() => console.log(once));
		import('data:text/plain,1').catch(e => console.log('plain', e.name)); import('data:text/javascript,import "./x.js"').catch(e => console.log('near', e.name)); import('data:nothing').catch(e => console.log('none', e.name)); import('data:text/javascript;base64,*').catch(e => console.log('bad', e.name))`)
	got = load({{"/lib.js", "export default 'lib'"}})
	for part in ([]string{"libé;", "7;", "1;", "plain TypeError;", "near TypeError;", "none TypeError;", "bad TypeError;"}) {
		testing.expectf(t, strings.contains(got, part), "%q has no %q", got, part)
	}
	free_all(context.temp_allocator)
}

// https://websockets.spec.whatwg.org/
@(test)
dom_has_websockets :: proc(t: ^testing.T) {
	told :: proc(serial: u32, news: dom.Socket_News) -> string {
		strings.builder_reset(&said)
		dom.socket_told(the_dom, serial, news)
		return strings.clone(strings.to_string(said), context.temp_allocator)
	}
	all(t, {
		{`console.log(WebSocket.OPEN, WebSocket.prototype.CLOSED, WebSocket.length)`, "1 3 1;"},
		{`for (var a of [['ftp://x/'], ['ws://x/#a'], ['ws://x/#'], ['ws://x/', 'a b'], ['ws://x/', ['a', 'a']], ['ws://x/', '']]) try { new WebSocket(...a); console.log('made') } catch (e) { console.log(e.name) }`,
			"SyntaxError;SyntaxError;SyntaxError;SyntaxError;SyntaxError;SyntaxError;"},
		{`var s = new WebSocket('../chat?x', ['a', 'b']); console.log(s.url, s.readyState, s.binaryType, s.protocol === '', s.extensions === '', s.bufferedAmount);
			for (var n of ['open', 'message', 'error', 'close']) s['on' + n] = e => console.log(e.type, s.readyState, e.isTrusted);
			try { s.send('x') } catch (e) { console.log(e.name) }`,
			"socket 1 wss://example.com:8080/chat?x [a, b];wss://example.com:8080/chat?x 0 blob true true 0;InvalidStateError;"},
	})
	says(t, told(1, {kind = .Opened, data = transmute([]u8)string("b")}), "open 1 true;")
	says(t, run(`console.log(s.protocol); s.send('é'); s.send(new Uint8Array([1, 2, 3]).subarray(1)); s.send(new Blob(['z'])); console.log(s.bufferedAmount)`),
		"b;send 1 true [c3, a9];send 1 false [2, 3];send 1 false [7a];5;")
	dom.socket_sent(the_dom, 1, 2)
	says(t, run(`console.log(s.bufferedAmount); s.onmessage = e => console.log(e.data, e.origin); s.binaryType = 'nonsense'`), "3;")
	says(t, told(1, {kind = .Message, data = transmute([]u8)string("ü"), is_text = true}), "ü wss://example.com:8080;")
	says(t, told(1, {kind = .Message, data = {1, 2}}), "[object Blob] wss://example.com:8080;")
	run(`s.binaryType = 'arraybuffer'; s.onmessage = e => console.log(e.data instanceof ArrayBuffer, e.data.byteLength)`)
	says(t, told(1, {kind = .Message, data = {1, 2}}), "true 2;")
	// Nobody but the page of the window holds it now, and it still hears
	run(`s = null`)
	js.vm_gc(&the_dom.vm)
	says(t, told(1, {kind = .Message, data = {}}), "true 0;")
	all(t, {
		{`s = new WebSocket('ws://h/'); s.onclose = e => console.log('end', e.code, e.reason, e.wasClean, s.readyState); s.onerror = e => console.log('error', s.readyState)`, "socket 1 ws://h/ [];"},
		{`for (var a of [[999], [1001], [5000], [NaN], [3000, 'é'.repeat(62)]]) try { s.close(...a) } catch (e) { console.log(e.name) }`,
			"InvalidAccessError;InvalidAccessError;InvalidAccessError;InvalidAccessError;SyntaxError;"},
		{`s.close(3000, 'x'); s.close(); console.log(s.readyState); s.send('late'); console.log(s.bufferedAmount)`, "close 1 3000 x;2;4;"},
	})
	says(t, told(1, {kind = .Opened}), "") // too late
	says(t, told(1, {kind = .Closed, code = 3000, data = transmute([]u8)string("x"), is_clean = true}), "end 3000 x true 3;")
	says(t, told(1, {kind = .Closed}), "")
	// One that the program does not begin hears of it later, like one that broke
	says(t, run(`s = new WebSocket('ws://full/'); s.onerror = () => console.log('error', s.readyState); s.onclose = e => console.log(e.code, e.wasClean); console.log(s.readyState)`), "socket 2 ws://full/ [];0;")
	strings.builder_reset(&said)
	clock += 10
	dom.timer_run(the_dom)
	says(t, strings.to_string(said), "error 3;1006 false;")
	free_all(context.temp_allocator)
}

// https://html.spec.whatwg.org/multipage/workers.html
@(private="file")
worker_begin :: proc(address, name: string) {
	if the_worker == nil {
		context.allocator = runtime.heap_allocator()
		the_worker = new(dom.Dom)
	}
	hooks := dom.Hooks {
		agent = "test",
		now = proc "contextless" (user_ptr: rawptr) -> f64 {return clock},
		base = base_of,
		parent_send = proc "contextless" (user_ptr: rawptr, data: []u8) -> bool {
			context = runtime.default_context()
			append(&sent, Sent{0, strings.clone(string(data), context.temp_allocator)})
			return true
		},
		parent_error = proc "contextless" (user_ptr: rawptr, news: ^dom.Worker_News) {
			context = runtime.default_context()
			fmt.sbprintf(&said, "wrong %s %s:%d;", news.text, news.name, news.line)
		},
		import_script = proc "contextless" (user_ptr: rawptr, address: string) -> (text: string, ok: bool) {
			context = runtime.default_context()
			return "var more = (self.more || 0) + 1", !strings.has_suffix(address, "none.js")
		},
		ask = proc "contextless" (user_ptr: rawptr, c: ^dom.Call) -> bool {
			context = runtime.default_context()
			fmt.sbprintf(&said, "ask %s;", c.address)
			return true
		},
	}
	assert(dom.worker_open(the_worker, worker_memory[:], address, name, hooks, 1))
	the_worker.vm.console = log
}

@(test)
dom_has_workers :: proc(t: ^testing.T) {
	in_worker :: proc(source: string) -> string {
		strings.builder_reset(&said)
		dom.worker_run(the_worker, source, "https://example.com:8080/w.js")
		return strings.clone(strings.to_string(said), context.temp_allocator)
	}
	// Gives all that waits to whoever it is for, until nobody says anything.
	carry :: proc() -> string {
		strings.builder_reset(&said)
		for at := 0; at < len(sent); at += 1 {
			bytes := transmute([]u8)sent[at].data
			if sent[at].serial != 0 {
				dom.worker_message(the_worker, bytes)
			} else {
				dom.worker_told(the_dom, 1, {kind = .Message, data = bytes})
			}
		}
		clear(&sent)
		return strings.clone(strings.to_string(said), context.temp_allocator)
	}
	all(t, {
		{`console.log(typeof DedicatedWorkerGlobalScope, Worker.length, Object.getPrototypeOf(Worker) === EventTarget)`, "undefined 1 true;"},
		{`for (var a of [[], ['http://['], ['https://example.org/w.js'], ['w.js', {type: 'x'}]]) try { new Worker(...a); console.log('made') } catch (e) { console.log(e.name) }`,
			"TypeError;SyntaxError;SecurityError;TypeError;"},
		{`var w = new Worker('../w.js#x', {name: 'näme', type: void 0}); console.log(String(w), w.onmessage)`,
			"worker 1 https://example.com:8080/w.js#x [näme] Classic false \"none\";[object Worker] null;"},
		{`new Worker('data:text/javascript;base64,YTtiKysr', {type: 'module', credentials: 'include'}); 0`, "worker 2 data:, [] Module true \"a;b+++\";"},
	})
	testing.expect(t, strings.has_suffix(run(`var u = URL.createObjectURL(new Blob(['let ', 'é'])); new Worker(u); 0`), " [] Classic false \"let é\";"))

	worker_begin("https://example.com:8080/w.js", "näme")
	defer dom.close(the_worker)
	says(t, in_worker(`console.log(self === globalThis, name, location.pathname, origin, String(self), self instanceof EventTarget, self instanceof DedicatedWorkerGlobalScope)`),
		"true näme /w.js https://example.com:8080 [object DedicatedWorkerGlobalScope] true true;")
	says(t, in_worker(`console.log(...['window', 'document', 'Node', 'HTMLElement', 'localStorage', 'alert', 'Window', 'history', 'Worker', 'Image'].map(n => typeof self[n]))`),
		"undefined undefined undefined undefined undefined undefined undefined undefined undefined undefined;")
	says(t, in_worker(`console.log(typeof fetch, typeof WebSocket, typeof ReadableStream, atob(btoa('x')), new URL('a', location).href, navigator.userAgent)`),
		"function function function x https://example.com:8080/a test;")
	says(t, in_worker(`importScripts('a.js', 'b.js'); console.log(more); try { importScripts('none.js') } catch (e) { console.log(e.name) }`), "2;NetworkError;")
	says(t, in_worker(`fetch('x'); 0`), "ask https://example.com:8080/x;")

	// There and back, with what a buffer leaves behind that went along
	in_worker(`onmessage = e => { console.log('w', e.data.n, e.origin === '', e.isTrusted, e.target === self); postMessage({n: e.data.n + 1, all: e.data, buffer: e.data.buffer}, [e.data.buffer]); console.log(e.data.buffer.byteLength) }`)
	run(`w.onmessage = e => console.log('p', e.data.n, e.data.all.map.get('k'), new Uint8Array(e.data.buffer).join(), e.data.all.buffer === e.data.buffer, e.target === w);
		var b = new Uint8Array([7, 8]).buffer; w.postMessage({n: 1, map: new Map([['k', 'v']]), buffer: b}, {transfer: [b]}); 0`)
	says(t, run(`console.log(b.byteLength)`), "0;")
	says(t, carry(), "w 1 true true true;0;p 2 v 7,8 true true;")
	says(t, run(`for (var a of [[() => 1], [document.body], [1, [{}]], [1, [new ArrayBuffer(1), b]]]) try { w.postMessage(...a); console.log('sent') } catch (e) { console.log(e.name) }`),
		"DataCloneError;DataCloneError;DataCloneError;DataCloneError;")

	// It hears although no script holds it
	run(`w.addEventListener('message', e => console.log('once', e.data), {once: true}); w.onmessage = null; w = null`)
	js.vm_gc(&the_dom.vm)
	in_worker(`postMessage('a'); postMessage('b')`)
	says(t, carry(), "once a;")

	// What nobody catches in it goes to the page
	says(t, in_worker(`setTimeout(() => { throw new Error('no') }); 0`), "")
	strings.builder_reset(&said)
	clock += 10
	testing.expect(t, dom.timer_run(the_worker))
	testing.expect(t, strings.has_prefix(strings.to_string(said), "wrong Uncaught Error: no https://example.com:8080/w.js:1;"), strings.to_string(said))
	run(`w = new Worker('v.js'); w.onerror = e => console.log(e.type, e.message, e.filename, e.lineno, e.colno, e instanceof ErrorEvent)`)
	strings.builder_reset(&said)
	dom.worker_told(the_dom, 4, {kind = .Error, text = "Uncaught x", name = "v.js", line = 3, column = 4})
	dom.worker_told(the_dom, 4, {kind = .Failed})
	dom.worker_told(the_dom, 4, {kind = .Failed}) // it is gone by now
	says(t, strings.to_string(said), "error Uncaught x v.js 3 4 true;error undefined undefined undefined undefined false;")
	says(t, run(`w = new Worker('u.js'); w.terminate(); w.terminate(); w.postMessage(1)`), "worker 5 https://example.com:8080/a/u.js [] Classic false \"none\";end 5;")

	// Bytes that are none of ours do no harm
	for bytes in ([][]u8{{}, {1}, {255, 255, 255, 255, 255, 255}}) {
		dom.worker_message(the_worker, bytes)
	}
	in_worker(`close(); onmessage = () => console.log('late')`)
	testing.expect(t, the_worker.is_closing)
	run(`w = new Worker('t.js')`)
	free_all(context.temp_allocator)
}

// What a script imports has the nonce of its element, also when that is gone by then, and so has what that imports.
@(test)
dom_passes_nonces_on :: proc(t: ^testing.T) {
	open(`<!DOCTYPE html><script nonce=abc>document.currentScript.remove(); setTimeout(() => import('./x.js').then(m => console.log(m.x)), 0)</script>
		<script>import('./z.js').catch(e => console.log('z'))</script><script type=module nonce=def src=m.js></script>`)
	strings.builder_reset(&said)
	read()
	clock += 10
	dom.timer_run(the_dom)
	got := load({{"/a/x.js", "import './y.js'; export let x = 'x'"}, {"/a/y.js", ""}, {"/a/m.js", "console.log('m')"}})
	testing.expect_value(t, strings.count(got, "nonce abc;"), 2)
	testing.expect_value(t, strings.count(got, "nonce def;"), 1)
	for part in ([]string{"x;", "z;", "m;"}) {
		testing.expectf(t, strings.contains(got, part), "%q has no %q", got, part)
	}
	free_all(context.temp_allocator)
}

@(test)
dom_has_custom_elements :: proc(t: ^testing.T) {
	open(`<!DOCTYPE html><style>:not(:defined) {display: none}</style><x-a id=one k=1 z=2><b>in</b></x-a><script>
		var log = [], say = (...a) => log.push(a.join(' '));
		class A extends HTMLElement {
			static observedAttributes = ['k'];
			field = 7;
			constructor() { super(); say('new', this.id || '-', this.childNodes.length) }
			connectedCallback() { say('in', this.id || '-') }
			disconnectedCallback() { say('out', this.id || '-') }
			attributeChangedCallback(n, o, v, s) { say('attr', n, o, v, s) }
		}
		customElements.whenDefined('x-a').then(c => { say('defined', c === A); console.log(log.join()); log = [] });
		log.push(getComputedStyle(one).display);
		customElements.define('x-a', A);
		say('after', one instanceof A, one.field, getComputedStyle(one).display);
	</script><x-a id=two></x-a><script>say('second'); console.log(log.join()); log = []</script>`)
	strings.builder_reset(&said)
	read()
	says(t, strings.to_string(said), "none,new one 1,attr k  1 ,in one,after true 7 inline,defined true;new two 0,in two,second;")
	says(t, run(`var x = document.createElement('x-a'); say('made', x.localName, x.constructor === A); x.setAttribute('k', 5); x.setAttribute('q', 5); say('set');
		x.k = 1; x.removeAttribute('k'); document.body.append(x); say('there'); document.body.prepend(x); x.remove(); console.log(log.join()); log = []`),
		"new - 0,made x-a true,attr k  5 ,set,attr k 5  ,in -,there,out -,in -,out -;")
	says(t, run(`document.body.innerHTML = '<p><x-a id=three k=0></x-a></p><template><x-a id=four></x-a></template>'; say('html');
		var t = document.querySelector('template'), c = t.content.cloneNode(true); say('clone', c.firstChild instanceof A); document.body.append(c); say('put');
		var i = document.importNode(t.content, true); say('import', i.firstChild instanceof A); var y = new A(); y.id = 'five'; document.body.append(y); console.log(log.join()); log = []`),
		"out one,out two,new three 0,attr k  0 ,in three,html,clone false,new four 0,in four,put,new four 0,import true,new - 0,in five;")
	says(t, run(`var e = f => { try { f(); console.log('fine') } catch (e) { console.log(e.name) } };
		e(() => customElements.define('x-a', class extends HTMLElement {})); e(() => customElements.define('x-b', A)); e(() => customElements.define('xb', class {}));
		e(() => customElements.define('x-c', 5)); e(() => new HTMLElement()); e(() => HTMLElement()); e(() => new (class extends HTMLElement {})());
		console.log(customElements.get('x-a') === A, customElements.get('x-z'), customElements.getName(A), customElements.getName(Date), window.customElements instanceof CustomElementRegistry)`),
		"NotSupportedError;NotSupportedError;SyntaxError;TypeError;TypeError;TypeError;TypeError;true undefined x-a null true;")
	says(t, run(`onerror = m => { console.log('told', m); return true };
		customElements.define('x-bad', class extends HTMLElement { constructor() { super(); throw new Error('bad') } });
		var b = document.createElement('x-bad'); console.log(b.localName, b.matches(':defined'), document.createElement('x-no').matches(':defined'), document.body.matches(':defined'));
		customElements.define('x-odd', class extends HTMLElement { constructor() { return {} } }); document.body.innerHTML = '<x-odd></x-odd>';
		customElements.define('x-old', function F() { return Reflect.construct(HTMLElement, [], F) }); console.log('ran')`),
		"told Uncaught Error: bad;x-bad false false true;told Uncaught TypeError: The constructor of a custom element has to return the element;ran;")
	// A callback can take away what others wait for, and make more of itself.
	says(t, run(`document.body.innerHTML = ''; log = [];
		customElements.define('x-eat', class extends HTMLElement { connectedCallback() { say('eat'); this.nextSibling?.remove(); if (log.length < 4) this.append(document.createElement('x-eat')) } });
		document.body.innerHTML = '<x-eat></x-eat><x-a id=lost></x-a>'; for (var i = 0; i < 2000; i++) document.createElement('x-a'); console.log(log.slice(0, 6).join())`),
		"eat,eat,eat,eat,new lost 0,new - 0;") // it has its class, but was never told to be in the page
	free_all(context.temp_allocator)
}

@(test)
dom_has_sheets :: proc(t: ^testing.T) {
	all(t, {
		{`var s = document.querySelector('style'), h = s.sheet, a = document.getElementById('a'), g = getComputedStyle(a), c = () => console.log(g.color, g.width);
			console.log(h instanceof CSSStyleSheet, h === s.sheet, h.ownerNode === s, h.cssRules.length, document.styleSheets.length, document.styleSheets[0] === h); c()`,
			"true true true 3 1 true;rgb(255, 0, 0) 10px;"},
		// The list follows, and what is put in counts
		{`var r = h.cssRules; console.log(h.insertRule('#a { color: rgb(0, 0, 255) }', r.length), r.length, r[3].selectorText, r[3].style.color, r[3].type); c()`, "3 4 #a rgb(0, 0, 255) 1;rgb(0, 0, 255) 10px;"},
		{`h.deleteRule(3); console.log(r.length); c()`, "3;rgb(255, 0, 0) 10px;"},
		{`r[0].style.width = '20px'; console.log(r[0].cssText, r[0].style.parentRule === r[0]); c()`, "#a { color: red; width: 20px; } true;rgb(255, 0, 0) 20px;"},
		{`console.log(r[1].constructor.name, r[1].conditionText, r[1].cssRules.length, r[1].cssRules[0].parentRule === r[1]); r[1].insertRule('#a{width:30px}', 0); c(); r[1].deleteRule(0); r[1].cssRules[0].style.width = '40px'; c()`,
			"CSSMediaRule (min-width: 1px) 1 true;rgb(255, 0, 0) 30px;rgb(255, 0, 0) 20px;"},
		{`console.log(r[2].name, r[2].cssRules.length, r[2].cssRules[0].keyText)`, "k 2 from;"},
		{`r[0].selectorText = 'b['; r[0].selectorText = '#b'; console.log(r[0].selectorText); c()`, "#b;rgb(0, 0, 0) 800px;"},
		{`h.disabled = true; c(); h.disabled = false; c()`, "rgb(0, 0, 0) 800px;rgb(0, 0, 0) 800px;"},
		{`for (var bad of ['b[ {}', 'a{} b{}', '', 'color: red', '/* a', 'a { b: "'])
			try { h.insertRule(bad); console.log('took', bad) } catch (e) { console.log(e.name) }
			try { h.insertRule('a{}', 9) } catch (e) { console.log(e.name) } try { h.deleteRule(9) } catch (e) { console.log(e.name) }
			try { h.replaceSync('') } catch (e) { console.log(e.name) }`,
			"SyntaxError;SyntaxError;SyntaxError;SyntaxError;SyntaxError;SyntaxError;IndexSizeError;IndexSizeError;NotAllowedError;"},
		// Another text is another sheet
		{`s.textContent = '#a { color: green'; console.log(s.sheet === h, h.ownerNode, s.sheet.cssRules[0].cssText); c()`, "false null #a { color: green};rgb(0, 128, 0) 800px;"},
		// Those that a script makes
		{`var n = new CSSStyleSheet(); n.replaceSync('/* first */ #a { color: rgb(1, 2, 3) } #a::before { content: "}ü" }'); console.log(n.cssRules.length, n.cssRules[1].cssText); c();
			document.adoptedStyleSheets = [n]; c(); document.adoptedStyleSheets.push(new CSSStyleSheet); console.log(document.adoptedStyleSheets.length); n.insertRule('#a { width: 5px }', 2); c()`,
			"2 #a::before { content: \"}ü\" };rgb(0, 128, 0) 800px;rgb(1, 2, 3) 800px;2;rgb(1, 2, 3) 5px;"},
		{`for (var i = 0; i < 1500; i++) document.body.style.setProperty('--c' + i, i); console.log(document.body.style.length, document.body.style.getPropertyValue('--c1499'), getComputedStyle(document.body).getPropertyValue('--c200'))`, "1504 1499 200;"},
		{`var bs = document.createElement("p").style; bs.setProperty("--a", 1); bs.setProperty("--ab", "x y"); bs.setProperty("--b", "2", "important"); bs.setProperty("--a", 3); bs.setProperty("--c", ")"); bs.setProperty("--ab", ""); bs.setProperty("--é", "ü"); bs.setProperty("--d", ""); bs.color = "red"; bs.setProperty("--e", " 5 "); console.log(bs.cssText, bs.length)`, "--a: 3; --b: 2 !important; --é: ü; color: red; --e: 5; 5;"},
		{`document.adoptedStyleSheets = []; c(); for (var bad of [[1], [s.sheet]]) try { document.adoptedStyleSheets = bad } catch (e) { console.log(e.name) }`, "rgb(0, 128, 0) 800px;TypeError;NotAllowedError;"},
		{`s.remove(); console.log(s.sheet, document.styleSheets.length); document.head.append(s); console.log(s.sheet.cssRules.length)`, "null 0;1;"},
		// As libraries do that make styles in scripts
		{`s.textContent = ''; for (var i = 0; i < 2000; i++) s.sheet.insertRule('.c' + i + ' { width: ' + i + 'px }', s.sheet.cssRules.length); a.className = 'c1234'; console.log(s.sheet.cssRules.length); c()`,
			"2000;rgb(0, 0, 0) 1234px;"},
		{`document.adoptedStyleSheets = [n]; document.adoptedStyleSheets.push(1, null); document.adoptedStyleSheets.length = 9; s.sheet.cssRules.length = 0; s.sheet.insertRule('b{}', 5); s.sheet.deleteRule(1900); c()`, "rgb(1, 2, 3) 5px;"},
	}, `<!DOCTYPE html><head><style>#a { color: red; width: 10px } @media (min-width: 1px) { b {} } @keyframes k { from { top: 0 } to { top: 1px } }</style></head><body style="margin:0"><div id=a>x</div>`)
}
