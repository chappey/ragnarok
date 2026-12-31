package wm

import "base:intrinsics"
import "lib:draw"
import "lib:ipc"
import "lib:sys"

/*
The pointer, whose shape tells what a button would do where it is. The card draws it above everything, or else we do.
The image that the card gets points with its first pixel. So one that points with its middle is given further up and to
the left, and is cut at the edges of a monitor, where that cannot be. [doc:services/05-wm#5] (5.18)
*/

Pointer :: enum {
	Arrow,
	Wide, // pulls a side
	High,
	Down, // pulls a corner: from the top left to the bottom right, or the other two
	Up,
	Cross, // chooses a part of the screen
	Fist, // holds something
}

POINTER_SIDE :: 20 // of the square that the shapes are in, and pixels on a small screen

@(private = "file", rodata)
g_pointer_shapes := [Pointer]string {
	.Arrow = "M1.5 1.5v14.2l3.5-3.2l2.4 5.4l2.5-1.1l-2.4-5.3h4.7z",
	.Wide  = "M1.8 10l4.4-4.4v2.9h7.6v-2.9l4.4 4.4l-4.4 4.4v-2.9h-7.6v2.9z",
	.High  = "M10 1.8l4.4 4.4h-2.9v7.6h2.9l-4.4 4.4l-4.4-4.4h2.9v-7.6h-2.9z",
	.Down  = "M4 4h6.2l-2.1 2.1l5.8 5.8l2.1-2.1v6.2h-6.2l2.1-2.1l-5.8-5.8l-2.1 2.1z",
	.Up    = "M16 4h-6.2l2.1 2.1l-5.8 5.8l-2.1-2.1v6.2h6.2l-2.1-2.1l5.8-5.8l2.1 2.1z",
	.Cross = "M9.3 2h1.4v7.3h7.3v1.4h-7.3v7.3h-1.4v-7.3h-7.3v-1.4h7.3z",
	.Fist  = "M4.4 9.6v-1.4a1.4 1.4 0 0 1 2.8 0v-1.2a1.4 1.4 0 0 1 2.8 0v-.2a1.4 1.4 0 0 1 2.8 0v.8a1.4 1.4 0 0 1 2.8 0v4.4c0 3-1.8 5-4.8 5h-1.6c-2.2 0-3.4-.8-4.4-2.6l-1.6-2.8c-.6-1.2.4-2.2 1.2-2z",
}
FIST_LINES :: "M7.2 8.2v2 M10 7v3 M12.8 7.6v2.4"

@(private = "file")
g_image: struct {
	shape:  Pointer,
	scale:  f64, // 0: there is no image yet
	pixels: [ipc.POINTER_SIZE * ipc.POINTER_SIZE]u32, // 0xAARRGGBB
	cut:    [2]int, // of the image that the card has, at the left and the top
}
g_pointer_hidden: bool // a window holds the mouse

@(private = "file")
pointer_scale :: proc "contextless" () -> f64 {
	return clamp(f64(g_screen.h) / 800, 1, ipc.POINTER_SIZE / POINTER_SIDE)
}

// What it points with, from the top left of its image.
@(private = "file")
pointer_tip :: proc "contextless" () -> int {
	at: f64 = 1 if g_image.shape == .Arrow else POINTER_SIDE / 2
	return int(at * pointer_scale())
}

@(private = "file")
pointer_rect :: proc "contextless" (at: [2]int) -> Rect {
	tip, side := pointer_tip(), int(POINTER_SIDE * pointer_scale()) + 1
	return {at.x - tip, at.y - tip, side, side}
}

// White with a black line around it. A pixel that is only partly there is black, so it is the same whether or not the
// card takes the colors for multiplied with their alpha.
@(private = "file")
image_make :: proc "contextless" () {
	SIZE :: ipc.POINTER_SIZE
	@(static) inside, all: [SIZE * SIZE]u32 // how much of each pixel, as a gray
	inside, all = {}, {}
	white, black := draw.Paint{color = 0xFFFFFF, alpha = 255}, draw.Paint{alpha = 255}
	shape, scale := g_pointer_shapes[g_image.shape], g_image.scale
	to := draw.surface(&all[0], SIZE, SIZE, SIZE)
	shape_draw(to, shape, {}, scale, 0, white)
	shape_draw(to, shape, {}, scale, 2, white)
	to = draw.surface(&inside[0], SIZE, SIZE, SIZE)
	shape_draw(to, shape, {}, scale, 0, white)
	if g_image.shape == .Fist {
		shape_draw(to, FIST_LINES, {}, scale, 0.9, black)
	}
	for &pixel, i in g_image.pixels {
		alpha := all[i] & 0xFF
		pixel = alpha << 24 | (inside[i] & 0xFFFFFF if alpha == 255 else 0)
	}
}

