package launcher

import "lib:draw"
import "lib:draw/svg"

// Lines on a grid of 16, drawn at the size of the text.

Icon :: enum u8 {
	Program,
	Terminal, Files, Monitor, Settings, Storage, Guide,
	Calc, Calendar, Clock, Notes, Glyphs, Maps, Browse,
	Paint, Sheet, View, Read, Record, Inspect, Compare,
	Doom, Mines, Tetris, Solitaire, Chess, Scene, Gift, Synth, Tracker,
	Window, Folder, Text, Music, Archive,
	Moon, Sun, Contrast, Bar_Top, Bar_Bottom, Camera, Crop, Lock, Restart, Power,
	Look, Equals, Command,
}

// As the attribute `d` of a path. https://www.w3.org/TR/SVG2/paths.html#PathData
@(private = "file", rodata)
g_shapes := [Icon]string {
	.Program    = "M2.5 2.5h11v11h-11z M2.5 5.5h11 M6 9.5h4",
	.Terminal   = "M1.5 2.5h13v11h-13z M4.5 6l2.5 2.2l-2.5 2.3 M8.5 10.5h3",
	.Files      = "M1.5 13.5v-11h4.5l1.5 2h7v9z M1.5 7h13",
	.Monitor    = "M1.5 8.5h3l2-5.5l3 10l2-4.5h3",
	.Settings   = "M2 4.5h6 M11.5 4.5h2.5 M11.5 4.5a1.75 1.75 0 1 1-3.5 0a1.75 1.75 0 1 1 3.5 0z M2 11.5h2.5 M8 11.5h6 M8 11.5a1.75 1.75 0 1 1-3.5 0a1.75 1.75 0 1 1 3.5 0z",
	.Storage    = "M2.5 4a5.5 2 0 1 0 11 0a5.5 2 0 1 0-11 0z M2.5 4v8a5.5 2 0 0 0 11 0v-8 M2.5 8a5.5 2 0 0 0 11 0",
	.Guide      = "M1.5 6.5l4-3.5h3.5l3 3.5l2.5 7l-3.5-1l-1.5 1.5l-3-2l-2.5-2.5l-.5-3z M6 5.5v.5 M8 8l3 3",
	.Calc       = "M3 1.5h10v13h-10z M5.5 4.5h5 M5.5 8v0 M8 8v0 M10.5 8v0 M5.5 11.5v0 M8 11.5v0 M10.5 11.5v0",
	.Calendar   = "M2 3.5h12v10.5h-12z M2 7h12 M5 1.5v3 M11 1.5v3 M5.5 10.5h1.5 M9.5 10.5h1.5",
	.Clock      = "M14.5 8a6.5 6.5 0 1 1-13 0a6.5 6.5 0 1 1 13 0z M8 4.2v3.8l2.7 1.7",
	.Notes      = "M3 1.5h10v13h-10z M5.5 5h5 M5.5 8h5 M5.5 11h2.5",
	.Glyphs     = "M2 13.5l4-11l4 11 M3.4 9.8h5.2 M14 13.5v-5 M14 11a2 2.4 0 1 1-3.4-1.7a2 2.4 0 0 1 3.4 1.7",
	.Maps       = "M8 14.5c-3-3.5-4.5-6-4.5-8.3a4.5 4.5 0 0 1 9 0c0 2.3-1.5 4.8-4.5 8.3z M9.6 6.2a1.6 1.6 0 1 1-3.2 0a1.6 1.6 0 1 1 3.2 0z",
	.Browse     = "M14.5 8a6.5 6.5 0 1 1-13 0a6.5 6.5 0 1 1 13 0z M1.5 8h13 M8 1.5c-4 4-4 9 0 13 M8 1.5c4 4 4 9 0 13",
	.Paint      = "M14 2l-6.5 7 M7.8 9.2a2.6 2.6 0 0 0-3.8 0c-1 1.3-.3 3-2.3 4c2.3 1 5 .8 6.2-.6a2.6 2.6 0 0 0-.1-3.4z",
	.Sheet      = "M1.5 2.5h13v11h-13z M1.5 6h13 M1.5 9.7h13 M5.8 2.5v11",
	.View       = "M1.5 2.5h13v11h-13z M1.5 11.5l3.5-4l3 3l2.5-2l4 3.5 M11.5 5.5v0",
	.Read       = "M8 3.5c-2-1.3-4-1.5-6.5-1.2v10.5c2.5-.3 4.5 0 6.5 1.2c2-1.2 4-1.5 6.5-1.2v-10.5c-2.5-.3-4.5-.1-6.5 1.2z M8 3.5v10.5",
	.Record     = "M1.5 4h8.5v8h-8.5z M10 7l4.5-2.5v7l-4.5-2.5",
	.Compare    = "M1.5 2.5h5v11h-5z M9.5 2.5h5v11h-5z M3 5.5h2 M3 8h2 M11 8h2 M11 10.5h2",
	.Inspect    = "M1.5 2.5h13v11h-13z M4 5.7v0 M6.3 5.7v0 M10 5.7h2 M4 8v0 M6.3 8v0 M10 8h2 M4 10.3v0 M6.3 10.3v0 M10 10.3h2",
	.Doom       = "M3 6.5a5 5 0 0 1 10 0v3.5l-2 1v3h-6v-3l-2-1z M6 8v.5 M10 8v.5 M8 11.5v2.5",
	.Mines      = "M12 8.5a4 4 0 1 1-8 0a4 4 0 1 1 8 0z M8 2v2.5 M8 12.5v2 M1.5 8.5h2.5 M12 8.5h2.5 M3.5 4l1.7 1.7 M12.5 4l-1.7 1.7 M3.5 13l1.7-1.7 M12.5 13l-1.7-1.7",
	.Tetris     = "M6 3.5h4v4h4v4h-12v-4h4z M6 7.5h4v4 M6 7.5v4",
	.Solitaire  = "M3 1.5h10v13h-10z M8 4.5l2.3 3.5l-2.3 3.5l-2.3-3.5z",
	.Chess      = "M4 14h8 M5 14l1-6h4l1 6 M4.5 8h7 M4.5 8v-4.5h1.8v1.5h3.4v-1.5h1.8v4.5",
	.Scene      = "M8 1.5l6 3.2v6.6l-6 3.2l-6-3.2v-6.6z M2 4.7l6 3.3l6-3.3 M8 8v6.5",
	.Gift       = "M2.5 7.5h11v7h-11z M1.5 4.5h13v3h-13z M8 4.5v10 M8 4.5c-1-3.5-5-4-5-1.5c0 1 1 1.5 2 1.5 M8 4.5c1-3.5 5-4 5-1.5c0 1-1 1.5-2 1.5",
	.Synth      = "M1.5 2.5h13v11h-13z M5.8 8.5v5 M10.2 8.5v5 M4.5 2.5v6h2.6v-6 M8.9 2.5v6h2.6v-6",
	.Tracker    = "M1.5 2.5h13v11h-13z M5.8 2.5v11 M10.2 2.5v11 M3 5.5h1.4 M7.3 8h1.4 M11.7 10.5h1.4",
	.Window     = "M1.5 2.5h13v11h-13z M1.5 5.5h13 M3.5 4v0 M5.5 4v0",
	.Folder     = "M1.5 13.5v-11h4.5l1.5 2h7v9z",
	.Text       = "M3 1.5h6.5l3.5 3.5v9.5h-10z M9.5 1.5v3.5h3.5",
	.Music      = "M6 12v-8.5l7.5-1.7v8.5 M6 12a2 1.7 0 1 1-4 0a2 1.7 0 1 1 4 0z M13.5 10.3a2 1.7 0 1 1-4 0a2 1.7 0 1 1 4 0z",
	.Archive    = "M1.5 2.5h13v3.5h-13z M2.5 6v7.5h11v-7.5 M6.5 9h3",
	.Moon       = "M13.5 9.5a6 6 0 1 1-7-7a5 5 0 0 0 7 7z",
	.Sun        = "M11 8a3 3 0 1 1-6 0a3 3 0 1 1 6 0z M8 1.5v1 M8 13.5v1 M1.5 8h1 M13.5 8h1 M3.4 3.4l.7 .7 M11.9 11.9l.7 .7 M3.4 12.6l.7-.7 M11.9 4.1l.7-.7",
	.Contrast   = "M14.5 8a6.5 6.5 0 1 1-13 0a6.5 6.5 0 1 1 13 0z M8 1.5v13 M8 5h5.5 M8 8h6.5 M8 11h5.5",
	.Bar_Top    = "M1.5 2.5h13v11h-13z M1.5 5.5h13",
	.Bar_Bottom = "M1.5 2.5h13v11h-13z M1.5 10.5h13",
	.Camera     = "M1.5 4.5h3.5l1-2h4l1 2h3.5v9h-13z M10.5 8.8a2.5 2.5 0 1 1-5 0a2.5 2.5 0 1 1 5 0z",
	.Crop       = "M4.5 1.5v10h10 M1.5 4.5h10v10",
	.Lock       = "M3 7h10v7.5h-10z M5 7v-2.5a3 3 0 0 1 6 0v2.5 M8 10v1.5",
	.Restart    = "M13.5 8a5.5 5.5 0 1 1-1.8-4.1 M12 1.5v3h-3",
	.Power      = "M8 1.5v6 M4.5 3.7a5.7 5.7 0 1 0 7 0",
	.Look       = "M11.5 7a4.5 4.5 0 1 1-9 0a4.5 4.5 0 1 1 9 0z M10.3 10.3l3.7 3.7",
	.Equals     = "M3 6h10 M3 10h10",
	.Command    = "M3.5 3.5l5 4.5l-5 4.5 M9 13h4",
}

