package browse

import "base:intrinsics"
import "lib:encoding/charset"
import "lib:fmt"
import "lib:strings"
import "lib:web/csp"
import "lib:crypto/random"
import "lib:web/dom"
import "lib:draw"
import "lib:web/html"
import "lib:ipc"
import "lib:math"
import "lib:web/js"
import "lib:web/layout"
import "lib:web/page"
import "lib:time"
import "lib:net/url"

/*
The scripts of the page in front, if the user lets its site run them. lib:web/dom has what they see and lib:web/js runs them; here is
when, for how long, with which memory, and which of them. [doc:services/65-browse#65] (65.30), [doc:security#3] (3.22)

- They only run in a page that a site has sent as HTML. That is decided once, before the page is read (`page_bytes`), and any
  other page has no VM at all. So nothing in it can become a script, whoever wrote it.
- They run in rounds between the other work of the window. One that goes on for too long is asked for the time and for the
  keys now and then, by `fuel_more`, and can be ended there. Then no other script of that page runs, but the page stays.
- What a script asks for from the outside is only noted while it runs, and done after it.
https://html.spec.whatwg.org/multipage/webappapis.html#event-loop-processing-model
*/

// Our choices
ROUND_US     :: u64(8_000) // for scripts, until the window gets a turn
RUN_US       :: u64(30_000_000) // for all that one event leads to, as one script of a large site can take 13 s in QEMU
LOOKS_US     :: u64(2_000_000) // to show what a script has changed: more of that a second time and it is too much
LOAD_US      :: u64(10_000_000) // our choice: how long `load` of the page waits for the pictures in sight
HIDDEN_US    :: u64(1_000_000) // between two rounds of timers while nobody can see the window
FUEL_PART    :: 100_000
HEAP_FIRST_BYTES :: 16 << 20
HEAP_LEAST_BYTES :: 4 << 20
RUNS_MOST    :: 640 // scripts that wait. The page of a large site has over 300 in its HTML
POLICY_BYTES :: BLOCK_BYTES // a longer one allows nothing

Scripts :: enum u8 {
	None, // the page can have none
	Off, // the user has not turned them on for this site
	On,
	Ended, // they took too much of something
}

@(private = "file")
Turn :: enum u8 {
	Free,
	Blocking, // the page is not read on before it has run
	Deferred, // after the page was read, one after the other
	Soon, // whenever it is there
}

// A script that has to be fetched, or the page for a frame, or the cues of a <track>
@(private = "file")
Run :: struct {
	node:      html.Ref,
	key:       Key,
	turn:      Turn,
	by_parser: bool,
	framed:    bool, // `node` is the <iframe>
	tracked:   bool, // or the <track>
	module:    enum u8 {No, New, Begun}, // a module, for which lib:web/dom knows what it waits for: `root`
	root:      int,
	serial:    u32,
}

// The text of a module that is on its way
@(private = "file")
Module_Part :: struct {
	module:    int, // of lib:web/dom, or 0 if this one is free
	type:      js.Module_Type,
	owner:     int, // see owner_of
	is_first:  bool, // the one that a worker begins with, which is there
	key:       Key,
	nonce:     [dom.NONCE_BYTES_MOST]u8,
	nonce_count: int,
	by_parser: bool,
}
@(private = "file")
MODULE_PARTS_MOST :: 32 // our choice
@(private = "file")
g_module_parts: [MODULE_PARTS_MOST]Module_Part

g_scripts: struct {
	state:     Scripts,
	dom:       ^dom.Dom,
	heap:      Heap,
	address:   Address, // of the page, for scripts
	began_us:  u64,
	began_unix_ms: i64,
	reads:     bool, // the page is not read to its end
	is_read:   bool, // and scripts know it
	is_loaded: bool,
	load_us:   u64, // when it does not wait for pictures any more, or 0
	grown:     bool, // more of the page is there
	version:   u32, // of the tree, that was last looked at
	look_due:  bool, // which is not shown yet
	looking:   bool, // it is being shown
	look_us:   u64, // not before that
	slow_looks: int, // that took more than LOOKS_US, after the page itself was there
	touched:   bool, // the user did something in this page
	scroll:    [2]int, // where the page was the last time
	place_due: bool, // and still has to go there
	round_us:  u64, // while nobody can see the window, only the timers that were due then may run,
	timers_us: u64, // and this is when the next such round is
	drawn_us:  u64, // when the window was last drawn for the sake of finding out whether anybody can
	more_due:  bool, // the last round did not get through all
	until_us:  u64, // for what runs now
	by_user:   bool, // who has ended it, and
	swallow:   bool, // the click that did is still on its way
	going:     Address, // where a script wants to go
	walks:     bool, // or by how many pages back or on
	walk:      int,
}
g_script_wrong: [4096]u8 // what nobody has caught, each once and with an end of line, for cost.odin
g_script_wrong_count: int
g_script_wrongs: int // how many there were
@(private = "file")
g_runs: [RUNS_MOST]Run
@(private = "file")
g_run_serial: u32
g_script_memory: struct { // of the last page that had one, for cost.odin
	taken, used, tables: int,
}
@(private = "file")
g_whole: [10 * url.BYTES_MOST + 64]u8 // where addresses are put together

// -- Beginning and end --

