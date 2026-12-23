// Shows one PNG picture: fitted, zoomed and panned, with a status line.
// Try: run --file /a.png imgview
package imgview

import "lib:app"
import "lib:draw"
import "lib:font"
import "lib:image"
import "lib:ipc"
import "lib:keys"
import "lib:math"
import "lib:theme"

ONE          :: 1 << 16 // zoom 1:1, in 16.16
SCREEN_MOST  :: 8192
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
g_columns: [SCREEN_MOST][SAMPLES_MOST]i32 // the source columns of each screen column

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "imgview")
	g_refused = "Loading"
	window_draw()
	g_refused = picture_load()
	for {
		events, idle := 0, 0
		for event, key in app.next() {
			events += 1
			#partial switch event.kind {
			case .Key, .None: key_take(key) // the second if it repeats
			case .Button, .Motion:
				x, y := int(event.x), int(event.y)
				if event.kind == .Button && event.code == 1 {
					g_dragging = event.down
				}
				if event.kind == .Motion && g_dragging {
					view_pan(x - g_pointer_x, y - g_pointer_y)
				} else if event.kind == .Motion {
					idle += 1
				}
				g_pointer_x, g_pointer_y = x, y
			case .Wheel:
				for _ in 0 ..< min(abs(int(event.y)), len(ZOOMS)) {
					zoom_step(event.y > 0, g_pointer_x, g_pointer_y)
				}
			}
		}
		// Nothing changes if the pointer only moved. Waking without an event may mean a new size.
		if idle == 0 || events > idle {
			window_draw()
		}
		app.wait()
	}
}

// Reads and decodes the file, once. Returns why nothing can be shown, or "".
picture_load :: proc "contextless" () -> string {
	if app.g_folder_count == 0 {
		return "Start it with --file and a PNG picture"
	}
	g_picture, g_error = image.png_load(&app.g_folders[0].files, theme.SURFACE, loading_check)
	return image.load_error_text(g_error) if g_picture.pixels == nil else ""
}

// Called now and then while the picture is decoded, so that the window can be closed meanwhile.
loading_check :: proc "contextless" (_: rawptr) {
	for _, key in app.next() {
		if key == 'q' || key == keys.ESCAPE {
			ipc.exit()
		}
	}
}

key_take :: proc "contextless" (key: keys.Key) {
	middle_x, middle_y := g_view_width / 2, g_view_height / 2
	step_x, step_y := max(g_view_width / 8, 1), max(g_view_height / 8, 1)
	switch key {
	case 'q', keys.ESCAPE: ipc.exit()
	case '+':              zoom_step(true, middle_x, middle_y)
	case '-':              zoom_step(false, middle_x, middle_y)
	case '=', '1':         zoom_set(ONE, middle_x, middle_y)
	case 'f', '0':         g_fitted = true
	case 'h', keys.LEFT:   view_pan(step_x, 0)
	case 'l', keys.RIGHT:  view_pan(-step_x, 0)
	case 'k', keys.UP:     view_pan(0, step_y)
	case 'j', keys.DOWN:   view_pan(0, -step_y)
	}
}

zoom_step :: proc "contextless" (up: bool, around_x, around_y: int) {
	zoom := g_zoom
	for i in 0 ..< len(ZOOMS) {
		candidate := ZOOMS[len(ZOOMS) - 1 - i if up else i]
		if candidate != g_zoom && (candidate > g_zoom) == up {
			zoom = candidate
		}
	}
	zoom_set(zoom, around_x, around_y)
}

// The point of the picture under (around_x, around_y) stays there.
zoom_set :: proc "contextless" (zoom, around_x, around_y: int) {
	g_left = around_x - (around_x - g_left) * zoom / g_zoom
	g_top = around_y - (around_y - g_top) * zoom / g_zoom
	g_zoom = zoom
	g_fitted = false
	view_settle()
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
		g_zoom = max(min(ONE, g_view_width * ONE / g_picture.width, g_view_height * ONE / g_picture.height), 1)
	}
	width, height := scaled(g_picture.width), scaled(g_picture.height)
	g_left = (g_view_width - width) / 2 if width <= g_view_width else clamp(g_left, g_view_width - width, 0)
	g_top = (g_view_height - height) / 2 if height <= g_view_height else clamp(g_top, g_view_height - height, 0)
}

