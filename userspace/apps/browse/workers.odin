package browse

import "base:intrinsics"
import "lib:encoding/charset"
import "lib:fmt"
import "lib:ipc"
import "lib:net/url"
import "lib:web/csp"
import "lib:web/dom"
import "lib:web/html"

/*
The workers of the page on show. [doc:services/65-browse#65] (65.36), [doc:security#3] (3.23)

Each has its own Dom, VM and heap, and nothing of the page: they only give each other bytes. They run in this program and take
turns with the page, so one that is busy still holds up the window, for as long as a script of the page may.
*/

WORKERS_MOST     :: 8 // our choice: for one window
QUEUE_BYTES_MOST :: 32 << 20 // our choice: of messages that wait, each way
@(private = "file")
WORKER_HEAP_BYTES :: 4 << 20 // our choice: what one has at first,
@(private = "file")
WORKER_HEAP_LEAST :: 1 << 20 // or this if there is not much

@(private = "file")
Queue_Kind :: enum u32 {Message, Error}

// Before each that waits
@(private = "file")
Queue_Head :: struct {
	bytes:        u32,
	kind:         Queue_Kind,
	line, column: i32, // of an Error, whose bytes are its text and then the name of its script
	name_bytes:   u32,
}

@(private = "file")
Queue :: struct {
	room:        []u8,
	from, count: int,
}

@(private = "file")
Worker :: struct {
	serial:     u32, // of the page, or 0: this place is free
	kind:       dom.Worker_Kind,
	shares:     bool,
	is_opaque:  bool, // from a data: address, so it is of no site
	inherits:   bool, // the policy of the page is its own as well
	policy_lost: bool,
	policy:     []u8, // what came with its script
	key:        Key, // its script, until it runs
	text:       []u8, // or this, if it did not have to be asked for
	importing:  Key,
	address:    Address,
	name:       [256]u8,
	name_count: int,
	dom:        ^dom.Dom, // nil until its script is there
	heap:       Heap,
	root:       int, // of its module, that did not run yet, or -1
	began_us:   u64,
	inbox, outbox: Queue,
}

@(private = "file")
g_workers: [WORKERS_MOST]Worker

// Who a hook of dom.Hooks is asked by: 0 is the page, and the others are workers.
owner_of :: proc "contextless" (user_ptr: rawptr) -> int {
	for &w, i in g_workers {
		if user_ptr == &w {
			return i + 1
		}
	}
	return 0
}

owner_dom :: proc "contextless" (owner: int) -> ^dom.Dom {
	return g_scripts.dom if owner == 0 else g_workers[owner - 1].dom
}

// Whether it may ask servers at all
owner_has_site :: proc "contextless" (owner: int) -> bool {
	return owner == 0 || !g_workers[owner - 1].is_opaque
}

// As policy_allows, for a script of the page or of a worker. https://www.w3.org/TR/CSP3/#initialize-global-object-csp
owner_allows :: proc "contextless" (owner: int, ask: csp.Ask) -> bool {
	if owner == 0 || g_workers[owner - 1].inherits {
		return policy_allows(ask)
	}
	w := &g_workers[owner - 1]
	ask := ask
	ask.page = address_text(&w.address)
	return !w.policy_lost && csp.allows(string(w.policy), ask)
}

// -- Messages that wait --

@(private = "file")
queue_add :: proc "contextless" (q: ^Queue, head: Queue_Head, parts: ..[]u8) -> bool {
	head := head
	for part in parts {
		head.bytes += u32(len(part))
	}
	need := size_of(Queue_Head) + int(head.bytes)
	if q.from > 0 && q.from + q.count + need > len(q.room) {
		copy(q.room, q.room[q.from:][:q.count])
		q.from = 0
	}
	if q.count + need > QUEUE_BYTES_MOST || !room_grow(&q.room, q.from + q.count, need) {
		return false
	}
	at := q.from + q.count
	intrinsics.mem_copy_non_overlapping(&q.room[at], &head, size_of(Queue_Head))
	at += size_of(Queue_Head)
	for part in parts {
		at += copy(q.room[at:], part)
	}
	q.count += need
	return true
}

// Takes the first one. Its bytes are there until something is added.
@(private = "file")
queue_take :: proc "contextless" (q: ^Queue) -> (head: Queue_Head, data: []u8, ok: bool) {
	(q.count > 0) or_return
	intrinsics.mem_copy_non_overlapping(&head, &q.room[q.from], size_of(Queue_Head))
	data = q.room[q.from + size_of(Queue_Head):][:head.bytes]
	q.from += size_of(Queue_Head) + len(data)
	q.count -= size_of(Queue_Head) + len(data)
	return head, data, true
}