// Whether the page that is about to be read runs its scripts. `is_site`: a site has sent it as HTML.
scripts_open :: proc "contextless" (is_site: bool) -> bool {
	s := &g_scripts
	scripts_close()
	site: [SITE_BYTES]u8
	if is_site {
		s.state = .On if has_scripts(site_of(&site, page_address())) else .Off
	}
	if s.state != .On {
		pixels_resize(g_pixels_plan)
		return false
	}
	g_script_wrong_count, g_script_wrongs = 0, 0
	pixels_resize(g_pixels_plan / 4) // so that the window takes hardly more than without scripts
	s.dom = (^dom.Dom)(memory_try(size_of(dom.Dom)))
	if s.dom != nil {
		heap_open(&s.heap, 0, HEAP_FIRST_BYTES, HEAP_LEAST_BYTES)
	}
	if s.heap.bytes == 0 {
		scripts_close()
		pixels_resize(g_pixels_plan)
		s.state = .Ended
		note_set("Not enough memory for the scripts of this page. Close other windows and reload")
		return false
	}
	return true
}

// The page was given to lib:web/page, with `scripts`, and none of it was read yet.
scripts_start :: proc "contextless" () {
	s := &g_scripts
	address_set(&s.address, address_text(&entry().address))
	s.began_us, s.began_unix_ms = ipc.now_us(), ipc.now_unix() * 1000
	s.reads, s.scroll, s.place_due = true, entry().scroll, true
	hooks := dom.Hooks {
		agent = AGENT,
		now   = proc "contextless" (_: rawptr) -> f64 {return f64(ipc.now_us() - g_scripts.began_us) / 1000},
		more  = proc "contextless" (_: rawptr, bytes: int) -> int {return heap_more(&g_scripts.heap, bytes)},
		go    = proc "contextless" (_: rawptr, address: string) {address_set(&g_scripts.going, address)},
		move  = proc "contextless" (_: rawptr, address: string, push: bool) -> u32 {
			s := &g_scripts
			address_set(&s.address, address)
			s.dom.address = address_text(&s.address)
			return place_move(address, push)
		},
		walk = proc "contextless" (_: rawptr, by: int) {
			g_scripts.walk, g_scripts.walks = by, true
		},
		places = proc "contextless" (_: rawptr) -> int {return tab().count},
		fetch = proc "contextless" (_: rawptr, script: html.Ref) {run_add(script, .Soon, by_parser = false)},
		module = module_ask,
		sheet = sheet_read,
		picture = proc "contextless" (_: rawptr, img: html.Ref, asks: bool) -> dom.Picture {return picture_state(img, asks)},
		picture_pixels = proc "contextless" (_: rawptr, img: html.Ref) -> (draw.Surface, bool) {return picture_pixels(img)},
		allows = proc "contextless" (_: rawptr, kind: csp.Kind, node: html.Ref, text: string) -> bool {
			if kind == .Media { // a <track> that its own address has
				return policy_allows({kind = kind, address = text}, node)
			}
			if kind == .Address { // a script that its own address has. Who put it there is not known, so it counts as in the page.
				return policy_allows({kind = kind, address = text, by_parser = true}, node)
			}
			return policy_allows({kind = kind, text = text}, node)
		},
		store = store_of_page,
		base = base_of_page,
		cookies = cookies_of_page,
		cookie_set = cookie_of_page,
		ask = call_begin,
		ask_stop = call_stop,
		socket_open = line_open,
		socket_send = line_send,
		socket_close = line_close,
		worker_open = worker_open,
		worker_send = worker_send,
		worker_end = worker_end,
		sound_open = sound_open,
		sound_play = sound_play,
		sound_seek = sound_seek,
		sound_at = sound_at,
		sound_close = sound_close,
		sound_may = proc "contextless" (_: rawptr) -> bool {return g_scripts.touched},
		video_frame = video_frame,
		sends = control_sends,
		choice = control_choice,
		caret = control_caret,
		act = control_act,
		look = proc "contextless" (_: rawptr) -> bool {return places_now()},
		scroll = proc "contextless" (_: rawptr, id: html.Id, to: [2]f32) {
			if id == 0 {
				scroll_to({int(math.round(clamp(to.x, -1e8, 1e8))), int(math.round(clamp(to.y, -1e8, 1e8)))})
			} else if box, _ := layout.box_of(&g_page.l, id); box != 0 && page.scroll_box(g_page, box, to) {
				view_due()
			}
		},
		complain = proc "contextless" (_: rawptr, text: string) {
			wrong_add(text)
		},
	}
	if !dom.open(s.dom, g_page, ([^]u8)(s.heap.at)[:s.heap.bytes], address_text(&s.address), hooks, random_seed()) {
		scripts_end("Not enough memory for the scripts of this page")
		return
	}
	vm_set(&s.dom.vm)
}

random_seed :: proc "contextless" () -> (seed: u64) {
	random.fill(([^]u8)(&seed)[:size_of(seed)])
	return
}

// What a VM of the page or of a worker needs besides dom.Hooks
vm_set :: proc "contextless" (vm: ^js.VM) {
	vm.fuel, vm.on_fuel = FUEL_PART, fuel_more
	vm.clock = proc "contextless" (_: rawptr) -> i64 {return g_scripts.began_unix_ms + i64(ipc.now_us() - g_scripts.began_us) / 1000}
	vm.random_bytes = proc "contextless" (_: rawptr, into: []u8) -> bool {return random.fill(into)}
	preferences := ipc.window_preferences()
	vm.utc_offset = int(preferences.utc_offset_min)
	if city := int(preferences.city); city > 0 && city <= len(time.CITIES) {
		// the zone alone, as other browsers tell it: [doc:security#3] (3.22)
		js.zone_set(vm, time.CITIES[city - 1].zone)
	}
}

