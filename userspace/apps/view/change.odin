package view

import "lib:draw"
import "lib:draw/image"
import "lib:fmt"
import "lib:ipc"
import "lib:strconv"
import "lib:strings"
import "lib:ui/app"
import "lib:ui/theme"

// Cutting, turning and mirroring what is shown, and saving that beside the original, which stays as it is.

COPIES_MOST :: 999 // our choice: numbers that are tried for the name of a copy
QUALITY     :: 92 // our choice, of the copy of a JPEG: what is lost once more is hard to see

g_shape: image.Shape // how g_picture is seen
g_cutting: bool
g_cut: draw.Rect // of the shape: what stays. Empty until the mouse has chosen
g_cut_from: [2]int
g_pasted: bool // it came from the clipboard, and is no file yet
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

// Cut, turned or mirrored
is_shaped :: proc "contextless" () -> bool {
	return g_picture.pixels != nil && g_shape != image.shape_whole(&g_picture)
}

is_changed :: proc "contextless" () -> bool {
	return is_shaped() || g_picture.pixels != nil && g_tone != {}
}

@(private = "file")
shape_begin :: proc "contextless" () -> bool {
	drawing_fix()
	glide_stop()
	slides_stop()
	return g_picture.pixels != nil
}

turn :: proc "contextless" (times: int) {
	if shape_begin() {
		for _ in 0 ..< times {
			image.shape_turn(&g_shape)
		}
		g_cut = {}
		state_add(.Shape)
	}
}

mirror :: proc "contextless" (across: bool) {
	if shape_begin() {
		image.shape_flip(&g_shape, across)
		g_cut = {}
		state_add(.Shape)
	}
}

cut_begin :: proc "contextless" () {
	g_cutting, g_cut = shape_begin(), {}
}

