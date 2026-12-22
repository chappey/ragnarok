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

// AMD64 APM vol. 2, 12.2.5
@(private)
TSS :: struct #packed {
	reserved_0: u32,
	rsp:        [3]u64,
	reserved_1: u64,
	ist:        [7]u64,
	reserved_2: u64,
	reserved_3: u16,
	io_map:     u16,
}
#assert(size_of(TSS) == 104)

// Faults that get a known good stack, as the current one may be what broke. AMD64 APM vol. 2, 8.9.4
IST_VECTORS :: [?]u8{2, 8, 18} // NMI, #DF, #MC

@(private)
TSS_SELECTOR :: u16(0x18)

// AMD64 APM vol. 2, 4.8.1 to 4.8.3
@(private)
g_gdt := [5]u64{
	0,
	0x00AF_9A00_0000_FFFF, // 0x08: 64-bit code
	0x00CF_9200_0000_FFFF, // 0x10: data
	0, 0,                  // 0x18: the TSS, filled in by interrupt_stacks_set
}

@(private)
g_tss: TSS

// AMD64 APM vol. 2, 4.6.6
@(private)
Table_Register :: struct #packed {
	limit: u16,
	base:  u64,
}
#assert(size_of(Table_Register) == 10)

@(private)
g_idt: [256]IDT_Entry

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
	gdtr := Table_Register{limit = size_of(g_gdt) - 1, base = u64(uintptr(&g_gdt))}
	load_gdt(&gdtr)

	for i := 0; i < 32; i += 1 {
		idt_set_gate(u8(i), get_isr_stub(u64(i)))
	}
	idt_set_gate(32, get_irq0_stub())
	spurious := get_spurious_stub()
	for i := 33; i < 256; i += 1 {
		idt_set_gate(u8(i), spurious)
	}

	idtr := Table_Register{limit = size_of(g_idt) - 1, base = u64(uintptr(&g_idt))}
	load_idt(&idtr)
	pic_remap_and_pit_init()
	sti()
}

// Gives each of IST_VECTORS a stack of its own, by the address it starts down from.
interrupt_stacks_set :: proc "contextless" (tops: [len(IST_VECTORS)]u64) {
	for vector, i in IST_VECTORS {
		g_tss.ist[i] = tops[i]
		g_idt[vector].ist = u8(i + 1)
	}
	g_tss.io_map = size_of(TSS) // past the end: no port is open to programs
	base := u64(uintptr(&g_tss))
	g_gdt[3] = (size_of(TSS) - 1) | (base & 0xFF_FFFF) << 16 | 0x89 << 40 | (base >> 24 & 0xFF) << 56
	g_gdt[4] = base >> 32
	load_tr(TSS_SELECTOR)
}
