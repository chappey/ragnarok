package paint

import "lib:app"
import "lib:draw"
import "lib:dsa"
import "lib:fmt"
import "lib:image"
import "lib:ipc"
import "lib:sys"
import "lib:ui"

/*
The picture as a file: one that was given by itself, which need not be there yet, one in the folder for pictures, or any
that the user chooses.
Only a PNG or JPEG that was read whole is written over. For the rest, saving makes a new file. All memory of the
program is counted here as well.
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

g_folder: ^ipc.Files // with pictures, or nil
g_files: ^ipc.Files // that, or those of the picture alone. nil: there is nowhere to save before the user has chosen
g_single: bool // they are the picture itself
g_chosen: app.Folder // the last one that the user has chosen
g_name: ui.Field // of the file
g_kept: bool // saving replaces that file. Otherwise there must be none
g_saved: u32 // the change that is on the disk, or the first one of a new picture
g_save: ipc.Save
g_encoder: struct #raw_union {
	png:  image.Encoder,
	jpeg: image.Jpeg_Encoder,
}
g_row: [SIDE_MOST]u32
g_told_flat: bool // that a file has no layers

/*
The 128 MiB of a task: the picture of the window before it is shown (up to a 4K screen), the mask, all else that is
fixed, and the rest is for tiles. Those are only taken as they are needed.
*/
TASK_BYTES   :: 128 << 20
FIXED_BYTES  :: 8 << 20 // globals, stack, page tables, and some to spare
WINDOW_BYTES :: 3840 * 2160 * size_of(u32)
#assert((TASK_BYTES - FIXED_BYTES - WINDOW_BYTES - PIXELS_MOST) / (TILE_PIXELS * size_of(u32)) >= TILES_MOST)