wrong_add :: proc "contextless" (text: string) {
	g_script_wrongs += 1
	line, _ := strings.line_at(text[:min(len(text), 300)], 0)
	known := string(g_script_wrong[:g_script_wrong_count])
	for at := 0; at < len(known); {
		same, end := strings.line_at(known, at)
		if same == line {
			return
		}
		at = end
	}
	if g_script_wrong_count + len(line) + 1 <= len(g_script_wrong) {
		g_script_wrong_count += copy(g_script_wrong[g_script_wrong_count:], line)
		g_script_wrong[g_script_wrong_count] = '\n'
		g_script_wrong_count += 1
	}
}

// Gives back all that the scripts had. Not from within one.
scripts_close :: proc "contextless" () {
	s := &g_scripts
	if s.dom != nil {
		g_script_memory = {s.heap.bytes + workers_size(), js.vm_used(&s.dom.vm) if s.heap.bytes > 0 else 0, size_of(dom.Dom)}
		workers_drop()
		dom.close(s.dom)
		ipc.memory_free(([^]u8)(s.dom), size_of(dom.Dom))
	}
	calls_drop()
	sounds_drop()
	lines_drop()
	kept_close()
	base_close()
	heap_close(&s.heap)
	intrinsics.mem_zero(s, size_of(g_scripts))
	g_runs, g_module_parts = {}, {}
	told_clear()
}

// The page goes on without them: what is still to come of it is read now.
@(private = "file")
scripts_end :: proc "contextless" (why: string) {
	reads, scroll, place_due, touched := g_scripts.reads, g_scripts.scroll, g_scripts.place_due, g_scripts.touched
	ended_at: [size_of(g_scripts.dom.ended_at)]u8
	count := 0
	if g_scripts.dom != nil {
		ended_at, count = g_scripts.dom.ended_at, g_scripts.dom.ended_at_count
	}
	scripts_close()
	for reads && page.read_on(g_page) != 0 {}
	s := &g_scripts
	s.state, s.scroll, s.place_due, s.touched = .Ended, scroll, place_due, touched
	note_set(why)
	line: [400]u8
	wrong_add(fmt.bprintf(line[:], "%s, at %s", why, string(ended_at[:count])) if count > 0 else why)
	page_grown()
	g_states_due = true
}

scripts_flip :: proc "contextless" () {
	site: [SITE_BYTES]u8
	name := site_of(&site, page_address())
	if g_scripts.state == .None || name == "" {
		note_set("Scripts only run in pages that a site has sent")
		return
	}
	on := g_scripts.state == .Off
	scripts_keep(name, on)
	history_touch()
	history_save() // now: another window that opens meanwhile has to know as well
	page_leave()
	page_show() // from memory, so it works for the answer to a form as well
	if g_scripts.state != .Ended {
		note_set("Scripts run on this site from now on. J turns them off" if on else "Scripts do not run on this site any more")
	}
}

// -- One step after the other --

run_begin :: proc "contextless" () {
	g_scripts.until_us = ipc.now_us() + RUN_US
}

/*
Asked in the middle of a script, so nothing of the page or the VM may be used here. It only looks at the keys, which are
taken as always when the script is over.
*/
fuel_more :: proc "contextless" (_: rawptr) -> i64 {
	s := &g_scripts
	e := &ipc.g_window.events
	for at := e.popped; at != intrinsics.atomic_load(&e.pushed); at += 1 {
		event := e.items[at % ipc.EVENTS_MOST]
		#partial switch event.kind {
		case .Close: s.by_user = true
		case .Key: s.by_user |= event.down && event.code == USAGE_ESCAPE
		case .Button:
			if event.down && event.code == 1 && draw.contains(g_stop_place, {int(event.x), int(event.y)}) {
				s.by_user, s.swallow = true, true
			}
		}
	}
	return 0 if s.by_user || ipc.now_us() > s.until_us else FUEL_PART
}

// Runs what is due, for a while. True if it did anything.
scripts_step :: proc "contextless" (now: u64) -> (did: bool) {
	s := &g_scripts
	if g_view.w <= 0 {
		return
	}
	if s.state == .On && s.dom != nil {
		e := &ipc.g_window.events
		s.more_due = false
		for s.dom.ended == .None && s.going.count == 0 && !s.walks {
			of_page := work_one(now)
			of_workers := workers_work(now)
			if !of_page && !of_workers {
				break
			}
			did = true
			if ipc.now_us() - now > ROUND_US || e.popped != intrinsics.atomic_load(&e.pushed) {
				s.more_due = true
				break
			}
		}
		if did {
			cost_note(.Scripts, now)
		}
		if s.dom.ended != .None || s.slow_looks > 1 {
			memory := s.dom.ended == .Out_Of_Memory
			swallow := s.swallow
			scripts_end(
				"The scripts of this page were stopped. Reload to run them again" if s.by_user else
				"The scripts of this page were ended: they need more memory than there is" if memory else
				"The scripts of this page were ended: they change too much of it" if s.dom.ended == .None else
				"The scripts of this page were ended: one took too long")
			s.swallow = swallow
			return true
		}
		scripts_grown()
		if s.version != s.dom.version {
			s.version, s.look_due = s.dom.version, true
			title_take()
		}
		// What was drawn is gone if the page had to make room, and then it cannot wait.
		if s.look_due && !g_fresh && (now >= s.look_us || g_page.l.out_count == 0) {
			s.look_due, s.looking, g_states_due = false, true, true
		}
		if s.going.count > 0 {
			go()
			return true
		}
		if s.walks { // https://html.spec.whatwg.org/multipage/nav-history-apis.html#delta-traverse
			s.walks = false
			if s.walk == 0 {
				reload()
			} else {
				history_go(s.walk)
			}
			return true
		}
	}
	if s.place_due && !s.reads && !s.look_due && !g_states_due && g_due == .None && !g_fresh {
		s.place_due = false
		if !s.touched {
			if s.scroll != {} {
				scroll_to(s.scroll)
			} else {
				fragment_go()
			}
		}
	}
	return
}

