#+vet !unused-procedures
package dom

import "lib:encoding/charset"
import "lib:encoding/hex"
import "lib:net/url"
import "lib:strings"
import "lib:web/html"
import "lib:web/js"

/*
Documents besides that of the page, and the frames that have some of them.

All documents have their nodes in the same tables. What only a document has, such as its address, is in attributes of its
node, which no script can see: so a copy has them too, and they go along with it.
https://html.spec.whatwg.org/multipage/iframe-embed-object.html#the-iframe-element

A frame shares the classes of the page, as there is one realm, but has global variables of its own: js.Scope. What comes from this
site is read like a page, and its scripts run once all of it was read, one after the other. So all of them can count on
what follows them, and `document.write` has nowhere to write to.
*/

FRAMES_MOST :: 256 // our choice. An <iframe> beyond that has no document

@(private = "file")
SCRIPT_SCHEME :: "javascript:"

Frame :: struct {
	element, root: html.Ref, // `element.id` is 0 if this place is free, and `root.id` if its document is of another site
	window:   ^js.Host,
	scope:    ^js.Scope,
	runs:     bool, // scripts may run in it
	is_first: bool, // there is only the empty document in it that it began with
	is_sent:  bool, // somewhere, and `frame_arrive` will see to that
	delays:   bool, // the page waits with its `load` for where this went last
	by_form:  bool, // that is the answer to a form
	is_held:  bool, // an empty file came for it, and it is seen to after the `load` of the page: frames_settle
	asked:    html.Ref, // the element whose `src` the program was asked for: the frame itself, or `asker`
	asker:    ^js.Host, // an <iframe> in no document, whose `src` is where a script or a form sent this one. nil: none was needed
	state:    Frame_State,
	parts:    ^js.Array, // the scripts and frames in it, while they have their turn, one after the other
	at:       int, // the next of those
	waits:    html.Ref, // for this script, which has an address
	referrer: ^js.String, // what the page hears of where it was sent from, or nil
	serial:   u32, // of where it went last: what was on its way before does not count any more
}

@(private)
Frame_State :: enum u8 {Complete, Loading, Interactive} // of `document.readyState`

// The document that a tree belongs to which is in none, kept with the top of that tree
@(private)
Owner :: struct {
	id:          Id, // or 0 for that of the page
	serial, own: u16, // of the document, and of the node that this is about
}

// Of the record of the window of a frame
@(private)
W_DOCUMENT, W_ELEMENT, W_OPEN :: 0, 1, 2

@(private)
FRAME_CLASS := js.Host_Class{find = frame_window_find, trace = record_trace, names_behind = true}

// -- Documents --

@(private)
owner_set :: proc "contextless" (d: ^Dom, id, root: Id) {
	if d.has_documents {
		doc := doc(d)
		d.owners[id] = {root, doc.nodes[root].serial, doc.nodes[id].serial} if root != html.ROOT else {}
	}
}

// https://dom.spec.whatwg.org/#concept-node-document. A document is its own here.
@(private)
owner_of :: proc "contextless" (d: ^Dom, id: Id) -> Id {
	root, is_content := owner_around(d, id)
	if inert := owner_noted(d, root) if is_content else 0; inert != 0 {
		return inert
	}
	return root
}

// The document around a node, and whether the node is in a <template> there: then it belongs to `inert_of` that document.
@(private)
owner_around :: proc "contextless" (d: ^Dom, id: Id) -> (root: Id, is_content: bool) {
	if !d.has_documents {
		return html.ROOT, false
	}
	doc := doc(d)
	top := top_of(d, id)
	for up := above(doc, top); up != 0; up = above(doc, top) {
		is_content |= html.host_of(doc, top) == 0
		top = top_of(d, up)
	}
	if doc.nodes[top].kind != .Document {
		top = owner_noted(d, top)
	}
	return top if top != 0 else html.ROOT, is_content
}

// What `owner_set` has noted for the top of a tree, or for a document as `inert_of` does. 0 if there is nothing
@(private)
owner_noted :: proc "contextless" (d: ^Dom, top: Id) -> Id {
	o := d.owners[top]
	if o.id == 0 || o.own != doc(d).nodes[top].serial {
		return 0
	}
	root := html.find(doc(d), {o.id, o.serial})
	return root if root != 0 && doc(d).nodes[root].kind == .Document else 0
}

// The document that what is in each <template> of another one belongs to, made when it is first needed. It is its own.
// https://html.spec.whatwg.org/multipage/scripting.html#appropriate-template-contents-owner-document
@(private)
inert_of :: proc "contextless" (d: ^Dom, root: Id) -> (inert: Id, ok: bool) {
	if inert = owner_noted(d, root); inert != 0 {
		return inert, true
	}
	inert, _ = document_empty(d) or_return
	if _, is_xml := attr_of(d, root, "type"); is_xml {
		document_note(d, inert, "type", "application/xml") or_return
	}
	owner_set(d, inert, inert)
	owner_set(d, root, inert)
	return inert, true
}

// The object for a node that a document has just made
@(private)
made_in :: proc "contextless" (d: ^Dom, root, id: Id) -> (v: Value, ok: bool) {
	owner_set(d, id, root)
	return wrap(d, id)
}

// Whether a node is in some document, also in a shadow tree there. https://dom.spec.whatwg.org/#connected
@(private)
is_connected :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	doc := doc(d)
	top := top_of(d, id)
	for host := html.host_of(doc, top); host != 0; host = html.host_of(doc, top) {
		top = top_of(d, host)
	}
	return doc.nodes[top].kind == .Document
}

// `value` must not be a string of the page, as this can move those.
@(private)
document_note :: proc "contextless" (d: ^Dom, root: Id, name, value: string) -> bool {
	for again in 0 ..< 2 {
		if html.attr_set(doc(d), root, name, value) {
			return true
		}
		if again == 0 {
			room_make(d)
		}
	}
	return no_room(d)
}

// https://dom.spec.whatwg.org/#concept-document-url
@(private)
document_address :: proc "contextless" (d: ^Dom, root: Id) -> string {
	if root == html.ROOT {
		return d.address
	}
	address, has := attr_of(d, root, "url")
	return address if has else "about:blank"
}

// https://dom.spec.whatwg.org/#concept-document-encoding
@(private)
document_encoding :: proc "contextless" (d: ^Dom, root: Id) -> charset.Encoding {
	if root == html.ROOT {
		return doc(d).charset if doc(d).charset != .Unknown else .Utf8
	}
	name, has := attr_of(d, root, "charset")
	return charset.encoding_find(name) if has else .Utf8
}

// https://html.spec.whatwg.org/multipage/urls-and-fetching.html#document-base-url, of a document that is not that of the page
@(private)
document_base :: proc "contextless" (d: ^Dom, buffer: []u8, root: Id) -> string {
	doc := doc(d)
	fallback, has_own := attr_of(d, root, "base")
	if !has_own {
		fallback = document_address(d, root)
	}
	for at := html.following(doc, root, root); at != 0; at = html.following(doc, at, root) {
		spend(d, 1)
		if n := &doc.nodes[at]; n.kind == .Element && n.tag == .Base && n.space == .None {
			href := attr_of(d, at, "href") or_continue
			if whole, fine := resolve(d, buffer, fallback, href); fine && is_base(whole) {
				return whole
			}
			return string(buffer[:copy(buffer, fallback)])
		}
	}
	if copied, is_copy := attr_of(d, root, "shown"); is_copy {
		fallback = copied
	}
	return string(buffer[:copy(buffer, fallback)])
}

