package paint

import "lib:draw"
import "lib:draw/font"
import "lib:ipc"
import "lib:text/utf8"
import "lib:ui"

// Text that is being typed on the canvas. It is one change, painted anew for each key.

GLYPH_BYTES     :: 512 * 640 // for the largest characters. One that is still larger is left out
TEXT_SIZE_LEAST :: 6 // pixels for one em

g_text: ui.Field // a '\n' in it begins another line
g_text_at: [2]int // the top left on the canvas
g_text_size := 32
g_text_font: ipc.Font_Name = .Sans
g_fonts: [2]struct {
	font:    font.Font,
	is_open: bool,
}
g_font_scratch: font.Scratch
g_glyph: [GLYPH_BYTES]u8

// The font in use. Nil if the system does not have it.
font_get :: proc "contextless" () -> ^font.Font {
	f := &g_fonts[1 if g_text_font == .Mono else 0]
	if !f.is_open {
		file := ipc.font_request(g_text_font)
		if file == nil {
			return nil
		}
		f.font, f.is_open = font.open(file)
	}
	return &f.font if f.is_open else nil
}

// Paints the text into the change that is open, instead of any that it had in there before.
text_show :: proc "contextless" () {
	change_restart()
	mask_clear()
	f := font_get()
	if f == nil {
		return
	}
	size := i32(g_text_size)
	m := font.metrics(f, size)
	pen, baseline := 0, g_text_at.y + int(m.ascent + 63) / 64 // the pen in 1/64 pixel
	bytes := g_text.bytes[:g_text.count]
	for len(bytes) > 0 {
		c, count := utf8.decode_rune(bytes)
		bytes = bytes[max(count, 1):]
		if c == '\n' {
			pen = 0
			baseline += int(m.ascent + m.descent + m.line_gap + 63) / 64
			continue
		}
		glyph := font.glyph_find(f, c)
		if bitmap, ok := font.glyph_draw(f, glyph, size, nil, &g_font_scratch, g_glyph[:]); ok {
			glyph_put(bitmap, {g_text_at.x + (pen + 32) / 64 + bitmap.left, baseline + bitmap.top})
		}
		pen += int(font.advance(f, glyph, size))
	}
	mask_paint(.Color, g_color)
}

@(private)
glyph_put :: proc "contextless" (b: font.Bitmap, at: [2]int) {
	r := draw.intersect({at.x, at.y, b.width, b.height}, paint_clip())
	if draw.is_empty(r) {
		return
	}
	mask_touch(r)
	for y in r.y ..< r.y + r.h {
		from := b.pixels[(y - at.y) * b.width + r.x - at.x:]
		for &cover, i in g_mask[y * g_width + r.x:][:r.w] {
			level := from[i] if g_smooth else 255 if from[i] >= 128 else 0
			cover = max(cover, level)
		}
	}
}
