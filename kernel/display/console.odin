/*
The screen: a text console of cells. Others print with out_*, which also reaches COM1, and show it with con_flush.
*/
package display

import "kernel:arch"
import "kernel:klib"
import "kernel:memory"
import "kernel:thread"

// Indexes into the palette, named as the VGA colors.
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

@(private)
STALE :: u8(0xFF) // no wanted cell has this foreground, so the cell gets drawn

@(private)
Console_Cell :: struct {
	ch: u8,
	fg: u8,
	bg: u8,
}

// Both have room for the whole screen, and are empty if there is none we can use.
@(private)
g_wanted: []Console_Cell
@(private)
g_shown: []Console_Cell // what the framebuffer holds

@(private)
g_cols, g_rows: int
@(private)
g_x, g_y: int // where the next character goes, always inside the grid
@(private)
g_cursor: int // the cell the cursor was last drawn in
@(private)
g_fg, g_bg: u8

g_drawn: proc "contextless" (top, end: int) // told which rows of pixels are new, if somebody wants to know

// Held while the console changes or is drawn, but not in a panic: whoever has it is stopped.
@(private)
g_mutex: thread.Mutex
@(private)
g_panicking: bool

@(private, deferred_none=console_leave)
console_enter :: proc "contextless" () {
	if !g_panicking {
		thread.mutex_lock(&g_mutex)
	}
}

@(private)
console_leave :: proc "contextless" () {
	if !g_panicking {
		thread.mutex_unlock(&g_mutex)
	}
}

// After gfx_init.
con_init :: proc "contextless" () {
	con_set_color(COL_LTGRAY, COL_BLACK)
	if g_fb.base == nil {
		return
	}
	cols, rows := con_grid()
	if cols == 0 || rows == 0 {
		return
	}
	g_cols, g_rows = cols, rows
	count := cols * rows
	cells := memory.boot_push(Console_Cell, 2 * count)
	g_wanted, g_shown = cells[:count], cells[count:]
	con_clear()
}

@(private)
con_grid :: proc "contextless" () -> (cols, rows: int) {
	return int(g_fb.width / (GLYPH * g_scale)), int(g_fb.height / (LINE * g_scale))
}

// Goes on in another picture, or in this one at another size, with as many of the last rows as fit.
con_resize :: proc "contextless" (pixels: [^]u32, width, height: u32) -> bool {
	console_enter()
	was := g_fb
	g_fb = {pixels, width, height, width, false}
	cols, rows := con_grid()
	if cols == 0 || rows == 0 || cols * rows > len(g_wanted) {
		g_fb = was
		return false
	}
	for i in 0 ..< int(width) * int(height) {
		pixels[i] = gfx_color(COL_BLACK)
	}
	old := g_shown[:g_cols * g_rows]
	copy(old, g_wanted)
	for &cell in g_wanted {
		cell = {' ', g_fg, g_bg}
	}
	first := max(g_y + 1 - rows, 0) // the old row that is at the top now
	for row in 0 ..< min(rows, g_rows - first) {
		copy(g_wanted[row * cols:][:cols], old[(first + row) * g_cols:][:g_cols])
	}
	g_cols, g_rows = cols, rows
	g_x, g_y = min(g_x, cols - 1), g_y - first
	g_cursor = 0
	for &cell in g_shown {
		cell.fg = STALE
	}
	return true
}

con_set_color :: proc "contextless" (fg, bg: u8) {
	g_fg = fg & 15
	g_bg = bg & 15
}

// For the panic screen: an empty console on the whole screen, drawn anew in full, whatever
// it was doing.
con_reset :: proc "contextless" () {
	g_panicking = true
	g_fb, g_drawn, g_out = g_screen, nil, nil
	if len(g_wanted) > 0 {
		g_cols, g_rows = con_grid()
	}
	con_set_color(COL_LTGRAY, COL_BLACK)
	con_clear()
	for &cell in g_shown {
		cell.fg = STALE
	}
}

// Empties the console.
con_clear :: proc "contextless" () {
	console_enter()
	for &cell in g_wanted {
		cell = {' ', g_fg, g_bg}
	}
	g_x, g_y = 0, 0
	g_cursor = 0
}

@(private)
con_newline :: proc "contextless" () {
	g_x = 0
	g_y += 1
	if g_y < g_rows {
		return
	}
	g_y = g_rows - 1
	copy(g_wanted, g_wanted[g_cols:g_rows * g_cols])
	for &cell in g_wanted[g_y * g_cols:][:g_cols] {
		cell = {' ', g_fg, g_bg}
	}
}

@(private)
con_putc_raw :: proc "contextless" (c: u8) {
	if len(g_wanted) == 0 {
		return
	}
	switch c {
	case '\r':
		g_x = 0
	case '\n':
		con_newline()
	case '\b':
		g_x -= 1
		if g_x < 0 { // to the end of the row above, where a long line came from
			g_x = 0 if g_y == 0 else g_cols - 1
			g_y = max(g_y - 1, 0)
		}
	case '\t':
		for _ in 0 ..< 4 - (g_x & 3) {
			con_putc_raw(' ')
		}
	case:
		g_wanted[g_y * g_cols + g_x] = {c, g_fg, g_bg}
		g_x += 1
		if g_x >= g_cols {
			con_newline()
		}
	}
}

// Draws the cells that changed, and the cursor.
con_flush :: proc "contextless" () {
	console_enter()
	if len(g_wanted) == 0 {
		return
	}
	g_shown[g_cursor].fg = STALE // the cursor may have left it
	g_cursor = g_y * g_cols + g_x
	first, last := g_rows, -1
	for cell, i in g_wanted[:g_cols * g_rows] {
		if cell != g_shown[i] || i == g_cursor {
			cell_draw(i % g_cols, i / g_cols, cell, i == g_cursor)
			g_shown[i] = cell
			first, last = min(first, i / g_cols), i / g_cols
		}
	}
	arch.mfence() // the framebuffer is write-combining: push out what is still buffered
	if g_drawn != nil {
		size := LINE * int(g_scale)
		g_drawn(first * size, (last + 1) * size)
	}
}

g_out: proc "contextless" (data: []u8) // where the monitor sends output instead, for now

// Output to the screen and COM1, or to g_out. The screen changes at the next con_flush.
out_putc :: proc "contextless" (c: u8) {
	if g_out != nil {
		g_out({c})
		return
	}
	console_enter()
	if c == '\n' {
		klib.serial_putc('\r')
	}
	klib.serial_putc(c)
	con_putc_raw(c)
}

out_puts :: proc "contextless" (s: string) {
	if g_out != nil {
		g_out(transmute([]u8)s)
		return
	}
	out_direct(s)
}

// To the screen and COM1 in any case.
out_direct :: proc "contextless" (s: string) {
	console_enter()
	klib.serial_puts(s)
	for i := 0; i < len(s); i += 1 {
		con_putc_raw(s[i])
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
