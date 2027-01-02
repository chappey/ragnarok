#+vet !unused-procedures
package dom

import "base:intrinsics"
import "lib:net/url"
import "lib:web/html"
import "lib:web/js"

/*
Workers: scripts beside those of the page, with a VM of their own, that only get and give messages.
https://html.spec.whatwg.org/multipage/workers.html

Each has a Dom of its own that `worker_open` makes. It has no page: its document is empty, and a script has only the classes
that are listed here. A message goes from one VM to the other as the bytes of js.pack, and the program carries it, so the two can be
in different programs as well.

Left out: ports, a Blob or an OffscreenCanvas in a message, workers that a worker makes, and SharedWorker.
*/

WORKERS_MOST :: 16 // our choice: of one page

// The slots of the record of a Worker
@(private)
WK_SERIAL :: 0

@(private)
Worker_Place :: struct {
	serial: u32, // 0: this place is free
	host:   ^js.Host,
}

Worker_Kind :: enum u8 {Classic, Module}

// What the page asks for
Worker_Call :: struct {
	serial:  u32,
	address: string,
	name:    string,
	has_text: bool, // the script is in the address or in a Blob, and this is it
	text:    []u8,
	kind:    Worker_Kind,
	shares:  bool, // it is asked for with cookies
}

Worker_News :: struct {
	kind:   enum u8 {Message, Failed, Error, Ended}, // Failed: its script could not be had, or it cannot go on
	data:   []u8, // of Message, as js.pack has them
	text:   string, // of Error, that nobody in it has caught, and where that was
	name:   string,
	line, column: int,
}

// What a worker has of the classes in KINDS
@(private, rodata)
IN_WORKERS := #partial [Interface]bool {
	.Event_Target = true, .Dom_Exception = true, .Message_Channel = true, .Message_Port = true, .Web_Socket = true, .Abort_Controller = true,
	.Abort_Signal = true, .Headers = true, .Request = true, .Response = true, .Form_Data = true, .Blob = true, .File = true, .File_Reader = true,
	.Xhr_Target = true, .Xhr = true, .Xhr_Upload = true, .Event = true, .Custom_Event = true, .Error_Event = true, .Rejection_Event = true,
	.Message_Event = true, .Progress_Event = true, .Close_Event = true, .Performance_Entry = true, .Performance_Mark = true,
	.Performance_Measure = true, .Performance_Observer = true, .Performance_List = true,
	.Readable_Stream = true, .Readable_Reader = true, .Readable_Controller = true, .Count_Strategy = true, .Byte_Strategy = true,
	.Writable_Stream = true, .Writable_Writer = true, .Writable_Controller = true, .Transform_Stream = true, .Transform_Controller = true,
	.Text_Decoder_Stream = true, .Text_Encoder_Stream = true, .Worker_Scope = true,
	.Subtle_Crypto = true, .Crypto_Key = true,
	.Offscreen_Canvas = true, .Offscreen_Context = true, .Canvas_Gradient = true, .Canvas_Pattern = true, .Image_Data = true, .Path = true,
	.Text_Metrics = true, .Dom_Rect = true, .Video_Frame = true, .Video_Space = true,
	.Version_Event = true, .Text_List = true, .Base_Factory = true, .Base_Request = true, .Base_Open_Request = true, .Base_Link = true,
	.Base_Transaction = true, .Base_Store = true, .Base_Index = true, .Base_Cursor = true, .Base_Cursor_Value = true, .Base_Range = true,
}

// -- In the page --

@(private)
workers_mark :: proc "contextless" (d: ^Dom) {
	for w in d.workers {
		if w.serial != 0 {
			js.vm_mark(&d.vm, js.object_value(w.host))
		}
	}
}