// https://html.spec.whatwg.org/multipage/semantics.html#set-the-frozen-base-url
@(private)
is_base :: proc "contextless" (address: string) -> bool {
	return !strings.starts_fold(address, "data:") && !strings.starts_fold(address, "javascript:")
}

// https://dom.spec.whatwg.org/#concept-node-clone. A copy without the <base> still counts its addresses from the same place.
@(private)
document_clone :: proc "contextless" (d: ^Dom, id: Id, deep: bool) -> (v: Value, ok: bool) {
	d.has_documents = true
	made := clone_make(d, id, deep) or_return
	v = wrap(d, made) or_return // which keeps it
	if id == html.ROOT {
		document_note(d, made, "url", d.address) or_return
	}
	buffer: [url.BYTES_MOST]u8
	return v, document_note(d, made, "shown", base_of(d, buffer[:], id))
}

// -- Frames --

@(private)
is_frame :: proc "contextless" (n: ^html.Node) -> bool {
	return n.kind == .Element && n.space == .None && (n.tag == .Iframe || n.tag == .Frame)
}

@(private)
frame_find :: proc "contextless" (d: ^Dom, element: Id) -> ^Frame {
	if element != 0 {
		for &f in d.frames[:d.frame_count] {
			if f.element.id == element && html.find(doc(d), f.element) != 0 {
				return &f
			}
		}
	}
	return nil
}

// The one that has a document
@(private)
frame_with :: proc "contextless" (d: ^Dom, root: Id) -> ^Frame {
	if root != 0 {
		for &f in d.frames[:d.frame_count] {
			if f.root.id == root && f.element.id != 0 && html.find(doc(d), f.root) != 0 {
				return &f
			}
		}
	}
	return nil
}

// The one whose document a node is in, also in a shadow tree there
@(private)
frame_around :: proc "contextless" (d: ^Dom, id: Id) -> ^Frame {
	if id == 0 || d.frame_count == 0 {
		return nil
	}
	doc := doc(d)
	top := top_of(d, id)
	for host := html.host_of(doc, top); host != 0; host = html.host_of(doc, top) {
		top = top_of(d, host)
	}
	return frame_with(d, top)
}

// Whether a node is in the page or in the document of a frame, so that an <iframe> there has one as well
@(private)
is_shown :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	return id != 0 && (is_in_page(d, id) || frame_around(d, id) != nil)
}

// The global variables for scripts of the document that a node belongs to, or nil if none may run there
// https://html.spec.whatwg.org/multipage/webappapis.html#concept-n-noscript
@(private)
scope_of :: proc "contextless" (d: ^Dom, id: Id) -> ^js.Scope {
	root := owner_of(d, id)
	if root == html.ROOT {
		return d.vm.scope
	}
	f := frame_with(d, root)
	return f.scope if f != nil && f.runs else nil
}

// The window of that document, or nil if it has none
@(private)
window_of :: proc "contextless" (d: ^Dom, id: Id) -> ^js.Host {
	root := owner_of(d, id)
	if root == html.ROOT {
		return d.names
	}
	f := frame_with(d, root)
	return f.window if f != nil else nil
}

// The window of the script that runs. `Dom.names` stands for that of the page.
@(private)
window_running :: proc "contextless" (d: ^Dom) -> ^js.Host {
	w := window_in(js.object_value(js.scope_running(&d.vm).global))
	return w if w != nil else d.names
}

// The document of the script that runs. https://html.spec.whatwg.org/multipage/webappapis.html#concept-incumbent-everything
@(private)
root_running :: proc "contextless" (d: ^Dom) -> Id {
	return root_of(d, js.scope_running(&d.vm))
}

// That of the listener or <script> with which its calls have begun, from where the addresses that it goes to count
// https://html.spec.whatwg.org/multipage/webappapis.html#concept-entry-everything
@(private)
root_entered :: proc "contextless" (d: ^Dom) -> Id {
	return root_of(d, js.scope_at(&d.vm, d.entry))
}

@(private = "file")
root_of :: proc "contextless" (d: ^Dom, scope: ^js.Scope) -> Id {
	if w := window_in(js.object_value(scope.global)); w != nil {
		if root, has := node_in(d, slot(w, W_DOCUMENT)^); has {
			return root
		}
	}
	return html.ROOT
}

// What `sandbox` lets a frame do. Without `allow-same-origin` it is as if from another site, and no script of that runs here.
// https://html.spec.whatwg.org/multipage/browsers.html#parse-a-sandboxing-directive
@(private)
frame_may :: proc "contextless" (d: ^Dom, element: Id) -> (be_ours, run: bool) {
	words, has := attr_of(d, element, "sandbox")
	be_ours = !has || has_word(words, "allow-same-origin", folds = true)
	run = be_ours && (!has || has_word(words, "allow-scripts", folds = true)) && scope_of(d, element) != nil
	return
}

@(private)
is_blank :: proc "contextless" (address: string) -> bool {
	BLANK :: "about:blank"
	return strings.starts_fold(address, BLANK) && (len(address) == len(BLANK) || address[len(BLANK)] == '?' || address[len(BLANK)] == '#')
}

// A document for a frame, with what `text` says, or an empty one if that is nil. `address` and `base` as in `document_note`, and `type`
// as in `page_type`
@(private)
frame_document :: proc "contextless" (d: ^Dom, address, base: string, text: ^js.String, type := PAGE_HTML) -> (root: Id, v: Value, ok: bool) {
	quirks := true // https://html.spec.whatwg.org/multipage/document-sequences.html#creating-a-new-browsing-context
	if text != nil && type != PAGE_HTML { // https://html.spec.whatwg.org/multipage/document-lifecycle.html#read-xml
		root, v = document_of(d, markup_read(d, 0, text, is_xml = true) or_return) or_return
		document_note(d, root, "type", type) or_return
		quirks = false
	} else if text != nil {
		root, v = document_read(d, text, &quirks, shadows = true) or_return
		quirks &&= address != "about:srcdoc" // https://html.spec.whatwg.org/multipage/parsing.html#the-initial-insertion-mode
	} else {
		top: Id
		root, top, v = document_make(d) or_return
		html.link(doc(d), element_make(d, "head") or_return, top, 0)
		html.link(doc(d), element_make(d, "body") or_return, top, 0)
	}
	if quirks {
		document_note(d, root, "quirks", "") or_return
	}
	document_note(d, root, "url", address) or_return
	return root, v, document_note(d, root, "base", base)
}

// Where the attributes of an <iframe> say that it goes: the address, or NULL for what is in `srcdoc`
// https://html.spec.whatwg.org/multipage/iframe-embed-object.html#shared-attribute-processing-steps-for-iframe-and-frame-elements
@(private)
frame_wants :: proc "contextless" (d: ^Dom, element: Id, is_empty: ^bool) -> (address: Value, ok: bool) {
	if _, has := attr_of(d, element, "srcdoc"); has && doc(d).nodes[element].tag == .Iframe {
		return js.NULL, true
	}
	base, whole: [url.BYTES_MOST]u8
	goes := "about:blank"
	if src, _ := attr_of(d, element, "src"); src != "" {
		root := owner_of(d, element)
		if there, fine := resolve(d, whole[:], base_of(d, base[:], root), src, document_encoding(d, root)); fine {
			goes = there
		}
	}
	is_empty^ = is_blank(goes)
	return text_value(&d.vm, goes)
}

