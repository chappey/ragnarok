package tests

import "core:fmt"
import "core:reflect"
import "core:testing"
import "lib:css"
import "lib:draw"
import "lib:html"
import "lib:page"

// A page as `browse` has it, with its real fonts

PAGE_WIDE :: 320
PAGE_HIGH :: 240

page_new :: proc() -> ^page.Page {
	files := page.Font_Files {
		regular = #partial {
			.Mono  = #load("../userspace/lib/font/JetBrainsMono-Regular.ttf"),
			.Sans  = #load("../userspace/lib/font/LiberationSans-Regular.ttf"),
			.Serif = #load("../userspace/lib/font/LiberationSerif-Regular.ttf"),
		},
		bold    = #partial {
			.Sans  = #load("../userspace/lib/font/LiberationSans-Bold.ttf"),
			.Serif = #load("../userspace/lib/font/LiberationSerif-Bold.ttf"),
		},
	}
	p := new(page.Page)
	is_open := page.open(p, &files)
	assert(is_open)
	return p
}

page_read :: proc(p: ^page.Page, text: string, sheet := "") {
	page.load(p, transmute([]u8)text)
	page.style_begin(p, PAGE_WIDE, PAGE_HIGH)
	css.sheet_add(&p.c, sheet)
	page.lay(p)
}

// What was drawn names nodes until the next layout, and the pointer, the keyboard and boxes that were scrolled do so for
// longer. None of them may find what has the place of a freed node later.
@(test)
page_forgets_what_was_freed :: proc(t: ^testing.T) {
	p := page_new()
	defer free(p)
	d := &p.d
	pixels := make([]u32, PAGE_WIDE * PAGE_HIGH, context.temp_allocator)
	paint :: proc(p: ^page.Page, pixels: []u32) {
		page.paint(p, draw.surface(raw_data(pixels), PAGE_WIDE, PAGE_WIDE, PAGE_HIGH), 0, 0)
	}
	page_read(p, `<div id=a><input id=i value=x><p>text <a href=x>link</a></p><img src=y></div><p>rest`,
		"#a { overflow: auto; height: 30px } p { height: 100px } :focus, :hover, :active { color: red }")
	box, field := html.named(d, "a"), html.named(d, "i")
	page.point(p, field, .Focus)
	page.point(p, field, .Hover)
	page.point(p, field, .Active)
	testing.expect(t, page.focused(p) == field && page.is_there(p, field))
	testing.expect(t, page.scroll_at(p, 12, 12, {0, 40}))
	scrolled :: proc(p: ^page.Page) -> (count: int) {
		for one in p.scrolls {
			count += int(html.find(&p.d, one.node) != 0 && one.at != {})
		}
		return
	}
	testing.expect(t, scrolled(p) == 1)
	paint(p, pixels)

	html.unlink(d, field)
	testing.expect(t, page.focused(p) == field && !page.is_there(p, field))
	html.tree_free(d, field)
	html.tree_free(d, box)
	testing.expect(t, page.focused(p) == 0 && scrolled(p) == 0)
	early := html.element_new(d, "input")
	testing.expect(t, early != field && early != box) // what was drawn still names those
	paint(p, pixels)
	for y := 0; y < PAGE_HIGH; y += 3 {
		if out, ok := page.out_at(p, 20, f32(y)); ok {
			page.link_of(p, p.outs[out].node)
			page.point(p, p.outs[out].node, .Hover)
		}
	}
	page.restyle(p, 0)

	page.lay(p)
	reused := false
	for _ in 0 ..< 12 { // in the places of all that was in the box
		made := html.element_new(d, "input")
		reused |= made == field || made == box
		html.link(d, made, d.body, 0)
	}
	testing.expect(t, reused)
	testing.expect(t, page.focused(p) == 0 && scrolled(p) == 0)
	for id := html.ROOT; id != 0; id = html.following(d, id) {
		if d.nodes[id].kind == .Element {
			testing.expect(t, !page.is_state(p, id, .Focus) && !page.is_state(p, id, .Active))
		}
	}
	page.lay(p)
	paint(p, pixels)

	// Texts that were changed often leave room again, and the page shows the last one.
	text := html.text_new(d, "")
	html.link(d, text, d.body, 0)
	long: [4096]u8
	for i in 0 ..< 4000 {
		for &c in long {
			c = 'a' + u8(i % 26)
		}
		testing.expect(t, html.text_set(d, text, string(long[:])))
		if i % 50 == 0 {
			page.lay(p)
			testing.expect(t, html.text_of(d, d.nodes[text].text) == string(long[:]))
		}
	}
	testing.expect(t, !d.cut)
	free_all(context.temp_allocator)
}

// -- Two ways to the same looks --

// What two pages with the same tree show has to be the same, but not the numbers of their tables. Says what is not.
page_differs :: proc(a, b: ^page.Page) -> string {
	for id := html.ROOT; id != 0; id = html.following(&a.d, id) {
		one, other := a.d.nodes[id].user, b.d.nodes[id].user
		if (one == 0) != (other == 0) {
			return fmt.tprintf("node %d %s has a style in one only: %d and %d", id, html.name_of(&a.d, id), one, other)
		}
		if what := style_differs(&a.c, &b.c, one, other); what != "" {
			return fmt.tprintf("node %d %s: %s", id, html.name_of(&a.d, id), what)
		}
	}
	if a.l.box_count != b.l.box_count || a.l.out_count != b.l.out_count || a.l.frame_count != b.l.frame_count || a.l.page_height != b.l.page_height || a.l.ground != b.l.ground {
		return fmt.tprintf("%d boxes, %d outs and %f high, or %d, %d and %f", a.l.box_count, a.l.out_count, a.l.page_height, b.l.box_count, b.l.out_count, b.l.page_height)
	}
	for i in 1 ..< a.l.box_count {
		one, other := a.boxes[i], b.boxes[i]
		one.style, other.style = 0, 0
		if one != other {
			return fmt.tprintf("box %d of node %d", i, one.node)
		}
	}
	for i in 0 ..< a.l.out_count {
		one, other := a.outs[i], b.outs[i]
		if what := style_differs(&a.c, &b.c, one.style, other.style); what != "" {
			return fmt.tprintf("what is drawn at %d, of node %d: %s", i, one.node, what)
		}
		one.style, other.style = 0, 0
		if one != other {
			return fmt.tprintf("what is drawn at %d, of node %d", i, one.node)
		}
	}
	return ""
}

