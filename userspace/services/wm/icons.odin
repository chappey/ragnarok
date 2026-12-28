package wm

import "lib:draw"
import "lib:draw/svg"
import "lib:ui/theme"

// The small pictures in the bar: lines and areas in a square of 16 by 16, so they are sharp at any size of the text.

Icon :: enum {
	Chip,
	Memory,
	Wired,
	Speaker,
	Wave_Low,
	Wave_High,
	Silent,
	Bell,
	Clapper,
	Note,
	Note_Heads,
	Slash,
	Disc,
	Air_Dot,
	Air_Low,
	Air_Middle,
	Air_High,
	Lock,
	Left,
	Right,
	Battery,
	Bolt,
	Sun,
	Rays,
}

// As the attribute `d` of a path. https://www.w3.org/TR/SVG2/paths.html#PathData
@(private = "file", rodata)
g_shapes := [Icon]string {
	.Chip       = "M4.5 4.5h7v7h-7z M5.5 4.5v-3 M8 4.5v-3 M10.5 4.5v-3 M5.5 14.5v-3 M8 14.5v-3 M10.5 14.5v-3 M4.5 5.5h-3 M4.5 8h-3 M4.5 10.5h-3 M14.5 5.5h-3 M14.5 8h-3 M14.5 10.5h-3",
	.Memory     = "M1.5 4h13v7h-5.5v-1.5h-2v1.5h-5.5z M4.5 6v1.8 M8 6v1.8 M11.5 6v1.8 M3 11v2 M5.5 11v2 M10.5 11v2 M13 11v2",
	.Wired      = "M6 2h4v3.5h-4z M1.5 10.5h4v3.5h-4z M10.5 10.5h4v3.5h-4z M8 5.5v2.5 M3.5 10.5v-2.5h9v2.5",
	.Speaker    = "M1.5 5.8h2.7l4-3.3v11l-4-3.3h-2.7z",
	.Wave_Low   = "M10.6 5.8a3.2 3.2 0 0 1 0 4.4",
	.Wave_High  = "M12.6 3.8a6 6 0 0 1 0 8.4",
	.Silent     = "M11 6l4 4 M15 6l-4 4",
	.Bell       = "M8 1.8a4.2 4.2 0 0 0-4.2 4.2v3.2l-1.5 2.3h11.4l-1.5-2.3v-3.2a4.2 4.2 0 0 0-4.2-4.2z",
	.Clapper    = "M6.4 13.6a1.7 1.7 0 0 0 3.2 0",
	.Note       = "M6 12v-8.5l7.5-1.7v8.5",
	.Note_Heads = "M6.3 12a2.1 1.8 0 1 1-4.2 0a2.1 1.8 0 1 1 4.2 0z M13.8 10.3a2.1 1.8 0 1 1-4.2 0a2.1 1.8 0 1 1 4.2 0z",
	.Slash      = "M2 14l12-12",
	.Disc       = "M16 8a8 8 0 1 1-16 0a8 8 0 1 1 16 0z",
	.Air_Dot    = "M9.2 12.8a1.2 1.2 0 1 1-2.4 0a1.2 1.2 0 1 1 2.4 0z",
	.Air_Low    = "M5.7 10.7a3.2 3.2 0 0 1 4.6 0",
	.Air_Middle = "M3.6 8.4a6.2 6.2 0 0 1 8.8 0",
	.Air_High   = "M1.5 6.1a9.2 9.2 0 0 1 13 0",
	.Lock       = "M3.5 7.5h9v6.5h-9z M5.3 7.5v-2a2.7 2.7 0 0 1 5.4 0v2",
	.Left       = "M10 3.5l-4.5 4.5l4.5 4.5",
	.Right      = "M6 3.5l4.5 4.5l-4.5 4.5",
	.Battery    = "M2.5 4.5h9.5a1 1 0 0 1 1 1v5a1 1 0 0 1-1 1h-9.5a1 1 0 0 1-1-1v-5a1 1 0 0 1 1-1z M15 7v2",
	.Bolt       = "M8 5.2l-3.2 3.3h2l-.8 2.4l3.4-3.4h-2.1z",
	.Sun        = "M11 8a3 3 0 1 1-6 0a3 3 0 1 1 6 0z",
	.Rays       = "M8 1v1.6 M8 13.4v1.6 M1 8h1.6 M13.4 8h1.6 M3.1 3.1l1.1 1.1 M11.8 11.8l1.1 1.1 M12.9 3.1l-1.1 1.1 M4.2 11.8l-1.1 1.1",
}

ICON_MOST  :: 96 // pixels: the bar is no higher
ICON_EDGES :: 512 // our choice: more than any of them has

@(private = "file")
g_raster: draw.Raster

icon_size :: proc "contextless" () -> int {
	return clamp(int(g_text.size) * 4 / 5, 14, ICON_MOST)
}

// Fills the shape if `filled`, or else draws its lines.
icon_draw :: proc "contextless" (to: draw.Surface, icon: Icon, x, y, size: int, color: u32, filled := false) {
	paint := draw.Paint{color = color, alpha = 255, blend = .Light}
	shape_draw(draw.clipped(to, {x - 1, y - 1, size + 2, size + 2}), g_shapes[icon], {f64(x), f64(y)}, f64(size) / 16, 0 if filled else 1.25, paint)
}

// Any path, with its lines `pen` wide before it is scaled. 0: it is filled. The clip is up to ICON_MOST in both directions.
shape_draw :: proc "contextless" (to: draw.Surface, shape: string, at: [2]f64, scale, pen: f64, paint: draw.Paint) {
	@(static) memory: [ICON_EDGES * 84 + ICON_MOST * 16 + 1024]u8
	if g_raster.edges == nil && !draw.raster_open(&g_raster, memory[:], ICON_MOST, ICON_MOST, ICON_EDGES) {
		return
	}
	ops: [96]draw.Path_Op
	points: [192][2]f64
	path := draw.path_open(ops[:], points[:])
	svg.path_read(&path, shape)
	place := draw.mat2d_concat(draw.mat2d_scale(scale, scale), draw.mat2d_translate(at.x, at.y))
	clip, paint := draw.clip_open(to.clip, nil), paint
	if pen == 0 {
		draw.path_fill(&g_raster, to, &clip, &path, place, .Non_Zero, &paint)
		return
	}
	stroke := draw.Stroke{width = pen, least = 1, cap = .Round, join = .Round}
	draw.path_stroke(&g_raster, to, &clip, &path, place, &stroke, &paint)
}

// The speaker, with waves for how loud it is.
speaker_draw :: proc "contextless" (to: draw.Surface, x, y, size, percent: int) {
	color := theme.FG_HI if percent > 0 else theme.MUTED
	icon_draw(to, .Speaker, x, y, size, color)
	if percent == 0 {
		icon_draw(to, .Silent, x, y, size, color)
		return
	}
	icon_draw(to, .Wave_Low, x, y, size, color)
	if percent > 50 { // our choice
		icon_draw(to, .Wave_High, x, y, size, color)
	}
}

// A line across an icon that is off, with a gap on both sides.
icon_strike :: proc "contextless" (to: draw.Surface, x, y, size: int, color: u32) {
	for by in ([2]int{-1, 1}) {
		icon_draw(to, .Slash, x + by, y + by, size, theme.SURFACE)
	}
	icon_draw(to, .Slash, x, y, size, color)
}
