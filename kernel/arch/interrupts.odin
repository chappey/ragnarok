package arch

// AMD64 APM vol. 2, 8.9.3, below the registers that isr_common pushes
Interrupt_Frame :: struct #packed {
	rax, rbx, rcx, rdx:       u64,
	rsi, rdi, rbp:            u64,
	r8, r9, r10, r11:         u64,
	r12, r13, r14, r15:       u64,
	vector, err_code:         u64,
	rip, cs, rflags, rsp, ss: u64,
}
#assert(size_of(Interrupt_Frame) == 22 * 8)

// AMD64 APM vol. 2, 4.8.4
@(private)
IDT_Entry :: struct #packed {
	offset_lo: u16,
	selector:  u16,
	ist:       u8,
	type_attr: u8,
	offset_mid: u16,
	offset_hi: u32,
	reserved:  u32,
}
#assert(size_of(IDT_Entry) == 16)

// AMD64 APM vol. 2, 4.6.6
@(private)
IDTR :: struct #packed {
	limit: u16,
	base:  u64,
}
#assert(size_of(IDTR) == 10)

@(private)
g_idt:    [256]IDT_Entry
@(private)
g_idtr:   IDTR

@(private)
idt_set_gate :: proc "contextless" (vec: u8, handler: u64) {
	g_idt[vec] = IDT_Entry{
		offset_lo  = u16(handler & 0xFFFF),
		selector   = 0x08,
		ist        = 0,
		type_attr  = 0x8E, // Present, DPL=0, 64-bit Interrupt Gate
		offset_mid = u16((handler >> 16) & 0xFFFF),
		offset_hi  = u32((handler >> 32) & 0xFFFF_FFFF),
		reserved   = 0,
	}
}

@(private)
io_wait :: proc "contextless" () {
	outb(0x80, 0)
}

@(private)
pic_remap_and_pit_init :: proc "contextless" () {
	// ICW1: edge-triggered, cascade, ICW4 needed
	outb(0x20, 0x11); io_wait()
	outb(0xA0, 0x11); io_wait()
	// ICW2: Master offset 32 (0x20), Slave offset 40 (0x28)
	outb(0x21, 0x20); io_wait()
	outb(0xA1, 0x28); io_wait()
	// ICW3: Slave on IRQ2, Cascade identity 2
	outb(0x21, 0x04); io_wait()
	outb(0xA1, 0x02); io_wait()
	// ICW4: 8086/88 mode
	outb(0x21, 0x01); io_wait()
	outb(0xA1, 0x01); io_wait()

	// Mask all interrupts except Master IRQ0 (PIT timer)
	outb(0x21, 0xFE)
	outb(0xA1, 0xFF)

	// Program PIT Channel 0: Mode 3 square wave @ ~1000 Hz (divisor = 1193 = 0x04A9)
	outb(0x43, 0x36)
	outb(0x40, 0xA9)
	outb(0x40, 0x04)
}

interrupts_init :: proc "contextless" () {
	load_gdt()

	for i := 0; i < 32; i += 1 {
		idt_set_gate(u8(i), get_isr_stub(u64(i)))
	}
	idt_set_gate(32, get_irq0_stub())
	spurious := get_spurious_stub()
	for i := 33; i < 256; i += 1 {
		idt_set_gate(u8(i), spurious)
	}

	g_idtr = IDTR{
		limit = u16(size_of(g_idt) - 1),
		base  = u64(uintptr(&g_idt[0])),
	}
	load_idt(&g_idtr)
	pic_remap_and_pit_init()
	sti()
}
