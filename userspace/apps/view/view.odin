/*
Shows PNG, JPEG, GIF and SVG pictures, one file or those in a folder: fitted, zoomed and panned, with a status line that
also has the color below the pointer. What is cut, turned, mirrored or made brighter can be saved as a copy.
Try: run --file /a.png view

  view.odin     the window, and what the keys do
  folder.odin   which pictures there are
  drawing.odin  SVG
  change.odin   cutting, turning and mirroring, the clipboard, and saving
  adjust.odin   brightness and contrast, and going back
  glide.odin    smooth zoom and panning, and the slideshow
  info.odin     how often each color is there, and what the file says
*/
package view

import "lib:draw"
import "lib:draw/font"
import "lib:draw/image"
import "lib:draw/svg"
import "lib:fmt"
import "lib:ipc"
import "lib:math"
import "lib:sys"
import "lib:system/screen_text"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:ui/theme"

ONE          :: 1 << 16 // zoom 1:1, in 16.16
SCREEN_MOST  :: 8192
NAME_LEAST   :: 16 // our choice: characters of the name that go before all else
WIDE_COLUMNS :: 100 // our choice: from here on the status line has the color in decimal as well
SAMPLES_MOST :: 4 // per side of the block that one screen pixel averages

@(rodata)
ZOOMS := [17]int{
	ONE / 16, ONE / 12, ONE / 8, ONE / 6, ONE / 4, ONE / 3, ONE / 2, ONE * 2 / 3, ONE,
	ONE * 3 / 2, ONE * 2, ONE * 3, ONE * 4, ONE * 6, ONE * 8, ONE * 12, ONE * 16,
}

g_picture: image.Picture
g_error: image.Load_Error // what is wrong with it
g_refused: string // why nothing is shown
g_left, g_top: int // of the picture, in the window
g_view_width, g_view_height: int
g_pointer_x, g_pointer_y: int
g_zoom := ONE
g_fitted := true
g_dragging: bool
g_loading: bool // the next one, while the last is still shown
g_given: bool // something was dropped or chosen
g_steps: int // to go on through the pictures, once this one is loaded
g_copied: bool // the color below the pointer, just now
g_columns: [SCREEN_MOST][SAMPLES_MOST]i32 // the source columns of each screen column

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "view")
	ipc.drop_accept(.Reads)
	g_refused = "Loading"
	window_draw()
	pictures_find()
	picture_load()
	for {
		events, idle := 0, 0
		given_take() // what came while a picture was loaded, before a key asks for something else
		for event, key in app.next() {
			events += 1
			#partial switch event.kind {
			case .Key, .None: key_take(key) // the second if it repeats
			case .Drop: g_given = true
			case .Chosen: // at once, as the next key may ask for another one
				if app.g_choosing == .Save {
					chosen_save()
				} else {
					g_given |= app.chosen_drop()
				}
			case .Button, .Motion:
				x, y := int(event.x), int(event.y)
				if event.kind == .Button && event.code == 1 {
					g_dragging = event.down
				}
				g_copied = false
				moved_x, moved_y := x - g_pointer_x, y - g_pointer_y
				g_pointer_x, g_pointer_y = x, y
				switch {
				case g_cutting && g_dragging: cut_drag(first = event.kind == .Button)
				case event.kind == .Motion && g_dragging:
					glide_stop()
					view_pan(moved_x, moved_y)
				case event.kind == .Motion: idle += 1
				}
			case .Wheel:
				g_note_text = ""
				for _ in 0 ..< min(abs(int(event.y)), len(ZOOMS)) {
					zoom_step(event.y > 0, g_pointer_x, g_pointer_y)
				}
			}
		}
		given_take()
		if g_slides && ipc.now_us() >= g_slide_us {
			g_steps += 1
			slides_wait()
		}
		if g_steps != 0 {
			picture_step()
			slides_wait() // it is seen for the whole of its time, however long it took to load
		}
		moved := glides()
		glide_step()
		// If the pointer only moved, only the status line changes. Waking without an event may mean a new size.
		if idle == 0 || events > idle || moved {
			window_draw()
		} else {
			status_show()
		}
		until := g_slide_us if g_slides else 0
		if glides() {
			until = ipc.now_us() + GLIDE_US
		}
		app.wait(until)
	}
}

