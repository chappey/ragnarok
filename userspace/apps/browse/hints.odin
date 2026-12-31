package browse

import "lib:draw"
import "lib:strings"
import "lib:ui"
import "lib:ui/keys"
import "lib:ui/theme"
import "lib:web/html"
import "lib:web/layout"
import "lib:web/page"

/*
Following links without the mouse: each thing in sight that a click does something to gets a few letters, and typing them
is that click. [doc:services/65-browse#65] (65.19)
*/

HINTS_MOST  :: 1024 // our choice: things in sight
@(private = "file")
LOOKS_MOST  :: 20_000_000 // our choice: drawn things that are gone through, to know what lies on top
@(private = "file")
BADGE_PAD   :: 3 // pixels at each side of the letters
@(private = "file")
NUDGES_MOST :: 3 // our choice: badges that one can move away by, each way

@(private = "file")
Hint :: struct {
	node:   html.Ref,
	seen:   draw.Rect, // the first part of it that is in sight, in the window. Empty: there is none any more
	badge:  draw.Rect,
	label:  [LABEL_MOST]u8,
	length: int,
}

g_hints: struct {
	is_on, new_tab: bool,
	typed:          [LABEL_MOST]u8,
	typed_count:    int,
}
@(private = "file")
g_items: [HINTS_MOST]Hint
@(private = "file")
g_item_count: int

hints_end :: proc "contextless" () {
	g_view_due |= g_hints.is_on
	g_hints.is_on = false
}

hints_begin :: proc "contextless" (new_tab: bool) {
	glide_finish()
	g_item_count = 0
	hints_scan(adds = true)
	if g_item_count == 0 {
		note_set("There is nothing to follow in sight")
		return
	}
	for &h, i in g_items[:g_item_count] {
		h.length = label_make(i, g_item_count, &h.label)
	}
	g_hints = {is_on = true, new_tab = new_tab}
	badges_place()
	g_view_due = true
}

// The page was laid out again: the same letters, where their links are now.
hints_move :: proc "contextless" () {
	if g_hints.is_on {
		hints_scan(adds = false)
		badges_place()
	}
}

// The innermost element, from this one outwards, that a click does something to, or 0.
// https://html.spec.whatwg.org/multipage/dom.html#interactive-content-2
node_acts :: proc "contextless" (node: html.Id) -> html.Id {
	d := &g_page.d
	for id := node; id != 0; id = html.flat_parent(d, id) {
		n := &d.nodes[id]
		if n.kind != .Element || n.space != .None {
			continue
		}
		if kind := html.control_of(d, id); kind != .None && kind != .Hidden && kind != .Custom { // that is up to what is in it
			return id
		}
		#partial switch n.tag {
		case .A:
			if _, ok := html.attr(d, id, "href"); ok {
				return id
			}
		case .Label:
			if labeled(id) != 0 {
				return id
			}
		case .Summary: return id
		}
	}
	return 0
}

// What gets a badge there: for the words beside a control it is the control.
@(private = "file")
hint_node :: proc "contextless" (node: html.Id) -> html.Id {
	d := &g_page.d
	id := node_acts(node)
	if id != 0 && d.nodes[id].tag == .Label {
		id = labeled(id)
	}
	if id != 0 && (html.control_of(d, id) != .None && html.is_disabled(d, id) || page.is_inert(g_page, id)) {
		return 0
	}
	return id
}

// The part of something drawn that is in sight, in the window
@(private = "file")
part_seen :: proc "contextless" (o: ^layout.Out) -> draw.Rect {
	r := page.rect_of(g_page, o)
	if s := &g_page.seen[o.frame]; s.space == 0 { // what is turned or scaled is cut by the window alone
		x, y := max(r.x, s.clip.x), max(r.y, s.clip.y)
		r = {x, y, min(r.x + r.w, s.clip.x + s.clip.w) - x, min(r.y + r.h, s.clip.y + s.clip.h) - y}
	}
	// Pages can say anything, and a float that is too large is no whole number.
	limit :: #force_inline proc "contextless" (v: f32) -> int {
		return int(clamp(v, -1e7, 1e7))
	}
	place := draw.Rect{limit(r.x) - g_scroll.x + g_view.x, limit(r.y) - g_scroll.y + g_view.y, limit(r.w), limit(r.h)}
	return draw.intersect(place, g_view)
}

// Whether a click there reaches it, and not something on top
@(private = "file")
is_reached :: proc "contextless" (r: draw.Rect, node: html.Id) -> bool {
	for x in ([2]int{r.x + min(r.w / 2, 6), r.x + r.w / 2}) {
		if hint_node(node_at({x, r.y + r.h / 2})) == node {
			return true
		}
	}
	return false
}