// Gives a sheet of the page that scripts have changed, and at the end those that they have made. False if it is as it came.
scripts_sheet_give :: proc "contextless" (node: html.Id, number: int) -> bool {
	return g_scripts.dom != nil && dom.sheet_give(g_scripts.dom, node, number)
}

// Whether lib:web/dom fetches and gives the sheet of a <link> itself. Without scripts it counts by its `href`, if it has one.
scripts_sheet_is_module :: proc "contextless" (node: html.Id) -> bool {
	return g_scripts.dom != nil && dom.sheet_is_module(g_scripts.dom, node)
}

scripts_sheets_give :: proc "contextless" () {
	if g_scripts.dom != nil {
		dom.adopted_give(g_scripts.dom)
	}
}

// The text of a sheet for scripts. Another site has to allow that, as for a script whose errors are told.
@(private = "file")
sheet_read :: proc "contextless" (_: rawptr, link: html.Ref) -> (text: string, state: dom.Sheet_State) {
	for &s in g_sheets[:g_sheet_count] {
		if s.node != link || s.parent != 0 {
			continue
		}
		said, _, ok := sheet_text(&s)
		r := resource_of(s.key)
		if !ok || r == nil {
			return
		}
		page, _ := url.parse(page_address())
		from, _ := url.parse(address_text(&r.url))
		if r.mode == .Plain && (r.strayed || !url.same_origin(page, from)) {
			return "", .Foreign
		}
		return said, .There
	}
	return
}

// Looks for sheets and more in what has come into the page by its scripts, or while it is read.
scripts_grown :: proc "contextless" () {
	s := &g_scripts
	if s.dom != nil && (s.grown || s.dom.sheets_due) {
		s.grown, s.dom.sheets_due = false, false
		s.dom.trees_due = false
		page_grown()
	} else if s.dom != nil && s.dom.trees_due {
		s.dom.trees_due = false
		if g_due != .Looks && !g_fresh && (trees_link(&g_page.d) || !page.trees_give(g_page, adds = false)) {
			page_grown()
		}
	}
}

// Whether a shadow tree has a <link>, whose sheet may not have been asked for yet
@(private = "file")
trees_link :: proc "contextless" (d: ^html.Document) -> bool {
	for id in 1 ..< d.node_count {
		n := &d.nodes[id]
		if n.kind == .Element && n.tag == .Link && html.host_of(d, html.root_of(d, html.Id(id))) != 0 {
			known := false
			href, _ := html.attr(d, html.Id(id), "href")
			address: Address
			if scripts_sheet_is_module(html.Id(id)) || !address_from(&address, href) {
				continue
			}
			h := address_hash(address_text(&address))
			for &s in g_sheets[:g_sheet_count] {
				known |= s.shaded && s.hash == h
			}
			if !known {
				return true
			}
		}
	}
	return false
}

// Whether those who look at places can be told of them: all that changed is laid out.
@(private = "file")
sights_ready :: proc "contextless" () -> bool {
	s := &g_scripts
	return !g_fresh && g_due == .None && !g_states_due && !s.look_due && s.version == s.dom.version && page.is_laid(g_page) && dom.sights_due(s.dom)
}

// Something of the page was laid out again, which took that long. `is_change`: not because more of it came.
scripts_looked :: proc "contextless" (took_us: u64, is_change: bool) {
	s := &g_scripts
	if s.state == .On {
		s.look_us = ipc.now_us() + 4 * took_us // so that most of the time is left for the user
		s.slow_looks += int(s.looking && is_change && s.is_loaded && took_us > LOOKS_US)
		s.looking = false
	}
}

// When there is something to do again, or 0
scripts_due :: proc "contextless" (now: u64) -> (due: u64) {
	s := &g_scripts
	if s.state != .On || s.dom == nil {
		return
	}
	if s.look_due && !g_fresh {
		due = max(s.look_us, 1)
	}
	if sights_ready() || g_view.w > 0 && (s.more_due || lines_have_news()) {
		due = 1
	}
	for at in ([3]u64{calls_due(), workers_due(), s.load_us if !s.is_loaded && s.load_us > now else 0}) {
		if at != 0 {
			due = min(due, at) if due != 0 else at
		}
	}
	if at, has := dom.timer_due(s.dom, frames = g_sight_ok); has {
		at_us := s.began_us + u64(max(at, 0) * 1000)
		if !g_sight_ok && at_us > s.round_us {
			at_us = max(at_us, s.timers_us)
		}
		due = min(due, at_us) if due != 0 else at_us
	}
	return max(due, now + 1) if due != 0 else 0
}

// Whether the page only waits for a script before there is anything to see of it.
scripts_hold :: proc "contextless" () -> bool {
	return g_scripts.state == .On && g_scripts.reads && (g_page.d.body == 0 || g_page.d.nodes[g_page.d.body].first == 0)
}

