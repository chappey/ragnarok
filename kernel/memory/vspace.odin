package memory

import "kernel:arch"

// The page tables of programs. Each has its own upper half and shares the kernel's lower one, which
// it cannot use, so entering the kernel switches nothing.

VSPACE_START :: Virt_Addr(1) << 46 // below this everything is the kernel's
VSPACE_END   :: Virt_Addr(1) << 47

Access :: enum u8 {
	Read,
	Write,
	Execute,
	Write_Combining, // the screen
}

Vspace :: struct {
	root:        Phys_Addr, // 0 if there is none
	tables:      u64, // pages it has taken for its page tables
	tables_most: u64,
}

// Makes new page tables. The kernel must have mapped all it will ever map: a later entry in its
// top table would be missing here. False without memory for them.
vspace_create :: proc "contextless" (tables_most: u64) -> (v: Vspace, ok: bool) {
	v.tables_most = tables_most
	v.root = table_new(&v)
	if v.root == 0 {
		return
	}
	from, to := g_root, ([^]u64)(uintptr(v.root))
	if g_levels == 5 { // both halves are in the first entry of the fifth level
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

// A zeroed page for a table: the kernel's own come from the boot arena. 0 if there is none.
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

// Lets a program reach whole pages at an address of its own. Refuses one outside its half, and stops
// halfway if there is no memory for the tables.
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

// Takes whole pages away from a program. What cores still have in their TLB is the caller's to flush.
vspace_unmap :: proc "contextless" (v: ^Vspace, address: Virt_Addr, size: u64) {
	map_to(v, address, 0, size, 0)
}

// Gives back all page tables, but none of the memory they map. No core may use them any more.
vspace_destroy :: proc "contextless" (v: ^Vspace) {
	top := v.root
	if g_levels == 5 {
		top = Phys_Addr(([^]u64)(uintptr(v.root))[0] & arch.PAGE_ADDRESS)
		pages_free(v.root, 1)
	}
	table_free(top, 3, int(u64(VSPACE_START) / entry_span(3)), int(u64(VSPACE_END) / entry_span(3)))
	v^ = {}
}

// At most four deep, one for each level.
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

// Where in physical memory something is that a program can read, or not ok.
vspace_find :: proc "contextless" (v: ^Vspace, address: Virt_Addr) -> (physical: Phys_Addr, ok: bool) {
	if address < VSPACE_START || address >= VSPACE_END {
		return
	}
	entry := entry_find(([^]u64)(uintptr(v.root)), address)
	return Phys_Addr(entry & arch.PAGE_ADDRESS | u64(address) % PAGE_SIZE), entry != 0
}