// https://html.spec.whatwg.org/multipage/workers.html#dom-worker
@(private)
worker_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	need(vm, args, 1) or_return
	proto := proto_for_new(vm) or_return
	s := js.to_string(vm, args[0]) or_return
	js.keep(vm, js.string_value(s))
	options := js.arg(args, 1)
	options_check(vm, options) or_return
	call: Worker_Call
	if js.is_object(options) {
		if v := option_get(vm, options, "type") or_return; v != js.UNDEFINED {
			type := js.to_string(vm, v) or_return
			js.keep(vm, js.string_value(type))
			switch js.string_utf8(vm, type) or_return {
			case "classic":
			case "module": call.kind = .Module
			case: return js.UNDEFINED, js.throw_type(vm, "The type of a worker is \"classic\" or \"module\"")
			}
		}
		if v := option_get(vm, options, "credentials") or_return; v != js.UNDEFINED {
			with := js.to_string(vm, v) or_return
			js.keep(vm, js.string_value(with))
			call.shares = (js.string_utf8(vm, with) or_return) == "include"
		}
		if v := option_get(vm, options, "name") or_return; v != js.UNDEFINED {
			name := js.to_string(vm, v) or_return
			js.keep(vm, js.string_value(name))
			call.name = js.string_utf8(vm, name) or_return
		}
	}
	text := js.string_utf8(vm, s) or_return
	room: [url.BYTES_MOST]u8
	if at := blob_place(d, s); at >= 0 {
		call.address = text
		call.has_text, call.text = true, part_bytes(vm, d.blobs.items[at + 1]) or_return
	} else if data, is_data := url.data_open(text); is_data {
		b := js.vm_new_buffer(vm, len(data.rest) + 3) or_return
		js.keep(vm, js.object_value(b))
		call.address = "data:,"
		count, is_whole := url.data_next(&data, b.bytes[:b.length])
		call.has_text, call.text = is_whole, b.bytes[:count]
	} else {
		fine: bool
		call.address, fine = address_of(d, room[:], text)
		if !fine {
			return js.UNDEFINED, throw_dom(d, .Syntax, "That is no address for a worker")
		}
		ours, has_ours := url.parse(d.address)
		theirs, has_theirs := url.parse(call.address)
		if !has_ours || !has_theirs || !url.same_origin(ours, theirs) {
			return js.UNDEFINED, throw_dom(d, .Security, "The script of a worker has to come from the server of the page")
		}
	}
	d.worker_serial = max((d.worker_serial + 1) & 0x3FFF_FFFF, 1) // so that it fits into an Int
	call.serial = d.worker_serial
	h := record_on(d, proto, .Worker, &RECORD_CLASS, js.int_value(i32(call.serial))) or_return
	result = js.keep(vm, js.object_value(h))
	for &w in d.workers {
		if w.serial == 0 && d.hooks.worker_open != nil && d.hooks.worker_open(d.hooks.user_ptr, &call) {
			w = {call.serial, h}
			return result, true
		}
	}
	_ = later(d, worker_fail_run, result) or_return
	return result, true
}

// One that was never begun
@(private)
worker_fail_run :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	h, _ := host_in(args[0], .Worker)
	return js.UNDEFINED, event_give(of(vm), h, .Event, "error", {.Ready, .Trusted})
}

@(private)
Event_Part :: struct {
	name:  string,
	value: Value,
}

// Makes an event with these fields, and tells `h` of it.
@(private)
event_give :: proc "contextless" (d: ^Dom, h: ^js.Host, which: Interface, name: string, flags: Event_Flags, parts: ..Event_Part) -> bool {
	type := text_value(&d.vm, name) or_return
	js.keep(&d.vm, type)
	e := event_make(d, which, type, flags) or_return
	for part in parts {
		field_put(e, which, part.name, part.value)
	}
	_ = dispatch(d, h, e) or_return
	return true
}

// The bytes of a message, which stay until the native returns, and the buffers that go along with it are empty from now on.
// https://html.spec.whatwg.org/multipage/structured-data.html#structuredserializewithtransfer
@(private)
message_pack :: proc "contextless" (vm: ^VM, message, options: Value) -> (bytes: []u8, ok: bool) {
	transfer := options
	if js.is_object(options) && !js.is_array(options) {
		transfer = option_get(vm, options, "transfer") or_return
	}
	list: ^js.Array
	if transfer != js.UNDEFINED {
		list = js.list_from(vm, transfer) or_return
		js.keep(vm, js.object_value(list))
		for i in 0 ..< int(list.count) {
			if !js.vm_can_detach(list.items[i]) {
				return nil, throw_clone(vm)
			}
			for other in list.items[:i] {
				if other == list.items[i] {
					return nil, throw_clone(vm)
				}
			}
		}
	}
	// What runs a script does so in the first of these, so both see the same
	copied := js.keep(vm, js.clone(vm, message) or_return)
	size := js.pack(vm, copied, nil) or_return
	b := js.vm_new_buffer(vm, size) or_return
	js.keep(vm, js.object_value(b))
	_ = js.pack(vm, copied, b.bytes[:size]) or_return
	if list != nil {
		for v in list.items[:list.count] {
			js.vm_detach(v)
		}
	}
	return b.bytes[:size], true
}