given_take :: proc "contextless" () {
	for g_given { // again if one comes while a picture is loaded
		g_given = false
		files_take()
	}
}

// Saves where the user has chosen.
chosen_save :: proc "contextless" () {
	if file, ok := app.chosen_take(); ok {
		copy_save_as(&file)
		ipc.files_leave(&file)
	}
}

// Shows what was dropped or chosen, or saves if that came while a picture was loaded.
files_take :: proc "contextless" () {
	if app.g_choosing == .Save {
		chosen_save()
	} else {
		app.chosen_drop()
	}
	if app.g_dropped_count == 0 {
		return
	}
	app.dropped_take()
	g_steps, g_dragging, g_now, g_slides = 0, false, 0, false
	g_beside, g_beside_path = nil, ""
	g_folder, g_count, g_names_count = nil, 0, 0
	pictures_find()
	picture_load()
}

// Reads and decodes the picture that is chosen, and leaves in g_refused why nothing can be shown, or "".
picture_load :: proc "contextless" () {
	image.drop(&g_picture) // first, as two of the largest have no room
	drawing_drop()
	g_error, g_fitted, g_copied, g_cutting, g_note_text, g_pasted = nil, true, false, false, "", false
	g_glide = {}
	states_begin()
	info_forget()
	if g_count == 0 {
		g_refused = "O opens a picture" if app.g_folder_count == 0 else "There is no picture here: O opens one from elsewhere"
		return
	}
	files, path := picture_place()
	wrong: svg.Error
	if g_drawing, wrong, _ = svg.file_open(files, path); g_drawing != nil {
		g_refused = ""
		return
	} else if wrong != .None && wrong != .Not_Svg {
		g_refused = svg.error_text(wrong)
		return
	}
	g_picture, g_error = image.load(files, theme.SURFACE, loading_check, path = path, alpha = true)
	g_shape = image.shape_whole(&g_picture)
	g_refused = image.load_error_text(g_error) if g_picture.pixels == nil else ""
}

// Goes on by g_steps, around the ends. What is asked for while a picture is loaded is added up.
picture_step :: proc "contextless" () {
	for g_steps != 0 {
		steps := g_steps
		g_steps = 0
		if g_count < 2 {
			return
		}
		g_now = ((g_now + steps) % g_count + g_count) % g_count
		// What was shown stays until the next one is there.
		g_loading = true
		status_show()
		g_loading = false
		picture_load()
	}
}

// Called now and then while the picture is decoded, so that the window can be closed meanwhile.
loading_check :: proc "contextless" (_: rawptr) {
	for event, key in app.next() {
		switch key {
		case 'q', keys.ESCAPE: ipc.exit()
		case 'n':              g_steps += 1
		case 'p':              g_steps -= 1
		case ' ':              slides_stop()
		}
		#partial switch event.kind {
		case .Drop, .Chosen: g_given = true
		case .Button: g_dragging = event.down && event.code == 1
		case .Motion: g_pointer_x, g_pointer_y = int(event.x), int(event.y)
		}
	}
}

