package settings

import "lib:draw"
import "lib:draw/font"
import "lib:draw/image"
import "lib:ipc"
import "lib:ui"
import "lib:ui/theme"

// What a choice looks like, before it is saved as well as after. Each has a rule for when there is no room: then it is
// left out.

DESK_LEAST :: [2]int{180, 100} // our choice

g_desk_shown: bool // in the last picture
@(private="file")
g_sample: font.Renderer // text in the size that is chosen

screen_size :: proc "contextless" () -> [2]int {
	screen, d := ipc.g_start.screen, ipc.desktop_read(g_desktop)
	w, h := int(d.width if d.width > 0 else screen.width), int(d.height if d.height > 0 else screen.height)
	return {w, h} if w > 0 && h > 0 else {1920, 1080}
}

// The largest place in the shape of the screen in the middle of an area. Empty if that is too small.
desk_place :: proc "contextless" (area: draw.Rect) -> draw.Rect {
	screen := screen_size()
	w, h := area.w, area.w * screen.y / screen.x
	if h > area.h {
		w, h = area.h * screen.x / screen.y, area.h
	}
	if w < DESK_LEAST.x || h < DESK_LEAST.y {
		return {}
	}
	return {area.x + (area.w - w) / 2, area.y, w, h}
}

// The desktop with the wallpaper, the bar, and some windows, of which the text has its real size.
desk_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) {
	r := desk_place(area)
	if draw.is_empty(r) {
		return
	}
	g_desk_shown = true
	whole := c.surface
	defer c.surface = whole
	draw.fill(whole, draw.inset(r, -1), theme.BORDER)
	c.surface = draw.clipped(whole, r)
	if s := &g_small; s.is_ok && s.of == picture_shown() {
		picture_put(c.surface, r, draw.surface(&g_small_pixels[0], SMALL_WIDTH, SMALL_WIDTH, s.size.y))
	} else {
		draw.fill(c.surface, r, theme.SURFACE)
	}
	inside := draw.inset(r, theme.GAP_IN)
	height := c.text.height + theme.GAP_IN
	bar: draw.Rect
	if g_settings.bar_bottom {
		bar = draw.split_bottom(&inside, height)
		draw.split_bottom(&inside, theme.GAP_IN)
	} else {
		bar = draw.split_top(&inside, height)
		draw.split_top(&inside, theme.GAP_IN)
	}
	clock: ui.Phrase
	clock_add(&clock)
	pill := draw.split_right(&bar, ui.columns(c, clock.count + 2))
	draw.rounded_rect(c.surface, pill, theme.RADIUS, theme.BG)
	ui.label(c, pill, ui.phrase_text(&clock), theme.FG_HI, .Center)
	if bar.w >= ui.columns(c, 6) {
		pill = draw.split_left(&bar, ui.columns(c, 5))
		draw.rounded_rect(c.surface, pill, theme.RADIUS, theme.BG)
		ui.label(c, pill, "1 2", theme.ACCENT, .Center)
	}
	corner := draw.Rect{inside.x + inside.w - 2 * theme.PADDING - 4, inside.y + inside.h - 2 * theme.PADDING - 4, 2 * theme.PADDING, 2 * theme.PADDING}

	if section() == .Appearance { // one window, as the wallpaper is what counts
		sample := draw.inset(inside, theme.PADDING)
		sample.w = min(sample.w, max(inside.w * 2 / 5, 120))
		sample.h = min(sample.h, max(inside.h * 3 / 4, 80))
		sample_draw(c, ui.panel(c, sample, border = theme.ACCENT))
		return
	}
	// Two tiles, and a small app above them or beside them
	left := draw.split_left(&inside, (inside.w - theme.GAP_IN) / 2)
	draw.split_left(&inside, theme.GAP_IN)
	small := draw.Rect{r.x + r.w * 3 / 8, r.y + r.h * 3 / 8, r.w / 4, r.h / 3}
	if !g_settings.small_float {
		small = draw.split_bottom(&inside, (inside.h - theme.GAP_IN) / 2)
		draw.split_bottom(&inside, theme.GAP_IN)
	}
	sample_draw(c, ui.panel(c, left, border = theme.ACCENT))
	lines_draw(c, ui.panel(c, inside), picked = 1)
	keys_draw(c, ui.panel(c, small, theme.SURFACE, theme.BORDER_HI))
	if g_settings.guide.visible && section() == .Guide {
		raven_draw(c, corner)
	}
}

