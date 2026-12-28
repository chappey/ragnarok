package guide

import "base:intrinsics"
import "lib:draw"
import "lib:draw/font"
import "lib:ipc"
import "lib:math"
import "lib:sys"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/theme"

// The picture: the raven at the bottom right, and above it what it says. The rest is clear. It is only as large as
// it has to be, as the window manager works harder where it is.

// Our choices, pixels
COLUMNS     :: 54 // of text in the tour
COLUMNS_LEAST :: 34
COLUMNS_TIPS :: 52 // so that all buttons fit
MARGIN      :: 14 // from the edge of the bubble to its text
SHADOW      :: 14
SHADOW_DARK :: 88 // of 255, right at the edge
TAIL        :: 10 // how far the tip reaches down
TAIL_WIDTH  :: 18
SOLID       :: 250 // of 255: how much the ground hides, as there may be text behind it

g_back, g_card: ipc.Buffer // the whole picture before it is shown, and only what is in the bubble
g_size: [2]int // of the picture on show
g_told: ipc.Preferences
g_told_size: [3]u32 // width, height and text size of the window manager
g_shown_us: u64

side_now :: proc "contextless" () -> int {
	return clamp(44 + 2 * ipc.window_text_size(), 72, 140)
}

raven_hit :: proc "contextless" (x, y: int) -> bool {
	side := side_now()
	return x >= g_size.x - side && y >= g_size.y - side
}

// Whether the window manager wants something else than the last time.
window_changed :: proc "contextless" () -> bool {
	w := ipc.g_window
	return g_told != ipc.window_preferences() || g_told_size != {intrinsics.volatile_load(&w.width), intrinsics.volatile_load(&w.height), intrinsics.volatile_load(&w.text_size)}
}

// Draws all of it, and returns what was clicked.
bubble_show :: proc "contextless" () -> (action: Action) {
	app.messages_read()
	w := ipc.g_window
	g_told = ipc.window_preferences()
	g_told_size = {intrinsics.volatile_load(&w.width), intrinsics.volatile_load(&w.height), intrinsics.volatile_load(&w.text_size)}
	most := [2]int{int(g_told_size[0]), int(g_told_size[1])}
	text := &app.g_grid.renderer
	font.text_resize(text, ipc.window_text_size())
	began := ipc.now_us()
	g_shown_us = began

	side := side_now()
	card: draw.Rect
	size := [2]int{side, side}
	if g_bubble != .None {
		card = {SHADOW, SHADOW, card_columns() * text.width + 2 * MARGIN, card_height(text)}
		size = {card.w + 2 * SHADOW, SHADOW + card.h + TAIL + side}
	}
	if size.x > most.x || size.y > most.y || size.x * size.y > ipc.window_pixels_most() {
		return // it is not shown now, or there is no room at all
	}
	if size != g_size { // the bottom right stays where it is, and so does the pointer
		by := size - g_size
		if g_ui.pointer.x >= 0 && g_size != {} {
			g_ui.pointer += by
			g_ui.pressed_at += by
		}
	}
	count := size.x * size.y
	ipc.buffer_fit(&g_back, count)
	to := draw.surface(g_back.pixels, size.x, size.x, size.y)
	draw.fill(to, to.clip, 0)
	if g_bubble != .None {
		ipc.buffer_fit(&g_card, count)
		inside := draw.surface(g_card.pixels, size.x, size.x, size.y)
		draw.fill(inside, card, theme.SURFACE)
		ui.begin(&g_ui, inside, text)
		action = card_draw(&g_ui, draw.inset(card, MARGIN))
		ground_draw(to, card, f64(size.x - side) + 0.36 * f64(side))
		inner := draw.inset(card, theme.RADIUS_HIGH / 2)
		for y in inner.y ..< inner.y + inner.h {
			for x in inner.x ..< inner.x + inner.w {
				if pixel := inside.pixels[y * size.x + x]; pixel & 0xFFFFFF != theme.SURFACE {
					to.pixels[y * size.x + x] = 0xFF000000 | pixel
				}
			}
		}
	}
	raven_draw(to, size.x - side, size.y - side, side, pose_now(began))
	picture_show(to, size, began)
	if g_bubble != .None {
		ui.end(&g_ui)
	} else {
		g_ui.pressed, g_ui.released, g_ui.wheel = false, false, 0
	}
	return
}