// -- From the page, for dom.Hooks --

worker_open :: proc "contextless" (_: rawptr, call: ^dom.Worker_Call) -> bool {
	w: ^Worker
	for &one in g_workers {
		if one.serial == 0 {
			w = &one
			break
		}
	}
	if w == nil {
		wrong_add("The page has more workers than browse can keep")
		return false
	}
	if !policy_allows({kind = .Worker, address = call.address}) {
		wrong_add("The site does not allow this worker")
		return false
	}
	w^ = {kind = call.kind, shares = call.shares, root = -1}
	address_set(&w.address, call.address) or_return
	w.name_count = copy(w.name[:], call.name)
	for w.name_count < len(call.name) && w.name_count > 0 && call.name[w.name_count] & 0xC0 == 0x80 { // no half of a letter
		w.name_count -= 1
	}
	if call.has_text {
		w.is_opaque, w.inherits = url.is_data(call.address), true
		is_fine := charset.is_utf8(call.text)
		bytes := len(call.text) if is_fine else 3 * len(call.text) // as a byte can become three
		if bytes > 0 {
			at := memory_try(bytes)
			(at != nil) or_return
			w.text = at[:bytes]
			if is_fine {
				copy(w.text, call.text)
			} else {
				count, _ := charset.decode(w.text, call.text, .Utf8)
				for &b in w.text[count:] {
					b = ' '
				}
			}
		}
	} else {
		is_web(call.address) or_return
		w.key = resource_new(call.address, part = true) or_return // never one that is there: its policy was not kept
		r := &g_resources[w.key.index]
		r.type, r.by, r.worker = .Script, page_key(), true
	}
	w.serial = call.serial
	return true
}

worker_send :: proc "contextless" (_: rawptr, serial: u32, data: []u8) -> bool {
	for &w in g_workers {
		if serial != 0 && w.serial == serial {
			return queue_add(&w.inbox, {}, data)
		}
	}
	return true // it is not there any more, which nobody is told
}

worker_end :: proc "contextless" (_: rawptr, serial: u32) {
	for &w in g_workers {
		if serial != 0 && w.serial == serial {
			worker_drop(&w)
		}
	}
}

// -- From the worker, for dom.Hooks --

@(private = "file")
parent_send :: proc "contextless" (user_ptr: rawptr, data: []u8) -> bool {
	return queue_add(&(^Worker)(user_ptr).outbox, {}, data)
}

@(private = "file")
parent_error :: proc "contextless" (user_ptr: rawptr, news: ^dom.Worker_News) {
	head := Queue_Head{kind = .Error, line = i32(news.line), column = i32(news.column), name_bytes = u32(len(news.name))}
	_ = queue_add(&(^Worker)(user_ptr).outbox, head, transmute([]u8)news.text, transmute([]u8)news.name)
}

/*
A script waits in the middle of this until another one is there. Only parts of pages are looked at meanwhile, as an answer
that is a page would end this one with its workers.
https://html.spec.whatwg.org/multipage/webappapis.html#fetch-a-classic-worker-imported-script
*/
@(private = "file")
import_script :: proc "contextless" (user_ptr: rawptr, address: string) -> (text: string, ok: bool) {
	w := (^Worker)(user_ptr)
	owner := owner_of(user_ptr)
	if !is_web(address) || !owner_allows(owner, {kind = .Address, address = address}) {
		wrong_add("The site does not allow a script that a worker asks for")
		return
	}
	w.importing = part_ask(without_fragment(address), .Script)
	defer w.importing = {}
	part: ^Resource
	for {
		part = resource_of(w.importing)
		if part == nil {
			return
		}
		if part.state == .Done || part.state == .Failed {
			break
		}
		if fuel_more(nil) == 0 {
			return
		}
		if !fetch_step(ipc.now_us(), only_parts = true) {
			ipc.wake_wait(ipc.now_us() + 50_000)
		}
	}
	came := address_text(&part.url)
	if part.state != .Done || !is_script(part) || !owner_allows(owner, {kind = .Address, address = came, moved = came != address_text(&part.asked)}) {
		return
	}
	data := resource_bytes(part)
	_, skip := charset.bom_read(data)
	return script_text(part, data, skip, .Utf8)
}

// -- What becomes of one --

