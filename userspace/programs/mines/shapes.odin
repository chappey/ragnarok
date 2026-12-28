package mines

import "lib:draw"
import "lib:math"
import "lib:ui/theme"

// Flags and mines as paths, on a square of 16 units, so that they have smooth edges at any size.

UNITS :: 16

@(private="file")
g_raster: draw.Raster
@(private="file")
g_raster_memory: [64 << 10]u8
@(private="file")
RASTER_SIDE :: 128 // our choice: pixels of the largest one

@(private="file")
Shape :: struct {
	path:   draw.Path,
	ops:    [64]draw.Path_Op,
	points: [128][2]f64,
}
@(private="file")
g_pole, g_cloth, g_mine, g_shine, g_cross: Shape

shapes_make :: proc "contextless" () {
	#assert(256 * 84 + 128 * 16 + 1024 < 64 << 10) // draw.raster_bytes, with some to spare
	draw.raster_open(&g_raster, g_raster_memory[:], RASTER_SIDE, RASTER_SIDE, 256)
	for shape in ([5]^Shape{&g_pole, &g_cloth, &g_mine, &g_shine, &g_cross}) {
		shape.path = draw.path_open(shape.ops[:], shape.points[:])
	}
	p := &g_pole.path
	draw.path_rect(p, 5, 2.2, 1.3, 11)
	draw.move_to(p, 2.6, 13.8)
	draw.quad_to(p, 5.6, 11.4, 8.6, 13.8)
	draw.path_close(p)
	p = &g_cloth.path
	draw.move_to(p, 6.3, 2.2)
	draw.cubic_to(p, 8.6, 1.4, 10.2, 4.2, 13.6, 3.4)
	draw.quad_to(p, 12, 6, 13.6, 8.6)
	draw.cubic_to(p, 10.2, 9.4, 8.6, 6.6, 6.3, 7.6)
	draw.path_close(p)
	p = &g_mine.path
	disc_add(p, 8, 8, 4.2)
	for i in 0 ..< 4 {
		bar_add(p, f64(i) * math.PI / 4, 6.6 if i % 2 == 0 else 5.8, 0.6)
	}
	disc_add(&g_shine.path, 6.6, 6.6, 1.1)
	bar_add(&g_cross.path, math.PI / 4, 7.4, 0.8)
	bar_add(&g_cross.path, -math.PI / 4, 7.4, 0.8)
}

// A circle from four cubic curves, which is off by 0.03 % of its radius. https://pomax.github.io/bezierinfo/#circles_cubic
@(private="file")
disc_add :: proc "contextless" (p: ^draw.Path, x, y, radius: f64) {
	near := radius * 0.5522847498
	draw.move_to(p, x + radius, y)
	draw.cubic_to(p, x + radius, y + near, x + near, y + radius, x, y + radius)
	draw.cubic_to(p, x - near, y + radius, x - radius, y + near, x - radius, y)
	draw.cubic_to(p, x - radius, y - near, x - near, y - radius, x, y - radius)
	draw.cubic_to(p, x + near, y - radius, x + radius, y - near, x + radius, y)
	draw.path_close(p)
}

// Through the middle, so far to both ends and to both sides
@(private="file")
bar_add :: proc "contextless" (p: ^draw.Path, turn, long, thick: f64) {
	ops: [8]draw.Path_Op
	points: [8][2]f64
	bar := draw.path_open(ops[:], points[:])
	draw.path_rect(&bar, -long, -thick, 2 * long, 2 * thick)
	draw.path_append(p, &bar, draw.mat2d_concat(draw.mat2d_rotate(turn), draw.mat2d_translate(8, 8)))
}

// In the middle of `r`, as large as fits
@(private="file")
shape_draw :: proc "contextless" (to: draw.Surface, r: draw.Rect, shape: ^Shape, color: u32) {
	side := min(r.w, r.h, RASTER_SIDE)
	at := draw.Rect{r.x + (r.w - side) / 2, r.y + (r.h - side) / 2, side, side}
	m := draw.mat2d_concat(draw.mat2d_scale(f64(side) / UNITS, f64(side) / UNITS), draw.mat2d_translate(f64(at.x), f64(at.y)))
	clip := draw.clip_open(draw.intersect(at, to.clip), nil)
	paint := draw.Paint{color = color, alpha = 255, blend = .Light}
	draw.path_fill(&g_raster, to, &clip, &shape.path, m, .Non_Zero, &paint)
}

// In the smallest cells only a block would be seen of it.
flag_draw :: proc "contextless" (to: draw.Surface, r: draw.Rect, color: u32) {
	if side := min(r.w, r.h); side < FLAG_LEAST {
		draw.fill(to, draw.inset(r, side / 4), color)
		return
	}
	shape_draw(to, r, &g_pole, theme.FG_HI)
	shape_draw(to, r, &g_cloth, color)
}

mine_draw :: proc "contextless" (to: draw.Surface, r: draw.Rect, color, ground: u32) {
	shape_draw(to, r, &g_mine, color)
	shape_draw(to, r, &g_shine, draw.blend(color, ground, 160))
}

cross_draw :: proc "contextless" (to: draw.Surface, r: draw.Rect, color: u32) {
	shape_draw(to, r, &g_cross, color)
}
