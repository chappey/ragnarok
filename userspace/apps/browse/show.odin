package browse

import "lib:encoding/hex"
import "lib:ipc"
import "lib:strings"
import "lib:ui/theme"
import "lib:net/url"
import "lib:web/html"
import "lib:web/layout"
import "lib:web/page"

// The page in front: from its entry to a tree, its places on the window, and what is found or selected in it.

RELAY_US :: u64(200_000) // our choice: between two times that all is laid out, for what comes meanwhile
FRESH_US :: u64(400_000) // our choice: how long a new page waits for its sheets, so that it is not seen without them

Due :: enum u8 {
	None,
	Places,
	Styles, // of the same sheets, unless the window has another size for which other parts of them count
	Looks,
}

g_page: ^page.Page
g_base: Address // what the references in the page are relative to
g_due: Due
@(private = "file")
g_due_us: u64
g_fresh: bool // it was not laid out yet
g_view_due: bool
g_zoom := 100
g_scroll: [2]int
@(private = "file")
g_top: html.Ref // all that is shown, for reading, or none

page_due :: proc "contextless" (what: Due) {
	g_due = max(g_due, what)
}

view_due :: proc "contextless" () {
	g_view_due = true
}

page_wait_us :: proc "contextless" () -> u64 {
	return g_due_us if g_due != .None else 0
}

scroll_keep :: proc "contextless" () {
	if e := entry(); e != nil && !g_fresh {
		glide_finish()
		e.scroll = g_scroll
	}
}

page_leave :: proc "contextless" () {
	if g_tab_count == 0 {
		return
	}
	scroll_keep()
	focus_set(0)
	forms_forget()
	parts_stop()
	scripts_close()
}

// A tab that waits for its first page has none in front of it, and nothing of the one that was there before.
blank_show :: proc "contextless" () {
	glide_stop()
	hints_end()
	g_hover.count, g_sheet_count = 0, 0
	g_base, g_scroll = {}, {}
	pictures_forget()
	fonts_drop()
	found_clear()
	selection_clear()
	scripts_open(is_site = false)
	page.load(g_page, nil)
	g_page_short = false
	if t := tab(); t.title_count > 0 {
		ipc.window_title(string(t.title[:t.title_count]))
	}
	page_now(.Looks)
}

g_page_theme: theme.Name // that the page was made with

// Makes the pages that are ours again when the user takes another theme.
theme_step :: proc "contextless" () {
	if e := entry(); e != nil && g_page_theme != theme.g_name && !is_web(address_text(&e.address)) {
		scroll_keep()
		page_show()
	}
}

page_show :: proc "contextless" () {
	t := tab()
	e := entry()
	if e == nil {
		if resource_of(t.pending) == nil {
			navigate(g_tab, START, "")
		} else {
			blank_show()
		}
		return
	}
	glide_stop()
	hints_end()
	g_page_theme = theme.g_name
	if address_text(&e.address) == LOCAL && g_local != nil {
		local_load(e) // each time, as it has the colors of the theme in it
	}
	reading_begin(e)
	if e.pushed { // what is there was sent for another address
		e.key, e.pushed = {}, false
	}
	if resource_of(e.key) == nil && !e.post && is_web(address_text(&e.address)) && t.wrong_count == 0 && resource_of(t.pending) == nil {
		whole := e.address
		navigate(g_tab, address_text(&whole), "", to = t.at) // it had to make room
	}
	g_hover.count = 0
	g_sheet_count = 0
	pictures_forget()
	parts_welcome(new_page = true)
	fonts_drop()
	found_clear()
	selection_clear()
	data, said, is_site := page_bytes(e)
	g_costs = {}
	runs := scripts_open(is_site)
	from := ipc.now_us()
	page.load(g_page, data, said, scripts = runs)
	g_page.trees.link = tree_link
	cost_note(.Reading, from)
	r := resource_of(e.key)
	g_page_short = r != nil && r.short
	if g_page_short {
		note_set("This page is longer than 6 MiB, and its end is missing")
	}
	site: [SITE_BYTES]u8
	g_zoom = zoom_of(site_of(&site, page_address()))
	if runs {
		scripts_start()
	}
	base_take()
	title_take(is_new = true)
	sheets_find()
	icon_find()
	g_fresh = true
	g_due, g_due_us = .Looks, ipc.now_us() + (FRESH_US if sheets_waiting() else 0)
	g_scroll = e.scroll
	g_view_due = true
}

