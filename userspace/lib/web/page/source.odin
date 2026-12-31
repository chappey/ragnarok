package page

import "lib:web/css"
import "lib:web/html"

// Which picture an <img> shows, out of those that the page has for windows and screens of all kinds. Services 65.26
// [doc:services/65#65]

// The address as it stands in the page, and how many of its pixels make one of the page.
// https://html.spec.whatwg.org/multipage/images.html#update-the-source-set
source_find :: proc "contextless" (p: ^Page, node: html.Id) -> (reference: string, density: f32, ok: bool) {
	d := &p.d
	n := &d.nodes[node]
	if n.tag == .Img && d.nodes[n.parent].tag == .Picture {
		for at := d.nodes[n.parent].first; at != 0 && at != node; at = d.nodes[at].next {
			if d.nodes[at].tag != .Source {
				continue
			}
			media, limited := html.attr(d, at, "media")
			type, _ := html.attr(d, at, "type")
			if limited && !css.media_matches(&p.c, media) || !css.source_type_fits(type) {
				continue
			}
			if reference, density, ok = set_pick(p, at, ""); ok {
				return
			}
		}
	}
	plain, has_plain := html.attr(d, node, "src")
	if n.tag == .Img {
		if reference, density, ok = set_pick(p, node, plain); ok {
			return
		}
	}
	return plain, 1, has_plain
}

@(private = "file")
set_pick :: proc "contextless" (p: ^Page, node: html.Id, plain: string) -> (reference: string, density: f32, ok: bool) {
	set := html.attr(&p.d, node, "srcset") or_return
	sizes, _ := html.attr(&p.d, node, "sizes")
	return html.srcset_pick(set, plain, css.source_width(&p.c, sizes), p.c.zoom)
}
