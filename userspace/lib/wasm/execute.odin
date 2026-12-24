package wasm

import "base:intrinsics"
import "lib:dsa"
import "lib:math"

/*
Runs what translate.odin made: https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#exec-instr

Each instruction is done by a procedure of its own, which then jumps to that of the next one: a call in the place of a
return, for which #must_tail promises that it takes no stack. So there is neither a loop nor a switch, each jump is
guessed by the processor on its own, and what is needed all the time stays in registers from one to the next, as its
parameters. A call within the module only takes a Frame, and never our own stack.

The bytes of a module cannot be reached by it, and it cannot make the instructions here: open has checked every slot, every
target, and every index. What is checked while it runs is what only shows then: addresses, tables, divisors, and depth.

`top` is where the next Frame goes. `held` and `held_float` are what the last instruction with a result has put in its slot,
a number or a float: the next one mostly wants just that, and memory that was written a moment ago takes several cycles to
come back. `emit_number` in translate.odin decides which instructions may read them there.
*/
@(private)
Handler :: #type proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap

@(private)
Handlers :: struct {
	at: [OPS]Handler,
}

@(private)
Float :: #simd[2]f64 // only the lower half is of use, or a quarter for an f32

@(private)
g_handlers: Handlers // by handlers_fill. A constant table cannot be made of procedures with parameters

@(private)
machine_run :: proc "contextless" (vm: ^Machine, f: ^Func) -> Trap {
	@(static) finish: Word
	finish.op = u16(Op.Finish)
	fp := raw_data(vm.stack)
	if len(vm.frames) < 2 || int(f.slots) > len(vm.stack) {
		return .Stack
	}
	vm.frames[0] = {ip = &finish, fp = fp, func = f}
	vm.module = f.module
	vm.stack_end = uintptr(fp) + uintptr(len(vm.stack)) * size_of(u64)
	vm.frames_end = uintptr(raw_data(vm.frames)) + uintptr(len(vm.frames)) * size_of(Frame)
	intrinsics.mem_zero(fp[len(f.type.params):], int(f.zeroes) * size_of(u64))
	memory, size := memory_now(vm)
	return g_handlers.at[f.code[0].op](vm, f.code, fp, memory, size, vm.fuel, &g_handlers, raw_data(vm.frames)[1:], 0, {})
}

@(private)
memory_now :: #force_inline proc "contextless" (vm: ^Machine) -> (bytes: [^]u8, size: u64) {
	if m := vm.module.memory; m != nil {
		return raw_data(m.bytes), u64(m.pages) * PAGE_BYTES
	}
	return nil, 0
}

// Only the end of a run, and functions from outside, can see how deep it is.
@(private)
depth_set :: #force_inline proc "contextless" (vm: ^Machine, top: [^]Frame) {
	vm.depth = int(uintptr(top) - uintptr(raw_data(vm.frames))) / size_of(Frame)
}

// Where all traps end.
@(private)
stop :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	vm.fuel = fuel
	depth_set(vm, top)
	return vm.trap
}

@(private)
stop_bounds :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	vm.trap = .Memory_Bounds
	return #must_tail stop(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
}

@(private)
stop_fuel :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	vm.trap = .Fuel
	return #must_tail stop(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
}

@(private)
bad :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	vm.trap = .Unreachable
	return #must_tail stop(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
}

@(private)
finish_run :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	vm.fuel = fuel
	depth_set(vm, top)
	return .None
}

// -- Numbers --

/*
HELD says which operand is read from `held` or `held_float` and not from its slot: FIRST, SECOND, or neither (0). FROM and
TO are the types of the operands and of the result.
*/
@(private)
binary :: proc "contextless" ($CODE: Code, $FORMED, $HELD: int, $FROM, $TO: Value_Type) -> Handler {
	return proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
		#no_bounds_check {
			first := operand(HELD == FIRST, FROM, ip[0].b, fp, held, held_float)
			second := operand_second(FORMED, HELD == SECOND, FROM, ip, fp, held, held_float)
			when CODE >= .I32_Div_S && CODE <= .I32_Rem_U || CODE >= .I64_Div_S && CODE <= .I64_Rem_U {
				if trap := division_trap(CODE, first, second); trap != .None {
					vm.trap = trap
					return #must_tail stop(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
				}
			}
			value := binary_value(CODE, first, second)
			fp[ip[0].a] = value
			next := ip[2:] if FORMED == LONG else ip[1:]
			when TO == .F32 || TO == .F64 {
				return #must_tail jumps.at[next[0].op](vm, next, fp, memory, size, fuel, jumps, top, held, float_hold(TO, value))
			} else {
				return #must_tail jumps.at[next[0].op](vm, next, fp, memory, size, fuel, jumps, top, value, held_float)
			}
		}
	}
}

@(private)
operand :: #force_inline proc "contextless" ($IS_HELD: bool, $TYPE: Value_Type, slot: u16, fp: [^]u64, held: u64, held_float: Float) -> u64 {
	when !IS_HELD {
		#no_bounds_check return fp[slot]
	} else when TYPE == .F32 {
		return u64(transmute(u32)intrinsics.simd_extract(transmute(#simd[4]f32)held_float, 0))
	} else when TYPE == .F64 {
		return transmute(u64)intrinsics.simd_extract(held_float, 0)
	} else {
		return held
	}
}

@(private)
operand_second :: #force_inline proc "contextless" ($FORMED: int, $IS_HELD: bool, $TYPE: Value_Type, ip: [^]Word, fp: [^]u64, held: u64, held_float: Float) -> u64 {
	#no_bounds_check {
		when FORMED == SHORT {
			return u64(i64(i16(ip[0].c)))
		} else when FORMED == LONG {
			return ip[1].value
		} else {
			return operand(IS_HELD, TYPE, ip[0].c, fp, held, held_float)
		}
	}
}

// An f32 has zeros above it, as in a slot. The upper half is not read by anybody.
@(private)
float_hold :: #force_inline proc "contextless" ($TYPE: Value_Type, value: u64) -> Float {
	when TYPE == .F32 {
		all: #simd[4]f32
		return transmute(Float)intrinsics.simd_replace(all, 0, transmute(f32)u32(value))
	} else {
		all: Float = ---
		return intrinsics.simd_replace(all, 0, transmute(f64)value)
	}
}