// The source column or row of sample `i` of `n` across the screen pixel `at` of the scaled picture.
sample_at :: proc "contextless" (at, i, n, side: int) -> int {
	return min((2 * (at * n + i) + 1) * ONE / (2 * n * g_zoom), side - 1)
}

// Scaling down averages n x n samples of each block, scaling up repeats pixels (n = 1).
picture_draw :: proc "contextless" () {
	target, width := app.g_target, g_picture.width
	n := clamp(math.ceil_div(ONE, g_zoom), 1, SAMPLES_MOST)
	first_x := max(g_left, 0)
	end_x := min(g_left + scaled(width), g_view_width, SCREEN_MOST)
	for x in first_x ..< end_x {
		for i in 0 ..< n {
			g_columns[x][i] = i32(sample_at(x - g_left, i, n, width))
		}
	}
	for y in max(g_top, 0) ..< min(g_top + scaled(g_picture.height), g_view_height) {
		rows: [SAMPLES_MOST]int
		for j in 0 ..< n {
			rows[j] = sample_at(y - g_top, j, n, g_picture.height)
		}
		line := target.pixels[y * target.pitch:]
		for x in first_x ..< end_x {
			r, g, b, count: u32
			// Rows that were never decoded stay empty.
			for j := 0; j < n && rows[j] < g_picture.rows; j += 1 {
				source := g_picture.pixels[rows[j] * width * 3:]
				for i in 0 ..< n {
					pixel := source[int(g_columns[x][i]) * 3:]
					r += u32(pixel[0])
					g += u32(pixel[1])
					b += u32(pixel[2])
					count += 1
				}
			}
			if count == 1 {
				line[x] = r << 16 | g << 8 | b
			} else if count > 1 {
				line[x] = (r / count) << 16 | (g / count) << 8 | b / count
			}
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
	view_settle()
	draw.fill(target, target.clip, theme.BG)
	if g_refused != "" {
		cells := app.row(0, theme.BG)
		app.put(cells, 0, g_refused, theme.WARN)
		left := max(width - len(g_refused) * app.g_grid.width, 0) / 2
		cells_draw(cells[:min(len(g_refused), len(cells))], left, g_view_height / 2)
	} else {
		picture_draw()
	}
	if height >= cell_height {
		draw.fill(target, {0, g_view_height, width, cell_height}, theme.SURFACE)
		if g_refused == "" {
			status_draw()
		}
	}
	ipc.window_show(0, height)
}

// The size and kind of the picture, the zoom, and what is wrong with the file.
status_draw :: proc "contextless" () {
	@(static, rodata)
	KINDS := [7]string{" gray ", "", " RGB ", " palette ", " gray+alpha ", "", " RGBA "}
	cells := app.row(0, theme.SURFACE)
	at := app.put_number(cells, 1, u64(g_picture.width), 1, theme.FG)
	at = app.put(cells, at, " x ", theme.MUTED_HI)
	at = app.put_number(cells, at, u64(g_picture.height), 1, theme.FG)
	at = app.put(cells, at, KINDS[g_picture.color], theme.MUTED_HI)
	at = app.put_number(cells, at, u64(g_picture.depth), 1, theme.FG)
	at = app.put(cells, at, "-bit interlaced " if g_picture.interlaced else "-bit ", theme.MUTED_HI)
	at = app.put_number(cells, at + 1, u64((g_zoom * 100 + ONE / 2) / ONE), 1, theme.FG)
	at = app.put(cells, at, "%", theme.MUTED_HI)
	app.put(cells, at + 2, image.load_error_text(g_error), theme.WARN)
	cells_draw(cells, 0, g_view_height)
}
