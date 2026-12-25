package files

import "lib:app"
import "lib:draw"
import "lib:fmt"
import "lib:image"
import "lib:ipc"
import "lib:svg"
import "lib:theme"
import "lib:ui"

/*
Folders as tiles, with small pictures of the pictures in them. Up to a fixed number of those is kept, in memory that
comes as they do, and then the one that was not seen for the longest time gives way. They are made one at a time, between
the keys, as only one large picture has room here at once. Services 23.11
*/

// Our choices
THUMB_WIDTH  :: 128
THUMB_HEIGHT :: 96
THUMBS_MOST  :: 64 // kept
THUMBS_LEAST :: 8 // that there is memory for at first
THUMB_FILE   :: 8 << 20 // larger files,
THUMB_PIXELS :: 24 << 20 // and pictures that take more bytes, get none
DECODER_BYTES :: 1 << 20 // more than any decoder takes for itself
OWN_BYTES    :: 20 << 20 // more than this program and its globals take
TASK_BYTES   :: 128 << 20 // PAGES_MOST of init

Thumb :: struct {
	key:           u64, // 0: none
	seen:          u64, // the picture of the window that it was last in
	width, height: int, // 0: there can be none
	pixels:        [THUMB_WIDTH * THUMB_HEIGHT]u32,
}

g_thumbs: []Thumb // only thumbs_follow moves them
g_pictures: u64 // of the window so far
g_wants: [THUMBS_MOST]struct { // what the last one lacked
	key:         u64,
	pane, entry: int,
}
g_want_count: int

wants_forget :: proc "contextless" () {
	g_want_count = 0
}

tile_size :: proc "contextless" () -> [2]int {
	return {THUMB_WIDTH + 4 * theme.GAP_IN, THUMB_HEIGHT + ui.line_height(&g_ui) + 4 * theme.GAP_IN}
}

tiles_draw :: proc "contextless" (area: draw.Rect) -> ui.Click {
	tiles, click := ui.tiles(&g_ui, area, &g.list, tile_size())
	for r, index in ui.tile_next(&tiles) {
		r := r
		number := int(g.shown[index])
		entry := &g.entries[number]
		if g.marks[number] {
			draw.stroke(g_ui.surface, r, 2, theme.WARN)
		}
		name := draw.split_bottom(&r, ui.line_height(&g_ui))
		name_draw(name, entry.name, theme.ACCENT if entry.is_folder else theme.FG)
		thumb: ^Thumb
		if !entry.is_folder && picture_named(entry.name) {
			thumb = thumb_find(entry, number)
		}
		if thumb == nil || thumb.width == 0 {
			sign_draw(r, entry)
			continue
		}
		x, y := r.x + (r.w - thumb.width) / 2, r.y + (r.h - thumb.height) / 2
		draw.blit(g_ui.surface, x, y, draw.surface(&thumb.pixels[0], THUMB_WIDTH, thumb.width, thumb.height), {0, 0, thumb.width, thumb.height}, theme.GAP_IN)
	}
	return click
}

// In the middle, and with dots in the place of what has no room.
@(private="file")
name_draw :: proc "contextless" (r: draw.Rect, name: string, color: u32) {
	room := r.w / g_ui.text.width
	if ui.text_columns(name) <= room {
		ui.label(&g_ui, r, name, color, .Center)
		return
	}
	count, end := 0, 0
	for end < len(name) {
		if name[end] & 0xC0 != 0x80 { // the first byte of a character of UTF-8
			if count == room - 2 {
				break
			}
			count += 1
		}
		end += 1
	}
	rest := r
	ui.label_next(&g_ui, &rest, name[:end], color)
	ui.label(&g_ui, rest, "..", theme.MUTED_HI)
}

picture_named :: proc "contextless" (name: string) -> bool {
	for ending in ([?]string{".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg", ".ico"}) {
		if fmt.ends_fold(name, ending) {
			return true
		}
	}
	return false
}