@(private = "file")
picture_show :: proc "contextless" (from: draw.Surface, size: [2]int, began: u64) {
	shown := ipc.pixels(ipc.g_window)
	new := size != g_size || ipc.g_window.drawn_width != u32(size.x)
	if new {
		ipc.window_blank()
	}
	top, end := size.y, 0
	for y in 0 ..< size.y {
		row := from.pixels[y * size.x:][:size.x]
		for pixel, x in row {
			if new || pixel != shown[y * size.x + x] {
				sys.pixels_copy(shown[y * size.x:], raw_data(row), size.x)
				top, end = min(top, y), y + 1
				break
			}
		}
	}
	if new {
		ipc.window_resized(size.x, size.y)
		g_size = size
	}
	if end > top {
		ipc.window_drawn(began, end - top)
		ipc.window_show(top, end)
	}
}

// -- The bubble --

@(private = "file")
button_height :: proc "contextless" (text: ^font.Renderer) -> int {
	return text.height + 2 * theme.GAP_IN + 2
}

@(private = "file")
card_height :: proc "contextless" (text: ^font.Renderer) -> int {
	line, lines := text.height + theme.GAP_IN, 0
	switch g_bubble {
	case .None:
	case .Welcome: lines = 1
	case .Tour:    lines = len(g_steps[0].lines)
	case .Tips:    lines = tips_count(tips_now())
	}
	return 2 * MARGIN + (1 + lines) * line + 2 * theme.GAP_OUT + theme.GAP_IN + button_height(text)
}

@(private = "file")
card_columns :: proc "contextless" () -> int {
	#partial switch g_bubble {
	case .Tour: return COLUMNS
	case .Tips:
		t := tips_now()
		longest := 0
		for tip in t.tips {
			longest = max(longest, len(tip.does))
		}
		return max(tips_keys(t) + longest, COLUMNS_TIPS)
	}
	return COLUMNS_LEAST
}

// Columns for the keys, with a gap behind them
@(private = "file")
tips_keys :: proc "contextless" (t: ^Tips) -> (widest: int) {
	for tip in t.tips {
		widest = max(widest, len(tip.keys))
	}
	return widest + 2
}

@(private = "file")
tips_count :: proc "contextless" (t: ^Tips) -> (count: int) {
	for tip in t.tips {
		count += 1 if tip.keys != "" else 0
	}
	return
}

// The shadow, the ground and the edge, with the tail at `tip`.
@(private = "file")
ground_draw :: proc "contextless" (to: draw.Surface, card: draw.Rect, tip: f64) {
	middle := draw.inset(card, theme.RADIUS_HIGH)
	for y in 0 ..< min(card.y + card.h + SHADOW, to.height) {
		down := max(middle.y - y, y - middle.y - middle.h + 1, 0)
		for x in 0 ..< to.width {
			side := max(middle.x - x, x - middle.x - middle.w + 1, 0)
			away := math.sqrt(f64(side * side + down * down)) - theme.RADIUS_HIGH
			left := SHADOW - max(away, 0)
			if away > -1 && left > 0 { // none below the ground, which it would show through
				to.pixels[y * to.pitch + x] = u32(SHADOW_DARK * left * left / (SHADOW * SHADOW)) << 24
			}
		}
	}
	// One line around both, along the middle of the pixels at the edge
	x, y := f64(card.x) + 0.5, f64(card.y) + 0.5
	right, bottom := x + f64(card.w) - 1, y + f64(card.h) - 1
	R :: f64(theme.RADIUS_HIGH)
	K :: R * 0.4477 // from the corner to where a curve that is nearly a circle is pulled to
	@(static) ops: [24]draw.Path_Op
	@(static) points: [48][2]f64
	p := draw.path_open(ops[:], points[:])
	draw.move_to(&p, x + R, y)
	draw.line_to(&p, right - R, y)
	draw.cubic_to(&p, right - K, y, right, y + K, right, y + R)
	draw.line_to(&p, right, bottom - R)
	draw.cubic_to(&p, right, bottom - K, right - K, bottom, right - R, bottom)
	draw.line_to(&p, tip + 2, bottom)
	draw.line_to(&p, tip, bottom + TAIL)
	draw.line_to(&p, tip + 2 - TAIL_WIDTH, bottom)
	draw.line_to(&p, x + R, bottom)
	draw.cubic_to(&p, x + K, bottom, x, bottom - K, x, bottom - R)
	draw.line_to(&p, x, y + R)
	draw.cubic_to(&p, x, y + K, x + K, y, x + R, y)
	draw.path_close(&p)
	layer_fill(to, &p, draw.MAT2D_ONE, theme.SURFACE, u8(max(theme.GLASS, SOLID)))
	layer_stroke(to, &p, draw.MAT2D_ONE, 1, theme.LINE)
}

