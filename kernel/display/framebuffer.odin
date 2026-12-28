package display

import "kernel:arch"
import "kernel:uefi"

// The framebuffer. It is mapped write-combining, so reads are very slow, and nothing here reads it.

@(private)
GLYPH :: 8 // the font's width and height
@(private)
LINE :: 10 // the height of a cell

@(private)
g_screen: uefi.Framebuffer // zero without a usable screen
@(private)
g_scale: u32 // pixels per font pixel, each way

// Uses a mapped framebuffer. Does not clear it, as that is slow under the firmware's page tables.
init :: proc "contextless" (screen: uefi.Framebuffer) {
	g_screen = {}
	if screen.pixels == nil || screen.pitch < screen.width {
		return
	}
	g_screen = screen
	g_scale = max((screen.height + 300) / 600, 1)
}

// Clears the whole screen, including the border outside the cells.
clear :: proc "contextless" () {
	screen := g_screen
	reset()
	for y in 0 ..< int(screen.height) {
		for x in 0 ..< int(screen.width) {
			screen.pixels[y * int(screen.pitch) + x] = color_of(COL_BLACK)
		}
	}
	arch.mfence()
}

@(private)
color_of :: proc "contextless" (color: u32) -> u32 {
	return color & 0x00FF00 | color >> 16 | (color & 0xFF) << 16 if g_screen.red_first else color
}

// Draws a character in column `cx` of row `cy`, which the caller keeps inside the screen.
@(private)
cell_draw :: proc "contextless" (cx, cy: int, c: u8, foreground, background: u32) {
	scale := int(g_scale)
	fg, bg := color_of(foreground), color_of(background)
	for row in 0 ..< LINE * scale {
		bits: u8
		if row / scale < GLYPH && c >= FONT_8X8_FIRST && c <= FONT_8X8_LAST {
			bits = g_font8x8[c - FONT_8X8_FIRST][row / scale]
		}
		line := g_screen.pixels[(cy * LINE * scale + row) * int(g_screen.pitch) + cx * GLYPH * scale:]
		for x in 0 ..< GLYPH * scale {
			line[x] = fg if bits & (1 << u32(x / scale)) != 0 else bg
		}
	}
}