style_differs :: proc(a, b: ^css.Sheets, one, other: u32) -> string {
	if one == 0 || other == 0 {
		return "" if one == other else "one of them has none"
	}
	s, t := a.styles[one], b.styles[other]
	if s.letter != 0 && t.letter != 0 {
		if what := style_differs(a, b, one + u32(s.letter), other + u32(t.letter)); what != "" {
			return fmt.tprintf("letter: %s", what)
		}
	}
	if (s.letter != 0) != (t.letter != 0) {
		return "letter"
	}
	for pair in ([2][2]u32{{s.before, t.before}, {s.after, t.after}}) {
		if what := style_differs(a, b, pair[0], pair[1]); what != "" {
			return fmt.tprintf("before or after: %s", what)
		}
	}
	for i in 0 ..< 2 {
		if (s.near[i] != 0) != (t.near[i] != 0) || s.near[i] != 0 && a.containers[s.near[i]].node != b.containers[t.near[i]].node {
			return "near"
		}
	}
	if s.quotes > 1 && t.quotes > 1 {
		if css.text_of(a, a.quotes[s.quotes]) != css.text_of(b, b.quotes[t.quotes]) {
			return "quotes"
		}
		s.quotes, t.quotes = 0, 0
	}
	if (s.rare != 0) != (t.rare != 0) {
		return "rare"
	}
	r, u := a.rares[s.rare], b.rares[t.rare]
	r.container, u.container = 0, 0
	if what := fields_differ(a, b, &r, &u); what != "" {
		return what
	}
	s.near, t.near, s.before, t.before, s.after, t.after, s.letter, t.letter = {}, {}, 0, 0, 0, 0, 0, 0
	s.scope, t.scope, s.rare, t.rare = 0, 0, 0, 0
	return fields_differ(a, b, &s, &t)
}

// Compares two structures of lib:css, and what is a place in a sheet by its text.
fields_differ :: proc(a, b: ^css.Sheets, one, other: ^$T) -> string {
	for field in reflect.struct_fields_zipped(T) {
		x := any{rawptr(uintptr(one) + field.offset), field.type.id}
		y := any{rawptr(uintptr(other) + field.offset), field.type.id}
		same := false
		if spans := (^css.Span)(x.data); field.type.id == css.Span {
			same = css.text_of(a, spans^) == css.text_of(b, (^css.Span)(y.data)^)
		} else if field.type.id == [4]css.Span {
			same = true
			for i in 0 ..< 4 {
				same &&= css.text_of(a, ([^]css.Span)(x.data)[i]) == css.text_of(b, ([^]css.Span)(y.data)[i])
			}
		} else {
			same = reflect.equal(x, y, true)
		}
		if !same {
			return fmt.tprintf("%s: %v and %v", field.name, x, y)
		}
	}
	return ""
}

// A window of another size reads the sheets again only if another part of them counts, and looks as if it always did.
// https://www.w3.org/TR/mediaqueries-4/#mq-list
@(test)
page_keeps_sheets_for_another_window :: proc(t: ^testing.T) {
	SHEET :: `
		p { margin: 1em; width: 50vw; border: 2px solid; font-size: 3vh }
		@media (max-width: 300px) { p { color: red; padding: 1px } @media (max-height: 200px) { p { padding: 9px } } }
		@media (min-width: 30em) { b { color: blue } }
		div { container-type: inline-size; width: 80% } @container (width > 200px) { i { font-size: 2em; width: 10cqw } }
		p::before { content: 'x'; margin-left: 1vmax }`
	TEXT :: "<p>one<b>two</b></p><div><i>three</i><p>four</div>"
	a, b := page_new(), page_new()
	defer free(a)
	defer free(b)
	read :: proc(p: ^page.Page, w, h: int, zoom: f32) {
		page.style_begin(p, w, h, zoom)
		if css.sheet_fits(&p.c, "(min-width: 100px)") {
			css.sheet_add(&p.c, SHEET)
		}
	}
	page.load(a, transmute([]u8)string(TEXT))
	page.load(b, transmute([]u8)string(TEXT))
	read(a, 320, 240, 1)
	dice: Dice
	kept, anew := 0, 0
	for _ in 0 ..< 600 {
		w, h, zoom := 60 + roll(&dice, 600), 100 + roll(&dice, 300), f32(1 + roll(&dice, 3)) / 2
		if page.resize(a, w, h, zoom) {
			kept += 1
		} else {
			read(a, w, h, zoom)
			anew += 1
		}
		page.lay(a)
		read(b, w, h, zoom)
		page.lay(b)
		what := page_differs(a, b)
		if what != "" {
			testing.expectf(t, false, "%d x %d at %f: %s", w, h, zoom, what)
			return
		}
		free_all(context.temp_allocator)
	}
	testing.expectf(t, kept > 100 && anew > 100, "%d and %d", kept, anew)
}