cut_apply :: proc "contextless" () {
	if !draw.is_empty(g_cut) {
		image.shape_cut(&g_shape, g_cut.x, g_cut.y, g_cut.w, g_cut.h)
		g_fitted = true
		state_add(.Shape)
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

// Darkens what would go, in this row.
cut_draw :: proc "contextless" (row: draw.Surface, y: int) {
	if !g_cutting {
		return
	}
	view := draw.Rect{0, 0, g_view_width, g_view_height}
	left, top := g_left + g_cut.x * g_zoom / ONE, g_top + g_cut.y * g_zoom / ONE
	stays := draw.Rect{left, top, g_left + (g_cut.x + g_cut.w) * g_zoom / ONE - left, g_top + (g_cut.y + g_cut.h) * g_zoom / ONE - top}
	shown := draw.intersect(view, {g_left, g_top, scaled(g_shape.width), scaled(g_shape.height)})
	for &pixel, i in row.pixels[shown.x:][:shown.w] {
		if draw.is_empty(g_cut) || !draw.contains(stays, {shown.x + i, y}) {
			pixel = pixel >> 1 & 0x7F7F7F
		}
	}
	if !draw.is_empty(g_cut) {
		draw.stroke(row, draw.inset(stays, -1), 1, theme.ACCENT)
	}
}

// A row of what is to be copied or saved, as 0xAARRGGBB.
@(private = "file")
row_make :: proc "contextless" (y: int, into: []u32) {
	image.shape_row(&g_picture, g_shape, y, into)
	if g_tone == {} {
		return
	}
	for &pixel in into[:g_shape.width] {
		pixel = pixel & 0xFF000000 | u32(g_levels[pixel >> 16 & 255]) << 16 | u32(g_levels[pixel >> 8 & 255]) << 8 | u32(g_levels[pixel & 255])
	}
}

// What is copied or saved has its colors as they were set, also if the user is just looking at the others.
@(private = "file")
colors_set :: proc "contextless" () {
	g_plain = false
	levels_make()
}

// What is shown goes to the clipboard, as it was cut, turned and mirrored, and in its colors.
picture_copy :: proc "contextless" () {
	drawing_fix()
	if g_picture.pixels == nil {
		return
	}
	colors_set()
	pixels := app.image_begin(g_shape.width, g_shape.height)
	if pixels == nil {
		note_set(true, "Not copied: it has more than two million pixels")
		return
	}
	for y in 0 ..< g_shape.height {
		row_make(y, pixels[y * g_shape.width:][:g_shape.width])
	}
	app.image_copy()
	note_set(false, "Copied the picture")
}

// Shows the picture on the clipboard. The next one of the folder is as far away as before.
picture_paste :: proc "contextless" () {
	pixels, width, height := app.image_paste()
	if pixels == nil {
		note_set(true, "There is no picture on the clipboard")
		return
	}
	defer app.image_close()
	count := width * height
	image.drop(&g_picture)
	drawing_drop()
	clear := false
	for pixel in pixels[:count] {
		clear ||= pixel >> 24 != 255
	}
	p := &g_picture
	p^ = {width = width, height = height, rows = height, depth = 8, color = 6 if clear else 2, pixels = ipc.memory_new(count * 3)}
	if clear {
		p.alpha = ipc.memory_new(count)
	}
	for pixel, i in pixels[:count] {
		p.pixels[3 * i], p.pixels[3 * i + 1], p.pixels[3 * i + 2] = u8(pixel >> 16), u8(pixel >> 8), u8(pixel)
		if clear {
			p.alpha[i] = u8(pixel >> 24)
		}
	}
	g_error, g_refused, g_fitted, g_copied, g_cutting, g_pasted = nil, "", true, false, false, true
	g_shape = image.shape_whole(p)
	g_glide, g_slides = {}, false
	states_begin()
	info_forget()
}

// Its name without the ending
@(private = "file")
name_stem :: proc "contextless" () -> string {
	name := name_now()
	#reverse for byte, i in transmute([]u8)name {
		if byte == '.' {
			return name[:i]
		}
	}
	return name
}

// Asks the user where to save.
copy_ask :: proc "contextless" () {
	if g_picture.pixels == nil && !is_drawing() {
		return
	}
	name: [ipc.NAME_BYTES_MOST]u8
	stem := name_stem()
	app.choose_save(fmt.bprintf(name[:], "%s_edit%s", stem[:min(len(stem), len(name) - 9)], ".jpg" if g_picture.is_jpeg else ".png"), ".png .jpg .jpeg")
}

// Its ending says as what.
copy_save_as :: proc "contextless" (file: ^app.Folder) {
	drawing_fix()
	if g_picture.pixels == nil {
		return
	}
	path := string(file.root[:file.root_count])
	is_jpeg := strings.ends_fold(path, ".jpg") || strings.ends_fold(path, ".jpeg")
	if error := picture_save(&file.files, "", is_jpeg); error != .None {
		note_set(true, "Not saved: ", ipc.fs_error_text(error))
	} else {
		note_set(false, "Saved ", path)
	}
}

// Under the next free name like it, never its own.
copy_save :: proc "contextless" () {
	if g_picture.pixels == nil {
		return
	}
	if g_beside == nil || !g_beside.writable {
		copy_ask()
		return
	}
	drawing_fix()
	name := name_stem()
	path: [ipc.PATH_BYTES_MOST]u8
	for number in 1 ..= COPIES_MOST {
		digits: [20]u8
		count := 0
		for part in ([5]string{g_beside_path, name, "_edit", strconv.format_u64(&digits, u64(number)) if number > 1 else "", ".jpg" if g_picture.is_jpeg else ".png"}) {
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
			error = picture_save(g_beside, whole, g_picture.is_jpeg)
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

// As image.save, but in the colors that were set.
@(private = "file")
picture_save :: proc "contextless" (files: ^ipc.Files, path: string, is_jpeg: bool) -> ipc.Fs_Error {
	Work :: struct {
		encoder: struct #raw_union {
			png:  image.Encoder,
			jpeg: image.Jpeg_Encoder,
		},
		save:    ipc.Save,
		row:     [image.SIDE_MOST]u32,
	}
	put :: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		return ipc.save_put((^ipc.Save)(user_ptr), bytes)
	}
	colors_set()
	w := (^Work)(ipc.memory_new(size_of(Work)))
	defer ipc.memory_free(([^]u8)(w), size_of(Work))
	ipc.save_begin(&w.save, files, path) or_return
	png, jpeg := &w.encoder.png, &w.encoder.jpeg
	if is_jpeg {
		image.jpeg_begin(jpeg, g_shape.width, g_shape.height, QUALITY, put, &w.save)
	} else {
		image.png_begin(png, g_shape.width, g_shape.height, put, &w.save, alpha = g_picture.alpha != nil)
	}
	for y in 0 ..< g_shape.height {
		row_make(y, w.row[:])
		if is_jpeg {
			image.jpeg_row(jpeg, w.row[:g_shape.width])
		} else {
			image.png_row(png, w.row[:g_shape.width])
		}
	}
	if !(image.jpeg_end(jpeg) if is_jpeg else image.png_end(png)) {
		ipc.save_forget(&w.save)
		return w.save.error if w.save.error != .None else .Broken
	}
	return ipc.save_keep(&w.save)
}
