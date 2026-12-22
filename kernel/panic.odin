package kernel

import "arch"
import "base"
import "screen"

// The exception handler: a breakpoint resumes, anything else ends in the panic screen.

g_image_base: u64
g_image_size: u64

// AMD64 APM vol. 2, 8.2
g_exc_names := [32]string{
	"#DE Divide Error",
	"#DB Debug",
	"NMI Interrupt",
	"#BP Breakpoint",
	"#OF Overflow",
	"#BR BOUND Range Exceeded",
	"#UD Invalid Opcode",
	"#NM Device Not Available",
	"#DF Double Fault",
	"Coprocessor Segment Overrun",
	"#TS Invalid TSS",
	"#NP Segment Not Present",
	"#SS Stack-Segment Fault",
	"#GP General Protection",
	"#PF Page Fault",
	"Reserved",
	"#MF x87 FPU Error",
	"#AC Alignment Check",
	"#MC Machine Check",
	"#XM SIMD Floating-Point",
	"#VE Virtualization",
	"#CP Control Protection",
	"Reserved", "Reserved", "Reserved", "Reserved", "Reserved", "Reserved",
	"#HV Hypervisor Injection",
	"#VC VMM Communication",
	"#SX Security Exception",
	"Reserved",
}

panic_reg_row :: proc "contextless" (y: i32, lbl1: string, v1: u64, lbl2: string, v2: u64) {
	b1, b2: [16]u8
	s1 := base.format_hex(&b1, v1, 16)
	s2 := base.format_hex(&b2, v2, 16)

	base.serial_puts("  ")
	base.serial_puts(lbl1)
	base.serial_puts("=")
	base.serial_puts(s1)
	base.serial_puts("  ")
	base.serial_puts(lbl2)
	base.serial_puts("=")
	base.serial_puts(s2)
	base.serial_puts("\n")

	if screen.g_fb.base != nil {
		screen.gfx_text(16, y, lbl1, screen.COL_LTCYAN, screen.COL_BLACK)
		screen.gfx_text(64, y, s1, screen.COL_WHITE, screen.COL_BLACK)
		screen.gfx_text(256, y, lbl2, screen.COL_LTCYAN, screen.COL_BLACK)
		screen.gfx_text(304, y, s2, screen.COL_WHITE, screen.COL_BLACK)
	}
}

@(export, link_name="exception_handler")
exception_handler :: proc "c" (f: ^arch.Interrupt_Frame) {
	if f.vector == 3 { // #BP resumes, for a debugger trap
		base.log_prefix("WARN")
		base.log_puts("#BP breakpoint hit at RIP=")
		base.log_put_hex(f.rip)
		base.log_putc('\n')
		return
	}

	arch.cli()
	cr2 := arch.read_cr2()
	name := g_exc_names[f.vector] if f.vector < 32 else "Unknown Exception"
	rel_rip := f.rip - g_image_base if (g_image_base != 0 && f.rip >= g_image_base) else f.rip

	base.serial_puts("\n!!! RAGNAROK KERNEL PANIC !!!\n")
	base.serial_puts("Exception: ")
	base.serial_puts(name)
	base.serial_puts("  vec=")
	base.serial_put_u64(f.vector)
	base.serial_puts("  err=")
	base.serial_put_hex(f.err_code)
	base.serial_puts("\n")

	if screen.g_fb.base != nil {
		screen.gfx_clear(screen.COL_BLACK)
		screen.gfx_rect(0, 0, screen.GFX_WIDTH, 20, screen.COL_RED)
		screen.gfx_text(16, 6, "=== RAGNAROK KERNEL PANIC ===", screen.COL_WHITE, screen.COL_RED)
		screen.gfx_text(16, 32, name, screen.COL_YELLOW, screen.COL_BLACK)
	}

	panic_reg_row(56,  "RIP ", f.rip,      "OFF ", rel_rip)
	panic_reg_row(72,  "ERR ", f.err_code, "CR2 ", cr2)
	panic_reg_row(88,  "RSP ", f.rsp,      "FLG ", f.rflags)
	panic_reg_row(104, "CS  ", f.cs,       "SS  ", f.ss)
	panic_reg_row(128, "RAX ", f.rax,      "RBX ", f.rbx)
	panic_reg_row(144, "RCX ", f.rcx,      "RDX ", f.rdx)
	panic_reg_row(160, "RSI ", f.rsi,      "RDI ", f.rdi)
	panic_reg_row(176, "RBP ", f.rbp,      "R8  ", f.r8)
	panic_reg_row(192, "R9  ", f.r9,       "R10 ", f.r10)
	panic_reg_row(208, "R11 ", f.r11,      "R12 ", f.r12)
	panic_reg_row(224, "R13 ", f.r13,      "R14 ", f.r14)
	panic_reg_row(240, "R15 ", f.r15,      "BASE", g_image_base)

	if screen.g_fb.base != nil {
		screen.gfx_text(16, 272, "System halted cleanly (attach LLDB or inspect COM1 log).", screen.COL_LTRED, screen.COL_BLACK)
		screen.gfx_present()
	}

	for {
		arch.hlt()
	}
}