// More of the page is there, or other sheets, by its scripts.
page_grown :: proc "contextless" () {
	base_take()
	title_take()
	pictures_forget() // they are kept by the number of the sheet
	sheets_find()
	if tab().icon == 0 {
		icon_find()
	}
	page_due(.Looks)
}

// What the references in the page are relative to. https://html.spec.whatwg.org/multipage/semantics.html#the-base-element
base_take :: proc "contextless" () {
	d := &g_page.d
	address_set(&g_base, page_address())
	if e := entry(); e == nil || resource_of(e.key) == nil {
		return
	}
	for id := html.ROOT; id != 0; id = html.following(d, id) {
		if d.nodes[id].tag != .Base || d.nodes[id].space != .None {
			continue
		}
		if href, ok := html.attr(d, id, "href"); ok {
			a: Address
			if address_from(&a, href) {
				g_base = a
				return
			}
		}
	}
}

// Says in the tab and the window what the page is called.
title_take :: proc "contextless" (is_new := false) {
	d, t, e := &g_page.d, tab(), entry()
	title := html.Id(0)
	for id := html.ROOT; id != 0 && title == 0; id = html.following(d, id) {
		title = id if d.nodes[id].tag == .Title && d.nodes[id].space == .None else 0
	}
	text: [512]u8
	count := html.text_collect(d, title, text[:]) if title != 0 else copy(text[:], address_text(&e.address))
	name := title_cut(string(text[:count]))
	if !is_new && name == string(t.title[:t.title_count]) {
		return
	}
	t.title_count = copy(t.title[:], name)
	ipc.window_title(string(t.title[:t.title_count]))
	if r := resource_of(e.key); r != nil && title != 0 && !r.unkept && r.status < 400 && visit_rename(address_text(&e.address), string(t.title[:t.title_count])) {
		history_touch()
	}
}

g_page_short: bool // the end of its file did not fit
g_states_due: bool // the pointer or the keyboard changed what a selector fits

// Shows that at once. It costs a new layout only if more than colours changed.
@(private = "file")
states_show :: proc "contextless" () {
	g_states_due = false
	if g_due >= .Styles {
		return // that does it as well
	}
	kept := anchor_take()
	from := ipc.now_us()
	changed := page.restyle(g_page, html.find(&g_page.d, g_top))
	cost_note(.Changes, from)
	scripts_looked(ipc.now_us() - from, is_change = true)
	if page.lacks_rules(g_page) {
		page_now(.Looks)
	}
	if changed != .Nothing {
		inlines_forget() // a drawing in the page can have other colors
	}
	if changed == .Places {
		selection_clear()
		if g_find.count > 0 {
			find_all()
		}
		anchor_put(kept)
		g_scroll = page_clamp(g_scroll)
		hints_move()
	}
	g_view_due |= changed != .Nothing
}