// As ipc.memory_new, but nil if there is none, which does not end the program.
memory_take :: proc "contextless" (bytes: int) -> [^]u32 {
	r, error := sys.region_new(u64(bytes + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES)
	if error != .None {
		return nil
	}
	at: rawptr
	at, error = sys.region_map(r, {.Read, .Write})
	sys.handle_close(r) // the mapping keeps it
	return ([^]u32)(at) if error == .None else nil
}

memory_give :: proc "contextless" (at: [^]u32, bytes: int) {
	ipc.memory_free(([^]u8)(at), bytes)
}

g_names: [NAMES_BYTES]u8
g_names_count: int
g_entries: [PICTURES_MOST]Entry
g_entry_count: int

is_modified :: proc "contextless" () -> bool {
	return g_width > 0 && change_now() != g_saved
}

// For pictures of other names
has_folder :: proc "contextless" () -> bool {
	return g_folder != nil
}

// Gives back what the user has chosen, once something else is on show.
chosen_drop :: proc "contextless" () {
	if g_chosen.channel != nil {
		ipc.files_leave(&g_chosen.files)
	}
}

// Finds out what was given, and shows it. Returns why it cannot, or "".
pictures_open :: proc "contextless" () -> string {
	if app.g_folder_count == 0 {
		picture_new()
		return ""
	}
	given := &app.g_folders[0]
	if ipc.fs_call(&given.files, .Open) == .None && given.channel.is_directory {
		g_folder = &given.files
		folder_read()
		if g_entry_count == 0 {
			picture_new()
		}
		return ""
	}
	return single_open(given)
}

// Shows a picture that was given by itself. Returns why it cannot, or "".
single_open :: proc "contextless" (given: ^app.Folder) -> string {
	path := string(given.root[:given.root_count])
	error := ipc.fs_call(&given.files, .Open)
	g_files, g_single = &given.files, true
	start := len(path)
	for start > 0 && path[start - 1] != '/' {
		start -= 1
	}
	name_set(path[start:])
	if error != .None && error != .Not_Found {
		return ipc.fs_error_text(error)
	}
	if error == .Not_Found || given.channel.size == 0 {
		if !fmt.ends_fold(path, ".png") && !is_jpeg_name(path) {
			return "The name of a new picture has to end with .png or .jpg"
		}
		if !canvas_open(NEW_WIDTH, NEW_HEIGHT) {
			return refusal_text(.Memory_Short)
		}
		paper_put()
		history_open()
		g_kept = true
		return ""
	}
	return picture_load("")
}

// The pictures of the folder, in the order that `files` shows them.
folder_read :: proc "contextless" () {
	chosen_drop()
	g_files, g_single = g_folder, false
	g_entry_count, g_names_count = 0, 0
	error := ipc.fs_call(g_files, .Open)
	for left := ENTRIES_MOST; left > 0 && error == .None; left -= 1 {
		if error = ipc.fs_call(g_files, .Next); error != .None {
			break
		}
		c := g_files.channel
		name := string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
		if c.is_directory || !(fmt.ends_fold(name, ".png") || is_jpeg_name(name) || fmt.ends_fold(name, ".gif") || fmt.ends_fold(name, ".webp")) {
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

is_jpeg_name :: proc "contextless" (name: string) -> bool {
	return fmt.ends_fold(name, ".jpg") || fmt.ends_fold(name, ".jpeg")
}

entry_name :: proc "contextless" (e: ^Entry) -> string {
	return string(g_names[e.at:][:e.count])
}

name_set :: proc "contextless" (name: string) {
	g_name.count = copy(g_name.bytes[:], name)
}

// The first of <base>-1.png, <base>-2.png and so on that is not there, or <base>.png if `plain` and that is not.
name_find :: proc "contextless" (base: string, plain: bool) {
	short := ipc.name_cut(base, ipc.NAME_UNITS_MOST - 10)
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
	float_drop()
	history_reset() // what it kept goes with the pool
	pool_close()
	if g_mask != nil {
		ipc.memory_free(g_mask, g_width * g_height)
		g_mask = nil
	}
	g_masked, g_fresh, g_state, g_width, g_height = {}, {}, {}, 0, 0
}

// An empty one with one layer. The caller has closed the last. False if there is no memory.
canvas_open :: proc "contextless" (width, height: int) -> bool {
	g_mask = ([^]u8)(memory_take(width * height))
	if g_mask == nil {
		return false
	}
	g_width, g_height = width, height
	window := max(ipc.window_pixels_most() * size_of(u32), WINDOW_BYTES)
	pool_open((TASK_BYTES - FIXED_BYTES - window - width * height) / (TILE_PIXELS * size_of(u32)))
	layers_reset()
	return true
}

// White in all of the layer, which takes one tile.
paper_put :: proc "contextless" () {
	tile := tile_new()
	if tile == 0 {
		return
	}
	for &pixel in tile_pixels(tile)[:TILE_PIXELS] {
		pixel = 0xFF00_0000 | PAPER
	}
	cursor := -1
	for at in tile_next(canvas_rect(), &cursor) {
		tile_hold(tile)
		g_tables[active_slot()][at] = tile
	}
	tile_release(tile)
}

// From here on what is there can be changed.
history_open :: proc "contextless" () {
	history_reset()
	stale_all()
	g_saved = change_now()
	g_mode, g_fitted, g_short = .Paint, true, false
}

picture_new :: proc "contextless" () {
	canvas_close()
	if !canvas_open(NEW_WIDTH, NEW_HEIGHT) {
		ipc.exit(refusal_text(.Memory_Short))
	}
	paper_put()
	history_open()
	chosen_drop()
	g_files, g_single, g_kept = g_folder, false, false
	name_find("paint", plain = false)
}

// -- The clipboard --

// The selection of the active layer or, if there is none, all layers together.
picture_copy :: proc "contextless" () -> bool {
	if !ipc.g_window_clipboard {
		return note_set(true, "There is no clipboard here")
	}
	is_part := !draw.is_empty(g_state.selection)
	r := paint_clip()
	if draw.is_empty(r) {
		return note_set(true, "Nothing of the selection is on the canvas")
	}
	pixels := app.image_begin(r.w, r.h)
	if pixels == nil {
		return note_set(true, "Not copied: it has more than two million pixels")
	}
	for y in 0 ..< r.h {
		row := pixels[y * r.w:][:r.w]
		if is_part {
			row_read(&g_tables[active_slot()], r.x, r.y + y, row)
		} else {
			row_compose(y, g_row[:])
			copy(row, g_row[:r.w])
		}
	}
	app.image_copy()
	note_set(false, "Copied the selection" if is_part else "Copied the picture")
	return true
}

// Lets the picture from the clipboard float with the middle where the pointer is, or makes a new picture of it.
picture_paste :: proc "contextless" (alone: bool) {
	pixels: [^]u32
	width, height: int
	if ipc.g_window_clipboard {
		pixels, width, height = app.image_paste()
	}
	if pixels == nil {
		note_set(true, "There is no picture on the clipboard" if ipc.g_window_clipboard else "There is no clipboard here")
		return
	}
	defer app.image_close()
	if alone {
		if width > SIDE_MOST || height > SIDE_MOST {
			note_set(true, TOO_LARGE)
			return
		}
		canvas_close()
		if !canvas_open(width, height) {
			note_set(true, refusal_text(.Memory_Short))
			return
		}
		for y in 0 ..< height {
			copy(g_row[:width], pixels[y * width:][:width])
			for &pixel in g_row[:width] {
				pixel = pixel if pixel >> 24 != 0 else 0
			}
			if !layer_row_put(y) {
				canvas_close()
				note_set(true, refusal_text(.Memory_Short))
				return
			}
		}
		history_open()
		chosen_drop()
		g_files, g_single, g_kept = g_folder, false, false
		name_find("paint", plain = false)
		note_set(false, "Pasted")
		return
	}
	at := [2]int{0, 0}
	if draw.contains(g_view, g_pointer) {
		at = canvas_at(g_pointer) - {width / 2, height / 2}
		// All of it, if there is room
		at.x = clamp(at.x, min(0, g_width - width), max(0, g_width - width))
		at.y = clamp(at.y, min(0, g_height - height), max(0, g_height - height))
	}
	if refusal := float_paste(pixels, width, height, at); refusal != .None {
		note_set(true, refusal_text(refusal))
		return
	}
	tool_set(.Select)
	note_set(false, "Pasted: drag it to its place")
}

fits :: proc "contextless" (p: image.Picture) -> bool {
	return p.width > 0 && p.height > 0 && p.width <= SIDE_MOST && p.height <= SIDE_MOST && p.width * p.height <= PIXELS_MOST
}

TOO_LARGE :: "Too large: at most 4096 pixels each way, and 8 million"

// Puts a row of g_row on the first layer of a canvas that nobody has seen yet.
layer_row_put :: proc "contextless" (y: int) -> bool {
	for x := 0; x < g_width; x += TILE {
		pixels := table_own(&g_tables[active_slot()], tile_at(x / TILE, y / TILE))
		if pixels == nil {
			return false
		}
		copy(pixels[y % TILE * TILE:][:TILE], g_row[x:min(x + TILE, g_width)])
	}
	return true
}

// Opens the picture that g_name names. Returns why it cannot be shown, or "". What was shown before is gone then.
picture_load :: proc "contextless" (path: string) -> string {
	canvas_close()
	picture, kind, wrong := picture_read(path)
	if picture.pixels == nil {
		return TOO_LARGE if wrong == nil else image.load_error_text(wrong)
	}
	defer image.drop(&picture)
	if !canvas_open(picture.width, picture.height) {
		return refusal_text(.Memory_Short)
	}
	shape := image.shape_whole(&picture)
	for y in 0 ..< picture.height {
		image.shape_row(&picture, shape, y, g_row[:])
		for &pixel in g_row[:picture.width] {
			pixel = pixel if pixel >> 24 != 0 else 0
		}
		if !layer_row_put(y) {
			canvas_close()
			return refusal_text(.Memory_Short)
		}
	}
	history_open()

	name := g_name
	text := ui.field_text(&name)
	g_kept = wrong == nil && (kind == .Jpeg if is_jpeg_name(text) else kind == .Png)
	switch {
	case g_kept:
		if picture.blended {
			note_set(true, "There was no memory for what is transparent: it is white now")
		}
	case g_single:
		note_set(true, image.load_error_text(wrong) if wrong != nil else "It is no PNG or JPEG, or not named so: S saves it as another file")
	case:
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

// The pixels of a file, in memory of their own. Without them and an error it is too large. The library ends the program
// if it finds no memory, so all that it will want is taken first, and given back.
picture_read :: proc "contextless" (path: string) -> (picture: image.Picture, kind: image.Kind, error: image.Load_Error) {
	ipc.fs_call(g_files, .Open, path) or_return
	size := int(g_files.channel.size)
	if g_files.channel.is_directory {
		return {}, .Unknown, .Folder
	}
	if size <= 0 || size > image.FILE_BYTES_MOST {
		return {}, .Unknown, .File_Too_Large if size != 0 else .Unknown_Kind
	}
	file := ([^]u8)(memory_take(size))
	if file == nil {
		return {}, .Unknown, .Too_Large
	}
	defer ipc.memory_free(file, size)
	count, broken := ipc.fs_load(g_files, file[:size])
	kind = image.kind_of(file[:count])
	header, wrong := image.header(file[:count])
	if wrong != .None {
		return {}, kind, broken if broken != .None else wrong
	}
	if !fits(header) {
		return {}, kind, nil
	}
	DECODERS :: size_of(image.Decoder) + size_of(image.Jpeg_Decoder) + size_of(image.Gif_Decoder) + size_of(image.Webp_Decoder)
	need := header.width * header.height * 4 + header.work + DECODERS + 64 * sys.PAGE_BYTES
	room := memory_take(need)
	if room == nil {
		return {}, kind, .Too_Large
	}
	memory_give(room, need)
	picture, wrong = image.load_bytes(file[:count], PAPER, alpha = true)
	if picture.pixels != nil && !fits(picture) {
		image.drop(&picture)
	}
	error = broken if broken != .None else wrong
	return
}

// The file on the disk stays as it was until the new one is complete.
picture_save :: proc "contextless" () -> bool {
	name := ui.field_text(&g_name)
	if g_files == nil || g_single && !g_kept { // a damaged picture or one of another kind is never written over
		save_ask()
		return false
	}
	if !g_kept {
		#partial switch error := ipc.fs_call(g_files, .Open, name); error {
		case .Not_Found:
		case .None: return note_set(true, "Not saved, S takes another name. There already is a ", name)
		case:       return note_set(true, "Not saved: ", ipc.fs_error_text(error))
		}
	}
	put :: proc "contextless" (_: rawptr, bytes: []u8) -> bool {
		return ipc.save_put(&g_save, bytes)
	}
	error := ipc.save_begin(&g_save, g_files, "" if g_single else name)
	if error == .None {
		good: bool
		if is_jpeg_name(name) {
			good = jpeg_put(&g_encoder.jpeg, put)
		} else {
			good = png_put(&g_encoder.png, put)
		}
		if good {
			error = ipc.save_keep(&g_save)
		} else {
			error = g_save.error if g_save.error != .None else .Broken
			ipc.save_forget(&g_save)
		}
	}
	if error != .None {
		return note_set(true, "Not saved: ", ipc.fs_error_text(error))
	}
	g_kept, g_saved = true, change_now()
	if g_state.count > 1 && !g_told_flat {
		g_told_flat = true
		note_set(false, "Saved ", name, " as one layer. Yours stay here until you close it")
	} else {
		note_set(false, "Saved ", name)
	}
	return true
}

ENDINGS_READ  :: ".png .jpg .jpeg .gif .webp"
ENDINGS_SAVED :: ".png .jpg .jpeg"

save_ask :: proc "contextless" () {
	name := g_name
	if text := ui.field_text(&name); !fmt.ends_fold(text, ".png") && !is_jpeg_name(text) {
		for i in 1 ..= min(5, len(text)) {
			if text[len(text) - i] == '.' {
				name.count -= i
				break
			}
		}
	}
	g_note.count = 0
	app.choose_save(ui.field_text(&name), ENDINGS_SAVED)
}

// Saves the picture as the file that the user has chosen, which it is from then on. If that fails it stays what it was.
save_chosen :: proc "contextless" (file: app.Folder) {
	files, single, kept, name, old := g_files, g_single, g_kept, g_name, g_chosen
	g_chosen = file
	path := string(g_chosen.root[:g_chosen.root_count])
	start := len(path)
	for start > 0 && path[start - 1] != '/' {
		start -= 1
	}
	g_files, g_single, g_kept = &g_chosen.files, true, true
	name_set(path[start:])
	saving_show()
	if picture_save() {
		if old.channel != nil {
			ipc.files_leave(&old.files)
		}
		return
	}
	ipc.files_leave(&g_chosen.files)
	g_files, g_single, g_kept, g_name, g_chosen = files, single, kept, name, old
}

// With transparency only if there is any, as the file is smaller without
@(private)
png_put :: proc "contextless" (e: ^image.Encoder, put: proc "contextless" (_: rawptr, _: []u8) -> bool) -> bool {
	is_clear := false
	for y := 0; y < g_height && !is_clear; y += 1 {
		row_compose(y, g_row[:])
		for pixel in g_row[:g_width] {
			is_clear ||= pixel >> 24 != 255
		}
	}
	image.png_begin(e, g_width, g_height, put, alpha = is_clear)
	for y := 0; y < g_height && !e.failed; y += 1 {
		row_compose(y, g_row[:])
		image.png_row(e, g_row[:g_width])
	}
	return image.png_end(e)
}

// On white
@(private)
jpeg_put :: proc "contextless" (e: ^image.Jpeg_Encoder, put: proc "contextless" (_: rawptr, _: []u8) -> bool) -> bool {
	QUALITY :: 92 // our choice
	image.jpeg_begin(e, g_width, g_height, QUALITY, put, sampling = .Full)
	for y := 0; y < g_height && !e.failed; y += 1 {
		row_compose(y, g_row[:])
		for &pixel in g_row[:g_width] {
			pixel = over(0xFF00_0000 | PAPER, pixel, pixel >> 24)
		}
		image.jpeg_row(e, g_row[:g_width])
	}
	return image.jpeg_end(e)
}