// A comparison that is a branch as well
@(private)
binary_branch :: proc "contextless" ($CODE: Code, $FORMED, $HELD: int, $WANT: bool, $FROM: Value_Type) -> Handler {
	return proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
		TARGET :: 2 when FORMED == LONG else 1
		#no_bounds_check {
			first := operand(HELD == FIRST, FROM, ip[0].b, fp, held, held_float)
			second := operand_second(FORMED, HELD == SECOND, FROM, ip, fp, held, held_float)
			next := ip[TARGET + 1:]
			if (binary_value(CODE, first, second) != 0) == WANT {
				if fuel <= 0 {
					return #must_tail stop_fuel(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
				}
				next = ip[TARGET + ip[TARGET].offset:]
				return #must_tail jumps.at[next[0].op](vm, next, fp, memory, size, fuel - 1, jumps, top, held, held_float)
			}
			return #must_tail jumps.at[next[0].op](vm, next, fp, memory, size, fuel, jumps, top, held, held_float)
		}
	}
}

@(private)
unary :: proc "contextless" ($CODE: Code, $HELD: int, $FROM, $TO: Value_Type) -> Handler {
	return proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
		#no_bounds_check {
			first := operand(HELD == FIRST, FROM, ip[0].b, fp, held, held_float)
			when CODE >= .I32_Trunc_F32_S && CODE <= .I32_Trunc_F64_U || CODE >= .I64_Trunc_F32_S && CODE <= .I64_Trunc_F64_U {
				if trap := truncation_trap(CODE, first); trap != .None {
					vm.trap = trap
					return #must_tail stop(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
				}
			}
			value := unary_value(CODE, first)
			fp[ip[0].a] = value
			when TO == .F32 || TO == .F64 {
				return #must_tail jumps.at[ip[1].op](vm, ip[1:], fp, memory, size, fuel, jumps, top, held, float_hold(TO, value))
			} else {
				return #must_tail jumps.at[ip[1].op](vm, ip[1:], fp, memory, size, fuel, jumps, top, value, held_float)
			}
		}
	}
}

@(private)
saturate :: proc "contextless" ($CODE: More_Code) -> Handler {
	return proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
		#no_bounds_check {
			value := saturated(CODE, fp[ip[0].b])
			fp[ip[0].a] = value
			return #must_tail jumps.at[ip[1].op](vm, ip[1:], fp, memory, size, fuel, jumps, top, value, held_float)
		}
	}
}

// -- Memory --

// The address is a sum of two numbers of 32 bits, in 64, so it cannot wrap around.
// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#exec-load
@(private)
load :: proc "contextless" ($T, $EXTENDED: typeid, $FORMED, $HELD: int, $TO: Value_Type) -> Handler {
	return proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
		#no_bounds_check {
			at := address_of(FORMED, HELD == FIRST, ip, fp, held)
			if at + size_of(T) > size {
				return #must_tail stop_bounds(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
			}
			value := u64(EXTENDED(intrinsics.unaligned_load((^T)(memory[at:]))))
			fp[ip[0].a] = value
			next := ip[1:] if FORMED == 0 else ip[2:]
			when TO == .F32 || TO == .F64 {
				return #must_tail jumps.at[next[0].op](vm, next, fp, memory, size, fuel, jumps, top, held, float_hold(TO, value))
			} else {
				return #must_tail jumps.at[next[0].op](vm, next, fp, memory, size, fuel, jumps, top, value, held_float)
			}
		}
	}
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#exec-store
@(private)
store :: proc "contextless" ($T: typeid, $FORMED, $HELD: int, $FROM: Value_Type) -> Handler {
	return proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
		#no_bounds_check {
			at := address_of(FORMED, HELD == FIRST, ip, fp, held)
			if at + size_of(T) > size {
				return #must_tail stop_bounds(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
			}
			intrinsics.unaligned_store((^T)(memory[at:]), T(operand(HELD == SECOND, FROM, ip[0].a, fp, held, held_float)))
			next := ip[1:] if FORMED == 0 else ip[2:]
			return #must_tail jumps.at[next[0].op](vm, next, fp, memory, size, fuel, jumps, top, held, held_float)
		}
	}
}

@(private)
address_of :: #force_inline proc "contextless" ($FORMED: int, $IS_HELD: bool, ip: [^]Word, fp: [^]u64, held: u64) -> u64 {
	#no_bounds_check {
		when FORMED == FIXED {
			return ip[1].value
		} else {
			base := u64(u32(held if IS_HELD else fp[ip[0].b]))
			return base + (ip[1].value if FORMED == FAR else u64(ip[0].c))
		}
	}
}

@(private)
memory_size :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	#no_bounds_check {
		fp[ip[0].a] = size / PAGE_BYTES
		return #must_tail jumps.at[ip[1].op](vm, ip[1:], fp, memory, size, fuel, jumps, top, held, held_float)
	}
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#exec-memory-grow
@(private)
memory_grow :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	#no_bounds_check {
		m := vm.module.memory
		before, by := m.pages, u32(fp[ip[0].b])
		bytes := size
		if u64(before) + u64(by) > min(u64(m.most), u64(len(m.bytes)) / PAGE_BYTES) {
			before = max(u32)
		} else {
			m.pages += by
			bytes += u64(by) * PAGE_BYTES
		}
		fp[ip[0].a] = u64(before)
		return #must_tail jumps.at[ip[1].op](vm, ip[1:], fp, memory, bytes, fuel, jumps, top, held, held_float)
	}
}

// Many bytes at once cost as much as a few branches.
@(private)
BYTES_PER_FUEL :: 256

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#exec-memory-copy
// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#exec-memory-fill
// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#exec-memory-init
@(private)
memory_bulk :: proc "contextless" ($OP: Op) -> Handler {
	return proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
		#no_bounds_check {
			to, from, count := u64(u32(fp[ip[0].a])), u64(u32(fp[ip[0].b])), u64(u32(fp[ip[0].c]))
			left := fuel - int(count / BYTES_PER_FUEL)
			when OP == .Memory_Init {
				segment := vm.module.data[ip[1].value].bytes
				within := from + count <= u64(len(segment))
			} else when OP == .Memory_Copy {
				within := from + count <= size
			} else {
				within := true
			}
			if to + count > size || !within {
				vm.trap = .Memory_Bounds
				return #must_tail stop(vm, ip, fp, memory, size, left, jumps, top, held, held_float)
			}
			when OP == .Memory_Init {
				bytes_move(memory[to:], raw_data(segment)[from:], int(count))
			} else when OP == .Memory_Copy {
				bytes_move(memory[to:], memory[from:], int(count))
			} else {
				bytes_fill(memory[to:], u8(from), int(count))
			}
			next := ip[2:] if OP == .Memory_Init else ip[1:]
			return #must_tail jumps.at[next[0].op](vm, next, fp, memory, size, left, jumps, top, held, held_float)
		}
	}
}

