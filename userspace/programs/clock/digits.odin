package clock

import "lib:draw"
import "lib:draw/font"
import "lib:ui"
import "lib:ui/app"

/*
Digits of any size. A font.Renderer ends at 48 pixels, so these come straight from the outlines of the font of the
system. They are kept for one size.
*/
Digits :: struct {
	size:   int, // pixels for one em. 0: none yet
	wide:   int, // from one digit to the next
	high:   int, // a digit
	glyphs: [len(DIGITS)]font.Bitmap,
	pixels: [DIGITS_BYTES]u8,
}

DIGITS       :: "0123456789:."
DIGITS_BYTES :: 384 * 1024 // 12 glyphs of 256 pixels for one em, which are at most 0.6 wide and 0.75 high, fit
#assert(DIGITS_BYTES >= len(DIGITS) * (font.SIZE_MOST * 6 / 10) * (font.SIZE_MOST * 3 / 4))
SIZE_LEAST   :: 8

// The largest size at which text fits, and `more` halves of a digit after it. An hour of one digit gets the room of
// two, so that all clocks beside each other are of one size.
digits_fit :: proc "contextless" (text: string, w, h: int, more := 0) -> int {
	f := &app.g_grid.renderer.font
	wide := int(font.advance(f, font.glyph_find(f, '0'), font.SIZE_MOST)) // in 1/64 pixel
	count := halves(text) + more + (2 if len(text) > 1 && text[1] == ':' else 0)
	size := min(font.SIZE_MOST, w * 2 * 64 * font.SIZE_MOST / max(count * wide, 1), h * 4 / 3)
	return max(size, SIZE_LEAST)
}

digits_resize :: proc "contextless" (d: ^Digits, size: int) {
	if d.size == size {
		return
	}
	f, scratch := &app.g_grid.renderer.font, &app.g_grid.renderer.scratch
	d.size = size
	d.wide = int(font.advance(f, font.glyph_find(f, '0'), i32(size)) + 32) / 64
	hints := font.hints_make(f, i32(size), scratch)
	used := 0
	for character, i in DIGITS {
		glyph, _ := font.glyph_draw(f, font.glyph_find(f, character), i32(size), &hints, scratch, d.pixels[used:])
		d.glyphs[i] = glyph
		used += len(glyph.pixels)
	}
	d.high = d.glyphs[0].height
}

digits_width :: proc "contextless" (d: ^Digits, text: string) -> int {
	return halves(text) * d.wide / 2
}

// From the top left of the first digit. Returns the pixel after the text.
digits_draw :: proc "contextless" (d: ^Digits, to: draw.Surface, x, y: int, text: string, color: u32) -> int {
	at := x
	for character in transmute([]u8)text {
		glyph: ^font.Bitmap
		for known, i in transmute([]u8)string(DIGITS) {
			if known == character {
				glyph = &d.glyphs[i]
			}
		}
		if glyph == nil {
			continue
		}
		wide := d.wide
		left, top := at + glyph.left, y + d.high + glyph.top
		if character > '9' || character < '0' {
			wide /= 2
			left = at + (wide - glyph.width) / 2
			if character == ':' { // the font has it as high as small letters
				top = y + (d.high - glyph.height) / 2
			}
		}
		r := draw.intersect({left, top, glyph.width, glyph.height}, to.clip)
		for row in r.y ..< r.y + r.h {
			for &pixel, i in to.pixels[row * to.pitch + r.x:][:r.w] {
				pixel = draw.blend(pixel, color, u32(glyph.pixels[(row - top) * glyph.width + r.x - left + i]))
			}
		}
		at += wide
	}
	return at
}

// A colon and a point are half as wide as a digit.
@(private="file")
halves :: proc "contextless" (text: string) -> (count: int) {
	for character in transmute([]u8)text {
		count += 2 if character >= '0' && character <= '9' else 1
	}
	return
}

// In the middle of `r`, as large as fits, and then `end` in smaller digits or in the font of the text.
time_draw :: proc "contextless" (c: ^ui.Context, d: ^Digits, r: draw.Rect, text, end: string, color: u32, small: ^Digits = nil) {
	if r.w <= 0 || r.h <= 0 {
		return
	}
	w, h := r.w * 15 / 16, r.h * 7 / 8 // our choice: some air around it
	size, after := 0, 0
	if small != nil { // half as large
		size = digits_fit(text, w, h, (halves(end) + 1) / 2)
		digits_resize(small, max(size / 2, SIZE_LEAST))
		after = digits_width(small, end)
	} else {
		after = ui.columns(c, len(end))
		size = digits_fit(text, w - after, h)
	}
	digits_resize(d, size)
	x, y := r.x + max(r.w - digits_width(d, text) - after, 0) / 2, r.y + max(r.h - d.high, 0) / 2
	to := draw.clipped(c.surface, r)
	x = digits_draw(d, to, x, y, text, color)
	if small != nil {
		digits_draw(small, to, x, y + d.high - small.high, end, color)
	} else if end != "" {
		bottom := y + d.high - c.text.baseline // on the same line
		ui.label(c, {x, bottom, after, c.text.height}, end, color)
	}
}