// Gives an <iframe> that has just come into a document its own one. One that stays empty is through with it at once, and hears so.
// https://html.spec.whatwg.org/multipage/iframe-embed-object.html#html-element-post-connection-steps-4
@(private)
frame_open :: proc "contextless" (d: ^Dom, element: Id) -> bool {
	vm := &d.vm
	if frame_find(d, element) != nil {
		return true
	}
	at := 0
	for at < d.frame_count && d.frames[at].element.id != 0 {
		at += 1
	}
	if at == FRAMES_MOST {
		return true
	}
	mark := vm.temps_count
	defer vm.temps_count = mark
	is_empty := false
	wanted := frame_wants(d, element, &is_empty) or_return
	js.keep(vm, wanted)
	frame_make(d, &d.frames[at], element, js.string_text(js.as_string(wanted), nil) if is_empty else "about:blank") or_return
	d.frame_count = max(d.frame_count, at + 1)
	if is_empty {
		event_send(d, element, "load", {})
		return vm.error == .None
	}
	referrer := referrer_make(d, owner_of(d, element), policy_of_element(d, element), wanted) or_return
	return frame_go(d, &d.frames[at], wanted, referrer, !is_lazy(d, element), begins = true)
}

@(private)
frame_make :: proc "contextless" (d: ^Dom, f: ^Frame, element: Id, address: string) -> bool {
	base: [url.BYTES_MOST]u8
	root, v := frame_document(d, address, base_of(d, base[:], owner_of(d, element)), nil) or_return
	// https://html.spec.whatwg.org/multipage/document-sequences.html#creating-a-new-browsing-context, which asks for no policy
	creator := base[:copy(base[:], document_address(d, owner_of(d, element)))]
	document_note(d, root, "referrer", string(creator)) or_return
	host := wrap(d, element) or_return
	proto := proto_of(d, .Window) or_return
	window := record_on(d, proto, .Window_Frame, &FRAME_CLASS, js.NULL, host, js.TRUE) or_return
	js.keep(&d.vm, js.object_value(window))
	scope := window_fill(d, window, keeps = true) or_return
	slot(window, W_DOCUMENT)^ = v
	_, runs := frame_may(d, element)
	f^ = {element = html.ref_of(doc(d), element), root = html.ref_of(doc(d), root), window = window, scope = scope, runs = runs, is_first = true}
	return true
}

// Gives a window what is its own, and takes from it what scripts have put there if not `keeps`.
@(private)
window_fill :: proc "contextless" (d: ^Dom, window: ^js.Host, keeps: bool) -> (scope: ^js.Scope, ok: bool) {
	shown := slot(window, W_DOCUMENT)
	before := js.keep(&d.vm, shown^)
	shown^ = js.NULL // or `frame_window_find` would have these names already
	defer shown^ = before
	scope = js.vm_scope_new(&d.vm, window, keeps) or_return
	for which in ([?]Interface{.Text, .Comment, .Fragment}) {
		maker_bind(d, window, which) or_return
	}
	return scope, true
}

// What this makes belongs to the document of the frame, so each frame has its own one. The prototype is that of the page.
@(private)
maker_bind :: proc "contextless" (d: ^Dom, window: ^js.Host, which: Interface) -> bool {
	vm := &d.vm
	usual, proto := js.vm_class(vm, &classes[which]) or_return
	f := js.vm_define_native(vm, window, classes[which].name, classes[which].make, int(classes[which].arity), &classes[which]) or_return
	f.proto, f.is_maker = usual.proto, true
	f.data[0] = js.object_value(window)
	return js.define(vm, f, vm.names[.Prototype], js.object_value(proto), {})
}

// For the `make` of such a class: the document that what it makes belongs to
@(private)
root_for_new :: proc "contextless" (vm: ^VM) -> Id {
	if w := window_in(vm.callee.data[0]); w != nil {
		if root, has := node_in(of(vm), slot(w, W_DOCUMENT)^); has {
			return root
		}
	}
	return html.ROOT
}

// Has a frame go somewhere once the script is over. The address is a string, or NULL as in `frame_wants`. `referrer` is from
// `referrer_make`. `delays`: by its own attributes, and not because a script or a form has sent it there. `begins`: that is where its
// attributes send it as it comes into the document
@(private)
frame_go :: proc "contextless" (d: ^Dom, f: ^Frame, address: Value, referrer: ^js.String, delays: bool, begins := false) -> bool {
	if !begins && is_script(address) { // it only is a way to somewhere if a text comes out of it, so what was on its way stays
		_, ok := later(d, frame_script_turn, slot(f.window, W_ELEMENT)^, js.int_value(i32(f.serial)), address)
		return ok
	}
	d.frame_serial += 1
	f.referrer = referrer
	f.serial, f.asked, f.waits, f.delays, f.by_form, f.is_held = d.frame_serial, {}, {}, delays, false, false
	_ = later(d, frame_arrive, slot(f.window, W_ELEMENT)^, js.int_value(i32(f.serial)), address) or_return
	f.is_sent = true
	return true
}

// https://html.spec.whatwg.org/multipage/urls-and-fetching.html#lazy-loading-attributes. It is not put off here, but nobody waits for it.
@(private = "file")
is_lazy :: proc "contextless" (d: ^Dom, element: Id) -> bool {
	how, _ := attr_of(d, element, "loading")
	return html.same(how, "lazy")
}

// Whether a frame has yet to show what it was sent to, which the page waits for before its own `load`.
// https://html.spec.whatwg.org/multipage/parsing.html#delay-the-load-event
@(private)
frames_loading :: proc "contextless" (d: ^Dom) -> bool {
	for f in d.frames[:d.frame_count] {
		if f.element.id != 0 && f.delays && (f.is_sent || f.asked.id != 0 || f.waits.id != 0) {
			return true
		}
	}
	return false
}

// The page does not wait for a file with nothing in it, as we do not know what that is. Until its `load` such a frame keeps the
// empty document that it began with, and then it is like any other that has no page.
@(private)
frames_settle :: proc "contextless" (d: ^Dom) {
	settle :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		element, _ := node_in(d, args[0])
		f := frame_find(d, element)
		if f == nil || f.serial != u32(js.as_int(args[1])) {
			return js.UNDEFINED, true
		}
		is_empty: bool
		address := frame_wants(d, element, &is_empty) or_return
		js.keep(vm, address)
		return js.UNDEFINED, frame_show(d, f, element, address, nil)
	}
	for i in 0 ..< d.frame_count {
		f := &d.frames[i]
		if f.element.id == 0 || !f.is_held {
			continue
		}
		f.is_held = false
		as_native(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {
			f := (^Frame)(data)
			_, ok := later(d, settle, slot(f.window, W_ELEMENT)^, js.int_value(i32(f.serial)))
			return ok
		}, f)
	}
}

