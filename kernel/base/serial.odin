/*
What every other package may use: the log, COM1, number formatting and bounded
waits. Imports only arch.
*/
package base

import "../arch"

COM1 :: u16(0x3F8)

g_serial_present: bool

// PC16550D, 8.1 to 8.8
serial_init :: proc "contextless" () {
	arch.outb(COM1 + 1, 0x00) // Disable interrupts
	arch.outb(COM1 + 3, 0x80) // Enable DLAB
	arch.outb(COM1 + 0, 0x01) // 115200 baud (divisor 1)
	arch.outb(COM1 + 1, 0x00)
	arch.outb(COM1 + 3, 0x03) // 8N1
	arch.outb(COM1 + 2, 0xC7) // Enable FIFO

	// Loopback probe so bare-metal machines without COM1
	// never hang waiting on LSR or read floating 0xFF garbage.
	arch.outb(COM1 + 4, 0x1E) // Set loopback mode
	arch.outb(COM1 + 0, 0xAE) // Send test byte
	if arch.inb(COM1 + 0) != 0xAE {
		g_serial_present = false
		return
	}

	arch.outb(COM1 + 4, 0x0B) // Normal operation: DTR, RTS and OUT2
	g_serial_present = true
}

// Raises line 4 for every byte that arrives. PC16550D, 8.7
serial_interrupts_on :: proc "contextless" () {
	arch.outb(COM1 + 1, 0x01)
}

serial_putc :: proc "contextless" (c: u8) {
	if !g_serial_present {
		return
	}
	for (arch.inb(COM1 + 5) & 0x20) == 0 {
		arch.pause()
	}
	arch.outb(COM1, c)
}

serial_puts :: proc "contextless" (s: string) {
	if !g_serial_present {
		return
	}
	for i := 0; i < len(s); i += 1 {
		if s[i] == '\n' {
			serial_putc('\r')
		}
		serial_putc(s[i])
	}
}

serial_has_data :: proc "contextless" () -> bool {
	if !g_serial_present {
		return false
	}
	return (arch.inb(COM1 + 5) & 0x01) != 0
}

serial_poll_char :: proc "contextless" () -> (u8, bool) {
	if !serial_has_data() {
		return 0, false
	}
	return arch.inb(COM1), true
}

serial_put_u64 :: proc "contextless" (value: u64) {
	buf: [20]u8
	serial_puts(format_u64(&buf, value))
}

serial_put_hex :: proc "contextless" (value: u64) {
	buf: [16]u8
	serial_puts("0x")
	serial_puts(format_hex(&buf, value, 16))
}
