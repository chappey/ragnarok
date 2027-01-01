#+vet !unused-procedures
package dom

import "base:intrinsics"
import "lib:checksum"
import "lib:net/url"
import "lib:web/html"
import "lib:web/js"
import "lib:web/page"

/*
Pictures: whether an <img> has its one, how large that is, and `load` and `error` once it is known. The caller has the
pictures, and calls `pictures_tell` when one of them came, or when `pictures_due` says that the page wants others.
https://html.spec.whatwg.org/multipage/embedded-content.html#the-img-element

A <link> with a style sheet hears of it in the same way, as programs in pages wait for that before they show what needs it.
https://html.spec.whatwg.org/multipage/links.html#link-type-stylesheet

An <img> whose attributes lead nowhere needs no caller: it hears `error` once the script is over.

(Limit: which elements were told is noted for 1536 of a page. No more hear of theirs.)
*/

Picture :: struct {
	state: enum u8 {
		None, // nobody has asked for it
		Waits,
		There,
		Broken,
	},
	width, height: int, // in pixels of the page
}

@(private)
TOLD_PLACES :: 2048
@(private)
TOLD_MOST   :: TOLD_PLACES / 4 * 3 // our choice
@(private)
LOOKS_MOST  :: 100_000 // steps in one call, our choice
@(private)
TOLD_ANEW   :: 1 // in the place of one that has to be told again

@(private)
picture_of :: proc "contextless" (d: ^Dom, id: Id, asks: bool) -> Picture {
	return d.hooks.picture(d.hooks.user_ptr, html.ref_of(doc(d), id), asks) if d.hooks.picture != nil else {}
}

// Stands for an element with the source that it has now.
@(private = "file")
told_name :: proc "contextless" (d: ^Dom, id: Id) -> u32 {
	h := (checksum.FNV32 ~ u32(id)) * checksum.FNV32_PRIME
	h = (h ~ u32(html.ref_of(doc(d), id).serial)) * checksum.FNV32_PRIME
	for name in ([4]string{"src", "srcset", "href", "rel"}) {
		value, _ := attr_of(d, id, name)
		spend(d, len(value) / 32)
		h = (checksum.fnv32a(value, h) ~ 0xFF) * checksum.FNV32_PRIME
	}
	return max(h, TOLD_ANEW + 1)
}

// The place of that name, or the one where it can go
@(private = "file")
told_place :: proc "contextless" (d: ^Dom, name: u32) -> (at: ^u32, is_there: bool) {
	for i := name % TOLD_PLACES; ; i = (i + 1) % TOLD_PLACES {
		at = &d.told[i]
		if at^ == name || at^ == 0 {
			return at, at^ != 0
		}
	}
}

// An attribute of an element has changed.
@(private)
picture_note :: proc "contextless" (d: ^Dom, id: Id, name: string) {
	#partial switch doc(d).nodes[id].tag {
	case .Img:
		switch name {
		case "srcset", "sizes", "src": // it loads again, also if it is the same one
			d.pictures_due = true
			if at, is_there := told_place(d, told_name(d, id)); is_there {
				at^ = TOLD_ANEW
			}
			picture_lack_note(d, id)
		}
	case .Source: d.pictures_due = true
	case .Link:
		if name == "href" || name == "rel" {
			d.pictures_due = true
		}
	}
}

// Whether nothing can be fetched for an <img>: its `src` is empty, or what it chose is no address, or one that nobody knows how to
// fetch. Without a `src` it has no picture either, but that is no error.
// https://html.spec.whatwg.org/multipage/images.html#update-the-image-data
@(private = "file")
picture_lacks :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	spend(d, 64)
	reference, _, has := page.source_find(d.view, id)
	if !has || reference == "" {
		src, has_src := attr_of(d, id, "src")
		return has_src && src == ""
	}
	if url.is_data(reference) {
		return false
	}
	buffer: [url.BYTES_MOST]u8
	whole, fine := address_in(d, buffer[:], id, reference)
	if !fine {
		return len(reference) <= len(buffer) // or it is only too long for us
	}
	switch url.split(whole).scheme {
	case "http", "https", "data", "blob": return false
	}
	return true
}