// Lays the page out again if there is something new for it, now and then. True if it did.
page_step :: proc "contextless" (now: u64, at_once := false) -> bool {
	if g_states_due && !g_fresh && g_view.w > 0 {
		states_show()
	}
	if g_due == .None || g_view.w <= 0 {
		return false
	}
	if !at_once && now < g_due_us && (g_fresh || g_scripts.state == .On || loading_count() > 0) && !(g_fresh && !sheets_waiting() && !scripts_hold()) {
		return false
	}
	kept := anchor_take() if !g_fresh else Anchor{}
	if had := page.focused(g_page); had != 0 && !page.is_there(g_page, had) {
		focus_set(0) // https://html.spec.whatwg.org/multipage/interaction.html#focused-area-of-the-document
	}
	if g_due == .Styles && !page.resize(g_page, g_view.w, g_view.h, f32(g_zoom) / 100) {
		g_due = .Looks
	}
	if g_due == .Looks {
		reading := ipc.now_us()
		sheets_give()
		cost_note(.Sheets, reading)
	}
	if g_due >= .Styles {
		inlines_forget()
		sources_forget()
		g_top = html.ref_of(&g_page.d, reader_top()) if tab().reader else {}
		from := ipc.now_us()
		page.style(g_page)
		if page.lacks_rules(g_page) {
			sheets_give()
			page.style(g_page)
		}
		cost_note(.Styles, from)
	}
	laying := ipc.now_us()
	page.lay_again(g_page, html.find(&g_page.d, g_top))
	cost_note(.Places, laying)
	end := ipc.now_us()
	g_due, g_due_us = .None, end + max(RELAY_US, 4 * (end - now))
	scripts_looked(end - now, is_change = false)
	selection_clear()
	if g_find.count > 0 {
		find_all()
	}
	if g_fresh {
		g_fresh = false
		if g_scroll == {} {
			fragment_go()
		}
		if g_scripts.reads {
			g_scroll = {} // until all of it is there: scripts_step
		}
	} else {
		anchor_put(kept)
	}
	g_scroll = page_clamp(g_scroll)
	hints_move()
	g_view_due = true
	return true
}

/*
Brings all places up to date, for a script that asks for one while it runs. The VM is in the middle of that, so none of
this may use it. A page that is not to be seen yet stays so: it is laid out with the sheets that are there, and once more
when it is shown. False if there is no window for it.
*/
places_now :: proc "contextless" () -> bool {
	if g_view.w <= 0 {
		return false
	}
	scripts_grown()
	switch {
	case !g_fresh && g_due != .None: page_step(ipc.now_us(), at_once = true)
	case !g_fresh && !page.is_laid(g_page): states_show()
	case g_due >= .Styles:
		if g_due == .Looks {
			sheets_give()
		}
		page.style(g_page)
		if page.lacks_rules(g_page) {
			sheets_give()
			page.style(g_page)
		}
		page.lay_again(g_page)
		g_due = .Places
	case !page.is_laid(g_page):
		page.restyle(g_page, 0)
		if page.lacks_rules(g_page) {
			g_due = .Looks
			return places_now()
		}
	}
	view_sync()
	return true
}

view_sync :: proc "contextless" () {
	if view := (layout.Rect{f32(g_scroll.x), f32(g_scroll.y), f32(g_view.w), f32(g_view.h)}); g_page.view != view {
		page.look(g_page, view)
	}
}

// Lays it out at once, for something that the user did.
page_now :: proc "contextless" (what: Due) {
	page_due(what)
	g_due_us = 0
	g_view_due = true
}

// What there is to read: the only <article>, or else <main>, or else all.
@(private = "file")
reader_top :: proc "contextless" () -> (top: html.Id) {
	d := &g_page.d
	articles := 0
	article, main: html.Id
	for id := html.ROOT; id != 0; id = html.following(d, id) {
		role := ""
		if d.nodes[id].kind == .Element {
			role, _ = html.attr(d, id, "role")
		}
		#partial switch d.nodes[id].tag {
		case .Article:
			articles += 1
			article = id
		case .Main: main = id if main == 0 else main
		case: main = id if main == 0 && role == "main" else main
		}
	}
	return article if articles == 1 else main if main != 0 else d.body
}

// -- Where it is --

page_clamp :: proc "contextless" (to: [2]int) -> [2]int {
	most := [2]int{max(int(g_page.l.page_width) - g_view.w, 0), max(int(g_page.l.page_height) - g_view.h, 0)}
	return {clamp(to.x, 0, most.x), clamp(to.y, 0, most.y)}
}