key_take :: proc "contextless" (key: keys.Key) {
	middle_x, middle_y := g_view_width / 2, g_view_height / 2
	step_x, step_y := max(g_view_width / 8, 1), max(g_view_height / 8, 1)
	if key != 0 {
		g_note_text = ""
	}
	tone := g_tone
	if g_cutting {
		switch key {
		case keys.ESCAPE: g_cutting = false
			return
		case 'x', keys.ENTER: cut_apply()
			return
		}
	}
	switch key {
	case 'q', keys.ESCAPE: ipc.exit()
	case 'n':              g_steps += 1
	case 'p':              g_steps -= 1
	case 'c':              color_copy()
	case 'x':              cut_begin()
	case 'r':              turn(1)
	case 'R':              turn(3)
	case 'H':              mirror(across = true)
	case 'V':              mirror(across = false)
	case 's':              copy_save()
	case 'S':              copy_ask()
	case 'O', keys.CONTROL | 'o': app.choose_open(ENDINGS)
	case 'F':
		if g_count > 0 && !g_pasted {
			app.place_show(picture_place())
		}
	case 'i':              g_info = !g_info
	case ' ':              slides_toggle()
	case '<':              pause_set(-1)
	case '>':              pause_set(1)
	case '[', ']':
		tone.brightness += TONE_STEP if key == ']' else -TONE_STEP
		tone_set(tone, .Brightness)
	case '{', '}':
		tone.contrast += TONE_STEP if key == '}' else -TONE_STEP
		tone_set(tone, .Contrast)
	case 'I':
		tone.inverted = !tone.inverted
		tone_set(tone, .Invert)
	case '\\':             compare_toggle()
	case keys.BACKSPACE:   original_set()
	case 'u', keys.CONTROL | 'z': undo(-1)
	case 'U', keys.CONTROL | 'y': undo(1)
	case keys.CONTROL | 'c': picture_copy()
	case keys.CONTROL | 'v': picture_paste()
	case '+':              zoom_step(true, middle_x, middle_y)
	case '-':              zoom_step(false, middle_x, middle_y)
	case '=', '1':         zoom_set(ONE, middle_x, middle_y)
	case 'f', '0':
		if is_drawing() || g_picture.pixels == nil {
			g_fitted = true
		} else {
			glide_zoom(zoom_fitted(), {middle_x, middle_y}, fits = true)
		}
	case 'h', keys.LEFT:   glide_pan(step_x, 0)
	case 'l', keys.RIGHT:  glide_pan(-step_x, 0)
	case 'k', keys.UP:     glide_pan(0, step_y)
	case 'j', keys.DOWN:   glide_pan(0, -step_y)
	}
}

zoom_step :: proc "contextless" (up: bool, around_x, around_y: int) {
	now := drawing_zoom() if is_drawing() else g_glide.zoom if g_glide.zooms else g_zoom
	zoom := now
	for i in 0 ..< len(ZOOMS) {
		candidate := ZOOMS[len(ZOOMS) - 1 - i if up else i]
		if candidate != now && (candidate > now) == up {
			zoom = candidate
		}
	}
	zoom_set(zoom, around_x, around_y)
}

// The point of the picture under (around_x, around_y) stays there. A drawing goes at once, as each size of it is made
// anew.
zoom_set :: proc "contextless" (zoom, around_x, around_y: int) {
	if is_drawing() {
		drawing_zoom_set(zoom, around_x, around_y)
		return
	}
	if g_picture.pixels != nil {
		glide_zoom(zoom, {around_x, around_y})
	}
}

zoom_fitted :: proc "contextless" () -> int {
	return max(min(ONE, g_view_width * ONE / g_shape.width, g_view_height * ONE / g_shape.height), 1)
}

view_pan :: proc "contextless" (x, y: int) {
	g_left += x
	g_top += y
	view_settle()
}

scaled :: proc "contextless" (side: int) -> int {
	return max(side * g_zoom / ONE, 1)
}

// Fits if asked to, centers what is smaller than the window, and keeps the rest from leaving it.
view_settle :: proc "contextless" () {
	if g_picture.width == 0 || g_view_width <= 0 || g_view_height <= 0 {
		return
	}
	if g_fitted {
		g_zoom = zoom_fitted()
	}
	width, height := scaled(g_shape.width), scaled(g_shape.height)
	g_left = (g_view_width - width) / 2 if width <= g_view_width else clamp(g_left, g_view_width - width, 0)
	g_top = (g_view_height - height) / 2 if height <= g_view_height else clamp(g_top, g_view_height - height, 0)
}

// The source column or row of sample `i` of `n` across the screen pixel `at` of the scaled picture.
sample_at :: proc "contextless" (at, i, n, side: int) -> int {
	return min((2 * (at * n + i) + 1) * ONE / (2 * n * g_zoom), side - 1)
}