@(private = "file")
work_one :: proc "contextless" (now: u64) -> bool {
	s := &g_scripts
	d := s.dom
	run_begin()
	if dom.canvas_drawn(d) {
		view_due()
	}
	if told_send() || calls_tell(d, now, owner = 0) || lines_tell(d, owner = 0) {
		return true
	}
	if d.pictures_due {
		pictures_forget() // which one an element means is only looked up once
		page_due(.Places)
	}
	if g_picture_news {
		g_picture_news = false
		dom.pictures_came(d)
	}
	if dom.pictures_tell(d) {
		return true
	}
	if sights_ready() {
		view_sync()
		if dom.sights_tell(d) {
			return true
		}
	}
	for &r in g_runs {
		if r.turn != .Free && r.module == .New {
			r.root, r.module = dom.module_begin(d, r.node, r.by_parser), .Begun
			if r.root < 0 {
				r = {}
			}
			return true
		}
	}
	if modules_take(d, owner = 0) || dom.modules_step(d) {
		return true
	}
	if s.reads {
		blocking := run_next(.Blocking)
		if blocking == nil {
			script, waits := dom.read_on(d)
			s.grown = true
			if waits {
				node := html.find(&g_page.d, script)
				_, soon := html.attr(&g_page.d, node, "async")
				_, late := html.attr(&g_page.d, node, "defer")
				late ||= dom.script_kind(d, node) == .Module
				run_add(script, .Soon if soon else .Deferred if late else .Blocking, by_parser = true)
			} else {
				s.reads = false
				dom.read_over(d)
			}
			return true
		}
		if is_ready(blocking) {
			run_do(blocking)
			return true
		}
	}
	for &r in g_runs {
		if r.turn == .Soon && is_ready(&r) {
			run_do(&r)
			return true
		}
	}
	if !s.reads && !s.is_read {
		late := run_next(.Deferred)
		if late == nil {
			s.is_read = true
			dom.read_end(d)
			return true
		}
		if is_ready(late) {
			run_do(late)
			return true
		}
	}
	if s.is_read && !s.is_loaded && !runs_wait() && !sheets_waiting() {
		if s.load_us == 0 {
			s.load_us = now + LOAD_US
		}
		if now >= s.load_us || !pictures_waiting() {
			s.is_loaded = true
			dom.load_end(d)
			return true
		}
	}
	if !g_sight_ok && now >= s.timers_us {
		s.round_us, s.timers_us = now, now + HIDDEN_US
	}
	due, has := dom.timer_due(d, frames = g_sight_ok)
	if !has || s.began_us + u64(max(due, 0) * 1000) > (ipc.now_us() if g_sight_ok else s.round_us) {
		return false
	}
	if g_sight_ok && now > s.drawn_us + HIDDEN_US { // only one that draws hears that it is out of sight
		s.drawn_us, g_view_due = now, true
	}
	return dom.timer_run(d, frames = g_sight_ok)
}

// -- Scripts with an address -- https://html.spec.whatwg.org/multipage/scripting.html#script-processing-model

// Asks for one. This can be in the middle of a script, so the VM must not be used.
@(private = "file")
run_add :: proc "contextless" (script: html.Ref, turn: Turn, by_parser: bool) {
	d := &g_page.d
	node := html.find(d, script)
	framed, tracked := is_frame(node), is_track(node)
	r: ^Run
	for &one in g_runs {
		if (framed || tracked) && one.turn != .Free && one.node == script { // it goes elsewhere now
			one = {}
		}
		if r == nil && one.turn == .Free {
			r = &one
		}
	}
	if r == nil {
		wrong_add("The page has more scripts than browse can keep, so some never run")
		return
	}
	g_run_serial += 1
	r^ = {node = script, turn = turn, by_parser = by_parser, framed = framed, tracked = tracked, serial = g_run_serial}
	if !framed && !tracked && dom.script_kind(g_scripts.dom, node) == .Module {
		r.module = .New
		return
	}
	if framed || tracked || html.root_of(d, node) != html.ROOT { // what a frame has counts from there
		address: Address
		whole, ok := dom.script_address(g_scripts.dom, script, address.bytes[:])
		if !ok || !is_web(whole) || !policy_allows({kind = run_kind(r), address = whole, by_parser = by_parser}, script) {
			return // without a key it counts as one that did not come
		}
		if framed {
			r.key = frame_ask(without_fragment(whole))
		} else if tracked { // https://html.spec.whatwg.org/multipage/media.html#start-the-track-processing-model
			mode := script_mode(d.nodes[node].parent)
			page, _ := url.parse(page_address())
			if to, _ := url.parse(whole); mode != .Plain || url.same_origin(page, to) {
				r.key = part_ask(without_fragment(whole), .Text, mode)
			}
		} else {
			r.key = part_ask(without_fragment(whole), .Script, script_mode(node))
		}
		return
	}
	base_take()
	src, _ := html.attr(d, node, "src")
	coded: Address
	fits: bool
	if src, fits = charset.query_encode(coded.bytes[:], src, d.charset); !fits {
		return // here too
	}
	if 6 * g_base.count + 4 * len(src) + 64 > len(g_whole) {
		return // without a key it counts as one that did not come
	}
	href, result := js.address_resolve(src, address_text(&g_base), g_whole[:])
	if result != .Valid || len(href) > url.BYTES_MOST || !is_web(href) || !policy_allows({kind = .Address, address = href, by_parser = by_parser}, script) {
		return
	}
	r.key = part_ask(without_fragment(href), .Script, script_mode(node))
}

