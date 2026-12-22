package log

import "kernel:arch"

// The kernel log: written to COM1 and kept in a ring that overwrites its oldest bytes.

@(private)
LOG_CAP :: u64(16384)

@(private)
g_log_buf: [LOG_CAP]u8
@(private)
g_log_count: u64 // of all bytes ever. A byte is at its count modulo LOG_CAP
@(private)
g_log_lock := arch.Lock{rank = .Log}

Hex :: distinct u64

Part :: union {
	string,
	u64,
	Hex, // with all its digits
}

// Adds a line, made of parts. It holds the lock for all of it, so that lines of two cores do not mix.
line :: proc "contextless" (level: string, parts: ..Part) {
	interrupts := arch.lock(&g_log_lock)
	defer arch.unlock(&g_log_lock, interrupts)
	ms := arch.tsc_ms()
	seconds := ms / 1000
	putc('[')
	if seconds < 10 {
		puts("  ")
	} else if seconds < 100 {
		putc(' ')
	}
	put_u64(seconds)
	putc('.')
	putc(u8('0' + ms / 100 % 10))
	putc(u8('0' + ms / 10 % 10))
	putc(u8('0' + ms % 10))
	puts("] [")
	puts(level)
	puts("] ")
	for part in parts {
		switch p in part {
		case string: puts(p)
		case u64:    put_u64(p)
		case Hex:
			buf: [16]u8
			puts("0x")
			puts(format_hex(&buf, u64(p)))
		}
	}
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

// Everything below needs g_log_lock.

@(private)
putc :: proc "contextless" (c: u8) {
	if c == '\n' {
		serial_putc('\r')
	}
	serial_putc(c)
	g_log_buf[g_log_count % LOG_CAP] = c
	g_log_count += 1
}

@(private)
puts :: proc "contextless" (s: string) {
	for i in 0 ..< len(s) {
		putc(s[i])
	}
}

@(private)
put_u64 :: proc "contextless" (value: u64) {
	buf: [20]u8
	puts(format_u64(&buf, value))
}
