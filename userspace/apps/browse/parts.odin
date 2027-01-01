package browse

import "base:intrinsics"
import "lib:draw"
import "lib:draw/image"
import "lib:draw/svg"
import "lib:encoding/charset"
import "lib:ipc"
import "lib:net/url"
import "lib:strings"
import "lib:web/css"
import "lib:web/dom"
import "lib:web/html"
import "lib:web/page"

/*
What belongs to the page in front and comes by itself: its style sheets, and the pictures in sight. The page is there
before them, and is laid out again as they come.
*/

SHEETS_MOST  :: 1024 // our choice: with those that others import. The login page of Discord has over 300
IMPORT_DEPTH :: 4 // our choice: sheets that import others
PIXELS_MOST  :: 4 << 20 // our choice: of all pictures together, 16 MiB, or fewer for a large screen: memory_plan
SIDE_MOST    :: 1600 // our choice: a wider picture is kept smaller, as no window is that wide
ONE_MOST     :: 1_200_000 // our choice: pixels of one picture

Sheet :: struct {
	id:     u32,
	parent: u32, // the sheet that imports it, or 0
	layer:  [48]u8, // the name of the cascade layer it was imported into
	layer_count: u8,
	layered: bool,
	depth:  int,
	hash:   u64, // of its address
	key:    Key, // what came from there. None: it is in the page
	node:   html.Ref,
	shaded: bool, // it is in a shadow tree. Another tree can have the same one
}

g_sheets: [SHEETS_MOST]Sheet // in the order in which they count
g_sheet_count: int
@(private = "file")
g_sheet_id: u32

// -- Style sheets --

sheet_uses :: proc "contextless" (index: int) -> bool {
	for s in g_sheets[:g_sheet_count] {
		if s.key.index == index && s.key.serial == g_resources[index].serial {
			return true
		}
	}
	return false
}

// Finds what the page asks for. https://html.spec.whatwg.org/multipage/links.html#link-type-stylesheet
sheets_find :: proc "contextless" () {
	d := &g_page.d
	g_sheet_count = 0
	g_picture_news = true
	each: for id := html.ROOT; id != 0; id = html.all_following(d, id) {
		n := &d.nodes[id]
		if n.kind != .Element || n.space != .None && !(n.space == .Svg && n.tag == .Style) || n.tag != .Style && n.tag != .Link {
			continue
		}
		g_sheet_id += 1
		s := Sheet{id = g_sheet_id, node = html.ref_of(d, id), shaded = d.has_shadows && html.root_of(d, id) != html.ROOT}
		if s.shaded && n.tag == .Style { // page.trees_give reads those itself
			continue
		}
		if n.tag == .Link {
			rel, _ := html.attr(d, id, "rel")
			href, there := html.attr(d, id, "href")
			if !there || !word_in(rel, "stylesheet") || word_in(rel, "alternate") || scripts_sheet_is_module(id) {
				continue
			}
			address: Address
			if !address_from(&address, href) {
				continue
			}
			s.hash = address_hash(address_text(&address))
			if s.shaded {
				for other in g_sheets[:g_sheet_count] {
					if other.shaded && other.hash == s.hash {
						continue each
					}
				}
			}
			s.key = part_ask(address_text(&address), .Css)
		}
		if g_sheet_count < SHEETS_MOST {
			g_sheets[g_sheet_count] = s
			g_sheet_count += 1
		}
	}
}

sheets_waiting :: proc "contextless" () -> bool {
	for s in g_sheets[:g_sheet_count] {
		if r := resource_of(s.key); r != nil && r.state != .Done && r.state != .Failed {
			return true
		}
	}
	return false
}

