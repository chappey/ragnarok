#+vet !unused-procedures
package dom

import "lib:net/url"
import "lib:strings"
import "lib:web/html"
import "lib:web/js"

/*
Documents besides that of the page, and the frames that have some of them.

All documents have their nodes in the same tables. What only a document has, such as its address, is in attributes of its
node, which no script can see: so a copy has them too, and they go along with it.
https://html.spec.whatwg.org/multipage/iframe-embed-object.html#the-iframe-element

A frame shares the classes of the page, as there is one realm, and no script runs in it.
*/

FRAMES_MOST :: 64 // our choice. An <iframe> beyond that has no document

Frame :: struct {
	element, root: html.Ref, // `element.id` is 0 if this place is free, and `root.id` if its document is of another site
	window: ^js.Host,
	serial: u32, // of where it went last: what was on its way before does not count any more
}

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

// Whether a node is in the page or in the document of a frame, so that an <iframe> there has one as well
@(private)
is_shown :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	if id == 0 || is_in_page(d, id) {
		return id != 0
	}
	if d.frame_count == 0 {
		return false
	}
	doc := doc(d)
	top := top_of(d, id)
	for host := html.host_of(doc, top); host != 0; host = html.host_of(doc, top) {
		top = top_of(d, host)
	}
	return frame_with(d, top) != nil
}

@(private)
is_blank :: proc "contextless" (address: string) -> bool {
	BLANK :: "about:blank"
	return strings.starts_fold(address, BLANK) && (len(address) == len(BLANK) || address[len(BLANK)] == '?' || address[len(BLANK)] == '#')
}

// A document for a frame, with what `text` says, or an empty one if that is nil. `address` and `base` as in `document_note`
@(private)
frame_document :: proc "contextless" (d: ^Dom, address, base: string, text: ^js.String) -> (root: Id, v: Value, ok: bool) {
	quirks := true // https://html.spec.whatwg.org/multipage/document-sequences.html#creating-a-new-browsing-context
	if text != nil {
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
		if there, fine := resolve(d, whole[:], base_of(d, base[:], owner_of(d, element)), src); fine {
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
	return frame_go(d, &d.frames[at], wanted)
}

@(private)
frame_make :: proc "contextless" (d: ^Dom, f: ^Frame, element: Id, address: string) -> bool {
	base: [url.BYTES_MOST]u8
	root, v := frame_document(d, address, base_of(d, base[:], owner_of(d, element)), nil) or_return
	host := wrap(d, element) or_return
	proto := proto_of(d, .Window) or_return
	window := record_on(d, proto, .Window_Frame, &FRAME_CLASS, js.NULL, host, js.TRUE) or_return
	js.keep(&d.vm, js.object_value(window))
	for which in ([?]Interface{.Text, .Comment, .Fragment}) {
		maker_bind(d, window, which) or_return
	}
	slot(window, W_DOCUMENT)^ = v // only now, or `frame_window_find` would have these names already
	f^ = {element = html.ref_of(doc(d), element), root = html.ref_of(doc(d), root), window = window}
	return true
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

// Has a frame go somewhere once the script is over. The address is a string, or NULL as in `frame_wants`.
@(private)
frame_go :: proc "contextless" (d: ^Dom, f: ^Frame, address: Value) -> bool {
	d.frame_serial += 1
	f.serial = d.frame_serial
	_ = later(d, frame_arrive, slot(f.window, W_ELEMENT)^, js.int_value(i32(f.serial)), address) or_return
	return true
}

/*
Only what is here already becomes a document: `srcdoc`, an empty one, and a Blob. All else is not fetched, and is like a page
of another site: its window is there, but not its document. `load` comes in any case, as it does for a page that failed.
*/
@(private)
frame_arrive :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	element, _ := node_in(d, args[0])
	f := frame_find(d, element)
	if f == nil || f.serial != u32(js.as_int(args[1])) {
		return js.UNDEFINED, true
	}
	root := frame_fill(d, f, element, args[2]) or_return
	if root != 0 {
		// What hears of these can change the tree, so all of them are found before.
		list := js.array_new(vm)
		(list != nil) or_return
		js.keep(vm, js.object_value(list))
		for at := html.following(doc(d), root, root); at != 0; at = html.following(doc(d), at, root) {
			spend(d, 1)
			if is_frame(&doc(d).nodes[at]) {
				v := wrap(d, at) or_return
				js.array_push(vm, list, v) or_return
			}
		}
		for i in 0 ..< int(list.count) {
			if inner, _ := node_in(d, list.items[i]); is_shown(d, inner) {
				frame_open(d, inner) or_return
			}
		}
	}
	event_send(d, element, "load", {})
	return js.UNDEFINED, vm.error == .None
}

// The new document, or 0 if there is none
@(private)
frame_fill :: proc "contextless" (d: ^Dom, f: ^Frame, element: Id, wanted: Value) -> (root: Id, ok: bool) {
	vm := &d.vm
	room: [url.BYTES_MOST]u8
	base := base_of(d, room[:], owner_of(d, element))
	address, text := "about:srcdoc", (^js.String)(nil)
	is_there := true
	if wanted == js.NULL {
		source, _ := attr_of(d, element, "srcdoc")
		v := text_value(vm, source) or_return
		js.keep(vm, v)
		text = js.as_string(v)
	} else {
		address = js.string_text(js.as_string(wanted), nil) // which is ASCII
		switch {
		case is_blank(address):
		case strings.starts_fold(address, "javascript:"): return 0, true // no script runs in it, so it is as it was
		case strings.starts_fold(address, BLOB_SCHEME):
			text = blob_page(d, js.as_string(wanted)) or_return
			is_there, base = text != nil, address
		case: is_there = false
		}
	}
	v := Value(js.NULL)
	if is_there {
		root, v = frame_document(d, address, base, text) or_return
	}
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
			frame_go(d, f, address)
		}
	}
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
	if !fits || name == "" || name == "eval" { // which would run in the page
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
