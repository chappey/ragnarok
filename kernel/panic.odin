package kernel

import "base:intrinsics"
import "kernel:arch"
import "kernel:display"
import "kernel:log"
import "kernel:task"

// The exception handler: a breakpoint resumes, a task ends, anything else is a panic.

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

g_panicking: bool

panic_reg_row :: proc "contextless" (lbl1: string, v1: u64, lbl2: string, v2: u64) {
	display.out_puts("  ")
	panic_reg(lbl1, v1)
	display.out_puts("  ")
	panic_reg(lbl2, v2)
	display.out_putc('\n')
}

panic_reg :: proc "contextless" (label: string, value: u64) {
	display.con_set_color(display.COL_LTCYAN, display.COL_BLACK)
	display.out_puts(label)
	display.out_putc('=')
	display.con_set_color(display.COL_WHITE, display.COL_BLACK)
	display.out_put_digits(value, 16)
}

@(export, link_name="exception_handler")
exception_handler :: proc "c" (f: ^arch.Interrupt_Frame) {
	if f.vector == 3 { // #BP resumes, for a debugger trap
		log.prefix("WARN")
		log.puts("#BP breakpoint hit at RIP=")
		log.put_hex(f.rip)
		log.putc('\n')
		return
	}

	name := g_exc_names[f.vector] if f.vector < 32 else "Unknown Exception"
	if f.cs & 3 != 0 && f.vector != 2 && f.vector != 8 && f.vector != 18 { // those are the machine's
		log.prefix("WARN")
		log.puts(name)
		log.puts(" at RIP=")
		log.put_hex(f.rip)
		log.puts(" CR2=")
		log.put_hex(arch.read_cr2())
		log.putc('\n')
		task.fault("ended by the processor")
	}

	panic_begin()
	cr2 := arch.read_cr2()
	rel_rip := f.rip - g_image.base if (g_image.base != 0 && f.rip >= g_image.base) else f.rip
	if arch.g_stop_reason != "" {
		display.out_puts(arch.g_stop_reason)
		display.out_putc('\n')
	}
	display.out_puts("Exception: ")
	display.out_puts(name)
	display.out_puts("  vec=")
	display.out_put_u64(f.vector)
	display.out_puts("  err=")
	display.out_put_hex(f.err_code)
	display.out_puts("\n\n")

	panic_reg_row("RIP ", f.rip,      "OFF ", rel_rip)
	panic_reg_row("ERR ", f.err_code, "CR2 ", cr2)
	panic_reg_row("RSP ", f.rsp,      "FLG ", f.rflags)
	panic_reg_row("CS  ", f.cs,       "SS  ", f.ss)
	panic_reg_row("RAX ", f.rax,      "RBX ", f.rbx)
	panic_reg_row("RCX ", f.rcx,      "RDX ", f.rdx)
	panic_reg_row("RSI ", f.rsi,      "RDI ", f.rdi)
	panic_reg_row("RBP ", f.rbp,      "R8  ", f.r8)
	panic_reg_row("R9  ", f.r9,       "R10 ", f.r10)
	panic_reg_row("R11 ", f.r11,      "R12 ", f.r12)
	panic_reg_row("R13 ", f.r13,      "R14 ", f.r14)
	panic_reg_row("R15 ", f.r15,      "BASE", g_image.base)

	panic_end()
}

// Ends the machine's work for something that no program can put right.
panic :: proc "contextless" (why: string) -> ! {
	panic_begin()
	display.out_puts(why)
	display.out_putc('\n')
	panic_end()
}

panic_begin :: proc "contextless" () {
	arch.cli()
	if intrinsics.atomic_exchange(&g_panicking, true) { // another core was first, and stops us
		for {
			arch.hlt()
		}
	}
	arch.apic_stop_others()
	arch.g_locks_on = false // whoever holds one has stopped
	display.con_reset()
	display.con_set_color(display.COL_WHITE, display.COL_RED)
	display.out_puts("\n!!! RAGNAROK KERNEL PANIC !!!\n")
	display.con_set_color(display.COL_YELLOW, display.COL_BLACK)
}

panic_end :: proc "contextless" () -> ! {
	display.con_set_color(display.COL_LTRED, display.COL_BLACK)
	display.out_puts("\nSystem halted cleanly (attach LLDB or inspect COM1 log).\n")
	for {
		arch.hlt()
	}
}