// Gives all sheets that are there to the page. One that imports others can only say so once it was read, and those
// come in front of it, so then all begins again.
sheets_give :: proc "contextless" () {
	d, c := &g_page.d, &g_page.c
	again: for _ in 0 ..< 16 {
		page.style_begin(g_page, g_view.w, g_view.h, f32(g_zoom) / 100)
		c.plain = tab().reader
		c.is_visited = link_visited
		if tab().reader {
			css.sheet_add(c, READER_SHEET)
			return
		}
		for i in 0 ..< g_sheet_count {
			s := &g_sheets[i]
			node := html.find(d, s.node)
			if node == 0 || s.shaded {
				continue
			}
			media, limited := html.attr(d, node, "media")
			if s.parent == 0 && limited && media != "" && !css.sheet_fits(c, media) {
				continue
			}
			known := c.import_count
			if s.parent == 0 && scripts_sheet_give(node, i + 1) {
				// a script has changed it
			} else if s.hash == 0 && !page.style_is_css(d, node) {
				// it is for something else
			} else if s.hash == 0 {
				for text := d.nodes[node].first; text != 0; text = d.nodes[text].next {
					css.sheet_add(c, html.text_of(d, d.nodes[text].text), i + 1)
				}
			} else if text, said, ok := sheet_text(s); ok {
				css.sheet_add(c, text, i + 1, string(s.layer[:s.layer_count]), s.layered, said, sheet_repeats(i, media))
			}
			for imported in c.imports[known:c.import_count] {
				if import_add(i, css.text_of(c, imported.url), css.text_of(c, imported.layer), imported.layered) {
					continue again
				}
			}
		}
		scripts_sheets_give()
		page.trees_give(g_page, adds = true)
		fonts_find()
		return
	}
}

// The sheet of a <link> in a shadow tree, for page.trees_give. What it imports is left out.
tree_link :: proc "contextless" (_: rawptr, link: html.Id) -> (text: string, number: int, said: charset.Encoding, ok: bool) {
	href, _ := html.attr(&g_page.d, link, "href")
	address: Address
	if !address_from(&address, href) {
		return
	}
	h := address_hash(address_text(&address))
	for &s, i in g_sheets[:g_sheet_count] {
		if s.shaded && s.hash == h {
			text, said, ok = sheet_text(&s)
			return text, i + 1, said, ok
		}
	}
	return
}

// Whether the same sheet follows once more. Some sites name one for each part of the page that wants it.
@(private = "file")
sheet_repeats :: proc "contextless" (number: int, media: string) -> bool {
	s := &g_sheets[number]
	for i in number + 1 ..< g_sheet_count {
		other := &g_sheets[i]
		if other.hash == s.hash && other.key == s.key && s.parent == 0 && other.parent == 0 {
			if node := html.find(&g_page.d, other.node); node != 0 {
				again, _ := html.attr(&g_page.d, node, "media")
				return again == media
			}
		}
	}
	return false
}

// What came for a sheet of its own address. Only what the server calls one, as another site could name a page here that
// is only for the user, and read it by what it makes of it.
// https://html.spec.whatwg.org/multipage/links.html#link-type-stylesheet
sheet_text :: proc "contextless" (s: ^Sheet) -> (text: string, said: charset.Encoding, ok: bool) {
	r := resource_of(s.key)
	if r == nil || r.state != .Done || r.type != .Css && !(r.type == .Unknown && r.part) {
		return
	}
	return string(resource_bytes(r)), r.charset, true
}

// What became of the sheet that a <link> names
@(private = "file")
sheet_state :: proc "contextless" (link: html.Id) -> type_of(dom.Picture{}.state) {
	href, _ := html.attr(&g_page.d, link, "href")
	address: Address
	if !address_from(&address, href) {
		return .Broken
	}
	hash := address_hash(address_text(&address)) // two trees can have the same one, and it is only in the list once
	for &s in g_sheets[:g_sheet_count] {
		if s.parent != 0 || s.hash != hash {
			continue
		}
		r := resource_of(s.key)
		if r != nil && r.state != .Done && r.state != .Failed {
			return .Waits
		}
		_, _, ok := sheet_text(&s)
		return .There if ok && r.status < 400 else .Broken
	}
	return .Waits if g_scripts.grown || g_scripts.dom != nil && (g_scripts.dom.sheets_due || g_scripts.dom.trees_due) else .Broken
}

// True if there is one more in the list now.
@(private = "file")
import_add :: proc "contextless" (by: int, reference, layer: string, layered: bool) -> bool {
	s := g_sheets[by] // with the layer that it is in itself
	address: Address
	base := sheet_address(by + 1)
	text, ok := url.resolve(address.bytes[:], base, reference)
	address.count = len(text)
	if !ok || !is_web(text) || s.depth == IMPORT_DEPTH || g_sheet_count == SHEETS_MOST {
		return false
	}
	h := address_hash(text)
	for other in g_sheets[:g_sheet_count] {
		if other.hash == h && other.parent == s.id {
			return false
		}
	}
	intrinsics.mem_copy(&g_sheets[by + 1], &g_sheets[by], (g_sheet_count - by) * size_of(Sheet))
	g_sheet_count += 1
	g_sheet_id += 1
	g_sheets[by] = {id = g_sheet_id, parent = s.id, depth = s.depth + 1, hash = h, node = s.node,
		layer = s.layer, layer_count = s.layer_count, layered = s.layered || layered}
	if n := int(s.layer_count); layer != "" && n + 1 + len(layer) <= len(s.layer) {
		one := &g_sheets[by]
		if n > 0 {
			one.layer[n] = '.'
			n += 1
		}
		one.layer_count = u8(n + copy(one.layer[n:], layer))
	}
	k := part_ask(address_text(&address), .Css)
	g_sheets[by].key = k
	return true
}

