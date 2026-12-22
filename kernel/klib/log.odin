package klib

import "kernel:arch"

// The kernel log: written to COM1 and kept in a ring that overwrites its oldest bytes.

@(private) LOG_CAP :: u64(16384)

@(private) g_log_buf:   [LOG_CAP]u8
@(private) g_log_head:  u64
@(private) g_log_count: u64

// Held from log_prefix to the end of the line, so that lines of two cores do not mix.
@(private) g_log_lock := Lock{rank = .Log}
@(private) g_log_interrupts: bool

log_putc :: proc "contextless" (c: u8) {
	if c == '\n' {
		serial_putc('\r')
	}
	serial_putc(c)

	g_log_buf[g_log_head] = c
	g_log_head = (g_log_head + 1) % LOG_CAP
	if g_log_count < LOG_CAP {
		g_log_count += 1
	}
	if c == '\n' {
		unlock(&g_log_lock, g_log_interrupts)
	}
}

log_puts :: proc "contextless" (s: string) {
	for i := 0; i < len(s); i += 1 {
		log_putc(s[i])
	}
}

// Starts a line. Everything up to the next newline belongs to it.
log_prefix :: proc "contextless" (level: string) {
	interrupts := lock(&g_log_lock)
	g_log_interrupts = interrupts
	ms := arch.tsc_ms() if arch.g_tsc_khz > 0 else u64(0)
	sec := ms / 1000
	rem := ms % 1000

	log_putc('[')
	if sec < 10 {
		log_puts("  ")
	} else if sec < 100 {
		log_putc(' ')
	}
	log_put_u64(sec)
	log_putc('.')
	log_putc(u8('0' + (rem / 100) % 10))
	log_putc(u8('0' + (rem / 10) % 10))
	log_putc(u8('0' + rem % 10))
	log_puts("] [")
	log_puts(level)
	log_puts("] ")
}

log_line :: proc "contextless" (level, msg: string) {
	log_prefix(level)
	log_puts(msg)
	log_putc('\n')
}

// Passes every byte kept to `put`, oldest first. Lines that arrive meanwhile may garble it.
log_read :: proc "contextless" (put: proc "contextless" (c: u8)) {
	start := g_log_head if g_log_count == LOG_CAP else 0
	for i in 0 ..< g_log_count {
		put(g_log_buf[(start + i) % LOG_CAP])
	}
}

log_put_u64 :: proc "contextless" (value: u64) {
	buf: [20]u8
	log_puts(format_u64(&buf, value))
}

log_put_hex :: proc "contextless" (value: u64) {
	buf: [16]u8
	log_puts("0x")
	log_puts(format_hex(&buf, value, 16))
}