// Both may overlap. What the compiler has for that goes byte by byte.
@(private)
bytes_move :: proc "contextless" (to, from: [^]u8, count: int) {
	#no_bounds_check {
		Block :: #simd[16]u8
		if uintptr(to) - uintptr(from) >= uintptr(count) { // also if it is in front
			at := 0
			for ; at + 16 <= count; at += 16 {
				intrinsics.unaligned_store((^Block)(to[at:]), intrinsics.unaligned_load((^Block)(from[at:])))
			}
			for ; at < count; at += 1 {
				intrinsics.volatile_store(&to[at], from[at])
			}
			return
		}
		at := count
		for ; at >= 16; at -= 16 {
			intrinsics.unaligned_store((^Block)(to[at - 16:]), intrinsics.unaligned_load((^Block)(from[at - 16:])))
		}
		for ; at > 0; at -= 1 {
			intrinsics.volatile_store(&to[at - 1], from[at - 1])
		}
	}
}

@(private)
bytes_fill :: proc "contextless" (to: [^]u8, value: u8, count: int) {
	#no_bounds_check {
		block := #simd[16]u8{}
		block = value
		at := 0
		for ; at + 16 <= count; at += 16 {
			intrinsics.unaligned_store((^#simd[16]u8)(to[at:]), block)
		}
		for ; at < count; at += 1 {
			intrinsics.volatile_store(&to[at], value)
		}
	}
}

@(private)
data_drop :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	#no_bounds_check {
		vm.module.data[ip[1].value].bytes = nil
		return #must_tail jumps.at[ip[2].op](vm, ip[2:], fp, memory, size, fuel, jumps, top, held, held_float)
	}
}

// -- Slots --

@(private)
copy_slot :: proc "contextless" ($IS_HELD: bool, $TYPE: Value_Type) -> Handler {
	return proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
		#no_bounds_check {
			value := operand(IS_HELD, TYPE, ip[0].b, fp, held, held_float)
			fp[ip[0].a] = value
			when TYPE == .F64 {
				return #must_tail jumps.at[ip[1].op](vm, ip[1:], fp, memory, size, fuel, jumps, top, held, float_hold(TYPE, value))
			} else {
				return #must_tail jumps.at[ip[1].op](vm, ip[1:], fp, memory, size, fuel, jumps, top, value, held_float)
			}
		}
	}
}

@(private)
constant :: proc "contextless" ($OP: Op) -> Handler {
	return proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
		#no_bounds_check {
			when OP == .Const_Long {
				value := ip[1].value
			} else when OP == .Const_Signed {
				value := u64(i64(i32(ip[0].halves[1])))
			} else {
				value := u64(ip[0].halves[1])
			}
			fp[ip[0].a] = value
			next := ip[2:] if OP == .Const_Long else ip[1:]
			return #must_tail jumps.at[next[0].op](vm, next, fp, memory, size, fuel, jumps, top, value, held_float)
		}
	}
}

@(private)
move :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	#no_bounds_check {
		slots_move(fp, ip[0].a, ip[0].b, ip[0].c)
		return #must_tail jumps.at[ip[1].op](vm, ip[1:], fp, memory, size, fuel, jumps, top, held, held_float)
	}
}

@(private)
slots_move :: #force_inline proc "contextless" (fp: [^]u64, to, from, count: u16) {
	#no_bounds_check {
		for i in 0 ..< int(count) {
			intrinsics.volatile_store(&fp[int(to) + i], fp[int(from) + i])
		}
	}
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#exec-select
@(private)
select :: proc "contextless" ($IS_HELD: bool) -> Handler {
	return proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
		#no_bounds_check {
			condition := u32(operand(IS_HELD, .I32, ip[0].b, fp, held, held_float))
			first, second := fp[ip[0].c], fp[ip[1].value]
			value := first if condition != 0 else second
			fp[ip[0].a] = value
			return #must_tail jumps.at[ip[2].op](vm, ip[2:], fp, memory, size, fuel, jumps, top, value, held_float)
		}
	}
}

@(private)
global :: proc "contextless" ($OP: Op, $IS_HELD: bool) -> Handler {
	return proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
		#no_bounds_check {
			when OP == .Global_Get || OP == .Global_Get_Import {
				value := ip[1].global.value if OP == .Global_Get else vm.module.globals[ip[1].value].value
				fp[ip[0].a] = value
				return #must_tail jumps.at[ip[2].op](vm, ip[2:], fp, memory, size, fuel, jumps, top, value, held_float)
			} else {
				g := ip[1].global if OP == .Global_Set else vm.module.globals[ip[1].value]
				g.value = operand(IS_HELD, .I64, ip[0].b, fp, held, held_float)
				return #must_tail jumps.at[ip[2].op](vm, ip[2:], fp, memory, size, fuel, jumps, top, held, held_float)
			}
		}
	}
}

@(private)
ref_func :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	#no_bounds_check {
		fp[ip[0].a] = u64(uintptr(vm.module.funcs[ip[1].value]))
		return #must_tail jumps.at[ip[2].op](vm, ip[2:], fp, memory, size, fuel, jumps, top, held, held_float)
	}
}

// -- Branches, each of which costs fuel, so that nothing goes on for ever --

@(private)
br :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	#no_bounds_check {
		if fuel <= 0 {
			return #must_tail stop_fuel(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
		}
		next := ip[1 + ip[1].offset:]
		return #must_tail jumps.at[next[0].op](vm, next, fp, memory, size, fuel - 1, jumps, top, held, held_float)
	}
}

@(private)
br_if :: proc "contextless" ($WANT, $IS_HELD: bool) -> Handler {
	return proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
		#no_bounds_check {
			next := ip[2:]
			if (u32(operand(IS_HELD, .I32, ip[0].b, fp, held, held_float)) != 0) == WANT {
				if fuel <= 0 {
					return #must_tail stop_fuel(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
				}
				next = ip[1 + ip[1].offset:]
				return #must_tail jumps.at[next[0].op](vm, next, fp, memory, size, fuel - 1, jumps, top, held, held_float)
			}
			return #must_tail jumps.at[next[0].op](vm, next, fp, memory, size, fuel, jumps, top, held, held_float)
		}
	}
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#exec-br-table
@(private)
br_table :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	#no_bounds_check {
		which := 2 + min(u64(u32(fp[ip[0].b])), ip[1].value)
		if fuel <= 0 {
			return #must_tail stop_fuel(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
		}
		next := ip[int(which) + ip[which].offset:]
		return #must_tail jumps.at[next[0].op](vm, next, fp, memory, size, fuel - 1, jumps, top, held, held_float)
	}
}

