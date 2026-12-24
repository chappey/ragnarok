package view

import "lib:ipc"

// What moves by itself: a zoom on its way to the next step, the picture that a key pushes, and going on to the next
// picture. All of it is by the clock, so a slow machine only sees fewer pictures of the same way.

GLIDE_US  :: u64(16_000) // our choice: between two pictures
GLIDE_TAU :: 45_000.0 // our choice: microseconds in which all but some third of the way is behind

Glide :: struct {
	zooms, pans: bool,
	zoom:        int, // where it goes
	fits:        bool, // and then it stays as large as the window
	around:      [2]int, // the place in the window that keeps
	point:       [2]f64, // this one of the picture there
	rest:        [2]f64, // pixels that are still to go
	last_us:     u64,
}

g_glide: Glide

glides :: proc "contextless" () -> bool {
	return g_glide.zooms || g_glide.pans
}

@(private = "file")
glide_begin :: proc "contextless" () {
	if !glides() {
		g_glide.last_us = ipc.now_us()
	}
}

glide_zoom :: proc "contextless" (zoom: int, around: [2]int, fits := false) {
	glide_begin()
	g := &g_glide
	g.zooms, g.pans, g.rest = true, false, {}
	g.zoom, g.fits, g.around = zoom, fits, around
	g.point = {f64(around.x - g_left) / f64(g_zoom), f64(around.y - g_top) / f64(g_zoom)}
	g_fitted = false
}

glide_pan :: proc "contextless" (x, y: int) {
	glide_stop()
	glide_begin()
	g_glide.pans = true
	g_glide.rest += {f64(x), f64(y)}
}

// The zoom is at its end at once, as something else begins.
glide_stop :: proc "contextless" () {
	g := &g_glide
	if g.zooms {
		glide_place(g.zoom)
		g.zooms = false
		g_fitted = g.fits
	}
}

@(private = "file")
glide_place :: proc "contextless" (zoom: int) {
	g := &g_glide
	g_zoom = zoom
	g_left = int(f64(g.around.x) - g.point.x * f64(zoom))
	g_top = int(f64(g.around.y) - g.point.y * f64(zoom))
	view_settle()
}

// Goes on for as long as it has been.
glide_step :: proc "contextless" () {
	g := &g_glide
	if !glides() {
		return
	}
	now := ipc.now_us()
	passed := f64(clamp(now - g.last_us, 1000, 1_000_000))
	g.last_us = now
	part := passed / (passed + GLIDE_TAU) // near enough to what it would be exactly, and never more than all
	if g.zooms {
		zoom := g_zoom + int(f64(g.zoom - g_zoom) * part)
		if abs(g.zoom - zoom) * 200 <= g.zoom || zoom == g_zoom {
			glide_stop()
		} else {
			glide_place(max(zoom, 1))
		}
	}
	if g.pans {
		whole: [2]int
		for &pixels, i in whole {
			pixels = int(g.rest[i] * part)
			if pixels == 0 && abs(g.rest[i]) >= 1 { // the last ones, one by one
				pixels = 1 if g.rest[i] > 0 else -1
			}
			g.rest[i] -= f64(pixels)
		}
		view_pan(whole.x, whole.y)
		if abs(g.rest.x) < 1 && abs(g.rest.y) < 1 {
			g.pans, g.rest = false, {}
		}
	}
}
// -- Going through all pictures --

@(rodata)
g_pauses := [?]int{2, 3, 5, 10, 15, 30, 60} // our choice, in seconds

g_pause := 2 // of those
g_slides: bool
g_slide_us: u64 // when the next one comes

slides_toggle :: proc "contextless" () {
	if !g_slides && g_count < 2 {
		note_set(true, "There is only this picture")
		return
	}
	g_slides = !g_slides
	slides_wait()
	if g_slides {
		note_number("Slideshow. Seconds for each picture: ", g_pauses[g_pause])
	} else {
		note_set(false, "Slideshow stopped")
	}
}

slides_stop :: proc "contextless" () {
	g_slides = false
}

slides_wait :: proc "contextless" () {
	g_slide_us = ipc.now_us() + u64(g_pauses[g_pause]) * 1_000_000
}

pause_set :: proc "contextless" (way: int) {
	g_pause = clamp(g_pause + way, 0, len(g_pauses) - 1)
	slides_wait()
	note_number("Seconds for each picture: ", g_pauses[g_pause])
}
