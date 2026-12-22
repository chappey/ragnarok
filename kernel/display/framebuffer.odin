package display

import "kernel:arch"

// What the console draws on: the picture of its window, or the framebuffer itself without a desktop and
// in a panic. That is write-combining, so it is only ever written. A read is very slow.

@(private)
GLYPH :: 8 // the font's width and height
@(private)
LINE :: 10 // the height of a cell

@(private)
Picture :: struct {
	base:      [^]u32, // nil without a usable screen
	width:     u32,
	height:    u32,
	pitch:     u32, // pixels from one row to the next
	red_first: bool,
}

@(private)
g_screen: Picture
@(private)
g_fb: Picture // the one in use
@(private)
g_scale: u32 // pixels per font pixel, each way

// Nordic dusk, in the order of the VGA 16 colors.
@(private)
g_palette := [16]u32{
	0x000B0E14, // 0  deep night
	0x001B2B4B, // 1  fjord blue
	0x002B5B3E, // 2  pine green
	0x002F6F7E, // 3  glacial cyan
	0x008F1D24, // 4  blood red
	0x00582A5E, // 5  twilight purple
	0x009C5221, // 6  ember bronze
	0x009FA8B8, // 7  ash gray
	0x003B4252, // 8  slate
	0x005E81AC, // 9  frost blue
	0x0076B87A, // 10 serpent green
	0x0088C0D0, // 11 ice cyan
	0x00E04F4F, // 12 flame red
	0x00B48EAD, // 13 aurora violet
	0x00EBCB8B, // 14 solar gold
	0x00ECEFF4, // 15 snow white
}

// Takes the mapped framebuffer and clears all of it, also the border no cell covers.
gfx_init :: proc "contextless" (base: [^]u32, width, height, pitch: u32, red_first: bool) {
	if base == nil || pitch < width {
		return
	}
	g_screen = {base, width, height, pitch, red_first}
	g_fb = g_screen
	g_scale = max((height + 300) / 600, 1)
	for y in 0 ..< int(height) {
		for x in 0 ..< int(width) {
			base[y * int(pitch) + x] = gfx_color(COL_BLACK)
		}
	}
	arch.mfence()
}

@(private)
gfx_color :: proc "contextless" (index: u8) -> u32 {
	color := g_palette[index & 15]
	return color & 0x00FF00 | color >> 16 | (color & 0xFF) << 16 if g_fb.red_first else color
}

// Draws the cell in column `cx` of row `cy`, which the caller keeps inside the screen.
@(private)
cell_draw :: proc "contextless" (cx, cy: int, cell: Console_Cell, cursor: bool) {
	scale := int(g_scale)
	for row in 0 ..< LINE * scale {
		bits: u8
		fg := gfx_color(cell.fg)
		bg := gfx_color(cell.bg)
		if cursor && row / scale >= LINE - 2 {
			bits, fg = 0xFF, gfx_color(COL_YELLOW)
		} else if row / scale < GLYPH && cell.ch >= FONT_8X8_FIRST && cell.ch <= FONT_8X8_LAST {
			bits = g_font8x8[cell.ch - FONT_8X8_FIRST][row / scale]
		}
		line := g_fb.base[(cy * LINE * scale + row) * int(g_fb.pitch) + cx * GLYPH * scale:]
		for col in 0 ..< GLYPH {
			color := fg if bits & (1 << u32(col)) != 0 else bg
			for i in 0 ..< scale {
				line[col * scale + i] = color
			}
		}
	}
}