// Goes there at once. See glide.odin for the slower way.
scroll_to :: proc "contextless" (to: [2]int) {
	glide_stop()
	if to != g_scroll {
		parts_welcome()
	}
	was := g_scroll
	g_scroll = page_clamp(to)
	if was != g_scroll {
		hints_end()
		g_view_due = true
	}
}

// The first text in sight, which stays where it is when something above it changes
Anchor :: struct {
	node:   html.Id,
	number: int, // of the pieces of that text
	above:  int,
}

@(private = "file")
anchor_take :: proc "contextless" () -> (a: Anchor) {
	if g_scroll.y == 0 {
		return
	}
	for &o in page.outs(g_page) {
		if o.kind != .Text || o.node == 0 {
			continue
		}
		if o.node != a.node {
			a.node, a.number = o.node, 0
		} else {
			a.number += 1
		}
		if y := int(page.rect_of(g_page, &o).y); y >= g_scroll.y && !page.is_fixed(g_page, &o) {
			a.above = y - g_scroll.y
			return
		}
	}
	return {}
}

@(private = "file")
anchor_put :: proc "contextless" (a: Anchor) {
	if a.node == 0 {
		return
	}
	number := 0
	for &o in page.outs(g_page) {
		if o.kind == .Text && o.node == a.node {
			if number == a.number {
				y := int(page.rect_of(g_page, &o).y) - a.above
				glide_shift(y - g_scroll.y)
				g_scroll = page_clamp({g_scroll.x, y})
				return
			}
			number += 1
		}
	}
}

// Goes to the place that the address names, if it does. https://html.spec.whatwg.org/multipage/browsing-the-web.html#scroll-to-the-fragment-identifier
fragment_go :: proc "contextless" () {
	e := entry()
	if e == nil {
		return
	}
	whole := address_text(&e.address)
	rest := whole[len(without_fragment(whole)):]
	if len(rest) < 2 {
		if rest != "" {
			scroll_to({})
		}
		return
	}
	name: [256]u8
	count := 0
	for i := 1; i < len(rest) && count < len(name); i += 1 {
		c := rest[i]
		if c == '%' && i + 2 < len(rest) {
			if high, low := hex.digit_value(rest[i + 1]), hex.digit_value(rest[i + 2]); high < 16 && low < 16 {
				c = high << 4 | low
				i += 2
			}
		}
		name[count] = c
		count += 1
	}
	y, ok := page.place_of(g_page, string(name[:count]))
	if !ok {
		y, ok = page.place_of(g_page, rest[1:])
	}
	if ok {
		scroll_to({0, int(y)})
	} else if rest == "#top" {
		scroll_to({})
	}
}

// Brings a part of the page into sight.
reveal :: proc "contextless" (o: ^layout.Out) {
	r := page.reveal(g_page, o.frame, {o.x, o.y, o.w, o.h})
	y, h := int(r.y), int(r.h)
	if y < g_scroll.y || y + h > g_scroll.y + g_view.h {
		scroll_to({g_scroll.x, y - g_view.h / 3})
	}
}

focus_reveal :: proc "contextless" () {
	if o := out_of(page.focused(g_page)); o != nil {
		reveal(o)
	}
	g_view_due = true
}

out_of :: proc "contextless" (node: html.Id) -> ^layout.Out {
	if node != 0 {
		for &o in page.outs(g_page) {
			if o.node == node && (o.kind == .Control || o.kind == .Picture) {
				return &o
			}
		}
	}
	return nil
}

// -- Links --

// For lib:web/css
link_visited :: proc "contextless" (_: rawptr, node: html.Id) -> bool {
	href, _ := html.attr(&g_page.d, node, "href")
	a: Address
	return address_from(&a, href) && is_visited(address_text(&a))
}

// Where a link leads, or "".
link_address :: proc "contextless" (link: html.Id, a: ^Address) -> string {
	href, _ := html.attr(&g_page.d, link, "href")
	if href != "" && href[0] == '#' && g_base == {} {
		address_set(a, address_text(&entry().address), href)
		return address_text(a)
	}
	if !address_from(a, href) {
		address_set(a, href)
	}
	return address_text(a)
}

