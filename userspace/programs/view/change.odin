package view

import "lib:app"
import "lib:draw"
import "lib:fmt"
import "lib:image"
import "lib:ipc"
import "lib:theme"

// Cutting, turning and mirroring what is shown, and saving that beside the original, which stays as it is.

COPIES_MOST :: 999 // our choice: numbers that are tried for the name of a copy
QUALITY     :: 92 // our choice, of the copy of a JPEG: what is lost once more is hard to see

g_shape: image.Shape // how g_picture is seen
g_cutting: bool
g_cut: draw.Rect // of the shape: what stays. Empty until the mouse has chosen
g_cut_from: [2]int
g_note: [160]u8 // about the last save, until something else is done
g_note_text: string
g_note_wrong: bool
g_beside: ^ipc.Files // the folder that the picture is in, or one above it. nil: there is none
g_beside_path: string // from there to it, with a slash at the end unless it is empty

note_set :: proc "contextless" (wrong: bool, parts: ..string) {
	count := 0
	for part in parts {
		count += copy(g_note[count:], part)
	}
	g_note_text, g_note_wrong = string(g_note[:count]), wrong
}

is_changed :: proc "contextless" () -> bool {
	return g_picture.pixels != nil && g_shape != image.shape_whole(&g_picture)
}

turn :: proc "contextless" (times: int) {
	if g_picture.pixels != nil {
		for _ in 0 ..< times {
			image.shape_turn(&g_shape)
		}
		g_cut = {}
	}
}

mirror :: proc "contextless" (across: bool) {
	if g_picture.pixels != nil {
		image.shape_flip(&g_shape, across)
		g_cut = {}
	}
}

cut_begin :: proc "contextless" () {
	g_cutting, g_cut = g_picture.pixels != nil, {}
}

cut_apply :: proc "contextless" () {
	if !draw.is_empty(g_cut) {
		image.shape_cut(&g_shape, g_cut.x, g_cut.y, g_cut.w, g_cut.h)
		g_fitted = true
	}
	g_cutting, g_cut = false, {}
}

// The mouse with the button down. `first`: it just went down.
cut_drag :: proc "contextless" (first: bool) {
	at := [2]int {
		clamp((g_pointer_x - g_left) * ONE / g_zoom, 0, g_shape.width - 1),
		clamp((g_pointer_y - g_top) * ONE / g_zoom, 0, g_shape.height - 1),
	}
	if first {
		g_cut_from, g_cut = at, {}
		return
	}
	a, b := g_cut_from, at
	g_cut = {min(a.x, b.x), min(a.y, b.y), abs(a.x - b.x) + 1, abs(a.y - b.y) + 1}
}

// Darkens what would go.
cut_draw :: proc "contextless" () {
	if !g_cutting {
		return
	}
	target := app.g_target
	view := draw.Rect{0, 0, g_view_width, g_view_height}
	left, top := g_left + g_cut.x * g_zoom / ONE, g_top + g_cut.y * g_zoom / ONE
	stays := draw.Rect{left, top, g_left + (g_cut.x + g_cut.w) * g_zoom / ONE - left, g_top + (g_cut.y + g_cut.h) * g_zoom / ONE - top}
	shown := draw.intersect(view, {g_left, g_top, scaled(g_shape.width), scaled(g_shape.height)})
	for y in shown.y ..< shown.y + shown.h {
		for &pixel, i in target.pixels[y * target.pitch + shown.x:][:shown.w] {
			if draw.is_empty(g_cut) || !draw.contains(stays, {shown.x + i, y}) {
				pixel = pixel >> 1 & 0x7F7F7F
			}
		}
	}
	if !draw.is_empty(g_cut) {
		draw.stroke(draw.clipped(target, view), draw.inset(stays, -1), 1, theme.ACCENT)
	}
}

// Under the next free name like it, never its own.
copy_save :: proc "contextless" () {
	if g_picture.pixels == nil {
		return
	}
	if g_beside == nil || !g_beside.writable {
		note_set(true, "Not saved: this was opened only to read")
		return
	}
	name := name_now()
	stem := len(name)
	for i in 0 ..< len(name) {
		if name[i] == '.' {
			stem = i
		}
	}
	path: [ipc.PATH_BYTES_MOST]u8
	for number in 1 ..= COPIES_MOST {
		digits: [20]u8
		count := 0
		for part in ([5]string{g_beside_path, name[:stem], "_edit", fmt.format_u64(&digits, u64(number)) if number > 1 else "", ".jpg" if g_picture.is_jpeg else ".png"}) {
			if count + len(part) > len(path) {
				note_set(true, "Not saved: the name is too long")
				return
			}
			count += copy(path[count:], part)
		}
		whole := string(path[:count])
		error := ipc.fs_call(g_beside, .Open, whole)
		if error == .None {
			continue
		}
		if error == .Not_Found {
			error = image.save(g_beside, whole, &g_picture, g_shape, QUALITY if g_picture.is_jpeg else 0)
		}
		if error != .None {
			note_set(true, "Not saved: ", ipc.fs_error_text(error))
		} else {
			note_set(false, "Saved ", whole[len(g_beside_path):])
		}
		return
	}
	note_set(true, "Not saved: there are too many copies")
}