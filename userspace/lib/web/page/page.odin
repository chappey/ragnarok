#+vet !unused-procedures
/*
One page of the web in a window: its tree (lib:web/html), looks (lib:web/css) and places (lib:web/layout), drawn, and searched.
It has no network and no files; what it needs from there comes from the program that shows it. Services 64
*/
// [doc:services/64#64]
package page

import "lib:dsa"
import "lib:encoding/charset"
import "lib:draw/svg"
import "lib:web/css"
import "lib:draw/font"
import "lib:draw"
import "lib:web/html"
import "lib:web/layout"

Id :: html.Id

// Our choices: how much a page can have. Some 88 MiB of memory together. The standard of HTML in one
// page of 887 KB of text takes 15,000 styles and shows 300 KB
NODES_MOST     :: 120_000
ATTRS_MOST     :: 160_000
TEXT_BYTES     :: 12 << 20
SHOWN_BYTES    :: 2 << 20
SHEET_BYTES    :: 2304 << 10 // the largest that was found took 1690 KiB of it: cnn.com
SELECTORS_MOST :: 24_000
PARTS_MOST     :: 56_000
DECLS_MOST     :: 36_000
STYLES_MOST    :: 24_000
RARES_MOST     :: 12_000
BOXES_MOST     :: 40_000
ITEMS_MOST     :: 80_000
FRAGS_MOST     :: 80_000
OUTS_MOST      :: 80_000
FRAMES_MOST    :: 6_000

Page :: struct {
	using memory: Memory,
	type:     Type,
	parser:   html.Parser,
	d:        html.Document,
	c:        css.Sheets,
	framed:   Framed,
	l:        layout.Layout,
	pictures: Picture_Of,
	values:   html.Value, // what the controls show
	sends:    html.Value, // what they send, if that is not the same
	is_defined: proc "contextless" (user_ptr: rawptr, id: Id) -> bool, // whether a script made a class for this element, if not nil
	has_state:  proc "contextless" (user_ptr: rawptr, id: Id, name: string) -> bool, // whether that class gave it this state
	has_flaw:   proc "contextless" (user_ptr: rawptr, id: Id) -> bool, // whether a script says that something is wrong with what it holds
	defined_user_ptr: rawptr, // for all three
	trees:    Trees, // for the program to set after `load`
	style_rounds: u32, // how often all sheets were given anew
	tops:     [TOPS_MOST]html.Ref, // the top layer: what a script shows above all else, the last one in front
	top_count: int,
	user_ptr: rawptr,
	using pointed: Pointed,
	caret:    int, // where one types in what it holds
	marks:    [MARKS_MOST]Mark, // what is selected or found
	mark_count: int,
	view:     layout.Rect, // the part of the page in the window
	looks:    int, // how often something can have got to another place
	rolled:   html.Ref, // the last box that was scrolled, for whoever tells a script and takes it out
	scrolls:  [SCROLLS_MOST]Scroll,
	corner_count: int,
	in_group: bool,
	group_used: int, // pixels of `group` that hold what is drawn aside around this
	group_depth: int,
	layers:   dsa.Arena, // over what is free behind `outs`, while something is painted: see filter.odin
	covers:   bool, // only the shape of a Filter in the list is drawn, in white
	enlarged: u16, // a Filtered frame whose region is cut once it has been enlarged, see region_seen
	pieces:   [PIECES_MOST]Piece, // see scene.odin
	piece_count: int,
	spread:   int, // pixels that were blurred for shadows of text in this painting
	shadows:  Text_Shadows,
	text_ground: Text_Ground,
	window:   draw.Rect, // what is drawn into
	gradient: css.Gradient, // the one in `table`
	gradient_sharp: bool, // it changes faster than the steps of the table, which is not used then
	table_from, table_step: f32,
	table:    [TABLE_MOST]u32,
	shapes:   [SHAPES_MOST]css.Pick, // the pictures from files that are shapes of floats, for shapes_ask
	shape_count: int,
	places_due: bool, // an attribute changed that the layout reads
	colors_due: bool, // something looks different since the last `restyle`
	has_page: bool,
}

MARKS_MOST :: 2048 // our choice

