package screen

import "../arch"

// Logical TempleOS-compatible 640x480 16-color indexed canvas,
// integer-scaled through a mutable 16-entry LUT onto the physical UEFI GOP framebuffer.

GFX_WIDTH :: 640
@(private)
GFX_HEIGHT :: 480
@(private)
GFX_COLS :: GFX_WIDTH / 8 // 80 columns

// Standard TempleOS / IBM VGA 16-color palette indices
COL_BLACK :: u8(0)
COL_BLUE :: u8(1)
COL_GREEN :: u8(2)
COL_CYAN :: u8(3)
COL_RED :: u8(4)
COL_PURPLE :: u8(5)
COL_BROWN :: u8(6)
COL_LTGRAY :: u8(7)
COL_DKGRAY :: u8(8)
COL_LTBLUE :: u8(9)
COL_LTGREEN :: u8(10)
COL_LTCYAN :: u8(11)
COL_LTRED :: u8(12)
COL_LTPURPLE :: u8(13)
COL_YELLOW :: u8(14)
COL_WHITE :: u8(15)
COL_TRANSPARENT :: u8(255)

// Nordic dusk LUT
@(private)
PALETTE_NORSE :: [16]u32 {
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

@(private)
Framebuffer :: struct {
	base:   [^]u32,
	width:  u32,
	height: u32,
	pitch:  u32, // physical pixels per scanline
	scale:  u32, // integer scale factor (>= 1)
	off_x:  u32, // horizontal centering offset in physical pixels
	off_y:  u32, // vertical centering offset in physical pixels
}

g_fb: Framebuffer
@(private)
g_canvas: [GFX_WIDTH * GFX_HEIGHT]u8
@(private)
g_palette: [16]u32

gfx_init :: proc "contextless" (base: [^]u32, width, height, pitch: u32) {
	g_fb.base = base
	g_fb.width = width
	g_fb.height = height
	g_fb.pitch = pitch

	sx := width / GFX_WIDTH
	sy := height / GFX_HEIGHT
	scale := sx if sx < sy else sy
	if scale < 1 {
		scale = 1
	}
	g_fb.scale = scale

	scaled_w := GFX_WIDTH * scale
	scaled_h := GFX_HEIGHT * scale
	g_fb.off_x = (width - scaled_w) / 2 if width > scaled_w else 0
	g_fb.off_y = (height - scaled_h) / 2 if height > scaled_h else 0

	gfx_reset_palette()

	// Clear physical GOP borders to pure black once
	if g_fb.base != nil {
		for y := u32(0); y < g_fb.height; y += 1 {
			row := y * g_fb.pitch
			for x := u32(0); x < g_fb.width; x += 1 {
				g_fb.base[row + x] = 0
			}
		}
	}
	gfx_clear(COL_BLACK)
}

@(private)
gfx_reset_palette :: proc "contextless" () {
	pal := PALETTE_NORSE
	for i := 0; i < 16; i += 1 {
		g_palette[i] = pal[i]
	}
}

// Atomic blit of 640x480 indexed g_canvas -> physical GOP framebuffer via g_palette LUT
gfx_present :: proc "contextless" () {
	if g_fb.base == nil {
		return
	}
	scale := g_fb.scale
	pitch := g_fb.pitch
	ox := g_fb.off_x
	oy := g_fb.off_y

	if scale == 1 {
		max_y := u32(GFX_HEIGHT)
		if g_fb.height < max_y {max_y = g_fb.height}
		max_x := u32(GFX_WIDTH)
		if g_fb.width < max_x {max_x = g_fb.width}

		for y := u32(0); y < max_y; y += 1 {
			src_row := y * GFX_WIDTH
			dst_row := (oy + y) * pitch + ox
			for x := u32(0); x < max_x; x += 1 {
				g_fb.base[dst_row + x] = g_palette[g_canvas[src_row + x] & 15]
			}
		}
	} else if scale == 2 {
		for y := u32(0); y < GFX_HEIGHT; y += 1 {
			src_row := y * GFX_WIDTH
			dst_row0 := (oy + y * 2) * pitch + ox
			dst_row1 := dst_row0 + pitch
			for x := u32(0); x < GFX_WIDTH; x += 1 {
				c := g_palette[g_canvas[src_row + x] & 15]
				dx := x * 2
				g_fb.base[dst_row0 + dx] = c
				g_fb.base[dst_row0 + dx + 1] = c
				g_fb.base[dst_row1 + dx] = c
				g_fb.base[dst_row1 + dx + 1] = c
			}
		}
	} else {
		for y := u32(0); y < GFX_HEIGHT; y += 1 {
			src_row := y * GFX_WIDTH
			for sy := u32(0); sy < scale; sy += 1 {
				dst_row := (oy + y * scale + sy) * pitch + ox
				for x := u32(0); x < GFX_WIDTH; x += 1 {
					c := g_palette[g_canvas[src_row + x] & 15]
					dx := x * scale
					for sx := u32(0); sx < scale; sx += 1 {
						g_fb.base[dst_row + dx + sx] = c
					}
				}
			}
		}
	}
	arch.mfence() // the framebuffer is write-combining: push out what is still buffered
}

gfx_clear :: proc "contextless" (col: u8) {
	c := col & 15
	for i := 0; i < len(g_canvas); i += 1 {
		g_canvas[i] = c
	}
}

@(private)
gfx_plot :: proc "contextless" (x, y: i32, col: u8) {
	if x < 0 || x >= GFX_WIDTH || y < 0 || y >= GFX_HEIGHT {
		return
	}
	g_canvas[u32(y) * GFX_WIDTH + u32(x)] = col & 15
}

@(private)
gfx_hline :: proc "contextless" (x0, x1, y: i32, col: u8) {
	if y < 0 || y >= GFX_HEIGHT {
		return
	}
	a := x0
	b := x1
	if a > b {
		a, b = b, a
	}
	if b < 0 || a >= GFX_WIDTH {
		return
	}
	if a < 0 {a = 0}
	if b >= GFX_WIDTH {b = GFX_WIDTH - 1}
	c := col & 15
	row := u32(y) * GFX_WIDTH
	for x := a; x <= b; x += 1 {
		g_canvas[row + u32(x)] = c
	}
}

gfx_rect :: proc "contextless" (x, y, w, h: i32, col: u8) {
	if w <= 0 || h <= 0 {
		return
	}
	x0 := x
	y0 := y
	x1 := x + w - 1
	y1 := y + h - 1
	if x1 < 0 || y1 < 0 || x0 >= GFX_WIDTH || y0 >= GFX_HEIGHT {
		return
	}
	if x0 < 0 {x0 = 0}
	if y0 < 0 {y0 = 0}
	if x1 >= GFX_WIDTH {x1 = GFX_WIDTH - 1}
	if y1 >= GFX_HEIGHT {y1 = GFX_HEIGHT - 1}
	c := col & 15
	for cy := y0; cy <= y1; cy += 1 {
		row := u32(cy) * GFX_WIDTH
		for cx := x0; cx <= x1; cx += 1 {
			g_canvas[row + u32(cx)] = c
		}
	}
}

// Draw a single 8x8 ASCII glyph. Pass bg = COL_TRANSPARENT for transparent background.
@(private)
gfx_char :: proc "contextless" (x, y: i32, ch: u8, fg, bg: u8) {
	if ch < FONT_8X8_FIRST || ch > FONT_8X8_LAST {
		if bg != COL_TRANSPARENT {
			gfx_rect(x, y, 8, 8, bg)
		}
		return
	}
	glyph := g_font8x8[ch - FONT_8X8_FIRST]
	for row := i32(0); row < 8; row += 1 {
		bits := glyph[row]
		for col := i32(0); col < 8; col += 1 {
			if (bits >> u32(col)) & 1 != 0 {
				gfx_plot(x + col, y + row, fg)
			} else if bg != COL_TRANSPARENT {
				gfx_plot(x + col, y + row, bg)
			}
		}
	}
}

gfx_text :: proc "contextless" (x, y: i32, s: string, fg, bg: u8) {
	cx := x
	for i := 0; i < len(s); i += 1 {
		gfx_char(cx, y, s[i], fg, bg)
		cx += 8
	}
}
