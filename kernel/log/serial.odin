/*
What the kernel says: the log, COM1, numbers as text, and waits that say so when they take too long.
Imports only arch. Others call serial_init once, before anything else.
*/
package log

import "kernel:arch"

@(private)
COM1 :: u16(0x3F8)

g_serial_present: bool
@(private)
g_serial_stuck:   bool // it took too long, so nothing waits for it until it is ready again

@(private)
SERIAL_US :: 100_000 // our choice: the 16 bytes that the port holds leave in 1.4 ms

@(private)
g_serial_lock := arch.Lock{rank = .Serial}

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
		return
	}

	arch.outb(COM1 + 4, 0x0B) // Normal operation: DTR, RTS and OUT2
	g_serial_present = true
}

// Raises line 4 for every byte that arrives. PC16550D, 8.7
serial_interrupts_on :: proc "contextless" () {
	arch.outb(COM1 + 1, 0x01)
}

// Drops the byte if the port does not get ready in time.
serial_putc :: proc "contextless" (c: u8) {
	if !g_serial_present {
		return
	}
	interrupts := arch.lock(&g_serial_lock)
	defer arch.unlock(&g_serial_lock, interrupts)
	end := arch.tsc_us() + SERIAL_US
	for arch.inb(COM1 + 5) & 0x20 == 0 {
		if g_serial_stuck || arch.tsc_us() >= end {
			g_serial_stuck = true
			return
		}
		arch.pause()
	}
	g_serial_stuck = false
	arch.outb(COM1, c)
}

serial_puts :: proc "contextless" (s: string) {
	for i in 0 ..< len(s) {
		if s[i] == '\n' {
			serial_putc('\r')
		}
		serial_putc(s[i])
	}
}

// The next byte that has arrived, if there is one.
serial_poll_char :: proc "contextless" () -> (u8, bool) {
	if !g_serial_present || arch.inb(COM1 + 5) & 0x01 == 0 {
		return 0, false
	}
	return arch.inb(COM1), true
}
