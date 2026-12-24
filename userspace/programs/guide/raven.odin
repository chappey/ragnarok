package guide

import "lib:draw"
import "lib:math"
import "lib:svg"

// The raven: one drawing of flat areas and lines, whose head and wing turn. That makes all of its poses, at any size.

Pose :: struct {
	head: f64, // degrees that it is turned up
	wing: f64, // degrees that it is lifted
	eye:  Eye,
}

Eye :: enum u8 {
	Open,
	Shut,
	Bright,
}

TILT    :: 13.0 // our choice: of the head while it waits for the user
LIFT    :: 16.0 // our choice: of the wing at most, while it is pleased

@(private = "file")
SQUARE :: 96 // units of the paths

@(private = "file")
ICE :: 0x6ECDF5
@(private = "file")
EMBERS :: 0xF55F2D
@(private = "file")
FIRE :: 0xFFBE46
@(private = "file")
NIGHT :: 0x161920

@(private = "file")
Part :: struct {
	turns: enum u8 {None, Head, Wing},
	eye:   bit_set[Eye], // only with these. None: always
	path:  string, // as the attribute `d`. https://www.w3.org/TR/SVG2/paths.html#PathData
	color: u32,
	width: f64, // of a line. 0: an area
	alpha: u8, // 0: 255
}

@(private = "file", rodata)
g_parts := [?]Part {
	// The perch and the legs
	{path = "M20 88H76", color = 0x4A5468, width = 3},
	{path = "M27 88H36", color = EMBERS, width = 3},
	{path = "M44 76L42 87M54 77L53 87", color = 0x59657C, width = 2.6},
	// The body, the breast and the tail
	{path = "M40 24L56 20L66 36L78 54L85 72L94 91L84 88L79 94L68 79L56 81L42 75L33 62L31 46Z", color = 0x2A303D},
	{path = "M31 46L33 62L42 75L56 81L50 60L39 44Z", color = 0x3B4456},
	{path = "M68 79L79 94L84 88L94 91L85 72L74 66Z", color = 0x232935},
	{path = "M68 79L79 94L84 88L94 91L85 72", color = 0x59657C, width = 1.2},
	// The wing
	{turns = .Wing, path = "M52 34L65 37L77 54L83 78L73 72L71 80L62 71L58 75L50 58Z", color = 0x1A1F29},
	{turns = .Wing, path = "M65 37L77 54L83 78", color = ICE, width = 1.7},
	{turns = .Wing, path = "M58 46L68 59L73 72M55 54L61 63L62 71", color = ICE, width = 1.1, alpha = 140},
	// The head, the beak from its shadow to its light, and the throat
	{turns = .Head, path = "M29 20L42 12L54 13L62 21L66 36L56 46L48 44L45 51L40 45L35 50L33 42L29 34Z", color = 0x2A303D},
	{turns = .Head, path = "M42 12L54 13L62 21L66 36L54 27Z", color = 0x3B4456},
	{turns = .Head, path = "M12 32L30 32L31 37L17 35Z", color = 0x454F61},
	{turns = .Head, path = "M31 18.5L20 20L9 26L1 35L12 32L30 32Z", color = 0x66738C},
	{turns = .Head, path = "M31 18.5L20 20L9 26L1 35L14 27.5L30 25Z", color = 0x8391AB},
	{turns = .Head, path = "M42 12L54 13L62 21L66 36", color = ICE, width = 1.7},
	{turns = .Head, path = "M33 42L35 50L40 45L45 51L48 44", color = EMBERS, width = 1.6},
	// The eye
	{turns = .Head, eye = {.Open}, path = "M35 25L41 20.5L48 24L42 29.5Z", color = FIRE},
	{turns = .Head, eye = {.Bright}, path = "M34 25L41 19L49.5 24L42 31Z", color = FIRE},
	{turns = .Head, eye = {.Open, .Bright}, path = "M41.5 22.6V27.4", color = NIGHT, width = 2.4},
	{turns = .Head, eye = {.Shut}, path = "M35.5 25.5L41.5 27.5L47.5 24.5", color = FIRE, width = 1.8},
	{turns = .Head, eye = {.Bright}, path = "M29 11V3M25 7H33", color = FIRE, width = 1.8},
}