// A part of the text, by its place in the list of what is drawn
Mark :: struct {
	out:      u32,
	from, to: u32,
	color:    u32,
}

@(private)
Memory :: struct {
	nodes:     [NODES_MOST]html.Node,
	attrs:     [ATTRS_MOST]html.Attr,
	text:      [TEXT_BYTES]u8,
	sheets:    [SHEET_BYTES]u8,
	selectors: [SELECTORS_MOST]css.Selector,
	parts:     [PARTS_MOST]css.Part,
	signs:     [SELECTORS_MOST]u64,
	decls:     [DECLS_MOST]css.Decl,
	names:     [css.SIFT_WORDS]u64,
	restyled:  [3 * ((NODES_MOST + 63) / 64)]u64,
	styles:    [STYLES_MOST]css.Style,
	rares:     [RARES_MOST]css.Rare,
	tints:     [4096]css.Tint,
	calcs:     [8192]css.Calc_Text,
	calcs_bytes: [512 << 10]u8,
	scopes:    [4096]css.Scope,
	customs:   [8192]css.Custom,
	transitions: [css.TRANSITIONS_MOST]css.Transitions,
	starts:    [css.STARTS_MOST]css.Start,
	starts_bytes: [css.STARTS_BYTES]u8,
	boxes:     [BOXES_MOST]layout.Box,
	items:     [ITEMS_MOST]layout.Item,
	frags:     [FRAGS_MOST]layout.Frag,
	outs:      [OUTS_MOST]layout.Out,
	floats:    [2048]layout.Float,
	edges:     [16 << 10]css.Edge,
	columns:   [128 << 10]f32,
	waiting:   [4096]u32,
	frames:    [FRAMES_MOST]layout.Frame,
	strips:    [512]layout.Strip,
	slices:    [8192]layout.Slice,
	views:     [8192]layout.View,
	gaps:      [2048]layout.Gaps,
	spots:     [32 << 10]layout.Spot,
	seen:      [FRAMES_MOST]Seen,
	group:     [2][GROUP_PIXELS]u32,
	corners:   [CORNER_PIXELS]u32,
	shown:     [SHOWN_BYTES]u8,
}

// Without a bold one, letters are drawn twice to be bold; the fixed one also stands in for the other two.
Font_Files :: struct {
	regular, bold: [css.Family][]u8,
}

// Memory that is all zero becomes a page. If it `sifts`, rules are left out that nothing in the page can have, and whoever
// changes the page or its styles has to ask `lacks_rules` after that.
open :: proc "contextless" (p: ^Page, files: ^Font_Files, sifts := false) -> bool {
	for family in css.Family {
		file := files.regular[family]
		p.type.fonts[family] = font.open(file if file != nil else files.regular[.Mono]) or_return
		if files.bold[family] != nil {
			if bold, ok := font.open(files.bold[family]); ok {
				p.type.bold[family] = bold
				p.type.has_bold += {family}
			}
		}
	}
	css.marks_open(&p.c, p.restyled[:])
	p.c.signs = p.memory.signs[:]
	p.d.nodes, p.d.attrs, p.d.bytes = p.nodes[:], p.attrs[:], p.text[:]
	if html.compact_bytes(&p.d) > size_of(p.group) {
		return false
	}
	c := &p.c
	c.bytes, c.selectors, c.parts, c.decls = p.sheets[:], p.selectors[:], p.parts[:], p.decls[:]
	c.is_state, c.has_state, c.letters, c.user_ptr = is_state, has_state, letters, p
	p.type.sheets = c
	if sifts {
		css.sift_open(c, p.names[:])
	}
	c.styles, c.rares, c.tints, c.scopes, c.customs = p.styles[:], p.rares[:], p.tints[:], p.scopes[:], p.customs[:]
	c.calcs, c.calcs_bytes = p.calcs[:], p.calcs_bytes[:]
	c.transitions, c.starts, c.starts_bytes = p.transitions[:], p.starts[:], p.starts_bytes[:]
	l := &p.l
	l.d, l.c, l.user_ptr = &p.d, &p.c, p
	l.measure, l.metrics, l.picture_size, l.values = measure, metrics, picture_size, values
	l.boxes, l.items, l.frags, l.outs, l.floats = p.boxes[:], p.items[:], p.frags[:], p.outs[:], p.floats[:]
	l.edges, l.picture_edges = p.edges[:], picture_edges
	l.columns, l.waiting, l.frames, l.texts = p.columns[:], p.waiting[:], p.frames[:], p.shown[:]
	l.strips, l.slices, l.views = p.strips[:], p.slices[:], p.views[:]
	l.gaps, l.spots = p.gaps[:], p.spots[:]
	return true
}