@(private = "file")
card_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) -> (action: Action) {
	area := area
	buttons := draw.split_bottom(&area, button_height(c.text))
	head := ui.line_take(c, &area)
	draw.split_top(&area, theme.GAP_IN)
	switch g_bubble {
	case .None:
	case .Welcome:
		ui.label(c, head, "Welcome to Ragnarök.", theme.FG_HI)
		ui.label(c, ui.line_take(c, &area), "Want a quick tour?")
		action = .Start if pill(c, &buttons, "Start Tour", main = true) else action
		action = .Not_Now if pill(c, &buttons, "Not now") else action
	case .Tour:
		step := &g_steps[g_step]
		did := g_step in g_done
		number: ui.Phrase
		ui.phrase_number(&number, u64(g_step + 1))
		ui.phrase_add(&number, " / ")
		ui.phrase_number(&number, len(g_steps))
		at := draw.split_right(&head, ui.columns(c, 5))
		ui.label(c, at, ui.phrase_text(&number), theme.OK if did else theme.MUTED_HI, .Right)
		if did {
			check_draw(c, draw.split_right(&head, 2 * c.text.width))
		}
		ui.label(c, head, step.title, theme.FG_HI)
		for text in step.lines {
			line_draw(c, ui.line_take(c, &area), text)
		}
		action = .Try if pill(c, &buttons, "Try it", main = !did) else action
		last := g_step + 1 == len(g_steps)
		action = .Next if pill(c, &buttons, "Finish" if last else "Next", main = did) else action
		if g_step > 0 {
			action = .Back if pill(c, &buttons, "Back") else action
		}
		if !last {
			skip := draw.split_right(&buttons, pill_width(c, "Skip"))
			action = .Skip if pill(c, &skip, "Skip") else action
		}
	case .Tips:
		t := tips_now()
		ui.label(c, head, t.program, theme.FG_HI)
		for tip in t.tips[:tips_count(t)] {
			line := ui.line_take(c, &area)
			ui.label(c, draw.split_left(&line, ui.columns(c, tips_keys(t))), tip.keys, theme.ACCENT)
			ui.label(c, line, tip.does)
		}
		action = .Shortcuts if pill(c, &buttons, "Back" if g_desktop else "Shortcuts", main = true) else action
		action = .Start if pill(c, &buttons, "Replay Tour" if g_settings.guide.tour_done else "Start Tour") else action
		action = .Settings if pill(c, &buttons, "Open Settings") else action
		action = .Hide if pill(c, &buttons, "Hide") else action
	}
	return
}

// Text in which a word between two ` stands out
@(private = "file")
line_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, text: string) {
	r, from, is_key := r, 0, false
	for i in 0 ..= len(text) {
		if i == len(text) || text[i] == '`' {
			ui.label_next(c, &r, text[from:i], theme.ACCENT if is_key else theme.FG)
			from, is_key = i + 1, !is_key
		}
	}
}

@(private = "file")
pill_width :: proc "contextless" (c: ^ui.Context, text: string) -> int {
	return ui.columns(c, len(text) + 3)
}

// Takes its place off the left of `r`.
@(private = "file")
pill :: proc "contextless" (c: ^ui.Context, r: ^draw.Rect, text: string, main := false) -> bool {
	at := draw.split_left(r, pill_width(c, text))
	draw.split_left(r, theme.GAP_OUT)
	clicked := ui.button(c, at, "")
	over := draw.contains(at, c.pointer)
	radius := at.h / 2
	if main {
		draw.rounded_rect(c.surface, at, radius, draw.blend_plain(theme.ACCENT, theme.WHITE, 40) if over else theme.ACCENT)
	} else {
		draw.rounded_rect(c.surface, at, radius, theme.ACCENT if over else theme.LINE)
		draw.rounded_rect(c.surface, draw.inset(at, 1), radius - 1, theme.HOVER)
	}
	ui.label(c, at, text, theme.ON_ACCENT if main else theme.ACCENT, .Center)
	return clicked
}

@(private = "file")
check_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	path := path_new("M2 8.5L6 12.5L14 3.5")
	draw.fill(c.surface, r, 0xFF000000 | theme.SURFACE) // a layer mixes with what is not clear
	size := f64(c.text.size) * 0.8
	place := draw.mat2d_concat(draw.mat2d_scale(size / 16, size / 16), draw.mat2d_translate(f64(r.x), f64(r.y) + (f64(r.h) - size) / 2))
	layer_stroke(draw.clipped(c.surface, r), &path, place, 2.4, theme.OK)
}