// The pixel of the picture below the pointer. Not ok if there is none, or it was never decoded.
pixel_find :: proc "contextless" () -> (x, y: int, color: u32, ok: bool) {
	left, top := g_pointer_x - g_left, g_pointer_y - g_top
	if g_picture.pixels == nil || left < 0 || top < 0 || left >= scaled(g_shape.width) || top >= scaled(g_shape.height) ||
	   g_pointer_x >= g_view_width || g_pointer_y >= g_view_height {
		return
	}
	x, y = sample_at(left, 0, 1, g_shape.width), sample_at(top, 0, 1, g_shape.height)
	at := g_shape.start + x * g_shape.step_x + y * g_shape.step_y
	if at >= g_picture.rows * g_picture.width {
		return
	}
	pixel := pixel_shown(at)
	return x, y, pixel[0] << 16 | pixel[1] << 8 | pixel[2], true
}

// Red, green and blue as they are shown, over the ground if it is transparent.
pixel_shown :: #force_inline proc "contextless" (at: int) -> [3]u32 {
	source := g_picture.pixels[at * 3:]
	pixel := [3]u32{u32(g_levels[source[0]]), u32(g_levels[source[1]]), u32(g_levels[source[2]])}
	if g_picture.alpha != nil && g_picture.alpha[at] != 255 {
		alpha, ground := u32(g_picture.alpha[at]), theme.SURFACE
		pixel = (pixel * alpha + [3]u32{ground >> 16 & 255, ground >> 8 & 255, ground & 255} * (255 - alpha) + 127) / 255
	}
	return pixel
}

color_text :: proc "contextless" (buffer: []u8, color: u32) -> string {
	@(static, rodata) DIGITS := "0123456789ABCDEF"
	buffer[0] = '#'
	for i in 0 ..< 6 {
		buffer[1 + i] = DIGITS[color >> uint(20 - 4 * i) & 15]
	}
	return string(buffer[:7])
}

// As #RRGGBB, to the clipboard.
color_copy :: proc "contextless" () {
	if _, _, color, ok := pixel_find(); ok {
		text: [7]u8
		ipc.clip_copy(transmute([]u8)color_text(text[:], color))
		g_copied = true
	}
}

// Scaling down averages n x n samples of each block, scaling up repeats pixels (n = 1). As the window manager may look at
// any time, each row is put together first, with all that lies on top of it, and then shown.
picture_draw :: proc "contextless" () {
	@(static) line: [SCREEN_MOST]u32
	target, width := app.g_target, g_shape.width
	n := clamp(math.ceil_div(ONE, g_zoom), 1, SAMPLES_MOST) if !glides() else 1 // what moves is not looked at as closely
	panel := info_make()
	first_x := max(g_left, 0)
	end_x := min(g_left + scaled(width), g_view_width, SCREEN_MOST)
	for x in first_x ..< end_x {
		for i in 0 ..< n {
			g_columns[x][i] = i32(sample_at(x - g_left, i, n, width) * g_shape.step_x)
		}
	}
	bottom := g_top + scaled(g_shape.height)
	for y in 0 ..< g_view_height {
		row := draw.surface(raw_data(line[:]), 0, min(target.width, SCREEN_MOST), g_view_height) // it stands for each
		row.clip.y, row.clip.h = y, 1
		draw.fill(row, row.clip, theme.BG)
		if y >= g_top && y < bottom {
			picture_row(line[:], y, n, first_x, end_x)
			cut_draw(row, y)
		}
		draw.blit_glass(row, panel.x, panel.y, draw.surface(raw_data(g_info_pixels[:]), INFO_WIDTH, panel.w, panel.h), {0, 0, panel.w, panel.h}, theme.RADIUS)
		sys.pixels_copy(target.pixels[y * target.pitch:], raw_data(line[:]), row.width)
	}
}

