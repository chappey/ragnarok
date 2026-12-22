/*
The screen: a text console of cells on the framebuffer, under a status bar. It owns
both. Others print with out_*, which also reaches COM1, and show it with con_flush.
*/
package screen

import "../arch"
import "../base"
import "../memory"
import "../thread"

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
CON_TOP :: 2 // the status bar and a blank row
@(private)
STALE :: u8(0xFF) // no wanted cell has this foreground, so the cell gets drawn

@(private)
Console_Cell :: struct {
	ch: u8,
	fg: u8,
	bg: u8,
}

// Both hold g_cols * g_rows cells, and are empty without a usable screen.
@(private)
g_wanted: []Console_Cell
@(private)
g_shown: []Console_Cell // what the framebuffer holds

@(private)
g_cols, g_rows: int
@(private)
g_top: int // the first row that scrolls
@(private)
g_x, g_y: int // where the next character goes, always inside the grid
@(private)
g_cursor: int // the cell the cursor was last drawn in
@(private)
g_fg, g_bg: u8
@(private)
g_input: string // where typing comes from, for the status bar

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
con_init :: proc "contextless" (input: string) {
	g_input = input
	g_top = CON_TOP
	con_set_color(COL_LTGRAY, COL_BLACK)
	if g_fb.base == nil {
		return
	}
	size := GLYPH * int(g_fb.scale)
	cols, rows := int(g_fb.width) / size, int(g_fb.height) / size
	if cols == 0 || rows <= CON_TOP {
		return
	}
	g_cols, g_rows = cols, rows
	count := cols * rows
	cells := memory.boot_push(Console_Cell, 2 * count)
	g_wanted, g_shown = cells[:count], cells[count:]
	clock_init()
	con_clear()
	thread.start("clock", clock_run)
}

con_set_color :: proc "contextless" (fg, bg: u8) {
	g_fg = fg & 15
	g_bg = bg & 15
}

// For the panic screen: an empty console without a status bar, drawn anew in full,
// whatever it was doing.
con_reset :: proc "contextless" () {
	g_panicking = true
	g_top = 0
	con_set_color(COL_LTGRAY, COL_BLACK)
	con_clear()
	for &cell in g_shown {
		cell.fg = STALE
	}
}

// Empties the console below the status bar.
con_clear :: proc "contextless" () {
	console_enter()
	for &cell in g_wanted {
		cell = {' ', g_fg, g_bg}
	}
	g_x, g_y = 0, g_top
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
	copy(g_wanted[g_top * g_cols:], g_wanted[(g_top + 1) * g_cols:])
	for &cell in g_wanted[g_y * g_cols:] {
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
		g_x = max(g_x - 1, 0)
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

// Writes into the top row, cut off at the screen's edges.
@(private)
con_status_put :: proc "contextless" (x: int, s: string, fg: u8) {
	for i in 0 ..< len(s) {
		if x + i >= 0 && x + i < g_cols {
			g_wanted[x + i] = {s[i], fg, COL_BLUE}
		}
	}
}

@(private)
con_status_update :: proc "contextless" () {
	for &cell in g_wanted[:g_cols] {
		cell = {' ', COL_WHITE, COL_BLUE}
	}
	clock: [19]u8
	clock_format(&clock)
	con_status_put(1, "RAGNAROK v0.1", COL_YELLOW)
	con_status_put((g_cols - len(clock)) / 2, string(clock[:]), COL_WHITE)
	con_status_put(g_cols - 1 - len(g_input), g_input, COL_LTGREEN)
}

// Draws the cells that changed, and the cursor.
con_flush :: proc "contextless" () {
	console_enter()
	if len(g_wanted) == 0 {
		return
	}
	if g_top > 0 {
		con_status_update()
	}
	g_shown[g_cursor].fg = STALE // the cursor may have left it
	g_cursor = g_y * g_cols + g_x
	for cell, i in g_wanted {
		if cell != g_shown[i] || i == g_cursor {
			cell_draw(i % g_cols, i / g_cols, cell, i == g_cursor)
			g_shown[i] = cell
		}
	}
	arch.mfence() // the framebuffer is write-combining: push out what is still buffered
}

// Output to the screen and COM1. The screen changes at the next con_flush.
out_putc :: proc "contextless" (c: u8) {
	console_enter()
	if c == '\n' {
		base.serial_putc('\r')
	}
	base.serial_putc(c)
	con_putc_raw(c)
}

out_puts :: proc "contextless" (s: string) {
	console_enter()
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
