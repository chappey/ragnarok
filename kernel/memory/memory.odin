/*
All memory comes from here. Physical addresses are usable as pointers: the
firmware maps all memory one to one.
https://uefi.org/specs/UEFI/2.11/02_Overview.html#x64-platforms
*/
package memory

import "../arch"
import "../base"
import "../uefi"

PAGE_SIZE :: 4096

g_boot_arena: base.Arena // everything the kernel keeps forever. Foundations 1.1
g_bytes:      u64 // all free memory the firmware reported, in every run

// Gives the boot arena the longest run of free memory, so its size is never a guess.
init :: proc "contextless" (memory_map: uefi.Memory_Map) {
	start, longest: u64
	for offset := 0; offset + memory_map.stride <= len(memory_map.bytes); offset += memory_map.stride {
		desc := (^uefi.Memory_Descriptor)(&memory_map.bytes[offset])
		if desc.type != uefi.CONVENTIONAL_MEMORY {
			continue
		}
		bytes := desc.number_of_pages * PAGE_SIZE
		g_bytes += bytes
		if bytes > longest {
			start, longest = desc.physical_start, bytes
		}
	}
	g_boot_arena.memory = ([^]u8)(uintptr(start))[:longest]
}

// Returns the address of zeroed pages that follow one another, ready for a device.
// Boot cannot go on without them, so running out stops it. Foundations 3.5
boot_push_pages :: proc "contextless" (count: int) -> u64 {
	pages := base.arena_push(&g_boot_arena, count * PAGE_SIZE, PAGE_SIZE)
	if pages == nil {
		base.log_line("PANIC", "The boot arena is full")
		arch.cli()
		for {
			arch.hlt()
		}
	}
	return u64(uintptr(raw_data(pages)))
}