// -- Calls --

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#exec-invoke
@(private)
call_own :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	#no_bounds_check {
		f := ip[1].func
		slots := fp[int(ip[0].b):] // without int, the compiler takes the upper half of an u16 for numbers below 0
		if !frame_push(vm, f, ip[2:], fp, slots, fuel, top) {
			return #must_tail stop(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
		}
		return #must_tail jumps.at[f.code[0].op](vm, f.code, slots, memory, size, fuel - 1 - int(f.zeroes / 16), jumps, top[1:], held, held_float)
	}
}

@(private)
frame_push :: #force_inline proc "contextless" (vm: ^Machine, f: ^Func, back: [^]Word, fp, slots: [^]u64, fuel: int, top: [^]Frame) -> bool {
	#no_bounds_check {
		if uintptr(top) >= vm.frames_end || uintptr(slots) + uintptr(f.slots) * size_of(u64) > vm.stack_end || fuel <= 0 {
			vm.trap = .Stack if fuel > 0 else .Fuel
			return false
		}
		top[0].ip, top[0].fp, top[0].func = back, fp, f // only switch_back looks at the module
		from := slots[len(f.type.params):]
		for i in 0 ..< int(f.zeroes) {
			intrinsics.volatile_store(&from[i], 0) // most have few, and a call for that takes longer
		}
		return true
	}
}

// One that is only known now. It may be from outside, or of another module.
@(private)
func_enter :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	#no_bounds_check {
		@(static) back: Word
		back.op = u16(Op.Switch_Back)
		f, top := vm.next, top
		slots := fp[int(ip[0].b):]
		after := ip[3:] if Op(ip[0].op) == .Call_Indirect else ip[2:]
		if f.module == nil {
			vm.fuel = fuel
			depth_set(vm, top)
			vm.trap = f.host(f.user_ptr, slots[:max(len(f.type.params), len(f.type.results))])
			if vm.trap != .None {
				return #must_tail stop(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
			}
			bytes, count := memory_now(vm) // it may have become more
			result := slots[0] if len(f.type.results) > 0 else 0
			return #must_tail jumps.at[after[0].op](vm, after, fp, bytes, count, fuel, jumps, top, result, float_hold(.F64, result))
		}
		if f.module != vm.module { // a frame for the way back, and one for the function
			if uintptr(top[1:]) >= vm.frames_end {
				vm.trap = .Stack
				return #must_tail stop(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
			}
			top[0] = {after, fp, nil, vm.module}
			top = top[1:]
			after = &back
		}
		if !frame_push(vm, f, after, fp, slots, fuel, top) {
			return #must_tail stop(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
		}
		vm.module = f.module
		bytes, count := memory_now(vm)
		return #must_tail jumps.at[f.code[0].op](vm, f.code, slots, bytes, count, fuel - 1 - int(f.zeroes / 16), jumps, top[1:], held, held_float)
	}
}

@(private)
switch_back :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	#no_bounds_check {
		frame := top[-1]
		vm.module = frame.module
		bytes, count := memory_now(vm)
		return #must_tail jumps.at[frame.ip[0].op](vm, frame.ip, frame.fp, bytes, count, fuel, jumps, top[-1:], held, held_float)
	}
}

@(private)
call_import :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	#no_bounds_check {
		vm.next = vm.module.funcs[ip[1].value]
		return #must_tail func_enter(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
	}
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#exec-call-indirect
@(private)
call_indirect :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	#no_bounds_check {
		table := vm.module.tables[ip[2].value]
		at := u32(fp[ip[0].c])
		if at >= table.count {
			vm.trap = .Undefined_Element
			return #must_tail stop(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
		}
		f := (^Func)(uintptr(table.elements[at]))
		if f == nil {
			vm.trap = .Uninitialized_Element
			return #must_tail stop(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
		}
		if !type_equal(f.type, (^Func_Type)(uintptr(ip[1].value))^) {
			vm.trap = .Indirect_Type
			return #must_tail stop(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
		}
		vm.next = f
		return #must_tail func_enter(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
	}
}

// The results go to where the arguments were, which is where the caller wants them. A single one is held as well.
@(private)
return_from :: proc "contextless" ($OP: Op, $IS_HELD: bool) -> Handler {
	return proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
		#no_bounds_check {
			below := top[-1:]
			frame := &below[0]
			next := frame.ip
			when OP == .Return_One {
				value := operand(IS_HELD, .I64, ip[0].b, fp, held, held_float)
				fp[0] = value
				return #must_tail jumps.at[next[0].op](vm, next, frame.fp, memory, size, fuel, jumps, below, value, held_float)
			} else when OP == .Return_One_Float {
				value := operand(IS_HELD, .F64, ip[0].b, fp, held, held_float)
				fp[0] = value
				return #must_tail jumps.at[next[0].op](vm, next, frame.fp, memory, size, fuel, jumps, below, held, float_hold(.F64, value))
			} else {
				when OP == .Return_Many {
					slots_move(fp, 0, ip[0].b, ip[0].c)
				}
				return #must_tail jumps.at[next[0].op](vm, next, frame.fp, memory, size, fuel, jumps, below, held, held_float)
			}
		}
	}
}

// -- Tables: https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#exec-instr-table --

@(private)
table_get :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	#no_bounds_check {
		table, at := vm.module.tables[ip[1].value], u32(fp[ip[0].b])
		if at >= table.count {
			vm.trap = .Table_Bounds
			return #must_tail stop(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
		}
		fp[ip[0].a] = table.elements[at]
		return #must_tail jumps.at[ip[2].op](vm, ip[2:], fp, memory, size, fuel, jumps, top, held, held_float)
	}
}

@(private)
table_set :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	#no_bounds_check {
		table, at := vm.module.tables[ip[1].value], u32(fp[ip[0].b])
		if at >= table.count {
			vm.trap = .Table_Bounds
			return #must_tail stop(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
		}
		table.elements[at] = fp[ip[0].c]
		return #must_tail jumps.at[ip[2].op](vm, ip[2:], fp, memory, size, fuel, jumps, top, held, held_float)
	}
}

@(private)
table_size :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	#no_bounds_check {
		fp[ip[0].a] = u64(vm.module.tables[ip[1].value].count)
		return #must_tail jumps.at[ip[2].op](vm, ip[2:], fp, memory, size, fuel, jumps, top, held, held_float)
	}
}

@(private)
table_grow :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	#no_bounds_check {
		table, value, by := vm.module.tables[ip[1].value], fp[ip[0].b], u32(fp[ip[0].c])
		left := fuel - int(by / 32)
		before := table.count
		if left <= 0 || !table_make_room(table, by) {
			before = max(u32)
		} else {
			table.count += by
			for i in before ..< table.count {
				table.elements[i] = value
			}
		}
		fp[ip[0].a] = u64(before)
		return #must_tail jumps.at[ip[2].op](vm, ip[2:], fp, memory, size, left, jumps, top, held, held_float)
	}
}

