/*
All memory comes from here: the boot arena, the kernel's page tables, stacks and
the mapping of device memory. Every address equals its physical one.
*/
package memory

import "../arch"
import "../base"
import "../uefi"

PAGE_SIZE :: 4096

RAM_RUNS_MOST :: 256 // our choice, a run needs a gap before it; more would stop the boot

@(private)
Run :: struct {
	start, end: u64,
}

g_boot_arena: base.Arena // everything the kernel keeps forever. Foundations 1.1
g_start_pages: u64 // arch.START_PAGES below 1 MiB for starting cores, or 0
g_bytes:      u64 // all free memory the firmware reported, in every run

@(private)
g_ram:       [RAM_RUNS_MOST]Run // all RAM, free or not
@(private)
g_ram_count: int

// Finds the RAM, then replaces the firmware's page tables with ours.
init :: proc "contextless" (memory_map: uefi.Memory_Map, image: uefi.Image) {
	arena: Run
	for offset := 0; offset + memory_map.stride <= len(memory_map.bytes); offset += memory_map.stride {
		desc := (^uefi.Memory_Descriptor)(&memory_map.bytes[offset])
		run := Run{desc.physical_start, desc.physical_start + desc.number_of_pages * PAGE_SIZE}
		run.start = max(run.start, PAGE_SIZE) // page 0 stays unmapped, to catch nil
		if run.end <= run.start || !memory_type_is_ram(desc.type) {
			continue
		}
		ram_add(run)
		if desc.type == uefi.CONVENTIONAL_MEMORY {
			g_bytes += run.end - run.start
			low := min(run.end, 1 << 20)
			if low > run.start && low - run.start >= arch.START_PAGES * PAGE_SIZE {
				g_start_pages = low - arch.START_PAGES * PAGE_SIZE
			}
			if run.end - run.start > arena.end - arena.start {
				arena = run
			}
		}
	}
	if g_start_pages + arch.START_PAGES * PAGE_SIZE > arena.start && g_start_pages < arena.end {
		g_start_pages = 0 // they are the arena's
	}
	g_boot_arena.memory = ([^]u8)(uintptr(arena.start))[:arena.end - arena.start]

	g_levels = arch.paging_levels()
	g_root = ([^]u64)(uintptr(boot_push_pages(1)))
	for run in g_ram[:g_ram_count] {
		map_range(run.start, run.end - run.start, DATA)
	}
	if !image_map(image) {
		boot_stop("The kernel image has no usable sections")
	}
	arch.paging_enable(u64(uintptr(g_root)))
}

// https://uefi.org/specs/UEFI/2.11/07_Services_Boot_Services.html#memory-type-usage-after-exitbootservices
@(private)
memory_type_is_ram :: proc "contextless" (type: u32) -> bool {
	return (type >= 1 && type <= 7) || type == 9 || type == 10
}

// The firmware lists touching runs one by one; joined, they fit larger pages.
@(private)
ram_add :: proc "contextless" (run: Run) {
	if g_ram_count > 0 && g_ram[g_ram_count - 1].end == run.start {
		g_ram[g_ram_count - 1].end = run.end
		return
	}
	if g_ram_count == len(g_ram) {
		boot_stop("The firmware's memory map has too many gaps")
	}
	g_ram[g_ram_count] = run
	g_ram_count += 1
}

// Returns the address of zeroed pages that follow one another, ready for a device.
// Boot cannot go on without them, so running out stops it. Foundations 3.5
boot_push_pages :: proc "contextless" (count: int) -> u64 {
	pages := base.arena_push(&g_boot_arena, count * PAGE_SIZE, PAGE_SIZE)
	if pages == nil {
		boot_stop("The boot arena is full")
	}
	return u64(uintptr(raw_data(pages)))
}

// Returns zeroed storage that the kernel keeps forever.
boot_push :: proc "contextless" ($T: typeid, count: int) -> []T {
	bytes := base.arena_push(&g_boot_arena, count * size_of(T), align_of(T))
	if bytes == nil {
		boot_stop("The boot arena is full")
	}
	return ([^]T)(raw_data(bytes))[:count]
}

@(private)
boot_stop :: proc "contextless" (why: string) -> ! {
	base.log_line("PANIC", why)
	arch.cli()
	for {
		arch.hlt()
	}
}
