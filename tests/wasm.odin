package tests

import "core:testing"
import "lib:wasm"

// Modules are put together here, byte by byte: https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#binary-module

I32 :: 0x7F

// One function "f" of i32s, with a page of memory. Every part is short, so each length is one byte.
wasm_module :: proc(params, results, locals: int, code: ..u8) -> []u8 {
	m := make([dynamic]u8, context.temp_allocator)
	section :: proc(m: ^[dynamic]u8, id: u8, body: []u8) {
		append(m, id, u8(len(body)))
		append(m, ..body)
	}
	append(&m, 0, 'a', 's', 'm', 1, 0, 0, 0)
	type := make([dynamic]u8, context.temp_allocator)
	append(&type, 1, 0x60, u8(params))
	for _ in 0 ..< params {
		append(&type, I32)
	}
	append(&type, u8(results))
	for _ in 0 ..< results {
		append(&type, I32)
	}
	section(&m, 1, type[:])
	section(&m, 3, {1, 0})
	section(&m, 5, {1, 0, 1})
	section(&m, 7, {1, 1, 'f', 0, 0})
	body := make([dynamic]u8, context.temp_allocator)
	if locals > 0 {
		append(&body, 1, u8(locals), I32)
	} else {
		append(&body, 0)
	}
	append(&body, ..code)
	append(&body, 0x0B)
	whole := make([dynamic]u8, context.temp_allocator)
	append(&whole, 1, u8(len(body)))
	append(&whole, ..body[:])
	section(&m, 10, whole[:])
	return m[:]
}

wasm_open :: proc(bytes: []u8) -> (m: ^wasm.Module, error: wasm.Error) {
	m = new(wasm.Module, context.temp_allocator)
	error = wasm.open(m, bytes, make([]u8, wasm.MEMORY_BYTES_LEAST, context.temp_allocator))
	return
}

wasm_run :: proc(t: ^testing.T, bytes: []u8, args: ..u32) -> (result: u32, trap: wasm.Trap) {
	m, error := wasm_open(bytes)
	testing.expect_value(t, error, wasm.Error.None)
	if error != .None {
		return
	}
	error, trap = wasm.instantiate(m, make([]u8, 1 << 16, context.temp_allocator))
	testing.expect_value(t, error, wasm.Error.None)
	index, found := wasm.export_find(m, "f", .Func)
	testing.expect(t, found)
	if error != .None || !found {
		return
	}
	vm := wasm.Machine {
		stack  = make([]u64, 4096, context.temp_allocator),
		frames = make([]wasm.Frame, 64, context.temp_allocator),
		fuel   = 100_000,
	}
	values: [4]u64
	for arg, i in args {
		values[i] = u64(arg)
	}
	trap = wasm.call(&vm, m.funcs[index], values[:])
	return u32(values[0]), trap
}

@(test)
wasm_counts :: proc(t: ^testing.T) {
	Case :: struct {
		code:         u8,
		a, b, result: u32,
		trap:         wasm.Trap,
	}
	for c in ([]Case{
		{0x6A, max(u32), 2, 1, .None}, // add
		{0x6B, 1, 2, max(u32), .None}, // sub
		{0x6C, 0x10001, 0x10001, 0x20001, .None}, // mul
		{0x6D, 0xFFFF_FFF9, 2, 0xFFFF_FFFD, .None}, // div_s: -7 / 2
		{0x6E, 0xFFFF_FFF9, 2, 0x7FFF_FFFC, .None}, // div_u
		{0x6F, 0xFFFF_FFF9, 2, 0xFFFF_FFFF, .None}, // rem_s
		{0x6F, 0x8000_0000, 0xFFFF_FFFF, 0, .None},
		{0x74, 1, 33, 2, .None}, // shl: only the low bits of the count
		{0x75, 0x8000_0000, 31, 0xFFFF_FFFF, .None}, // shr_s
		{0x78, 1, 1, 0x8000_0000, .None}, // rotr
		{0x48, 0xFFFF_FFFF, 0, 1, .None}, // lt_s
		{0x49, 0xFFFF_FFFF, 0, 0, .None}, // lt_u
		{0x6D, 1, 0, 0, .Divide_By_Zero},
		{0x70, 1, 0, 0, .Divide_By_Zero}, // rem_u
		{0x6D, 0x8000_0000, 0xFFFF_FFFF, 0, .Integer_Overflow},
	}) {
		result, trap := wasm_run(t, wasm_module(2, 1, 0, 0x20, 0, 0x20, 1, c.code), c.a, c.b)
		testing.expectf(t, trap == c.trap && (trap != .None || result == c.result), "0x%x of 0x%x and 0x%x: 0x%x, %v", c.code, c.a, c.b, result, trap)
	}
}