// What the page has to allow for it
@(private = "file")
run_kind :: proc "contextless" (r: ^Run) -> csp.Kind {
	return .Frame if r.framed else .Media if r.tracked else .Address
}

@(private = "file")
script_mode :: proc "contextless" (node: html.Id) -> Mode {
	cross, has := html.attr(&g_page.d, node, "crossorigin")
	return .Plain if !has else .Credentials if html.same(cross, "use-credentials") else .Anonymous
}

@(private = "file")
is_frame :: proc "contextless" (node: html.Id) -> bool {
	n := &g_page.d.nodes[node]
	return node != 0 && n.kind == .Element && n.space == .None && (n.tag == .Iframe || n.tag == .Frame)
}

@(private = "file")
is_track :: proc "contextless" (node: html.Id) -> bool {
	n := &g_page.d.nodes[node]
	return node != 0 && n.kind == .Element && n.space == .None && n.tag == .Track
}

// Asks for the page in a frame, which is of the site of the page. Never one that is there, as nobody has looked at its head for that.
@(private = "file")
frame_ask :: proc "contextless" (address: string) -> (k: Key) {
	k = resource_new(address, part = true) or_else {}
	if r := resource_of(k); r != nil {
		r.type, r.by, r.framed = .Html, page_key(), true
	}
	return
}

@(private = "file")
run_next :: proc "contextless" (turn: Turn) -> (first: ^Run) {
	for &r in g_runs {
		if r.turn == turn && (first == nil || r.serial < first.serial) {
			first = &r
		}
	}
	return
}

// Whether the `load` of the page has to wait for one of them, which it does not for a <track>
@(private = "file")
runs_wait :: proc "contextless" () -> bool {
	for &r in g_runs {
		if r.turn == .Soon && !r.tracked {
			return true
		}
	}
	return false
}

@(private = "file")
is_ready :: proc "contextless" (r: ^Run) -> bool {
	if r.module != .No {
		return r.module == .Begun && dom.module_ready(g_scripts.dom, r.root)
	}
	part := resource_of(r.key)
	return part == nil || part.state == .Done || part.state == .Failed
}

// Hooks.module. This can not be in the middle of a script.
module_ask :: proc "contextless" (user_ptr: rawptr, module: int, address, nonce: string, by_parser, shares: bool) -> dom.Module_Answer {
	is_data := url.is_data(address)
	owner := owner_of(user_ptr)
	type := dom.module_type(owner_dom(owner), module)
	is_first := type == .Script && worker_begins_with(owner, address)
	if !is_first && (!is_data && (len(address) > url.BYTES_MOST || !is_web(address)) || !module_allowed(owner, type, {address = address, nonce = nonce, by_parser = by_parser})) {
		module_missing(address, "the site does not allow it")
		return .Refused
	}
	if is_data && !is_first {
		return .Here
	}
	busy := 0
	for &m in g_module_parts {
		if m.module != 0 {
			busy += 1
			continue
		}
		key: Key
		if !is_first {
			key = part_ask(without_fragment(address), .Css if type == .Css else .Script, .Credentials if shares else .Anonymous)
			if key == {} {
				break
			}
		}
		m = {module = module, type = type, owner = owner, is_first = is_first, key = key, by_parser = by_parser}
		m.nonce_count = copy(m.nonce[:], nonce)
		return .Asked
	}
	return .Later if busy > 0 else .Refused
}

// Whether the policy of the page lets it have that. It says nothing of sheets here, and a text is like what a script asks for.
// https://fetch.spec.whatwg.org/#concept-request-destination
@(private = "file")
module_allowed :: proc "contextless" (owner: int, type: js.Module_Type, ask: csp.Ask) -> bool {
	ask := ask
	ask.kind = .Connect if type == .Text else .Address
	return type == .Css || owner_allows(owner, ask)
}

// Whether a server has sent what a module of that type can be
@(private = "file")
module_fits :: proc "contextless" (type: js.Module_Type, part: ^Resource) -> bool {
	return type == .Text || part.type == (.Css if type == .Css else .Script)
}

// Gives one of the texts that came to lib:web/dom.
// https://html.spec.whatwg.org/multipage/webappapis.html#fetch-a-single-module-script
modules_take :: proc "contextless" (d: ^dom.Dom, owner: int) -> bool {
	for &m in g_module_parts {
		if m.module != 0 && m.owner == owner && m.is_first {
			module := m.module
			m = {}
			text, fits := worker_module_text(owner)
			dom.module_came(d, module, text, d.address, fits)
			return true
		}
		part := resource_of(m.key)
		if m.module == 0 || m.owner != owner || part != nil && part.state != .Done && part.state != .Failed {
			continue
		}
		one := m
		m = {}
		if part == nil || part.state != .Done || !module_fits(one.type, part) || part.status >= 400 {
			module_missing(address_text(&part.asked) if part != nil else "",
				"it is not there any more" if part == nil else string(part.wrong[:part.wrong_count]) if part.state != .Done else
				"its server says that there is an error" if part.status >= 400 else "it is not sent as what it should be")
			dom.module_came(d, one.module, "", "", false)
			return true
		}
		asked, came := address_text(&part.asked), address_text(&part.url)
		is_fine := module_allowed(owner, one.type, {address = came, nonce = string(one.nonce[:one.nonce_count]), by_parser = one.by_parser, moved = asked != came})
		data := resource_bytes(part)
		_, skip := charset.bom_read(data)
		text, fits := script_text(part, data, skip, .Utf8) // whatever its server says
		name: Address
		address_set(&name, came)
		if !is_fine || !fits {
			module_missing(asked, "the site does not allow it" if !is_fine else "there is not enough memory")
		}
		dom.module_came(d, one.module, text, address_text(&name), is_fine && fits)
		return true
	}
	return false
}

