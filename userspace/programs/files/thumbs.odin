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
Folders as tiles, with small pictures of the pictures in them. A fixed number of those is kept, and the one that was not
seen for the longest time gives way. They are made one at a time, between the keys, as only one large picture has room
here at once. Services 23.11
*/

// Our choices
THUMB_WIDTH  :: 128
THUMB_HEIGHT :: 96
THUMBS_MOST  :: 64 // kept
THUMB_FILE   :: 8 << 20 // larger files,
THUMB_PIXELS :: 24 << 20 // and pictures that take more bytes, get none

Thumb :: struct {
	key:           u64, // 0: none
	seen:          u64, // the picture of the window that it was last in
	width, height: int, // 0: there can be none
	pixels:        [THUMB_WIDTH * THUMB_HEIGHT]u32,
}

g_thumbs: [THUMBS_MOST]Thumb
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
		name_draw(name, ui.field_text(&entry.name), theme.ACCENT if entry.is_folder else theme.FG)
		thumb: ^Thumb
		if !entry.is_folder && opener_shows(ui.field_text(&entry.name)) {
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

@(private="file")
opener_shows :: proc "contextless" (name: string) -> bool {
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
	name := ui.field_text(&entry.name)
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
	path, ok := path_join(ui.field_text(&entry.name))
	if !ok {
		return nil
	}
	key := u64(0xCBF29CE484222325) // FNV-1a, http://www.isthe.com/chongo/tech/comp/fnv/
	add :: proc "contextless" (key: ^u64, byte: u8) {
		key^ = (key^ ~ u64(byte)) * 0x100000001B3
	}
	for i in 0 ..< len(path) {
		add(&key, path[i])
	}
	for number in ([4]u64{u64(g.at), u64(entry.modified), entry.size, u64(theme.g_name)}) { // the theme is the ground behind it
		for shift := uint(0); shift < 64; shift += 8 {
			add(&key, u8(number >> shift))
		}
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

// Makes one of those that are wanted. True if there is a new one to show.
thumbs_follow :: proc "contextless" () -> bool {
	if g_want_count == 0 || g_job.what != "" || g_unpacks || g_archive_memory != nil {
		return false
	}
	want := g_wants[0]
	oldest := &g_thumbs[0]
	for &t in g_thumbs {
		if t.seen < oldest.seen {
			oldest = &t
		}
	}
	if oldest.key != 0 && oldest.seen == g_pictures { // the window shows more than there is room for
		g_want_count = 0
		return false
	}
	g = &g_panes[want.pane]
	oldest.key, oldest.seen, oldest.width, oldest.height = want.key, g_pictures, 0, 0
	if path, ok := path_join(ui.field_text(&g.entries[want.entry].name)); ok {
		thumb_make(oldest, &app.g_folders[g.at].files, path)
	}
	g = &g_panes[g_pane]
	copy(g_wants[:], g_wants[1:g_want_count])
	g_want_count -= 1
	return true
}

@(private="file")
thumb_make :: proc "contextless" (t: ^Thumb, files: ^ipc.Files, path: string) {
	if ipc.fs_call(files, .Open, path) != .None || files.channel.is_directory || files.channel.size > THUMB_FILE || files.channel.size == 0 {
		return
	}
	if fmt.ends_fold(path, ".svg") {
		drawing, _, _ := svg.file_open(files, path)
		if drawing == nil {
			return
		}
		defer svg.file_drop(drawing)
		width, height := fitting(max(drawing.width, 1), max(drawing.height, 1), true)
		bytes := svg.render_bytes(drawing, width, height)
		memory := ipc.memory_new(bytes)
		defer ipc.memory_free(memory, bytes)
		to := draw.surface(&t.pixels[0], THUMB_WIDTH, width, height)
		draw.fill(to, to.clip, theme.BG)
		if svg.render(drawing, to, width, height, memory[:bytes]) == .None {
			t.width, t.height = width, height
		}
		return
	}
	size := int(files.channel.size)
	file := ipc.memory_new(size)
	defer ipc.memory_free(file, size)
	if count, _ := ipc.fs_load(files, file[:size]); count < size {
		return
	}
	about, wrong := image.header(file[:size], THUMB_WIDTH)
	if wrong != .None || about.width * about.height * 3 + about.work > THUMB_PIXELS {
		return
	}
	picture, _ := image.load_bytes(file[:size], theme.BG, side = THUMB_WIDTH)
	defer image.drop(&picture)
	if picture.pixels == nil || picture.rows < picture.height {
		return
	}
	t.width, t.height = fitting(f64(picture.width), f64(picture.height), false)
	// Each pixel is the middle of all that it stands for.
	for y in 0 ..< t.height {
		top := y * picture.height / t.height
		end := max((y + 1) * picture.height / t.height, top + 1)
		for x in 0 ..< t.width {
			left := x * picture.width / t.width
			right := max((x + 1) * picture.width / t.width, left + 1)
			sum: [3]int
			for row in top ..< end {
				line := picture.pixels[(row * picture.width + left) * 3:][:(right - left) * 3]
				for i := 0; i < len(line); i += 3 {
					sum += {int(line[i]), int(line[i + 1]), int(line[i + 2])}
				}
			}
			sum /= (end - top) * (right - left)
			t.pixels[y * THUMB_WIDTH + x] = u32(sum.r) << 16 | u32(sum.g) << 8 | u32(sum.b)
		}
	}
}

// The size with the same shape that fits. Only a drawing is made larger than it is.
@(private="file")
fitting :: proc "contextless" (width, height: f64, grows: bool) -> (w, h: int) {
	scale := min(THUMB_WIDTH / width, THUMB_HEIGHT / height)
	if !grows {
		scale = min(scale, 1)
	}
	return clamp(int(width * scale + 0.5), 1, THUMB_WIDTH), clamp(int(height * scale + 0.5), 1, THUMB_HEIGHT)
}