/*
All memory comes from here: the boot arena, pages that come back, page tables,
stacks and the mapping of device memory. Every address equals its physical one.
*/
package memory

import "kernel:arch"
import "kernel:dsa"
import "kernel:log"
import "kernel:uefi"

PAGE_SIZE :: 4096

// The kernel maps every page to itself, so for it the two are one number. In a program's vspace they are
// not, and whatever handles both says which it means.
Phys_Addr :: distinct u64
Virt_Addr :: distinct u64

// How many pages hold that many bytes.
pages_of :: proc "contextless" (bytes: u64) -> u64 {
	return (bytes + PAGE_SIZE - 1) / PAGE_SIZE
}

RAM_RUNS_MOST :: 256 // our choice, a run needs a gap before it; more would stop the boot

@(private)
Run :: struct {
	start, end: u64,
}

g_boot_arena: dsa.Arena // everything the kernel keeps forever. Foundations 1.1
g_early_bytes: u64 // what of that lies where the arena was until arena_place
g_start_pages: u64 // arch.START_PAGES below 1 MiB for starting cores, or 0

@(private)
g_ram:       [RAM_RUNS_MOST]Run // all RAM, free or not
@(private)
g_ram_count: int

@(private)
EARLY_BYTES :: 4 << 20 // our choice: far more than our page tables and first stacks take

/*
Finds the RAM, then replaces the firmware's page tables with ours. Until arena_place the arena is in memory that nobody
used, as the firmware's tables and stack are in what will be free after it. A small run does, so that the long one stays
whole.
*/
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
		if memory_type_is_free(desc.type) {
			page_run_add(run)
		}
		if desc.type == uefi.CONVENTIONAL_MEMORY {
			low := min(run.end, 1 << 20)
			if low > run.start && low - run.start >= arch.START_PAGES * PAGE_SIZE {
				g_start_pages = low - arch.START_PAGES * PAGE_SIZE
			}
			if run.end - run.start > arena.end - arena.start && arena.end - arena.start < EARLY_BYTES {
				arena = run
			}
		}
	}
	arena_set(arena)

	g_levels = arch.paging_levels()
	g_root = ([^]u64)(uintptr(boot_push_pages(1)))
	for run in g_ram[:g_ram_count] {
		map_range(run.start, run.end - run.start, DATA)
	}
	if !image_map(image) {
		boot_stop("The kernel image has no usable sections")
	}
	log.g_screen = nil // which is not mapped any more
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

@(private)
boot_stop :: proc "contextless" (why: ..log.Part) -> ! {
	log.line("PANIC", ..why)
	arch.cli()
	for {
		arch.hlt()
	}
}
