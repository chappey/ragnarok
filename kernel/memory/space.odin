package memory

import "../arch"

// The page tables of programs. Each has its own upper half and shares the kernel's lower one, which
// it cannot use, so entering the kernel switches nothing.

SPACE_START :: u64(1) << 46 // below this everything is the kernel's
SPACE_END   :: u64(1) << 47

Access :: enum u8 {
	Read,
	Write,
	Execute,
	Write_Combining, // the screen
}

// Returns new page tables. The kernel must have mapped all it will ever map: a later entry in its
// top table would be missing here.
space_create :: proc "contextless" () -> (root: u64) {
	root = boot_push_pages(1)
	from, to := g_root, ([^]u64)(uintptr(root))
	if g_levels == 5 { // both halves are in the first entry of the fifth level
		child := boot_push_pages(1)
		to[0] = child | arch.PAGE_PRESENT | arch.PAGE_WRITE | arch.PAGE_PROGRAM
		from, to = ([^]u64)(uintptr(from[0] & arch.PAGE_ADDRESS)), ([^]u64)(uintptr(child))
	}
	copy(to[:SPACE_START / entry_span(3)], from[:SPACE_START / entry_span(3)])
	return
}

// Lets a program reach whole pages at an address of its own. Refuses one outside its half.
space_map :: proc "contextless" (root, address, physical, size: u64, access: Access) -> bool {
	if address < SPACE_START || address > SPACE_END - PAGE_SIZE || size > SPACE_END - PAGE_SIZE - address || (address | physical) % PAGE_SIZE != 0 {
		return false
	}
	flags := arch.PAGE_PRESENT | arch.PAGE_PROGRAM
	switch access {
	case .Read:    flags |= arch.PAGE_NO_EXECUTE
	case .Write:   flags |= arch.PAGE_NO_EXECUTE | arch.PAGE_WRITE
	case .Execute:
	case .Write_Combining: flags |= arch.PAGE_NO_EXECUTE | arch.PAGE_WRITE | arch.PAGE_WRITE_COMBINING
	}
	map_to(([^]u64)(uintptr(root)), address, physical, (size + PAGE_SIZE - 1) / PAGE_SIZE * PAGE_SIZE, flags)
	return true
}
