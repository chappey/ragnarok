/*
The screen before the first program and after the last: plain text straight into the framebuffer. In
between it belongs to the window manager. A full one goes on at the top, as moving text up would mean
to read the framebuffer.
*/
package display

import "kernel:arch"
import "kernel:log"

// 0x00RRGGBB
COL_BLACK  :: u32(0x000B0E14)
COL_RED    :: u32(0x008F1D24)
COL_LTCYAN :: u32(0x0088C0D0)
COL_LTRED  :: u32(0x00E04F4F)
COL_YELLOW :: u32(0x00EBCB8B)
COL_WHITE  :: u32(0x00ECEFF4)

@(private)
g_x, g_y: int // the cell of the next character
@(private)
g_fg, g_bg: u32 = COL_WHITE, COL_BLACK

color_set :: proc "contextless" (fg, bg: u32) {
	g_fg, g_bg = fg, bg
}

// Goes to the top, over whatever is there.
reset :: proc "contextless" () {
	g_x, g_y = 0, 0
}

// To COM1 too
putc :: proc "contextless" (c: u8) {
	if c == '\n' {
		log.serial_putc('\r')
	}
	log.serial_putc(c)
	draw(c)
}

draw :: proc "contextless" (c: u8) {
	if g_screen.pixels == nil {
		return
	}
	cols, rows := int(g_screen.width / (GLYPH * g_scale)), int(g_screen.height / (LINE * g_scale))
	if c == '\n' || g_x == cols {
		row_clear(g_x, cols)
		g_x = 0
		g_y = (g_y + 1) % max(rows, 1)
		row_clear(0, cols) // it can have older text
	}
	if c != '\n' && g_y < rows {
		cell_draw(g_x, g_y, c, g_fg, g_bg)
		g_x += 1
	}
	arch.mfence() // the framebuffer is write-combining: push out what is still buffered
}

@(private)
row_clear :: proc "contextless" (from, cols: int) {
	for x in from ..< cols {
		cell_draw(x, g_y, ' ', COL_WHITE, COL_BLACK)
	}
}

puts :: proc "contextless" (s: string) {
	for i in 0 ..< len(s) {
		putc(s[i])
	}
}

put_u64 :: proc "contextless" (value: u64) {
	buf: [20]u8
	puts(log.format_u64(&buf, value))
}

put_hex :: proc "contextless" (value: u64) {
	puts("0x")
	put_digits(value)
}

// 16 hexadecimal digits without a prefix.
put_digits :: proc "contextless" (value: u64) {
	buf: [16]u8
	puts(log.format_hex(&buf, value))
}
