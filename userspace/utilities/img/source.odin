package img

import "lib:draw"
import "lib:draw/font"
import "lib:draw/image"
import "lib:ipc"
import "lib:system/utility"
import "lib:text/utf8"

shape_source :: proc "contextless" (y: int, into: []u32) {
	image.shape_row(&g_picture, g_shape, y, into)
}

g_pad: struct {
	ground:      u32,
	x, y, width: int, // where the picture is
}

pad_source :: proc "contextless" (y: int, into: []u32) {
	for &pixel in into {
		pixel = g_pad.ground
	}
	if row := y - g_pad.y; row >= 0 && row < g_shape.height {
		part := into[g_pad.x:][:g_shape.width]
		shape_source(row, part)
		for &pixel in part {
			pixel = over(pixel, g_pad.ground)
		}
	}
}

// What the picture has of transparency stays as it is, unlike in pad with a color.
border_source :: proc "contextless" (y: int, into: []u32) {
	for &pixel in into {
		pixel = g_pad.ground
	}
	if row := y - g_pad.y; row >= 0 && row < g_shape.height {
		shape_source(row, into[g_pad.x:][:g_shape.width])
	}
}

g_overlay_at: [2]int // of the top one, in the other

overlay_source :: proc "contextless" (y: int, into: []u32) {
	@(static) above: [image.SIDE_MOST]u32
	shape_source(y, into)
	top := &g_top
	row := y - g_overlay_at.y
	if row < 0 || row >= top.height {
		return
	}
	image.shape_row(top, image.shape_whole(top), row, above[:])
	for x in max(g_overlay_at.x, 0) ..< min(g_overlay_at.x + top.width, len(into)) {
		into[x] = over(above[x - g_overlay_at.x], into[x])
	}
}

g_adjust: struct {
	levels: [256]u8,
	gray:   bool,
}

adjust_source :: proc "contextless" (y: int, into: []u32) {
	shape_source(y, into)
	for &pixel in into {
		r, g, b := pixel >> 16 & 255, pixel >> 8 & 255, pixel & 255
		if g_adjust.gray { // the weights of light in ITU-T T.871, 7
			light := (r * 299 + g * 587 + b * 114 + 500) / 1000
			r, g, b = light, light, light
		}
		l := &g_adjust.levels
		pixel = pixel & 0xFF000000 | u32(l[r]) << 16 | u32(l[g]) << 8 | u32(l[b])
	}
}

invert_source :: proc "contextless" (y: int, into: []u32) {
	shape_source(y, into)
	for &pixel in into {
		pixel ~= 0xFFFFFF
	}
}

/*
What is drawn over a picture. It is first drawn white on a black row of its own, which then tells how much of the
color each pixel gets. So it does not matter what the picture has there, or if that is transparent.
*/
g_mark: struct {
	is_line: bool,
	a, b:    [2]int, // a rectangle: b is its size
	thick:   int,
	size:    int, // of the text
	color:   u32,
	text:    string,
	cover:   []u32, // the row
	drawer:  ^font.Renderer,
}

mark_text_open :: proc "contextless" () {
	m := &g_mark
	m.drawer = (^font.Renderer)(ipc.memory_new(size_of(font.Renderer)))
	file := ipc.font_request(.Mono)
	if file == nil || !font.text_open(m.drawer, file, m.size) {
		utility.fail("the font cannot be used at that size")
	}
}

mark_begin :: proc "contextless" () {
	g_mark.cover = ([^]u32)(ipc.memory_new(g_shape.width * size_of(u32)))[:g_shape.width]
}

mark_source :: proc "contextless" (y: int, into: []u32) {
	WHITE :: 0xFFFFFF
	m := &g_mark
	shape_source(y, into)
	width := len(into)
	for &pixel in m.cover {
		pixel = 0
	}
	// As if the memory began with row 0: only the row in the clip is ever touched.
	to := draw.surface(raw_data(m.cover)[-y * width:], width, width, g_shape.height)
	to = draw.clipped(to, {0, y, width, 1})
	switch {
	case m.drawer != nil:
		x := m.a.x
		for rest := transmute([]u8)m.text; len(rest) > 0; {
			character, count := utf8.decode_rune(rest)
			if count == 0 {
				character, count = '?', 1
			}
			font.ink_put(m.drawer, to, x, m.a.y, character, WHITE, 0)
			x += m.drawer.width
			rest = rest[count:]
		}
	case m.is_line:
		// A square pen, with its middle on the line
		for i in 0 ..< m.thick {
			for j in 0 ..< m.thick {
				if i == 0 || j == 0 || i == m.thick - 1 || j == m.thick - 1 {
					by := [2]int{i, j} - m.thick / 2
					draw.line(to, m.a + by, m.b + by, WHITE)
				}
			}
		}
	case:
		draw.stroke(to, {m.a.x, m.a.y, m.b.x, m.b.y}, m.thick, WHITE)
	}
	for cover, x in m.cover {
		if cover != 0 {
			into[x] = over(cover & 255 << 24 | m.color, into[x])
		}
	}
}
