package paint

import "lib:app"
import "lib:draw"
import "lib:dsa"
import "lib:fmt"
import "lib:image"
import "lib:ipc"
import "lib:ui"

/*
The picture as a file: one that was given by itself, which need not be there yet, or one in the folder for pictures.
Only a PNG that was read whole is written over. For the rest, saving makes a new file.
*/

NEW_WIDTH     :: 800 // our choice, as the others
NEW_HEIGHT    :: 600
PICTURES_MOST :: 2048 // in the list
ENTRIES_MOST  :: 1 << 16 // that are looked at for it
NAMES_BYTES   :: 128 * 1024
NUMBER_MOST   :: 9999 // in the name of a new picture

Entry :: struct {
	at, count: u32, // of its name in g_names
}

g_files: ^ipc.Files // nil: there is nowhere to save
g_single: bool // they are the picture itself, and not a folder
g_name: ui.Field // of the file
g_kept: bool // saving replaces that file. Otherwise there must be none
g_saved: u32 // the change that is on the disk, or the first one of a new picture
g_canvas_bytes: int
g_encoder: image.Encoder
g_chunk_count: int // bytes that wait in the channel
g_save_error: ipc.Fs_Error

g_names: [NAMES_BYTES]u8
g_names_count: int
g_entries: [PICTURES_MOST]Entry
g_entry_count: int

is_modified :: proc "contextless" () -> bool {
	return g_canvas.pixels != nil && change_now() != g_saved
}

// For pictures of other names
has_folder :: proc "contextless" () -> bool {
	return g_files != nil && !g_single
}

// Finds out what was given, and shows it.
pictures_open :: proc "contextless" () {
	if app.g_folder_count == 0 {
		picture_new()
		note_set(false, "There is no folder to save in")
		return
	}
	given := &app.g_folders[0]
	path := string(given.root[:given.root_count])
	error := ipc.fs_call(&given.files, .Open)
	g_files = &given.files
	if error == .None && given.channel.is_directory {
		folder_read()
		if g_entry_count == 0 {
			picture_new()
		}
		return
	}
	g_single = true
	start := len(path)
	for start > 0 && path[start - 1] != '/' {
		start -= 1
	}
	name_set(path[start:])
	if error != .None && error != .Not_Found {
		ipc.exit(ipc.fs_error_text(error))
	}
	if error == .Not_Found || given.channel.size == 0 {
		if !fmt.ends_fold(path, ".png") {
			ipc.exit("The name of a new picture has to end with .png")
		}
		canvas_open(NEW_WIDTH, NEW_HEIGHT)
		g_kept = true
	} else if why := picture_load(""); why != "" {
		ipc.exit(why)
	}
}

// The PNG and JPEG pictures of the folder, in the order that `files` shows them.
folder_read :: proc "contextless" () {
	g_entry_count, g_names_count = 0, 0
	error := ipc.fs_call(g_files, .Open)
	for left := ENTRIES_MOST; left > 0 && error == .None; left -= 1 {
		if error = ipc.fs_call(g_files, .Next); error != .None {
			break
		}
		c := g_files.channel
		name := string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
		if c.is_directory || !(fmt.ends_fold(name, ".png") || fmt.ends_fold(name, ".jpg") || fmt.ends_fold(name, ".jpeg") || fmt.ends_fold(name, ".gif") || fmt.ends_fold(name, ".webp")) {
			continue
		}
		if g_entry_count < PICTURES_MOST && g_names_count + len(name) <= NAMES_BYTES {
			g_entries[g_entry_count] = {u32(g_names_count), u32(len(name))}
			g_entry_count += 1
			g_names_count += copy(g_names[g_names_count:], name)
		}
	}
	if error != .None && error != .Not_Found { // the second is the end
		note_set(true, ipc.fs_error_text(error))
	}
	dsa.sort(g_entries[:g_entry_count], proc "contextless" (a, b: ^Entry) -> bool {
		return fmt.before_fold(entry_name(a), entry_name(b))
	})
	g_list = {count = g_entry_count + 1}
	for i in 0 ..< g_entry_count { // the one that was open stays picked
		if fmt.equal_fold(entry_name(&g_entries[i]), ui.field_text(&g_name)) {
			g_list.picked = i + 1
		}
	}
}

entry_name :: proc "contextless" (e: ^Entry) -> string {
	return string(g_names[e.at:][:e.count])
}

name_set :: proc "contextless" (name: string) {
	g_name.count = copy(g_name.bytes[:], name)
}

