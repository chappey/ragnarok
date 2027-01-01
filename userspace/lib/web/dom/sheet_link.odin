#+vet !unused-procedures
package dom

import "lib:net/url"
import "lib:web/css"
import "lib:web/html"
import "lib:web/js"

/*
A <link rel=stylesheet import="name">: its sheet is the CSS module that the name means, the same one that `import` gives a script. So
all that name it share one object, which belongs to none of them, and nothing of it is fetched twice. `href` only counts for a browser
that does not know `import`. https://github.com/MicrosoftEdge/MSEdgeExplainers/blob/main/ShadowDOM/explainer.md

The program does nothing for such a link: module.odin has its text fetched, and `sheet_give` and `adopted_give` put the sheet
where the link stands.

One in a document without a window hears `error`, as nothing is fetched for that. (Limits: one in a frame has no sheet and hears
nothing, and there are at most 64 of these links in a page.)
*/

@(private)
SHEET_LINKS_MOST :: 64 // our choice

@(private)
Sheet_Link :: struct {
	node:    html.Ref, // `node.id` is 0 if this place is free
	module:  u16, // 0: its name means nothing
	is_told: bool, // `load` or `error` is on its way, or was sent
}

@(private)
sheet_links_open :: proc "contextless" (d: ^Dom) {
	d.sheet_links, d.sheet_link_count, d.sheet_link_at, d.sheet_link_round = {}, 0, html.ROOT, 0
}

// Whether the sheet of a <link> is a module, which the program then must not fetch
sheet_is_module :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	n := &doc(d).nodes[id]
	if n.kind != .Element || n.tag != .Link || n.space != .None {
		return false
	}
	if _, has := attr_of(d, id, "import"); !has {
		return false
	}
	rel, _ := attr_of(d, id, "rel")
	return has_word(rel, "stylesheet", folds = true) && !has_word(rel, "alternate", folds = true)
}

@(private = "file")
sheet_link_find :: proc "contextless" (d: ^Dom, id: Id) -> ^Sheet_Link {
	ref := html.ref_of(doc(d), id)
	for &l in d.sheet_links[:d.sheet_link_count] {
		if l.node == ref {
			return &l
		}
	}
	return nil
}

// A <link> came into a document, or what it says about its sheet is another thing now: then it begins again, and hears of that.
@(private)
sheet_link_note :: proc "contextless" (d: ^Dom, id: Id) {
	if n := &doc(d).nodes[id]; n.kind != .Element || n.tag != .Link {
		return
	}
	at := sheet_link_find(d, id)
	is_there := is_in_page(d, id)
	if !sheet_is_module(d, id) || has_attr(d, id, "disabled") || !is_there && (!is_connected(d, id) || window_of(d, id) != nil) {
		if at != nil {
			at^ = {}
			sheet_moved(d, id)
		}
		return
	}
	if at == nil {
		for &l in d.sheet_links[:d.sheet_link_count] {
			if l.node.id == 0 {
				at = &l
				break
			}
		}
	}
	if at == nil {
		if d.sheet_link_count == SHEET_LINKS_MOST {
			return
		}
		at = &d.sheet_links[d.sheet_link_count]
		d.sheet_link_count += 1
	}
	at^ = {node = html.ref_of(doc(d), id)}
	if !is_there {
		return
	}
	was, mark := d.is_changing, d.vm.temps_count
	d.is_changing = true
	defer d.is_changing, d.vm.temps_count = was, mark
	name, _ := attr_of(d, id, "import")
	if name_fits(name) {
		base, room: [url.BYTES_MOST]u8
		if address, is_known := module_resolve(d, name, base_of(d, base[:]), room[:]); is_known {
			with, _ := attr_of(d, id, "crossorigin")
			at.module = module_want(d, address, {nonce = nonce_of(d, id), shares = html.same(with, "use-credentials")}, .Css)
		} else {
			name_complain(d, name)
		}
	}
	sheet_moved(d, id) // it may be there already
}

// Those that are in no document any more have no sheet.
@(private)
sheet_links_leave :: proc "contextless" (d: ^Dom) {
	for &l in d.sheet_links[:d.sheet_link_count] {
		if id := html.find(doc(d), l.node); l.node.id != 0 && (id == 0 || !is_connected(d, id)) {
			l = {}
		}
	}
}

// Has the links whose module came, or never will, hear of it. True if there was one. Not in the middle of a script.
// What is on its way then also comes if the link is taken out before.
@(private)
sheet_links_step :: proc "contextless" (d: ^Dom) -> (did: bool) {
	Told :: struct {
		id:      Id,
		is_fine: bool,
	}
	for &l in d.sheet_links[:d.sheet_link_count] {
		if l.node.id == 0 || l.is_told {
			continue
		}
		state := d.modules[l.module].state if l.module != 0 else .Failed
		if state == .Wanted || state == .Asked {
			continue
		}
		told := Told{html.find(doc(d), l.node), state == .Read}
		if told.id == 0 || !is_connected(d, told.id) {
			l = {}
			continue
		}
		l.is_told, did = true, true
		if told.is_fine {
			sheet_moved(d, told.id)
		}
		as_native(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {
			told := (^Told)(data)
			link := wrap(d, told.id) or_return
			js.keep(&d.vm, link)
			_ = later(d, sheet_link_tell, link, js.bool_value(told.is_fine)) or_return
			return true
		}, rawptr(&told))
		if d.ended != .None {
			break
		}
	}
	return
}

@(private = "file")
sheet_link_tell :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	if id, has := node_in(d, args[0]); has {
		event_send(d, id, "load" if args[1] == js.TRUE else "error", {})
	}
	return js.UNDEFINED, vm.error == .None
}

// The sheet of such a link, or nil if it has none now
@(private)
sheet_link_sheet :: proc "contextless" (d: ^Dom, id: Id) -> ^js.Host {
	l := sheet_link_find(d, id)
	return d.modules[l.module].sheet if l != nil else nil // the first module is none, and has none
}

/*
Gives the sheets of the links in front of `until`, or of all that are left if that is 0, as they count where they stand. The program
gives the other sheets of the page in their order, and each time from `page.style_begin` on.
*/
@(private)
sheet_links_give :: proc "contextless" (d: ^Dom, until: Id) {
	if d.sheet_link_count == 0 {
		return
	}
	if d.sheet_link_round != d.view.style_rounds {
		d.sheet_link_round, d.sheet_link_at = d.view.style_rounds, html.ROOT
	}
	if d.sheet_link_at == 0 {
		return
	}
	id := html.following(doc(d), d.sheet_link_at)
	for ; id != 0 && id != until; id = html.following(doc(d), id) {
		spend(d, 1)
		if doc(d).nodes[id].tag != .Link {
			continue
		}
		if h := sheet_link_sheet(d, id); h != nil {
			media, _ := attr_of(d, id, "media")
			if media == "" || css.sheet_fits(&d.view.c, media) {
				give(d, h, 0)
			}
		}
	}
	d.sheet_link_at = id
}
