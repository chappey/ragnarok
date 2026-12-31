package wm

import "base:intrinsics"
import "lib:draw"
import "lib:ipc"
import "lib:ui"
import "lib:ui/theme"

/*
How bright the screen is: every pixel is made darker on its way there, so it works with any screen, but the light behind
it stays as it is. Pictures of the screen do not know of it. [doc:services/05-wm#5] (5.28)
*/

// Our choices
BRIGHTNESS_LEAST   :: 20 // percent, at which everything can still be read
BRIGHTNESS_STEP    :: 10
BRIGHTNESS_US      :: u64(1_500_000) // so long it is said
BRIGHTNESS_COLUMNS :: 30

Brightness :: struct {
	percent:  int,
	until_us: u64, // it is said until then; 0: it is not
	rect:     Rect,
	buffer:   ipc.Buffer,
}

g_brightness := Brightness{percent = 100}

brightness_step :: proc "contextless" (by: int) {
	b := &g_brightness
	percent := clamp(b.percent + by * BRIGHTNESS_STEP, BRIGHTNESS_LEAST, 100)
	if percent != b.percent {
		b.percent = percent
		dirty_add(g_screen)
		pointer_dim()
	}
	b.until_us = ipc.now_us() + BRIGHTNESS_US
	brightness_paint()
}

brightness_look :: proc "contextless" (now: u64) {
	if b := &g_brightness; b.until_us != 0 && now >= b.until_us {
		b.until_us = 0
		card_dirty(b.rect)
	}
}

// For another size of the screen or of the text, or other colors.
brightness_fit :: proc "contextless" () {
	if g_brightness.until_us != 0 {
		brightness_paint()
	}
}

// Leaves the highest byte alone, where the pointer has how much it covers.
brightness_dim :: proc "contextless" (pixels: []u32) {
	if g_brightness.percent == 100 {
		return
	}
	keep := u32(g_brightness.percent * 256 / 100)
	// Four at a time, with 16 bits for each channel, which its product fits into as `keep` is below 256. The compiler
	// would take 32 bits, which SSE2 only multiplies in two steps.
	Four   :: #simd[4]u32
	Halves :: #simd[8]u16
	whole := len(pixels) &~ 3
	for i := 0; i < whole; i += 4 {
		at := (^Four)(&pixels[i])
		four := intrinsics.unaligned_load(at)
		red_blue := intrinsics.simd_shr(transmute(Halves)(four & Four(0xFF00FF)) * Halves(u16(keep)), Halves(8))
		green := intrinsics.simd_shr(transmute(Halves)four, Halves(8)) * Halves(u16(keep))
		intrinsics.unaligned_store(at, four & Four(0xFF000000) | transmute(Four)red_blue | transmute(Four)green & Four(0x00FF00))
	}
	for &pixel in pixels[whole:] {
		red_blue, green := (pixel & 0xFF00FF) * keep >> 8, (pixel & 0x00FF00) * keep >> 8
		pixel = pixel & 0xFF000000 | red_blue & 0xFF00FF | green & 0x00FF00
	}
}

brightness_covers :: proc "contextless" (r: Rect) -> bool {
	return g_brightness.until_us != 0 && !draw.is_empty(draw.intersect(draw.inset(g_brightness.rect, -SHADOW), r))
}

brightness_draw :: proc "contextless" (to: draw.Surface) {
	b := &g_brightness
	if b.until_us == 0 {
		return
	}
	r := b.rect
	shadow_draw(to, r)
	draw.blit(to, r.x, r.y, draw.surface(b.buffer.pixels, r.w, r.w, r.h), {0, 0, r.w, r.h}, theme.RADIUS_HIGH)
}

// A sun, a bar and a number, low in the middle of the monitor with the keys.
@(private = "file")
brightness_paint :: proc "contextless" () {
	b, on := &g_brightness, monitor_rect()
	pad := 2 * theme.PADDING
	w, h := min(BRIGHTNESS_COLUMNS * g_text.width + 2 * pad, on.w), g_text.height + 2 * pad
	card_dirty(b.rect)
	b.rect = {on.x + (on.w - w) / 2, on.y + on.h - on.h / 8 - h, w, h}
	card_dirty(b.rect)
	if !ipc.buffer_try(&b.buffer, w * h) { // the screen is as bright all the same
		b.rect = {}
		return
	}

	@(static) c: ui.Context
	ui.begin(&c, draw.surface(b.buffer.pixels, w, w, h), &g_text)
	card_draw(c.surface, c.surface.clip)
	area := draw.inset({0, 0, w, h}, pad)
	size := icon_size()
	at := draw.split_left(&area, size + g_text.width)
	icon_draw(c.surface, .Sun, at.x, at.y + (at.h - size) / 2, size, theme.FG_HI, filled = true)
	icon_draw(c.surface, .Rays, at.x, at.y + (at.h - size) / 2, size, theme.FG_HI)
	text: ui.Phrase
	ui.phrase_number(&text, u64(b.percent))
	ui.phrase_add(&text, "%")
	ui.label(&c, draw.split_right(&area, ui.columns(&c, 5)), ui.phrase_text(&text), theme.FG_HI, .Right)
	THICK :: 6
	bar := Rect{area.x, area.y + (area.h - THICK) / 2, area.w, THICK}
	draw.rounded_rect(c.surface, bar, THICK / 2, theme.LINE)
	bar.w = bar.w * b.percent / 100
	draw.rounded_rect(c.surface, bar, THICK / 2, theme.ACCENT)
	ui.end(&c)
}
