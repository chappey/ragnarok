#+vet !unused-procedures
package dsa

import "base:intrinsics"

/*
Memory handed out in order and never returned piece by piece: only all of it, by `arena.used = 0`, or all since
a Temp_Arena began. The memory is the caller's, such as from ipc.memory_new. kernel/dsa has the same one, as the
two never import each other. Foundations 3
*/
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

// The same with whatever was in the memory before.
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

// How full an arena was, to go back to: `temp := arena_temp_begin(&a)`, then `defer arena_temp_end(temp)`. They
// nest, and end in the opposite order.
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
