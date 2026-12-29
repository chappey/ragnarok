package wasm

import "base:intrinsics"
import "lib:checksum"
import "lib:dsa"

/*
The binary format, section by section: https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#binary-module
What each section says is checked as it is read, so that nothing behind `open` has to doubt an index again.
*/

@(private)
MAGIC :: 0x6D736100 // "\0asm". https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#binary-magic

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#sections
@(private)
Section :: enum u8 {
	Custom,
	Type,
	Import,
	Function,
	Table,
	Memory,
	Global,
	Export,
	Start,
	Element,
	Code,
	Data,
	Data_Count,
}

/*
Reads and checks a module. All of `memory` is its own from then on: about eight times as much as its code takes, and
never less than MEMORY_BYTES_LEAST.
*/
open :: proc "contextless" (m: ^Module, bytes, memory: []u8) -> Error {
	handlers_fill()
	intrinsics.mem_zero(m, size_of(Module))
	m.bytes, m.start, m.data_count = bytes, -1, -1
	if len(memory) < MEMORY_BYTES_LEAST {
		return .No_Memory
	}
	// The end of it is for what only `open` needs.
	m.arena.memory = memory[:len(memory) - SCRATCH_BYTES]
	r := Reader{bytes = bytes}
	error := module_read(m, &r, memory[len(memory) - SCRATCH_BYTES:])
	if error == .None && r.failed {
		error = .Malformed
	}
	if error != .None {
		m.failed_at = max(m.failed_at, r.at)
	}
	m.arena.memory = memory
	return error
}

@(private)
push :: proc "contextless" (m: ^Module, $T: typeid, count: int) -> (items: []T, error: Error) {
	if count == 0 {
		return
	}
	if count > len(m.arena.memory) / size_of(T) {
		return nil, .No_Memory
	}
	block := dsa.arena_push(&m.arena, count * size_of(T), max(align_of(T), 1))
	if block == nil {
		return nil, .No_Memory
	}
	return ([^]T)(raw_data(block))[:count], .None
}

@(private)
read_fixed_u32 :: proc "contextless" (r: ^Reader) -> u32 {
	bytes := read_bytes(r, 4)
	return u32(intrinsics.unaligned_load((^u32le)(raw_data(bytes)))) if bytes != nil else 0
}

@(private)
module_read :: proc "contextless" (m: ^Module, r: ^Reader, scratch: []u8) -> Error {
	if read_fixed_u32(r) != MAGIC || r.failed {
		return .Not_Wasm
	}
	if read_fixed_u32(r) != 1 || r.failed { // https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#binary-version
		return .Version
	}
	functions: []u32 // the types of our own
	bodies, spaces := false, false
	last := 0
	for r.at < len(r.bytes) {
		id := read_byte(r)
		size := int(read_u32(r))
		if r.failed || size > len(r.bytes) - r.at || id > u8(max(Section)) {
			return .Malformed
		}
		section := Section(id)
		end := r.at + size
		// Each comes once and in this order, but DataCount comes before Code, and Custom anywhere.
		if section != .Custom {
			@(static, rodata) order := [Section]int{.Custom = 0, .Type = 1, .Import = 2, .Function = 3, .Table = 4, .Memory = 5, .Global = 6, .Export = 7, .Start = 8, .Element = 9, .Data_Count = 10, .Code = 11, .Data = 12}
			if order[section] <= last {
				return .Malformed
			}
			last = order[section]
		}
		inside := Reader{bytes = r.bytes[:end], at = r.at}
		error := Error.None
		if section > .Import && !spaces {
			spaces = true
			error = spaces_make(m)
		}
		if error == .None {
			switch section {
			case .Custom:     custom_read(m, &inside)
			case .Type:       error = types_read(m, &inside)
			case .Import:     error = imports_read(m, &inside)
			case .Function:   functions, error = functions_read(m, &inside)
			case .Table:      error = tables_read(m, &inside)
			case .Memory:     error = memories_read(m, &inside)
			case .Global:     error = globals_read(m, &inside)
			case .Export:     error = exports_read(m, &inside)
			case .Start:      error = start_read(m, &inside)
			case .Element:    error = elements_read(m, &inside)
			case .Data_Count: m.data_count = int(read_u32(&inside))
			case .Code:
				bodies = true
				error = code_read(m, &inside, scratch)
			case .Data: error = data_read(m, &inside)
			}
		}
		if error != .None || inside.failed || (section != .Custom && inside.at != end) {
			r.at = inside.at
			return error if error != .None && !inside.failed else .Malformed
		}
		r.at = end
	}
	if len(functions) > 0 && !bodies || (m.data_count > 0 && len(m.data) == 0) {
		return .Malformed
	}
	return .None if spaces else spaces_make(m)
}

