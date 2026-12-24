#+vet !unused-procedures
/*
Runs WebAssembly modules as the WebAssembly Core Specification has it, Release 2.0 (W3C Candidate Recommendation Draft of
16 June 2025): https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/

What is here is all of 1.0, and of 2.0 the sign extension, the conversions that saturate, several results and block
parameters, references, several tables, and the bulk instructions. What is not here are the vector instructions (v128):
a module that has one is refused as Unsupported. The text format is for other tools.

It is an interpreter. `open` checks a module and turns its functions into instructions of our own, which are data, and
`execute.odin` goes through those. No machine code is ever made: Security 4.1. The module is hostile; the caller owns its
bytes, which stay as they are, and all memory. Services 66
*/
package wasm

import "base:intrinsics"
import "lib:dsa"

PAGE_BYTES         :: 65536 // https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#memory-instances
PAGES_MOST         :: 65536 // https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#valid-memtype
SLOTS_MOST         :: 1 << 16 - 1 // our choice: locals and operands of one function. An instruction names each by 16 bits
CONTROLS_MOST      :: 1 << 14 // our choice: blocks within blocks
TYPES_MOST         :: 1000 // our choice, and that of browsers: parameters of a function, and results
SCRATCH_BYTES      :: (SLOTS_MOST + 1) * size_of(Operand) + CONTROLS_MOST * size_of(Control) + (SLOTS_MOST + 1) + 64 // at the end of the memory, only while `open` runs
MEMORY_BYTES_LEAST :: SCRATCH_BYTES + 64 * 1024

// Why a module cannot be used. `Module.failed_at` says where in its bytes.
Error :: enum u8 {
	None,
	Not_Wasm, // it does not begin like one
	Version, // it is a later one, or a component
	Malformed, // not as the binary format has it
	Type_Mismatch, // an instruction gets something else than it needs
	Bad_Index, // of something that is not there
	Invalid, // some other rule of validation
	Unsupported, // vector instructions, or what came after 2.0
	Too_Large, // more than our choices above allow
	No_Memory, // the caller's
	Import_Missing,
	Import_Type, // what is given for an import is something else
}

error_text :: proc "contextless" (error: Error) -> string {
	@(static, rodata) texts := [Error]string {
		.None           = "",
		.Not_Wasm       = "not a WebAssembly module",
		.Version        = "a WebAssembly component or a version other than 1, which is not supported",
		.Malformed      = "the module is damaged",
		.Type_Mismatch  = "the module is not valid: an instruction gets a wrong type",
		.Bad_Index      = "the module is not valid: it names something that is not there",
		.Invalid        = "the module is not valid",
		.Unsupported    = "the module needs an extension that is not supported, such as SIMD",
		.Too_Large      = "a function of the module is too large",
		.No_Memory      = "there is not enough memory for the module",
		.Import_Missing = "the module needs something that is not there",
		.Import_Type    = "the module needs something in another form than it is there",
	}
	return texts[error]
}

// Why a module was ended while it ran. https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#trap
Trap :: enum u8 {
	None,
	Unreachable,
	Divide_By_Zero,
	Integer_Overflow,
	Bad_Conversion,
	Memory_Bounds,
	Table_Bounds,
	Undefined_Element,
	Uninitialized_Element,
	Indirect_Type,
	Stack,
	Fuel, // it used up what `Machine.fuel` allowed
	Exit, // not a fault: something outside has ended it, such as proc_exit
	Host, // something outside failed
}

