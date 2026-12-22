package kernel

import "arch"
import "base"

// The boot arena, which holds everything the kernel keeps forever. Foundations 1.1
//
// Physical addresses are usable as pointers: the firmware maps all memory one to one.
// https://uefi.org/specs/UEFI/2.11/02_Overview.html#x64-platforms

PAGE_SIZE :: 4096

// https://uefi.org/specs/UEFI/2.11/07_Services_Boot_Services.html#efi-boot-services-allocatepages
EFI_CONVENTIONAL_MEMORY :: u32(7)

g_boot_arena:   base.Arena
g_memory_bytes: u64 // all free memory the firmware reported, in every run

// Gives the boot arena the longest run of free memory, so its size is never a guess.
memory_init :: proc "contextless" (mem_map: [^]u8, map_size, desc_size: uintptr) {
	start, longest: u64
	for offset := uintptr(0); offset + desc_size <= map_size; offset += desc_size {
		desc := (^EFI_Memory_Descriptor)(&mem_map[offset])
		if desc.type != EFI_CONVENTIONAL_MEMORY {
			continue
		}
		bytes := desc.number_of_pages * PAGE_SIZE
		g_memory_bytes += bytes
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
