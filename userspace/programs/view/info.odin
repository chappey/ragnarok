package view

import "lib:app"
import "lib:draw"
import "lib:ipc"
import "lib:math"
import "lib:theme"
import "lib:time"
import "lib:ui"

// What there is to know about the picture, on top of it: how often each number of red, green and blue is there, as it is
// shown now, and what the file says.

INFO_WIDTH    :: 256 + 2 * theme.PADDING
INFO_HEIGHT   :: 420 // our choice: room for all lines, also of large text
GRAPH_HEIGHT  :: 96 // our choice
GRAPH_LEAST   :: 24
SAMPLES_COUNT :: 1 << 20 // our choice: pixels that are looked at. Of more, every other, and so on

Counts :: [3][256]u32

g_info: bool
g_info_pixels: [INFO_WIDTH * INFO_HEIGHT]u32
g_info_ui: ui.Context
g_counts: Counts // of the pixels as they are in the file, in the part that is shown
g_counted: struct { // what they are of
	pixels:              [^]u8,
	start, size, across: int,
}
g_file: struct { // of the one that is shown
	known:    bool,
	size:     u64,
	modified: i64,
}

@(private = "file")
counts_make :: proc "contextless" () {
	s := &g_shape
	is_for := type_of(g_counted){g_picture.pixels, 0, s.width * s.height, s.width if abs(s.step_x) == 1 else s.height}
	// The corner with the least number is the same however it is turned.
	is_for.start = s.start + min((s.width - 1) * s.step_x, 0) + min((s.height - 1) * s.step_y, 0)
	if is_for == g_counted {
		return
	}
	g_counted = is_for
	g_counts = {}
	step := 1
	for (s.width / step) * (s.height / step) > SAMPLES_COUNT {
		step += 1
	}
	end := g_picture.rows * g_picture.width
	for y := step / 2; y < s.height; y += step {
		at := s.start + y * s.step_y + step / 2 * s.step_x
		for x := step / 2; x < s.width; x += step {
			if at < end && (g_picture.alpha == nil || g_picture.alpha[at] != 0) {
				for &count, color in g_counts {
					count[g_picture.pixels[at * 3 + color]] += 1
				}
			}
			at += step * s.step_x
		}
	}
}

// For another picture, which could lie at the same place in memory.
info_forget :: proc "contextless" () {
	g_counted, g_file = {}, {}
}

// How often each number is shown, which is the one that `levels` has for that in the file.
counts_shown :: proc "contextless" (from: ^Counts, levels: ^[256]u8) -> (to: Counts) {
	for color in 0 ..< 3 {
		for count, value in from[color] {
			to[color][levels[value]] += count
		}
	}
	return
}

// Where all three lie over each other it is bright, and where two do, their mean.
@(private = "file")
graph_draw :: proc "contextless" (to: draw.Surface, r: draw.Rect, counts: ^Counts) {
	most := u32(1)
	for color in 0 ..< 3 { // black and white alone could make all others too small to see
		for count in counts[color][1:255] {
			most = max(most, count)
		}
	}
	COLORS := [3]u32{theme.ERR, theme.OK, theme.ACCENT}
	draw.fill(to, r, theme.BG)
	for x in 0 ..< r.w {
		heights: [3]int
		for &height, color in heights {
			count := u32(0)
			for value in x * 256 / r.w ..< max((x + 1) * 256 / r.w, x * 256 / r.w + 1) {
				count = max(count, counts[color][value])
			}
			// By the root, so that what is rare can be seen as well
			height = min(int(math.sqrt(f64(count) / f64(most)) * f64(r.h) + 0.5), r.h)
			height = max(height, 1) if count > 0 else 0
		}
		for up in 0 ..< max(heights[0], heights[1], heights[2]) {
			sum: [3]u32
			there := u32(0)
			for color, i in COLORS {
				if up < heights[i] {
					sum += {color >> 16 & 255, color >> 8 & 255, color & 255}
					there += 1
				}
			}
			color := theme.MUTED_HI if there == 3 else sum[0] / there << 16 | sum[1] / there << 8 | sum[2] / there
			to.pixels[(r.y + r.h - 1 - up) * to.pitch + r.x + x] = color
		}
	}
}

@(private = "file")
file_look :: proc "contextless" () {
	if g_file.known {
		return
	}
	g_file = {known = true}
	if g_pasted || g_count == 0 {
		return
	}
	files, path := &app.g_folders[0].files, ""
	if g_folder != nil {
		files, path = g_folder, name_now()
	}
	if ipc.fs_call(files, .Open, path) == .None {
		g_file.size, g_file.modified = files.channel.size, files.channel.modified
	}
}

