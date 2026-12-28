package maps

import "lib:draw"
import "lib:ipc"
import "lib:math"
import "lib:ui"
import "lib:ui/keys"
import "lib:ui/theme"

// The ruler: a line over several places, along the shortest way between each two, which is a curve on the map.

RULER_MOST  :: 64 // our choice: places
LINE_POINTS :: 256 // drawn at once
LINE_EDGES  :: 16 * 1024
LINE_SIDE   :: 8192 // pixels of the largest window

Ruler :: struct {
	on:     bool,
	places: [RULER_MOST]Place,
	count:  int,
}

g_ruler: Ruler
g_raster: draw.Raster // its memory comes with the first line
g_no_raster: bool

ruler_begin :: proc "contextless" () {
	if g_started {
		g_ruler = {on = true}
	}
}

ruler_add :: proc "contextless" (place: Place) {
	r := &g_ruler
	if r.count == RULER_MOST {
		g_message, g_message_good = "64 places at most", false
		return
	}
	r.places[r.count] = place
	r.count += 1
}

// False if the key is not for it. The map moves as always.
ruler_key :: proc "contextless" (key: keys.Key) -> bool {
	if !g_ruler.on {
		return false
	}
	switch key {
	case keys.ENTER, ' ':
		ruler_add(place_of(point_meant()))
	case keys.BACKSPACE:   g_ruler.count = max(g_ruler.count - 1, 0)
	case keys.ESCAPE, 'm': g_ruler.on = false
	case:                  return false
	}
	return true
}

ruler_length :: proc "contextless" (count: int) -> (meters: f64) {
	for i in 1 ..< count {
		meters += distance(g_ruler.places[i - 1], g_ruler.places[i])
	}
	return
}

// "850 m", "12.34 km", "583.7 km", "5837 km"
distance_add :: proc "contextless" (p: ^ui.Phrase, meters: f64) {
	if meters < 999.5 {
		ui.phrase_number(p, u64(meters + 0.5))
		ui.phrase_add(p, " m")
		return
	}
	hundredths := u64(meters / 10 + 0.5)
	switch {
	case hundredths % 100 == 0 || hundredths >= 100_000: ui.phrase_number(p, (hundredths + 50) / 100)
	case hundredths >= 10_000:
		ui.phrase_number(p, (hundredths + 5) / 100)
		ui.phrase_add(p, ".")
		ui.phrase_number(p, (hundredths + 5) % 100 / 10)
	case:
		ui.phrase_number(p, hundredths / 100)
		ui.phrase_add(p, ".")
		ui.phrase_number(p, hundredths % 100, 2)
	}
	ui.phrase_add(p, " km")
}

ruler_bar_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	r := r
	text: ui.Phrase
	if g_ruler.count < 2 {
		ui.phrase_add(&text, "Click the first place" if g_ruler.count == 0 else "Click the next place")
	} else {
		distance_add(&text, ruler_length(g_ruler.count))
		ui.phrase_add(&text, " over ")
		ui.phrase_number(&text, u64(g_ruler.count))
		ui.phrase_add(&text, " places")
	}
	ui.label_next(c, &r, ui.phrase_text(&text), theme.FG_HI)
	draw.split_left(&r, ui.columns(c, 2))
	hints_draw(c, r, {"Enter add", "Backspace undo", "m done"})
}

ruler_draw :: proc "contextless" (c: ^ui.Context) {
	r := &g_ruler
	if !r.on {
		return
	}
	if g_raster.edges == nil && !g_no_raster {
		bytes := draw.raster_bytes(LINE_SIDE, LINE_SIDE, LINE_EDGES)
		g_no_raster = !draw.raster_open(&g_raster, ipc.memory_new(bytes)[:bytes], LINE_SIDE, LINE_SIDE, LINE_EDGES)
	}
	next := place_of(point_meant()) // where one more would be
	for pass in 0 ..< 2 { // a border first, so that it shows on any map
		width, color := 5.0, theme.WHITE
		if pass == 1 {
			width, color = 2.5, theme.ERR
		}
		for i in 1 ..< r.count {
			leg_draw(c, r.places[i - 1], r.places[i], width, color)
		}
		if r.count > 0 && r.count < RULER_MOST {
			leg_draw(c, r.places[r.count - 1], next, width - 1, theme.WARN if pass == 1 else color)
		}
	}
	g_label_count = 0 // these are above the names of pins
	for i in 0 ..< r.count {
		pin := Pin{place = r.places[i]}
		text: ui.Phrase
		if i > 0 {
			distance_add(&text, ruler_length(i + 1))
		}
		for x := pin_first(pin); x < g_view.size.x + PIN_RADIUS; x += level_side(g_view.z) {
			dot := [2]int{g_map.x + x, g_map.y + pin_y(pin)}
			draw.circle(c.surface, dot, 5, theme.WHITE)
			draw.circle(c.surface, dot, 4, theme.ERR)
			ruler_label(c, dot, ui.phrase_text(&text), theme.BORDER)
		}
	}
	if r.count > 0 && r.count < RULER_MOST {
		text: ui.Phrase
		distance_add(&text, ruler_length(r.count) + distance(r.places[r.count - 1], next))
		at, _ := place_meant()
		ruler_label(c, at + {g_map.x, g_map.y}, ui.phrase_text(&text), theme.WARN)
	}
}