// Whether an <img> looks for no picture now: its document has no window, or it is a lazy one that is not in the page yet.
// https://html.spec.whatwg.org/multipage/urls-and-fetching.html#lazy-loading-attributes
@(private = "file")
is_put_off :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	loading, _ := attr_of(d, id, "loading")
	return html.same(loading, "lazy") && !is_in_page(d, id) || window_of(d, id) == nil
}

// Has an <img> with nothing to fetch hear `error` once the script is over, and only once.
@(private)
picture_lack_note :: proc "contextless" (d: ^Dom, id: Id) {
	n := &doc(d).nodes[id]
	if n.kind != .Element || n.tag != .Img || n.space != .None || d.told_count >= TOLD_MOST || !picture_lacks(d, id) {
		return
	}
	if _, is_told := told_place(d, told_name(d, id)); is_told {
		return
	}
	if is_put_off(d, id) {
		return
	}
	was, mark := d.is_changing, d.vm.temps_count
	d.is_changing = true
	defer d.is_changing, d.vm.temps_count = was, mark
	later_once(d, id, proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		id, has := node_in(d, args[0])
		if !has || d.told_count >= TOLD_MOST || !picture_lacks(d, id) || is_put_off(d, id) {
			return js.UNDEFINED, true
		}
		name := told_name(d, id)
		if at, is_told := told_place(d, name); !is_told {
			at^ = name
			d.told_count += 1
			event_send(d, id, "error", {})
		}
		return js.UNDEFINED, vm.error == .None
	})
}

// The same for each <img> in `top`, which is in the page now.
@(private)
pictures_placed :: proc "contextless" (d: ^Dom, top: Id) {
	for at := top; at != 0; at = html.following(doc(d), at, top) {
		spend(d, 1)
		picture_lack_note(d, at)
	}
}

// What became of that which a <link> names. `None`: nothing hears of it. Nothing is fetched ahead of its use here, so a
// page that waits for `preload` may go on at once, and what it wanted comes when it is used.
@(private = "file")
link_state :: proc "contextless" (d: ^Dom, id: Id) -> (p: Picture) {
	rel, _ := attr_of(d, id, "rel")
	if href, _ := attr_of(d, id, "href"); href == "" {
		return
	}
	if sheet_is_module(d, id) { // `sheet_links_step` tells it
		return
	}
	if has_word(rel, "stylesheet", folds = true) {
		return picture_of(d, id, asks = true) if !has_word(rel, "alternate", folds = true) else {}
	}
	if has_word(rel, "preload", folds = true) || has_word(rel, "modulepreload", folds = true) {
		p.state = .There
	}
	return
}

// Whether a script waits for what comes of it. A picture that nobody sees is only fetched for that.
@(private = "file")
is_awaited :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	if loading, _ := attr_of(d, id, "loading"); html.same(loading, "lazy") {
		return false
	}
	for name in ([2]string{"onload", "onerror"}) {
		if _, has := attr_of(d, id, name); has {
			return true
		}
	}
	h := d.wrappers[id]
	if h == nil {
		return false
	}
	buffer: [64]u8
	for at := first_listener(h); at != 0; at = d.listeners[at].next {
		spend(d, 1)
		l := &d.listeners[at]
		if js.is_string(l.type) {
			if type := js.string_text(js.as_string(l.type), buffer[:]); type == "load" || type == "error" {
				return true
			}
		}
	}
	return false
}