// A folder, or a sheet with the ending of the name on it.
@(private="file")
sign_draw :: proc "contextless" (r: draw.Rect, entry: ^Entry) {
	to := g_ui.surface
	middle := [2]int{r.x + r.w / 2, r.y + r.h / 2}
	if entry.is_folder {
		draw.rounded_rect(to, {middle.x - 32, middle.y - 26, 28, 16}, 4, theme.BORDER_HI)
		draw.rounded_rect(to, {middle.x - 32, middle.y - 20, 64, 46}, 5, theme.BORDER_HI)
		draw.rounded_rect(to, {middle.x - 32, middle.y - 13, 64, 39}, 5, theme.ACCENT)
		return
	}
	draw.rounded_rect(to, {middle.x - 26, middle.y - 34, 52, 68}, 5, theme.BORDER_HI)
	draw.rounded_rect(to, {middle.x - 25, middle.y - 33, 50, 66}, 4, theme.SURFACE)
	name := entry.name
	dot := len(name)
	for i := len(name) - 1; i > 0; i -= 1 {
		if name[i] == '.' {
			dot = i + 1
			break
		}
	}
	if ending := name[dot:]; len(ending) <= 5 {
		ui.label(&g_ui, {middle.x - 25, middle.y - 33, 50, 66}, ending, theme.MUTED_HI, .Center)
	}
}

// The picture for an entry of the pane that is drawn, or nil: then it is wanted.
@(private="file")
thumb_find :: proc "contextless" (entry: ^Entry, number: int) -> ^Thumb {
	path, ok := path_join(entry.name)
	if !ok {
		return nil
	}
	key := KEY_START
	key_add(&key, path)
	for value in ([4]u64{u64(g.at), u64(entry.modified), entry.size, u64(theme.g_name)}) { // the theme is the ground behind it
		key_add_number(&key, value)
	}
	key = max(key, 1)
	for &t in g_thumbs {
		if t.key == key {
			t.seen = g_pictures
			return &t
		}
	}
	if g_want_count < len(g_wants) {
		g_wants[g_want_count] = {key, 1 if g == &g_panes[1] else 0, number}
		g_want_count += 1
	}
	return nil
}

@(private="file")
thumbs_grow :: proc "contextless" () {
	old, most := g_thumbs, max(2 * len(g_thumbs), THUMBS_LEAST)
	g_thumbs = ([^]Thumb)(ipc.memory_new(most * size_of(Thumb)))[:most]
	copy(g_thumbs, old)
	if old != nil {
		ipc.memory_free(([^]u8)(raw_data(old)), len(old) * size_of(Thumb))
	}
}

// Makes one of those that are wanted. True if there is a new one to show.
thumbs_follow :: proc "contextless" () -> bool {
	if g_want_count == 0 || g_job.what != "" || g_unpacks || g_archive_memory != nil {
		return false
	}
	for volume_hangs(&app.g_folders[g_panes[g_wants[0].pane].at].files) { // once it responds, the next picture wants it again
		copy(g_wants[:], g_wants[1:g_want_count])
		if g_want_count -= 1; g_want_count == 0 {
			return false
		}
	}
	want := g_wants[0]
	oldest: ^Thumb
	for &t in g_thumbs {
		if oldest == nil || t.seen < oldest.seen {
			oldest = &t
		}
	}
	if count := len(g_thumbs); (oldest == nil || oldest.key != 0) && count < THUMBS_MOST {
		thumbs_grow()
		oldest = &g_thumbs[count]
	}
	if oldest.key != 0 && oldest.seen == g_pictures { // the window shows more than there is room for
		g_want_count = 0
		return false
	}
	copy(g_wants[:], g_wants[1:g_want_count]) // now, as the window can be drawn meanwhile
	g_want_count -= 1
	g = &g_panes[want.pane]
	oldest.key, oldest.seen, oldest.width, oldest.height = want.key, g_pictures, 0, 0
	was := g_wait.what
	g_wait.what, g_wait.gave_up = .Aside, false
	if path, ok := path_join(g.entries[want.entry].name); ok {
		size, _ := picture_make(&app.g_folders[g.at].files, path, draw.surface(&oldest.pixels[0], THUMB_WIDTH, THUMB_WIDTH, THUMB_HEIGHT), THUMB_PIXELS)
		oldest.width, oldest.height = size.x, size.y
	}
	if g_wait.gave_up {
		oldest.key = 0
	}
	g_wait.what, g_wait.gave_up = was, false
	g = &g_panes[g_pane]
	return true
}

