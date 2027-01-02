#+vet !unused-procedures
package dom

import "lib:strings"
import "lib:web/css"
import "lib:web/html"
import "lib:web/layout"
import "lib:web/page"

/*
How an element in the document of a frame looks, for scripts. Each frame has its own sheets, and its window is as large as what is in
the <iframe>, which is what its media queries ask for. Nothing in there is laid out.

Left out: sheets of a <link> or an @import, and elements in shadow trees.
*/

// What Page.framed was made for
@(private)
Framed_For :: struct {
	root, element: html.Ref,
	version: u32,
	serial:  i32,
	w, h, zoom: f32,
	style:   u32, // of `element`, or 0
}

// How large the window of a frame is, in pixels of that of the page, and whether it is shown at all: what is in an <iframe> without
// a box has no style. Places have to be up to date.
@(private)
frame_size :: proc "contextless" (d: ^Dom, f: ^Frame) -> (w, h: f32, shown: bool) {
	outer := f
	for around := frame_around(d, f.element.id); around != nil; around = frame_around(d, around.element.id) {
		outer = around
	}
	box, steps := layout.box_of(&d.view.l, outer.element.id)
	spend(d, steps >> 3)
	if box == 0 {
		return
	}
	if outer != f { // a frame in a frame. Our choice: as large as one that says nothing of it
		return 300 * zoom_of(d), 150 * zoom_of(d), true
	}
	b := &d.view.boxes[box]
	return max(b.w - b.pad[.Left] - b.pad[.Right], 0), max(b.h - b.pad[.Top] - b.pad[.Bottom], 0), true
}

// Whether what a script asks for is what the layout made of this value, which is not known in a frame: of these the sheets
// only say all if it is a length. https://drafts.csswg.org/cssom/#resolved-value
@(private)
needs_layout :: proc "contextless" (name, value: string) -> bool {
	switch name {
	case "width", "height", "inline-size", "block-size",
	     "margin-top", "margin-right", "margin-bottom", "margin-left",
	     "padding-top", "padding-right", "padding-bottom", "padding-left":
		return value == "auto" || strings.contains_byte(value, '%')
	}
	return false
}

// The style of an element in the page or in a frame, and the tables that it is in. nil if it has none. Places have to be up to date.
@(private)
style_seen :: proc "contextless" (d: ^Dom, id: Id) -> (c: ^css.Sheets, s: ^css.Style) {
	c = &d.view.c
	if s = page.style_of(d.view, id); s != nil || id == 0 || !c.is_made {
		return
	}
	f := frame_with(d, top_of(d, id))
	if f == nil {
		return
	}
	nodes := doc(d).nodes
	first := nodes[f.root.id].first
	for first != 0 && nodes[first].kind != .Element {
		first = nodes[first].next
	}
	w, h, shown := frame_size(d, f)
	if !shown {
		return
	}
	now := Framed_For{root = f.root, version = d.version, serial = d.sheet_serial, w = w, h = h, zoom = c.zoom}
	known := d.framed
	known.element, known.style = {}, 0
	_, quirks := attr_of(d, f.root.id, "quirks")
	before := page.framed_enter(d.view, first, quirks)
	defer page.framed_leave(d.view, before)
	c = &d.view.framed.c
	if known != now {
		page.framed_begin(d.view, w, h)
		spend(d, 1000) // our choice: our own sheet is read for it
		frame_sheets_give(d, c, f.root.id)
		d.framed = now
	}
	element := html.ref_of(doc(d), id)
	if d.framed.style == 0 || d.framed.element != element {
		work := c.work
		d.framed.element = element
		d.framed.style, _ = css.style_alone(c, id)
		spend(d, 20 + c.work - work)
	}
	return c, &c.styles[d.framed.style] if d.framed.style != 0 else nil
}

@(private = "file")
frame_sheets_give :: proc "contextless" (d: ^Dom, c: ^css.Sheets, root: Id) {
	doc := doc(d)
	for id := html.following(doc, root, root); id != 0; id = html.following(doc, id, root) {
		spend(d, 1)
		n := &doc.nodes[id]
		if n.kind != .Element || n.tag != .Style || n.space != .None && n.space != .Svg || !style_counts(d, id) {
			continue
		}
		if media, _ := attr_of(d, id, "media"); media != "" && !css.sheet_fits(c, media) {
			continue
		}
		if h, _ := sheet_known(d, id); h != nil && sheet_is_own(h) {
			give(d, h, 0, c)
			continue
		}
		for at := n.first; at != 0; at = doc.nodes[at].next {
			if doc.nodes[at].kind == .Text {
				text := html.text_of(doc, doc.nodes[at].text)
				spend(d, len(text) >> 4)
				css.sheet_add(c, text)
			}
		}
	}
}