picture_row :: proc "contextless" (line: []u32, y, n, first_x, end_x: int) {
	end := g_picture.rows * g_picture.width
	rows: [SAMPLES_MOST]int
	for j in 0 ..< n {
		rows[j] = g_shape.start + sample_at(y - g_top, j, n, g_shape.height) * g_shape.step_y
	}
	for x in first_x ..< end_x {
		sum: [3]u32
		count: u32
		for row in rows[:n] {
			for column in g_columns[x][:n] {
				if at := row + int(column); at < end { // else it was never decoded, and stays empty
					sum += pixel_shown(at)
					count += 1
				}
			}
		}
		if count > 1 {
			sum /= count
		}
		if count > 0 {
			line[x] = sum[0] << 16 | sum[1] << 8 | sum[2]
		}
	}
}

// The grid cannot show pixels, so its rows are drawn over the picture by hand.
cells_draw :: proc "contextless" (cells: []font.Cell, left, y: int) {
	for cell, i in cells {
		x := left + i * app.g_grid.width
		if x + app.g_grid.width <= app.g_target.width {
			font.ink_put(&app.g_grid.renderer, app.g_target, x, y, cell.character, cell.color, cell.ground)
		}
	}
}

window_draw :: proc "contextless" () {
	if !app.begin() {
		return
	}
	target, cell_height := app.g_target, app.g_grid.height
	width, height := target.width, target.height
	g_view_width, g_view_height = width, max(height - cell_height, 0)
	drawing_follow()
	view_settle()
	if g_refused != "" {
		draw.fill(target, target.clip, theme.BG)
		cells := app.row(0, theme.BG)
		app.put(cells, 0, g_refused, theme.WARN)
		left := max(width - len(g_refused) * app.g_grid.width, 0) / 2
		cells_draw(cells[:min(len(g_refused), len(cells))], left, g_view_height / 2)
	} else {
		picture_draw()
	}
	status_draw()
	screen_text.end()
	ipc.window_show(0, height)
}

// Draws no more than the status line, if the window is as it was.
status_show :: proc "contextless" () {
	if !app.begin() {
		return
	}
	if app.g_target.width != g_view_width || max(app.g_target.height - app.g_grid.height, 0) != g_view_height {
		window_draw()
		return
	}
	status_draw()
	screen_text.end()
	ipc.window_show(g_view_height, app.g_target.height)
}

// The status line is put together in pixels of its own, so that it does not flicker while a picture moves.
status_draw :: proc "contextless" () {
	@(static) pixels: [1 << 18]u32
	target, height := app.g_target, app.g_grid.height
	if target.height < height || target.width * height > len(pixels) {
		status_put()
		return
	}
	below := draw.surface(([^]u32)(uintptr(&pixels) - uintptr(g_view_height * target.width * size_of(u32))), target.width, target.width, target.height)
	below.clip.y, below.clip.h = g_view_height, height
	app.g_target = below
	status_put()
	app.g_target = target
	draw.blit(target, 0, g_view_height, below, below.clip)
}