// What the addresses in a sheet are relative to. 0 is the page.
sheet_address :: proc "contextless" (number: int) -> string {
	if number > 0 && number <= g_sheet_count {
		if r := resource_of(g_sheets[number - 1].key); r != nil {
			return address_text(&r.url)
		}
	}
	return address_text(&g_base)
}

// Whether a list of words has this one, in any case.
word_in :: proc "contextless" (list, word: string) -> bool {
	for at := 0; at < len(list); {
		for at < len(list) && html.is_space(list[at]) {
			at += 1
		}
		from := at
		for at < len(list) && !html.is_space(list[at]) {
			at += 1
		}
		if html.same(list[from:at], word) {
			return true
		}
	}
	return false
}

// -- Parts in general --

// The address that something in the page leads to.
address_from :: proc "contextless" (a: ^Address, reference: string) -> bool {
	coded: Address
	meant := charset.query_encode(coded.bytes[:], reference, g_page.d.charset) or_return
	text, ok := url.resolve(a.bytes[:], address_text(&g_base), meant)
	a.count = len(text)
	return ok && is_web(text)
}

// Finds a part of the page, or asks for it. None if there is no room.
part_ask :: proc "contextless" (address: string, type: Type, mode := Mode.Plain) -> (k: Key) {
	safe: Address
	text := address
	// A safe page gets nothing over an open line. https://www.w3.org/TR/mixed-content/#category-upgradeable
	if html.same(address[:min(len(address), 7)], "http://") && html.same(page_address()[:min(len(page_address()), 8)], "https://") {
		address_set(&safe, "https://", address[7:])
		text = address_text(&safe)
	}
	found: bool
	if k, found = resource_find(text, mode); found {
		return
	}
	if type == .Picture && was_let_go(text) {
		return
	}
	k, found = resource_new(text, part = true)
	if found {
		r := &g_resources[k.index]
		r.type, r.mode, r.by = type, mode, page_key()
	}
	return
}

part_arrived :: proc "contextless" (k: Key) {
	r := resource_of(k)
	if r.call != 0 {
		return // calls_tell sees it
	}
	g_picture_news = true
	if scripts_use(k.index) {
		return // it runs when it is its turn
	} else if sheet_uses(k.index) {
		page_due(.Looks)
	} else if font_arrived(k) {
		return
	} else if r.state == .Done {
		picture_decode(r)
		if k == g_icon_key {
			icon_take(k)
		}
	}
}

// Gives up what the page before wanted.
parts_stop :: proc "contextless" () {
	for i in 1 ..< RESOURCES_MOST {
		r := &g_resources[i]
		if r.part && (r.state == .Waiting || r.state == .Asking || r.state == .Body) {
			resource_stop(i)
		}
	}
}

// After a reload those that went wrong have to come again, or all of them.
parts_forget :: proc "contextless" (all: bool) {
	for i in 1 ..< RESOURCES_MOST {
		if r := &g_resources[i]; r.part && (all || r.state == .Failed || r.status >= 400 || r.broken) {
			r.stale = true
		}
	}
}

// -- Pictures --

// Which picture an element, or a sheet, means: found once and then remembered.
@(private = "file")
Named :: struct {
	name:    u64,
	key:     Key,
	density: f32, // pixels of it for one of the page, or 0 if the page has just this one
}
@(private = "file")
g_named: [1024]Named
g_pixels: [^]u32
@(private = "file")
g_pixel_count: int // up to where they are in use
g_painting: bool // or it is only laid out
@(private = "file")
g_undecoded: Key
g_picture_news: bool // one came, or went wrong, or a sheet did, and scripts were not told yet
@(private = "file")
g_let_go: [256]u64 // addresses, by their hash
@(private = "file")
g_let_go_count: int
@(private = "file")
g_page_stamp: u64 // what was used after that was used by this page

