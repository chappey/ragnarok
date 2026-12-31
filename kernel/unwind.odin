package kernel

import "kernel:arch"
import "kernel:memory"

/*
Unwinds the stack with the compiler's unwind tables, as there are no frame pointers. The tables and stack of a program are
untrusted: every value is read once, through a checked address, and every loop is bounded. Epilogues are not handled: a
stop in one hides one caller. https://learn.microsoft.com/en-us/cpp/build/exception-handling-x64
*/

Runtime_Function :: struct {
	begin, end, unwind: u32, // offsets into the image
}

// https://learn.microsoft.com/en-us/cpp/build/exception-handling-x64#struct-unwind_info
Unwind_Info :: struct {
	version_flags: u8, // 3 and 5 bits
	prolog:        u8,
	count:         u8, // number of unwind codes
	frame:         u8, // frame register in bits 3:0, and its offset from RSP in units of 16 bytes in bits 7:4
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
	registers: [16]u64, // by register number, so RSP is at 4
	inner:     bool, // the innermost frame, whose RIP is not a return address
}

RSP :: 4

walk_begin :: proc "contextless" (f: ^arch.Interrupt_Frame, image: memory.Code) -> Walk {
	return {image, f.rip, {f.rax, f.rcx, f.rdx, f.rbx, f.rsp, f.rbp, f.rsi, f.rdi, f.r8, f.r9, f.r10, f.r11, f.r12, f.r13, f.r14, f.r15}, true}
}

// Moves to the caller. False at the end of the stack, or if it cannot be followed.
// https://learn.microsoft.com/en-us/cpp/build/exception-handling-x64#unwind-procedure
walk_up :: proc "contextless" (w: ^Walk) -> bool {
	if w.rip - w.base < w.size {
		at := u32(w.rip - w.base) - (0 if w.inner else 1) // a return address can be past the end of its procedure
		if f, found := function_at(w, at); found {
			past := at - f.begin if w.inner else max(u32)
			for depth := 0; f != {} && depth < 8; depth += 1 {
				f = unwind_codes_apply(w, f, past) or_return
				past = max(u32)
			}
		} else {
			unlisted_unwind(w)
		}
	} else if !w.inner { // the innermost RIP may be a bad call target, with the return address on top of the stack
		return false
	}
	w.rip = walk_read(w, w.registers[RSP], u64) or_return
	w.registers[RSP] += 8
	w.inner = false
	return w.rip - w.base < w.size
}

UNLISTED_WORDS :: u64(32) // our choice: stack words to search, more than a failed bounds check uses
UNLISTED_BYTES :: u64(1024) // our choice: the longest code of an unlisted procedure

// Finds the return address of a procedure without unwind data: one that never moves the stack, or never returns, such as a
// failed bounds check, whose stack can hold stale values. Takes the first value that follows a call to this procedure. If
// there is none, as after a call through a pointer, the return address is taken from the top of the stack.
unlisted_unwind :: proc "contextless" (w: ^Walk) {
	for i in 0 ..< UNLISTED_WORDS {
		back, ok := walk_read(w, w.registers[RSP] + i * 8, u64)
		if !ok {
			return
		}
		if back - w.base >= w.size {
			continue
		}
		call: [5]u8 // E8, then the target relative to the next instruction. [spec:amd64-apm#p1463] (vol. 3, 3), CALL (Near)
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

// Binary search for the procedure at an offset. Not found if it has no unwind data.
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

// Reverses the prologue operations within the first `past` bytes of a procedure. Returns the chained entry, or zero.
unwind_codes_apply :: proc "contextless" (w: ^Walk, f: Runtime_Function, past: u32) -> (chained: Runtime_Function, ok: bool) {
	start := w.base + u64(f.unwind)
	info := transmute(Unwind_Info)walk_read(w, start, u32) or_return
	codes := start + size_of(Unwind_Info)
	word :: proc "contextless" (w: ^Walk, codes: u64, i: int) -> u64 { // 0 if it cannot be read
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
		done := u32(code[0]) <= past // it had run when the procedure stopped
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

// Reads an aligned value, which therefore lies in one page. Reads a program's memory through its physical address, as SMAP
// blocks its virtual ones. [doc:foundations#13] (13.3)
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