@(private = "file")
ruler_label :: proc "contextless" (c: ^ui.Context, at: [2]int, text: string, border: u32) {
	r := label_place(c, {at.x, at.y + PIN_HEIGHT}, text)
	if g_label_count < len(g_labels) && !label_hits(g_labels[:g_label_count], r) {
		g_labels[g_label_count] = r
		g_label_count += 1
		label_draw(c, r, text, theme.FG_HI, border)
	}
}

@(private = "file")
Line :: struct {
	leg:    Leg,
	path:   draw.Path,
	clip:   draw.Clip,
	to:     draw.Surface,
	pen:    draw.Stroke,
	paint:  draw.Paint,
	corner: [2]f64, // of the map in the window
	size:   [2]f64,
	origin: [2]f64, // of the view in the level, for this time around the world
	side:   f64,
	last:   [2]f64,
}

@(private = "file")
leg_draw :: proc "contextless" (c: ^ui.Context, a, b: Place, width: f64, color: u32) {
	if g_no_raster {
		return
	}
	ops: [LINE_POINTS + 4]draw.Path_Op
	points: [LINE_POINTS + 4][2]f64
	origin := view_origin(g_view)
	l := Line {
		leg    = leg_make(a, b),
		path   = draw.path_open(ops[:], points[:]),
		clip   = draw.clip_open(draw.intersect(g_map, c.surface.clip), nil),
		to     = c.surface,
		pen    = {width = width, cap = .Round, join = .Round},
		paint  = {color = color, alpha = 255, blend = .Light},
		corner = {f64(g_map.x), f64(g_map.y)},
		size   = {f64(g_map.w), f64(g_map.h)},
		origin = {f64(origin.x), f64(origin.y)},
		side   = f64(level_side(g_view.z)),
		last   = -1e30,
	}
	from := point_of(a)
	to := line_near(point_of(b), from.x)
	low, high := min(from.x, to.x) * l.side - l.origin.x, max(from.x, to.x) * l.side - l.origin.x
	first, last := math.ceil(-high / l.side), math.floor((l.size.x - low) / l.side)
	corner := l.origin.x
	for around := first; around <= last && around < first + 64; around += 1 {
		l.origin.x = corner - around * l.side
		part_draw(&l, 0, 1, from, to, 0)
	}
	line_show(&l)
}

// The same place as many times around the world as brings it next to x.
@(private = "file")
line_near :: proc "contextless" (p: Point, x: f64) -> Point {
	return {p.x + math.round(x - p.x), p.y}
}

// Halves a part of the way until it is straight, and drops the halves that nobody can see.
@(private = "file")
part_draw :: proc "contextless" (l: ^Line, from, to: f64, a, b: Point, depth: int) {
	LEAST, MOST :: 4, 24 // our choice. A step of the last kind is about 1 m
	STRAY :: 0.25 // pixels
	p, q := a * l.side - l.origin, b * l.side - l.origin
	if depth >= LEAST { // its bend is much smaller than it is long
		margin := max(abs(q.x - p.x), abs(q.y - p.y)) + 8
		if max(p.x, q.x) < -margin || max(p.y, q.y) < -margin || min(p.x, q.x) > l.size.x + margin || min(p.y, q.y) > l.size.y + margin {
			return
		}
	}
	middle := (from + to) / 2
	m := line_near(point_of(leg_place(l.leg, middle)), (a.x + b.x) / 2)
	if depth >= LEAST {
		stray := m * l.side - l.origin - (p + q) / 2
		if depth == MOST || max(abs(stray.x), abs(stray.y)) < STRAY {
			if l.path.point_count >= LINE_POINTS {
				line_show(l)
			}
			if l.path.point_count == 0 || l.last != p {
				draw.move_to(&l.path, p.x + l.corner.x, p.y + l.corner.y)
			}
			draw.line_to(&l.path, q.x + l.corner.x, q.y + l.corner.y)
			l.last = q
			return
		}
	}
	part_draw(l, from, middle, a, m, depth + 1)
	part_draw(l, middle, to, m, b, depth + 1)
}

@(private = "file")
line_show :: proc "contextless" (l: ^Line) {
	if l.path.point_count > 0 {
		draw.path_stroke(&g_raster, l.to, &l.clip, &l.path, draw.MAT2D_ONE, &l.pen, &l.paint)
	}
	draw.path_clear(&l.path)
}