@(private = "file")
worker_drop :: proc "contextless" (w: ^Worker) {
	owner := owner_of(w)
	calls_drop(owner)
	lines_drop(owner)
	module_parts_drop(owner)
	if r := resource_of(w.key); r != nil {
		resource_stop(w.key.index)
	}
	if w.dom != nil {
		dom.close(w.dom)
		ipc.memory_free(([^]u8)(w.dom), size_of(dom.Dom))
	}
	heap_close(&w.heap)
	for room in ([?]^[]u8{&w.policy, &w.text, &w.inbox.room, &w.outbox.room}) {
		room_drop(room)
	}
	w^ = {}
}

// With the page that has them
workers_drop :: proc "contextless" () {
	for &w in g_workers {
		if w.serial != 0 {
			worker_drop(&w)
		}
	}
}

// What they take, for cost.odin
workers_size :: proc "contextless" () -> (bytes: int) {
	for &w in g_workers {
		if w.dom != nil {
			bytes += w.heap.bytes + size_of(dom.Dom)
		}
	}
	return
}

workers_use :: proc "contextless" (k: Key) -> bool {
	for &w in g_workers {
		if w.serial != 0 && (w.key == k || w.importing == k) {
			return true
		}
	}
	return false
}

// The server of its script leads elsewhere.
workers_may_move :: proc "contextless" (k: Key, address: string) -> bool {
	page, _ := url.parse(page_address())
	to, ok := url.parse(address)
	for &w, i in g_workers {
		if w.serial == 0 || !ok {
			continue
		}
		if w.key == k { // https://html.spec.whatwg.org/multipage/webappapis.html#fetch-a-classic-worker-script
			return url.same_origin(page, to) && policy_allows({kind = .Worker, address = address, moved = true})
		}
		if w.importing == k && owner_allows(i + 1, {kind = .Address, address = address, moved = true}) {
			return true
		}
	}
	return false
}

// The page hears that it cannot go on.
@(private = "file")
worker_lost :: proc "contextless" (w: ^Worker, why: string) {
	line: [300]u8
	from := address_text(&w.address)
	wrong_add(fmt.bprintf(line[:], "No worker from %s: %s", from[:min(len(from), 200)], why))
	serial := w.serial
	worker_drop(w)
	run_begin()
	dom.worker_told(g_scripts.dom, serial, {kind = .Failed})
}

// Its script is there. False if there is no memory for it.
@(private = "file")
worker_begin :: proc "contextless" (w: ^Worker) -> bool {
	w.dom = (^dom.Dom)(memory_try(size_of(dom.Dom)))
	(w.dom != nil) or_return
	memory := heap_open(&w.heap, owner_of(w), WORKER_HEAP_BYTES, WORKER_HEAP_LEAST)
	(memory != nil) or_return
	w.began_us = ipc.now_us()
	hooks := dom.Hooks {
		user_ptr = w,
		agent = AGENT,
		now  = proc "contextless" (user_ptr: rawptr) -> f64 {return f64(ipc.now_us() - (^Worker)(user_ptr).began_us) / 1000},
		more = proc "contextless" (user_ptr: rawptr, bytes: int) -> int {return heap_more(&(^Worker)(user_ptr).heap, bytes)},
		module = module_ask,
		allows = proc "contextless" (user_ptr: rawptr, kind: csp.Kind, _: html.Ref, text: string) -> bool {
			return owner_allows(owner_of(user_ptr), {kind = kind, text = text})
		},
		base = proc "contextless" (user_ptr: rawptr, room: int) -> ^dom.Base { // as its page. A `data:` address belongs to no site.
			return base_of_page(nil, room) if !url.is_data(address_text(&(^Worker)(user_ptr).address)) else nil
		},
		ask = call_begin,
		ask_stop = call_stop,
		socket_open = line_open,
		socket_send = line_send,
		socket_close = line_close,
		parent_send = parent_send,
		parent_error = parent_error,
		import_script = import_script,
		complain = proc "contextless" (_: rawptr, text: string) {
			wrong_add(text)
		},
	}
	dom.worker_open(w.dom, memory, address_text(&w.address), string(w.name[:w.name_count]), hooks, random_seed()) or_return
	vm_set(&w.dom.vm)
	return true
}