// A table that has to move gets twice the room, in what is left of the memory of its module. Where it was is lost.
@(private)
table_make_room :: proc "contextless" (table: ^Table, by: u32) -> bool {
	want := u64(table.count) + u64(by)
	if want > u64(table.most) || table.module == nil {
		return false
	}
	if want <= u64(table.capacity) {
		return true
	}
	arena := &table.module.arena
	room := u64(len(arena.memory) - arena.used) / size_of(u64)
	if want > room {
		return false
	}
	capacity := min(max(want, u64(table.capacity) * 2), room, u64(table.most))
	block := dsa.arena_push(arena, int(capacity) * size_of(u64), align_of(u64))
	if block == nil {
		return false
	}
	elements := ([^]u64)(raw_data(block))
	copy(elements[:table.count], table.elements[:table.count])
	table.elements, table.capacity = elements, u32(capacity)
	return true
}

@(private)
table_fill :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	#no_bounds_check {
		table := vm.module.tables[ip[1].value]
		at, value, count := u64(u32(fp[ip[0].a])), fp[ip[0].b], u64(u32(fp[ip[0].c]))
		left := fuel - int(count / 32)
		if at + count > u64(table.count) {
			vm.trap = .Table_Bounds
			return #must_tail stop(vm, ip, fp, memory, size, left, jumps, top, held, held_float)
		}
		for i in at ..< at + count {
			table.elements[i] = value
		}
		return #must_tail jumps.at[ip[2].op](vm, ip[2:], fp, memory, size, left, jumps, top, held, held_float)
	}
}

// From another table or from a segment
@(private)
table_bulk :: proc "contextless" ($OP: Op) -> Handler {
	return proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
		#no_bounds_check {
			table, other := vm.module.tables[ip[1].halves[0]], ip[1].halves[1]
			to, from, count := u64(u32(fp[ip[0].a])), u64(u32(fp[ip[0].b])), u64(u32(fp[ip[0].c]))
			left := fuel - int(count / 32)
			when OP == .Table_Copy {
				source := vm.module.tables[other]
				refs := source.elements[:source.count]
			} else {
				refs := vm.module.elements[other].refs
			}
			if !table_init(table, refs, to, from, count) {
				vm.trap = .Table_Bounds
				return #must_tail stop(vm, ip, fp, memory, size, left, jumps, top, held, held_float)
			}
			return #must_tail jumps.at[ip[2].op](vm, ip[2:], fp, memory, size, left, jumps, top, held, held_float)
		}
	}
}

@(private)
table_init :: proc "contextless" (table: ^Table, refs: []u64, to, from, count: u64) -> bool {
	if from + count > u64(len(refs)) || to + count > u64(table.count) {
		return false
	}
	if count > 0 {
		bytes_move(([^]u8)(table.elements[to:]), ([^]u8)(raw_data(refs)[from:]), int(count) * size_of(u64))
	}
	return true
}

@(private)
elem_drop :: proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
	#no_bounds_check {
		vm.module.elements[ip[1].value].refs = nil
		return #must_tail jumps.at[ip[2].op](vm, ip[2:], fp, memory, size, fuel, jumps, top, held, held_float)
	}
}

// -- The table of all of them --

@(private)
handlers_fill :: proc "contextless" () {
	h := &g_handlers.at
	if h[Op.Copy] != nil {
		return
	}
	for &handler in h {
		handler = bad // as Unreachable is as well
	}
	h[Op.Copy], h[FIRST + int(Op.Copy)] = copy_slot(false, .I64), copy_slot(true, .I64)
	h[Op.Copy_Float], h[FIRST + int(Op.Copy_Float)] = copy_slot(false, .F64), copy_slot(true, .F64)
	h[Op.Const], h[Op.Const_Signed], h[Op.Const_Long] = constant(.Const), constant(.Const_Signed), constant(.Const_Long)
	h[Op.Br], h[Op.Br_Table] = br, br_table
	h[Op.Br_If], h[FIRST + int(Op.Br_If)] = br_if(true, false), br_if(true, true)
	h[Op.Br_If_Not], h[FIRST + int(Op.Br_If_Not)] = br_if(false, false), br_if(false, true)
	h[Op.Return], h[Op.Return_Many] = return_from(.Return, false), return_from(.Return_Many, false)
	h[Op.Return_One], h[FIRST + int(Op.Return_One)] = return_from(.Return_One, false), return_from(.Return_One, true)
	h[Op.Return_One_Float], h[FIRST + int(Op.Return_One_Float)] = return_from(.Return_One_Float, false), return_from(.Return_One_Float, true)
	h[Op.Call], h[Op.Call_Import], h[Op.Call_Indirect] = call_own, call_import, call_indirect
	h[Op.Select], h[FIRST + int(Op.Select)] = select(false), select(true)
	h[Op.Move], h[Op.Ref_Func] = move, ref_func
	h[Op.Global_Get], h[Op.Global_Get_Import] = global(.Global_Get, false), global(.Global_Get_Import, false)
	h[Op.Global_Set], h[FIRST + int(Op.Global_Set)] = global(.Global_Set, false), global(.Global_Set, true)
	h[Op.Global_Set_Import], h[FIRST + int(Op.Global_Set_Import)] = global(.Global_Set_Import, false), global(.Global_Set_Import, true)
	h[Op.Memory_Size], h[Op.Memory_Grow], h[Op.Data_Drop] = memory_size, memory_grow, data_drop
	h[Op.Memory_Copy], h[Op.Memory_Fill], h[Op.Memory_Init] = memory_bulk(.Memory_Copy), memory_bulk(.Memory_Fill), memory_bulk(.Memory_Init)
	h[Op.Table_Get], h[Op.Table_Set], h[Op.Table_Size], h[Op.Table_Grow], h[Op.Table_Fill] = table_get, table_set, table_size, table_grow, table_fill
	h[Op.Table_Copy], h[Op.Table_Init], h[Op.Elem_Drop] = table_bulk(.Table_Copy), table_bulk(.Table_Init), elem_drop
	h[Op.Switch_Back], h[Op.Finish] = switch_back, finish_run
	memory_fill_form(0)
	memory_fill_form(FAR)
	memory_fill_form(FIXED)
	fill(int(Code.I32_Eq), int(Code.I64_Extend32_S))
	saturate_fill(0, int(More_Code.I64_Trunc_Sat_F64_U))
	fusions_fill()
}

@(private)
memory_fill_form :: proc "contextless" ($FORMED: int) {
	memory_fill_held(FORMED, 0)
	when FORMED != FIXED {
		memory_fill_held(FORMED, FIRST)
	}
	store_fill(FORMED, SECOND)
}

