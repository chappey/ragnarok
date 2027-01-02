package browse

import "lib:draw"
import "lib:draw/svg"
import "lib:ipc"
import "lib:web/html"
import "lib:web/page"

/*
SVG drawings: files, those in data URLs, and those that stand in the page. Each is drawn in just the size in which it is
seen, so that it is sharp at every zoom, and kept beside the other pictures. [doc:services/65-browse#65] (65.15).
*/

VECTORS_MOST  :: 384 // our choice, like all of these: drawings in one size that are kept
@(private = "file")
INLINES_MOST  :: 512 // elements whose drawing is known
@(private = "file")
TEXT_MOST     :: 512 << 10 // of a drawing in the page
@(private = "file")
ROOM_MOST     :: 13 << 20 // while they are drawn: 2 MiB at least are for filters
@(private = "file")
PAINT_US      :: 120_000 // for all in one picture of the page: the others come with the next one

@(private)
Vector :: struct {
	name:        u64, // hash of what it shows
	color:       u32,
	drawn:       [2]int, // the size it was made for
	zoom:        f32, // of the page then
	using place: Place,
}

@(private = "file")
Inline :: struct {
	node:  html.Ref,
	color: u32,
	size:  [2]int,
	name:  u64,
}

g_vectors: [VECTORS_MOST]Vector
@(private = "file")
g_inlines: [INLINES_MOST]Inline
@(private = "file")
g_room: []u8
g_spent_us: u64

inlines_forget :: proc "contextless" () {
	g_inlines = {}
}

// It is only there while a page is painted.
vector_room_drop :: proc "contextless" () {
	if g_room != nil {
		ipc.memory_free(raw_data(g_room), len(g_room))
		g_room = nil
	}
}

vectors_begin :: proc "contextless" () {
	g_spent_us = 0
}

@(private = "file")
room_take :: proc "contextless" () -> (d: ^svg.Drawing, rest: []u8) {
	if g_room == nil {
		bytes := min(ROOM_MOST, unpack_room())
		at := memory_try(bytes)
		if at == nil {
			memory_note()
			return
		}
		g_room = at[:bytes]
	}
	head := (size_of(svg.Drawing) + 15) / 16 * 16
	return (^svg.Drawing)(raw_data(g_room)), g_room[head:]
}

// Only its size is read.
vector_open :: proc "contextless" (r: ^Resource, data: []u8) {
	d, _ := room_take()
	if d == nil {
		r.broken = true
		return
	}
	defer vector_room_drop()
	r.broken = svg.open(d, string(data)) != .None
	if !r.broken {
		r.vector, r.loose = true, d.loose
		r.whole = {max(int(d.width + 0.5), 1), max(int(d.height + 0.5), 1)}
	}
}

vector_picture :: proc "contextless" (k: Key, size: [2]int) -> (s: draw.Surface, ok: bool) {
	name := u64(k.serial) << 32 | u64(k.index)
	if s, ok = vector_find(name, size, 0); ok {
		return
	}
	d, rest := room_take()
	if d == nil {
		return
	}
	if g_spent_us > PAINT_US {
		view_due()
		return
	}
	if svg.open(d, string(resource_bytes(resource_of(k)))) != .None {
		return
	}
	d.scale = f64(g_page.c.zoom)
	return vector_draw(d, rest, name, size, 0)
}

inline_picture :: proc "contextless" (ask: page.Picture_Ask) -> (s: draw.Surface, ok: bool) {
	if ask.size == {} {
		return
	}
	known := &g_inlines[int(ask.node) % INLINES_MOST]
	if known.node == html.ref_of(&g_page.d, ask.node) && known.size == ask.size && known.color == ask.color {
		if s, ok = vector_find(known.name, ask.size, ask.color); ok {
			return
		}
	}
	if g_spent_us > PAINT_US {
		view_due()
		return
	}
	d, rest := room_take()
	if d == nil {
		return
	}
	text := page.svg_text(g_page, ask.node, ask.size, rest[:min(TEXT_MOST, len(rest))]) or_return
	name := address_hash(text)
	known^ = {html.ref_of(&g_page.d, ask.node), ask.color, ask.size, name}
	if s, ok = vector_find(name, ask.size, ask.color); ok {
		return
	}
	if svg.open(d, text) != .None {
		return
	}
	d.color = ask.color
	return vector_draw(d, rest[(len(text) + 63) / 64 * 64:], name, ask.size, ask.color)
}

@(private = "file")
vector_find :: proc "contextless" (name: u64, size: [2]int, color: u32) -> (s: draw.Surface, ok: bool) {
	for &v in g_vectors {
		if v.name == name && v.drawn == size && v.color == color && v.zoom == g_page.c.zoom && v.size.x > 0 {
			g_stamp += 1
			v.stamp, v.seen = g_stamp, g_sight
			return draw.surface(g_pixels[v.at:], v.size.x, v.size.x, v.size.y), true
		}
	}
	return
}

@(private = "file")
vector_draw :: proc "contextless" (d: ^svg.Drawing, room: []u8, name: u64, size: [2]int, color: u32) -> (s: draw.Surface, ok: bool) {
	begin := ipc.now_us()
	defer g_spent_us += ipc.now_us() - begin
	fonts := &g_page.type.fonts
	d.fonts = {.Sans = &fonts[.Sans], .Serif = &fonts[.Serif], .Mono = &fonts[.Mono]}
	used := size
	for used.x > SIDE_MOST || used.y > 4 * SIDE_MOST || used.x * used.y > ONE_MOST { // scaled up from fewer pixels then
		used = {max(used.x / 2, 1), max(used.y / 2, 1)}
	}
	d.scale *= f64(used.x) / f64(size.x)
	rows := used.y
	for svg.render_bytes(d, used.x, rows) + used.x * rows * size_of(u32) > len(room) {
		if rows == 1 {
			return
		}
		rows = (rows + 1) / 2
	}
	oldest := &g_vectors[0]
	for &v in g_vectors {
		if v.size.x == 0 {
			oldest = &v
			break
		}
		if v.stamp < oldest.stamp {
			oldest = &v
		}
	}
	oldest.seen = g_sight
	pixels_take(oldest, used) or_return
	oldest.name, oldest.color, oldest.drawn, oldest.zoom = name, color, size, g_page.c.zoom
	all := g_pixels[oldest.at:][:used.x * used.y]
	work := 2 * svg.work_most(used.x, used.y)
	white := ([^]u32)(raw_data(room))
	memory := room[used.x * rows * size_of(u32):]
	for top := 0; top < used.y && work > 0; top += rows {
		count := min(rows, used.y - top) * used.x
		svg.render_through(d, all[top * used.x:][:count], white[:count], used.x, used.y, memory, top, &work)
	}
	return vector_find(name, size, color)
}