// Only the names are of any use here. https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#custom-section
@(private)
custom_read :: proc "contextless" (m: ^Module, r: ^Reader) {
	if read_name(r) == "name" && !r.failed {
		m.names = r.bytes[r.at:]
	}
}

// How many follow. Each takes at least one byte, so a wrong number does not cost much memory.
@(private)
read_count :: proc "contextless" (r: ^Reader) -> int {
	count := int(read_u32(r))
	if count > len(r.bytes) - r.at {
		r.failed = true
		return 0
	}
	return count
}

@(private)
is_reference :: proc "contextless" (type: Value_Type) -> bool {
	class := type_class(type)
	return class == .Func_Ref || class == .Extern_Ref
}

@(private)
read_value_type :: proc "contextless" (m: ^Module, r: ^Reader) -> (type: Value_Type, error: Error) {
	byte := read_byte(r)
	if byte == REF_NULL || byte == REF {
		return read_heap_type(m, r, byte == REF_NULL)
	}
	type = Value_Type(byte)
	#partial switch type {
	case .I32, .I64, .F32, .F64, .Func_Ref, .Extern_Ref: return
	case .V128: return .Unknown, .Unsupported
	}
	return .Unknown, .Malformed
}

// https://webassembly.github.io/spec/core/binary/types.html#reference-types
@(private) REF_NULL :: 0x63
@(private) REF      :: 0x64

@(private)
read_reference_type :: proc "contextless" (m: ^Module, r: ^Reader) -> (type: Value_Type, error: Error) {
	type, error = read_value_type(m, r)
	if error == .Unsupported || error == .None && !is_reference(type) {
		return .Unknown, .Malformed
	}
	return
}

// What a reference refers to: any function, anything from outside, or functions of one type.
// https://webassembly.github.io/spec/core/binary/types.html#heap-types
@(private)
read_heap_type :: proc "contextless" (m: ^Module, r: ^Reader, nullable: bool) -> (type: Value_Type, error: Error) {
	switch value := read_signed(r, 33); {
	case r.failed:                   return .Unknown, .Malformed
	case value >= i64(len(m.types)): return .Unknown, .Bad_Index
	case value >= 0:                 type = type_with_index(.Func_Ref, int(m.type_firsts[value]))
	case value == i64(Value_Type.Func_Ref) - 0x80:   type = .Func_Ref
	case value == i64(Value_Type.Extern_Ref) - 0x80: type = .Extern_Ref
	case:                            return .Unknown, .Malformed
	}
	return type if nullable else Value_Type(u32(type) | NOT_NULL), .None
}

