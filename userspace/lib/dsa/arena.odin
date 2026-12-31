#+vet !unused-procedures
package dsa

import "base:intrinsics"

/*
A bump allocator over memory of the caller, such as from ipc.memory_new. Blocks are not freed one by one: `used = 0`
frees all, and arena_temp_end all since arena_temp_begin. kernel/dsa has the same one. Foundations 3
*/
// [doc:foundations#3]
Arena :: struct {
	memory: []u8,
	used:   int,
}

// Returns zeroed memory, or nil when it does not fit. `align` is a power of two.
arena_push :: proc "contextless" (a: ^Arena, size, align: int) -> []u8 {
	block := arena_reserve(a, size, align)
	intrinsics.mem_zero(raw_data(block), len(block))
	return block
}

// Like arena_push, but the memory is not zeroed.
arena_reserve :: proc "contextless" (a: ^Arena, size, align: int) -> []u8 {
	start := uintptr(raw_data(a.memory)) + uintptr(a.used)
	padding := int(-start & uintptr(align - 1))
	left := len(a.memory) - a.used
	if size <= 0 || padding > left || size > left - padding {
		return nil
	}
	block := a.memory[a.used + padding:][:size]
	a.used += padding + size
	return block
}

// A point to go back to: `temp := arena_temp_begin(&a)`, then `defer arena_temp_end(temp)`. They can nest, and must end
// in reverse order.
Temp_Arena :: struct {
	arena: ^Arena,
	used:  int,
}

arena_temp_begin :: proc "contextless" (a: ^Arena) -> Temp_Arena {
	return {a, a.used}
}

arena_temp_end :: proc "contextless" (temp: Temp_Arena) {
	temp.arena.used = temp.used
}