/*
Sends `load` or `error` to one <img> or <link> that did not get it yet. True if there was one, so that others may follow. Those that a
script waits for are asked for here, also if they are not in the page or out of sight. In a page with very many it takes
several calls, so that the caller can do something else in between.
*/
pictures_tell :: proc "contextless" (d: ^Dom) -> bool {
	doc := doc(d)
	if d.pictures_due {
		d.pictures_due, d.pictures_at = false, 0
	}
	steps := 0
	for d.pictures_at + 1 < Id(doc.node_count) && d.ended == .None && d.told_count < TOLD_MOST {
		if steps > LOOKS_MOST {
			return true
		}
		d.pictures_at += 1
		id := d.pictures_at
		if n := &doc.nodes[id]; n.kind != .Element || n.tag != .Img && n.tag != .Link || n.space != .None {
			continue
		}
		top := id
		for {
			for doc.nodes[top].parent != 0 {
				top = doc.nodes[top].parent
				steps += 1
			}
			host := html.host_of(doc, top)
			if host == 0 {
				break
			}
			top = host
		}
		steps += 16
		if top != html.ROOT && doc.nodes[top].kind != .Element { // in a template, or in another document
			continue
		}
		if doc.nodes[id].tag == .Link && top != html.ROOT {
			continue
		}
		p := link_state(d, id) if doc.nodes[id].tag == .Link else picture_of(d, id, asks = top != html.ROOT || is_awaited(d, id))
		d.awaited[id / 64] &~= 1 << (id % 64)
		if p.state != .There && p.state != .Broken {
			if p.state == .Waits && is_awaited(d, id) {
				d.awaited[id / 64] |= 1 << (id % 64)
			}
			continue
		}
		at, is_there := told_place(d, told_name(d, id))
		if is_there {
			continue
		}
		at^ = told_name(d, id)
		d.told_count += 1
		event_send(d, id, "load" if p.state == .There else "error", {})
		return true
	}
	return false
}

// One that nothing holds but what waits for it: `new Image().onload = ..`. It has to stay until that was told.
@(private)
picture_keeps :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	n := &doc(d).nodes[id]
	return n.kind == .Element && n.tag == .Img && (d.pictures_due || id > d.pictures_at || bit(d.awaited[:], id)) && d.told_count < TOLD_MOST && is_awaited(d, id)
}

// A picture came, or went wrong.
pictures_came :: proc "contextless" (d: ^Dom) {
	d.pictures_at = 0
}

@(private)
pictures_open :: proc "contextless" (d: ^Dom) {
	d.pictures_due, d.pictures_at, d.told_count = false, 0, 0
	intrinsics.mem_zero(&d.told, size_of(d.told))
	intrinsics.mem_zero(&d.awaited, size_of(d.awaited))
}

@(private)
IMAGE_ROWS := [?]js.Accessor_Row {
	{"complete", image_get, nil, 0}, {"naturalWidth", image_get, nil, 1}, {"naturalHeight", image_get, nil, 2}, {"currentSrc", image_get, nil, 3},
}

@(private = "file")
image_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := js.as_int(vm.callee.data[0])
	d, id := this_element(vm, this) or_return
	if what == 3 { // https://html.spec.whatwg.org/multipage/embedded-content.html#dom-img-currentsrc
		spend(d, 64)
		reference, _, _ := page.source_find(d.view, id)
		if reference == "" {
			return text_value(vm, "")
		}
		buffer: [url.BYTES_MOST]u8
		whole, fine := address_in(d, buffer[:], id, reference)
		return text_value(vm, whole if fine else reference)
	}
	p := picture_of(d, id, asks = false)
	switch what {
	case 1: return js.count_value(p.width if p.state == .There else 0), true
	case 2: return js.count_value(p.height if p.state == .There else 0), true
	}
	// https://html.spec.whatwg.org/multipage/embedded-content.html#dom-img-complete
	src, has_src := attr_of(d, id, "src")
	_, has_set := attr_of(d, id, "srcset")
	if p.state == .None && picture_lacks(d, id) {
		if _, is_told := told_place(d, told_name(d, id)); is_told {
			return js.TRUE, true
		}
	}
	return js.bool_value(!has_set && (!has_src || src == "") || p.state == .There || p.state == .Broken), true
}

// `new Image(width, height)`. (Limit: `Image.prototype` is not the one of HTMLImageElement.)
// https://html.spec.whatwg.org/multipage/embedded-content.html#dom-image
@(private)
image_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	id := element_make(d, "img") or_return
	result = wrap(d, id) or_return
	js.vm_set_proto(vm, js.as_object(result), proto) or_return
	for name, i in ([2]string{"width", "height"}) {
		if js.arg(args, i) != js.UNDEFINED {
			attr_from(d, id, name, js.count_value(arg_count(vm, args, i) or_return)) or_return
		}
	}
	return result, true
}