@(private = "file")
pointer_wanted :: proc "contextless" () -> Pointer {
	sides := g_drag.sides
	switch {
	case g_lock.on:          return .Arrow
	case g_snip != .Off:     return .Cross
	case g_carry.from != 0:  return .Fist
	case g_drag.window >= 0: // as below
	case g_held > 0:         return .Arrow
	case:
		w: int
		if w, sides = edge_at(g_pointer); w < 0 {
			return .Arrow
		}
	}
	switch {
	case sides == {}:        return .Fist
	case sides.y == 0:       return .Wide
	case sides.x == 0:       return .High
	case sides.x == sides.y: return .Down
	}
	return .Up
}

// Changes the image if it is another one, and hides it while a window holds the mouse.
pointer_look :: proc "contextless" () {
	shape, hidden := pointer_wanted(), captor() >= 0
	is_other := shape != g_image.shape || pointer_scale() != g_image.scale
	if !is_other && hidden == g_pointer_hidden {
		return
	}
	pointer_dirty(g_pointer)
	g_pointer_hidden = hidden
	if is_other {
		g_image.shape, g_image.scale = shape, pointer_scale()
		image_make()
		pointer_dirty(g_pointer)
	}
	pointer_give(anew = true)
}

// For whoever records it, and for us where we draw it.
@(private = "file")
pointer_dirty :: proc "contextless" (at: [2]int) {
	capture_know(pointer_rect(at), pointer = true)
	if g_known.direct {
		dirty_add(pointer_rect(at))
	}
}

// Tells the card where it is, and what it looks like if that is new.
@(private = "file")
pointer_give :: proc "contextless" (anew: bool) {
	SIZE :: ipc.POINTER_SIZE
	if g_known.direct || g_image.scale == 0 {
		return
	}
	d, on, r := g_display, g_monitors[monitor_at(g_pointer)].rect, pointer_rect(g_pointer)
	cut := [2]int{max(on.x - r.x, 0), max(on.y - r.y, 0)}
	if anew || cut != g_image.cut {
		g_image.cut = cut
		for &pixel, i in d.pointer_image.pixels {
			x, y := i % SIZE + cut.x, i / SIZE + cut.y
			pixel = g_image.pixels[y * SIZE + x] if x < SIZE && y < SIZE else 0
		}
		brightness_dim(d.pointer_image.pixels[:])
		intrinsics.volatile_store(&d.pointer_hidden, b32(g_pointer_hidden))
		intrinsics.atomic_add(&d.pointer_shapes, 1)
	}
	intrinsics.atomic_store((^u32)(&d.pointer), transmute(u32)[2]u16{u16(r.x + cut.x), u16(r.y + cut.y)})
	sys.event_raise(g_display_peer)
}

// For another brightness: the card draws it as it is.
pointer_dim :: proc "contextless" () {
	pointer_give(anew = true)
}

// For another size of the screen.
pointer_fit :: proc "contextless" () {
	g_pointer = pointer_place(g_pointer)
	g_image.scale = 0
	pointer_look()
}

// The nearest place that some monitor shows
@(private = "file")
pointer_place :: proc "contextless" (to: [2]int) -> [2]int {
	x := clamp(to.x, 0, g_screen.w - 1)
	r := g_monitors[monitor_at({x, 0})].rect
	return {clamp(x, r.x, r.x + r.w - 1), clamp(to.y, r.y, r.y + r.h - 1)}
}

pointer_move :: proc "contextless" (to: [2]int) {
	was := g_pointer
	g_pointer = pointer_place(to)
	if g_pointer != was {
		pointer_dirty(was)
		pointer_dirty(g_pointer)
		pointer_give(anew = false)
	}
}

pointer_draw :: proc "contextless" (to: draw.Surface) {
	if g_pointer_hidden {
		return
	}
	place := pointer_rect(g_pointer)
	r := draw.intersect(to.clip, place)
	for y in r.y ..< r.y + r.h {
		row := g_image.pixels[(y - place.y) * ipc.POINTER_SIZE:]
		for x in r.x ..< r.x + r.w {
			if color := row[x - place.x]; color >> 24 != 0 {
				pixel := &to.pixels[y * to.pitch + x]
				pixel^ = draw.blend_plain(pixel^, color & 0xFFFFFF, color >> 24)
			}
		}
	}
}