// The number of a type of functions
@(private)
read_type_index :: proc "contextless" (m: ^Module, r: ^Reader) -> (index: u32, error: Error) {
	index = read_u32(r)
	if int(index) >= len(m.types) {
		return 0, .Bad_Index
	}
	return m.type_firsts[index], .None
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#type-section
@(private)
types_read :: proc "contextless" (m: ^Module, r: ^Reader) -> Error {
	count := read_count(r)
	if count > INDICES {
		return .Too_Large
	}
	types := push(m, Func_Type, count) or_return
	m.type_firsts = push(m, u32, count) or_return
	for &type, i in types {
		m.types, m.type_firsts[i] = types[:i + 1], u32(i) // it can name itself and those before it
		if read_byte(r) != 0x60 {
			return .Malformed if !r.failed else .None
		}
		type.params = read_types(m, r) or_return
		type.results = read_types(m, r) or_return
	}
	return types_unite(m)
}

@(private)
read_types :: proc "contextless" (m: ^Module, r: ^Reader) -> (types: []Value_Type, error: Error) {
	count := read_count(r)
	if count > TYPES_MOST {
		return nil, .Too_Large
	}
	types = push(m, Value_Type, count) or_return
	for &type in types {
		type = read_value_type(m, r) or_return
	}
	return
}

// Finds the types that are equal, and has everything name the first of those. Then two are equal if their numbers are.
// They are put into a table as in names_differ.
// https://webassembly.github.io/spec/core/valid/conventions.html#aux-roll-deftype
@(private)
types_unite :: proc "contextless" (m: ^Module) -> (error: Error) {
	temp := dsa.arena_temp_begin(&m.arena)
	defer dsa.arena_temp_end(temp)
	size := 16
	for size < len(m.types) * 2 {
		size *= 2
	}
	table := push(m, u32, size) or_return
	next: for &type, i in m.types {
		hash := checksum.FNV32
		lists := [2][]Value_Type{type.params, type.results}
		for list in lists {
			for &item in list {
				hashed := item
				if index := type_index(item); index == i { // its own number, which is another one in an equal type
					hashed = type_with_index(item, -1)
				} else if index >= 0 {
					item = type_with_index(item, int(m.type_firsts[index]))
					hashed = item
				}
				hash = checksum.fnv32a(string(([^]u8)(&hashed)[:size_of(hashed)]), hash)
			}
			hash = checksum.fnv32a("|", hash)
		}
		at := int(hash) & (size - 1)
		for tries := 0; table[at] != 0; tries += 1 {
			first, budget := int(table[at] - 1), 0
			if func_type_equal(type, m.types[first], m, m, i, first, &budget) {
				type, m.type_firsts[i] = m.types[first], u32(first)
				continue next
			}
			if tries == 4096 { // our choice, as there
				return .Too_Large
			}
			at = (at + 1) & (size - 1)
		}
		table[at] = u32(i + 1)
	}
	return
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#binary-limits
@(private)
read_limits :: proc "contextless" (r: ^Reader, any: u32) -> (limits: Limits, error: Error) {
	flag := read_byte(r)
	if flag > 1 {
		return {}, .Malformed
	}
	limits = {read_u32(r), any}
	if flag == 1 {
		limits.most = read_u32(r)
	}
	if limits.least > limits.most || limits.most > any {
		return {}, .Invalid if !r.failed else .Malformed
	}
	return
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#binary-globaltype
@(private)
read_global_type :: proc "contextless" (m: ^Module, r: ^Reader) -> (g: Global, error: Error) {
	g.module, g.type = m, read_value_type(m, r) or_return
	mutable := read_byte(r)
	g.mutable = mutable == 1
	return g, .Malformed if mutable > 1 else .None
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#import-section
@(private)
imports_read :: proc "contextless" (m: ^Module, r: ^Reader) -> Error {
	m.imports = push(m, Import, read_count(r)) or_return
	for &i in m.imports {
		i.module, i.name = read_name(r), read_name(r)
		kind := read_byte(r)
		if kind > u8(max(Kind)) {
			return .Malformed
		}
		i.kind = Kind(kind)
		m.imported[i.kind] += 1
		switch i.kind {
		case .Func:
			i.type_index = read_type_index(m, r) or_return
			i.type = m.types[i.type_index]
		case .Table:
			i.value_type = read_reference_type(m, r) or_return
			i.limits = read_limits(r, max(u32)) or_return
		case .Memory:
			i.limits = read_limits(r, PAGES_MOST) or_return
			if m.has_memory {
				return .Invalid
			}
			m.has_memory = true
		case .Global:
			g := read_global_type(m, r) or_return
			i.value_type, i.mutable = g.type, g.mutable
		}
		if r.failed {
			return .Malformed
		}
	}
	return .None
}

// The functions from outside and our own share their numbers, and so do tables and globals.
// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#binary-index
@(private)
spaces_make :: proc "contextless" (m: ^Module) -> (error: Error) {
	functions_make(m, 0) or_return
	m.table_types = push(m, Import, m.imported[.Table]) or_return
	m.tables = push(m, ^Table, m.imported[.Table]) or_return
	m.global_types = push(m, Global, m.imported[.Global]) or_return
	m.globals = push(m, ^Global, m.imported[.Global]) or_return
	m.func_imports = push(m, u32, m.imported[.Func]) or_return
	funcs, tables, globals := 0, 0, 0
	for i, number in m.imports {
		#partial switch i.kind {
		case .Func:
			m.func_imports[funcs] = u32(number)
			funcs += 1
		case .Table:
			m.table_types[tables] = i
			tables += 1
		case .Global:
			m.global_types[globals] = {type = i.value_type, mutable = i.mutable}
			globals += 1
		}
	}
	return
}

@(private)
functions_make :: proc "contextless" (m: ^Module, own: int) -> (error: Error) {
	from := m.imported[.Func]
	m.funcs = push(m, ^Func, from + own) or_return
	m.own_funcs = push(m, Func, own) or_return
	m.declared = push(m, u64, (from + own + 63) / 64) or_return
	for &f, i in m.own_funcs {
		f.module, f.index = m, u32(from + i)
		m.funcs[from + i] = &f
	}
	return
}

@(private)
func_type :: proc "contextless" (m: ^Module, index: int) -> Func_Type {
	own := index - m.imported[.Func]
	return m.own_funcs[own].type if own >= 0 else m.imports[m.func_imports[index]].type
}

@(private)
func_type_index :: proc "contextless" (m: ^Module, index: int) -> u32 {
	own := index - m.imported[.Func]
	return m.own_funcs[own].type_index if own >= 0 else m.imports[m.func_imports[index]].type_index
}

// What ref.func gives. https://webassembly.github.io/spec/core/valid/instructions.html#valid-ref-func
@(private)
func_reference :: proc "contextless" (m: ^Module, index: int) -> Value_Type {
	return Value_Type(u32(type_with_index(.Func_Ref, int(func_type_index(m, index)))) | NOT_NULL)
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#function-section
@(private)
functions_read :: proc "contextless" (m: ^Module, r: ^Reader) -> (types: []u32, error: Error) {
	count := read_count(r)
	functions_make(m, count) or_return
	types = push(m, u32, count) or_return
	for &type, i in types {
		type = read_type_index(m, r) or_return
		m.own_funcs[i].type, m.own_funcs[i].type_index = m.types[type], type
	}
	return
}

// `filled`: an expression follows for what each element begins as, which is of 3.0. Otherwise they begin as null.
// https://webassembly.github.io/spec/core/binary/modules.html#table-section
@(private)
read_table_type :: proc "contextless" (m: ^Module, r: ^Reader) -> (type: Value_Type, limits: Limits, filled: bool, error: Error) {
	if r.at < len(r.bytes) && r.bytes[r.at] == 0x40 {
		filled = true
		r.at += 1
		if read_byte(r) != 0 {
			error = .Malformed
			return
		}
	}
	type = read_reference_type(m, r) or_return
	limits = read_limits(r, max(u32)) or_return
	return
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#table-section
@(private)
tables_read :: proc "contextless" (m: ^Module, r: ^Reader) -> Error {
	count, from := read_count(r), m.imported[.Table]
	types := push(m, Import, from + count) or_return
	copy(types, m.table_types)
	m.table_types = types
	m.tables = push(m, ^Table, from + count) or_return
	m.own_tables = push(m, Table, count) or_return
	m.table_at = r.at
	for &t, i in m.own_tables {
		type, limits, filled := read_table_type(m, r) or_return
		if filled {
			constant_read(m, r, type) or_return // which only sees the globals from outside, as ours come later
		} else if u32(type) & NOT_NULL != 0 {
			return .Type_Mismatch
		}
		types[from + i].value_type = type
		elements := push(m, u64, int(limits.least)) or_return
		t = {raw_data(elements), limits.least, limits.least, limits.most, type, m}
		m.tables[from + i] = &t
	}
	return .None
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#memory-section
@(private)
memories_read :: proc "contextless" (m: ^Module, r: ^Reader) -> (error: Error) {
	count := read_count(r)
	if count > 1 || (count == 1 && m.has_memory) { // https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#valid-module
		return .Invalid
	}
	if count == 1 {
		m.has_memory = true
		m.memory_limits = read_limits(r, PAGES_MOST) or_return
	}
	return
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#global-section
@(private)
globals_read :: proc "contextless" (m: ^Module, r: ^Reader) -> Error {
	count, from := read_count(r), m.imported[.Global]
	types := push(m, Global, from + count) or_return
	copy(types, m.global_types)
	m.globals = push(m, ^Global, from + count) or_return
	m.own_globals = push(m, Global, count) or_return
	m.global_at = r.at
	for &g, i in m.own_globals {
		g = read_global_type(m, r) or_return
		m.global_types = types[:from + i] // it only sees those before it
		constant_read(m, r, g.type) or_return
		types[from + i] = g
		m.globals[from + i] = &g
	}
	m.global_types = types
	return .None
}

@(private)
CONSTANTS_MOST :: 64 // our choice: operands that wait at a time in an expression that is constant

/*
Checks that an expression is constant, so that its value is known before anything runs, and has the type `want`. That it
can add, subtract and multiply, and name our own globals, is of 3.0.
https://webassembly.github.io/spec/core/valid/instructions.html#constant-expressions
*/
@(private)
constant_read :: proc "contextless" (m: ^Module, r: ^Reader, want: Value_Type) -> Error {
	types: [CONSTANTS_MOST]Value_Type
	count := 0
	for {
		code := Code(read_byte(r))
		if r.failed {
			return .Malformed
		}
		now: Value_Type
		#partial switch code {
		case .End: return .None if count == 1 && type_matches(types[0], want) else .Type_Mismatch
		case .I32_Const:
			read_signed(r, 32)
			now = .I32
		case .I64_Const:
			read_signed(r, 64)
			now = .I64
		case .F32_Const:
			read_float(r, u32)
			now = .F32
		case .F64_Const:
			read_float(r, u64)
			now = .F64
		case .Ref_Null: now = read_heap_type(m, r, true) or_return
		case .Ref_Func:
			index := read_u32(r)
			if int(index) >= len(m.funcs) {
				return .Bad_Index
			}
			m.declared[index / 64] |= 1 << (index % 64)
			now = func_reference(m, int(index))
		case .Global_Get:
			index := read_u32(r)
			if int(index) >= len(m.global_types) {
				return .Bad_Index
			}
			g := m.global_types[index]
			if g.mutable {
				return .Invalid
			}
			now = g.type
		case .I32_Add, .I32_Sub, .I32_Mul, .I64_Add, .I64_Sub, .I64_Mul:
			now = .I32 if code <= .I32_Mul else .I64
			if count < 2 || types[count - 2] != now || types[count - 1] != now {
				return .Type_Mismatch
			}
			count -= 2
		case .Vector: return .Unsupported
		case: return .Invalid if code_is_known(code) else .Malformed
		}
		if count == len(types) {
			return .Too_Large
		}
		types[count] = now
		count += 1
	}
}

// Works out what constant_read has checked.
@(private)
constant_run :: proc "contextless" (m: ^Module, r: ^Reader) -> u64 {
	values: [CONSTANTS_MOST]u64 = ---
	count := 0
	for {
		value: u64
		#partial switch code := Code(read_byte(r)); code {
		case .I32_Const:  value = u64(u32(read_signed(r, 32)))
		case .I64_Const:  value = u64(read_signed(r, 64))
		case .F32_Const:  value = read_float(r, u32)
		case .F64_Const:  value = read_float(r, u64)
		case .Ref_Null:   read_signed(r, 33)
		case .Ref_Func:   value = u64(uintptr(m.funcs[read_u32(r)]))
		case .Global_Get: value = m.globals[read_u32(r)].value
		case .I32_Add, .I32_Sub, .I32_Mul, .I64_Add, .I64_Sub, .I64_Mul:
			count -= 2
			a, b := values[count], values[count + 1]
			#partial switch code {
			case .I32_Add, .I64_Add: value = a + b
			case .I32_Sub, .I64_Sub: value = a - b
			case:                    value = a * b
			}
			if code <= .I32_Mul { // the lower half of it is the same as in 32 bits
				value = u64(u32(value))
			}
		case: return values[0]
		}
		values[count] = value
		count += 1
	}
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#export-section
@(private)
exports_read :: proc "contextless" (m: ^Module, r: ^Reader) -> Error {
	m.exports = push(m, Export, read_count(r)) or_return
	for &e in m.exports {
		e.name = read_name(r)
		kind := read_byte(r)
		if kind > u8(max(Kind)) {
			return .Malformed
		}
		e.kind, e.index = Kind(kind), read_u32(r)
		if r.failed {
			return .Malformed
		}
		most: int
		switch e.kind {
		case .Func:   most = len(m.funcs)
		case .Table:  most = len(m.table_types)
		case .Memory: most = int(m.has_memory)
		case .Global: most = len(m.global_types)
		}
		if int(e.index) >= most {
			return .Bad_Index
		}
		if e.kind == .Func {
			m.declared[e.index / 64] |= 1 << (e.index % 64)
		}
	}
	return names_differ(m)
}

// No two have the same name. They are put into a table by their names, which is only there meanwhile.
@(private)
names_differ :: proc "contextless" (m: ^Module) -> (error: Error) {
	temp := dsa.arena_temp_begin(&m.arena)
	defer dsa.arena_temp_end(temp)
	size := 16
	for size < len(m.exports) * 2 {
		size *= 2
	}
	table := push(m, u32, size) or_return
	for e, i in m.exports {
		hash := checksum.fnv32a(e.name)
		at := int(hash) & (size - 1)
		for tries := 0; table[at] != 0; tries += 1 {
			if m.exports[table[at] - 1].name == e.name {
				return .Invalid
			}
			if tries == 4096 { // our choice: only names that somebody has looked for get there
				return .Too_Large
			}
			at = (at + 1) & (size - 1)
		}
		table[at] = u32(i + 1)
	}
	return
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#start-section
@(private)
start_read :: proc "contextless" (m: ^Module, r: ^Reader) -> Error {
	m.start = int(read_u32(r))
	if m.start >= len(m.funcs) {
		return .Bad_Index
	}
	type := func_type(m, m.start)
	return .None if len(type.params) == 0 && len(type.results) == 0 else .Type_Mismatch
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#element-section
@(private)
elements_read :: proc "contextless" (m: ^Module, r: ^Reader) -> Error {
	m.elements = push(m, Element_Segment, read_count(r)) or_return
	for &e in m.elements {
		flags := read_u32(r)
		if flags > 7 {
			return .Malformed
		}
		e.exprs = flags & 4 != 0
		e.type = .Func_Ref if e.exprs else Value_Type(u32(Value_Type.Func_Ref) | NOT_NULL)
		if flags & 1 != 0 {
			e.mode = .Declarative if flags & 2 != 0 else .Passive
		} else {
			e.table = read_u32(r) if flags & 2 != 0 else 0
			if int(e.table) >= len(m.table_types) {
				return .Bad_Index if !r.failed else .Malformed
			}
			e.offset = r.at
			constant_read(m, r, .I32) or_return
		}
		if flags & 3 != 0 {
			if e.exprs {
				e.type = read_reference_type(m, r) or_return
			} else if read_byte(r) != 0 { // https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#binary-elemkind
				return .Malformed
			}
		}
		if e.mode == .Active && !type_matches(e.type, m.table_types[e.table].value_type) {
			return .Type_Mismatch
		}
		e.count = u32(read_count(r))
		e.at = r.at
		for _ in 0 ..< e.count {
			if e.exprs {
				constant_read(m, r, e.type) or_return
				continue
			}
			index := read_u32(r)
			if r.failed {
				return .Malformed
			}
			if int(index) >= len(m.funcs) {
				return .Bad_Index
			}
			m.declared[index / 64] |= 1 << (index % 64)
		}
		e.refs = push(m, u64, int(e.count)) or_return
	}
	return .None
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#data-section
@(private)
data_read :: proc "contextless" (m: ^Module, r: ^Reader) -> Error {
	count := read_count(r)
	if m.data_count >= 0 && m.data_count != count {
		return .Malformed
	}
	m.data = push(m, Data_Segment, count) or_return
	for &d in m.data {
		flags := read_u32(r)
		if flags > 2 {
			return .Malformed
		}
		if flags == 1 {
			d.mode = .Passive
		} else {
			if index := read_u32(r) if flags == 2 else 0; index != 0 || !m.has_memory {
				return .Bad_Index if !r.failed else .Malformed
			}
			d.offset = r.at
			constant_read(m, r, .I32) or_return
		}
		d.bytes = read_bytes(r, int(read_u32(r)))
	}
	return .None
}

/*
The functions: each is checked and turned into our own instructions in one go, see `translate.odin`.
https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#code-section
*/
@(private)
code_read :: proc "contextless" (m: ^Module, r: ^Reader, scratch: []u8) -> Error {
	if read_count(r) != len(m.own_funcs) || r.failed {
		return .Malformed
	}
	arena := dsa.Arena{memory = scratch}
	t := Translator{
		m        = m,
		operands = ([^]Operand)(raw_data(dsa.arena_reserve(&arena, (SLOTS_MOST + 1) * size_of(Operand), align_of(Operand)))),
		controls = ([^]Control)(raw_data(dsa.arena_reserve(&arena, CONTROLS_MOST * size_of(Control), align_of(Control)))),
		locals   = ([^]Value_Type)(raw_data(dsa.arena_reserve(&arena, (SLOTS_MOST + 1) * size_of(Value_Type), align_of(Value_Type)))),
		singles  = ([^]Value_Type)(raw_data(dsa.arena_reserve(&arena, (CONTROLS_MOST + 1) * size_of(Value_Type), align_of(Value_Type)))),
		sets     = ([^]u16)(raw_data(dsa.arena_reserve(&arena, (SLOTS_MOST + 1) * size_of(u16), align_of(u16)))),
	}
	m.arena.used = (m.arena.used + 7) &~ 7
	room := (len(m.arena.memory) - m.arena.used) / size_of(Word)
	if room <= 0 || uintptr(raw_data(m.arena.memory)) % 8 != 0 {
		return .No_Memory
	}
	t.words = ([^]Word)(raw_data(m.arena.memory[m.arena.used:]))
	t.word_most = room
	for &f in m.own_funcs {
		size := int(read_u32(r))
		if r.failed || size > len(r.bytes) - r.at {
			return .Malformed
		}
		t.r = {bytes = r.bytes[:r.at + size], at = r.at}
		first := t.word_count
		error := function_translate(&t, &f)
		if error == .None && t.full {
			error = .No_Memory
		}
		if error == .None && (t.r.failed || t.r.at != len(t.r.bytes)) {
			error = .Malformed
		}
		if error != .None {
			r.at = t.r.at
			return error
		}
		f.code = t.words[first:]
		function_fuse(t.words[first:t.word_count], t.local_count)
		r.at += size
	}
	m.arena.used += t.word_count * size_of(Word)
	m.code_words = t.word_count
	return .None
}