ICON_MOST  :: 96 // our choice, pixels
ICON_EDGES :: 768 // our choice: more than any of them has

@(private = "file")
g_raster: draw.Raster

// For a program of the system. The names of the icons are theirs.
app_icon :: proc "contextless" (name: string) -> Icon {
	@(static, rodata) NAMES := [?]struct {name: string, icon: Icon} {
		{"terminal", .Terminal}, {"files", .Files}, {"monitor", .Monitor}, {"settings", .Settings}, {"storage", .Storage},
		{"guide", .Guide}, {"calc", .Calc}, {"calendar", .Calendar}, {"clock", .Clock}, {"notes", .Notes}, {"glyphs", .Glyphs},
		{"maps", .Maps}, {"browse", .Browse}, {"paint", .Paint}, {"view", .View}, {"read", .Read}, {"record", .Record},
		{"play", .Music}, {"edit", .Text}, {"doom", .Doom}, {"mines", .Mines}, {"tetris", .Tetris}, {"solitaire", .Solitaire},
		{"chess", .Chess}, {"scene", .Scene}, {"gift", .Gift}, {"sheet", .Sheet}, {"inspect", .Inspect}, {"compare", .Compare},
		{"synth", .Synth}, {"tracker", .Tracker},
	}
	for n in NAMES {
		if n.name == name {
			return n.icon
		}
	}
	return .Program
}

