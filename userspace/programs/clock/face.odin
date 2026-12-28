package clock

import "lib:draw"
import "lib:ipc"
import "lib:math"
import "lib:ui"
import "lib:ui/theme"

// A face with hands, drawn from lines and curves at any size.

FACE_LEAST :: 96 // pixels across, our choice: a smaller one cannot be read
FACE_MOST  :: 560
FACE_EDGES :: 16384 // enough for each of its shapes, as one is drawn after the other

Face :: struct {
	raster: draw.Raster,
	ops:    [256]draw.Path_Op,
	points: [256][2]f64,
	path:   draw.Path,
	clip:   draw.Clip,
	to:     draw.Surface,
	center: [2]f64,
	radius: f64,
	failed: bool,
}

g_face: Face // its memory comes with the first one

// Ice around the rim for the seconds that are over, fire for the hand that counts them, embers where it turns.
face_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, d: [6]u32) {
	f := &g_face
	side := min(r.w, r.h, FACE_MOST)
	if !face_begin(c, {r.x + (r.w - side) / 2, r.y + (r.h - side) / 2, side, side}) {
		return
	}
	fire, embers, ice := theme.ERR, theme.WARN, theme.CODE_NUMBER

	disk(f, f.center, f.radius, theme.SURFACE)
	rim := max(f.radius / 40, 1.5)
	arc(f, 0, 60, f.radius - rim / 2, rim, theme.BORDER)
	second := f64(d[5])
	arc(f, 0, second, f.radius - rim / 2, rim, ice)
	for tick in 0 ..< 60 {
		if tick % 5 != 0 {
			spoke(f, f64(tick), 0.88, 0.92)
		}
	}
	strokes(f, max(f.radius / 100, 1), theme.MUTED)
	for tick in 0 ..< 12 {
		spoke(f, f64(tick * 5), 0.82 if tick % 3 != 0 else 0.76, 0.92)
	}
	strokes(f, max(f.radius / 36, 1.5), theme.FG)
	if f.radius * 0.24 > f64(c.text.height) {
		for hour in ([4]int{12, 3, 6, 9}) {
			at := place(f, f64(hour * 5), 0.62)
			w, h := ui.columns(c, 2), c.text.height
			ui.number(c, {int(at.x) - w / 2, int(at.y) - h / 2, w, h}, u64(hour), theme.MUTED_HI, .Center)
		}
	}

	minute := f64(d[4]) + second / 60
	spoke(f, (f64(d[3] % 12) + minute / 60) * 5, 0, 0.5)
	strokes(f, max(f.radius / 16, 3), theme.FG_HI)
	spoke(f, minute, 0, 0.78)
	strokes(f, max(f.radius / 24, 2), theme.FG_HI)
	spoke(f, second, -0.18, 0.88)
	strokes(f, max(f.radius / 70, 1.2), fire)
	disk(f, f.center, max(f.radius / 16, 3.5), embers)
	disk(f, f.center, max(f.radius / 40, 1.5), theme.SURFACE)
}

// How far a timer is, in a square: what is left glows, and what is over is only an outline. `left` is from 0 to 1.
rest_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, left: f64, color: u32) {
	f := &g_face
	if face_begin(c, r) {
		width := max(f.radius / 6, 2)
		arc(f, 0, 60, f.radius - width / 2, width, theme.BORDER_HI)
		arc(f, 0, 60 * left, f.radius - width / 2, width, color)
	}
}

// False if there is nothing to draw, or no memory.
@(private = "file")
face_begin :: proc "contextless" (c: ^ui.Context, r: draw.Rect) -> bool {
	f := &g_face
	seen := draw.intersect(r, c.surface.clip)
	if f.failed || draw.is_empty(seen) || r.w < 8 {
		return false
	}
	if f.raster.edges == nil {
		bytes := draw.raster_bytes(FACE_MOST, FACE_MOST, FACE_EDGES)
		if f.failed = !draw.raster_open(&f.raster, ipc.memory_new(bytes)[:bytes], FACE_MOST, FACE_MOST, FACE_EDGES); f.failed {
			return false
		}
	}
	f.path = draw.path_open(f.ops[:], f.points[:])
	f.to, f.clip = c.surface, draw.clip_open(seen, nil)
	f.center = {f64(r.x) + f64(r.w) / 2, f64(r.y) + f64(r.h) / 2}
	f.radius = f64(r.w) / 2 - 2
	return true
}

// So many seconds after the top, and that part of the radius
@(private = "file")
place :: proc "contextless" (f: ^Face, second, part: f64) -> [2]f64 {
	sin, cos := math.sincos(second * math.TAU / 60)
	return f.center + {sin, -cos} * (f.radius * part)
}

@(private = "file")
spoke :: proc "contextless" (f: ^Face, second, from, to: f64) {
	a, b := place(f, second, from), place(f, second, to)
	draw.move_to(&f.path, a.x, a.y)
	draw.line_to(&f.path, b.x, b.y)
}

// Draws what was added to the path, and forgets it.
@(private = "file")
strokes :: proc "contextless" (f: ^Face, width: f64, color: u32) {
	pen := draw.Stroke{width = width, cap = .Round, join = .Round}
	paint := draw.Paint{color = color, alpha = 255, blend = .Light}
	draw.path_stroke(&f.raster, f.to, &f.clip, &f.path, draw.MAT2D_ONE, &pen, &paint)
	draw.path_clear(&f.path)
}

@(private = "file")
arc :: proc "contextless" (f: ^Face, from, to, radius, width: f64, color: u32) {
	if to <= from {
		return
	}
	STEPS :: 120 // of a whole circle: less than a tenth of a pixel beside it at the largest size
	steps := int(math.ceil((to - from) / 60 * STEPS))
	for i in 0 ..= steps {
		p := place(f, from + (to - from) * f64(i) / f64(steps), radius / f.radius)
		if i == 0 {
			draw.move_to(&f.path, p.x, p.y)
		} else {
			draw.line_to(&f.path, p.x, p.y)
		}
	}
	strokes(f, width, color)
}

@(private = "file")
disk :: proc "contextless" (f: ^Face, at: [2]f64, r: f64, color: u32) {
	K :: 0.5522847498 // 4/3 (sqrt(2) - 1): how far the handles of a quarter are, for a curve that is nearly a circle
	draw.move_to(&f.path, at.x + r, at.y)
	draw.cubic_to(&f.path, at.x + r, at.y + K * r, at.x + K * r, at.y + r, at.x, at.y + r)
	draw.cubic_to(&f.path, at.x - K * r, at.y + r, at.x - r, at.y + K * r, at.x - r, at.y)
	draw.cubic_to(&f.path, at.x - r, at.y - K * r, at.x - K * r, at.y - r, at.x, at.y - r)
	draw.cubic_to(&f.path, at.x + K * r, at.y - r, at.x + r, at.y - K * r, at.x + r, at.y)
	draw.path_close(&f.path)
	paint := draw.Paint{color = color, alpha = 255, blend = .Light}
	draw.path_fill(&f.raster, f.to, &f.clip, &f.path, draw.MAT2D_ONE, .Non_Zero, &paint)
	draw.path_clear(&f.path)
}
