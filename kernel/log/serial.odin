/*
The kernel log, its output on COM1, number formatting, and register waits that log a timeout. Imports only arch.
Call serial_init once, before anything else.
*/
package log

import "kernel:arch"

@(private)
COM1 :: u16(0x3F8)

g_serial_present: bool
@(private)
g_serial_stuck:   bool // timed out once, so nothing waits for it until it is ready again

@(private)
SERIAL_US :: 100_000 // our choice: a full FIFO of 16 bytes drains in 1.4 ms, or in 17 ms at 9600 baud

@(private)
g_serial_lock := arch.Lock{rank = .Serial}

/*
Detects and configures the port, by a byte sent in loopback mode. PC16550D, 8.1 to 8.8

Interrupts stay off throughout: the firmware still runs, and one with a console on this port polls it from its timer
interrupt, which would take the test byte.
*/
// [spec:uart-16550#p15] (8.1), [spec:uart-16550#p18] (8.8)
serial_init :: proc "contextless" () {
	interrupts := arch.interrupts_off()
	defer if interrupts {
		arch.sti()
	}
	if arch.inb(COM1 + 5) == 0xFF || !serial_wait(0x40) { // no port, or the firmware's last output does not drain
		return
	}
	arch.outb(COM1 + 1, 0x00) // Disable interrupts
	arch.outb(COM1 + 3, 0x80) // Enable DLAB
	arch.outb(COM1 + 0, 0x01) // 115200 baud (divisor 1)
	arch.outb(COM1 + 1, 0x00)
	arch.outb(COM1 + 3, 0x03) // 8N1
	arch.outb(COM1 + 4, 0x1E) // Loopback
	arch.outb(COM1 + 2, 0xC7) // Enable the FIFOs, and clear them
	arch.outb(COM1 + 0, 0xAE)
	g_serial_present = serial_wait(0x01) && arch.inb(COM1 + 0) == 0xAE // loopback runs at the baud rate
	arch.outb(COM1 + 4, 0x0B) // Normal operation: DTR, RTS and OUT2
}

// Waits for a bit of the line status register. Before the TSC is calibrated the limit is an estimate, and shorter on a
// fast processor (g_tsc_khz).
@(private)
serial_wait :: proc "contextless" (status: u8) -> bool {
	end := arch.tsc_us() + SERIAL_US
	for {
		is_late := arch.tsc_us() >= end // before the read: an emulator may not run us between the two
		if arch.inb(COM1 + 5) & status != 0 {
			return true
		}
		if is_late {
			return false
		}
		arch.pause()
	}
}

// Enables the interrupt for received data, on line 4. [spec:uart-16550#p18] (8.7)
serial_interrupts_on :: proc "contextless" () {
	arch.outb(COM1 + 1, 0x01)
}

// Drops the byte if the transmitter does not get ready in time.
serial_putc :: proc "contextless" (c: u8) {
	if !g_serial_present {
		return
	}
	interrupts := arch.lock(&g_serial_lock)
	defer arch.unlock(&g_serial_lock, interrupts)
	end := arch.tsc_us() + SERIAL_US
	for {
		is_late := g_serial_stuck || arch.tsc_us() >= end
		if arch.inb(COM1 + 5) & 0x20 != 0 {
			break
		}
		if is_late {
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

// Returns the next received byte, if any.
serial_poll_char :: proc "contextless" () -> (u8, bool) {
	if !g_serial_present || arch.inb(COM1 + 5) & 0x01 == 0 {
		return 0, false
	}
	return arch.inb(COM1), true
}