@(private)
memory_fill_held :: proc "contextless" ($FORMED, $HELD: int) {
	h := g_handlers.at[FORMED + HELD:]
	h[Code.I32_Load], h[Code.I64_Load] = load(u32, u32, FORMED, HELD, .I32), load(u64, u64, FORMED, HELD, .I64)
	h[Code.F32_Load], h[Code.F64_Load] = load(u32, u32, FORMED, HELD, .F32), load(u64, u64, FORMED, HELD, .F64)
	h[Code.I32_Load8_S], h[Code.I32_Load8_U] = load(i8, u32, FORMED, HELD, .I32), load(u8, u32, FORMED, HELD, .I32)
	h[Code.I32_Load16_S], h[Code.I32_Load16_U] = load(i16, u32, FORMED, HELD, .I32), load(u16, u32, FORMED, HELD, .I32)
	h[Code.I64_Load8_S], h[Code.I64_Load8_U] = load(i8, i64, FORMED, HELD, .I64), load(u8, u64, FORMED, HELD, .I64)
	h[Code.I64_Load16_S], h[Code.I64_Load16_U] = load(i16, i64, FORMED, HELD, .I64), load(u16, u64, FORMED, HELD, .I64)
	h[Code.I64_Load32_S], h[Code.I64_Load32_U] = load(i32, i64, FORMED, HELD, .I64), load(u32, u64, FORMED, HELD, .I64)
	store_fill(FORMED, HELD)
}

@(private)
store_fill :: proc "contextless" ($FORMED, $HELD: int) {
	h := g_handlers.at[FORMED + HELD:]
	h[Code.I32_Store], h[Code.I64_Store] = store(u32, FORMED, HELD, .I32), store(u64, FORMED, HELD, .I64)
	h[Code.F32_Store], h[Code.F64_Store] = store(u32, FORMED, HELD, .F32), store(u64, FORMED, HELD, .F64)
	h[Code.I32_Store8], h[Code.I32_Store16] = store(u8, FORMED, HELD, .I32), store(u16, FORMED, HELD, .I32)
	h[Code.I64_Store8], h[Code.I64_Store16], h[Code.I64_Store32] = store(u8, FORMED, HELD, .I64), store(u16, FORMED, HELD, .I64), store(u32, FORMED, HELD, .I64)
}

// One for each number from FIRST_CODE to LAST_CODE, which have to be constants, and a loop has none
@(private)
fill :: proc "contextless" ($FIRST_CODE, $LAST_CODE: int) {
	when FIRST_CODE != LAST_CODE {
		MIDDLE :: (FIRST_CODE + LAST_CODE) / 2
		fill(FIRST_CODE, MIDDLE)
		fill(MIDDLE + 1, LAST_CODE)
	} else {
		CODE :: Code(FIRST_CODE)
		IS_F32 :: CODE >= .F32_Eq && CODE <= .F32_Ge || CODE >= .F32_Abs && CODE <= .F32_Copysign
		IS_F64 :: CODE >= .F64_Eq && CODE <= .F64_Ge || CODE >= .F64_Abs && CODE <= .F64_Copysign
		COMPARES :: CODE <= .F64_Ge
		when CODE == .I64_Eqz { // becomes a comparison
		} else when COMPARES || CODE >= .I32_Add && CODE <= .I32_Rotr || CODE >= .I64_Add && CODE <= .I64_Rotr ||
		    CODE >= .F32_Add && CODE <= .F32_Copysign || CODE >= .F64_Add && CODE <= .F64_Copysign {
			FROM :: Value_Type.F32 when IS_F32 else Value_Type.F64 when IS_F64 else Value_Type.I64
			binary_fill(CODE, 0, FROM, COMPARES)
			binary_fill(CODE, FIRST, FROM, COMPARES)
			binary_fill(CODE, SECOND, FROM, COMPARES)
		} else {
			FROM_F32 :: CODE == .I32_Trunc_F32_S || CODE == .I32_Trunc_F32_U || CODE == .I64_Trunc_F32_S || CODE == .I64_Trunc_F32_U || CODE == .F64_Promote_F32
			FROM_F64 :: CODE == .I32_Trunc_F64_S || CODE == .I32_Trunc_F64_U || CODE == .I64_Trunc_F64_S || CODE == .I64_Trunc_F64_U || CODE == .F32_Demote_F64
			FROM :: Value_Type.F32 when IS_F32 || FROM_F32 else Value_Type.F64 when IS_F64 || FROM_F64 else Value_Type.I64
			TO :: Value_Type.F32 when IS_F32 || CODE >= .F32_Convert_I32_S && CODE <= .F32_Demote_F64 else Value_Type.F64 when IS_F64 || CODE >= .F64_Convert_I32_S && CODE <= .F64_Promote_F32 else Value_Type.I64
			g_handlers.at[FIRST_CODE], g_handlers.at[FIRST + FIRST_CODE] = unary(CODE, 0, FROM, TO), unary(CODE, FIRST, FROM, TO)
		}
	}
}

@(private)
binary_fill :: proc "contextless" ($CODE: Code, $HELD: int, $FROM: Value_Type, $COMPARES: bool) {
	TO :: Value_Type.I64 when COMPARES else FROM
	h := g_handlers.at[HELD + int(CODE):]
	h[0] = binary(CODE, 0, HELD, FROM, TO)
	when COMPARES {
		h[BRANCH] = binary_branch(CODE, 0, HELD, true, FROM)
		when FROM != .I64 {
			h[BRANCH_NOT] = binary_branch(CODE, 0, HELD, false, FROM)
		}
	}
	when HELD != SECOND { // the others have a constant there
		h[LONG] = binary(CODE, LONG, HELD, FROM, TO)
		when FROM == .I64 {
			h[SHORT] = binary(CODE, SHORT, HELD, FROM, TO)
		}
		when COMPARES {
			h[BRANCH_LONG] = binary_branch(CODE, LONG, HELD, true, FROM)
			when FROM == .I64 {
				h[BRANCH_SHORT] = binary_branch(CODE, SHORT, HELD, true, FROM)
			} else {
				h[BRANCH_LONG_NOT] = binary_branch(CODE, LONG, HELD, false, FROM)
			}
		}
	}
}

@(private)
saturate_fill :: proc "contextless" ($FIRST, $LAST: int) {
	g_handlers.at[int(Op.Sat_I32_F32_S) + FIRST] = saturate(More_Code(FIRST))
	when FIRST < LAST {
		saturate_fill(FIRST + 1, LAST)
	}
}

// -- What the numbers do: https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#numerics --

