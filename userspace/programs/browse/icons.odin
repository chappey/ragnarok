package browse

import "lib:draw"
import "lib:html"
import "lib:page"
import "lib:theme"
import "lib:ui"

/*
The small pictures of sites, on tabs, before the address and beside bookmarks. They are kept in the one size that they
are seen in, for as long as the program runs. https://html.spec.whatwg.org/multipage/links.html#rel-icon
*/

ICON_SIDE :: 16 // our choice
ICON_LINK :: "about:icon/" // and the number of one. Only a picture on our own pages
@(private = "file")
ICONS_MOST :: 64 // our choice
@(private = "file")
DARK :: 80 // our choice

@(private = "file")
Icon :: struct {
	name:   u64, // the hash of its address. 0: free
	site:   u64, // and of the start of the page that had it
	stamp:  u64,
	light:  u32, // how bright it is, up to 255
	pixels: [ICON_SIDE * ICON_SIDE]u32,
}

@(private = "file")
g_icons: [ICONS_MOST]Icon
@(private = "file")
g_icon_stamp: u64
g_icon_key: Key // the one that the page in front has asked for

// The scheme and the host of an address
@(private = "file")
site_hash :: proc "contextless" (address: string) -> u64 {
	slashes := 0
	for i in 0 ..< len(address) {
		slashes += int(address[i] == '/')
		if slashes == 3 {
			return address_hash(address[:i])
		}
	}
	return address_hash(address)
}

@(private = "file")
icon_named :: proc "contextless" (name: u64) -> ^Icon {
	for &i in g_icons {
		if name != 0 && i.name == name {
			return &i
		}
	}
	return nil
}

// Asks for the icon of the page in front, or takes the one that it has had.
icon_find :: proc "contextless" () {
	t := tab()
	t.icon = 0
	g_icon_key = {}
	d := &g_page.d
	best := html.Id(0)
	best_fits := 0
	for id := html.ROOT; id != 0; id = html.following(d, id) {
		if d.nodes[id].kind != .Element || d.nodes[id].space != .None || d.nodes[id].tag != .Link {
			continue
		}
		rel, _ := html.attr(d, id, "rel")
		media, _ := html.attr(d, id, "media")
		if _, there := html.attr(d, id, "href"); !there || !word_in(rel, "icon") || has_dark(media) {
			continue
		}
		fits := 2
		sizes, has_sizes := html.attr(d, id, "sizes")
		type, _ := html.attr(d, id, "type")
		switch {
		case word_in(sizes, "16x16"): fits = 5
		case html.same(type, "image/svg+xml"), word_in(sizes, "any"): fits = 4
		case word_in(sizes, "32x32"): fits = 3
		case has_sizes: fits = 1
		}
		if fits >= best_fits { // of two that do, the last one counts
			best, best_fits = id, fits
		}
	}
	address: Address
	text := ""
	if best != 0 {
		href, _ := html.attr(d, best, "href")
		if len(href) > 5 && html.same(href[:5], "data:") {
			if k, ok := data_picture(href); ok {
				g_icon_key = k
				t.icon = address_hash(href)
			}
		} else if address_from(&address, href) {
			text = address_text(&address)
		}
	} else if e := entry(); e != nil && resource_of(e.key) != nil && address_from(&address, "/favicon.ico") {
		text = address_text(&address)
	}
	if text != "" {
		t.icon = address_hash(text)
		if icon_named(t.icon) == nil {
			g_icon_key = part_ask(text, .Picture)
		}
	}
	if r := resource_of(g_icon_key); r != nil && r.state == .Done {
		icon_take(g_icon_key)
	}
}

@(private = "file")
has_dark :: proc "contextless" (media: string) -> bool { // sheets are told that we are bright as well
	for i in 0 ..< len(media) - 3 {
		if html.same(media[i:][:4], "dark") {
			return true
		}
	}
	return false
}

@(private = "file")
brightness :: proc "contextless" (c: u32) -> u32 {
	return ((c >> 16 & 255) * 2 + (c >> 8 & 255) * 5 + (c & 255)) / 8
}

