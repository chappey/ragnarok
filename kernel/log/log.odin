package log

import "kernel:arch"

// The kernel log: written to COM1 and kept in a ring that overwrites its oldest bytes.

@(private) LOG_CAP :: u64(16384)

@(private) g_log_buf:   [LOG_CAP]u8
@(private) g_log_count: u64 // of all bytes ever. A byte is at its count modulo LOG_CAP

// Held from prefix to the end of the line, so that lines of two cores do not mix.
@(private) g_log_lock := arch.Lock{rank = .Log}
@(private) g_log_interrupts: bool

putc :: proc "contextless" (c: u8) {
	if c == '\n' {
		serial_putc('\r')
	}
	serial_putc(c)

	g_log_buf[g_log_count % LOG_CAP] = c
	g_log_count += 1
	if c == '\n' {
		arch.unlock(&g_log_lock, g_log_interrupts)
	}
}

puts :: proc "contextless" (s: string) {
	for i in 0 ..< len(s) {
		putc(s[i])
	}
}

// Starts a line. Everything up to the next newline belongs to it.
prefix :: proc "contextless" (level: string) {
	interrupts := arch.lock(&g_log_lock)
	g_log_interrupts = interrupts
	ms := arch.tsc_ms()
	sec := ms / 1000
	rem := ms % 1000

	putc('[')
	if sec < 10 {
		puts("  ")
	} else if sec < 100 {
		putc(' ')
	}
	put_u64(sec)
	putc('.')
	putc(u8('0' + (rem / 100) % 10))
	putc(u8('0' + (rem / 10) % 10))
	putc(u8('0' + rem % 10))
	puts("] [")
	puts(level)
	puts("] ")
}

line :: proc "contextless" (level, msg: string) {
	prefix(level)
	puts(msg)
	putc('\n')
}

// Copies the newest bytes that fit, oldest first. Lines that arrive meanwhile may garble it.
read :: proc "contextless" (into: []u8) -> (count: int) {
	end := g_log_count
	count = int(min(end, LOG_CAP, u64(len(into))))
	for &c, i in into[:count] {
		c = g_log_buf[(end - u64(count - i)) % LOG_CAP]
	}
	return
}

put_u64 :: proc "contextless" (value: u64) {
	buf: [20]u8
	puts(format_u64(&buf, value))
}

put_hex :: proc "contextless" (value: u64) {
	buf: [16]u8
	puts("0x")
	puts(format_hex(&buf, value))
}
