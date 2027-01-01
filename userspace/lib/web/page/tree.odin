package page

import "lib:checksum"
import "lib:encoding/charset"
import "lib:web/css"
import "lib:web/html"

// The sheets of shadow trees. See lib:web/css, shadow.odin.

// What the program and its scripts know of them. All may be nil.
Trees :: struct {
	user_ptr: rawptr,
	link:     proc "contextless" (user_ptr: rawptr, id: Id) -> (text: string, number: int, said: charset.Encoding, ok: bool), // of a <link>
	scripts:  rawptr,
	changed:  proc "contextless" (scripts: rawptr, root, id: Id, adds: bool) -> (is_mine, ok: bool), // gives the sheet of an element if a script changed it
	adopted:  proc "contextless" (scripts: rawptr, root: Id, adds: bool) -> (ok: bool), // gives those that a script put into a tree
}

@(private = "file")
key_mix :: proc "contextless" (key: u64, text: string) -> u64 {
	return (checksum.fnv64a(text, key) ~ u64(len(text))) * checksum.FNV64_PRIME
}

// Keys with this bit are for the sheets of scripts.
KEY_OF_SCRIPT :: u64(1) << 63

// Whether the `type` of a <style> lets it be one. https://html.spec.whatwg.org/multipage/semantics.html#update-a-style-block
style_is_css :: proc "contextless" (d: ^html.Document, id: Id) -> bool {
	type, _ := html.attr(d, id, "type")
	return type == "" || html.same(type, "text/css")
}

/*
Gives each shadow tree in the page its sheets, after those of the page itself. Without `adds` it is for trees that are new or
changed while nothing else did, and costs no reading: false if some sheet was never read. Then all sheets of the page have to
be given again, from `style_begin` on, and this with `adds`.
*/
trees_give :: proc "contextless" (p: ^Page, adds: bool) -> bool {
	d, c := &p.d, &p.c
	if !d.has_shadows {
		return true
	}
	if !adds {
		css.trees_begin(c)
	}
	for i in 1 ..< d.node_count {
		root := Id(i)
		if html.host_of(d, root) == 0 || !is_there(p, root) {
			continue
		}
		css.tree_begin(c, root)
		for id := d.nodes[root].first; id != 0; id = html.following(d, id, root) {
			n := &d.nodes[id]
			if n.kind == .Element && (n.tag == .Style && (n.space == .None || n.space == .Svg) || n.tag == .Link && n.space == .None) {
				sheet_give(p, root, id, adds) or_return
			}
		}
		if p.trees.adopted != nil {
			p.trees.adopted(p.trees.scripts, root, adds) or_return
		}
	}
	return true
}

@(private = "file")
sheet_give :: proc "contextless" (p: ^Page, root, id: Id, adds: bool) -> bool {
	d, c := &p.d, &p.c
	media, limited := html.attr(d, id, "media")
	if limited && media != "" && !css.sheet_fits(c, media) {
		return true
	}
	if p.trees.changed != nil {
		if is_mine, ok := p.trees.changed(p.trees.scripts, root, id, adds); is_mine {
			return ok
		}
	}
	if d.nodes[id].tag == .Style && !style_is_css(d, id) {
		return true
	}
	key := checksum.FNV64
	if d.nodes[id].tag == .Link {
		if p.trees.link == nil {
			return true
		}
		text, number, said, ok := p.trees.link(p.trees.user_ptr, id)
		if !ok {
			return true
		}
		href, _ := html.attr(d, id, "href")
		is_new := css.tree_sheet(c, root, key_mix(key ~ u64(len(text)), href) &~ KEY_OF_SCRIPT, adds) or_return
		if is_new {
			css.sheet_add(c, text, number, said = said)
			css.tree_sheet_end(c)
		}
		return true
	}
	for at := d.nodes[id].first; at != 0; at = d.nodes[at].next {
		if d.nodes[at].kind == .Text {
			key = key_mix(key, html.text_of(d, d.nodes[at].text))
		}
	}
	is_new := css.tree_sheet(c, root, key &~ KEY_OF_SCRIPT, adds) or_return
	if is_new {
		for at := d.nodes[id].first; at != 0; at = d.nodes[at].next {
			if d.nodes[at].kind == .Text {
				css.sheet_add(c, html.text_of(d, d.nodes[at].text))
			}
		}
		css.tree_sheet_end(c)
	}
	return true
}

// An element has a shadow tree now, or one with other sheets, or it is a slot or a host whose slots show others.
host_changed :: proc "contextless" (p: ^Page, id: Id) {
	css.host_changed(&p.c, id)
	p.places_due |= p.d.nodes[id].user != 0
}