@(private)
division_trap :: #force_inline proc "contextless" ($CODE: Code, a, b: u64) -> Trap {
	#partial switch CODE {
	case .I32_Div_S:
		if u32(b) == max(u32) && i32(a) == min(i32) {
			return .Integer_Overflow
		}
		return .Divide_By_Zero if u32(b) == 0 else .None
	case .I64_Div_S:
		if b == max(u64) && i64(a) == min(i64) {
			return .Integer_Overflow
		}
		return .Divide_By_Zero if b == 0 else .None
	case .I32_Div_U, .I32_Rem_S, .I32_Rem_U: return .Divide_By_Zero if u32(b) == 0 else .None
	}
	return .Divide_By_Zero if b == 0 else .None
}

@(private)
binary_value :: #force_inline proc "contextless" ($CODE: Code, a, b: u64) -> u64 {
	when CODE >= .I32_Eq && CODE <= .I32_Ge_U || CODE >= .I32_Add && CODE <= .I32_Rotr {
		x, y := u32(a), u32(b)
		n := y & 31
		#partial switch CODE {
		case .I32_Eq:    return u64(x == y)
		case .I32_Ne:    return u64(x != y)
		case .I32_Lt_S:  return u64(i32(x) < i32(y))
		case .I32_Lt_U:  return u64(x < y)
		case .I32_Gt_S:  return u64(i32(x) > i32(y))
		case .I32_Gt_U:  return u64(x > y)
		case .I32_Le_S:  return u64(i32(x) <= i32(y))
		case .I32_Le_U:  return u64(x <= y)
		case .I32_Ge_S:  return u64(i32(x) >= i32(y))
		case .I32_Ge_U:  return u64(x >= y)
		case .I32_Add:   return u64(x + y)
		case .I32_Sub:   return u64(x - y)
		case .I32_Mul:   return u64(x * y)
		case .I32_Div_S: return u64(u32(i32(x) / i32(y)))
		case .I32_Div_U: return u64(x / y)
		case .I32_Rem_S: return u64(u32(i32(x) % i32(y))) if y != max(u32) else 0 // the smallest one by -1 faults
		case .I32_Rem_U: return u64(x % y)
		case .I32_And:   return u64(x & y)
		case .I32_Or:    return u64(x | y)
		case .I32_Xor:   return u64(x ~ y)
		case .I32_Shl:   return u64(x << n)
		case .I32_Shr_S: return u64(u32(i32(x) >> n))
		case .I32_Shr_U: return u64(x >> n)
		case .I32_Rotl:  return u64(x << n | x >> (-n & 31))
		case .I32_Rotr:  return u64(x >> n | x << (-n & 31))
		}
	} else when CODE >= .I64_Eq && CODE <= .I64_Ge_U || CODE >= .I64_Add && CODE <= .I64_Rotr {
		n := b & 63
		#partial switch CODE {
		case .I64_Eq:    return u64(a == b)
		case .I64_Ne:    return u64(a != b)
		case .I64_Lt_S:  return u64(i64(a) < i64(b))
		case .I64_Lt_U:  return u64(a < b)
		case .I64_Gt_S:  return u64(i64(a) > i64(b))
		case .I64_Gt_U:  return u64(a > b)
		case .I64_Le_S:  return u64(i64(a) <= i64(b))
		case .I64_Le_U:  return u64(a <= b)
		case .I64_Ge_S:  return u64(i64(a) >= i64(b))
		case .I64_Ge_U:  return u64(a >= b)
		case .I64_Add:   return a + b
		case .I64_Sub:   return a - b
		case .I64_Mul:   return a * b
		case .I64_Div_S: return u64(i64(a) / i64(b))
		case .I64_Div_U: return a / b
		case .I64_Rem_S: return u64(i64(a) % i64(b)) if b != max(u64) else 0
		case .I64_Rem_U: return a % b
		case .I64_And:   return a & b
		case .I64_Or:    return a | b
		case .I64_Xor:   return a ~ b
		case .I64_Shl:   return a << n
		case .I64_Shr_S: return u64(i64(a) >> n)
		case .I64_Shr_U: return a >> n
		case .I64_Rotl:  return a << n | a >> (-n & 63)
		case .I64_Rotr:  return a >> n | a << (-n & 63)
		}
	} else when CODE >= .F32_Eq && CODE <= .F32_Ge || CODE >= .F32_Add && CODE <= .F32_Copysign {
		x, y := transmute(f32)u32(a), transmute(f32)u32(b)
		#partial switch CODE {
		case .F32_Eq:       return u64(x == y)
		case .F32_Ne:       return u64(x != y)
		case .F32_Lt:       return u64(x < y)
		case .F32_Gt:       return u64(x > y)
		case .F32_Le:       return u64(x <= y)
		case .F32_Ge:       return u64(x >= y)
		case .F32_Add:      return bits(x + y)
		case .F32_Sub:      return bits(x - y)
		case .F32_Mul:      return bits(x * y)
		case .F32_Div:      return bits(x / y)
		case .F32_Min:      return bits(float_min(x, y))
		case .F32_Max:      return bits(float_max(x, y))
		case .F32_Copysign: return a & 0x7FFF_FFFF | b & 0x8000_0000
		}
	} else {
		x, y := transmute(f64)a, transmute(f64)b
		#partial switch CODE {
		case .F64_Eq:       return u64(x == y)
		case .F64_Ne:       return u64(x != y)
		case .F64_Lt:       return u64(x < y)
		case .F64_Gt:       return u64(x > y)
		case .F64_Le:       return u64(x <= y)
		case .F64_Ge:       return u64(x >= y)
		case .F64_Add:      return bits(x + y)
		case .F64_Sub:      return bits(x - y)
		case .F64_Mul:      return bits(x * y)
		case .F64_Div:      return bits(x / y)
		case .F64_Min:      return bits(float_min(x, y))
		case .F64_Max:      return bits(float_max(x, y))
		case .F64_Copysign: return a &~ (1 << 63) | b & (1 << 63)
		}
	}
	return 0
}

