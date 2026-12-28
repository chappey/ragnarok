package view

import "lib:draw/image"
import "lib:draw/svg"

// SVG. The picture of it is drawn anew for each size of the window and each zoom, so it stays sharp. To be cut,
// turned, mirrored, copied or saved it is fixed: a picture like the others, in the size that the file gives it.

DRAWING_PIXELS :: 8_000_000 // our choice: larger ones are scaled up from this

g_drawing: ^svg.Drawing // nil: what is shown is none
g_drawing_error: svg.Error
g_scale := f64(1) // of the drawing, to g_picture
g_fixed: bool

is_drawing :: proc "contextless" () -> bool {
	return g_drawing != nil && !g_fixed
}

drawing_drop :: proc "contextless" () {
	svg.file_drop(g_drawing)
	g_drawing, g_drawing_error, g_scale, g_fixed = nil, .None, 1, false
}

drawing_zoom :: proc "contextless" () -> int {
	return int(g_scale * ONE + 0.5)
}

drawing_zoom_set :: proc "contextless" (zoom, around_x, around_y: int) {
	scale := f64(zoom) / ONE
	g_left = around_x - int(f64(around_x - g_left) * scale / g_scale)
	g_top = around_y - int(f64(around_y - g_top) * scale / g_scale)
	g_scale, g_fitted = scale, false
}

// What it is drawn in, to be shown as this large.
drawing_size :: proc "contextless" (width, height: f64) -> [2]int {
	most := max(width * height / DRAWING_PIXELS, width / image.SIDE_MOST, height / image.SIDE_MOST)
	x, y := width, height
	for most > 1 { // halves are enough: nobody sees the pixels then
		x, y, most = max(x / 2, 1), max(y / 2, 1), most / 4 if width * height > DRAWING_PIXELS else most / 2
	}
	return {min(int(x + 0.001), image.SIDE_MOST), min(int(y + 0.001), image.SIDE_MOST)}
}

drawing_make :: proc "contextless" (size: [2]int) {
	if g_picture.pixels == nil || g_picture.width != size.x || g_picture.height != size.y {
		image.drop(&g_picture)
		g_picture, g_drawing_error = svg.picture(g_drawing, size.x, size.y, loading_check)
		g_shape = image.shape_whole(&g_picture)
		info_forget()
		if g_picture.pixels == nil {
			g_refused = svg.error_text(g_drawing_error)
		}
	}
}

// What comes out must not depend on the size of the window.
drawing_fix :: proc "contextless" () {
	if !is_drawing() || g_picture.pixels == nil {
		return
	}
	d := g_drawing
	drawing_make(drawing_size(max(f64(int(d.width + 0.5)), 1), max(f64(int(d.height + 0.5)), 1)))
	scale := f64(g_picture.width) / d.width
	g_zoom = max(int(g_scale / scale * ONE + 0.5), 1)
	g_scale, g_fixed = scale, true
}

// Draws it if it is not there in the size that it has to have now.
drawing_follow :: proc "contextless" () {
	if g_fixed && !g_cutting && !is_shaped() { // as it was
		g_scale *= f64(g_zoom) / ONE
		g_fixed = false
	}
	if !is_drawing() || g_view_width <= 0 || g_view_height <= 0 {
		return
	}
	d := g_drawing
	if g_fitted {
		g_scale = min(f64(g_view_width) / d.width, f64(g_view_height) / d.height)
	}
	width, height := max(d.width * g_scale, 1), max(d.height * g_scale, 1)
	size := drawing_size(width, height)
	drawing_make(size)
	g_zoom = max(int(width * ONE / f64(size.x)), ONE) if width > f64(size.x) + 1 else ONE
}