/*
What is here already becomes a document at once: `srcdoc`, an empty one, and a Blob. For a page of this site the program is
asked, by `Hooks.fetch`, and `script_run` brings it. All else is not fetched, and is like a page of another site: its window is
there, but not its document. `load` comes in any case, as it does for a page that failed.
*/
@(private)
frame_arrive :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	element, _ := node_in(d, args[0])
	f := frame_find(d, element)
	if f == nil || f.serial != u32(js.as_int(args[1])) {
		return js.UNDEFINED, true
	}
	f.is_sent = false
	if is_script(args[2]) {
		return js.UNDEFINED, frame_script(d, f, element, args[2], f.serial, begins = true) // or else it was `frame_script_turn`
	}
	if !frame_is_fetched(d, element, args[2]) {
		return js.UNDEFINED, frame_show(d, f, element, args[2], nil)
	}
	is_empty: bool
	said := frame_wants(d, element, &is_empty) or_return
	asked := f.element
	f.asker = nil
	if said == js.NULL || !js.string_equal(vm, js.as_string(said), js.as_string(args[2])) {
		// The program goes by `src`, and what that says here is something else.
		asker := element_make(d, "iframe") or_return
		v := wrap(d, asker) or_return
		js.keep(vm, v)
		owner_set(d, asker, owner_of(d, element))
		attr_from(d, asker, "src", args[2]) or_return
		f.asker, _ = js.as_host(v)
		asked = html.ref_of(doc(d), asker)
	}
	f.asked = asked
	d.hooks.fetch(d.hooks.user_ptr, asked)
	return js.UNDEFINED, true
}

// Whether an address, or NULL as in `frame_wants`, is a script
@(private = "file")
is_script :: proc "contextless" (address: Value) -> bool {
	return address != js.NULL && strings.starts_fold(js.string_text(js.as_string(address), nil), SCRIPT_SCHEME) // which is ASCII
}

// The script that a frame was sent to has its turn, with the serial of where the frame had gone last before that.
@(private = "file")
frame_script_turn :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	element, _ := node_in(d, args[0])
	if f := frame_find(d, element); f != nil {
		return js.UNDEFINED, frame_script(d, f, element, args[2], u32(js.as_int(args[1])), begins = false)
	}
	return js.UNDEFINED, true
}

/*
Runs what stands behind `javascript:` in the address that a frame was sent to, as a script of the page in it. A text that comes
out of that becomes its page, at the same address, unless the frame was sent elsewhere since `serial`. With anything else the frame
goes on as it was, and hears `load` only if it begins so.
https://html.spec.whatwg.org/multipage/browsing-the-web.html#the-javascript:-url-special-case
*/
@(private = "file")
frame_script :: proc "contextless" (d: ^Dom, f: ^Frame, element: Id, wanted: Value, serial: u32, begins: bool) -> bool {
	vm, f := &d.vm, f
	own := f.element
	result := js.array_of(vm, js.UNDEFINED)
	(result != nil) or_return
	js.keep(vm, js.object_value(result))
	if f.runs && f.root.id != 0 {
		frame_script_run(d, f, element, js.string_text(js.as_string(wanted), nil), result) or_return // which is ASCII
		js.vm_checkpoint(vm) or_return
	}
	f = frame_find(d, html.find(doc(d), own))
	if f == nil || f.serial != serial { // the script has sent it elsewhere, or taken it away
		return true
	}
	if page := result.items[0]; js.is_string(page) && f.root.id != 0 {
		address := text_value(vm, document_address(d, f.root.id)) or_return
		js.keep(vm, address)
		d.frame_serial += 1 // what else was on its way does not count any more
		f.serial, f.is_sent, f.asked, f.waits, f.by_form, f.is_held = d.frame_serial, false, {}, {}, false, false
		return frame_show(d, f, element, address, js.as_string(page))
	}
	if begins {
		event_send(d, element, "load", {})
	}
	return vm.error == .None
}

// By itself, so that the buffer is off the stack when the new page runs its scripts
@(private = "file")
frame_script_run :: proc "contextless" (d: ^Dom, f: ^Frame, element: Id, address: string, result: ^js.Array) -> bool {
	buffer: [url.BYTES_MOST]u8
	text := address[len(SCRIPT_SCHEME):]
	if len(text) > len(buffer) || !policy_allows(d, .Link, element, address) {
		return true
	}
	return script_do(d, 0, hex.percent_decode(buffer[:], text), document_address(d, f.root.id), scope = f.scope, result = result)
}

// Whether the program is to be asked for the page at an address: one of this site that the frame is not in already
@(private)
frame_is_fetched :: proc "contextless" (d: ^Dom, element: Id, wanted: Value) -> bool {
	if wanted == js.NULL || d.hooks.fetch == nil {
		return false
	}
	address := js.string_text(js.as_string(wanted), nil) // which is ASCII
	theirs, ours: [512]u8
	is_web := strings.starts_fold(address, "http://") || strings.starts_fold(address, "https://")
	if may, _ := frame_may(d, element); !may || !is_web || origin_write(address, theirs[:]) != origin_write(d.address, ours[:]) {
		return false
	}
	return !frame_repeats(d, element, address)
}

// Whether a frame stands in the page at that address, also by way of other frames, which would have no end
// https://html.spec.whatwg.org/multipage/iframe-embed-object.html#shared-attribute-processing-steps-for-iframe-and-frame-elements
@(private = "file")
frame_repeats :: proc "contextless" (d: ^Dom, element: Id, address: string) -> bool {
	for at := element; at != 0; {
		root := owner_of(d, at)
		if without_fragment(document_address(d, root)) == without_fragment(address) {
			return true
		}
		f := frame_with(d, root)
		at = html.find(doc(d), f.element) if f != nil else 0
	}
	return false
}

@(private)
without_fragment :: proc "contextless" (address: string) -> string {
	for i in 0 ..< len(address) {
		if address[i] == '#' {
			return address[:i]
		}
	}
	return address
}

@(private)
Frame_Page :: struct {
	asked:      html.Ref,
	text, name: string, // the bytes of the page, and where it is from
	type:       string, // as in `page_type`, or "" if it is no page
	said:       charset.Encoding, // by its server
	is_empty:   bool, // a file with nothing in it, which nobody has called a page
}

// What the program was asked for, or that it is not there. Not in the middle of a script.
@(private)
frame_came :: proc "contextless" (d: ^Dom, page: Frame_Page) {
	take :: proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		page := (^Frame_Page)(data)
		f: ^Frame
		for &one in d.frames[:d.frame_count] {
			if one.element.id != 0 && one.asked == page.asked {
				f = &one
			}
		}
		element := html.find(doc(d), f.element) if f != nil else 0
		if element == 0 {
			return true
		}
		is_own := f.asked == f.element
		f.asked = {}
		if page.is_empty && page.type == "" && is_own && f.delays && d.state != .Complete {
			f.is_held = true
			return true
		}
		is_empty: bool
		address := frame_wants(d, html.find(doc(d), page.asked), &is_empty) or_return
		js.keep(&d.vm, address)
		ours, theirs: [512]u8
		origin := origin_write(page.name, theirs[:])
		is_ours := origin == "null" || origin == origin_write(d.address, ours[:]) // the program can have a name of its own for it
		// A form has an answer, whatever is in it. Elsewhere we do not know what an empty file is.
		if address == js.NULL || page.type == "" && !(page.is_empty && f.by_form) || !is_ours {
			return frame_show(d, f, element, address, nil)
		}
		if origin != "null" { // its server may have sent us on
			if said := js.string_text(js.as_string(address), nil); without_fragment(said) != without_fragment(page.name) {
				address = text_value(&d.vm, page.name) or_return
				js.keep(&d.vm, address)
			}
		}
		data := transmute([]u8)page.text
		encoding, skip := charset.bom_read(data) // as for the page itself: html.input_take
		if skip == 0 {
			encoding = page.said if page.said != .Unknown else html.charset_guess(data)
		}
		spend(d, len(data) / 32)
		text := js.string_decoded(&d.vm, data[skip:], encoding) or_return
		js.keep(&d.vm, text)
		return frame_show(d, f, element, address, js.as_string(text), encoding, page.type if page.type != "" else PAGE_HTML)
	}
	if d.ended != .None {
		return
	}
	page := page
	eval_look(d)
	if caught, threw, ok := guarded(d, take, &page); ok && threw {
		complain(d, caught)
	}
	jobs_run(d)
}

