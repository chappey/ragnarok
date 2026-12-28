package memory

import "kernel:arch"

// The page tables of programs. Each maps the kernel's half too, without access from Ring 3, so entering the kernel does
// not switch page tables.

VSPACE_START :: Virt_Addr(1) << 46 // everything below belongs to the kernel
VSPACE_END   :: Virt_Addr(1) << 47

Access :: enum u8 {
	Read,
	Write,
	Execute,
	Write_Combining, // a framebuffer
}

Vspace :: struct {
	root:        Phys_Addr, // 0 if there is none
	tables:      u64, // pages allocated for its page tables
	tables_most: u64,
}

// Creates page tables that share the kernel's lower ones. The kernel's top table is copied, so an entry added to it later
// would be missing here. Returns false without memory.
vspace_create :: proc "contextless" (tables_most: u64) -> (v: Vspace, ok: bool) {
	v.tables_most = tables_most
	v.root = table_new(&v)
	if v.root == 0 {
		return
	}
	from, to := g_root, ([^]u64)(uintptr(v.root))
	if g_levels == 5 { // both halves are within the first entry of level 5
		child := table_new(&v)
		if child == 0 {
			pages_free(v.root, 1)
			return {}, false
		}
		to[0] = u64(child) | arch.PAGE_PRESENT | arch.PAGE_WRITE | arch.PAGE_PROGRAM
		from, to = ([^]u64)(uintptr(from[0] & arch.PAGE_ADDRESS)), ([^]u64)(uintptr(child))
	}
	kernel := u64(VSPACE_START) / entry_span(3)
	copy(to[:kernel], from[:kernel])
	return v, true
}

// Allocates a zeroed table: from the boot arena for the kernel (nil), else within the limit of `v`. Returns 0 without
// memory.
@(private)
table_new :: proc "contextless" (v: ^Vspace) -> (table: Phys_Addr) {
	if v == nil {
		return Phys_Addr(boot_push_pages(1))
	}
	if v.tables < v.tables_most {
		table = pages_alloc(1)
	}
	if table != 0 {
		v.tables += 1
	}
	return
}

/*
Maps whole pages for a program. Refuses addresses outside its half. If there is no memory for a table, it returns false
and leaves the part that is mapped already.

The last page is never mapped: a SYSCALL at the very end of the lower canonical half would return to a non-canonical
address, where SYSRET faults in Ring 0 on Intel processors.
*/
vspace_map :: proc "contextless" (v: ^Vspace, address: Virt_Addr, physical: Phys_Addr, size: u64, access: Access) -> bool {
	if address < VSPACE_START || address > VSPACE_END - PAGE_SIZE || size > u64(VSPACE_END - PAGE_SIZE - address) || (u64(address) | u64(physical)) % PAGE_SIZE != 0 {
		return false
	}
	flags := arch.PAGE_PRESENT | arch.PAGE_PROGRAM
	switch access {
	case .Read:    flags |= arch.PAGE_NO_EXECUTE
	case .Write:   flags |= arch.PAGE_NO_EXECUTE | arch.PAGE_WRITE
	case .Execute:
	case .Write_Combining: flags |= arch.PAGE_NO_EXECUTE | arch.PAGE_WRITE | arch.PAGE_WRITE_COMBINING
	}
	return map_to(v, address, physical, pages_of(size) * PAGE_SIZE, flags)
}

// Unmaps whole pages of a program. The caller flushes the TLBs.
vspace_unmap :: proc "contextless" (v: ^Vspace, address: Virt_Addr, size: u64) {
	map_to(v, address, 0, size, 0)
}

// Frees all page tables, but not the memory they map. No core may still use them.
vspace_destroy :: proc "contextless" (v: ^Vspace) {
	top := v.root
	if g_levels == 5 {
		top = Phys_Addr(([^]u64)(uintptr(v.root))[0] & arch.PAGE_ADDRESS)
		pages_free(v.root, 1)
	}
	table_free(top, 3, int(u64(VSPACE_START) / entry_span(3)), int(u64(VSPACE_END) / entry_span(3)))
	v^ = {}
}

// Recurses at most four deep, once for each level.
@(private)
table_free :: proc "contextless" (table: Phys_Addr, level, first, end: int) {
	if level > 0 {
		for entry in ([^]u64)(uintptr(table))[first:end] {
			if entry & arch.PAGE_PRESENT != 0 {
				table_free(Phys_Addr(entry & arch.PAGE_ADDRESS), level - 1, 0, 512)
			}
		}
	}
	pages_free(table, 1)
}

// Translates an address of a program. Not ok if nothing is mapped there.
vspace_find :: proc "contextless" (v: ^Vspace, address: Virt_Addr) -> (physical: Phys_Addr, ok: bool) {
	if address < VSPACE_START || address >= VSPACE_END {
		return
	}
	entry := entry_find(([^]u64)(uintptr(v.root)), address)
	return Phys_Addr(entry & arch.PAGE_ADDRESS | u64(address) % PAGE_SIZE), entry != 0
}
