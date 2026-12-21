package kernel

foreign {
	arch_inb      :: proc "c" (port: u16) -> u8 ---
	arch_outb     :: proc "c" (port: u16, val: u8) ---
	arch_inw      :: proc "c" (port: u16) -> u16 ---
	arch_outw     :: proc "c" (port: u16, val: u16) ---
	arch_inl      :: proc "c" (port: u16) -> u32 ---
	arch_outl     :: proc "c" (port: u16, val: u32) ---
	arch_cli               :: proc "c" () ---
	arch_sti               :: proc "c" () ---
	arch_rdtsc             :: proc "c" () -> u64 ---
	arch_read_cr2          :: proc "c" () -> u64 ---
	arch_load_gdt          :: proc "c" () ---
	arch_load_idt          :: proc "c" (idtr: rawptr) ---
	arch_int3              :: proc "c" () ---
	arch_get_isr_stub      :: proc "c" (vec: u64) -> u64 ---
	arch_get_irq0_stub     :: proc "c" () -> u64 ---
	arch_get_spurious_stub :: proc "c" () -> u64 ---
	arch_get_pit_ticks     :: proc "c" () -> u64 ---
	arch_hlt               :: proc "c" () ---
	arch_pause    :: proc "c" () ---
	arch_mfence   :: proc "c" () ---
	arch_reboot   :: proc "c" () ---
	arch_poweroff :: proc "c" () ---
}

COM1 :: u16(0x3F8)

g_serial_present: bool

serial_init :: proc "contextless" () {
	arch_outb(COM1 + 1, 0x00) // Disable interrupts
	arch_outb(COM1 + 3, 0x80) // Enable DLAB
	arch_outb(COM1 + 0, 0x01) // 115200 baud (divisor 1)
	arch_outb(COM1 + 1, 0x00)
	arch_outb(COM1 + 3, 0x03) // 8N1
	arch_outb(COM1 + 2, 0xC7) // Enable FIFO

	// Loopback probe so bare-metal machines without COM1
	// never hang waiting on LSR or read floating 0xFF garbage.
	arch_outb(COM1 + 4, 0x1E) // Set loopback mode
	arch_outb(COM1 + 0, 0xAE) // Send test byte
	if arch_inb(COM1 + 0) != 0xAE {
		g_serial_present = false
		return
	}

	arch_outb(COM1 + 4, 0x0B) // Normal operation: IRQs enabled, RTS/DSR set
	g_serial_present = true
}

serial_putc :: proc "contextless" (c: u8) {
	if !g_serial_present {
		return
	}
	for (arch_inb(COM1 + 5) & 0x20) == 0 {
		arch_pause()
	}
	arch_outb(COM1, c)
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
	return (arch_inb(COM1 + 5) & 0x01) != 0
}

serial_poll_char :: proc "contextless" () -> (u8, bool) {
	if !serial_has_data() {
		return 0, false
	}
	return arch_inb(COM1), true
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