// The types of what a frame reads as a page. All but the first are XML. https://mimesniff.spec.whatwg.org/#xml-mime-type
PAGE_HTML :: "text/html"
PAGE_XML :: "application/xml"

// As what servers send a file that is called so, or "" if that is no page
@(private)
page_type :: proc "contextless" (name: string) -> string {
	path := name
	for i in 0 ..< len(name) {
		if name[i] == '?' || name[i] == '#' {
			path = name[:i]
			break
		}
	}
	for known in ([?][2]string{{".html", PAGE_HTML}, {".htm", PAGE_HTML}, {".xml", PAGE_XML}, {".xhtml", "application/xhtml+xml"}, {".xht", "application/xhtml+xml"}, {".svg", "image/svg+xml"}}) {
		if end := known[0]; len(path) > len(end) && strings.equal_fold(path[len(path) - len(end):], end) {
			return known[1]
		}
	}
	return ""
}

// Whether a text whose type nobody has said is HTML. https://mimesniff.spec.whatwg.org/#identifying-a-resource-with-an-unknown-mime-type
@(private)
is_markup :: proc "contextless" (text: string) -> bool {
	rest := text
	for rest != "" && html.is_space(rest[0]) {
		rest = rest[1:]
	}
	if strings.starts_fold(rest, "<!--") {
		return true
	}
	for start in ([?]string{"<!doctype html", "<html", "<head", "<script", "<iframe", "<h1", "<div", "<font", "<table", "<a", "<style", "<title", "<b", "<body", "<br", "<p"}) {
		if strings.starts_fold(rest, start) && len(rest) > len(start) && (rest[len(start)] == ' ' || rest[len(start)] == '>') {
			return true
		}
	}
	return false
}

// Has a frame show something else, and begins with the scripts and frames in that. `page` is what was fetched, or nil.
@(private)
frame_show :: proc "contextless" (d: ^Dom, f: ^Frame, element: Id, wanted: Value, page: ^js.String, encoding := charset.Encoding.Utf8, type := PAGE_HTML) -> bool {
	vm := &d.vm
	root := frame_fill(d, f, element, wanted, page, type) or_return
	if root != 0 && encoding != .Utf8 {
		document_note(d, root, "charset", charset.names[encoding]) or_return
	}
	if root == 0 {
		event_send(d, element, "load", {})
		return vm.error == .None
	}
	// What hears of these can change the tree, so all of them are found before.
	f.parts, f.at, f.state = js.array_new(vm), 0, .Loading
	(f.parts != nil) or_return
	temps := vm.temps_count
	for at := html.following(doc(d), root, root); at != 0; at = html.following(doc(d), at, root) {
		vm.temps_count = temps
		spend(d, 1)
		n := &doc(d).nodes[at]
		is_script := n.kind == .Element && n.tag == .Script && n.space == .None && f.runs
		if is_script {
			fresh_set(d, at)
		}
		if is_script || is_frame(n) {
			v := wrap(d, at) or_return
			js.array_push(vm, f.parts, v) or_return
		}
	}
	return frame_step(d, f.element, f.serial)
}

/*
Goes on with what is in a frame, until a script has to be fetched: then `script_run` or `script_fail` goes on. At the end the frame has
loaded. Any of it can have the frame go elsewhere, or take it away.
https://html.spec.whatwg.org/multipage/parsing.html#the-end
*/
@(private)
frame_step :: proc "contextless" (d: ^Dom, element: html.Ref, serial: u32) -> bool {
	loading :: proc "contextless" (d: ^Dom, element: html.Ref, serial: u32) -> ^Frame {
		f := frame_find(d, html.find(doc(d), element))
		return f if f != nil && f.serial == serial && f.root.id != 0 else nil
	}
	vm := &d.vm
	temps := vm.temps_count
	for {
		vm.temps_count = temps
		f := loading(d, element, serial)
		if f == nil {
			return true
		}
		if f.at >= int(f.parts.count) {
			break
		}
		id, _ := node_in(d, f.parts.items[f.at])
		f.at += 1
		if id == 0 || frame_around(d, id) != f {
			continue
		}
		if is_frame(&doc(d).nodes[id]) {
			frame_open(d, id) or_return
			continue
		}
		if !bit(d.fresh[:], id) || script_kind(d, id) != .Classic {
			continue
		}
		_, has := attr_of(d, id, "src")
		if !has {
			if has_own_text(d, id) {
				fresh_clear(d, id)
				script_inline(d, id) or_return
				js.vm_checkpoint(vm) or_return
			}
			continue
		}
		fresh_clear(d, id)
		if lacks_address(d, id) {
			script_lose(d, id) or_return
		} else if d.hooks.fetch != nil {
			f.waits = html.ref_of(doc(d), id)
			d.hooks.fetch(d.hooks.user_ptr, f.waits)
			return true
		}
	}
	f := loading(d, element, serial)
	f.parts, f.state = nil, .Interactive
	event_send(d, f.root.id, "DOMContentLoaded", {.Bubbles})
	if f = loading(d, element, serial); f == nil {
		return vm.error == .None
	}
	f.state = .Complete
	sent(d, {window = f.window, which = .Event, type = "load"})
	if loading(d, element, serial) != nil {
		event_send(d, element.id, "load", {})
	}
	if f = loading(d, element, serial); f != nil && vm.error == .None {
		return frame_refresh(d, f)
	}
	return vm.error == .None
}

/*
Sends a frame on if its page has a <meta> for that. https://html.spec.whatwg.org/multipage/semantics.html#attr-meta-http-equiv-refresh
Left out: a page that loads itself again and again, as nobody sees it, and one that a script has given such a <meta> later.
*/
@(private = "file")
frame_refresh :: proc "contextless" (d: ^Dom, f: ^Frame) -> bool {
	if !f.runs { // https://html.spec.whatwg.org/multipage/browsers.html#sandboxed-automatic-features-browsing-context-flag
		return true
	}
	doc, root := doc(d), f.root.id
	said: string
	for at := html.following(doc, root, root); at != 0 && said == ""; at = html.following(doc, at, root) {
		spend(d, 1)
		if n := &doc.nodes[at]; n.kind == .Element && n.tag == .Meta && n.space == .None {
			if what, _ := attr_of(d, at, "http-equiv"); html.same(what, "refresh") {
				said, _ = attr_of(d, at, "content")
			}
		}
	}
	wait, address, is_fine := refresh_read(said)
	if !is_fine || address == "" {
		return true
	}
	buffer: [url.BYTES_MOST]u8
	whole, leads := address_in(d, buffer[:], root, address)
	if !leads || !strings.starts_fold(whole, "http") || without_fragment(whole) == without_fragment(document_address(d, root)) {
		return true
	}
	there := text_value(&d.vm, whole) or_return
	js.keep(&d.vm, there)
	// The page that sends itself on is what the next one hears of.
	go :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		element, _ := node_in(d, args[0])
		if f := frame_find(d, element); f != nil && f.serial == u32(js.as_int(args[1])) {
			referrer := referrer_make(d, f.root.id, .None, args[2]) or_return
			return js.UNDEFINED, frame_go(d, f, args[2], referrer, delays = false)
		}
		return js.UNDEFINED, true
	}
	_ = later_by(d, f64(wait) * 1000, go, slot(f.window, W_ELEMENT)^, js.int_value(i32(f.serial)), there) or_return
	return true
}