// Draws it in pixels of its own, and says where in the window it goes: as much of it as there is room for.
info_make :: proc "contextless" () -> (r: draw.Rect) {
	if !g_info || g_picture.pixels == nil {
		return
	}
	r = {theme.GAP_OUT, theme.GAP_OUT, min(INFO_WIDTH, g_view_width - 2 * theme.GAP_OUT), min(INFO_HEIGHT, g_view_height - 2 * theme.GAP_OUT)}
	if r.w < 64 || r.h < GRAPH_LEAST + 2 * theme.PADDING {
		return {}
	}
	c := &g_info_ui
	c.text = &app.g_grid.renderer
	c.surface = draw.surface(raw_data(g_info_pixels[:]), INFO_WIDTH, r.w, r.h)
	draw.fill(c.surface, c.surface.clip, theme.SURFACE)
	area := draw.inset(c.surface.clip, theme.PADDING)

	counts_make()
	shown := counts_shown(&g_counts, &g_levels)
	graph_draw(c.surface, draw.split_top(&area, clamp(area.h / 2, GRAPH_LEAST, GRAPH_HEIGHT)), &shown)
	draw.split_top(&area, theme.GAP_IN)

	all := u64(0)
	for count in shown[1] {
		all += u64(count)
	}
	line :: proc "contextless" (area: ^draw.Rect, name: string, p: ^ui.Phrase, color := theme.FG) {
		c := &g_info_ui
		if area.h < ui.line_height(c) { // no halves of lines
			area.h = 0
			return
		}
		row := ui.line_take(c, area)
		ui.label(c, draw.split_left(&row, ui.columns(c, 9)), name, theme.MUTED_HI)
		ui.label(c, row, ui.phrase_text(p), color)
	}
	p: ui.Phrase
	size := [2]int{g_shape.width, g_shape.height}
	if is_drawing() {
		size = {int(g_drawing.width + 0.5), int(g_drawing.height + 0.5)}
	}
	ui.phrase_number(&p, u64(size.x))
	ui.phrase_add(&p, " x ")
	ui.phrase_number(&p, u64(size.y))
	line(&area, "Pixels", &p)
	if tenths := size.x * size.y / 100_000; tenths > 0 {
		p = {}
		ui.phrase_number(&p, u64(tenths / 10))
		ui.phrase_add(&p, ".")
		ui.phrase_number(&p, u64(tenths % 10))
		ui.phrase_add(&p, " million")
		line(&area, "", &p)
	}
	if file_look(); g_file.size > 0 {
		p = {}
		ui.phrase_number(&p, g_file.size / 1024 if g_file.size >= 1024 else g_file.size)
		ui.phrase_add(&p, " KiB" if g_file.size >= 1024 else " bytes")
		line(&area, "File", &p)
	}
	if g_file.modified != 0 {
		p = {}
		d := time.date_with_offset(g_file.modified, int(ipc.window_preferences().utc_offset_min))
		for part, i in d[:5] {
			ui.phrase_add(&p, "" if i == 0 else " " if i == 3 else ":" if i == 4 else "-")
			ui.phrase_number(&p, u64(part), 2)
		}
		line(&area, "Changed", &p)
	}
	for end, i in ([2]u32{shown[0][0] + shown[1][0] + shown[2][0], shown[0][255] + shown[1][255] + shown[2][255]}) {
		p = {}
		tenths := u64(end) * 1000 / max(3 * all, 1)
		ui.phrase_number(&p, tenths / 10)
		ui.phrase_add(&p, ".")
		ui.phrase_number(&p, tenths % 10)
		ui.phrase_add(&p, "% at the end")
		line(&area, "Darkest" if i == 0 else "Lightest", &p, theme.WARN if tenths >= 50 else theme.FG)
	}
	for number, i in ([2]int{g_tone.brightness, g_tone.contrast}) {
		if number != 0 {
			p = {}
			number_add(&p, number)
			line(&area, "Bright" if i == 0 else "Contrast", &p, theme.ACCENT)
		}
	}
	if g_state_count > 1 {
		p = {}
		ui.phrase_number(&p, u64(g_state))
		ui.phrase_add(&p, " of ")
		ui.phrase_number(&p, u64(g_state_count - 1))
		ui.phrase_add(&p, "  u U")
		line(&area, "Changes", &p)
	}
	r.h -= max(area.h, 0)
	for &pixel in g_info_pixels[:INFO_WIDTH * r.h] {
		pixel |= 235 << 24 // our choice: some of the picture can be seen through it
	}
	return
}

// With its sign.
number_add :: proc "contextless" (p: ^ui.Phrase, number: int) {
	ui.phrase_add(p, "+" if number > 0 else "-" if number < 0 else "")
	ui.phrase_number(p, u64(abs(number)))
}

note_number :: proc "contextless" (text: string, number: int) {
	p: ui.Phrase
	if text[len(text) - 2] == ':' {
		ui.phrase_number(&p, u64(number))
	} else {
		number_add(&p, number)
	}
	note_set(false, text, ui.phrase_text(&p))
}