// In the middle of the height of `r`, at its left.
icon_draw :: proc "contextless" (to: draw.Surface, icon: Icon, r: draw.Rect, size: int, color: u32) {
	@(static) memory: [ICON_EDGES * 84 + ICON_MOST * 16 + ICON_MOST * 8 + 1024]u8
	if g_raster.edges == nil && !draw.raster_open(&g_raster, memory[:], ICON_MOST, ICON_MOST, ICON_EDGES) {
		return
	}
	side := min(size, ICON_MOST - 2)
	x, y := r.x, r.y + (r.h - side) / 2
	ops: [96]draw.Path_Op
	points: [192][2]f64
	path := draw.path_open(ops[:], points[:])
	svg.path_read(&path, g_shapes[icon])
	place := draw.mat2d_concat(draw.mat2d_scale(f64(side) / 16, f64(side) / 16), draw.mat2d_translate(f64(x), f64(y)))
	clip := draw.clip_open(draw.intersect(to.clip, {x - 1, y - 1, side + 2, side + 2}), nil)
	paint := draw.Paint{color = color, alpha = 255, blend = .Light}
	pen := draw.Stroke{width = 1.25, least = 1, cap = .Round, join = .Round}
	draw.path_stroke(&g_raster, to, &clip, &path, place, &pen, &paint)
}
