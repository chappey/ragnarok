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
SERIAL_US :: 100_000 // our choice: the 16 bytes that the port holds leave in 1.4 ms, or in 17 at 9600 baud

@(private)
g_serial_lock := arch.Lock{rank = .Serial}

/*
Looks whether there is a port, by a byte that it sends to itself. PC16550D, 8.1 to 8.8

The firmware still runs, and one that has its console here reads the port at each tick of its timer, for what somebody types.
It would take that byte before we do, so no interrupt may come in between.
*/
serial_init :: proc "contextless" () {
	interrupts := arch.interrupts_off()
	defer if interrupts {
		arch.sti()
	}
	if arch.inb(COM1 + 5) == 0xFF || !serial_wait(0x40) { // nothing is there; or what the firmware wrote last has to leave
		return
	}
	arch.outb(COM1 + 1, 0x00) // Disable interrupts
	arch.outb(COM1 + 3, 0x80) // Enable DLAB
	arch.outb(COM1 + 0, 0x01) // 115200 baud (divisor 1)
	arch.outb(COM1 + 1, 0x00)
	arch.outb(COM1 + 3, 0x03) // 8N1
	arch.outb(COM1 + 4, 0x1E) // Loopback: nothing comes from outside
	arch.outb(COM1 + 2, 0xC7) // Enable the FIFOs, and clear them
	arch.outb(COM1 + 0, 0xAE)
	g_serial_present = serial_wait(0x01) && arch.inb(COM1 + 0) == 0xAE // it takes as long as any byte
	arch.outb(COM1 + 4, 0x0B) // Normal operation: DTR, RTS and OUT2
}

// Until the port has that in its status. The clock is a guess at first (g_tsc_khz), which makes this shorter on a fast
// processor.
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

// The next byte that has arrived, if there is one.
serial_poll_char :: proc "contextless" () -> (u8, bool) {
	if !g_serial_present || arch.inb(COM1 + 5) & 0x01 == 0 {
		return 0, false
	}
	return arch.inb(COM1), true
}