// Goes through all that is in sight. What takes several lines is several parts, of which the first one counts.
@(private = "file")
hints_scan :: proc "contextless" (adds: bool) {
	page.look(g_page, {f32(g_scroll.x), f32(g_scroll.y), f32(g_view.w), f32(g_view.h)})
	outs := page.outs(g_page)
	looks := LOOKS_MOST / max(len(outs), 1)
	if !adds {
		for &h in g_items[:g_item_count] {
			h.seen = {}
		}
	}
	last_node, last_id: html.Id // most words of a text come one after the other
	outer: for &o in outs {
		if o.kind == .Bars || o.kind == .Marker || o.node == 0 {
			continue
		}
		r := part_seen(&o)
		if r.w < 2 || r.h < 2 {
			continue
		}
		if o.node != last_node {
			last_node, last_id = o.node, hint_node(o.node)
		}
		if last_id == 0 {
			continue
		}
		for i := g_item_count - 1; i >= 0; i -= 1 {
			if h := &g_items[i]; h.node == html.ref_of(&g_page.d, last_id) {
				if draw.is_empty(h.seen) || o.node == last_id && o.kind == .Control { // not at the words beside it
					h.seen = r
				}
				continue outer
			}
		}
		if !adds || g_item_count == HINTS_MOST {
			continue
		}
		if looks > 0 {
			looks -= 2
			if !is_reached(r, last_id) {
				continue
			}
		}
		g_items[g_item_count] = {node = html.ref_of(&g_page.d, last_id), seen = r}
		g_item_count += 1
	}
}

// Puts each badge that can still be meant on the upper left corner of what it is for, or where there is room beside
// that. On a page with more links than room some lie over others, until the first letter leaves only a few.
@(private = "file")
badges_place :: proc "contextless" () {
	if g_ui.text == nil {
		return
	}
	area := g_view
	area.w -= SCROLL_BAR
	high := g_ui.text.height + 2
	next: for &h, number in g_items[:g_item_count] {
		wide := h.length * g_ui.text.width + 2 * BADGE_PAD
		first := draw.Rect{h.seen.x - wide / 2, h.seen.y - high / 4, wide, high}
		first.x = max(min(first.x, area.x + area.w - wide), area.x)
		first.y = max(min(first.y, area.y + area.h - high), area.y)
		h.badge = first
		if !is_typed(&h) {
			continue
		}
		for far in 0 ..= NUDGES_MOST {
			for down in -far ..= far {
				for across := -far; across <= far; across += 1 if abs(down) == far else 2 * far {
					at := first
					at.x += across * (wide + 1)
					at.y += down * (high + 1)
					if at.x >= area.x && at.y >= area.y && at.x + wide <= area.x + area.w && at.y + high <= area.y + area.h && is_free(at, number) {
						h.badge = at
						continue next
					}
				}
			}
		}
	}
}

@(private = "file")
is_free :: proc "contextless" (r: draw.Rect, number: int) -> bool {
	for &h in g_items[:number] {
		if is_typed(&h) && !draw.is_empty(draw.intersect(h.badge, r)) {
			return false
		}
	}
	return true
}

@(private = "file")
is_typed :: proc "contextless" (h: ^Hint) -> bool {
	return h.length >= g_hints.typed_count && !draw.is_empty(h.seen) &&
	       string(h.label[:g_hints.typed_count]) == string(g_hints.typed[:g_hints.typed_count])
}

// False if the key is not for the letters, which ends them. `repeats`: it is only still held down.
hints_key :: proc "contextless" (key: keys.Key, repeats: bool) -> bool {
	switch key {
	case keys.ESCAPE: hints_end()
	case keys.BACKSPACE:
		if g_hints.typed_count == 0 {
			hints_end()
		}
		g_hints.typed_count = max(g_hints.typed_count - 1, 0)
		badges_place()
	case 'a' ..= 'z', 'A' ..= 'Z': // others than ours do nothing, as they would do something else a moment later
		if repeats || g_hints.typed_count == LABEL_MOST {
			return true
		}
		g_hints.typed[g_hints.typed_count] = strings.lower(u8(key))
		g_hints.typed_count += 1
		for &h in g_items[:g_item_count] {
			if is_typed(&h) {
				if h.length == g_hints.typed_count {
					hints_end()
					if node := html.find(&g_page.d, h.node); node != 0 {
						node_click(node, g_hints.new_tab)
					}
				} else {
					badges_place()
				}
				return true
			}
		}
		g_hints.typed_count -= 1 // no label goes on like that
	case:
		hints_end()
		return false
	}
	return true
}

hints_draw :: proc "contextless" (c: ^ui.Context) {
	if !g_hints.is_on {
		return
	}
	for &h in g_items[:g_item_count] {
		if !is_typed(&h) {
			continue
		}
		draw.rounded_rect(c.surface, draw.inset(h.badge, -1), 4, theme.ON_ACCENT) // it stands out on any ground
		draw.rounded_rect(c.surface, h.badge, 3, theme.WARN)
		capitals: [LABEL_MOST]u8
		for i in 0 ..< h.length {
			capitals[i] = h.label[i] - 32
		}
		rest := draw.Rect{h.badge.x + BADGE_PAD, h.badge.y, h.badge.w - 2 * BADGE_PAD, h.badge.h}
		ui.label_next(c, &rest, string(capitals[:g_hints.typed_count]), draw.blend(theme.WARN, theme.ON_ACCENT, 110))
		ui.label(c, rest, string(capitals[g_hints.typed_count:h.length]), theme.ON_ACCENT)
	}
}