/*
Draws the picture in a file, as large as `room` has space for but no larger than it is, at the start of `room`. A drawing
has no size of its own and fills it. `whole` is how large it is itself. No size: there can be none.
*/
picture_make :: proc "contextless" (files: ^ipc.Files, path: string, room: draw.Surface, pixels_most: int) -> (size, whole: [2]int) {
	if ipc.fs_call(files, .Open, path) != .None || files.channel.is_directory || files.channel.size > THUMB_FILE || files.channel.size == 0 {
		return
	}
	bytes := int(files.channel.size)
	if !memory_fits(bytes) {
		return
	}
	if fmt.ends_fold(path, ".svg") {
		drawing, _, _ := svg.file_open(files, path)
		if drawing == nil {
			return
		}
		defer svg.file_drop(drawing)
		fit := fitting(max(drawing.width, 1), max(drawing.height, 1), room, true)
		work := svg.render_bytes(drawing, fit.x, fit.y)
		if !memory_fits(bytes + work) {
			return
		}
		memory := ipc.memory_new(work)
		defer ipc.memory_free(memory, work)
		to := draw.surface(room.pixels, room.pitch, fit.x, fit.y)
		draw.fill(to, to.clip, theme.BG)
		if svg.render(drawing, to, fit.x, fit.y, memory[:work], check = breathe) == .None {
			size, whole = fit, {int(clamp(drawing.width, 1, 1e6)), int(clamp(drawing.height, 1, 1e6))}
		}
		return
	}
	file := ipc.memory_new(bytes)
	defer ipc.memory_free(file, bytes)
	if count, _ := ipc.fs_load(files, file[:bytes]); count < bytes {
		return
	}
	about, wrong := image.header(file[:bytes], room.width)
	need := about.width * about.height * 3 + about.work
	if wrong != .None || need > pixels_most || !memory_fits(bytes + need + DECODER_BYTES) {
		return
	}
	picture, _ := image.load_bytes(file[:bytes], theme.BG, breathe, side = room.width)
	defer image.drop(&picture)
	if picture.pixels == nil || picture.rows < picture.height {
		return
	}
	size, whole = fitting(f64(picture.width), f64(picture.height), room, false), {picture.width, picture.height}
	// Each pixel is the middle of all that it stands for.
	for y in 0 ..< size.y {
		top := y * picture.height / size.y
		end := max((y + 1) * picture.height / size.y, top + 1)
		for x in 0 ..< size.x {
			left := x * picture.width / size.x
			right := max((x + 1) * picture.width / size.x, left + 1)
			sum: [3]int
			for row in top ..< end {
				line := picture.pixels[(row * picture.width + left) * 3:][:(right - left) * 3]
				for i := 0; i < len(line); i += 3 {
					sum += {int(line[i]), int(line[i + 1]), int(line[i + 2])}
				}
			}
			sum /= (end - top) * (right - left)
			room.pixels[y * room.pitch + x] = u32(sum.r) << 16 | u32(sum.g) << 8 | u32(sum.b)
		}
	}
	return
}

// The size with the same shape that fits. Only a drawing is made larger than it is.
@(private="file")
fitting :: proc "contextless" (width, height: f64, room: draw.Surface, grows: bool) -> [2]int {
	scale := min(f64(room.width) / width, f64(room.height) / height)
	if !grows {
		scale = min(scale, 1)
	}
	return {clamp(int(width * scale + 0.5), 1, room.width), clamp(int(height * scale + 0.5), 1, room.height)}
}

// Whether there is memory for something that is soon given back, beside a window as large as the screen. Asking for more
// than there is would end the program.
memory_fits :: proc "contextless" (bytes: int) -> bool {
	taken := OWN_BYTES + ipc.window_pixels_most() * size_of(u32)
	for some in ([?][]u8{g_picks.bytes, g_held.bytes, g_walk_memory, g_info.memory, g_zip.list, g_zip.bytes, g_zip.room}) {
		taken += len(some)
	}
	taken += ipc.names_memory(&g_panes[0].names) + ipc.names_memory(&g_panes[1].names)
	taken += ipc.names_memory(&g_plan.old_names) + ipc.names_memory(&g_plan.new_names) if g_plan != nil else 0
	taken += MEMORY_BYTES if g_archive_memory != nil else 0
	taken += LOOK_WIDTH * LOOK_HEIGHT * size_of(u32) if g_look.pixels != nil else 0
	return taken + bytes <= TASK_BYTES
}
