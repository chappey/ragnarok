package tests

import "core:fmt"
import "core:reflect"
import "core:slice"
import "core:strings"
import "core:testing"
import "lib:css"
import "lib:draw"
import "lib:html"
import "lib:page"

// A page as `browse` has it, with its real fonts

PAGE_WIDE :: 320
PAGE_HIGH :: 240

page_new :: proc(sifts := false) -> ^page.Page {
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
	is_open := page.open(p, &files, sifts)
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

// What lets the pointer through leaves it to what is below, and nothing in an inert part gets it.
@(test)
page_lets_the_pointer_through :: proc(t: ^testing.T) {
	SHEET :: "body { margin: 0 } a { display: block; height: 40px } .over { position: absolute; left: 0; top: 0; width: 100px; height: 40px; background: red }"
	p := page_new()
	defer free(p)
	for c in ([][2]string{
		{"<a id=a href=x>a</a><div class=over></div>", ""}, {"<a id=a href=x>a</a><div class=over style='pointer-events:none'></div>", "a"},
		{"<a id=a href=x>a</a><div class=over style='pointer-events:none'><b style='display:block;height:40px'>b</b></div>", "a"}, // inherited
		{"<a id=a href=x>a</a><div class=over style='pointer-events:none'><a id=b href=y style='pointer-events:auto'>b</a></div>", "b"},
		{"<a id=a href=x style='pointer-events:none'>a</a>", ""}, {"<a id=a href=x style='pointer-events:none'><b style='pointer-events:all'>a</b></a>", "a"},
		{"<a id=a href=x style='pointer-events:none;pointer-events:other'>a</a>", ""},
		{"<div inert><a id=a href=x style='pointer-events:auto'>a</a></div>", ""}, {"<a id=a href=x>a</a><div class=over inert></div>", "a"},
	}) {
		page_read(p, strings.concatenate({"<!DOCTYPE html><body>", c[0]}, context.temp_allocator), SHEET)
		found := ""
		if out, ok := page.out_at(p, 3, 12); ok {
			found, _ = html.attr(&p.d, page.link_of(p, p.outs[out].node), "id")
		}
		testing.expectf(t, found == c[1], "%s: %q", c[0], found)
	}
	// Such a change needs no new layout.
	page_read(p, "<!DOCTYPE html><body><a id=a href=x>a</a>", SHEET + " .k { pointer-events: none }")
	link := html.named(&p.d, "a")
	testing.expect(t, html.attr_set(&p.d, link, "class", "k") && page.attr_changed(p, link, "class", ""))
	testing.expect(t, page.restyle(p, 0) == .Colors)
	if out, ok := page.out_at(p, 3, 12); ok {
		testing.expect(t, page.link_of(p, p.outs[out].node) == 0)
	}
}

// -- Two ways to the same looks --

// What two pages with the same tree show has to be the same, but not the numbers of their tables. Says what is not.
page_differs :: proc(a, b: ^page.Page) -> string {
	for id := html.ROOT; id != 0; id = html.all_following(&a.d, id) {
		if a.d.nodes[id].kind == .Fragment { // that has the list of its sheets
			continue
		}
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

// -- Styles after a change --

g_typed_in: map[html.Id]string // what controls hold, for both pages

typed_value :: proc "contextless" (_: rawptr, node: html.Id) -> (value: string, ok: bool) {
	context = {}
	return g_typed_in[node]
}

compound_make :: proc(dice: ^Dice, b: ^strings.Builder, depth: int) {
	tags := [?]string{"div", "p", "b", "i", "a", "li", "input", "span", "*"}
	parts := [?]string {
		".a", ".b", ".c", ".d", ".A", "#x", "#y", "[title]", "[title=u]", "[class~=a]", "[data-k^=v]", ":hover", ":hover", ":focus", ":active", ":focus-within",
		":checked", ":disabled", ":enabled", ":placeholder-shown", ":lang(de)", ":first-child", ":nth-child(2n)", ":last-of-type", ":empty", ":link", ":root", ":focus-visible",
	}
	if roll(dice, 3) != 0 {
		strings.write_string(b, tags[roll(dice, len(tags))])
	} else {
		strings.write_string(b, parts[roll(dice, 6)])
	}
	for _ in 0 ..< roll(dice, 3) {
		if depth < 2 && roll(dice, 5) == 0 {
			lists := [?]string{":is(", ":not(", ":has(", ":where("}
			which := roll(dice, len(lists))
			strings.write_string(b, lists[which])
			if which == 2 {
				joints := [?]string{"", "> ", "+ ", "~ "}
				strings.write_string(b, joints[roll(dice, 4)])
			}
			selector_make(dice, b, depth + 1)
			if roll(dice, 2) == 0 {
				strings.write_string(b, ", ")
				selector_make(dice, b, depth + 1)
			}
			strings.write_string(b, ")")
		} else {
			strings.write_string(b, parts[roll(dice, len(parts))])
		}
	}
}

selector_make :: proc(dice: ^Dice, b: ^strings.Builder, depth := 0) {
	joints := [?]string{" ", " ", " > ", " + ", " ~ "}
	compound_make(dice, b, depth)
	for _ in 0 ..< roll(dice, 3) {
		strings.write_string(b, joints[roll(dice, len(joints))])
		compound_make(dice, b, depth)
	}
}

style_sheet_make :: proc(dice: ^Dice, rules: int, only_colors, has_letters: bool) -> string {
	looks := [?]string {
		"color: red", "color: blue", "color: var(--v)", "border-color: green", "--v: blue", "--v: #123", "color: inherit", "text-decoration: underline",
		// and in every other sheet also
		"color: red", "color: var(--v)", "background: #ffe", "font-size: 1.5em", "font-size: 80%", "display: none", "display: block", "display: flex", "display: inline",
		"--v: blue", "--v: 3px", "--w: var(--v)", "padding: var(--w, 1px)", "border: 1px solid", "border-color: green", "margin: 1rem", "width: 50%", "float: left", "position: relative; top: 3px",
		"text-decoration: underline", "opacity: 0.5", "visibility: hidden", "color: inherit", "border-width: inherit", "transform: rotate(3deg)", "overflow: hidden; height: 20px",
		"scrollbar-width: none", "list-style: square", "counter-increment: n", "quotes: '<' '>'", "outline: 1px solid red", "box-shadow: 1px 1px red", "background-image: url(x.png)", "all-is: unknown", "line-height: 2",
		"container-type: inline-size", "container: big / inline-size", "width: 10cqw", "font-weight: bold", "background: var(--v)", "border-left: 2px dashed var(--v)", "aspect-ratio: 2",
		"animation: a 1s forwards", "animation: b 1s infinite", "animation: a 1s 2 alternate both, b 1s forwards", "animation-fill-mode: none", "opacity: 0", "pointer-events: none", "overflow: hidden; width: 40px; white-space: nowrap; text-overflow: ellipsis", "display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 1",
	}
	b := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< rules {
		wraps := roll(dice, 12)
		if wraps == 0 {
			sizes := [?]string{"(width > 150px)", "(width > 9em)", "big (width > 5em)", "(width < 200px)"}
			fmt.sbprintf(&b, "@container %s {{ ", sizes[roll(dice, len(sizes))])
		}
		selector_make(dice, &b)
		switch roll(dice, 14) + 2 * int(only_colors) {
		case 0: strings.write_string(&b, "::before { content: 'b' attr(title); ")
		case 1: strings.write_string(&b, "::after { content: open-quote counter(n); ")
		case 13: strings.write_string(&b, "::first-letter { " if has_letters else " { ")
		case: strings.write_string(&b, " { ")
		}
		for _ in 0 ..= roll(dice, 3) {
			strings.write_string(&b, looks[roll(dice, 8 if only_colors else len(looks))])
			strings.write_string(&b, " !important; " if roll(dice, 12) == 0 else "; ")
		}
		strings.write_string(&b, "} }\n" if wraps == 0 else "}\n")
	}
	strings.write_string(&b, "@keyframes a { from { opacity: 0; --v: red } to { width: 40px; --v: blue } } @keyframes b { 50% { opacity: 0.7; color: var(--v) } }\n")
	for extra in ([?]string {
		"html { background: #eee } body:hover { background: red } html:focus-within { background: blue }\n",
		"div { container-type: inline-size; font-size: 20px } div:hover { font-size: 15px } .a { container-type: normal !important }\n",
		"p::first-letter, li::first-letter { font-size: 2em } b:hover, .b { color: red } p:hover, .d { color: green }\n",
		"::-webkit-scrollbar { display: none } .b:hover::-webkit-scrollbar { display: block !important }\n",
		"@property --v { syntax: '*'; inherits: false; initial-value: green } @property --w { syntax: '*'; inherits: false }\n",
	}) {
		if roll(dice, 5) == 0 {
			strings.write_string(&b, extra)
		}
	}
	if roll(dice, 6) == 0 {
		strings.write_string(&b, ":root:hover, :root:focus-within { font-size: 20px }")
	}
	return strings.to_string(b)
}

tree_make :: proc(dice: ^Dice, elements: int) -> string {
	tags := [?]string{"div", "p", "b", "i", "a href=q", "li", "input", "span", "input type=checkbox", "input placeholder=t", "ul", "table border=1 cellpadding=3><tr><td", "fieldset", "details open><summary>s</summary", "section"}
	b := strings.builder_make(context.temp_allocator)
	open: [dynamic]string
	open.allocator = context.temp_allocator
	for i in 0 ..< elements {
		tag := tags[roll(dice, len(tags))]
		fmt.sbprintf(&b, "<%s", tag)
		if tag[len(tag) - 1] != 'y' || tag[0] != 'd' {
			classes := [?]string{"a", "b", "c", "d", "a b", "b c d", "A"}
			if roll(dice, 2) == 0 {
				fmt.sbprintf(&b, " class='%s'", classes[roll(dice, len(classes))])
			}
			if roll(dice, 9) == 0 {
				strings.write_string(&b, " title=u")
			}
		}
		fmt.sbprintf(&b, ">")
		if tag[:min(len(tag), 5)] == "input" {
			continue
		}
		if roll(dice, 2) == 0 {
			fmt.sbprintf(&b, "w%d ", i)
		}
		name, _, _ := strings.partition(tag, " ")
		append(&open, name)
		for len(open) > 0 && roll(dice, 5) < 2 {
			fmt.sbprintf(&b, "</%s>", pop(&open))
		}
	}
	return strings.to_string(b)
}

/*
What `restyle` leaves after random changes has to be what all styles made anew are. One page only gets the changes, and
another with the same tree and sheets makes everything from the start each time.
*/
@(test)
page_restyles_as_if_anew :: proc(t: ^testing.T) {
	restyles_as_if_anew(t, false)
}

// The same with rules left out for as long as nothing can have them.
@(test)
page_sifts_and_restyles :: proc(t: ^testing.T) {
	restyles_as_if_anew(t, true)
}

restyles_as_if_anew :: proc(t: ^testing.T, sifts: bool) {
	a, b := page_new(sifts), page_new()
	lacked := 0
	defer free(a)
	defer free(b)
	defer {
		delete(g_typed_in)
		g_typed_in = nil
	}
	a.values, b.values = typed_value, typed_value
	a.c.styles, a.c.rares = a.c.styles[:900], a.c.rares[:900] // what is replaced fills them soon
	counts: [css.Changed]int
	dice: Dice
	for round in 0 ..< 40 {
		text, sheet := tree_make(&dice, 10 + roll(&dice, 60)), style_sheet_make(&dice, 4 + roll(&dice, 50), round % 2 == 0, round % 4 > 1)
		clear(&g_typed_in)
		page_read(a, text, sheet)
		page_read(b, text, sheet)
		for step in 0 ..< 40 {
			done := strings.builder_make(context.temp_allocator)
			for _ in 0 ..= roll(&dice, 3) {
				fmt.sbprintf(&done, "%s; ", change_make(&dice, a, b))
			}
			counts[page.restyle(a, 0)] += 1
			if page.lacks_rules(a) {
				lacked += 1
				page.style_begin(a, PAGE_WIDE, PAGE_HIGH)
				css.sheet_add(&a.c, sheet)
				page.lay(a)
				testing.expect(t, !page.lacks_rules(a))
			}
			page.lay(b)
			if what := page_differs(a, b); what != "" {
				testing.expectf(t, false, "round %d, step %d, after %s%s\n%s\n%s", round, step, strings.to_string(done), what, text, sheet)
				return
			}
		}
		free_all(context.temp_allocator)
	}
	testing.expectf(t, counts[.Nothing] > 100 && counts[.Colors] > 30 && counts[.Places] > 100, "%v", counts)
	testing.expectf(t, (lacked > 10) == sifts, "%d", lacked)
}

// What is left out must be what nothing can have, also in a sheet that is broken somewhere.
@(test)
page_sifts_what_does_not_count :: proc(t: ^testing.T) {
	a, b := page_new(true), page_new()
	defer free(a)
	defer free(b)
	PAGE :: "<div class=a id=x title=u><p class='b c'>w<b data-k=v>w</b></p><i>w</i></div>"
	page_read(a, PAGE)
	own := a.c.selector_count // of our own sheet
	for c in ([]struct{sheet: string, kept: int}{
		{".a{color:red}", 1}, {".k{color:red}", 0}, {".k,.a,#k,p{color:red}", 2}, {".k .a,.a .k,.a>k,.a+[k]{color:red}", 0}, {"#x p.b{color:red}", 1},
		{"[title=u]{color:red}[title=v]{color:red}[title^=v]{color:red}", 2}, {"[data-k=V],B{color:red}", 2}, {"p::selection,p:target,p::before{color:red}", 1},
		{":is(.k,.l) p{color:red}", 0}, {":is(.k,.b) p{color:red}", 3}, {".b:not(.k){color:red}", 2}, {".a:has(.k){color:red}", 2},
		{"@media print{p{color:red}}@media screen{p{color:red}.k{color:red}}@supports(color:red){@layer y{i{color:red}}}", 2},
		{".k{color:red;p{color:red}}", 0}, {".k{color:red;:not(&){color:blue}}", 4}, {".b{color:red;.k{color:blue;p &{color:red}}:hover{color:green}}", 3},
		{".k,#k,.a{p{color:blue}}.a p{color:red}", 4}, {"}.a{color:red}", 1}, {"@media screen{p;i{color:red}}b{color:red}", 2}, {"@media screen{p}b{color:red}", 1},
		{"@-1x a;p{color:red}i{color:red}", 1}, {"@-x a;p{color:red}i{color:red}", 2}, {"@--x a;p{color:red}i{color:red}", 2},
	}) {
		page_read(a, PAGE, c.sheet)
		page_read(b, PAGE, c.sheet)
		testing.expect_value(t, page_differs(a, b), "")
		testing.expectf(t, a.c.selector_count - own == c.kept, "%s: %d", c.sheet, a.c.selector_count - own)
	}
	// The name of an at-rule can be escaped, in a block as well
	for c in ([]struct{sheet: string, kept: int}{
		{"@media all{@me\\64 ia all{.a{color:red}}.b{color:green}}", 2}, {"@media all{@me\\64 ia print{.a{color:red}}.b{color:green}.k{color:red}}i{color:red}", 2},
		{"@media all{@supports(color:red){@me\\64 ia all{p{color:red}}i{color:red}}b{color:red}}.a{color:red}", 4},
		{"@media all{.k{@l\\61yer x{p{color:red}}}}@layer y{i{color:red}}@layer x{i{color:blue}}", 4},
	}) {
		page_read(a, PAGE, c.sheet)
		page_read(b, PAGE, c.sheet)
		testing.expect_value(t, page_differs(a, b), "")
		testing.expectf(t, a.c.selector_count - own == c.kept, "%s: %d", c.sheet, a.c.selector_count - own)
	}
	TWICE :: "@layer x{p{color:red}}@layer y{p{color:blue}}i{color:red}@media screen{b{width:1px!important}}@keyframes k{to{top:0}}"
	for p, i in ([2]^page.Page{a, b}) {
		page.load(p, transmute([]u8)string(PAGE))
		page.style_begin(p, PAGE_WIDE, PAGE_HIGH)
		css.sheet_add(&p.c, TWICE, comes_again = i == 0)
		css.sheet_add(&p.c, "@layer y,x;i{color:blue}b{width:2px!important}")
		css.sheet_add(&p.c, TWICE)
		page.lay(p)
	}
	testing.expect_value(t, page_differs(a, b), "")
	testing.expect(t, a.c.selector_count == b.c.selector_count - 5)
	dice: Dice
	for _ in 0 ..< 1500 {
		text := tree_make(&dice, 1 + roll(&dice, 12))
		sheet := transmute([]u8)style_sheet_make(&dice, 1 + roll(&dice, 20), false, false)
		signs := "{}{}()[];:,\"'\\/*@&#.!url(<!---->\n "
		for _ in 0 ..< roll(&dice, 6) {
			from := roll(&dice, len(signs))
			at := roll(&dice, len(sheet))
			copy(sheet[at:], signs[from:min(from + 1 + roll(&dice, 4), len(signs))])
		}
		page_read(a, text, string(sheet))
		page_read(b, text, string(sheet))
		if what := page_differs(a, b); what != "" {
			testing.expectf(t, false, "%s\n%s\n%s", what, text, string(sheet))
			return
		}
		free_all(context.temp_allocator)
	}
}

// https://www.w3.org/TR/css-scrollbars-1/#scrollbar-width
@(test)
page_hides_bars :: proc(t: ^testing.T) {
	p := page_new()
	defer free(p)
	pixels := make([]u32, PAGE_WIDE * PAGE_HIGH, context.temp_allocator)
	for c in ([]struct{sheet: string, wide: int}{
		{"", 5}, {"#a{scrollbar-width:thin}", 3}, {"#a{scrollbar-width:none}", 0}, {"#a{scrollbar-width:some}", 5}, {"body{scrollbar-width:none}", 5},
		{"#a::-webkit-scrollbar{display:none}", 0}, {"::-webkit-scrollbar{width:0;height:0}", 0}, {"#a::-webkit-scrollbar{width:0}", 0},
		{"#a::-webkit-scrollbar{width:8px;height:0}", 5}, {"#a::-webkit-scrollbar{background:red}", 5}, {"#b::-webkit-scrollbar{display:none}", 5},
		{"#a{scrollbar-width:thin}#a::-webkit-scrollbar{display:none}", 3}, {"#a:hover{scrollbar-width:none}", 5},
	}) {
		page_read(p, "<div id=a><div id=b>w</div></div>", fmt.tprintf("body{{margin:0}}#a{{width:50px;height:50px;overflow:auto}}#b{{padding-top:200px}}%s", c.sheet))
		look :: proc(p: ^page.Page, pixels: []u32) -> (wide: int) {
			slice.fill(pixels, 0xFF_FFFFFF)
			page.paint(p, draw.surface(raw_data(pixels), PAGE_WIDE, PAGE_WIDE, PAGE_HIGH), 0, 0)
			for pixel in pixels[4 * PAGE_WIDE:][:60] {
				wide += int(pixel & 0xFF_FFFF != 0xFF_FFFF)
			}
			return
		}
		testing.expect_value(t, look(p, pixels), c.wide)
		if strings.contains(c.sheet, ":hover") {
			page.point(p, html.named(&p.d, "a"), .Hover)
			testing.expect(t, page.restyle(p, 0) == .Colors)
			testing.expect_value(t, look(p, pixels), 0)
		}
	}
}

// A rule, or an at-rule with more of them in it. Some letters in the names of at-rules are escaped.
sheet_nest :: proc(dice: ^Dice, b: ^strings.Builder, depth: int) {
	if depth == 0 || roll(dice, 3) == 0 {
		tags := [?]string{".a", ".b", "p", "i", ".k", "#k", "div .c", "b", ".k p", ":is(.k, .d)"}
		colors := [?]string{"red", "green", "blue", "lime", "navy"}
		fmt.sbprintf(b, "%s {{ color: %s; ", tags[roll(dice, len(tags))], colors[roll(dice, len(colors))])
		if depth > 0 && roll(dice, 5) == 0 {
			sheet_nest(dice, b, depth - 1)
		}
		strings.write_string(b, "} ")
		return
	}
	heads := [?]string{"@media all", "@media screen", "@media print", "@supports (color: red)", "@supports (no: way)", "@layer x", "@layer y", "@layer z", "@container (width > 9em)", "@unknown", "@keyframes a", "@layer z, x;", "@media all;"}
	head := heads[roll(dice, len(heads))]
	in_name := true
	strings.write_byte(b, head[0])
	for ch in head[1:] {
		in_name = in_name && ch >= 'a' && ch <= 'z'
		if in_name && roll(dice, 12) == 0 {
			fmt.sbprintf(b, "\\%x ", ch)
		} else {
			strings.write_rune(b, ch)
		}
	}
	if head[len(head) - 1] == ';' {
		return
	}
	strings.write_string(b, " { ")
	for _ in 0 ..= roll(dice, 3) {
		sheet_nest(dice, b, depth - 1)
	}
	strings.write_string(b, "} ")
}

// A name with an escape can only be read as tokens, and nothing behind it may be lost for that, however deep it is.
@(test)
page_sifts_escaped_names :: proc(t: ^testing.T) {
	a, b := page_new(true), page_new()
	defer free(a)
	defer free(b)
	dice: Dice
	for _ in 0 ..< 1500 {
		text := tree_make(&dice, 1 + roll(&dice, 12))
		w := strings.builder_make(context.temp_allocator)
		for _ in 0 ..= roll(&dice, 6) {
			sheet_nest(&dice, &w, 4)
		}
		sheet := strings.to_string(w)
		page_read(a, text, sheet)
		page_read(b, text, sheet)
		if what := page_differs(a, b); what != "" {
			testing.expectf(t, false, "%s\n%s\n%s", what, text, sheet)
			return
		}
		free_all(context.temp_allocator)
	}
}

// Cases that chance does not find soon: a container whose `em` is another one while its size and what is right in it stay,
// and more selectors about one change than are followed one by one.
@(test)
page_restyles_rare_cases :: proc(t: ^testing.T) {
	a, b := page_new(), page_new()
	defer free(a)
	defer free(b)
	many := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 40 {
		fmt.sbprintf(&many, "div:hover .k%d {{ color: red }}\n", i)
	}
	sheets := [?]string {
		"div { container-type: inline-size; width: 200px; font-size: 15px } div:hover { font-size: 30px } p { font-size: 16px } @container (width > 9em) { b { color: red } }",
		strings.to_string(many),
	}
	for sheet in sheets {
		text := "<div><p><b class='k39'>w</b></p></div>"
		page_read(a, text, sheet)
		page_read(b, text, sheet)
		div := html.Id(0)
		for id := html.ROOT; id != 0; id = html.following(&a.d, id) {
			div = id if a.d.nodes[id].tag == .Div else div
		}
		for to in ([3]html.Id{div, 0, div}) {
			testing.expect(t, page.point(a, to, .Hover))
			b.pointed = a.pointed
			testing.expect(t, page.restyle(a, 0) != .Nothing)
			page.lay(b)
			testing.expect_value(t, page_differs(a, b), "")
		}
	}
}

// One change for each thing that a selector can read, with what it is about somewhere else than where the change is. That
// has to look different then, so that a case says something.
@(test)
page_restyles_from_afar :: proc(t: ^testing.T) {
	a, b := page_new(), page_new()
	defer free(a)
	defer free(b)
	for c in ([]struct {
			sheet, text: string,
			name, value: string, // of the attribute that #e or .e gets. "-": it goes. ":hover": the pointer is there
		} {
			{"[title=x] + b i { color: red }", "<p id=e></p><b><i id=to>w</i></b>", "title", "x"},
			{"[title=x] b ~ i { color: red }", "<p id=e><b></b><i id=to>w</i></p>", "title", "x"},
			{"#e + i { color: red }", "<p id=e></p><i id=to>w</i>", "id", "-"},
			{".k > i { color: red }", "<p id=e class='a k'><i id=to>w</i></p>", "class", "a"},
			{":link + i { color: red }", "<a id=e></a><i id=to>w</i>", "href", "x"},
			{":placeholder-shown + i { color: red }", "<input id=e><i id=to>w</i>", "placeholder", "x"},
			{":disabled + i { color: red }", "<input id=e><i id=to>w</i>", "disabled", ""},
			{"i:lang(de) { color: red }", "<p id=e><i id=to>w</i></p>", "lang", "de"},
			{"p:lang(de) i { color: red }", "<p id=e><i id=to>w</i></p>", "lang", "de"},
			{"p:has(.k) ~ i { color: red }", "<p><b id=e></b></p><i id=to>w</i>", "class", "k"},
			{"b:not(.k p b) { color: red }", "<div id=e><p><b id=to>w</b></p></div>", "class", "k"},
			{"p { color: inherit }", "<div id=e style='color: blue'><p><i id=to>w</i></p></div>", "style", "color: red"},
			{"", "<table id=e><tr><td id=to>w</table>", "cellpadding", "9"},
			{"", "<table id=e><tr><td id=to>w</table>", "border", "9"},
			{"p { font-size: 10px } b { width: 2rem; display: block } html:hover { font-size: 30px }", "<p id=e><b id=to>w</b></p>", ":hover", ""},
			{"p::first-letter { font-size: 2em } p:hover i { color: red }", "<p id=e><i id=to>w</i></p>", ":hover", ""}, // the layout makes the style of that letter
			{"p::first-letter { font-size: 2em } .k { color: red } .k::after { content: 'x' }", "<p><i>w</i></p><b id=e><i id=to>w</i></b>", "class", "k"},
		}) {
		page_read(a, c.text, c.sheet)
		page_read(b, c.text, c.sheet)
		id, to := html.named(&a.d, "e"), html.named(&a.d, "to")
		testing.expect(t, id != 0 && to != 0)
		before := style_text(a, to)
		if c.name == ":hover" {
			page.point(a, id, .Hover)
			b.pointed = a.pointed
		} else {
			was, _ := html.attr(&a.d, id, c.name)
			was = strings.clone(was, context.temp_allocator)
			for p in ([2]^page.Page{a, b}) {
				if c.value == "-" {
					html.attr_remove(&p.d, id, c.name)
				} else {
					html.attr_set(&p.d, id, c.name, c.value)
				}
			}
			page.attr_changed(a, id, c.name, was)
		}
		page.restyle(a, 0)
		page.lay(b)
		testing.expectf(t, page_differs(a, b) == "", "%s: %s", c.sheet, page_differs(a, b))
		testing.expectf(t, style_text(b, to) != before, "%s changes nothing", c.sheet)
	}
}

style_text :: proc(p: ^page.Page, id: html.Id) -> string {
	return fmt.tprint(p.c.styles[p.d.nodes[id].user])
}

// A container that has no box any more has no size either, whatever it had before.
// https://www.w3.org/TR/css-contain-3/#container-queries
@(test)
page_forgets_a_container_without_a_box :: proc(t: ^testing.T) {
	p := page_new()
	defer free(p)
	page_read(p, "<p><b>w</b></p>", "p { container-type: inline-size } .x { display: inline } @container (width > 9px) { b { color: red } }")
	red :: proc(p: ^page.Page) -> bool {
		for id := html.ROOT; id != 0; id = html.following(&p.d, id) {
			if p.d.nodes[id].tag == .B {
				return p.c.styles[p.d.nodes[id].user].color[.Color] == 0xFFFF0000
			}
		}
		return false
	}
	testing.expect(t, red(p))
	above := p.d.nodes[p.d.body].first
	html.attr_set(&p.d, above, "class", "x")
	page.attr_changed(p, above, "class", "")
	page.restyle(p, 0)
	testing.expect(t, !red(p))
}

// One change to both pages. Only the first one is told.
change_make :: proc(dice: ^Dice, a, b: ^page.Page) -> string {
	id := html.Id(0)
	for id == 0 || a.d.nodes[id].kind != .Element {
		id = html.Id(2 + roll(dice, a.d.node_count - 2))
	}
	name := html.name_of(&a.d, id)
	what := roll(dice, 12)
	switch what {
	case 0 ..= 4:
		states := [?]css.State{.Hover, .Hover, .Hover, .Active, .Focus}
		to := id if roll(dice, 6) != 0 else 0
		page.point(a, to, states[what])
		b.pointed = a.pointed
		return fmt.tprintf("%v on %d %s", states[what], to, name)
	case 5:
		values := [?]string{"", "on", "text"}
		if _, has := html.attr(&a.d, id, "type"); has || html.control_of(&a.d, id) != .None {
			g_typed_in[id] = values[roll(dice, 3)]
			page.value_changed(a, id)
		}
		return fmt.tprintf("typing in %d", id)
	}
	names := [?]string{"class", "class", "class", "class", "id", "title", "style", "lang", "disabled", "open", "type", "href", "data-k", "width", "border", "cellpadding", "placeholder", "bgcolor"}
	values := [?]string{"a", "b", "a b", "c", "d A", "", "b c", "x", "y", "u", "color: blue; padding: 2px", "--v: 9px", "de", "vv", "checkbox", "30", "#ff0000", "display: none"}
	attr := names[roll(dice, roll(dice, len(names)) + 1)] // mostly those that the layout does not read
	value := values[roll(dice, len(values))]
	before, _ := html.attr(&a.d, id, attr)
	before = strings.clone(before, context.temp_allocator)
	removes := roll(dice, 3) == 0
	for p in ([2]^page.Page{a, b}) {
		if removes {
			html.attr_remove(&p.d, id, attr)
		} else {
			html.attr_set(&p.d, id, attr, value)
		}
	}
	page.attr_changed(a, id, attr, before)
	return fmt.tprintf("%s of %d %s from %q to %q", attr, id, name, before, "-" if removes else value)
}
