package arch

// The registers that isr_common pushes, then the processor's own frame. [spec:amd64-apm#p746] (vol. 2, 8.9.3)
Interrupt_Frame :: struct #packed {
	rax, rbx, rcx, rdx:       u64,
	rsi, rdi, rbp:            u64,
	r8, r9, r10, r11:         u64,
	r12, r13, r14, r15:       u64,
	vector, err_code:         u64,
	rip, cs, rflags, rsp, ss: u64,
}
#assert(size_of(Interrupt_Frame) == 22 * 8)

// [spec:amd64-apm#p565] (vol. 2, 4.8.4)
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

// [spec:amd64-apm#p840] (vol. 2, 12.2.5)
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

// Exceptions that get a stack of their own, as the current one may be broken. [spec:amd64-apm#p749] (vol. 2, 8.9.4)
IST_VECTORS :: [?]u8{2, 8, 18} // NMI, #DF, #MC

@(private)
TSS_SELECTOR :: u16(0x18)

// [spec:amd64-apm#p561] (vol. 2, 4.8.1) to [spec:amd64-apm#p563] (vol. 2, 4.8.3)
@(private)
GDT :: [7]u64{
	0,
	0x00AF_9B00_0000_FFFF, // 0x08: 64-bit code
	0x00CF_9300_0000_FFFF, // 0x10: data
	0, 0,                  // 0x18: the TSS, filled in by interrupt_stacks_set
	0x00CF_F300_0000_FFFF, // 0x28: data of a program
	0x00AF_FB00_0000_FFFF, // 0x30: code of a program
}

// [spec:amd64-apm#p552] (vol. 2, 4.6.6)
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

// Points every vector at its stub, once for all cores. Exceptions end in the kernel's
// exception_handler, the rest in interrupt_handler.
interrupts_init :: proc "contextless" () {
	for vector in 0 ..< len(g_idt) {
		idt_set_gate(u8(vector), get_isr_stub(u64(vector)))
	}
}

// Sets this core's stack for each of IST_VECTORS. `tops` are their upper ends.
interrupt_stacks_set :: proc "contextless" (tops: [len(IST_VECTORS)]u64) {
	c := core()
	for vector, i in IST_VECTORS {
		c.tss.ist[i] = tops[i]
		g_idt[vector].ist = u8(i + 1)
	}
	c.tss.io_map = size_of(TSS) // past the end: no port is open to programs
	base := u64(uintptr(&c.tss))
	c.gdt[3] = (size_of(TSS) - 1) | (base & 0xFF_FFFF) << 16 | 0x89 << 40 | (base >> 24 & 0xFF) << 56
	c.gdt[4] = base >> 32
	load_tr(TSS_SELECTOR)
}