// It has come: makes it small.
icon_take :: proc "contextless" (k: Key) {
	r := resource_of(k)
	if !r.tried {
		picture_decode(r)
	}
	name := tab().icon
	if icon_named(name) != nil {
		return
	}
	from: draw.Surface
	if r.vector {
		from, _ = vector_picture(k, ICON_SIDE)
		vector_room_drop()
	} else if r.size.x > 0 {
		from = draw.surface(g_pixels[r.at:], r.size.x, r.size.x, r.size.y)
	}
	if from.width == 0 || from.height == 0 {
		return
	}
	to := &g_icons[0]
	for &i in g_icons {
		if i.stamp < to.stamp {
			to = &i
		}
	}
	g_icon_stamp += 1
	to.name, to.site, to.stamp = name, site_hash(page_address()), g_icon_stamp
	light, count := u32(0), u32(0)
	for &c, i in to.pixels {
		x, y := i % ICON_SIDE, i / ICON_SIDE
		x0, y0 := x * from.width / ICON_SIDE, y * from.height / ICON_SIDE
		x1, y1 := max((x + 1) * from.width / ICON_SIDE, x0 + 1), max((y + 1) * from.height / ICON_SIDE, y0 + 1)
		sum: [4]u64
		for v in y0 ..< y1 {
			for p in from.pixels[v * from.pitch + x0:][:x1 - x0] {
				a := u64(p >> 24)
				sum += {u64(p >> 16 & 255) * a, u64(p >> 8 & 255) * a, u64(p & 255) * a, a}
			}
		}
		c = 0
		if sum[3] > 0 {
			rgb := (sum.rgb + sum[3] / 2) / sum[3]
			c = u32(sum[3] / u64((x1 - x0) * (y1 - y0))) << 24 | u32(rgb.r) << 16 | u32(rgb.g) << 8 | u32(rgb.b)
			light += brightness(c) * (c >> 24)
			count += c >> 24
		}
	}
	to.light = light / max(count, 1)
	g_view_due = true
}

// The name of the one that a site has shown, or 0.
icon_of_site :: proc "contextless" (address: string) -> u64 {
	number, ok := icon_number(address)
	return g_icons[number].name if ok else 0
}

// Draws the one of a tab at the left of a place, and takes its room off. Nothing if there is none.
icon_draw :: proc "contextless" (c: ^ui.Context, r: ^draw.Rect, name: u64) {
	icon := icon_named(name)
	if icon == nil || r.w < 2 * ICON_SIDE {
		return
	}
	g_icon_stamp += 1
	icon.stamp = g_icon_stamp
	at := draw.split_left(r, ICON_SIDE + theme.GAP_IN)
	place := draw.Rect{at.x, at.y + (at.h - ICON_SIDE) / 2, ICON_SIDE, ICON_SIDE}
	if icon.light < DARK && brightness(theme.BG) < DARK { // nobody would see it
		draw.rounded_rect(c.surface, draw.inset(place, -1), 4, 0xE8E8E8)
	}
	part := draw.intersect(place, c.surface.clip)
	for y in part.y ..< part.y + part.h {
		for x in part.x ..< part.x + part.w {
			to := &c.surface.pixels[y * c.surface.pitch + x]
			from := icon.pixels[(y - place.y) * ICON_SIDE + x - place.x]
			to^ = draw.blend(to^, from & 0xFF_FFFF, from >> 24)
		}
	}
}

// The number of the one that a site has shown, for our own pages.
icon_number :: proc "contextless" (address: string) -> (number: int, ok: bool) {
	site := site_hash(address)
	newest := u64(0)
	for &i, at in g_icons {
		if i.name != 0 && i.site == site && i.stamp > newest {
			number, ok, newest = at, true, i.stamp
		}
	}
	return
}

icon_picture :: proc "contextless" (link: string) -> (p: page.Picture, ok: bool) {
	number := 0
	for c in transmute([]u8)link[len(ICON_LINK):] {
		if c < '0' || c > '9' || number >= ICONS_MOST {
			return
		}
		number = number * 10 + int(c - '0')
	}
	if number >= ICONS_MOST || g_icons[number].name == 0 {
		return
	}
	p.surface = draw.surface(&g_icons[number].pixels[0], ICON_SIDE, ICON_SIDE, ICON_SIDE)
	p.whole = ICON_SIDE
	return p, true
}