// The first script of one, if it came. False if it still has to wait.
@(private = "file")
worker_start :: proc "contextless" (w: ^Worker) -> bool {
	part: ^Resource
	if w.key != {} {
		part = resource_of(w.key)
		if part != nil && part.state != .Done && part.state != .Failed {
			return false
		}
		why := ""
		switch {
		case part == nil:           why = "it is not there any more"
		case part.state != .Done:   why = string(part.wrong[:part.wrong_count])
		case !is_script(part):      why = "it is not sent as a script"
		}
		if why != "" {
			text: [size_of(part.wrong)]u8 // which is gone with the part
			worker_lost(w, string(text[:copy(text[:], why)]))
			return true
		}
		fragment := address_text(&w.address)
		fragment = fragment[len(without_fragment(fragment)):]
		whole: Address
		address_set(&whole, address_text(&part.url), fragment)
		w.address, w.policy_lost = whole, part.policy_lost
		if part.policy_count > 0 {
			at := memory_try(part.policy_count)
			if at == nil {
				worker_lost(w, "there is not enough memory")
				return true
			}
			w.policy = at[:part.policy_count]
			copy(w.policy, block_at(part.policy)[:part.policy_count])
		}
	}
	if !worker_begin(w) {
		worker_lost(w, "there is not enough memory")
		return true
	}
	if w.kind == .Module { // module_ask is asked for it, and gives what is there
		w.root = dom.worker_module(w.dom, w.shares)
		return true
	}
	text, fits := string(w.text), true
	if part != nil {
		data := resource_bytes(part)
		_, skip := charset.bom_read(data)
		text, fits = script_text(part, data, skip, .Utf8)
	}
	if !fits {
		worker_lost(w, "there is not enough memory")
		return true
	}
	w.key = {}
	run_begin()
	dom.worker_run(w.dom, text, address_text(&w.address))
	room_drop(&w.text)
	return true
}

// The text of the module that a worker begins with, for modules_take. Its address says where that came from in the end.
worker_module_text :: proc "contextless" (owner: int) -> (text: string, ok: bool) {
	w := &g_workers[owner - 1]
	if w.key == {} {
		return string(w.text), true
	}
	part := resource_of(w.key)
	(part != nil) or_return
	data := resource_bytes(part)
	_, skip := charset.bom_read(data)
	return script_text(part, data, skip, .Utf8)
}

// Whether a module that is asked for is the one that this worker begins with
worker_begins_with :: proc "contextless" (owner: int, address: string) -> bool {
	return owner != 0 && g_workers[owner - 1].kind == .Module && address_text(&g_workers[owner - 1].address) == address
}

// Lets each do one thing, and tells the page one thing of each. False if there was nothing to do.
workers_work :: proc "contextless" (now: u64) -> (did: bool) {
	for &w in g_workers {
		if w.serial != 0 && g_scripts.dom.ended == .None {
			did |= worker_work(&w, now)
		}
	}
	return
}

@(private = "file")
worker_work :: proc "contextless" (w: ^Worker, now: u64) -> bool {
	if head, data, has := queue_take(&w.outbox); has {
		news := dom.Worker_News{kind = .Message, data = data}
		if head.kind == .Error {
			at := len(data) - int(head.name_bytes)
			news = {kind = .Error, text = string(data[:at]), name = string(data[at:]), line = int(head.line), column = int(head.column)}
		}
		run_begin()
		dom.worker_told(g_scripts.dom, w.serial, news) // which can end the worker
		return true
	}
	if w.dom == nil {
		return worker_start(w)
	}
	d := w.dom
	owner := owner_of(w)
	did := true
	run_begin()
	switch {
	case d.is_closing:
		serial := w.serial
		worker_drop(w)
		dom.worker_told(g_scripts.dom, serial, {kind = .Ended})
		return true
	case calls_tell(d, now, owner) || lines_tell(d, owner) || modules_take(d, owner) || dom.modules_step(d):
	case w.root >= 0:
		if did = dom.module_ready(d, w.root); did {
			root := w.root
			w.root = -1
			w.kind, w.key = .Classic, {} // it is through with that
			room_drop(&w.text)
			if !dom.module_run(d, root) && d.ended == .None {
				worker_lost(w, "a module that it needs did not come")
				return true
			}
		}
	case:
		if _, data, has := queue_take(&w.inbox); has {
			dom.worker_message(d, data)
		} else if due, waits := dom.timer_due(d); waits && w.began_us + u64(max(due, 0) * 1000) <= ipc.now_us() {
			did = dom.timer_run(d)
		} else {
			did = false
		}
	}
	if d.ended != .None {
		if g_scripts.by_user { // all scripts of the page are meant
			g_scripts.dom.ended = d.ended
			return true
		}
		worker_lost(w, "it needs more memory than there is" if d.ended == .Out_Of_Memory else "one script took too long")
	}
	return did
}

// When there is something to do again, or 0
workers_due :: proc "contextless" () -> (due: u64) {
	for &w in g_workers {
		if w.dom == nil {
			continue
		}
		if at, has := dom.timer_due(w.dom); has {
			at_us := max(w.began_us + u64(max(at, 0) * 1000), 1)
			due = min(due, at_us) if due != 0 else at_us
		}
	}
	return
}