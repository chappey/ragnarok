package arch

// What each core has for itself, and how a core that waits for its first instruction gets it.

Core :: struct #align (64) {
	self:  ^Core, // first, as core reads it through GS
	index: u32, // 0 is the core that booted
	ranks: u32, // the locks it holds, a bit for each rank. Foundations 9.3
	program_stack: u64, // of the program that makes a system call, for its first instructions
	gdt:   [7]u64,
	tss:   TSS,
}
#assert(offset_of(Core, self) == 0)
#assert(offset_of(Core, program_stack) == 16)
#assert(offset_of(Core, tss) + offset_of(TSS, rsp) == 84)

g_first_core: Core

@(private)
MSR_GS_BASE :: u32(0xC000_0101) // AMD64 APM vol. 2, 4.5.3
@(private)
MSR_KERNEL_GS_BASE :: u32(0xC000_0102) // AMD64 APM vol. 2, 6.1.3

// AMD64 APM vol. 2, 6.1.1
@(private)
MSR_STAR   :: u32(0xC000_0081)
@(private)
MSR_LSTAR  :: u32(0xC000_0082)
@(private)
MSR_SFMASK :: u32(0xC000_0084)
@(private)
SYSCALL_CLEARS :: u64(0x4_4700) // AC, NT, DF, IF and TF of RFLAGS. AMD64 APM vol. 2, 3.1.6

// Gives the core that runs this its own tables. core works from here on.
core_load :: proc "contextless" (c: ^Core) {
	c.self = c
	c.gdt = GDT
	gdtr := Table_Register{limit = size_of(c.gdt) - 1, base = u64(uintptr(&c.gdt))}
	load_gdt(&gdtr)
	idtr := Table_Register{limit = size_of(g_idt) - 1, base = u64(uintptr(&g_idt))}
	load_idt(&idtr)
	wrmsr(MSR_GS_BASE, u64(uintptr(c)))
	wrmsr(MSR_KERNEL_GS_BASE, 0) // the program's, until swapgs

	// AMD64 APM vol. 2, 6.1.1. SYSRET takes SS from 8 past its selector and CS from 16 past it.
	wrmsr(MSR_EFER, rdmsr(MSR_EFER) | EFER_SCE)
	wrmsr(MSR_STAR, 0x23 << 48 | 0x08 << 32)
	wrmsr(MSR_LSTAR, u64(uintptr(rawptr(syscall_entry))))
	wrmsr(MSR_SFMASK, SYSCALL_CLEARS)
}

// The stack on which the kernel is entered from the program that runs next on this core.
kernel_stack_set :: proc "contextless" (top: u64) {
	core().tss.rsp[0] = top
}

// What stack_exchange leaves on a stack.
@(private)
Kept :: struct #packed {
	fcw:                u16, // the FXSAVE area. AMD64 APM vol. 2, 11.4.4
	_:                  [22]u8,
	mxcsr:              u32,
	_:                  [484]u8,
	_:                  u64,
	r15, r14, r13, r12: u64,
	rsi, rdi, rbp, rbx: u64,
	next:               rawptr,
}
#assert(offset_of(Kept, mxcsr) == 24)
#assert(offset_of(Kept, r15) == 512 + 8)
#assert(size_of(Kept) % 16 == 0)

// Makes stack_exchange to the result call `entry` on the new stack that ends at `top`.
stack_prepare :: proc "contextless" (top: u64, entry: proc "c" () -> !) -> u64 {
	kept := (^Kept)(uintptr(top - size_of(Kept)))
	kept^ = {
		fcw   = 0x037F, // as after FNINIT
		mxcsr = 0x1F80, // every exception masked. AMD64 APM vol. 1, 4.2.2
		rbx   = u64(uintptr(rawptr(entry))),
		next  = rawptr(stack_begin),
	}
	return u64(uintptr(kept))
}

// The page after the start code, which reads it by these offsets.
@(private)
Start_Data :: struct #packed {
	gdt:       [4]u64, // empty, 64-bit code, data, 32-bit code
	gdt_limit: u16,
	gdt_base:  u32,
	_:         u16,
	code_32:   Far_Pointer,
	code_64:   Far_Pointer,
	cr0:       u32,
	cr3:       u32,
	cr4:       u32,
	efer:      u32,
	stack:     u64,
	core:      ^Core,
	entry:     proc "c" (c: ^Core) -> !,
}
#assert(offset_of(Start_Data, code_32) == 40)
#assert(offset_of(Start_Data, cr0) == 56)
#assert(offset_of(Start_Data, stack) == 72)

@(private)
Far_Pointer :: struct #packed {
	offset:   u32,
	selector: u16,
	_:        u16,
}

START_PAGES :: 3 // code, Start_Data, and a top page table that 32-bit code can load

// Fills in the low pages where other cores start. They take over this core's settings.
start_prepare :: proc "contextless" (pages: u64, root: ^[512]u64) {
	first := ([^]u8)(uintptr(start_code(0)))
	copy(([^]u8)(uintptr(pages))[:4096], first[:start_code(3) - start_code(0)])
	(^[512]u64)(uintptr(pages + 0x2000))^ = root^
	data := (^Start_Data)(uintptr(pages + 0x1000))
	data^ = {
		gdt       = {0, GDT[1], GDT[2], 0x00CF_9B00_0000_FFFF},
		gdt_limit = 4 * 8 - 1,
		gdt_base  = u32(pages + 0x1000),
		code_32   = {offset = u32(pages + start_code(1) - start_code(0)), selector = 0x18},
		code_64   = {offset = u32(pages + start_code(2) - start_code(0)), selector = 0x08},
		cr0       = u32(read_cr0()),
		cr3       = u32(pages + 0x2000),
		cr4       = u32(read_cr4()),
		efer      = u32(rdmsr(MSR_EFER)) &~ (1 << 10), // LMA is not ours to set
	}
}

// Starts one core at `entry`. It must have left the low pages before the next one starts.
// AMD64 APM vol. 2, 16.5; the waits are those of Intel SDM vol. 3, 11.4.4
start_core :: proc "contextless" (pages: u64, apic: u32, c: ^Core, stack: u64, entry: proc "c" (c: ^Core) -> !) {
	data := (^Start_Data)(uintptr(pages + 0x1000))
	data.stack, data.core, data.entry = stack, c, entry
	msr_fence()
	target := u64(apic) << 32
	wrmsr(APIC_COMMAND, target | IPI_INIT)
	delay(10_000)
	for _ in 0 ..< 2 { // a core that runs already ignores the second
		start_core_again(pages, apic)
		delay(200)
	}
}

// For a core that was not ready for it yet: nobody else sends it again. Intel SDM vol. 3, 13.6.1
start_core_again :: proc "contextless" (pages: u64, apic: u32) {
	wrmsr(APIC_COMMAND, u64(apic) << 32 | IPI_START | pages >> 12)
}

delay :: proc "contextless" (us: u64) {
	end := tsc_us() + us
	for tsc_us() < end {
		pause()
	}
}
