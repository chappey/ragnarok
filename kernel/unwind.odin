package kernel

import "kernel:arch"
import "kernel:memory"

// Who called whom, from the tables that the compiler adds for each procedure: there are no frame pointers to follow.
// https://learn.microsoft.com/en-us/cpp/build/exception-handling-x64
// Not done: a stop in the last instructions of a procedure, after it gave up its stack, hides one caller.
// For a program all of it, tables too, is whatever that wrote there: each number is read once, at an address that is
// looked up first, and every loop has an end.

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
	using image: memory.Code,
	rip:       u64,
	registers: [16]u64, // in the order of the instruction set. The fourth is RSP
	inner:     bool, // stopped by itself, and not in a call
}

RSP :: 4

walk_begin :: proc "contextless" (f: ^arch.Interrupt_Frame, image: memory.Code) -> Walk {
	return {image, f.rip, {f.rax, f.rcx, f.rdx, f.rbx, f.rsp, f.rbp, f.rsi, f.rdi, f.r8, f.r9, f.r10, f.r11, f.r12, f.r13, f.r14, f.r15}, true}
}

// Goes to the caller. False at the end, or where the stack makes no sense.
// https://learn.microsoft.com/en-us/cpp/build/exception-handling-x64#unwind-procedure
walk_up :: proc "contextless" (w: ^Walk) -> bool {
	if w.rip - w.base < w.size {
		at := u32(w.rip - w.base) - (0 if w.inner else 1) // a call can be the last instruction
		if f, found := function_at(w, at); found {
			past := at - f.begin if w.inner else max(u32)
			for depth := 0; f != {} && depth < 8; depth += 1 {
				f = unwind_codes_apply(w, f, past) or_return
				past = max(u32)
			}
		} else {
			unlisted_unwind(w)
		}
	} else if !w.inner { // or it called something that is no code, and that has not touched the stack
		return false
	}
	w.rip = walk_read(w, w.registers[RSP], u64) or_return
	w.registers[RSP] += 8
	w.inner = false
	return w.rip - w.base < w.size
}

UNLISTED_WORDS :: u64(32) // our choice: more than a failed check has
UNLISTED_BYTES :: u64(1024) // our choice: of the code of one

// The compiler lists neither what never moves the stack nor what never returns, such as a failed check of bounds, which
// has old numbers in its part of the stack. So the caller is the first address there that is behind a call to right here.
// Without one it is on top, as for what is only called through a pointer.
unlisted_unwind :: proc "contextless" (w: ^Walk) {
	for i in 0 ..< UNLISTED_WORDS {
		back, ok := walk_read(w, w.registers[RSP] + i * 8, u64)
		if !ok {
			return
		}
		if back - w.base >= w.size {
			continue
		}
		call: [5]u8 // E8, and how far from behind it. AMD64 APM vol. 3, 3, CALL (Near)
		for &byte, at in call {
			byte, _ = walk_read(w, back - 5 + u64(at), u8)
		}
		target := back + u64(i64(transmute(i32)[4]u8{call[1], call[2], call[3], call[4]}))
		if _, is_listed := function_at(w, u32(target - w.base)); call[0] == 0xE8 && w.rip - target < UNLISTED_BYTES && !is_listed {
			w.registers[RSP] += i * 8
			return
		}
	}
}

// Not found: one that never moves the stack, or never returns.
function_at :: proc "contextless" (w: ^Walk, at: u32) -> (f: Runtime_Function, found: bool) {
	low, high := u64(0), u64(w.functions_bytes) / size_of(Runtime_Function)
	for low < high {
		middle := (low + high) / 2
		f = function_read(w, w.base + u64(w.functions) + middle * size_of(Runtime_Function)) or_return
		if at < f.begin {
			high = middle
		} else if at >= f.end {
			low = middle + 1
		} else {
			return f, true
		}
	}
	return
}

function_read :: proc "contextless" (w: ^Walk, at: u64) -> (f: Runtime_Function, ok: bool) {
	for &field, i in (^[3]u32)(&f) {
		field = walk_read(w, at + u64(i) * size_of(u32), u32) or_return
	}
	return f, true
}

// Takes back what the first `past` bytes of a procedure did to the stack. Returns the entry that this one goes on from.
unwind_codes_apply :: proc "contextless" (w: ^Walk, f: Runtime_Function, past: u32) -> (chained: Runtime_Function, ok: bool) {
	start := w.base + u64(f.unwind)
	info := transmute(Unwind_Info)walk_read(w, start, u32) or_return
	codes := start + size_of(Unwind_Info)
	word :: proc "contextless" (w: ^Walk, codes: u64, i: int) -> u64 { // 0 where nothing is
		value, _ := walk_read(w, codes + u64(i) * 2, u16)
		return u64(value)
	}
	rsp := &w.registers[RSP]
	base := rsp^
	if info.frame & 15 != 0 {
		base = w.registers[info.frame & 15] - u64(info.frame >> 4) * 16
	}
	for i := 0; i < int(info.count); {
		code := transmute([2]u8)walk_read(w, codes + u64(i) * 2, u16) or_return
		op, extra := Unwind_Op(code[1] & 15), code[1] >> 4
		done := u32(code[0]) <= past // it ran before the stop
		next := i + 1
		switch op {
		case .Push:
			if done {
				w.registers[extra] = walk_read(w, rsp^, u64) or_return
				rsp^ += 8
			}
		case .Alloc_Large:
			bytes := word(w, codes, i + 1) * 8
			next = i + 2
			if extra == 1 {
				bytes = word(w, codes, i + 1) | word(w, codes, i + 2) << 16
				next = i + 3
			}
			rsp^ += bytes if done else 0
		case .Alloc_Small: rsp^ += u64(extra) * 8 + 8 if done else 0
		case .Set_Frame:   rsp^ = base if done else rsp^
		case .Save:
			if done {
				w.registers[extra] = walk_read(w, base + word(w, codes, i + 1) * 8, u64) or_return
			}
			next = i + 2
		case .Save_Far:
			if done {
				w.registers[extra] = walk_read(w, base + (word(w, codes, i + 1) | word(w, codes, i + 2) << 16), u64) or_return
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
		return function_read(w, codes + u64((int(info.count) + 1) &~ 1) * 2)
	}
	return {}, true
}

// A number at a multiple of its size, so that it is in one page. That of a program is read where it is in RAM, as the
// processor keeps the kernel from its addresses. Foundations 13.3
walk_read :: proc "contextless" (w: ^Walk, at: u64, $T: typeid) -> (value: T, ok: bool) {
	if at % size_of(T) != 0 {
		return
	}
	physical := memory.Phys_Addr(at)
	if w.vspace != nil {
		physical = memory.vspace_find(w.vspace, memory.Virt_Addr(at)) or_return
	} else if !memory.is_mapped(at, size_of(T)) {
		return
	}
	return (^T)(uintptr(physical))^, true
}