// Seconds, and an address or "": `5; url=next.html`. https://html.spec.whatwg.org/multipage/semantics.html#shared-declarative-refresh-steps
@(private = "file")
refresh_read :: proc "contextless" (said: string) -> (wait: int, address: string, ok: bool) {
	skip :: proc "contextless" (text: string) -> string {
		text := text
		for text != "" && html.is_space(text[0]) {
			text = text[1:]
		}
		return text
	}
	rest := skip(said)
	begin := len(rest)
	for rest != "" && html.is_digit(rest[0]) {
		wait = min(wait * 10 + int(rest[0] - '0'), 1_000_000)
		rest = rest[1:]
	}
	if len(rest) == begin && (rest == "" || rest[0] != '.') {
		return
	}
	for rest != "" && (html.is_digit(rest[0]) || rest[0] == '.') {
		rest = rest[1:]
	}
	if rest == "" {
		return wait, "", true
	}
	if rest[0] != ';' && rest[0] != ',' && !html.is_space(rest[0]) {
		return
	}
	rest = skip(rest)
	if rest != "" && (rest[0] == ';' || rest[0] == ',') {
		rest = skip(rest[1:])
	}
	address = rest
	if strings.starts_fold(rest, "url") {
		if after := skip(rest[3:]); after != "" && after[0] == '=' {
			address = skip(after[1:])
		}
	}
	if address != "" && (address[0] == '"' || address[0] == '\'') {
		quote := address[0]
		address = address[1:]
		for i in 0 ..< len(address) {
			if address[i] == quote {
				address = address[:i]
				break
			}
		}
	}
	return wait, address, true
}

// A script with an address has run, or did not come, so the frame that waited for it goes on.
@(private)
frame_resume :: proc "contextless" (d: ^Dom, script: html.Ref) {
	for &f in d.frames[:d.frame_count] {
		if f.element.id == 0 || f.waits != script || script.id == 0 {
			continue
		}
		f.waits = {}
		one := f
		step :: proc "contextless" (d: ^Dom, data: rawptr) -> bool {
			f := (^Frame)(data)
			return frame_step(d, f.element, f.serial)
		}
		if d.ended == .None {
			if caught, threw, ok := guarded(d, step, &one); ok && threw {
				complain(d, caught)
			}
			jobs_run(d)
		}
		return
	}
}

// Whether a document says itself what may run in it. The program only knows what the site allows the page, so nothing runs then.
// https://html.spec.whatwg.org/multipage/semantics.html#attr-meta-http-equiv-content-security-policy
@(private)
has_policy :: proc "contextless" (d: ^Dom, root: Id) -> bool {
	doc := doc(d)
	for at := html.following(doc, root, root); at != 0; at = html.following(doc, at, root) {
		spend(d, 1)
		if n := &doc.nodes[at]; n.kind == .Element && n.tag == .Meta && n.space == .None {
			what, _ := attr_of(d, at, "http-equiv")
			if strings.equal_fold(what, "content-security-policy") {
				return true
			}
		}
	}
	return false
}

// The new document, or 0 if there is none
@(private)
frame_fill :: proc "contextless" (d: ^Dom, f: ^Frame, element: Id, wanted: Value, page: ^js.String, type: string) -> (root: Id, ok: bool) {
	vm := &d.vm
	room: [url.BYTES_MOST]u8
	base := base_of(d, room[:], owner_of(d, element))
	address, text := "about:srcdoc", page
	is_there := true
	if wanted == js.NULL {
		source, _ := attr_of(d, element, "srcdoc")
		v := text_value(vm, source) or_return
		js.keep(vm, v)
		text = js.as_string(v)
	} else {
		address = js.string_text(js.as_string(wanted), nil) // which is ASCII
		switch {
		case page != nil && !strings.starts_fold(address, "about:"): base = address
		case page != nil, is_blank(address):
		case strings.starts_fold(address, BLOB_SCHEME):
			text = blob_page(d, js.as_string(wanted)) or_return
			is_there, base = text != nil, address
		case: is_there = false
		}
	}
	v := Value(js.NULL)
	if is_there {
		root, v = frame_document(d, address, base, text, type) or_return
		if f.referrer != nil {
			document_note(d, root, "referrer", js.string_text(f.referrer, nil)) or_return // which is ASCII
		}
	}
	// The first page of this site gets the window that was there. The same object stands for that of each page, so what is
	// left of the one before finds the variables of the next. https://html.spec.whatwg.org/multipage/browsing-the-web.html#initialise-the-document-object
	if !f.is_first {
		f.scope = window_fill(d, f.window, keeps = false) or_return
		for first_listener(f.window) != 0 {
			listener_free(d, first_listener(f.window))
		}
	}
	f.is_first = false
	_, f.runs = frame_may(d, element)
	f.runs &&= root == 0 || !has_policy(d, root)
	f.root = html.ref_of(doc(d), root) if root != 0 else {}
	slot(f.window, W_DOCUMENT)^ = v
	frames_end(d) // those of the document that was there
	return root, true
}

// The text of a page that a Blob is, or nil if there is none
@(private)
blob_page :: proc "contextless" (d: ^Dom, address: ^js.String) -> (text: ^js.String, ok: bool) {
	vm := &d.vm
	at := blob_place(d, address)
	if at < 0 {
		return nil, true
	}
	h, _ := host_in(d.blobs.items[at + 1], .Blob)
	type := js.string_utf8(vm, js.as_string(slot(h, O_TYPE)^)) or_return
	if !strings.starts_fold(type, "text/html") {
		return nil, true
	}
	bytes := body_bytes(vm, slot(h, O_BYTES)^) or_return
	v := text_value(vm, string(bytes)) or_return
	js.keep(vm, v)
	return js.as_string(v), true
}

// `src` or `srcdoc` of an <iframe> is another one.
@(private)
frame_attr_note :: proc "contextless" (d: ^Dom, element: Id) {
	if f := frame_find(d, element); f != nil {
		is_empty: bool
		if address, ok := frame_wants(d, element, &is_empty); ok {
			js.keep(&d.vm, address)
			if address != js.NULL && !is_empty && frame_repeats(d, element, js.string_text(js.as_string(address), nil)) {
				return
			}
			if referrer, made := referrer_make(d, owner_of(d, element), policy_of_element(d, element), address); made {
				frame_go(d, f, address, referrer, !is_lazy(d, element))
			}
		}
	}
}

// -- Forms --

// The frame that a form goes into, or nil if that is the page or a new window
// https://html.spec.whatwg.org/multipage/document-sequences.html#the-rules-for-choosing-a-navigable
@(private = "file")
form_frame :: proc "contextless" (d: ^Dom, form, by: Id) -> ^Frame {
	target, has := "", false
	if by != 0 {
		target, has = attr_of(d, by, "formtarget")
	}
	if !has {
		target, _ = attr_of(d, form, "target")
	}
	return frame_targeted(d, frame_around(d, form), target)
}