// The worker that asked for them is gone.
module_parts_drop :: proc "contextless" (owner: int) {
	for &m in g_module_parts {
		if m.owner == owner {
			m = {}
		}
	}
}

scripts_use :: proc "contextless" (index: int) -> bool {
	for r in g_runs {
		if r.turn != .Free && r.key.index == index && r.key.serial == g_resources[index].serial {
			return true
		}
	}
	for m in g_module_parts {
		if m.module != 0 && m.key.index == index && m.key.serial == g_resources[index].serial {
			return true
		}
	}
	return workers_use({index, g_resources[index].serial})
}

// The server of a script leads elsewhere. https://www.w3.org/TR/CSP3/#match-url-to-source-expression
scripts_may_move :: proc "contextless" (k: Key, address: string) -> bool {
	for &r in g_runs {
		if r.turn != .Free && r.key == k && policy_allows({kind = run_kind(&r), address = address, by_parser = r.by_parser, moved = true}, r.node) {
			return true
		}
	}
	for &m in g_module_parts {
		if m.module != 0 && m.key == k && module_allowed(m.owner, m.type, {address = address, nonce = string(m.nonce[:m.nonce_count]), by_parser = m.by_parser, moved = true}) {
			return true
		}
	}
	return workers_may_move(k, address)
}

@(private = "file")
run_do :: proc "contextless" (r: ^Run) {
	run := r^
	r^ = {}
	d := g_scripts.dom
	if run.module != .No {
		dom.module_run(d, run.root)
		return
	}
	node := html.find(&g_page.d, run.node)
	part := resource_of(run.key)
	if node == 0 {
		return
	}
	if run.framed {
		frame_do(run.node, part)
		return
	}
	if run.tracked {
		track_do(run.node, part)
		return
	}
	if part == nil || part.state != .Done || !is_script(part) {
		script_missing(run.node, "it did not come" if part == nil || part.state != .Done else "its server says that it is none")
		return
	}
	// It may have come for another page that allows more.
	asked, came := address_text(&part.asked), address_text(&part.url)
	data := resource_bytes(part)
	is_fine := policy_allows({kind = .Address, address = came, by_parser = run.by_parser, moved = asked != came}, run.node)
	if integrity, _ := html.attr(&g_page.d, node, "integrity"); integrity != "" {
		// Else a page could find out what another server says to this user. https://fetch.spec.whatwg.org/#main-fetch
		page, _ := url.parse(page_address())
		from, _ := url.parse(came)
		is_fine &&= (part.mode != .Plain || !part.strayed && url.same_origin(page, from)) && csp.is_intact(integrity, data)
	}
	if !is_fine {
		script_missing(run.node, "the page does not allow it")
		return
	}
	// https://html.spec.whatwg.org/multipage/webappapis.html#fetch-a-classic-script
	encoding, skip := charset.bom_read(data)
	if skip == 0 {
		encoding = part.charset
		if encoding == .Unknown {
			named, _ := html.attr(&g_page.d, node, "charset")
			encoding = charset.encoding_find(named, .Unknown)
		}
		if encoding == .Unknown {
			encoding = g_page.d.charset
		}
	}
	text, fits := script_text(part, data, skip, encoding)
	if !fits {
		script_missing(run.node, "there is not enough memory")
		return
	}
	name: Address // the part can be gone before the script is through
	address_set(&name, came)
	dom.script_run(d, run.node, text, address_text(&name))
}

// Gives a frame its page, or says that there is none.
@(private = "file")
frame_do :: proc "contextless" (frame: html.Ref, part: ^Resource) {
	if part == nil || part.state != .Done || part.type != .Html && part.type != .Xml {
		script_missing(frame, string(part.wrong[:part.wrong_count]) if part != nil && part.state == .Failed else "it is no page")
		return
	}
	data := resource_bytes(part)
	if len(data) != part.count {
		script_missing(frame, "there is not enough memory")
		return
	}
	name: Address // the part can be gone before its scripts are through
	address_set(&name, address_text(&part.url))
	dom.script_run(g_scripts.dom, frame, string(data), address_text(&name), type = dom.PAGE_HTML if part.type == .Html else dom.PAGE_XML, said = part.charset)
}

// Gives a <track> the text of its file, or says that there is none. Whether it is WebVTT is found in it, and not in what its server says.
@(private = "file")
track_do :: proc "contextless" (track: html.Ref, part: ^Resource) {
	if part == nil || part.state != .Done {
		script_missing(track, "it did not come")
		return
	}
	came := address_text(&part.url)
	page, _ := url.parse(page_address())
	from, _ := url.parse(came)
	if part.mode == .Plain && (part.strayed || !url.same_origin(page, from)) || !policy_allows({kind = .Media, address = came, moved = true}, track) {
		script_missing(track, "the page does not allow it")
		return
	}
	text, fits := script_text(part, resource_bytes(part), 0, .Utf8)
	if !fits {
		script_missing(track, "there is not enough memory")
		return
	}
	dom.script_run(g_scripts.dom, track, text, "")
}