// With `scripts` it is `read_on` that reads.
load :: proc "contextless" (p: ^Page, data: []u8, said := charset.Encoding.Unknown, scripts := false) {
	p.mark_count, p.pointed, p.top_count = 0, {}, 0
	p.l.out_count, p.l.kept_count = 0, 0
	p.scrolls = {}
	p.places_due, p.colors_due = false, false
	p.is_defined, p.has_state, p.has_flaw, p.defined_user_ptr, p.trees = nil, nil, nil, nil, {}
	p.c.scripts = scripts
	css.empty(&p.c, &p.d) // of what the page before had, as a script can ask for selectors before there are styles
	html.parse(&p.parser, &p.d, data, said, scripts)
	p.has_page = true
}

// Up to a <script> that is to be run then, or to the end of the page: then it is 0.
read_on :: proc "contextless" (p: ^Page) -> Id {
	script := html.parse_on(&p.parser)
	if p.c.is_made { // It was already shown, and what came is all over it.
		p.c.is_made, p.places_due = false, true
	}
	return script
}

// The sheets of the page follow, with css.sheet_add, and then `lay`.
style_begin :: proc "contextless" (p: ^Page, width, height: int, zoom := f32(1)) {
	p.style_rounds += 1
	css.begin(&p.c, &p.d, f32(width), f32(height), zoom)
	p.l.width, p.l.height = f32(width), f32(height)
}

// For a window or a zoom that is another one. False if the sheets have to be given again, from `style_begin` on.
resize :: proc "contextless" (p: ^Page, width, height: int, zoom := f32(1)) -> bool {
	css.resize(&p.c, f32(width), f32(height), zoom) or_return
	p.l.width, p.l.height = f32(width), f32(height)
	return true
}

// Something came into the page since the sheets were given that they can have rules for. They have to be given again,
// from `style_begin` on. Ask it after `style` and `restyle`.
lacks_rules :: proc "contextless" (p: ^Page) -> bool {
	return css.lacks_rules(&p.c)
}

lay :: proc "contextless" (p: ^Page, top := Id(0)) {
	style(p)
	lay_again(p, top)
}

// All of the looks, but not where anything is
style :: proc "contextless" (p: ^Page) {
	css.styles_make(&p.c)
}

// Only the places anew, for pictures that have come. What was drawn and named nodes is gone then, so this is where those
// that were freed make room: whoever else keeps one has an html.Ref.
lay_again :: proc "contextless" (p: ^Page, top := Id(0)) {
	if html.is_loose(&p.d) { // nothing is painted now, so there is room for its tables
		html.compact(&p.d, ([^]u8)(&p.group)[:size_of(p.group)], nil if p.parser.over else &p.parser)
	}
	p.shape_count = 0
	p.l.tops = p.tops[:p.top_count]
	layout.page_lay(&p.l, top)
	p.places_due = false
	if p.parser.over { // or it can still name some
		html.places_reuse(&p.d)
	}
	p.mark_count = 0
	p.looks += 1
	look(p, p.view)
}

outs :: proc "contextless" (p: ^Page) -> []layout.Out {
	return p.outs[:p.l.out_count]
}

@(private)
measure :: proc "contextless" (user_ptr: rawptr, s: ^css.Style, text: string) -> f32 {
	return f32(text_wide(&(^Page)(user_ptr).type, s, text)) / 64
}

