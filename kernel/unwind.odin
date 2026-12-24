package kernel

import "kernel:arch"
import "kernel:memory"

// Who called whom, from the tables that the compiler adds for each procedure: there are no frame pointers to follow.
// https://learn.microsoft.com/en-us/cpp/build/exception-handling-x64
// Not done: a stop in the last instructions of a procedure, after it gave up its stack, hides one caller.

Runtime_Function :: struct {
	begin, end, unwind: u32, // from the start of the image
}

// https://learn.microsoft.com/en-us/cpp/build/exception-handling-x64#struct-unwind_info
Unwind_Info :: struct {
	version_flags: u8, // 3 and 5 bits
	prolog:        u8,
	count:         u8, // of codes
	frame:         u8, // a register, and what it is above RSP in units of 16
}
UNWIND_CHAINED :: u8(4)

// https://learn.microsoft.com/en-us/cpp/build/exception-handling-x64#unwind-operation-code
Unwind_Op :: enum u8 {
	Push         = 0,
	Alloc_Large  = 1,
	Alloc_Small  = 2,
	Set_Frame    = 3,
	Save         = 4,
	Save_Far     = 5,
	Save_Xmm     = 8,
	Save_Xmm_Far = 9,
	Push_Machine = 10,
}

Walk :: struct {
	rip:       u64,
	registers: [16]u64, // in the order of the instruction set. The fourth is RSP
	inner:     bool, // stopped by itself, and not in a call
}

RSP :: 4

walk_begin :: proc "contextless" (f: ^arch.Interrupt_Frame) -> Walk {
	return {f.rip, {f.rax, f.rcx, f.rdx, f.rbx, f.rsp, f.rbp, f.rsi, f.rdi, f.r8, f.r9, f.r10, f.r11, f.r12, f.r13, f.r14, f.r15}, true}
}

// Goes to the caller. False at the end, or where the stack makes no sense.
// https://learn.microsoft.com/en-us/cpp/build/exception-handling-x64#unwind-procedure
walk_up :: proc "contextless" (w: ^Walk) -> bool {
	base := g_image.base
	if w.rip < base || w.rip >= base + g_image.size {
		return false
	}
	at := u32(w.rip - base) - (0 if w.inner else 1) // a call can be the last instruction
	if f := function_at(at); f != nil {
		past := at - f.begin if w.inner else max(u32)
		for depth := 0; f != nil && depth < 8; depth += 1 {
			f = codes_undo(w, f, past) or_return
			past = max(u32)
		}
	}
	w.rip = stack_read(w.registers[RSP]) or_return
	w.registers[RSP] += 8
	w.inner = false
	return w.rip >= base && w.rip < base + g_image.size
}

// nil: one that never moves the stack.
function_at :: proc "contextless" (at: u32) -> ^Runtime_Function {
	pe, ok := memory.pe_open(([^]u8)(uintptr(g_image.base))[:memory.PAGE_SIZE])
	if !ok || u64(pe.functions) + u64(pe.functions_bytes) > g_image.size {
		return nil
	}
	list := ([^]Runtime_Function)(uintptr(g_image.base + u64(pe.functions)))[:pe.functions_bytes / size_of(Runtime_Function)]
	for &f in list {
		if at >= f.begin && at < f.end {
			return &f
		}
	}
	return nil
}

// Takes back what the first `past` bytes of a procedure did to the stack. Returns the entry that this one goes on from.
codes_undo :: proc "contextless" (w: ^Walk, f: ^Runtime_Function, past: u32) -> (chained: ^Runtime_Function, ok: bool) {
	info := (^Unwind_Info)(uintptr(g_image.base + u64(f.unwind)))
	codes := ([^][2]u8)(&([^]Unwind_Info)(info)[1])
	word :: proc "contextless" (codes: [^][2]u8, i: int) -> u64 {
		return u64(transmute(u16)codes[i])
	}
	rsp := &w.registers[RSP]
	base := rsp^
	if info.frame & 15 != 0 {
		base = w.registers[info.frame & 15] - u64(info.frame >> 4) * 16
	}
	for i := 0; i < int(info.count); {
		code := codes[i]
		op, extra := Unwind_Op(code[1] & 15), code[1] >> 4
		done := u32(code[0]) <= past // it ran before the stop
		next := i + 1
		switch op {
		case .Push:
			if done {
				w.registers[extra] = stack_read(rsp^) or_return
				rsp^ += 8
			}
		case .Alloc_Large:
			bytes := word(codes, i + 1) * 8
			next = i + 2
			if extra == 1 {
				bytes = word(codes, i + 1) | word(codes, i + 2) << 16
				next = i + 3
			}
			rsp^ += bytes if done else 0
		case .Alloc_Small: rsp^ += u64(extra) * 8 + 8 if done else 0
		case .Set_Frame:   rsp^ = base if done else rsp^
		case .Save:
			if done {
				w.registers[extra] = stack_read(base + word(codes, i + 1) * 8) or_return
			}
			next = i + 2
		case .Save_Far:
			if done {
				w.registers[extra] = stack_read(base + (word(codes, i + 1) | word(codes, i + 2) << 16)) or_return
			}
			next = i + 3
		case .Save_Xmm:     next = i + 2
		case .Save_Xmm_Far: next = i + 3
		case .Push_Machine: return
		case:               return
		}
		i = next
	}
	if info.version_flags >> 3 & UNWIND_CHAINED != 0 {
		chained = (^Runtime_Function)(&codes[(int(info.count) + 1) &~ 1])
	}
	return chained, true
}

stack_read :: proc "contextless" (at: u64) -> (value: u64, ok: bool) {
	if at % 8 != 0 || !memory.is_mapped(at, 8) {
		return
	}
	return (^u64)(uintptr(at))^, true
}