link_go :: proc "contextless" (link: html.Id, new_tab: bool, front := false) {
	a, from: Address
	target := link_address(link, &a)
	href, _ := html.attr(&g_page.d, link, "href")
	if href != "" && href[0] == '#' && !new_tab && resource_of(entry().key) == nil {
		return
	}
	if href != "" && told_link(href) {
		return
	}
	if _, ok := url.parse(target); !ok || !is_web(target) {
		if address_text(&entry().address) == LOCAL && href != "" && href[0] == '#' {
			if y, there := page.place_of(g_page, href[1:]); there {
				scroll_to({0, int(y)})
			}
			return
		}
		if html.same(target[:min(len(target), 11)], "javascript:") {
			note_set("That link needs scripts, which J turns on for this site" if g_scripts.state == .Off else "That link needs scripts, which do not run here")
			return
		}
		note_set("That link does not work here: ", target)
		return
	}
	if new_tab {
		tab_behind(target, front)
		return
	}
	address_set(&from, page_address() if is_web(page_address()) else "")
	navigate(g_tab, target, address_text(&from))
}

// Opens what this page leads to in another tab, which stays behind if not `front`.
tab_behind :: proc "contextless" (target: string, front := false) {
	from: Address
	address_set(&from, page_address() if is_web(page_address()) else "")
	if number, ok := tab_new(front = false); ok {
		g_tabs[number].title_count = copy(g_tabs[number].title[:], target)
		navigate(number, target, address_text(&from))
		if front {
			tab_show(number)
		}
	}
}

// -- Finding --

FOUND_MOST :: 1024 // our choice

Found :: struct {
	out, from, to: u32,
	number:        u32, // one that goes over two pieces has the same in both
}

g_find: Typing
@(private = "file")
g_find_bytes: [128]u8
g_found: [FOUND_MOST]Found
g_found_count: int
g_found_total: u32
g_found_at: u32

find_open :: proc "contextless" () {
	g_find.bytes = g_find_bytes[:]
}

found_clear :: proc "contextless" () {
	g_found_count, g_found_total, g_found_at = 0, 0, 0
}

// Looks for the words in all of the page. Its text is put together in g_flat, with where each piece begins behind it.
find_all :: proc "contextless" () {
	found_clear()
	what := typing_text(&g_find)
	outs := page.outs(g_page)
	if what == "" {
		return
	}
	PLACES :: page.OUTS_MOST * 4
	starts := ([^]u32)(&g_flat[FLAT_BYTES - PLACES])
	all := g_flat[:FLAT_BYTES - PLACES]
	count := 0
	last: ^layout.Out
	for &o, i in outs {
		starts[i] = u32(count)
		if o.kind != .Text || count + len(o.text) + 1 > len(all) {
			continue
		}
		if last != nil && count > 0 && all[count - 1] != ' ' && (o.y > last.y + last.h / 2 || o.x > last.x + last.w + 2 || o.x < last.x) {
			all[count] = ' '
			count += 1
			starts[i] = u32(count)
		}
		count += copy(all[count:], o.text)
		last = &o
	}
	text := string(all[:count])
	out := 0
	for at := 0; at + len(what) <= count; {
		if strings.lower(text[at]) != strings.lower(what[0]) || !strings.equal_fold(text[at:][:len(what)], what) {
			at += 1
			continue
		}
		g_found_total += 1
		end := at + len(what)
		for out + 1 < len(outs) && int(starts[out + 1]) <= at {
			out += 1
		}
		for piece := out; piece < len(outs) && int(starts[piece]) < end && g_found_count < FOUND_MOST; piece += 1 {
			if outs[piece].kind != .Text {
				continue
			}
			start := int(starts[piece])
			from, to := max(at - start, 0), min(end - start, len(outs[piece].text))
			if from < to {
				g_found[g_found_count] = {u32(piece), u32(from), u32(to), g_found_total}
				g_found_count += 1
			}
		}
		at = end
	}
}

