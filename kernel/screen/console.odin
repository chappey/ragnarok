/*
The screen: a text console over a scaled 640x480 canvas. Others print with
out_*, which also reaches COM1, and show it with con_flush.
*/
package screen

import "../base"

// 80x60 on-screen text console rendered onto the 640x480x16 logical canvas.
// Row 0 is the fixed status bar; rows 1..59 are the scrolling terminal area.

@(private)
CON_TOP_PX :: 24                                // 16px padded bar + 8px bottom margin
@(private)
CON_COLS   :: GFX_COLS                          // 80
@(private)
CON_ROWS   :: (GFX_HEIGHT - CON_TOP_PX) / 8     // 57 scrolling text rows

@(private)
Console_Cell :: struct {
	ch: u8,
	fg: u8,
	bg: u8,
}

@(private)
g_con_cells: [CON_ROWS * CON_COLS]Console_Cell
@(private)
g_con_x:     i32
@(private)
g_con_y:     i32
@(private)
g_con_fg:    u8
@(private)
g_con_bg:    u8
@(private)
g_con_input: string // where typing comes from, for the status bar

con_init :: proc "contextless" (input: string) {
	g_con_input = input
	g_con_fg = COL_LTGRAY
	g_con_bg = COL_BLACK
	con_clear()
}

con_set_color :: proc "contextless" (fg, bg: u8) {
	g_con_fg = fg & 15
	g_con_bg = bg & 15
}

@(private)
con_clear :: proc "contextless" () {
	for i := 0; i < len(g_con_cells); i += 1 {
		g_con_cells[i] = Console_Cell{' ', g_con_fg, g_con_bg}
	}
	g_con_x = 0
	g_con_y = 0
}

@(private)
con_scroll :: proc "contextless" () {
	for y := 1; y < CON_ROWS; y += 1 {
		dst := (y - 1) * CON_COLS
		src := y * CON_COLS
		for x := 0; x < CON_COLS; x += 1 {
			g_con_cells[dst + x] = g_con_cells[src + x]
		}
	}
	last := (CON_ROWS - 1) * CON_COLS
	for x := 0; x < CON_COLS; x += 1 {
		g_con_cells[last + x] = Console_Cell{' ', g_con_fg, g_con_bg}
	}
	g_con_y = CON_ROWS - 1
}

@(private)
con_putc_raw :: proc "contextless" (c: u8) {
	if c == '\r' {
		g_con_x = 0
		return
	}
	if c == '\n' {
		g_con_x = 0
		g_con_y += 1
		if g_con_y >= CON_ROWS {
			con_scroll()
		}
		return
	}
	if c == '\b' {
		if g_con_x > 0 {
			g_con_x -= 1
		}
		return
	}
	if c == '\t' {
		spaces := 4 - (g_con_x & 3)
		for i := i32(0); i < spaces; i += 1 {
			con_putc_raw(' ')
		}
		return
	}

	g_con_cells[g_con_y * CON_COLS + g_con_x] = Console_Cell{c, g_con_fg, g_con_bg}
	g_con_x += 1
	if g_con_x >= CON_COLS {
		g_con_x = 0
		g_con_y += 1
		if g_con_y >= CON_ROWS {
			con_scroll()
		}
	}
}

@(private)
con_draw_status_bar :: proc "contextless" () {
	gfx_rect(0, 0, GFX_WIDTH, 16, COL_BLUE)
	gfx_hline(0, GFX_WIDTH - 1, 16, COL_DKGRAY)
	gfx_rect(0, 17, GFX_WIDTH, CON_TOP_PX - 17, COL_BLACK)

	gfx_text(12, 4, "RAGNAROK v0.1", COL_YELLOW, COL_BLUE)

	clk_buf: [19]u8
	_ = rtc_format_utc(clk_buf[:])
	gfx_text((GFX_WIDTH - 19 * 8) / 2, 4, string(clk_buf[:]), COL_WHITE, COL_BLUE)

	gfx_text(GFX_WIDTH - 52, 4, g_con_input, COL_LTGREEN, COL_BLUE)
}

con_flush :: proc "contextless" () {
	con_draw_status_bar()
	for y := i32(0); y < CON_ROWS; y += 1 {
		py := CON_TOP_PX + y * 8
		row := y * CON_COLS
		for x := i32(0); x < CON_COLS; x += 1 {
			cell := g_con_cells[row + x]
			gfx_char(x * 8, py, cell.ch, cell.fg, cell.bg)
		}
	}
	// Draw crisp yellow block cursor
	cx := g_con_x * 8
	cy := CON_TOP_PX + g_con_y * 8
	gfx_rect(cx, cy + 6, 8, 2, COL_YELLOW)
	gfx_present()
}

// Output to the screen and COM1. The screen changes at the next con_flush.
out_putc :: proc "contextless" (c: u8) {
	if c == '\n' {
		base.serial_putc('\r')
	}
	base.serial_putc(c)
	con_putc_raw(c)
}

out_puts :: proc "contextless" (s: string) {
	base.serial_puts(s)
	for i := 0; i < len(s); i += 1 {
		con_putc_raw(s[i])
	}
}

out_put_u64 :: proc "contextless" (value: u64) {
	buf: [20]u8
	out_puts(base.format_u64(&buf, value))
}

out_put_hex :: proc "contextless" (value: u64) {
	buf: [16]u8
	out_puts("0x")
	out_puts(base.format_hex(&buf, value, 16))
}

// `digits` hexadecimal digits without a prefix.
out_put_digits :: proc "contextless" (value: u64, digits: int) {
	buf: [16]u8
	out_puts(base.format_hex(&buf, value, digits))
}