// A part as a script reads it, in g_flat, where `data` is. One in UTF-8 never gets longer, so that can be done in its place.
script_text :: proc "contextless" (part: ^Resource, data: []u8, skip: int, encoding: charset.Encoding) -> (text: string, fits: bool) {
	data, before := data, 0
	(len(data) == part.count) or_return
	if encoding != .Utf8 || !charset.is_utf8(data[skip:]) {
		before = 2 * part.count // as a byte can become three
		data = resource_bytes(part, before)
		(len(data) == part.count) or_return
	}
	count, _ := charset.decode(g_flat[:before + part.count], data[skip:], encoding)
	return string(g_flat[:count]), true
}

@(private = "file")
module_missing :: proc "contextless" (address, why: string) {
	line: [300]u8
	wrong_add(fmt.bprintf(line[:], "No module from %s: %s", address[:min(len(address), 200)], why))
}

// It will not run, which about:memory says too, as a page without one of its scripts often stays empty.
@(private = "file")
script_missing :: proc "contextless" (script: html.Ref, why: string) {
	src, _ := html.attr(&g_page.d, html.find(&g_page.d, script), "src")
	line: [200]u8
	said := fmt.bprintf(line[:], "No %s from %s: %s", "page for a frame" if is_frame(html.find(&g_page.d, script)) else "cues" if is_track(html.find(&g_page.d, script)) else "script", src[:min(len(src), 140)], why)
	if !dom.script_fail(g_scripts.dom, script) {
		wrong_add(said)
	}
}

/*
What a server calls something else than a script is still run as one, but not pictures, sheets, sound or video, and nothing
if the server says that it means what it says.
https://fetch.spec.whatwg.org/#should-response-to-request-be-blocked-due-to-mime-type?
https://fetch.spec.whatwg.org/#should-response-to-request-be-blocked-due-to-nosniff?
*/
is_script :: proc "contextless" (r: ^Resource) -> bool {
	#partial switch r.type {
	case .Script:                      return true
	case .Text, .Unknown, .Html, .Xml: return !r.exact
	}
	return false
}

// -- What the site allows --

// Notes what the head of an answer says about scripts. Without room for all of it no script is allowed.
// https://www.w3.org/TR/CSP3/#parse-response-csp
policy_take :: proc "contextless" (r: ^Resource, head: string) {
	policy_drop(r)
	at := 0
	for value in ipc.http_field(head, "Content-Security-Policy", &at) {
		if r.policy == 0 {
			ok: bool
			if r.policy, ok = block_new(r); !ok {
				r.policy, r.policy_lost = 0, true
				return
			}
		}
		count, fits := csp.needed(block_at(r.policy)[r.policy_count:POLICY_BYTES], value)
		if !fits {
			r.policy_lost = true
			return
		}
		r.policy_count += count
	}
}

policy_allows :: proc "contextless" (ask: csp.Ask, node: html.Ref = {}) -> bool {
	e := entry()
	r := resource_of(e.key) if e != nil else nil
	if r == nil || r.policy_lost {
		return false
	}
	d := &g_page.d
	ask := ask
	ask.page = page_address()
	if id := html.find(d, node); id != 0 {
		ask.nonce, _ = html.attr(d, id, "nonce")
	}
	if r.policy != 0 && !csp.allows(string(block_at(r.policy)[:r.policy_count]), ask) {
		return false
	}
	// https://html.spec.whatwg.org/multipage/semantics.html#attr-meta-http-equiv-content-security-policy
	for id := d.nodes[d.head].first if d.head != 0 else 0; id != 0; id = d.nodes[id].next {
		if d.nodes[id].tag != .Meta || d.nodes[id].kind != .Element {
			continue
		}
		if what, _ := html.attr(d, id, "http-equiv"); !html.same(what, "content-security-policy") {
			continue
		}
		if text, _ := html.attr(d, id, "content"); !csp.allows(text, ask, in_page = true) {
			return false
		}
	}
	return true
}

// -- Where scripts want to go --

@(private = "file")
go :: proc "contextless" () {
	s, t := &g_scripts, tab()
	to := s.going
	s.going.count = 0
	target := address_text(&to)
	if !is_web(target) || resource_of(t.pending) != nil { // where the user goes counts, and so does the first of several
		return
	}
	e := entry()
	is_place := len(without_fragment(target)) < len(target) && without_fragment(target) == without_fragment(address_text(&s.address))
	if is_place && target != address_text(&s.address) {
		if s.touched {
			navigate(g_tab, target, "")
			return
		}
		address_set(&e.address, target)
		fragment_go()
		scripts_moved()
		return
	}
	// A page that sends everybody on is none to go back to.
	// https://html.spec.whatwg.org/multipage/browsing-the-web.html#the-navigation-must-be-a-replace
	replaces := !s.touched || target == address_text(&s.address)
	from: Address
	address_set(&from, page_address())
	at_home := is_near()
	navigate(g_tab, target, address_text(&from), to = t.at if replaces else -1)
	if r := resource_of(t.pending); r != nil {
		r.outside = !at_home
	}
}

// The user or a script went to another place in the page.
scripts_moved :: proc "contextless" () {
	s := &g_scripts
	if s.state != .On || s.dom == nil {
		return
	}
	tell({}, .Moved)
}

// Tells them, once they get to it.
place_send :: proc "contextless" () {
	s, e := &g_scripts, entry()
	was := s.address
	address_set(&s.address, address_text(&e.address))
	s.dom.address = address_text(&s.address)
	dom.moved(s.dom, address_text(&was), e.serial)
}