// Shows the next one, or with `from_here` the first from what is in sight on.
find_go :: proc "contextless" (by: int, from_here := false) {
	if g_found_count == 0 {
		return
	}
	most := int(g_found[g_found_count - 1].number)
	to := (int(g_found_at) - 1 + by + most) % most + 1
	if from_here || g_found_at == 0 {
		to = 1
		for f in g_found[:g_found_count] {
			if int(page.rect_of(g_page, &g_page.outs[f.out]).y) >= g_scroll.y {
				to = int(f.number)
				break
			}
		}
	}
	g_found_at = u32(to)
	for f in g_found[:g_found_count] {
		if int(f.number) == to {
			o := &g_page.outs[f.out]
			reveal(o)
			break
		}
	}
	g_view_due = true
}

// -- Selecting --

Caret :: struct {
	out, byte: int,
}

g_select_from, g_select_to: Caret
g_has_selection: bool

selection_clear :: proc "contextless" () {
	g_has_selection = false
}

selection_all :: proc "contextless" () {
	if count := len(page.outs(g_page)); count > 0 && !is_start() {
		g_select_from, g_select_to, g_has_selection = {}, {count - 1, max(int)}, true
	}
}

selection_ordered :: proc "contextless" () -> (from, to: Caret) {
	from, to = g_select_from, g_select_to
	if to.out < from.out || to.out == from.out && to.byte < from.byte {
		from, to = to, from
	}
	return
}

selection_copy :: proc "contextless" () {
	if !g_has_selection {
		return
	}
	from, to := selection_ordered()
	w := Text_Writer{into = g_flat[:ipc.CLIP_BYTES_MOST]}
	last: ^layout.Out
	outs := page.outs(g_page)
	for i in from.out ..= min(to.out, len(outs) - 1) {
		o := &outs[i]
		if o.kind != .Text {
			continue
		}
		if last != nil {
			if o.y > last.y + last.h / 2 || o.y + o.h / 2 < last.y {
				put(&w, "\n\n" if o.y > last.y + 2.2 * last.h else "\n")
			} else if o.x > last.x + last.w + 2 && w.count > 0 && w.into[w.count - 1] != ' ' {
				put(&w, " ")
			}
		}
		first, end := from.byte if i == from.out else 0, to.byte if i == to.out else len(o.text)
		put(&w, o.text[min(first, len(o.text)):max(min(end, len(o.text)), min(first, len(o.text)))])
		last = o
	}
	if w.count > 0 {
		ipc.clip_copy(w.into[:w.count])
		note_set("Copied")
	}
}

// Tells lib:web/page what to mark, of what is in sight.
marks_make :: proc "contextless" () {
	p := g_page
	p.mark_count = 0
	from, to := selection_ordered()
	found := 0
	for &o, i in page.outs(p) {
		if o.kind != .Text {
			continue
		}
		if r := page.rect_of(p, &o); int(r.y + r.h) < g_scroll.y || int(r.y) > g_scroll.y + g_view.h {
			continue
		}
		if g_has_selection && i >= from.out && i <= to.out && p.mark_count < page.MARKS_MOST {
			first := min(from.byte, len(o.text)) if i == from.out else 0
			end := min(to.byte, len(o.text)) if i == to.out else len(o.text)
			if first < end {
				p.marks[p.mark_count] = {u32(i), u32(first), u32(end), SELECTED_COLOR}
				p.mark_count += 1
			}
		}
		for found < g_found_count && int(g_found[found].out) < i {
			found += 1
		}
		for ; found < g_found_count && int(g_found[found].out) == i && p.mark_count < page.MARKS_MOST; found += 1 {
			f := g_found[found]
			p.marks[p.mark_count] = {f.out, f.from, f.to, AT_COLOR if f.number == g_found_at else FOUND_COLOR}
			p.mark_count += 1
		}
	}
}

SELECTED_COLOR :: u32(0xB3D4FC) // our choices, as pages are light
FOUND_COLOR    :: u32(0xFFE98A)
AT_COLOR       :: u32(0xFFA94D)
