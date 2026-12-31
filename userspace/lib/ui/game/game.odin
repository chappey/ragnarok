#+vet !unused-procedures
/*
What games do the same way: a loop that ticks at a fixed rate, a canvas of a fixed size on a window of any size, and
keys that are down. The program owns the loop. On top of lib:ui/app, which it does not need to call. Services 31
*/
// [doc:services/31#31]
package game

import "lib:draw"
import "lib:draw/font"
import "lib:ipc"
import "lib:math"
import "lib:sys"
import "lib:ui/app"

RATE          :: 60 // our choice, if there is none in Config
TICKS_AT_ONCE :: 4 // our choice: what is made up for at most if the machine is too slow

Config :: struct {
	width, height: int, // of the canvas in pixels. 0: as large as the window, so all is to be drawn when that changes
	rate:          int, // ticks in a second
	// The width of the whole picture by its height, if its pixels are not square: 4.0 / 3 for 320 by 200 of 1993.
	// It then fills the window. Otherwise each pixel becomes 1, 2, 3 or more wide, and what is left stays black.
	aspect:        f32,
	runs_unseen:   bool, // it goes on while the keys go elsewhere. Otherwise it pauses
}

@(private)
g_config: Config
@(private)
g_from_us: u64 // when the clock of the ticks began to run
@(private)
g_passed: u64 // ticks since then
@(private)
g_left: int // of these, still to be done
@(private)
g_ticks: u64
@(private)
g_focused: bool
@(private)
g_quit: bool
@(private)
g_canvas: draw.Surface
@(private)
g_canvas_memory: ipc.Buffer
@(private)
g_shown_memory: ipc.Buffer // the canvas as the window shows it
@(private)
g_has_window: bool // it has a size
@(private)
g_new: bool // the window shows nothing of the canvas yet
@(private)
g_due: bool // there may be something new to draw
@(private)
g_drawing: bool

// The first thing in program_main. Without a window the program ends here.
open :: proc "contextless" (start: ^ipc.Start, title: string, config: Config) {
	app.open(start, title)
	g_config = config
	if g_config.rate <= 0 {
		g_config.rate = RATE
	}
	g_from_us = ipc.now_us()
	g_due = true
}

// Shows what was drawn, and sleeps until there is a tick to do or a picture to draw. Closing the window ends
// the program, so this is only false after quit.
next :: proc "contextless" () -> bool {
	canvas_show()
	for !g_quit {
		events_take()
		window_look()
		deadline: u64
		if !is_paused() {
			rate := u64(g_config.rate)
			passed := (ipc.now_us() - g_from_us) * rate / 1_000_000
			g_left = min(g_left + int(passed - g_passed), TICKS_AT_ONCE)
			g_passed = passed
			deadline = g_from_us + math.ceil_div((passed + 1) * 1_000_000, rate)
		}
		if sound_fill() {
			deadline = min(deadline, ipc.now_us() + LEAD_US / 2)
		}
		if g_left > 0 || g_due && g_has_window {
			return true
		}
		app.wait(deadline)
	}
	return false
}

// True once for each tick that has passed: change the world by exactly that much, so that the game is the same on
// every machine. One that is too slow for it gets a slow game. https://gafferongames.com/post/fix_your_timestep/,
// but without pictures between two ticks: a game that wants more of them takes a higher rate.
tick :: proc "contextless" () -> bool {
	if g_left == 0 {
		return false
	}
	g_left -= 1
	g_ticks += 1
	g_due = true
	input_take()
	return true
}

// The canvas, if there is something to draw. The last picture is still in it, and only what changes is shown.
draw_begin :: proc "contextless" () -> (canvas: draw.Surface, ok: bool) {
	window_look()
	if !g_due || !g_has_window {
		return
	}
	g_due, g_drawing = false, true
	return g_canvas, true
}

// Ticks since the start, without the pauses
ticks :: proc "contextless" () -> u64 {
	return g_ticks
}

// There are no ticks meanwhile. One picture is drawn as it begins, which can say so.
is_paused :: proc "contextless" () -> bool {
	return !g_focused && !g_config.runs_unseen
}

// Lets next return false, for a game that has something to save.
quit :: proc "contextless" () {
	g_quit = true
}

// One line on the canvas, from its top left, in the font of the system. `size` is that of one em in pixels, from
// 8 to 48. Characters are kept for one size at a time.
text_draw :: proc "contextless" (canvas: draw.Surface, x, y, size: int, text: string, color: u32) {
	renderer := &app.g_grid.renderer
	if !font.text_resize(renderer, clamp(size, 8, 48)) {
		return
	}
	at := x
	for character in text {
		font.ink_put(renderer, canvas, at, y, character, color, 0)
		at += renderer.width
	}
}

// How much room a line takes
text_size :: proc "contextless" (size: int, text: string) -> (width, height: int) {
	renderer := &app.g_grid.renderer
	if !font.text_resize(renderer, clamp(size, 8, 48)) {
		return
	}
	for _ in text {
		width += renderer.width
	}
	return width, renderer.height
}

// The window may have come, or have another size.
@(private)
window_look :: proc "contextless" () {
	new: bool
	new, g_has_window = app.picture_begin()
	if !g_has_window || !new && g_canvas.pixels != nil {
		return
	}
	g_new, g_due = true, true
	width := g_config.width if g_config.width > 0 else app.g_target.width
	height := g_config.height if g_config.height > 0 else app.g_target.height
	if width != g_canvas.width || height != g_canvas.height {
		ipc.buffer_fit(&g_canvas_memory, width * height)
		ipc.buffer_fit(&g_shown_memory, width * height)
		g_canvas = draw.surface(g_canvas_memory.pixels, width, width, height)
	}
}

// Where the canvas is in the window
@(private)
canvas_place :: proc "contextless" () -> draw.Rect {
	room, canvas, aspect := app.g_target, g_canvas, g_config.aspect
	size: [2]int
	if times := min(room.width / canvas.width, room.height / canvas.height); aspect <= 0 && times > 0 {
		size = {canvas.width, canvas.height} * times
	} else {
		if aspect <= 0 {
			aspect = f32(canvas.width) / f32(canvas.height)
		}
		size.x = clamp(int(f32(room.height) * aspect + 0.5), 1, room.width)
		size.y = clamp(int(f32(size.x) / aspect + 0.5), 1, room.height)
	}
	return {(room.width - size.x) / 2, (room.height - size.y) / 2, size.x, size.y}
}

@(private)
canvas_show :: proc "contextless" () {
	if !g_drawing {
		return
	}
	g_drawing = false
	width, height := g_canvas.width, g_canvas.height
	top, end := height, 0
	for y in 0 ..< height {
		drawn := g_canvas.pixels[y * width:][:width]
		shown := g_shown_memory.pixels[y * width:][:width]
		for pixel, x in drawn {
			if pixel != shown[x] || g_new {
				sys.pixels_copy(raw_data(shown), raw_data(drawn), width)
				top, end = min(top, y), y + 1
				break
			}
		}
	}
	if end == 0 {
		return
	}
	place := canvas_place()
	rows := draw.Rect{0, place.y + top * place.h / height, app.g_target.width, 0}
	rows.h = place.y + math.ceil_div(end * place.h, height) - rows.y
	if g_new {
		g_new = false
		rows = app.g_target.clip
		draw.fill(app.g_target, rows, 0)
	}
	draw.stretch(draw.clipped(app.g_target, rows), place, g_canvas, g_canvas.clip)
	app.picture_show(rows.y, rows.y + rows.h)
}