// Text in the size that would be chosen
@(private="file")
sample_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	kept := c.text
	size := clamp(int(kept.size) * g_settings.font_percent / max(g_saved.font_percent, 1), 8, 48)
	is_open := g_sample.size != 0 || font.text_open(&g_sample, ipc.font_map(), size)
	if is_open && size != int(kept.size) && font.text_resize(&g_sample, size) {
		c.text = &g_sample
	}
	defer c.text = kept
	area := r
	Part :: struct {
		text:  string,
		color: u32,
	}
	parts := [?]Part{{"Ragnarok", theme.FG_HI}, {"The quick brown fox", theme.FG}, {"done", theme.OK}, {"careful", theme.WARN}, {"wrong", theme.ERR}, {"0123456789", theme.MUTED_HI}}
	for part in parts {
		if area.h < c.text.height {
			break
		}
		ui.label(c, draw.split_top(&area, c.text.height), part.text, part.color)
	}
}

// A list, without words
@(private="file")
lines_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, picked := -1) {
	area := r
	@(static, rodata) widths := [?]int{60, 85, 45, 70, 55, 90, 40, 65}
	for width, i in widths {
		if area.h < 10 {
			break
		}
		row := draw.split_top(&area, 10)
		if i == picked {
			draw.rounded_rect(c.surface, row, 3, theme.SELECTED)
		}
		draw.rounded_rect(c.surface, {row.x + 3, row.y + 3, max(row.w - 6, 0) * width / 100, 4}, 2, theme.FG_HI if i == picked else theme.MUTED)
	}
}

// The keys of a calculator, more or less
@(private="file")
keys_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	area := r
	draw.rounded_rect(c.surface, draw.split_top(&area, area.h / 4), 3, theme.BG)
	w, h := area.w / 4, area.h / 3
	if w < 4 || h < 4 {
		return
	}
	for i in 0 ..< 12 {
		color := theme.ACCENT if i == 11 else theme.BORDER_HI
		draw.rounded_rect(c.surface, {area.x + i % 4 * w + 1, area.y + i / 4 * h + 2, w - 2, h - 2}, 2, color)
	}
}

// Where the guide sits. Not how it looks: only that program has the raven
@(private="file")
raven_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	draw.circle(c.surface, {r.x + r.w / 2, r.y + r.h / 2}, r.w / 2, theme.ACCENT)
	draw.circle(c.surface, {r.x + r.w / 2, r.y + r.h / 2}, r.w / 2 - 2, theme.BG)
	draw.circle(c.surface, {r.x + r.w / 3 + 1, r.y + r.h / 2 - 1}, 2, theme.FG_HI)
	if g_settings.guide.tour_done {
		return
	}
	text := "Take the tour?"
	w := ui.columns(c, len(text) + 2)
	bubble := draw.Rect{r.x - w - theme.GAP_IN, r.y - theme.GAP_OUT, w, c.text.height + theme.GAP_IN}
	draw.rounded_rect(c.surface, bubble, theme.RADIUS, theme.ACCENT)
	ui.label(c, bubble, text, theme.ON_ACCENT, .Center)
}

// -- Keys and mouse --

HELD_MS :: 2500 // our choice: more than the longest time before the first repeat

