package memory

import "kernel:arch"

// Regions: the shareable memory objects of programs. `task` manages `refs`. [doc:abi#3] (3.2)

// The pages of a program can be scattered, so that no hole in RAM is too small to be used. Those of the kernel and of
// devices are contiguous. [doc:foundations#1.2]
Region :: struct {
	start:           Phys_Addr, // of the first page, if they are contiguous
	index:           Phys_Addr, // else a page of page addresses (a leaf), or above LEAF_PAGES pages a page of leaf addresses
	pages:           u64,
	refs:            u32, // handles and mappings; 0 is a free row
	owned:           bool, // its pages are from the page allocator and are freed with it
	owner:           u32, // the task whose quota they count against
	owner_generation: u32,
}

@(private)
g_regions:      []Region
@(private)
g_region_next:  int // where the search for a free row begins
@(private)
g_regions_lock := arch.Lock{rank = .Memory}

// `most` must cover every possible handle and mapping, so that a row is always free.
regions_init :: proc "contextless" (most: int) {
	g_regions = boot_push(Region, most)
}

@(private)
LEAF_PAGES :: u64(PAGE_SIZE / size_of(u64)) // addresses in a leaf

REGION_PAGES_MOST :: LEAF_PAGES * LEAF_PAGES // 1 GiB

// Pages that a region takes from RAM, including its index.
region_cost :: proc "contextless" (pages: u64) -> u64 {
	leaves := (pages + LEAF_PAGES - 1) / LEAF_PAGES
	return pages + (leaves if pages > 1 else 0) + (1 if leaves > 1 else 0)
}

// Allocates zeroed pages for an empty region. Returns false and leaves it empty if there are too few.
region_fill :: proc "contextless" (r: ^Region, pages: u64) -> bool {
	r.owned = true
	if pages == 1 {
		r.start = pages_alloc(1)
		r.pages = 1 if r.start != 0 else 0
		return r.start != 0
	}
	if pages == 0 || pages > REGION_PAGES_MOST {
		return false
	}
	r.index = pages_alloc(1)
	r.pages = pages if r.index != 0 else 0
	if r.index == 0 {
		return false
	}
	for at := u64(0); at < pages; at += LEAF_PAGES {
		leaf := r.index
		if pages > LEAF_PAGES {
			leaf = pages_alloc(1)
			([^]Phys_Addr)(uintptr(r.index))[at / LEAF_PAGES] = leaf
		}
		if leaf == 0 || !pages_gather(([^]Phys_Addr)(uintptr(leaf))[:min(LEAF_PAGES, pages - at)]) {
			region_empty(r)
			return false
		}
	}
	return true
}

// Frees all pages of a region, also one that was filled only in part. Nothing may still reach them.
region_empty :: proc "contextless" (r: ^Region) {
	for at := u64(0); at < r.pages; {
		start, count := region_run(r, at, r.pages - at)
		if start != 0 {
			pages_free(start, count)
		}
		at += count
	}
	if r.index != 0 {
		if r.pages > LEAF_PAGES {
			for leaf in ([^]Phys_Addr)(uintptr(r.index))[:(r.pages + LEAF_PAGES - 1) / LEAF_PAGES] {
				if leaf != 0 {
					pages_free(leaf, 1)
				}
			}
		}
		pages_free(r.index, 1)
	}
	r.start, r.index, r.pages = 0, 0, 0
}

// Finds a page of a region, and how many of the `want` pages from there are contiguous. `start` is 0 for pages that were
// never allocated, which only region_empty can meet.
region_run :: proc "contextless" (r: ^Region, page, want: u64) -> (start: Phys_Addr, count: u64) {
	if r.index == 0 {
		return r.start + Phys_Addr(page * PAGE_SIZE), want
	}
	leaf, at := r.index, page % LEAF_PAGES
	most := min(want, LEAF_PAGES - at)
	if r.pages > LEAF_PAGES {
		leaf = ([^]Phys_Addr)(uintptr(r.index))[page / LEAF_PAGES]
		if leaf == 0 {
			return 0, most
		}
	}
	list := ([^]Phys_Addr)(uintptr(leaf))[at:][:most]
	start, count = list[0], 1
	for count < most && list[count] == (start + Phys_Addr(count * PAGE_SIZE) if start != 0 else 0) {
		count += 1
	}
	return
}

// Copies bytes between regions. Both ranges must be within their region.
region_copy :: proc "contextless" (to: ^Region, to_at: u64, from: ^Region, from_at, size: u64) {
	for done := u64(0); done < size; {
		a, b := to_at + done, from_at + done
		part := min(size - done, PAGE_SIZE - a % PAGE_SIZE, PAGE_SIZE - b % PAGE_SIZE)
		target, _ := region_run(to, a / PAGE_SIZE, 1)
		source, _ := region_run(from, b / PAGE_SIZE, 1)
		arch.bytes_copy(([^]u8)(uintptr(u64(target) + a % PAGE_SIZE))[:part], ([^]u8)(uintptr(u64(source) + b % PAGE_SIZE))[:part])
		done += part
	}
}

// Creates a region for contiguous pages of the caller, with one reference. Returns nil if all rows are in use.
region_open :: proc "contextless" (start: Phys_Addr, pages: u64) -> ^Region {
	interrupts := arch.lock(&g_regions_lock)
	defer arch.unlock(&g_regions_lock, interrupts)
	for _ in 0 ..< len(g_regions) {
		r := &g_regions[g_region_next]
		g_region_next = (g_region_next + 1) % len(g_regions)
		if r.refs == 0 {
			r^ = {start = start, pages = pages, refs = 1}
			return r
		}
	}
	return nil
}
