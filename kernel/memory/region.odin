package memory

import "kernel:klib"

// Whole pages that programs map and pass on. `task` counts who still has one. Kernel ABI 3

Region :: struct {
	start, pages:    u64,
	refs:            u32, // handles and mappings; 0 is a free row
	writers:         u32, // mappings that may write, and
	executors:       u32, // that may execute: never both. Kernel ABI 3.3
	owned:           bool, // its pages came from pages_alloc and go back there
	owner:           u32, // the task whose limit they count against, and
	owner_generation: u32,
}

@(private)
g_regions:      []Region
@(private)
g_region_next:  int // where to look for a free row first
@(private)
g_regions_lock := klib.Lock{rank = .Memory}

// `most` must cover every handle and mapping there can be, so that a row is always left.
regions_init :: proc "contextless" (most: int) {
	g_regions = boot_push(Region, most)
}

// A row for memory that the caller has, with one reference.
region_open :: proc "contextless" (start, pages: u64, owned := false) -> ^Region {
	interrupts := klib.lock(&g_regions_lock)
	defer klib.unlock(&g_regions_lock, interrupts)
	for _ in 0 ..< len(g_regions) {
		r := &g_regions[g_region_next]
		g_region_next = (g_region_next + 1) % len(g_regions)
		if r.refs == 0 {
			r^ = {start = start, pages = pages, refs = 1, owned = owned}
			return r
		}
	}
	return nil
}