// The first of <base>-1.png, <base>-2.png and so on that is not there, or <base>.png if `plain` and that is not.
name_find :: proc "contextless" (base: string, plain: bool) {
	short := base[:min(len(base), ui.FIELD_BYTES - 10)]
	first := 0 if plain else 1
	for number in first ..= NUMBER_MOST {
		name: ui.Field
		if number == 0 {
			name.count = len(fmt.bprintf(name.bytes[:], "%s.png", short))
		} else {
			name.count = len(fmt.bprintf(name.bytes[:], "%s-%i.png", short, number))
		}
		g_name = name
		if g_files == nil || ipc.fs_call(g_files, .Open, ui.field_text(&name)) != .None {
			return
		}
	}
}

canvas_close :: proc "contextless" () {
	if g_canvas.pixels != nil {
		ipc.memory_free(([^]u8)(g_canvas.pixels), g_canvas_bytes)
		ipc.memory_free(([^]u8)(g_history), HISTORY_PIXELS * size_of(u32))
	}
	g_canvas, g_history = {}, nil
}

// An empty one. The caller has closed the last.
canvas_open :: proc "contextless" (width, height: int) {
	g_canvas_bytes = width * height * size_of(u32)
	pixels := ([^]u32)(ipc.memory_new(g_canvas_bytes))
	g_canvas = draw.surface(pixels, width, width, height)
	draw.fill(g_canvas, g_canvas.clip, PAPER)
	history_open()
}

history_open :: proc "contextless" () {
	if g_history == nil {
		g_history = ([^]u32)(ipc.memory_new(HISTORY_PIXELS * size_of(u32)))
	}
	history_reset()
	g_saved = change_now()
	g_mode, g_fitted = .Paint, true
}

picture_new :: proc "contextless" () {
	canvas_close()
	canvas_open(NEW_WIDTH, NEW_HEIGHT)
	g_kept = false
	name_find("paint", plain = false)
}

// -- The clipboard --

picture_copy :: proc "contextless" () {
	pixels: [^]u32
	if g_has_clipboard {
		pixels = app.image_begin(g_canvas.width, g_canvas.height)
	}
	if pixels == nil {
		note_set(true, "Not copied: it has more than two million pixels" if g_has_clipboard else "There is no clipboard here")
		return
	}
	for y in 0 ..< g_canvas.height {
		for pixel, x in g_canvas.pixels[y * g_canvas.pitch:][:g_canvas.width] {
			pixels[y * g_canvas.width + x] = pixel | 0xFF00_0000
		}
	}
	app.image_copy()
	note_set(false, "Copied the picture")
}

// Paints the picture from the clipboard over what is there, with the middle where the pointer is, or as a new picture
// of its size.
picture_paste :: proc "contextless" (alone: bool) {
	pixels: [^]u32
	width, height: int
	if g_has_clipboard {
		pixels, width, height = app.image_paste()
	}
	if pixels == nil {
		note_set(true, "There is no picture on the clipboard" if g_has_clipboard else "There is no clipboard here")
		return
	}
	defer app.image_close()
	if alone {
		if width > SIDE_MOST || height > SIDE_MOST {
			note_set(true, TOO_LARGE)
			return
		}
		canvas_close()
		canvas_open(width, height)
		g_kept = false
		name_find("paint", plain = false)
	}
	at := [2]int{0, 0}
	if !alone && draw.contains(g_view, g_pointer) {
		at = canvas_at(g_pointer) - {width / 2, height / 2}
		// All of it, if there is room
		at.x = clamp(at.x, min(0, g_canvas.width - width), max(0, g_canvas.width - width))
		at.y = clamp(at.y, min(0, g_canvas.height - height), max(0, g_canvas.height - height))
	}
	change_begin()
	r := draw.intersect({at.x, at.y, width, height}, g_canvas.clip)
	for y in r.y ..< r.y + r.h {
		history_save({r.x, y, r.w, 1})
		for &pixel, i in g_canvas.pixels[y * g_canvas.pitch + r.x:][:r.w] {
			new := pixels[(y - at.y) * width + r.x + i - at.x]
			alpha := new >> 24
			if alpha == 255 {
				pixel = new & 0xFF_FFFF
				continue
			}
			mixed := u32(0)
			for shift in ([3]u32{0, 8, 16}) {
				mixed |= ((new >> shift & 255) * alpha + (pixel >> shift & 255) * (255 - alpha) + 127) / 255 << shift
			}
			pixel = mixed
		}
	}
	note_set(false, "Pasted a part: the rest is outside" if r.w * r.h < width * height else "Pasted")
}

fits :: proc "contextless" (p: image.Picture) -> bool {
	return p.width <= SIDE_MOST && p.height <= SIDE_MOST && p.width * p.height <= PIXELS_MOST
}

