/*
Data structures shared by several packages. They do not depend on the kernel or the hardware, and import only
base:intrinsics. Foundations 3, 5 and 8
*/
// [doc:foundations#3], [doc:foundations#5], [doc:foundations#8]
package dsa

import "base:intrinsics"

// A bump allocator: single blocks are never freed. [doc:foundations#3]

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

// Like arena_push, but does not zero the memory.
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