pictures_open :: proc "contextless" () {
	g_pixels = ([^]u32)(ipc.memory_new(g_pixels_most * 4))
	g_pixels_plan = g_pixels_most
}

// Gives the pixels another size, for as long as a page needs the memory for its scripts. All pictures lose theirs, and are
// unpacked again when they are in sight.
pixels_resize :: proc "contextless" (most: int) {
	if most == g_pixels_most {
		return
	}
	moving_drop_all()
	for i in 1 ..< RESOURCES_MOST + VECTORS_MOST {
		if p := place_at(i); p != nil {
			p.size = {}
		}
	}
	if g_pixels != nil {
		ipc.memory_free(([^]u8)(g_pixels), g_pixels_most * 4)
	}
	g_pixel_count, g_pixels, g_pixels_most = 0, nil, 0
	for left := most; left >= 1 << 16 && g_pixels == nil; left /= 2 { // another program may have taken it meanwhile
		if g_pixels = ([^]u32)(memory_try(left * 4)); g_pixels != nil {
			g_pixels_most = left
		}
	}
}

pictures_forget :: proc "contextless" () {
	g_named = {}
	inlines_forget()
}

// All parts of the page may come again. After it was shown or scrolled.
parts_welcome :: proc "contextless" (new_page := false) {
	g_let_go_count = 0
	g_page_stamp = g_stamp if new_page else g_page_stamp
}

// Something has to make room. If this page uses it too, it stays away until the user scrolls: two that do not fit
// together would otherwise push each other out without end.
part_let_go :: proc "contextless" (index: int) {
	if r := &g_resources[index]; r.part && r.state != .Free && r.stamp > g_page_stamp {
		g_let_go[g_let_go_count % len(g_let_go)] = address_hash(address_text(&r.asked))
		g_let_go_count += 1
	}
}

was_let_go :: proc "contextless" (address: string) -> bool {
	hash := address_hash(address) if g_let_go_count > 0 else 0
	for h in g_let_go[:min(g_let_go_count, len(g_let_go))] {
		if h == hash {
			return true
		}
	}
	return false
}

// Whether it is in the picture of the window, or in the last one while that is made.
is_seen :: proc "contextless" (p: ^Place) -> bool {
	return p.seen != 0 && p.seen + 1 >= g_sight
}

// Which of two makes room for others: what is not in sight, and then what was not used for longest.
goes_first :: proc "contextless" (a, b: ^Place) -> bool {
	return a.stamp < b.stamp if is_seen(a) == is_seen(b) else is_seen(b)
}

// The window or the size of the page has changed, so another one of several can fit better.
sources_forget :: proc "contextless" () {
	for &slot in g_named {
		if slot.density != 0 {
			slot = {}
		}
	}
}

// For lib:web/page. Asks for what is painted and not there.
picture_of :: proc "contextless" (_: rawptr, ask: page.Picture_Ask) -> (p: page.Picture, ok: bool) {
	if ask.node != 0 && g_page.d.nodes[ask.node].tag == .Svg {
		p.surface, ok = inline_picture(ask)
		return
	}
	if ask.node != 0 && g_page.d.nodes[ask.node].tag == .Canvas {
		if g_scripts.dom == nil || g_scripts.state != .On {
			return
		}
		p.surface, p.whole = dom.canvas_surface(g_scripts.dom, ask.node)
		return p, p.whole.x > 0 && p.whole.y > 0
	}
	if ask.node != 0 && g_page.d.nodes[ask.node].tag == .Video {
		if g_scripts.dom == nil || g_scripts.state != .On {
			return
		}
		p.surface, p.whole, _ = dom.video_surface(g_scripts.dom, ask.node, looks = g_painting)
		return p, p.whole.x > 0
	}
	k, density := picture_find(ask.node, ask.url, ask.sheet, g_painting) or_return
	r := resource_of(k)
	if r != nil && g_painting {
		r.seen = g_sight
	}
	if r == nil || r.whole.x == 0 {
		return
	}
	if g_painting {
		g_stamp += 1
		r.stamp = g_stamp
		if r.vector {
			if ask.size != {} {
				p.surface, _ = vector_picture(k, ask.size)
			}
		} else if r.size.x == 0 && r.state == .Done && !r.broken && !was_let_go(address_text(&r.asked)) {
			g_undecoded = k // it had to make room for others
		}
		if r.moves {
			moving_seen(k)
		}
	}
	if r.size.x > 0 {
		p.surface = draw.surface(g_pixels[r.at:], r.size.x, r.size.x, r.size.y)
	}
	p.whole, p.loose = r.whole, r.loose
	if density != 1 {
		p.whole = {int(f32(r.whole.x) / density + 0.5), int(f32(r.whole.y) / density + 0.5)} // which can be nothing
	}
	return p, true
}