@(private)
unary_value :: #force_inline proc "contextless" ($CODE: Code, a: u64) -> u64 {
	low := u32(a)
	x, y := transmute(f32)low, transmute(f64)a
	#partial switch CODE {
	case .I32_Clz:           return u64(intrinsics.count_leading_zeros(low))
	case .I32_Ctz:           return u64(intrinsics.count_trailing_zeros(low))
	case .I32_Popcnt:        return u64(intrinsics.count_ones(low))
	case .I64_Clz:           return intrinsics.count_leading_zeros(a)
	case .I64_Ctz:           return intrinsics.count_trailing_zeros(a)
	case .I64_Popcnt:        return intrinsics.count_ones(a)
	case .F32_Abs:           return a & 0x7FFF_FFFF // these two are for the bits, also of a NaN
	case .F32_Neg:           return a ~ 0x8000_0000
	case .F32_Ceil:          return bits(float_round(x, math.ceil(x)))
	case .F32_Floor:         return bits(float_round(x, math.floor(x)))
	case .F32_Trunc:         return bits(float_round(x, math.trunc(x)))
	case .F32_Nearest:       return bits(float_nearest(x))
	case .F32_Sqrt:          return bits(intrinsics.sqrt(x))
	case .F64_Abs:           return a &~ (1 << 63)
	case .F64_Neg:           return a ~ (1 << 63)
	case .F64_Ceil:          return bits(float_round(y, math.ceil(y)))
	case .F64_Floor:         return bits(float_round(y, math.floor(y)))
	case .F64_Trunc:         return bits(float_round(y, math.trunc(y)))
	case .F64_Nearest:       return bits(float_nearest(y))
	case .F64_Sqrt:          return bits(intrinsics.sqrt(y))
	case .I32_Wrap_I64:      return u64(low)
	case .I32_Trunc_F32_S:   return u64(u32(i32(x)))
	case .I32_Trunc_F32_U:   return u64(u32(i64(x)))
	case .I32_Trunc_F64_S:   return u64(u32(i32(y)))
	case .I32_Trunc_F64_U:   return u64(u32(i64(y)))
	case .I64_Extend_I32_S:  return u64(i64(i32(low)))
	case .I64_Extend_I32_U:  return u64(low)
	case .I64_Trunc_F32_S:   return u64(i64(x))
	case .I64_Trunc_F32_U:   return u64(x)
	case .I64_Trunc_F64_S:   return u64(i64(y))
	case .I64_Trunc_F64_U:   return u64(y)
	case .F32_Convert_I32_S: return bits(f32(i32(low)))
	case .F32_Convert_I32_U: return bits(f32(low))
	case .F32_Convert_I64_S: return bits(f32(i64(a)))
	case .F32_Convert_I64_U: return bits(f32(a))
	case .F32_Demote_F64:    return bits(f32(y))
	case .F64_Convert_I32_S: return bits(f64(i32(low)))
	case .F64_Convert_I32_U: return bits(f64(low))
	case .F64_Convert_I64_S: return bits(f64(i64(a)))
	case .F64_Convert_I64_U: return bits(f64(a))
	case .F64_Promote_F32:   return bits(f64(x))
	case .I32_Extend8_S:     return u64(u32(i32(i8(low))))
	case .I32_Extend16_S:    return u64(u32(i32(i16(low))))
	case .I64_Extend8_S:     return u64(i64(i8(low)))
	case .I64_Extend16_S:    return u64(i64(i16(low)))
	case .I64_Extend32_S:    return u64(i64(i32(low)))
	}
	return 0
}

@(private)
bits :: proc {
	bits_f32,
	bits_f64,
}

@(private)
bits_f32 :: #force_inline proc "contextless" (x: f32) -> u64 {
	return u64(transmute(u32)x)
}

@(private)
bits_f64 :: #force_inline proc "contextless" (x: f64) -> u64 {
	return transmute(u64)x
}

// A NaN wins, and -0 is below 0. https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#op-fmin
@(private)
float_min :: #force_inline proc "contextless" (x, y: $T) -> T {
	if x == y {
		return x if math.sign_bit(x) else y
	}
	if x != x || y != y {
		return x + y
	}
	return x if x < y else y
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#op-fmax
@(private)
float_max :: #force_inline proc "contextless" (x, y: $T) -> T {
	if x == y {
		return y if math.sign_bit(x) else x
	}
	if x != x || y != y {
		return x + y
	}
	return x if x > y else y
}

// What is left of a NaN has to be a quiet one, which a sum makes of it.
// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#nan-propagation
@(private)
float_round :: #force_inline proc "contextless" (x, rounded: $T) -> T {
	return rounded if x == x else x + x
}

// From the middle to the even one, as sums are rounded anyway: so far up that no fraction fits, and down again.
// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#op-fnearest
@(private)
float_nearest :: #force_inline proc "contextless" (x: $T) -> T {
	UP :: T(1 << 23) when T == f32 else T(1 << 52)
	far := abs(x)
	if !(far < UP) {
		return x if x == x else x + x
	}
	return math.copy_sign(far + UP - UP, x)
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#op-trunc-s
// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#op-trunc-u
@(private)
truncation_trap :: #force_inline proc "contextless" ($CODE: Code, a: u64) -> Trap {
	when CODE == .I32_Trunc_F32_S || CODE == .I32_Trunc_F32_U || CODE == .I64_Trunc_F32_S || CODE == .I64_Trunc_F32_U {
		x := f64(transmute(f32)u32(a)) // which every f32 is exactly
	} else {
		x := transmute(f64)a
	}
	fits: bool
	#partial switch CODE {
	case .I32_Trunc_F32_S, .I32_Trunc_F64_S: fits = x > -(1 << 31) - 1 && x < 1 << 31
	case .I32_Trunc_F32_U, .I32_Trunc_F64_U: fits = x > -1 && x < 1 << 32
	case .I64_Trunc_F32_S, .I64_Trunc_F64_S: fits = x >= -(1 << 63) && x < 1 << 63
	case .I64_Trunc_F32_U, .I64_Trunc_F64_U: fits = x > -1 && x < 1 << 64
	}
	return .None if fits else .Integer_Overflow if x == x else .Bad_Conversion
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#op-trunc-sat-s
// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#op-trunc-sat-u
@(private)
saturated :: #force_inline proc "contextless" ($CODE: More_Code, a: u64) -> u64 {
	when u32(CODE) & 2 == 0 {
		x := f64(transmute(f32)u32(a))
	} else {
		x := transmute(f64)a
	}
	if x != x {
		return 0
	}
	#partial switch CODE {
	case .I32_Trunc_Sat_F32_S, .I32_Trunc_Sat_F64_S:
		return 1 << 31 if x <= -(1 << 31) else u64(u32(max(i32))) if x >= 1 << 31 - 1 else u64(u32(i32(x)))
	case .I32_Trunc_Sat_F32_U, .I32_Trunc_Sat_F64_U:
		return 0 if x <= 0 else u64(max(u32)) if x >= 1 << 32 - 1 else u64(u32(i64(x)))
	case .I64_Trunc_Sat_F32_S, .I64_Trunc_Sat_F64_S:
		return 1 << 63 if x <= -(1 << 63) else 1 << 63 - 1 if x >= 1 << 63 else u64(i64(x))
	}
	return 0 if x <= 0 else max(u64) if x >= 1 << 64 else u64(x)
}
