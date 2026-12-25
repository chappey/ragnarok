package tests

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