// For the units that a font says. The widths and the line are as the text of the page has them, which is only as large as a whole number.
@(private)
letters :: proc "contextless" (user_ptr: rawptr, family: css.Family, own: css.Own_Font, size: f32) -> (m: css.Letter_Sizes) {
	own := own
	size := size * own.size if .Size in own.has else size
	if size < 0.5 { // as is_hidden has it
		return
	}
	f := &(^Page)(user_ptr).type.fonts[family]
	ascent, descent := reach_of(f, face_size(size), reach_said(&own, size))
	over, under := css.line_gaps(family, &own, size)
	m.line = ascent + descent + over + under
	m.high = size * f32(f.x_height) / f32(f.units_per_em) if f.x_height > 0 else size / 2
	m.capital = size * f32(f.cap_height if f.cap_height > 0 else f.ascent) / f32(f.units_per_em)
	m.wide = size / 2
	if zero := font.glyph_find(f, '0'); zero != 0 {
		m.wide = f32(font.advance(f, zero, face_size(size))) / 64
	}
	m.is_come = family in (^Page)(user_ptr).type.is_own
	m.full = size
	if water := font.glyph_find(f, '水'); water != 0 {
		m.full = f32(font.advance(f, water, face_size(size))) / 64
	}
	return
}

@(private)
metrics :: proc "contextless" (user_ptr: rawptr, s: ^css.Style) -> (ascent, descent: f32) {
	if is_hidden(s) {
		return
	}
	f := face_of(&(^Page)(user_ptr).type, s)
	return f.ascent, f.descent
}

@(private)
values :: proc "contextless" (user_ptr: rawptr, node: Id) -> (value: string, ok: bool) {
	p := (^Page)(user_ptr)
	if p.values == nil {
		return
	}
	return p.values(p.user_ptr, node)
}

@(private)
picture_size :: proc "contextless" (user_ptr: rawptr, node: Id) -> (w, h: f32, loose, ok: bool) {
	p := (^Page)(user_ptr)
	if p.d.nodes[node].tag == .Svg {
		size := svg_box(p, node) or_return
		return size.x, size.y, true, true
	}
	s := node_picture(p, {node = node}) or_return
	zoom := p.c.zoom * p.styles[p.d.nodes[node].user].zoom
	return f32(s.whole.x) * zoom, f32(s.whole.y) * zoom, svg.is_shape(s.loose), s.whole.x > 0 && s.whole.y > 0
}

// -- What is where --

// The last thing drawn at a place of the page that does not let the pointer through
// https://www.w3.org/TR/css-ui-4/#pointer-events-control. With `backs` also what is not drawn because it hides its back.
out_at :: proc "contextless" (p: ^Page, x, y: f32, backs := false) -> (out: int, ok: bool) {
	list := outs(p)
	frame := u16(0)
	at, there := local(p, 0, {x, y}, backs)
	for i := len(list) - 1; i >= 0; i -= 1 {
		o := &list[i]
		if o.frame != frame {
			frame = o.frame
			at, there = local(p, frame, {x, y}, backs)
		}
		if there && at.x >= o.x && at.x < o.x + o.w && at.y >= o.y && at.y < o.y + o.h && clips_show(p, frame, {x, y}) {
			if (o.node != 0 || o.kind == .Text) && o.kind != .Bars && o.kind != .Filter && p.styles[o.style].word[.Pointer_Events] != .None && !is_inert(p, o.node) {
				return i, true
			}
		}
	}
	return
}

// Whether a node is in a part of the page that takes neither clicks nor the keyboard.
// https://html.spec.whatwg.org/multipage/interaction.html#the-inert-attribute
is_inert :: proc "contextless" (p: ^Page, node: Id) -> bool {
	for at := node; at != 0; at = html.flat_parent(&p.d, at) {
		if _, ok := html.attr(&p.d, at, "inert"); ok {
			return true
		}
	}
	return false
}

// The link around a node, or 0
link_of :: proc "contextless" (p: ^Page, node: Id) -> Id {
	for at := node; at != 0; at = html.flat_parent(&p.d, at) {
		if n := &p.d.nodes[at]; n.kind == .Element && n.tag == .A {
			if _, ok := html.attr(&p.d, at, "href"); ok {
				return at
			}
		}
	}
	return 0
}