// The frame that a name means for what is in the document of `around`, or in that of the page if this is nil
@(private = "file")
frame_targeted :: proc "contextless" (d: ^Dom, around: ^Frame, target: string) -> ^Frame {
	if target == "" || html.same(target, "_self") {
		return around
	}
	for &f in d.frames[:d.frame_count] {
		if f.element.id != 0 && target[0] != '_' {
			if name, _ := attr_of(d, f.element.id, "name"); name == target {
				return &f
			}
		}
	}
	return nil
}

/*
Sends a form into a frame of this page, without asking the page. False if it goes elsewhere, which is for the program.
https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#form-submission-algorithm
Left out: `post`, as Hooks.fetch only asks for pages, and files.
*/
@(private)
form_into_frame :: proc "contextless" (d: ^Dom, form, by: Id) -> (took: bool, ok: bool) {
	f := form_frame(d, form, by)
	if f == nil {
		return false, true
	}
	said :: proc "contextless" (d: ^Dom, form, by: Id, name, of_button: string) -> string {
		if by != 0 {
			if own, has := attr_of(d, by, of_button); has {
				return own
			}
		}
		text, _ := attr_of(d, form, name)
		return text
	}
	method := said(d, form, by, "method", "formmethod")
	if html.same(method, "dialog") {
		return false, true
	}
	buffer: [url.BYTES_MOST]u8
	root := owner_of(d, form)
	address := document_address(d, root)
	if action := said(d, form, by, "action", "formaction"); action != "" {
		fine: bool
		if address, fine = address_in(d, buffer[:], form, action); !fine {
			return true, true // it leads nowhere
		}
	}
	if strings.starts_fold(address, SCRIPT_SCHEME) { // as it is, whatever the form holds
		there := text_value(&d.vm, address) or_return
		js.keep(&d.vm, there)
		referrer := referrer_make(d, root, policy_of_element(d, form), there) or_return
		return true, frame_go(d, f, there, referrer, delays = false)
	}
	if scheme := url.split(address).scheme; html.same(method, "post") || scheme != "http" && scheme != "https" {
		return false, true
	}
	count := 0
	for count < len(address) && address[count] != '?' && address[count] != '#' {
		count += 1
	}
	count = copy(buffer[:], address[:count])
	count += copy(buffer[count:], "?")
	spend(d, doc(d).node_count)
	encoding := html.form_encoding(doc(d), form, document_encoding(d, root))
	size, fits := html.form_encode(doc(d), form, by, sends, d, buffer[count:], encoding = encoding)
	if !fits {
		say(d, "A form holds more than an address can have")
		return true, true
	}
	there := text_value(&d.vm, string(buffer[:count + size])) or_return
	js.keep(&d.vm, there)
	referrer := referrer_make(d, root, policy_of_element(d, form), there) or_return
	frame_go(d, f, there, referrer, delays = false) or_return
	f.by_form = true
	return true, true
}

// Sends a frame to a whole address, or to a place in the page that is there. `from` is the document that wants it. `whole` must
// not be a string of the page. https://html.spec.whatwg.org/multipage/browsing-the-web.html#navigate
@(private)
frame_send :: proc "contextless" (d: ^Dom, f: ^Frame, whole: string, from: Id, policy := Referrer_Policy.None) -> bool {
	vm := &d.vm
	there := text_value(vm, whole) or_return
	js.keep(vm, there)
	root := html.find(doc(d), f.root)
	if root == 0 || len(without_fragment(whole)) == len(whole) || without_fragment(whole) != without_fragment(document_address(d, root)) {
		referrer := referrer_make(d, from, policy, there) or_return
		return frame_go(d, f, there, referrer, delays = false)
	}
	if document_address(d, root) == whole {
		return true
	}
	before := text_value(vm, document_address(d, root)) or_return
	js.keep(vm, before)
	document_note(d, root, "url", whole) or_return
	// https://html.spec.whatwg.org/multipage/browsing-the-web.html#updating-the-document
	turn :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
		fill :: proc "contextless" (d: ^Dom, e: ^js.Host, data: rawptr) -> bool {
			both := (^[2]Value)(data)
			field_put(e, .Hash_Event, "oldURL", both[0])
			field_put(e, .Hash_Event, "newURL", both[1])
			return true
		}
		d := of(vm)
		root, _ := node_in(d, args[0])
		if f := frame_with(d, root); f != nil {
			both := [2]Value{args[1], args[2]}
			sent(d, {window = f.window, which = .Hash_Event, type = "hashchange", fill = fill, data = rawptr(&both)})
		}
		return js.UNDEFINED, vm.error == .None
	}
	_ = later(d, turn, slot(f.window, W_DOCUMENT)^, before, there) or_return
	return true
}

// Follows a link of which a script has made a click, if that leads into a frame of this page. False if it does not, which is for
// the program. https://html.spec.whatwg.org/multipage/links.html#following-hyperlinks-2
@(private)
link_into_frame :: proc "contextless" (d: ^Dom, link: Id) -> (took: bool, ok: bool) {
	root := owner_of(d, link)
	target, _ := attr_of(d, link, "target")
	f := frame_targeted(d, frame_with(d, root) if root != html.ROOT else nil, target)
	if f == nil || has_attr(d, link, "download") {
		return false, true
	}
	buffer: [url.BYTES_MOST]u8
	href, _ := attr_of(d, link, "href")
	whole, fine := address_in(d, buffer[:], link, href)
	if !fine {
		return true, true // it leads nowhere
	}
	if scheme := url.split(whole).scheme; scheme != "http" && scheme != "https" && !is_blank(whole) && !strings.starts_fold(whole, BLOB_SCHEME) && !strings.starts_fold(whole, SCRIPT_SCHEME) {
		return false, true
	}
	// Many sites have a link to "#" that sends a form when it is clicked. Then the form counts, as in other browsers.
	if f.is_sent && f.by_form && len(without_fragment(whole)) < len(whole) {
		return true, true
	}
	return true, frame_send(d, f, whole, root, policy_of_element(d, link))
}

// The same for a form that the user sends, by a button or with 0 by Enter, after `submit_send`
submit_frame :: proc "contextless" (d: ^Dom, form, by: Id) -> (took: bool) {
	Sent_Form :: struct {
		form, by: Id,
		took:     bool,
	}
	s := Sent_Form{form = form, by = by}
	if d.ended == .None {
		as_native(d, proc "contextless" (d: ^Dom, data: rawptr) -> (ok: bool) {
			s := (^Sent_Form)(data)
			s.took, ok = form_into_frame(d, s.form, s.by)
			return
		}, rawptr(&s))
		jobs_run(d)
	}
	return s.took
}

// The frames that are in no document any more have none either, nor have those in them.
// https://html.spec.whatwg.org/multipage/document-sequences.html#destroy-a-child-navigable. Nobody is told by `unload`.
@(private)
frames_end :: proc "contextless" (d: ^Dom) {
	for again := true; again; {
		again = false
		for &f in d.frames[:d.frame_count] {
			if f.element.id != 0 && !is_shown(d, html.find(doc(d), f.element)) {
				slot(f.window, W_OPEN)^ = js.FALSE
				f = {}
				again = true
			}
		}
	}
	for d.frame_count > 0 && d.frames[d.frame_count - 1].element.id == 0 {
		d.frame_count -= 1
	}
}

// A node was taken out of where it was.
@(private)
frames_leave :: proc "contextless" (d: ^Dom, id: Id) {
	if n := &doc(d).nodes[id]; n.first == 0 && n.shadow == 0 && !is_frame(n) {
		return
	}
	for f in d.frames[:d.frame_count] {
		spend(d, 4)
		if f.element.id != 0 && html.is_within(doc(d), f.element.id, id) {
			frames_end(d)
			return
		}
	}
}