TOO_LARGE :: "Too large: at most 4096 pixels each way, and 8 million"

// Opens the picture that g_name names. Returns why it cannot be shown, or "". What was shown before is gone then.
picture_load :: proc "contextless" (path: string) -> string {
	canvas_close()
	if error := ipc.fs_call(g_files, .Open, path); error != .None {
		return ipc.fs_error_text(error)
	}
	start, error := ipc.fs_read(g_files, 0)
	if error != .None {
		return ipc.fs_error_text(error)
	}
	is_png := image.is_png(start)
	if is_png {
		if header, wrong := image.png_header(start); wrong == .None && !fits(header) { // before it takes memory
			return TOO_LARGE
		}
	}
	picture, wrong := image.load(g_files, PAPER, path = path)
	if picture.pixels == nil {
		return image.load_error_text(wrong)
	}
	bytes := picture.width * picture.height * 3
	if !fits(picture) {
		ipc.memory_free(picture.pixels, bytes)
		return TOO_LARGE
	}
	// The history only once the picture is gone, as there is not room for all three of the largest.
	g_canvas_bytes = picture.width * picture.height * size_of(u32)
	g_canvas = draw.surface(([^]u32)(ipc.memory_new(g_canvas_bytes)), picture.width, picture.width, picture.height)
	draw.fill(g_canvas, g_canvas.clip, PAPER)
	for i in 0 ..< picture.width * min(picture.rows, picture.height) {
		pixel := picture.pixels[3 * i:]
		g_canvas.pixels[i] = u32(pixel[0]) << 16 | u32(pixel[1]) << 8 | u32(pixel[2])
	}
	ipc.memory_free(picture.pixels, bytes)
	history_open()

	g_kept = is_png && wrong == nil
	switch {
	case g_kept:
		if picture.color == 4 || picture.color == 6 { // with alpha. RFC 2083, 4.1.1
			note_set(false, "All that is transparent becomes white")
		}
	case g_single:
		note_set(true, image.load_error_text(wrong) if wrong != nil else "A JPEG cannot be saved here, only looked at")
	case:
		name := g_name
		text := ui.field_text(&name)
		for i in 1 ..= min(5, len(text)) { // without its ending
			if text[len(text) - i] == '.' {
				text = text[:len(text) - i]
				break
			}
		}
		name_find(text, plain = true)
		why := image.load_error_text(wrong)
		note_set(why != "", why, ". " if why != "" else "", "It will be saved as ", ui.field_text(&g_name))
	}
	return ""
}

// The file on the disk stays as it was until the new one is complete.
picture_save :: proc "contextless" () -> bool {
	name := ui.field_text(&g_name)
	if g_files == nil {
		return note_set(true, "There is no folder to save in")
	}
	if g_single && !g_kept {
		return note_set(true, "Not saved: a JPEG or a damaged picture is never written over")
	}
	if !g_kept {
		#partial switch error := ipc.fs_call(g_files, .Open, name); error {
		case .Not_Found:
		case .None: return note_set(true, "Not saved, S takes another name. There already is a ", name)
		case:       return note_set(true, "Not saved: ", ipc.fs_error_text(error))
		}
	}
	g_save_error = ipc.fs_call(g_files, .Create, "" if g_single else name)
	if g_save_error == .None {
		g_chunk_count = 0
		image.png_begin(&g_encoder, g_canvas.width, g_canvas.height, chunk_put)
		for y in 0 ..< g_canvas.height {
			image.png_row(&g_encoder, g_canvas.pixels[y * g_canvas.pitch:][:g_canvas.width])
		}
		good := image.png_end(&g_encoder) && chunk_flush()
		end := ipc.fs_call(g_files, .Keep if good else .Forget)
		g_save_error = end if g_save_error == .None else g_save_error
	}
	if g_save_error != .None {
		return note_set(true, "Not saved: ", ipc.fs_error_text(g_save_error))
	}
	g_kept, g_saved = true, change_now()
	note_set(false, "Saved ", name)
	return true
}

chunk_put :: proc "contextless" (_: rawptr, bytes: []u8) -> bool {
	for left := bytes; len(left) > 0; {
		n := copy(g_files.channel.data.bytes[g_chunk_count:], left)
		g_chunk_count += n
		left = left[n:]
		if g_chunk_count == ipc.FILE_BYTES {
			chunk_flush() or_return
		}
	}
	return true
}

chunk_flush :: proc "contextless" () -> bool {
	g_files.channel.count = u32(g_chunk_count)
	g_chunk_count = 0
	g_save_error = ipc.fs_call(g_files, .Write)
	return g_save_error == .None
}