picture_find :: proc "contextless" (node: html.Id, address: string, sheet: int, asks: bool) -> (k: Key, density: f32, ok: bool) {
	density = 1
	name := u64(g_page.d.nodes[node].serial) << 32 | u64(node)
	if node == 0 {
		name = address_hash(address, u64(sheet) * 0x9E37_79B9_7F4A_7C15 + 1) | 1 << 63
	}
	slot := &g_named[(name ~ name >> 20) % len(g_named)]
	if slot.name == name && resource_of(slot.key) != nil {
		return slot.key, slot.density if slot.density != 0 else 1, true
	}
	reference, base := address, sheet_address(sheet)
	if node != 0 {
		tag := g_page.d.nodes[node].tag
		if tag != .Img && tag != .Input {
			return
		}
		reference, density = page.source_find(g_page, node) or_return
	}
	kept := f32(0)
	if node != 0 {
		if _, several := html.attr(&g_page.d, node, "srcset"); several || g_page.d.nodes[g_page.d.nodes[node].parent].tag == .Picture {
			kept = density
		}
	}
	if reference == "" {
		return
	}
	if strings.starts_fold(reference, "data:") {
		k = data_picture(reference) or_return
		slot^ = {name, k, kept}
		if r := resource_of(k); !r.tried {
			picture_decode(r)
		}
		return k, density, true
	}
	a, coded: Address
	if node != 0 { // what a sheet says is always in UTF-8
		reference = charset.query_encode(coded.bytes[:], reference, g_page.d.charset) or_return
	}
	text, fits := url.resolve(a.bytes[:], base, reference)
	a.count = len(text)
	if !fits || !is_web(text) {
		return
	}
	k, ok = resource_find(text)
	if !ok && asks {
		k = part_ask(text, .Picture)
		ok = resource_of(k) != nil
	}
	if ok {
		slot^ = {name, k, kept}
		if r := resource_of(k); r.state == .Done && !r.tried {
			picture_decode(r) // it was a page of its own before
		}
	}
	return
}

// What a script can know of the picture of an <img>. If it `asks`, it is fetched although nobody sees it.
picture_state :: proc "contextless" (img: html.Ref, asks: bool) -> (p: dom.Picture) {
	node := html.find(&g_page.d, img)
	if g_page.d.nodes[node].tag == .Link {
		p.state = sheet_state(node)
		return
	}
	k, density, ok := picture_find(node, "", 0, asks)
	r := resource_of(k)
	if !ok || r == nil {
		return
	}
	switch {
	case r.state == .Failed:              p.state = .Broken
	case r.state != .Done || !r.tried:    p.state = .Waits
	case r.whole.x == 0 && !r.loose:      p.state = .Broken
	case:
		p.state = .There
		p.width, p.height = int(f32(r.whole.x) / density + 0.5), int(f32(r.whole.y) / density + 0.5)
	}
	return
}

// The pixels of an <img> for a <canvas>. A script may only read those of its own site, and those that are in the page itself.
picture_pixels :: proc "contextless" (img: html.Ref) -> (s: draw.Surface, is_ours: bool) {
	k, _, ok := picture_find(html.find(&g_page.d, img), "", 0, true)
	r := resource_of(k)
	if !ok || r == nil || r.whole.x == 0 {
		return
	}
	if r.vector {
		spent := g_spent_us
		g_spent_us = 0 // that is for what is painted, and a script cannot try again
		s, _ = vector_picture(k, r.whole)
		g_spent_us = spent
	} else {
		if r.size.x == 0 && r.state == .Done && !r.broken {
			picture_decode(r) // it had to make room for others
		}
		if r.size.x > 0 {
			s = draw.surface(g_pixels[r.at:], r.size.x, r.size.x, r.size.y)
		}
	}
	from := address_text(&r.url)
	if strings.starts_fold(from, "data:") {
		return s, true
	}
	page, is_web_page := url.parse(page_address())
	to, is_whole := url.parse(from)
	return s, is_web_page && is_whole && !r.strayed && url.same_origin(page, to)
}