// What a key that is held types over time
repeat_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	if area.h < 3 * ui.line_height(c) || area.w < 120 {
		return
	}
	s := &g_settings
	count := 1 + (HELD_MS - s.repeat_first_ms) / max(s.repeat_next_ms, 1) + 1
	text: ui.Phrase
	ui.phrase_add(&text, "A key held for 2.5 s types ")
	ui.phrase_number(&text, u64(count))
	title_draw(c, area, ui.phrase_text(&text))
	r := draw.split_top(area, ui.line_height(c))
	r = draw.inset(r, 2)
	draw.rounded_rect(c.surface, r, 3, theme.SURFACE)
	for i in 0 ..< count {
		at := 0 if i == 0 else s.repeat_first_ms + (i - 1) * s.repeat_next_ms
		draw.fill(c.surface, {r.x + at * (r.w - 2) / HELD_MS, r.y + 2, 2, r.h - 4}, theme.ACCENT if i == 0 else theme.OK)
	}
}

// How far the pointer goes for what the mouse tells
mouse_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	if area.h < 4 * ui.line_height(c) || area.w < 120 {
		return
	}
	title_draw(c, area, "100 steps of the mouse move the pointer by")
	text: ui.Phrase
	ui.phrase_number(&text, u64(g_settings.mouse_percent))
	ui.phrase_add(&text, " pixels")
	r := ui.line_take(c, area)
	ui.label(c, draw.split_right(&r, ui.columns(c, VALUE_COLUMNS)), ui.phrase_text(&text), theme.FG_HI, .Right)
	way := min(g_settings.mouse_percent, max(r.w - 12, 0)) // pixel for pixel, as far as there is room
	middle := r.y + r.h / 2
	draw.fill(c.surface, {r.x, middle - 1, way, 2}, theme.BORDER_HI)
	draw.circle(c.surface, {r.x + way + 4, middle}, 4, theme.ACCENT)
}

// -- Capture --

SHOT_SIZE  :: [2]int{320, 180} // our choice
SHOT_BYTES :: 256 << 10 // more than one of that size takes

@(private="file")
g_shot: ^struct { // nil until the page about recording is open
	encoder: image.Jpeg_Encoder,
	decoder: image.Jpeg_Decoder,
	from:    [SHOT_SIZE.x * SHOT_SIZE.y]u32,
	to:      [SHOT_SIZE.x * SHOT_SIZE.y]u32,
	bytes:   [SHOT_BYTES]u8,
	quality: int, // that `to` was made with. 0: none
	theme:   theme.Name,
	count:   int, // of bytes. 0: it failed
}

