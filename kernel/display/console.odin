/*
The screen before the first program and after the last: plain text straight into the framebuffer, and
to COM1. In between it belongs to the window manager.
*/
package display

import "kernel:arch"
import "kernel:klib"

// Indexes into the palette, named as the VGA colors.
COL_BLACK  :: u8(0)
COL_RED    :: u8(4)
COL_LTCYAN :: u8(11)
COL_LTRED  :: u8(12)
COL_YELLOW :: u8(14)
COL_WHITE  :: u8(15)

@(private)
g_x, g_y: int // the cell of the next character
@(private)
g_fg, g_bg: u8

con_set_color :: proc "contextless" (fg, bg: u8) {
	g_fg, g_bg = fg, bg
}

// Goes to the top, over whatever is there.
con_reset :: proc "contextless" () {
	g_x, g_y = 0, 0
}

out_putc :: proc "contextless" (c: u8) {
	if c == '\n' {
		klib.serial_putc('\r')
	}
	klib.serial_putc(c)
	if g_screen.base == nil {
		return
	}
	cols, rows := int(g_screen.width / (GLYPH * g_scale)), int(g_screen.height / (LINE * g_scale))
	if c == '\n' || g_x == cols {
		for ; g_x < cols && g_y < rows; g_x += 1 {
			cell_draw(g_x, g_y, ' ', COL_WHITE, COL_BLACK)
		}
		g_x = 0
		g_y += 1
	}
	if c != '\n' && g_y < rows {
		cell_draw(g_x, g_y, c, g_fg, g_bg)
		g_x += 1
	}
	arch.mfence() // the framebuffer is write-combining: push out what is still buffered
}

out_puts :: proc "contextless" (s: string) {
	for i in 0 ..< len(s) {
		out_putc(s[i])
	}
}

out_put_u64 :: proc "contextless" (value: u64) {
	buf: [20]u8
	out_puts(klib.format_u64(&buf, value))
}

out_put_hex :: proc "contextless" (value: u64) {
	buf: [16]u8
	out_puts("0x")
	out_puts(klib.format_hex(&buf, value, 16))
}

// `digits` hexadecimal digits without a prefix.
out_put_digits :: proc "contextless" (value: u64, digits: int) {
	buf: [16]u8
	out_puts(klib.format_hex(&buf, value, digits))
}