// Asks for the pictures that come into sight next.
pictures_ahead :: proc "contextless" (top, bottom: int) {
	for &o in page.outs(g_page) {
		if o.kind == .Picture {
			if r := page.rect_of(g_page, &o); int(r.y + r.h) >= top && int(r.y) <= bottom {
				picture_find(o.node, "", 0, true)
			}
		}
	}
}

// Whether a picture that is in sight has not come yet. The others are not asked for, so nobody can wait for them.
pictures_waiting :: proc "contextless" () -> bool {
	if !g_sight_ok || g_view.w <= 0 {
		return false
	}
	if g_fresh || g_due != .None {
		return true
	}
	pictures_ahead(g_scroll.y, g_scroll.y + g_view.h)
	for &r in g_resources[1:RESOURCES_MOST] {
		if r.part && r.type == .Picture && (r.state == .Waiting || r.state == .Asking || r.state == .Body) {
			return true
		}
	}
	return false
}

picture_waits :: proc "contextless" () -> bool {
	return g_undecoded != {}
}

// Unpacks one that was seen without its pixels. True if there was one.
picture_again :: proc "contextless" () -> bool {
	r := resource_of(g_undecoded)
	g_undecoded = {}
	if r == nil || r.size.x > 0 {
		return false
	}
	picture_decode(r)
	return r.size.x > 0
}

picture_decode :: proc "contextless" (r: ^Resource) {
	g_picture_news = true
	data := resource_bytes(r)
	known := r.whole
	r.tried = true
	r.moves = image.is_gif(data)
	if r.moves {
		moving_drop({intrinsics.ptr_sub(r, &g_resources[0]), r.serial}) // it begins anew
	}
	vector_room_drop() // both do not fit
	if svg.is_svg(data[:min(len(data), 512)]) {
		vector_open(r, data)
	} else if image.is_jpeg(data) {
		jpeg_shrink(r, data)
	} else {
		side := ICON_SIDE if resource_of(g_icon_key) == r else 0
		if side != 0 {
			r.seen = g_sight
		}
		head, error := image.header(data, side)
		r.broken = true
		if error == .None {
			r.whole = {head.width, head.height} // its place, also if it has to stay empty
		}
		// Unpacked as a whole, with three bytes for a pixel, or four if it has transparency
		pixels := head.width * head.height
		if error == .None && pixels * 4 + head.work > unpack_room() {
			moving_drop_all()
		}
		room := unpack_room()
		if error == .None && !memory_is_there(min(pixels * 4 + head.work, room) + 1 << 20) {
			memory_note()
		} else if error == .None && pixels * 3 + head.work <= room {
			p, _ := image.load_bytes(data, 0xFFFFFF, alpha = pixels * 4 + head.work <= room, side = side)
			if p.pixels != nil {
				if shrink_begin(r, p.width, p.height) {
					shrink_rows(r, &p, 0, p.height)
					r.broken = false
				} else {
					r.broken = is_seen(r) // or there may be room for it once it is in sight
				}
				image.drop(&p)
			}
		}
	}
	if known == {} && r.whole != {} {
		page_due(.Places)
	} else {
		view_due()
	}
}

@(private = "file")
g_row: [16384]u32
@(private = "file")
g_sum: [SIDE_MOST][4]u32
@(private = "file")
g_factor: int

@(private = "file")
jpeg_shrink :: proc "contextless" (r: ^Resource, data: []u8) {
	r.broken = true
	d := (^image.Jpeg_Decoder)(memory_try(size_of(image.Jpeg_Decoder)))
	if d == nil {
		memory_note()
		return
	}
	defer ipc.memory_free(([^]u8)(d), size_of(image.Jpeg_Decoder))
	p, error := image.jpeg_open(d, data)
	if error != .None {
		return
	}
	pixels := p.width * image.JPEG_BAND_ROWS
	band := ([^]u32)(memory_try(pixels * 4))
	if band == nil {
		memory_note()
		return
	}
	defer ipc.memory_free(([^]u8)(band), pixels * 4)
	if !shrink_begin(r, p.width, p.height) {
		r.broken = is_seen(r) // or there may be room for it once it is in sight
		return
	}
	for y := 0; y < p.height; {
		rows, _ := image.jpeg_band(d, band[:pixels])
		if rows == 0 { // what is missing stays clear
			break
		}
		for i in 0 ..< rows {
			row := band[i * p.width:][:p.width]
			for &c in row {
				c |= 0xFF00_0000
			}
			shrink_row(r, y + i, row)
		}
		y += rows
	}
	r.broken = false
}

