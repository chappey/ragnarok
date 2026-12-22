package screen

import "../arch"

// The framebuffer: write-combining, so it is only ever written. A read is very slow.

@(private)
GLYPH :: 8 // the font's width and height

@(private)
Framebuffer :: struct {
	base:   [^]u32, // nil without a usable screen
	width:  u32,
	height: u32,
	pitch:  u32, // pixels from one row to the next
	scale:  u32, // screen pixels per font pixel, each way
}

@(private)
g_fb: Framebuffer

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
	if red_first {
		for &color in g_palette {
			color = color & 0x00FF00 | color >> 16 | (color & 0xFF) << 16
		}
	}
	g_fb = {base, width, height, pitch, max(height / 480, 1)}
	for y in 0 ..< int(height) {
		for x in 0 ..< int(width) {
			base[y * int(pitch) + x] = g_palette[COL_BLACK]
		}
	}
	arch.mfence()
}

// Draws the cell in column `cx` of row `cy`, which the caller keeps inside the screen.
@(private)
cell_draw :: proc "contextless" (cx, cy: int, cell: Console_Cell, cursor: bool) {
	scale := int(g_fb.scale)
	size := GLYPH * scale
	for row in 0 ..< size {
		bits: u8
		fg := g_palette[cell.fg & 15]
		bg := g_palette[cell.bg & 15]
		if cursor && row / scale >= GLYPH - 2 {
			bits, fg = 0xFF, g_palette[COL_YELLOW]
		} else if cell.ch >= FONT_8X8_FIRST && cell.ch <= FONT_8X8_LAST {
			bits = g_font8x8[cell.ch - FONT_8X8_FIRST][row / scale]
		}
		line := g_fb.base[(cy * size + row) * int(g_fb.pitch) + cx * size:]
		for col in 0 ..< GLYPH {
			color := fg if bits & (1 << u32(col)) != 0 else bg
			for i in 0 ..< scale {
				line[col * scale + i] = color
			}
		}
	}
}