trap_text :: proc "contextless" (trap: Trap) -> string {
	@(static, rodata) texts := [Trap]string {
		.None                  = "",
		.Unreachable           = "unreachable",
		.Divide_By_Zero        = "integer divide by zero",
		.Integer_Overflow      = "integer overflow",
		.Bad_Conversion        = "invalid conversion to integer",
		.Memory_Bounds         = "out of bounds memory access",
		.Table_Bounds          = "out of bounds table access",
		.Undefined_Element     = "undefined element",
		.Uninitialized_Element = "uninitialized element",
		.Indirect_Type         = "indirect call type mismatch",
		.Stack                 = "call stack exhausted",
		.Fuel                  = "it ran for too long",
		.Exit                  = "exit",
		.Host                  = "a call to the outside failed",
	}
	return texts[trap]
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#binary-valtype
Value_Type :: enum u8 {
	Unknown    = 0, // of an operand behind an unconditional branch
	Extern_Ref = 0x6F,
	Func_Ref   = 0x70,
	V128       = 0x7B,
	F64        = 0x7C,
	F32        = 0x7D,
	I64        = 0x7E,
	I32        = 0x7F,
}

// Each type is one byte in the module as well, so these point there.
Func_Type :: struct {
	params, results: []Value_Type,
}

/*
A function from outside. `values` begins with its arguments and is where its results go, each in 64 bits: an i32 and an
f32 in the lower half. Anything but .None ends the module.
*/
Host_Proc :: #type proc "contextless" (user_ptr: rawptr, values: []u64) -> Trap

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#function-instances
Func :: struct {
	type:     Func_Type,
	module:   ^Module, // nil: it is from outside
	code:     [^]Word,
	host:     Host_Proc,
	user_ptr: rawptr,
	index:    u32,
	zeroes:   u32, // locals behind the parameters
	slots:    u32, // that all its locals and operands need
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#table-instances
Table :: struct {
	elements:        [^]u64, // null is 0. A function is its ^Func, and anything else what the host says
	count, capacity: u32,
	most:            u32,
	type:            Value_Type,
	module:          ^Module, // whose memory it grows in
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#memory-instances
Memory :: struct {
	bytes: []u8, // all that it can ever have
	pages: u32, // that there are now
	most:  u32, // that its type allows
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#global-instances
Global :: struct {
	value:   u64,
	type:    Value_Type,
	mutable: bool,
}

Kind :: enum u8 { // https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#binary-importdesc
	Func,
	Table,
	Memory,
	Global,
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#syntax-limits
Limits :: struct {
	least, most: u32,
}

/*
What a module needs from outside. Between `open` and `instantiate` the caller sets the pointer for its kind in each of
Module.imports.
*/
Import :: struct {
	module, name: string,
	kind:         Kind,
	value_type:   Value_Type, // of a table or global
	mutable:      bool,
	limits:       Limits, // of a table or memory
	type:         Func_Type,
	func:         ^Func,
	table:        ^Table,
	memory:       ^Memory,
	global:       ^Global,
}

Export :: struct {
	name:  string,
	kind:  Kind,
	index: u32,
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#element-instances
Element_Segment :: struct {
	mode:    Segment_Mode,
	type:    Value_Type,
	exprs:   bool, // each is an expression, and not the index of a function
	table:   u32,
	offset:  int, // where the expression for it is
	at:      int, // where the elements are
	count:   u32,
	refs:    []u64, // empty once it is dropped
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#data-instances
Data_Segment :: struct {
	mode:   Segment_Mode,
	offset: int,
	bytes:  []u8, // empty once it is dropped
}

Segment_Mode :: enum u8 {
	Active,
	Passive,
	Declarative,
}

/*
A module, and all that it has once it is instantiated, which works once. `open` fills it in, whatever it was before. It
belongs to the bytes and the memory from then on, and must not move.
*/
Module :: struct {
	bytes:        []u8,
	arena:        dsa.Arena,
	failed_at:    int,
	types:        []Func_Type,
	imports:      []Import,
	exports:      []Export,
	funcs:        []^Func, // first those from outside
	own_funcs:    []Func,
	tables:       []^Table,
	own_tables:   []Table,
	memory:       ^Memory, // nil: it has none
	own_memory:   Memory,
	globals:      []^Global,
	own_globals:  []Global,
	global_at:    int, // the first of the expressions for those
	elements:     []Element_Segment,
	data:         []Data_Segment,
	data_count:   int, // -1: nobody said
	declared:     []u64, // bits: functions that ref.func can name
	start:        int, // -1: none
	names:        []u8, // the section with them, or nothing
	code_words:   int,
	global_types: []Global, // of all, while it is opened
	table_types:  []Import, // the same
	func_imports: []u32, // where in imports each function is
	has_memory:   bool,
	memory_limits: Limits,
	imported:     [Kind]int,
}

export_find :: proc "contextless" (m: ^Module, name: string, kind: Kind) -> (index: int, ok: bool) {
	for e in m.exports {
		if e.name == name && e.kind == kind {
			return int(e.index), true
		}
	}
	return
}

type_equal :: proc "contextless" (a, b: Func_Type) -> bool {
	return bytes_equal(a.params, b.params) && bytes_equal(a.results, b.results)
}

@(private)
bytes_equal :: proc "contextless" (a, b: []Value_Type) -> bool {
	if len(a) != len(b) {
		return false
	}
	if raw_data(a) == raw_data(b) {
		return true
	}
	for type, i in a {
		if type != b[i] {
			return false
		}
	}
	return true
}

/*
Fills in a module that is open: checks what the caller has given for its imports, makes its tables and globals, and
copies in what it brings along. `memory` is for its own linear memory: all zero, and as much as that may ever grow to.
A function `start` that it may have is only run by `start_run`.
https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#exec-instantiation
*/
instantiate :: proc "contextless" (m: ^Module, memory: []u8) -> (error: Error, trap: Trap) {
	at: [Kind]int
	for &i in m.imports {
		number := at[i.kind]
		at[i.kind] += 1
		there, fits := false, false
		switch i.kind {
		case .Func:
			there = i.func != nil
			if there {
				fits = type_equal(i.func.type, i.type)
				m.funcs[number] = i.func
			}
		case .Table:
			there = i.table != nil
			if there {
				fits = i.table.type == i.value_type && limits_fit(i.limits, i.table.count, i.table.most, max(u32))
				m.tables[number] = i.table
			}
		case .Memory:
			there = i.memory != nil
			if there {
				fits = limits_fit(i.limits, i.memory.pages, i.memory.most, PAGES_MOST)
				m.memory = i.memory
			}
		case .Global:
			there = i.global != nil
			if there {
				fits = i.global.type == i.value_type && i.global.mutable == i.mutable
				m.globals[number] = i.global
			}
		}
		if !there || !fits {
			return .Import_Type if there else .Import_Missing, .None
		}
	}
	if m.has_memory && m.memory == nil {
		if int(m.memory_limits.least) * PAGE_BYTES > len(memory) {
			return .No_Memory, .None
		}
		m.own_memory = {memory, m.memory_limits.least, m.memory_limits.most}
		m.memory = &m.own_memory
	}
	r := Reader{bytes = m.bytes, at = m.global_at}
	for &g in m.own_globals {
		r.at += 2 // its type
		g.value = constant_run(m, &r)
	}
	for &e in m.elements {
		r.at = e.at
		for &ref in e.refs {
			ref = constant_run(m, &r) if e.exprs else u64(uintptr(m.funcs[read_u32(&r)]))
		}
	}
	for &e in m.elements {
		if e.mode == .Active {
			r.at = e.offset
			if !table_init(m.tables[e.table], e.refs, constant_run(m, &r), 0, u64(len(e.refs))) {
				return .None, .Table_Bounds
			}
		}
		if e.mode != .Passive {
			e.refs = nil
		}
	}
	for &d in m.data {
		if d.mode == .Active {
			r.at = d.offset
			to := u64(u32(constant_run(m, &r)))
			if to + u64(len(d.bytes)) > u64(m.memory.pages) * PAGE_BYTES {
				return .None, .Memory_Bounds
			}
			copy(m.memory.bytes[to:], d.bytes)
			d.bytes = nil
		}
	}
	return
}

// Whether something with so many now, and never more than `most`, is what an import asks for.
// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#match-limits
@(private)
limits_fit :: proc "contextless" (want: Limits, count, most, any: u32) -> bool {
	return count >= want.least && (want.most == any || most <= want.most)
}

// The name of a function for people: from the section with names, or as it is exported, or else "".
// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#function-names
func_name :: proc "contextless" (m: ^Module, index: u32) -> string {
	r := Reader{bytes = m.names}
	for !r.failed && r.at < len(r.bytes) {
		id, size := read_byte(&r), int(read_u32(&r))
		if id != 1 { // https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#binary-funcnamesec
			r.at = min(r.at + size, len(r.bytes))
			continue
		}
		count := read_u32(&r)
		for _ in 0 ..< count {
			number := read_u32(&r)
			name := read_name(&r)
			if r.failed {
				break
			}
			if number == index {
				return name
			}
		}
		break
	}
	for e in m.exports {
		if e.kind == .Func && e.index == index {
			return e.name
		}
	}
	return ""
}

// -- Running it --

Frame :: struct {
	ip:     [^]Word, // where to go on, and with which slots
	fp:     [^]u64,
	func:   ^Func, // the one that was called
	module: ^Module, // of the caller, if that is another one
}

// What runs functions, one at a time. The caller owns the memory for both stacks, and can use it for many modules.
Machine :: struct {
	stack:  []u64,
	frames: []Frame,
	fuel:   int, // how many branches and calls there may be. It counts down
	depth:  int, // of the calls, which stays as it was when there is a trap. See trace_next
	module: ^Module,
	next:   ^Func, // that is about to be called
	trap:   Trap,
	stack_end, frames_end: uintptr, // the first address behind each, while it runs
}

// Runs the function `start`, if the module has one.
start_run :: proc "contextless" (vm: ^Machine, m: ^Module) -> Trap {
	return call(vm, m.funcs[m.start], nil) if m.start >= 0 else .None
}

/*
Calls a function. `values` begins with its arguments, has room for its results, and is as a Host_Proc has it. A function
from outside must not call this again for the same machine.
*/
call :: proc "contextless" (vm: ^Machine, f: ^Func, values: []u64) -> Trap {
	vm.depth = 0
	count := max(len(f.type.params), len(f.type.results))
	if count > len(values) || count > len(vm.stack) {
		return .Host
	}
	if f.module == nil {
		return f.host(f.user_ptr, values)
	}
	copy(vm.stack, values[:len(f.type.params)])
	vm.trap = .None
	trap := machine_run(vm, f)
	if trap == .None {
		copy(values, vm.stack[:len(f.type.results)])
	}
	return trap
}

// The functions that were running when there was a trap, the innermost first. Start with `at` 0.
trace_next :: proc "contextless" (vm: ^Machine, at: ^int) -> (f: ^Func, ok: bool) {
	for at^ < vm.depth {
		at^ += 1
		if f = vm.frames[vm.depth - at^].func; f != nil {
			return f, true
		}
	}
	return
}

// -- Reading bytes: what is not there is 0, and `failed` says so --

@(private)
Reader :: struct {
	bytes:  []u8,
	at:     int,
	failed: bool,
}

@(private)
read_byte :: #force_inline proc "contextless" (r: ^Reader) -> u8 {
	if r.at >= len(r.bytes) {
		r.failed = true
		return 0
	}
	r.at += 1
	#no_bounds_check return r.bytes[r.at - 1]
}

// LEB128, which must neither be longer than its type needs nor have bits that do not fit there.
// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#integers
@(private)
read_u32 :: proc "contextless" (r: ^Reader) -> (value: u32) {
	for shift := uint(0); shift < 35; shift += 7 {
		byte := read_byte(r)
		if shift == 28 && byte > 0x0F {
			break
		}
		value |= u32(byte & 0x7F) << shift
		if byte < 0x80 {
			return
		}
	}
	r.failed = true
	return 0
}

@(private)
read_signed :: proc "contextless" (r: ^Reader, $BITS: uint) -> i64 {
	value := u64(0)
	for shift := uint(0); shift < BITS; shift += 7 {
		byte := read_byte(r)
		value |= u64(byte & 0x7F) << shift
		if left := BITS - shift; left < 7 { // the rest has to be the sign
			rest := i8(byte << 1) >> left // of 7 bits, all from the sign on
			if byte >= 0x80 || (rest != 0 && rest != -1) {
				break
			}
		}
		if byte < 0x80 {
			if top := shift + 7; top < 64 {
				return i64(value << (64 - top)) >> (64 - top)
			}
			return i64(value)
		}
	}
	r.failed = true
	return 0
}

@(private)
read_bytes :: proc "contextless" (r: ^Reader, count: int) -> []u8 {
	if count > len(r.bytes) - r.at {
		r.failed = true
		return nil
	}
	r.at += count
	return r.bytes[r.at - count:r.at]
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#binary-utf8
@(private)
read_name :: proc "contextless" (r: ^Reader) -> string {
	bytes := read_bytes(r, int(read_u32(r)))
	for i := 0; i < len(bytes); {
		first := bytes[i]
		more, least := 0, u32(0)
		switch first {
		case 0 ..= 0x7F:
		case 0xC2 ..= 0xDF: more, least = 1, 0x80
		case 0xE0 ..= 0xEF: more, least = 2, 0x800
		case 0xF0 ..= 0xF4: more, least = 3, 0x10000
		case:
			r.failed = true
			return ""
		}
		value := u32(first) & (0x7F >> uint(more + 1 if more > 0 else 0))
		for j in 1 ..= more {
			if i + j >= len(bytes) || bytes[i + j] & 0xC0 != 0x80 {
				r.failed = true
				return ""
			}
			value = value << 6 | u32(bytes[i + j] & 0x3F)
		}
		if value < least || value > 0x10FFFF || (value >= 0xD800 && value < 0xE000) {
			r.failed = true
			return ""
		}
		i += 1 + more
	}
	return string(bytes)
}

@(private)
read_float :: proc "contextless" (r: ^Reader, $T: typeid) -> u64 {
	bytes := read_bytes(r, size_of(T))
	return u64(intrinsics.unaligned_load((^T)(raw_data(bytes)))) if bytes != nil else 0
}