// Makes room for a picture of that size, or for a smaller one if that is too much.
shrink_begin :: proc "contextless" (r: ^Resource, width, height: int) -> bool {
	r.whole = {width, height}
	r.size = {}
	f := shrink_factor(width, height)
	g_factor = f
	size := [2]int{(width + f - 1) / f, (height + f - 1) / f}
	pixels_take(r, size) or_return
	g_sum = {}
	return true
}

@(private = "file")
shrink_factor :: proc "contextless" (width, height: int) -> int {
	f := 1
	for (width + f - 1) / f > SIDE_MOST || ((width + f - 1) / f) * ((height + f - 1) / f) > ONE_MOST {
		f += 1
	}
	return f
}

// Puts some rows of a picture into the place that shrink_begin has made, and those that become one with them.
shrink_rows :: proc "contextless" (r: ^Resource, p: ^image.Picture, from, to: int) {
	f := shrink_factor(p.width, p.height)
	g_factor, g_sum = f, {}
	shape := image.shape_whole(p)
	for y in from / f * f ..< min((to + f - 1) / f * f, p.height) {
		image.shape_row(p, shape, y, g_row[:])
		shrink_row(r, y, g_row[:p.width])
	}
}

@(private = "file")
place_at :: proc "contextless" (i: int) -> ^Place { // nil: it has no pixels
	if i >= RESOURCES_MOST {
		v := &g_vectors[i - RESOURCES_MOST]
		return v if v.size.x > 0 else nil
	}
	r := &g_resources[i]
	return r if i > 0 && r.state != .Free && r.size.x > 0 else nil
}

// Gives one a new place, all clear. Others make room, but none that is in sight for one that is not.
pixels_take :: proc "contextless" (to: ^Place, size: [2]int) -> bool {
	to.size = {}
	need := size.x * size.y
	for {
		used := 0
		oldest: ^Place
		index := 0
		for i in 1 ..< RESOURCES_MOST + VECTORS_MOST {
			other := place_at(i)
			if other == nil {
				continue
			}
			used += other.size.x * other.size.y
			if oldest == nil || goes_first(other, oldest) {
				oldest, index = other, i
			}
		}
		if used + need <= g_pixels_most {
			break
		}
		if oldest == nil || is_seen(oldest) && !is_seen(to) {
			return false
		}
		if index < RESOURCES_MOST {
			part_let_go(index)
		}
		oldest.size = {}
	}
	if g_pixel_count + need > g_pixels_most {
		pixels_pack()
	}
	to.at, to.size = g_pixel_count, size
	g_pixel_count += need
	intrinsics.mem_zero(&g_pixels[to.at], need * 4)
	return true
}

// Moves all of them to the start, one behind the other.
@(private = "file")
pixels_pack :: proc "contextless" () {
	to, from := 0, 0
	for {
		next: ^Place
		for i in 1 ..< RESOURCES_MOST + VECTORS_MOST {
			r := place_at(i)
			if r != nil && r.at >= from && (next == nil || r.at < next.at) {
				next = r
			}
		}
		if next == nil {
			break
		}
		count := next.size.x * next.size.y
		from = next.at + count
		intrinsics.mem_copy(&g_pixels[to], &g_pixels[next.at], count * 4)
		next.at = to
		to += count
	}
	g_pixel_count = to
}

@(private = "file")
shrink_row :: proc "contextless" (r: ^Resource, y: int, row: []u32) {
	f := g_factor
	to := g_pixels[r.at + y / f * r.size.x:][:r.size.x]
	if f == 1 {
		copy(to, row)
		return
	}
	for c, x in row {
		alpha := c >> 24
		g_sum[x / f] += {(c >> 16 & 255) * alpha, (c >> 8 & 255) * alpha, (c & 255) * alpha, alpha}
	}
	if y % f != f - 1 && y != r.whole.y - 1 {
		return
	}
	for &c, x in to {
		s := &g_sum[x]
		if s[3] > 0 {
			count := u32(min(f, len(row) - x * f) * (y % f + 1))
			c = (s[3] / count) << 24 | (s[0] / s[3]) << 16 | (s[1] / s[3]) << 8 | s[2] / s[3]
		}
		s^ = {}
	}
}
