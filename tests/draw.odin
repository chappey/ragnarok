package tests

import "core:testing"
import "lib:draw"

// Curves around a picture without touching it leave nothing in it, but all of their lines were looked at. Whoever sums up
// `work` has to hear of that, or a small file holds a program up.
@(test)
draw_counts_what_is_not_seen :: proc(t: ^testing.T) {
	CURVES :: 100
	LINES :: 1024 // of one so large, by lib:draw
	memory := make([]u8, draw.raster_bytes(64, 64, 1024), context.temp_allocator)
	r := new(draw.Raster, context.temp_allocator)
	testing.expect(t, draw.raster_open(r, memory, 64, 64, 1024))
	ops: [CURVES + 1]draw.Path_Op
	points: [3 * CURVES + 1][2]f64
	p := draw.path_open(ops[:], points[:])
	draw.move_to(&p, 5e6, -5e6)
	for i in 0 ..< CURVES {
		side := f64(5e6) if i % 2 == 0 else -5e6
		draw.cubic_to(&p, -1e6, -side, -1e6, side, 5e6, side) // no further left than 500,000
	}
	pixels: [64 * 64]u32
	to := draw.surface(raw_data(&pixels), 64, 64, 64)
	clip := draw.clip_open(to.clip, nil)
	paint := draw.Paint{color = 0xFFFFFF, alpha = 255}

	testing.expect_value(t, draw.path_fill(r, to, &clip, &p, draw.MAT2D_ONE, .Non_Zero, &paint), draw.Path_Error.None)
	testing.expect(t, r.work >= CURVES * LINES)
	for dash in ([][]f64{nil, {1e7}}) {
		stroke := draw.Stroke{width = 1, dash = dash}
		testing.expect_value(t, draw.path_stroke(r, to, &clip, &p, draw.MAT2D_ONE, &stroke, &paint), draw.Path_Error.None)
		testing.expect(t, r.work >= 4 * CURVES * LINES)
	}
	testing.expect_value(t, pixels, [64 * 64]u32{})
}