@(private)
throw_clone :: proc "contextless" (vm: ^VM) -> bool {
	return throw_dom(of(vm), .Data_Clone, "A value in the transfer list could not be moved")
}

// https://html.spec.whatwg.org/multipage/workers.html#dom-worker-postmessage
@(private)
worker_post :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_record(vm, this, .Worker) or_return
	bytes := message_pack(vm, args[0], js.arg(args, 1)) or_return
	if d.hooks.worker_send != nil && !d.hooks.worker_send(d.hooks.user_ptr, u32(int_of(h, WK_SERIAL)), bytes) {
		return js.UNDEFINED, throw_dom(d, .Quota_Exceeded, "There is no room for this message")
	}
	return js.UNDEFINED, true
}

// https://html.spec.whatwg.org/multipage/workers.html#dom-worker-terminate
@(private)
worker_end :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Worker) or_return
	serial := u32(int_of(h, WK_SERIAL))
	for &w in d.workers {
		if w.serial == serial {
			w = {}
			if d.hooks.worker_end != nil {
				d.hooks.worker_end(d.hooks.user_ptr, serial)
			}
		}
	}
	return js.UNDEFINED, true
}

// From the program, and not in the middle of a script: what a worker says
worker_told :: proc "contextless" (d: ^Dom, serial: u32, news: Worker_News) {
	Told :: struct {
		host: ^js.Host,
		news: Worker_News,
	}
	for &w in d.workers {
		if serial == 0 || w.serial != serial {
			continue
		}
		told := Told{w.host, news}
		if news.kind == .Failed || news.kind == .Ended {
			w = {}
		}
		js.keep(&d.vm, js.object_value(w.host))
		work :: proc "contextless" (d: ^Dom, data: rawptr) -> bool {
			vm, told := &d.vm, (^Told)(data)
			h, news := told.host, &told.news
			js.keep(vm, js.object_value(h))
			switch news.kind {
			case .Ended:
			case .Message: return message_give(d, h, news.data)
			case .Failed: return event_give(d, h, .Event, "error", {.Ready, .Trusted})
			case .Error:
				text := js.keep(vm, text_value(vm, news.text) or_return)
				name := js.keep(vm, text_value(vm, news.name) or_return)
				return event_give(d, h, .Error_Event, "error", {.Ready, .Trusted, .Cancelable}, {"message", text}, {"filename", name},
					{"lineno", js.int_value(i32(news.line))}, {"colno", js.int_value(i32(news.column))}, {"error", js.NULL})
			}
			return true
		}
		if caught, threw, ok := guarded(d, work, &told); ok && threw {
			complain(d, caught)
		}
		jobs_run(d)
		return
	}
}

// https://html.spec.whatwg.org/multipage/web-messaging.html#message-port-post-message-steps
@(private)
message_give :: proc "contextless" (d: ^Dom, h: ^js.Host, bytes: []u8) -> bool {
	data := js.unpack(&d.vm, bytes) or_return
	ports := js.array_new(&d.vm)
	(ports != nil) or_return
	js.keep(&d.vm, js.object_value(ports))
	return event_give(d, h, .Message_Event, "message", {.Ready, .Trusted}, {"data", data}, {"ports", js.object_value(ports)})
}

// -- In the worker --

// As `open`, for a worker. `hooks` needs those of its parent, and no others that have to do with a page. `name` has to stay.
worker_open :: proc "contextless" (d: ^Dom, memory: []u8, address, name: string, hooks: Hooks, seed: u64) -> bool {
	d.scope_name = name
	return open(d, nil, memory, address, hooks, seed)
}

// Its script. `name` is the address that it came from in the end.
worker_run :: proc "contextless" (d: ^Dom, text, name: string) {
	script_do(d, 0, text, name)
	jobs_run(d)
}

