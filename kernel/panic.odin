package kernel

import "base:intrinsics"
import "kernel:arch"
import "kernel:display"
import "kernel:log"
import "kernel:memory"
import "kernel:task"

// The exception handler: a breakpoint resumes, an exception in a program ends its task, and any other is a panic.

// [spec:amd64-apm#p709] (vol. 2, 8.2)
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
	display.puts("  ")
	panic_reg(lbl1, v1)
	display.puts("  ")
	panic_reg(lbl2, v2)
	display.putc('\n')
}

panic_reg :: proc "contextless" (label: string, value: u64) {
	display.color_set(display.COL_LTCYAN, display.COL_BLACK)
	display.puts(label)
	display.putc('=')
	display.color_set(display.COL_WHITE, display.COL_BLACK)
	display.put_digits(value)
}

@(export, link_name="exception_handler")
exception_handler :: proc "c" (f: ^arch.Interrupt_Frame) {
	if f.vector == 3 { // #BP resumes, for a debugger trap
		log.line("WARN", "#BP breakpoint hit at RIP=", log.Hex(f.rip))
		return
	}

	name := g_exc_names[f.vector] if f.vector < 32 else "Unknown Exception"
	if f.cs & 3 != 0 && f.vector != 2 && f.vector != 8 && f.vector != 18 { // NMI, #DF and #MC are not the program's fault
		cr2 := arch.read_cr2()
		arch.sti() // the task does not resume, and must not hold up a TLB shootdown
		log.line("WARN", name, " at RIP=", log.Hex(f.rip), " CR2=", log.Hex(cr2), " ERR=", log.Hex(f.err_code), " RSP=", log.Hex(f.rsp))
		stack_trace_log(f)
		task.fault("ended by the processor")
	}

	panic_begin()
	cr2 := arch.read_cr2()
	rel_rip := f.rip - g_image.base if (g_image.base != 0 && f.rip >= g_image.base) else f.rip
	if arch.g_stop_reason != "" {
		display.puts(arch.g_stop_reason)
		display.putc('\n')
	}
	display.puts("Exception: ")
	display.puts(name)
	display.puts("  vec=")
	display.put_u64(f.vector)
	display.puts("  err=")
	display.put_hex(f.err_code)
	display.puts("\n\n")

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

	display.puts("\n  Called from (after OFF):\n  ")
	image := memory.Code{base = g_image.base, size = g_image.size}
	if pe, ok := memory.pe_open(([^]u8)(uintptr(g_image.base))[:memory.PAGE_SIZE]); ok {
		image.functions, image.functions_bytes = pe.functions, pe.functions_bytes
	}
	w := walk_begin(f, image)
	for i := 0; i < CALLERS_MOST && walk_up(&w); i += 1 { // as offsets into the image, for meta sym
		display.put_digits(w.rip - 1 - g_image.base)
		display.puts("\n  " if i % 4 == 3 else "  ")
	}
	display.putc('\n')
	panic_end()
}

// Our choice. Traces print the return address minus 1, which is inside the call: the return address itself can belong to
// the next procedure.
CALLERS_MOST :: 16

// Logs the call stack of a program. Leaves out the registers: they can hold keys, and the log is written to disk.
stack_trace_log :: proc "contextless" (f: ^arch.Interrupt_Frame) {
	parts: [1 + 2 * CALLERS_MOST]log.Part
	parts[0] = "  called from"
	count := 1
	w := walk_begin(f, task.code())
	for count < len(parts) && walk_up(&w) {
		parts[count], parts[count + 1] = " ", log.Hex(w.rip - 1)
		count += 2
	}
	if count > 1 {
		log.line("WARN", ..parts[:count])
	}
}

// Halts the system for an error that it cannot recover from.
panic :: proc "contextless" (why: string) -> ! {
	arch.panic(why)
}

panic_begin :: proc "contextless" () {
	arch.cli()
	if intrinsics.atomic_exchange(&g_panicking, true) { // another core is already in a panic
		for {
			arch.hlt()
		}
	}
	arch.apic_stop_others()
	arch.g_locks_on = false // a stopped core may hold one
	screen_panic()
	display.color_set(display.COL_WHITE, display.COL_RED)
	display.puts("\n!!! RAGNAROK KERNEL PANIC !!!\n")
	display.color_set(display.COL_YELLOW, display.COL_BLACK)
}

panic_end :: proc "contextless" () -> ! {
	display.color_set(display.COL_LTRED, display.COL_BLACK)
	display.puts("\nSystem halted (attach LLDB or inspect COM1 log).\n")
	for {
		arch.hlt()
	}
}