// The byte of a text that is at a place
byte_at :: proc "contextless" (p: ^Page, out: int, at: [2]f32) -> int {
	line := layout.in_line(&p.outs[out])
	o, x := &line, layout.at_line(p.outs[out].run, at).x
	s := &p.styles[o.style]
	want := int((x - o.x if !o.turned else o.x + o.w - x) * 64)
	pen := 0
	w := writing_of(&p.type, s)
	for at := 0; at < len(o.text); {
		from := at
		c, l := letter_next(&p.type, &w, o.text, &at)
		wide := int(o.w * 64) if c == '\t' else l.wide
		if l.count == 0 || from > 0 && layout.hangs(c) { // the place is not between a letter and a sign on it
			pen += wide
			continue
		}
		if pen + wide / 2 > want {
			return from
		}
		pen += wide
	}
	return len(o.text)
}

// Where the next part of a text is that has some of these of its bytes, as seen from the corner of the page. out is where to
// go on. If the layout has changed the text, as for its letters or spaces, it is all of the part.
text_place :: proc "contextless" (p: ^Page, id: Id, from, to: int, out: ^int) -> (r: layout.Rect, ok: bool) {
	text := html.text_of(&p.d, p.d.nodes[id].text)
	for ; out^ < p.l.out_count; out^ += 1 {
		o := &p.outs[out^]
		if o.kind != .Text || o.node != id {
			continue
		}
		first := int(uintptr(raw_data(o.text)) - uintptr(raw_data(text)))
		r = rect_of(p, o)
		out^ += 1
		if first < 0 || first + len(o.text) > len(text) {
			return r, true
		}
		a, b := clamp(from - first, 0, len(o.text)), clamp(to - first, 0, len(o.text))
		if a < b || from == to && from >= first && from <= first + len(o.text) {
			s := &p.styles[o.style]
			before, wide := f32(part_wide(&p.type, s, o, 0, a)) / 64, f32(part_wide(&p.type, s, o, a, b)) / 64
			if o.run == .Across {
				r.x, r.w = r.x + (r.w - before - wide if o.turned else before), wide
			} else {
				r.y, r.h = r.y + (r.h - before - wide if o.turned != (o.run == .Up) else before), wide
			}
			return r, true
		}
		out^ -= 1
	}
	return {}, false
}

// The text nearest to a place, for selecting
text_near :: proc "contextless" (p: ^Page, x, y: f32) -> (out, byte: int, ok: bool) {
	best := f32(1e30)
	for &o, i in outs(p) {
		if o.kind != .Text {
			continue
		}
		r := rect_of(p, &o)
		dx := max(r.x - x, x - r.x - r.w, 0)
		dy := max(r.y - y, y - r.y - r.h, 0)
		if away := dx + dy * 20 if o.run == .Across else dx * 20 + dy; away < best {
			best, out, ok = away, i, true
		}
	}
	if ok {
		o := &p.outs[out]
		r := rect_of(p, o)
		byte = byte_at(p, out, {x - r.x + o.x, y - r.y + o.y})
	}
	return
}

// Where an element with that name begins. https://html.spec.whatwg.org/multipage/browsing-the-web.html#find-a-potential-indicated-element
place_of :: proc "contextless" (p: ^Page, name: string) -> (y: f32, ok: bool) {
	node := html.named(&p.d, name)
	if node == 0 {
		for at := html.ROOT; at != 0; at = html.following(&p.d, at) {
			if p.d.nodes[at].tag == .A {
				if value, _ := html.attr(&p.d, at, "name"); value == name && name != "" {
					node = at
					break
				}
			}
		}
	}
	if node == 0 {
		return
	}
	// The first box or text of it, or of what comes after it if it is empty
	for box in p.boxes[1:p.l.box_count] {
		if box.node == node {
			r := layout.Rect{box.x, box.y, box.w, box.h}
			for at := box.parent; at != 0; at = p.boxes[at].parent {
				r.x += p.boxes[at].x
				r.y += p.boxes[at].y
			}
			return reveal(p, p.boxes[box.parent].frame, r).y, true
		}
	}
	for &o in outs(p) {
		for at := o.node; at != 0; at = p.d.nodes[at].parent {
			if at == node {
				return reveal(p, o.frame, {o.x, o.y, o.w, o.h}).y, true
			}
		}
	}
	for at := html.following(&p.d, node); at != 0; at = html.following(&p.d, at) {
		for &o in outs(p) {
			if o.node == at {
				return reveal(p, o.frame, {o.x, o.y, o.w, o.h}).y, true
			}
		}
	}
	return
}
