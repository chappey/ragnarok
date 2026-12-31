package memory

import "base:intrinsics"
import "kernel:arch"
import "kernel:dsa"
import "kernel:log"

/*
The page allocator: a bitmap over all RAM that the firmware left us. The boot arena grows up from the bottom of the
longest run and pages are allocated from the top down, so neither needs a fixed size. Foundations 1.2
*/
// [doc:foundations#1.2]

@(private)
Page_Run :: struct {
	using run: Run,
	taken:     []u64, // a bit for each page, set while it is allocated. [doc:foundations#6]
}

@(private)
g_page_runs:   [RAM_RUNS_MOST]Page_Run
@(private)
g_page_count:  int // runs in use
@(private)
g_pages_lock := arch.Lock{rank = .Memory} // guards the bitmaps, g_pages_free, and the boot arena

g_pages_free: u64
g_pages_all:  u64

// Memory of the boot services is free after ExitBootServices.
// https://uefi.org/specs/UEFI/2.11/07_Services_Boot_Services.html#memory-type-usage-after-exitbootservices
@(private)
memory_type_is_free :: proc "contextless" (type: u32) -> bool {
	return type == 3 || type == 4 || type == 7
}

@(private)
page_run_add :: proc "contextless" (run: Run) {
	if last := &g_page_runs[max(g_page_count - 1, 0)]; g_page_count > 0 && last.end == run.start {
		last.end = run.end
		return
	}
	if g_page_count == len(g_page_runs) {
		boot_stop("The firmware's memory map has too many gaps")
	}
	g_page_runs[g_page_count].run = run
	g_page_count += 1
}

@(private)
arena_set :: proc "contextless" (run: Run) {
	if g_start_pages + arch.START_PAGES * PAGE_SIZE > run.start && g_start_pages < run.end {
		g_start_pages = 0 // the arena overlaps them
	}
	g_boot_arena = {memory = ([^]u8)(uintptr(run.start))[:run.end - run.start]}
}

// Moves the boot arena to the longest run and builds the bitmaps. The firmware's page tables and stack can lie there, so
// neither may be in use any more. No page can be allocated before this. [doc:foundations#1.2]
arena_place :: proc "contextless" () {
	early := Run{start = u64(uintptr(raw_data(g_boot_arena.memory)))}
	g_early_bytes = u64(g_boot_arena.used)
	early.end = early.start + pages_of(g_early_bytes) * PAGE_SIZE
	longest: Run
	for r in g_page_runs[:g_page_count] {
		run := r.run
		if early.start >= run.start && early.start < run.end {
			run.start = early.end
		}
		if run.end - run.start > longest.end - longest.start {
			longest = run
		}
	}
	arena_set(longest)

	all := u64(0)
	for &r in g_page_runs[:g_page_count] {
		pages := (r.end - r.start) / PAGE_SIZE
		r.taken = boot_push(u64, int((pages + 63) / 64))
		if pages % 64 != 0 {
			r.taken[len(r.taken) - 1] = ~u64(0) << (pages % 64)
		}
		all += pages
	}
	g_pages_all, g_pages_free = all, all // from here on boot_push_bytes marks the pages it takes
	pages_mark(Phys_Addr(early.start), pages_of(g_early_bytes), true)
	pages_mark(Phys_Addr(longest.start), pages_of(u64(g_boot_arena.used)), true)
	if g_start_pages != 0 {
		pages_mark(Phys_Addr(g_start_pages), arch.START_PAGES, true)
	}
}

MEMORY_LEAST :: u64(72) << 20 // our choice: enough for the desktop to start. [doc:drivers#13] (13.6)

// Logs the amount of memory, and stops the boot if it is below MEMORY_LEAST.
memory_check :: proc "contextless" () {
	log.line("INFO", "Memory: ", g_pages_free * PAGE_SIZE >> 20, " of ", g_pages_all * PAGE_SIZE >> 20, " MiB free")
	if g_pages_all < MEMORY_LEAST / PAGE_SIZE {
		boot_stop("Not enough memory: Ragnarok needs ", MEMORY_LEAST >> 20, " MiB besides what the firmware keeps")
	}
}

// Allocates zeroed, contiguous pages. Returns 0 if there is no such run.
@(private)
pages_alloc :: proc "contextless" (count: u64) -> (start: Phys_Addr) {
	{
		interrupts := arch.lock(&g_pages_lock)
		defer arch.unlock(&g_pages_lock, interrupts)
		if count == 0 || count > g_pages_free {
			return 0
		}
		for i := g_page_count - 1; i >= 0 && start == 0; i -= 1 {
			start = run_find(&g_page_runs[i], count)
		}
		if start == 0 {
			return 0
		}
		pages_take(start, count)
	}
	arch.zero(u64(start), count * PAGE_SIZE)
	return start
}