@(test)
wasm_stays_in_its_memory :: proc(t: ^testing.T) {
	load := wasm_module(1, 1, 0, 0x20, 0, 0x28, 2, 0) // i32.load
	load_far := wasm_module(1, 1, 0, 0x20, 0, 0x28, 2, 0xFF, 0xFF, 0xFF, 0xFF, 0x0F) // with the largest offset
	store := wasm_module(1, 1, 0, 0x20, 0, 0x41, 7, 0x36, 2, 0, 0x20, 0, 0x28, 2, 0)
	for at in ([]u32{0, 1, 65531, 65532}) {
		result, trap := wasm_run(t, store, at)
		testing.expect(t, trap == .None && result == 7)
	}
	for at in ([]u32{65533, 65536, 0x7FFF_FFFF, 0xFFFF_FFFC, 0xFFFF_FFFF}) {
		for module in ([][]u8{load, store}) {
			_, trap := wasm_run(t, module, at)
			testing.expectf(t, trap == .Memory_Bounds, "0x%x: %v", at, trap)
		}
	}
	for at in ([]u32{0, 1, 0xFFFF_FFFF}) {
		_, trap := wasm_run(t, load_far, at)
		testing.expect_value(t, trap, wasm.Trap.Memory_Bounds)
	}
}

@(test)
wasm_goes_around :: proc(t: ^testing.T) {
	factorial := wasm_module(1, 1, 1,
		0x41, 1, 0x21, 1, // sum = 1
		0x03, 0x40, // loop
		0x20, 1, 0x20, 0, 0x6C, 0x21, 1, // sum *= n
		0x20, 0, 0x41, 1, 0x6B, 0x22, 0, // n -= 1
		0x0D, 0, 0x0B, // again if it is not 0
		0x20, 1)
	result, trap := wasm_run(t, factorial, 10)
	testing.expect(t, trap == .None && result == 3_628_800)

	choose := wasm_module(1, 1, 0, 0x20, 0, 0x04, I32, 0x41, 5, 0x05, 0x41, 6, 0x0B)
	result, trap = wasm_run(t, choose, 1)
	testing.expect(t, trap == .None && result == 5)
	result, trap = wasm_run(t, choose, 0)
	testing.expect(t, trap == .None && result == 6)

	_, trap = wasm_run(t, wasm_module(0, 0, 0, 0x03, 0x40, 0x0C, 0, 0x0B)) // for ever
	testing.expect_value(t, trap, wasm.Trap.Fuel)
	_, trap = wasm_run(t, wasm_module(0, 0, 0, 0x10, 0)) // calls itself
	testing.expect_value(t, trap, wasm.Trap.Stack)
	_, trap = wasm_run(t, wasm_module(0, 0, 0, 0x00))
	testing.expect_value(t, trap, wasm.Trap.Unreachable)
}

@(test)
wasm_refuses_what_is_not_valid :: proc(t: ^testing.T) {
	Case :: struct {
		bytes: []u8,
		error: wasm.Error,
	}
	for c in ([]Case{
		{{}, .Not_Wasm},
		{{0, 'a', 's', 'n', 1, 0, 0, 0}, .Not_Wasm},
		{{0, 'a', 's', 'm', 2, 0, 0, 0}, .Version},
		{wasm_module(0, 1, 0), .Type_Mismatch}, // no result
		{wasm_module(0, 1, 0, 0x41, 1, 0x6A), .Type_Mismatch}, // add with one
		{wasm_module(0, 1, 0, 0x20, 0), .Bad_Index}, // a local that is not there
		{wasm_module(0, 0, 0, 0x10, 9), .Bad_Index}, // a function that is not there
	}) {
		_, error := wasm_open(c.bytes)
		testing.expect_value(t, error, c.error)
	}
}

// Whatever comes, it ends, and nothing outside of the machine is touched.
@(test)
wasm_survives_damage :: proc(t: ^testing.T) {
	dice: Dice
	good := wasm_module(1, 1, 1, 0x41, 1, 0x21, 1, 0x03, 0x40, 0x20, 1, 0x20, 0, 0x6C, 0x21, 1, 0x20, 0, 0x41, 1, 0x6B, 0x22, 0, 0x0D, 0, 0x0B, 0x20, 1)
	for length in 0 ..< len(good) {
		wasm_open(good[:length])
	}
	for _ in 0 ..< 2000 {
		bytes := make([]u8, len(good), context.temp_allocator)
		copy(bytes, good)
		damage(&dice, bytes[8:])
		m, error := wasm_open(bytes)
		memory := make([]u8, 1 << 16, context.temp_allocator)
		if index, found := wasm.export_find(m, "f", .Func); error == .None && found {
			if failed, trap := wasm.instantiate(m, memory); failed == .None && trap == .None {
				vm := wasm.Machine{stack = make([]u64, 1024, context.temp_allocator), frames = make([]wasm.Frame, 16, context.temp_allocator), fuel = 1000}
				values: [128]u64
				wasm.call(&vm, m.funcs[index], values[:])
			}
		}
		free_all(context.temp_allocator)
		good = wasm_module(1, 1, 1, 0x41, 1, 0x21, 1, 0x03, 0x40, 0x20, 1, 0x20, 0, 0x6C, 0x21, 1, 0x20, 0, 0x41, 1, 0x6B, 0x22, 0, 0x0D, 0, 0x0B, 0x20, 1)
	}
}