// Draws it into a square whose top left is at (x, y).
raven_draw :: proc "contextless" (to: draw.Surface, x, y, side: int, pose: Pose) {
	scale := f64(side) / SQUARE
	place := draw.mat2d_concat(draw.mat2d_scale(scale, scale), draw.mat2d_translate(f64(x), f64(y)))
	turned := [3]draw.Mat2D {
		place,
		draw.mat2d_concat(turn_around({50, 34}, pose.head), place),
		draw.mat2d_concat(turn_around({58, 38}, -pose.wing), place),
	}
	for part in g_parts {
		if part.eye != {} && pose.eye not_in part.eye {
			continue
		}
		path := path_new(part.path)
		alpha := part.alpha if part.alpha != 0 else 255
		if part.width == 0 {
			layer_fill(to, &path, turned[part.turns], part.color, alpha)
		} else {
			layer_stroke(to, &path, turned[part.turns], part.width, part.color, alpha)
		}
	}
}

@(private = "file")
turn_around :: proc "contextless" (middle: [2]f64, degrees: f64) -> draw.Mat2D {
	there := draw.mat2d_translate(-middle.x, -middle.y)
	return draw.mat2d_concat(draw.mat2d_concat(there, draw.mat2d_rotate(degrees * math.PI / 180)), draw.mat2d_translate(middle.x, middle.y))
}

// -- Layers: pixels of 0xAARRGGBB, drawn on nothing. What is behind them comes only in the window manager --

@(private = "file")
EDGES :: 512 // our choice: more than any path here has
@(private = "file")
WIDTH_MOST :: 2048 // our choice: pixels of a picture
@(private = "file")
HEIGHT_MOST :: 2048

@(private = "file")
g_raster: draw.Raster

@(private = "file")
Ink :: struct {
	to:    draw.Surface,
	color: u32,
	alpha: u32,
}

path_new :: proc "contextless" (text: string) -> draw.Path {
	@(static) ops: [64]draw.Path_Op
	@(static) points: [192][2]f64
	path := draw.path_open(ops[:], points[:])
	svg.path_read(&path, text)
	return path
}

layer_fill :: proc "contextless" (to: draw.Surface, path: ^draw.Path, place: draw.Mat2D, color: u32, alpha: u8 = 255) {
	if raster_ready() {
		ink, clip := Ink{to, color, u32(alpha)}, draw.clip_open(to.clip, nil)
		draw.path_cover(&g_raster, &clip, path, place, .Non_Zero, ink_put, rawptr(&ink))
	}
}

layer_stroke :: proc "contextless" (to: draw.Surface, path: ^draw.Path, place: draw.Mat2D, width: f64, color: u32, alpha: u8 = 255) {
	if raster_ready() {
		ink, clip := Ink{to, color, u32(alpha)}, draw.clip_open(to.clip, nil)
		pen := draw.Stroke{width = width, least = 1, cap = .Round, join = .Round}
		draw.path_stroke_cover(&g_raster, &clip, path, place, &pen, ink_put, rawptr(&ink))
	}
}

@(private = "file")
raster_ready :: proc "contextless" () -> bool {
	@(static) memory: [EDGES * 84 + WIDTH_MOST * 16 + HEIGHT_MOST * 8 + 1024]u8
	return g_raster.edges != nil || draw.raster_open(&g_raster, memory[:], WIDTH_MOST, HEIGHT_MOST, EDGES)
}

@(private = "file")
ink_put :: proc "contextless" (user_ptr: rawptr, x, y: int, cover: []u8) {
	ink := (^Ink)(user_ptr)
	for &pixel, i in ink.to.pixels[y * ink.to.pitch + x:][:len(cover)] {
		pixel = layer_mix(pixel, ink.color, u32(cover[i]) * ink.alpha / 255)
	}
}

// `part` of 255 of a color over a pixel that may be clear itself.
layer_mix :: proc "contextless" (below, color, part: u32) -> u32 {
	left := (below >> 24) * (255 - part) / 255
	whole := part + left
	if whole == 0 {
		return 0
	}
	return whole << 24 | draw.blend_plain(below & 0xFFFFFF, color, part * 255 / whole)
}