// At the right the pixel below the pointer. At the left the zoom, the size and kind of the picture, what is wrong
// with it, and which one it is.
@(private = "file")
status_put :: proc "contextless" () {
	@(static, rodata)
	KINDS := [7]string{" gray ", "", " RGB ", " palette ", " gray+alpha ", "", " RGBA "}
	target, cell := app.g_target, app.g_grid.width
	if target.height < app.g_grid.height {
		return
	}
	draw.fill(target, {0, g_view_height, target.width, app.g_grid.height}, theme.SURFACE)
	cells := app.row(0, theme.SURFACE)
	for &cell in cells { // of what window_draw may have said with it
		cell.character = 0
	}
	cells = cells[:min(len(cells), target.width / max(cell, 1))]
	if x, y, color, ok := pixel_find(); ok && !g_loading {
		text: [48]u8
		hex: [7]u8
		tuple := ""
		if len(cells) >= WIDE_COLUMNS {
			tuple = fmt.bprintf(text[:], "  (%i, %i, %i)", int(color >> 16), int(color >> 8 & 255), int(color & 255))
		}
		place_text: [24]u8
		place := fmt.bprintf(place_text[:], "%i, %i", x, y)
		start := len(cells) - len(place) - len(tuple) - 13 // two around the swatch of two, the color, and one at each end
		if start >= min(len(name_now()) + 2, NAME_LEAST) { // the name goes first
			at := app.put(cells, start + 1, place, theme.MUTED_HI)
			draw.fill(target, {(at + 1) * cell, g_view_height + 2, 2 * cell, app.g_grid.height - 4}, color)
			app.put(cells, at + 4, "Copied " if g_copied else color_text(hex[:], color), theme.OK if g_copied else theme.FG)
			app.put(cells, at + 11, tuple, theme.MUTED_HI)
			cells_draw(cells[start:], start * cell, g_view_height)
			cells = cells[:start]
		}
	}
	at := 1
	if g_note_text != "" || g_cutting {
		if g_note_text != "" {
			app.put(cells, at, g_note_text, theme.ERR if g_note_wrong else theme.OK)
		} else {
			if !draw.is_empty(g_cut) {
				at = app.put_number(cells, at, u64(g_cut.w), 1, theme.FG)
				at = app.put(cells, at, " x ", theme.MUTED_HI)
				at = app.put_number(cells, at, u64(g_cut.h), 1, theme.FG) + 2
			}
			HINT, SHORT :: "Drag over what stays, Enter cuts, Esc cancels", "Enter cuts, Esc cancels"
			app.put(cells, at, HINT if at + len(HINT) < len(cells) else SHORT, theme.MUTED_HI)
		}
		cells_draw(cells, 0, g_view_height)
		return
	}
	// What there is room for beside the name
	room := len(cells) - at - min(len(name_now()), 2 * NAME_LEAST) - (8 if g_count > 1 else 0)
	if g_loading {
		at = app.put(cells, at, "Loading  ", theme.MUTED_HI)
	} else if g_picture.pixels != nil {
		zoom := int(g_scale * f64(g_zoom)) if g_drawing != nil else g_zoom
		at = app.put_number(cells, at, u64((zoom * 100 + ONE / 2) / ONE), 1, theme.FG)
		at = app.put(cells, at, "%  ", theme.MUTED_HI)
		size := [2]int{g_shape.width, g_shape.height}
		if is_drawing() {
			size = {int(g_drawing.width + 0.5), int(g_drawing.height + 0.5)}
		}
		if room >= 18 {
			at = app.put_number(cells, at, u64(size.x), 1, theme.FG)
			at = app.put(cells, at, " x ", theme.MUTED_HI)
			at = app.put_number(cells, at, u64(size.y), 1, theme.FG) + 2
		}
		if g_drawing != nil {
			if room >= 24 {
				at = app.put(cells, at - 1, "SVG  ", theme.MUTED_HI)
			}
			if g_drawing_error != .None {
				at = app.put(cells, at, svg.error_text(g_drawing_error), theme.WARN) + 2
			}
		} else if room >= 38 {
			at = app.put(cells, at - 2, KINDS[g_picture.color], theme.MUTED_HI)
			at = app.put_number(cells, at, u64(g_picture.depth), 1, theme.FG)
			at = app.put(cells, at, "-bit interlaced  " if g_picture.interlaced else "-bit  ", theme.MUTED_HI)
		}
		if g_error != nil {
			at = app.put(cells, at, image.load_error_text(g_error), theme.WARN) + 2
		}
	}
	if g_count > 1 {
		at = app.put_number(cells, at, u64(g_now + 1), 1, theme.FG)
		at = app.put(cells, at, "/", theme.MUTED_HI)
		at = app.put_number(cells, at, u64(g_count), 1, theme.FG) + 1
	}
	name := name_now()
	if left := max(len(cells) - at - 1, 0); len(name) > left {
		at = app.put(cells, at, name[:max(left - 1, 0)], theme.MUTED_HI)
		at = app.put(cells, at, "…", theme.MUTED_HI)
	} else {
		at = app.put(cells, at, name, theme.MUTED_HI)
	}
	hint := "changed, s saves a copy, u goes back" if is_changed() else "i info  Space slideshow  x cut  r R turn  [ ] { } light"
	if g_picture.pixels != nil && at + 2 + len(hint) < len(cells) {
		app.put(cells, at + 2, hint, theme.WARN if is_changed() else theme.MUTED)
	}
	cells_draw(cells, 0, g_view_height)
}