// Allocates zeroed pages from anywhere and writes their addresses to `into`. Allocates none if there are too few.
@(private)
pages_gather :: proc "contextless" (into: []Phys_Addr) -> bool {
	{
		interrupts := arch.lock(&g_pages_lock)
		defer arch.unlock(&g_pages_lock, interrupts)
		if u64(len(into)) > g_pages_free {
			return false
		}
		left := len(into) // filled from the end, so that contiguous pages stay in ascending order
		for i := g_page_count - 1; i >= 0 && left > 0; i -= 1 {
			r := &g_page_runs[i]
			for word := len(r.taken) - 1; word >= 0 && left > 0; word -= 1 {
				for free := ~r.taken[word]; free != 0 && left > 0; {
					bit := 63 - intrinsics.count_leading_zeros(free)
					free &~= 1 << bit
					left -= 1
					into[left] = Phys_Addr(r.start + (u64(word) * 64 + bit) * PAGE_SIZE)
					pages_take(into[left], 1)
				}
			}
		}
	}
	for page in into {
		arch.zero(u64(page), PAGE_SIZE)
	}
	return true
}

// Marks pages as allocated, and ends the arena below them. The caller holds g_pages_lock.
@(private)
pages_take :: proc "contextless" (start: Phys_Addr, count: u64) {
	pages_mark(start, count, true)
	if arena := Phys_Addr(uintptr(raw_data(g_boot_arena.memory))); start >= arena && start < arena + Phys_Addr(len(g_boot_arena.memory)) {
		g_boot_arena.memory = g_boot_arena.memory[:start - arena]
	}
}

// Frees pages. Nothing may still reach them: no page table, no device, no TLB of another core.
@(private)
pages_free :: proc "contextless" (start: Phys_Addr, count: u64) {
	interrupts := arch.lock(&g_pages_lock)
	defer arch.unlock(&g_pages_lock, interrupts)
	pages_mark(start, count, false)
}

// Returns the highest contiguous free pages of a run, or 0.
@(private)
run_find :: proc "contextless" (r: ^Page_Run, count: u64) -> Phys_Addr {
	found := u64(0)
	for i := (r.end - r.start) / PAGE_SIZE; i > 0; {
		if i % 64 == 0 && r.taken[i / 64 - 1] == ~u64(0) {
			i, found = i - 64, 0
			continue
		}
		i -= 1
		found = found + 1 if r.taken[i / 64] & (1 << (i % 64)) == 0 else 0
		if found == count {
			return Phys_Addr(r.start + i * PAGE_SIZE)
		}
	}
	return 0
}

// Sets or clears the bits of pages. Stops the kernel if one is in that state already: a double allocation or free.
@(private)
pages_mark :: proc "contextless" (first_page: Phys_Addr, count: u64, taken: bool) {
	start := u64(first_page)
	for &r in g_page_runs[:g_page_count] {
		if start < r.start || start >= r.end || count > (r.end - start) / PAGE_SIZE {
			continue
		}
		first := (start - r.start) / PAGE_SIZE
		for i in first ..< first + count {
			bit := u64(1) << (i % 64)
			if (r.taken[i / 64] & bit != 0) == taken {
				break
			}
			r.taken[i / 64] ~= bit
			if i + 1 == first + count {
				g_pages_free = g_pages_free - count if taken else g_pages_free + count
				return
			}
		}
		break
	}
	arch.panic("A page is taken or freed twice")
}

// Allocates zeroed, contiguous pages that are never freed, also suited for DMA. Stops the boot if there are none.
// [doc:foundations#3] (3.5)
boot_push_pages :: proc "contextless" (count: int) -> u64 {
	return u64(uintptr(raw_data(boot_push_bytes(count * PAGE_SIZE, PAGE_SIZE))))
}

// Allocates a zeroed slice that is never freed. Stops the boot if there is no room.
boot_push :: proc "contextless" ($T: typeid, count: int) -> []T {
	return ([^]T)(raw_data(boot_push_bytes(count * size_of(T), align_of(T))))[:count]
}

@(private)
boot_push_bytes :: proc "contextless" (size, align: int) -> []u8 {
	bytes: []u8
	{
		interrupts := arch.lock(&g_pages_lock)
		defer arch.unlock(&g_pages_lock, interrupts)
		a := &g_boot_arena
		before := pages_of(u64(a.used))
		bytes = dsa.arena_reserve(a, size, align)
		after := pages_of(u64(a.used))
		if after > before && g_pages_all != 0 {
			pages_mark(Phys_Addr(uintptr(raw_data(a.memory))) + Phys_Addr(before * PAGE_SIZE), after - before, true)
		}
	}
	if bytes == nil {
		boot_stop("Not enough memory in one piece for what the kernel keeps")
	}
	intrinsics.mem_zero(raw_data(bytes), len(bytes))
	return bytes
}
