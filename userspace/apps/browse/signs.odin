package browse

import "lib:draw"
import "lib:draw/svg"

// The signs that lib:draw has not, lines in a square of 16 by 16 like those there, and the mark of the empty tab.

Sign :: enum u8 {
	Reload, Lock, Shield, Book, Download, Dots, Plus, Clock, Ribbon, Trash, Code, Save, Star_Bar, Zoom, Keys, Copy, Window, Cross, Back, Forward, Script,
}

@(private = "file")
SIGN_MOST  :: 32 // our choice, like the next one: pixels
@(private = "file")
MARK_MOST  :: 160
@(private = "file")
EDGES_MOST :: 512

@(private = "file", rodata)
g_paths := [Sign]string {
	.Reload   = "M13 8a5 5 0 1 1-1.46-3.54M13 2v3.2H9.8",
	.Lock     = "M3.5 7.2h9v6.3h-9zM5.4 7.2V5a2.6 2.6 0 0 1 5.2 0v2.2",
	.Shield   = "M8 1.8l5.2 1.9v4c0 3.2-2.2 5.4-5.2 6.5c-3-1.1-5.2-3.3-5.2-6.5v-4zM8 5v3.4M8 10.7v.1",
	.Book     = "M8 4C6.5 2.9 4.5 2.6 2 2.8v9.4c2.5-.2 4.5.1 6 1.2c1.5-1.1 3.5-1.4 6-1.2V2.8C11.5 2.6 9.5 2.9 8 4zM8 4v9.4",
	.Download = "M8 2.3v7.7M4.7 6.9L8 10.2l3.3-3.3M2.8 13.3h10.4",
	.Dots     = "M8 3v.1M8 8v.1M8 13v.1",
	.Plus     = "M8 3.2v9.6M3.2 8h9.6",
	.Clock    = "M14 8a6 6 0 1 1-12 0a6 6 0 0 1 12 0zM8 4.6V8l2.4 1.5",
	.Ribbon   = "M4 2.5h8v11l-4-3l-4 3z",
	.Trash    = "M3 4.5h10M6.2 4.5V2.8h3.6v1.7M4.3 4.5l.6 8.7h6.2l.6-8.7M6.8 7v3.8M9.2 7v3.8",
	.Code     = "M5.5 4.5L2 8l3.5 3.5M10.5 4.5L14 8l-3.5 3.5",
	.Save     = "M2.8 2.8h8l2.4 2.4v8H2.8zM5.2 2.8v3.3h4.8V2.8M5 13.2V9.4h6v3.8",
	.Star_Bar = "M2 3h12v10H2zM2 6.4h12M4.4 4.7h2.4",
	.Zoom     = "M11.5 7a4.5 4.5 0 1 1-9 0a4.5 4.5 0 0 1 9 0zM10.3 10.3l3.5 3.5M5 7h4M7 5v4",
	.Keys     = "M1.5 4h13v8.2h-13zM4.2 6.7v.1M6.7 6.7v.1M9.3 6.7v.1M11.8 6.7v.1M5 9.7h6",
	.Copy     = "M5.5 5.5h8v8h-8zM10.5 5.5v-3h-8v8h3",
	.Window   = "M8 3.5H2.5v10h10V8M9.8 2.5h3.7v3.7M13.5 2.5L7.6 8.4",
	.Script   = "M6 3C4.4 3 4 3.8 4 5v1.4C4 7.4 3.4 8 2.4 8C3.4 8 4 8.6 4 9.6V11c0 1.2.4 2 2 2M10 3c1.6 0 2 .8 2 2v1.4c0 1 .6 1.6 1.6 1.6c-1 0-1.6.6-1.6 1.6V11c0 1.2-.4 2-2 2",
	.Cross    = "M4 4l8 8M12 4l-8 8",
	.Back     = "M13 8H3M7 4L3 8l4 4",
	.Forward  = "M3 8h10M9 4l4 4l-4 4",
}

// Each band lies over one of the others and under the next, as in base/wallpapers/valknut.svg.
@(private = "file", rodata)
g_mark := [3]string {
	"M1026.5 658.08H798.83L912.67 460.92L929.99 490.92L850.79 628.08H1009.18zM940.38 412.92L1004.81 301.32L1210.79 658.08H1081.93L1064.61 628.08H1158.83L1004.81 361.32L957.7 442.92z",
	"M1146.36 667.08L1210.79 778.68H798.83L863.27 667.08H897.91L850.79 748.68H1158.83L1111.72 667.08zM890.98 619.08L1004.81 421.92L1118.65 619.08H1084.01L1004.81 481.92L925.62 619.08z",
	"M992.52 521.22L1106.35 718.38H878.68L896 688.38H1054.39L975.2 551.22zM823.26 718.38H694.39L900.37 361.62L964.8 473.22L947.48 503.22L900.37 421.62L746.35 688.38H840.58z",
}

@(private = "file")
raster_get :: proc "contextless" () -> ^draw.Raster {
	@(static) raster: draw.Raster
	@(static) memory: [EDGES_MOST * 84 + MARK_MOST * 16 + 1024]u8
	if raster.edges == nil && !draw.raster_open(&raster, memory[:], MARK_MOST, MARK_MOST, EDGES_MOST) {
		return nil
	}
	return &raster
}

// In the middle of `r`, `size` pixels wide and high.
sign_draw :: proc "contextless" (to: draw.Surface, r: draw.Rect, which: Sign, size: int, color: u32) {
	raster := raster_get()
	size := size
	size = min(size, SIGN_MOST)
	if raster == nil || size <= 0 {
		return
	}
	ops: [48]draw.Path_Op
	points: [96][2]f64
	path := draw.path_open(ops[:], points[:])
	svg.path_read(&path, g_paths[which])
	x, y := r.x + (r.w - size) / 2, r.y + (r.h - size) / 2
	scale := f64(size) / 16
	place := draw.Mat2D{scale, 0, 0, scale, f64(x), f64(y)}
	clip := draw.clip_open(draw.intersect(to.clip, {x - 1, y - 1, size + 2, size + 2}), nil)
	paint := draw.Paint{color = color, alpha = 255, blend = .Light}
	pen := draw.Stroke{width = 2.4 if which == .Dots else 1.25, least = 1, cap = .Round, join = .Round}
	draw.path_stroke(raster, to, &clip, &path, place, &pen, &paint)
}

// The three triangles that hold each other, in the middle of `r`.
mark_draw :: proc "contextless" (to: draw.Surface, r: draw.Rect, colors: ..u32) {
	raster := raster_get()
	height := min(r.h, MARK_MOST - 16)
	if raster == nil || height <= 0 {
		return
	}
	WIDE, HIGH :: 516.4, 477.36 // from 694.39, 301.32 on
	scale := f64(height) / HIGH
	left := f64(r.x) + (f64(r.w) - WIDE * scale) / 2
	place := draw.Mat2D{scale, 0, 0, scale, left - 694.39 * scale, f64(r.y) - 301.32 * scale}
	clip := draw.clip_open(draw.intersect(to.clip, {int(left) - 1, r.y - 1, int(WIDE * scale) + 3, height + 2}), nil)
	for text, i in g_mark {
		ops: [32]draw.Path_Op
		points: [64][2]f64
		path := draw.path_open(ops[:], points[:])
		svg.path_read(&path, text)
		paint := draw.Paint{color = colors[min(i, len(colors) - 1)], alpha = 255, blend = .Light}
		draw.path_fill(raster, to, &clip, &path, place, .Non_Zero, &paint)
	}
}