// Opens those that the parser has read since the last time, or `all` that have none yet.
@(private)
frames_read :: proc "contextless" (d: ^Dom, all := false) {
	from := html.ROOT + 1 if all else d.frames_seen
	for id := from; int(id) < doc(d).node_count; id += 1 {
		if is_frame(&doc(d).nodes[id]) && frame_find(d, id) == nil && is_shown(d, id) {
			id := id
			as_native(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {return frame_open(d, (^Id)(data)^)}, &id)
			jobs_run(d)
		}
	}
	d.frames_seen = Id(doc(d).node_count)
}

@(private)
frames_mark :: proc "contextless" (d: ^Dom) {
	for f in d.frames[:d.frame_count] {
		if f.element.id != 0 {
			js.vm_mark(&d.vm, js.object_value(f.window)) // which has the wrappers of both nodes
			js.vm_mark(&d.vm, js.scope_value(f.scope))
			if f.parts != nil {
				js.vm_mark(&d.vm, js.object_value(f.parts))
			}
			if f.asker != nil {
				js.vm_mark(&d.vm, js.object_value(f.asker))
			}
			if f.referrer != nil {
				js.vm_mark(&d.vm, js.string_value(f.referrer))
			}
		}
	}
}

// The window of a frame in a document, by its place there. https://html.spec.whatwg.org/multipage/nav-history-apis.html#accessing-other-browsing-contexts
@(private)
frame_at :: proc "contextless" (d: ^Dom, root: Id, index: int) -> ^js.Host {
	doc := doc(d)
	left := index
	for at := html.following(doc, root, root) if d.frame_count > 0 else 0; at != 0; at = html.following(doc, at, root) {
		spend(d, 1)
		if !is_frame(&doc.nodes[at]) {
			continue
		}
		if f := frame_find(d, at); f != nil {
			if left == 0 {
				return f.window
			}
			left -= 1
		}
	}
	return nil
}

@(private)
frames_count :: proc "contextless" (d: ^Dom, root: Id) -> (count: int) {
	for f in d.frames[:d.frame_count] {
		count += int(f.element.id != 0 && top_of(d, f.element.id) == root)
	}
	return
}

// `contentDocument` and `contentWindow`
@(private)
frame_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := js.as_int(vm.callee.data[0])
	d, id := this_element(vm, this) or_return
	f := frame_find(d, id)
	if f == nil {
		return js.NULL, true
	}
	return slot(f.window, W_DOCUMENT)^ if what == 0 else js.object_value(f.window), true
}

// The document of a frame if that is a drawing, which none is here
// https://html.spec.whatwg.org/multipage/iframe-embed-object.html#dom-media-getsvgdocument
@(private)
frame_get_drawing :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	this_element(vm, this) or_return
	return js.NULL, true
}

// -- The window of a frame --

// Or nil if it is that of the page, or none
@(private)
window_in :: proc "contextless" (v: Value) -> ^js.Host {
	h, is_host := js.as_host(v)
	return h if is_host && what_of(h) == .Window_Frame else nil
}

// The names in it are its own frames, and what the engine and this package have there.
@(private)
frame_window_find :: proc "contextless" (vm: ^VM, h: ^js.Host, key: Value) -> (value: Value, flags: js.Property_Flags, has, ok: bool) {
	d := of(vm)
	root, is_there := node_in(d, slot(h, W_DOCUMENT)^)
	if !is_there {
		return js.UNDEFINED, {}, false, true
	}
	if js.is_int(key) {
		w := frame_at(d, root, int(js.as_int(key)))
		return js.object_value(w) if w != nil else js.UNDEFINED, {.Configurable}, w != nil, true
	}
	buffer: [256]u8
	name, fits := name_take(js.as_string(key), &buffer, false)
	if !fits || name == "" || name == "eval" { // which the window has itself, and that of the page would run there
		return js.UNDEFINED, {}, false, true
	}
	if name == "globalThis" {
		return js.object_value(h), {.Writable, .Configurable}, true, true
	}
	for f in d.frames[:d.frame_count] {
		if f.element.id != 0 && top_of(d, f.element.id) == root {
			if called, _ := attr_of(d, f.element.id, "name"); called == name {
				return js.object_value(f.window), {.Writable, .Configurable}, true, true
			}
		}
	}
	value, has = js.vm_builtin(vm, key)
	return value, {.Writable, .Configurable}, has, vm.error == .None
}

// What a window has that is not the same for that of the page and that of a frame. `w` is nil for the first.
@(private)
window_part :: proc "contextless" (d: ^Dom, w: ^js.Host, what: Window_Get) -> (result: Value, ok: bool) {
	vm := &d.vm
	root, element := html.ROOT, Id(0)
	if w != nil {
		root, _ = node_in(d, slot(w, W_DOCUMENT)^)
		if slot(w, W_OPEN)^ == js.TRUE {
			element, _ = node_in(d, slot(w, W_ELEMENT)^)
		}
	}
	#partial switch what {
	case .Self:   return js.object_value(w) if w != nil else js.vm_global(vm), true
	case .Closed: return js.bool_value(w != nil && element == 0), true
	case .Length: return js.count_value(frames_count(d, root) if root != 0 else 0), true
	case .Document:
		if root == 0 {
			return js.UNDEFINED, throw_dom(d, .Security, "The document in this frame is of another site")
		}
		return wrap(d, root)
	case .Location:
		if w == nil {
			return single(d, .Location, .Location)
		}
		h := kin_find(d, w, u32(Interface.Location))
		if h == nil {
			h = record_new(d, .Location, .Location, &RECORD_CLASS, js.object_value(w)) or_return
			kin_note(d, w, u32(Interface.Location), h)
		}
		return js.object_value(h), true
	case .Top, .Parent:
		if w == nil {
			return js.vm_global(vm), true
		}
		if element == 0 {
			return js.NULL, true
		}
		if f := frame_with(d, owner_of(d, element)) if what == .Parent else nil; f != nil {
			return js.object_value(f.window), true
		}
		return js.vm_global(vm), true
	case .Frame_Element: return wrap(d, element if root != 0 else 0)
	case .Name:
		name := ""
		if element != 0 {
			name, _ = attr_of(d, element, "name")
		}
		return text_value(vm, name)
	}
	return js.UNDEFINED, true
}

// The window of the frame that a Location, a window or a document belongs to, or nil if that is the page
@(private)
location_window :: proc "contextless" (d: ^Dom, this: Value) -> ^js.Host {
	h, is_host := js.as_host(this)
	if !is_host {
		return nil
	}
	#partial switch what_of(h) {
	case .Window_Frame: return h
	case .Location:
		if (^js.Array)(h.user_data).count > 0 {
			return window_in(slot(h, 0)^)
		}
	case .Node:
		if root, has := node_in(d, this); has && root != html.ROOT {
			if f := frame_with(d, root); f != nil {
				return f.window
			}
		}
	}
	return nil
}

@(private)
location_address :: proc "contextless" (d: ^Dom, this: Value) -> (address: string, ok: bool) {
	w := location_window(d, this)
	if w == nil {
		return d.address, true
	}
	root, is_there := node_in(d, slot(w, W_DOCUMENT)^)
	if !is_there {
		return "", throw_dom(d, .Security, "The document in this frame is of another site")
	}
	return document_address(d, root), true
}