// A small picture that went through the same encoder as those of `record`, and what the options make of this screen
capture_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	o, screen := &g_settings.capture, screen_size()
	w, h := screen.x, screen.y
	if rows := min(o.rows_most, ipc.CAPTURE_HEIGHT); h > rows { // as the window manager does it
		w, h = max((w * rows + h / 2) / h, 1), rows
	}
	if w > ipc.CAPTURE_WIDTH {
		w, h = ipc.CAPTURE_WIDTH, max((h * ipc.CAPTURE_WIDTH + w / 2) / w, 1)
	}
	if area.h < 3 * ui.line_height(c) {
		return
	}
	title_draw(c, area, "Result")
	text: ui.Phrase
	ui.phrase_number(&text, u64(w))
	ui.phrase_add(&text, " x ")
	ui.phrase_number(&text, u64(h))
	ui.phrase_add(&text, ", one every ")
	ui.phrase_number(&text, u64(1000 / max(o.fps, 1)))
	ui.phrase_add(&text, " ms")
	fact_draw(c, area, "Pictures", ui.phrase_text(&text))
	if area.w < SHOT_SIZE.x || area.h < SHOT_SIZE.y + ui.line_height(c) {
		return
	}
	if g_shot == nil {
		memory, error := ipc.memory_try(size_of(g_shot^))
		if error != .None {
			return
		}
		g_shot = (type_of(g_shot))(memory)
	}
	s := g_shot
	if s.quality != o.quality || s.theme != theme.g_name {
		s.quality, s.theme, s.count = o.quality, theme.g_name, 0
		whole := c.surface
		c.surface = draw.surface(&s.from[0], SHOT_SIZE.x, SHOT_SIZE.x, SHOT_SIZE.y)
		shot_draw(c, c.surface.clip)
		c.surface = whole
		if count, ok := image.jpeg_encode_bgra(&s.encoder, s.from[:], SHOT_SIZE.x, SHOT_SIZE.x, SHOT_SIZE.y, o.quality, s.bytes[:]); ok {
			if _, _, error := image.jpeg_decode_bgra(&s.decoder, s.bytes[:count], s.to[:], SHOT_SIZE.x); error == .None {
				s.count = count
			}
		}
	}
	if s.count == 0 {
		return
	}
	size: ui.Phrase
	ui.phrase_number(&size, u64(s.count + 512) / 1024)
	ui.phrase_add(&size, " KiB for this one")
	fact_draw(c, area, "Quality", ui.phrase_text(&size))
	r := draw.Rect{area.x, area.y + theme.GAP_IN, SHOT_SIZE.x, SHOT_SIZE.y}
	draw.blit(c.surface, r.x, r.y, draw.surface(&s.to[0], SHOT_SIZE.x, SHOT_SIZE.x, SHOT_SIZE.y), {0, 0, SHOT_SIZE.x, SHOT_SIZE.y}, theme.GAP_IN)
	if o.pointer {
		at := [2]f64{f64(r.x + r.w * 3 / 4), f64(r.y + r.h / 2)}
		for i in 0 ..< 12 { // an arrow, row by row
			draw.fill(draw.clipped(c.surface, r), {int(at.x), int(at.y) + i, i * 2 / 3 + 2, 1}, theme.FG_HI)
		}
	}
}

// What suffers first in a JPEG: small text and thin lines on many colors
@(private="file")
shot_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	for y in 0 ..< r.h {
		row := draw.blend_plain(theme.SURFACE, theme.ACCENT, u32(y * 255 / r.h))
		for x in 0 ..< r.w {
			c.surface.pixels[y * c.surface.pitch + x] = draw.blend_plain(row, theme.WARN, u32(x * 160 / r.w))
		}
	}
	area := ui.panel(c, {16, 20, r.w * 5 / 8, r.h - 40})
	for color, i in ([?]u32{theme.FG_HI, theme.OK, theme.ERR, theme.CODE_KEYWORD, theme.CODE_STRING}) {
		if area.h < c.text.height {
			break
		}
		words := [?]string{"The quick brown", "fox jumps over", "the lazy dog", "0123456789", "if x == 1 {}"}
		ui.label(c, draw.split_top(&area, c.text.height), words[i], color)
	}
	for i in 0 ..< 9 {
		draw.stroke(c.surface, {r.w * 3 / 4 - i * 4, 90 - i * 4 - 40, i * 8 + 1, i * 8 + 1}, 1, theme.FG_HI)
	}
}

// -- Browse --

page_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) {
	r := desk_place(area)
	if draw.is_empty(r) {
		return
	}
	inside := ui.panel(c, r)
	row := draw.split_top(&inside, c.text.height + theme.GAP_IN)
	draw.rounded_rect(c.surface, row, theme.RADIUS, theme.SURFACE)
	ui.label(c, draw.inset(row, 2), " example.org", theme.FG)
	draw.split_top(&inside, theme.GAP_IN)
	if g_settings.bookmarks_bar {
		row = draw.split_top(&inside, c.text.height + theme.GAP_IN)
		for name in ([3]string{"News", "Weather", "Maps"}) {
			pill := draw.split_left(&row, ui.columns(c, len(name) + 2))
			draw.rounded_rect(c.surface, pill, theme.RADIUS, theme.SURFACE)
			ui.label(c, pill, name, theme.ACCENT, .Center)
			draw.split_left(&row, theme.GAP_IN)
		}
		draw.split_top(&inside, theme.GAP_IN)
	}
	lines_draw(c, inside)
}