// The same for a module at the address of the worker, which Hooks.module is asked for. For `module_ready` and `module_run`, or
// -1 if there is no room.
worker_module :: proc "contextless" (d: ^Dom, shares: bool) -> (root: int) {
	root = root_new(d)
	if root >= 0 {
		d.vm.temps_count = 0
		d.roots[root].module = module_want(d, d.address, {shares = shares})
	}
	return
}

// Gives it a message of its parent.
worker_message :: proc "contextless" (d: ^Dom, bytes: []u8) {
	if d.ended != .None || d.is_closing {
		return
	}
	bytes := bytes
	work :: proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		return message_give(d, d.names, (^[]u8)(data)^)
	}
	if caught, threw, ok := guarded(d, work, &bytes); ok && threw {
		complain(d, caught)
	}
	jobs_run(d)
}

// https://html.spec.whatwg.org/multipage/workers.html#dom-dedicatedworkerglobalscope-postmessage
@(private)
scope_post :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d := of(vm)
	bytes := message_pack(vm, args[0], js.arg(args, 1)) or_return
	if d.hooks.parent_send != nil && !d.hooks.parent_send(d.hooks.user_ptr, bytes) {
		return js.UNDEFINED, throw_dom(d, .Quota_Exceeded, "There is no room for this message")
	}
	return js.UNDEFINED, true
}

// The script goes on to its end, and then nothing else runs.
@(private)
scope_close :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	of(vm).is_closing = true
	return js.UNDEFINED, true
}

// https://html.spec.whatwg.org/multipage/workers.html#import-scripts-into-worker-global-scope
@(private)
scope_import :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	for v in args {
		s := js.to_string(vm, v) or_return
		js.keep(vm, js.string_value(s))
		room: [url.BYTES_MOST]u8
		address, fine := address_of(d, room[:], js.string_utf8(vm, s) or_return)
		if !fine {
			return js.UNDEFINED, throw_dom(d, .Syntax, "That is no address of a script")
		}
		text, came := "", false
		if d.hooks.import_script != nil {
			text, came = d.hooks.import_script(d.hooks.user_ptr, address)
		}
		if !came {
			return js.UNDEFINED, throw_dom(d, .Network, "The script could not be loaded")
		}
		_, error := js.vm_eval(vm, text, address)
		if error != .None {
			return js.UNDEFINED, false
		}
	}
	return js.UNDEFINED, true
}

@(private)
scope_get_name :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return text_value(vm, of(vm).scope_name)
}

// Its document, with nothing in it
@(private)
tree_open :: proc "contextless" (d: ^Dom) {
	d.own_nodes = {}
	d.own_nodes[html.ROOT].kind = .Document
	intrinsics.mem_zero(&d.own_tree, size_of(d.own_tree)) // which is too much for the stack
	d.own_tree.nodes, d.own_tree.node_count = d.own_nodes[:], len(d.own_nodes)
	d.tree = &d.own_tree
}

@(private)
WORKER_METHODS := [?]js.Method{{"postMessage", worker_post, 1}, {"terminate", worker_end, 0}}
@(private)
SCOPE_METHODS := [?]js.Method {
	{"clearInterval", window_clear_timer, 0}, {"clearTimeout", window_clear_timer, 0}, {"close", scope_close, 0}, {"fetch", window_fetch, 1},
	{"importScripts", scope_import, 0}, {"postMessage", scope_post, 1}, {"queueMicrotask", window_queue_microtask, 1}, {"reportError", window_report, 1},
	{"setInterval", window_set_interval, 1}, {"setTimeout", window_set_timeout, 1},
}
@(private)
SCOPE_ROWS := [?]js.Accessor_Row {
	{"self", window_get, window_replace, i32(Window_Get.Self)}, {"location", window_get, nil, i32(Window_Get.Location)},
	{"navigator", window_get, nil, i32(Window_Get.Navigator)}, {"performance", window_get, window_replace, i32(Window_Get.Performance)},
	{"origin", window_get, window_replace, i32(Window_Get.Origin)}, {"name", scope_get_name, window_replace, 0},
	{"indexedDB", window_get_factory, nil, 0}, {"isSecureContext", window_get, nil, i32(Window_Get.Secure)},
}
