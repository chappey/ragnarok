package memory

import "kernel:arch"
import "kernel:log"
import "kernel:uefi"

// The kernel's page tables: an identity map of RAM and known devices only, with no page both writable and executable.

@(private)
DATA      :: arch.PAGE_PRESENT | arch.PAGE_GLOBAL | arch.PAGE_WRITE | arch.PAGE_NO_EXECUTE
@(private)
READ_ONLY :: arch.PAGE_PRESENT | arch.PAGE_GLOBAL | arch.PAGE_NO_EXECUTE
@(private)
CODE      :: arch.PAGE_PRESENT | arch.PAGE_GLOBAL

Caching :: enum {
	Uncached,        // device registers
	Write_Combining, // a framebuffer
}

@(private)
g_root:   [^]u64
@(private)
g_levels: int

// Bytes that one entry covers. Level 0 is a 4 KiB page.
@(private)
entry_span :: proc "contextless" (level: int) -> u64 {
	return u64(PAGE_SIZE) << uint(9 * level)
}

@(private)
entry_at :: proc "contextless" (table: [^]u64, address: Virt_Addr, level: int) -> ^u64 {
	return &table[u64(address) / entry_span(level) & 511]
}

@(private)
map_range :: proc "contextless" (start, size, flags: u64) {
	map_to(nil, Virt_Addr(start), Phys_Addr(start), size, flags)
}

/*
Maps whole pages, replacing earlier mappings. `flags` of 0 unmaps. Returns false without memory for a table.

The kernel (nil `v`) uses the largest pages that fit, and splits a large page that is replaced only in part. Programs only
get 4 KiB pages, so unmapping never has to split one and cannot run out of memory. AMD64 APM vol. 2, 5.3.3 to 5.3.5
*/
// [spec:amd64-apm#p605] (vol. 2, 5.3.3), [spec:amd64-apm#p613] (vol. 2, 5.3.5)
@(private)
map_to :: proc "contextless" (v: ^Vspace, start: Virt_Addr, physical: Phys_Addr, size, flags: u64) -> bool {
	root := g_root if v == nil else ([^]u64)(uintptr(v.root))
	for done := u64(0); done < size; {
		address, target := start + Virt_Addr(done), physical + Phys_Addr(done)
		table := root
		for level := g_levels - 1; ; level -= 1 {
			entry := entry_at(table, address, level)
			span := entry_span(level)
			old := entry^
			is_table := level > 0 && old & arch.PAGE_PRESENT != 0 && old & arch.PAGE_LARGE == 0

			if flags == 0 && old & arch.PAGE_PRESENT == 0 { // nothing is mapped below this entry
				done += span - u64(address) % span
				break
			}
			if level == 0 || (v == nil && level <= 2 && !is_table && (u64(address) | u64(target)) % span == 0 && size - done >= span) {
				large := arch.PAGE_LARGE if level > 0 else 0
				entry^ = u64(target) | flags | large if flags != 0 else 0
				if v == nil && old & arch.PAGE_PRESENT != 0 { // for programs, the caller sends one shootdown for the whole range
					arch.invlpg(u64(address))
				}
				done += span
				break
			}
			if !is_table {
				child := table_new(v)
				if child == 0 {
					return false
				}
				if old & arch.PAGE_PRESENT != 0 {
					part := old if level > 1 else old &~ arch.PAGE_LARGE
					for i in 0 ..< u64(512) {
						([^]u64)(uintptr(child))[i] = part + i * entry_span(level - 1)
					}
				}
				entry^ = u64(child) | arch.PAGE_PRESENT | arch.PAGE_WRITE | flags & arch.PAGE_PROGRAM
			}
			table = ([^]u64)(uintptr(entry^ & arch.PAGE_ADDRESS))
		}
	}
	return true
}

// Returns the entry of any level that maps the address, or 0.
@(private)
entry_find :: proc "contextless" (root: [^]u64, address: Virt_Addr) -> u64 {
	table := root
	for level := g_levels - 1; ; level -= 1 {
		entry := entry_at(table, address, level)^
		if entry & arch.PAGE_PRESENT == 0 {
			return 0
		}
		if level == 0 || entry & arch.PAGE_LARGE != 0 {
			return entry
		}
		table = ([^]u64)(uintptr(entry & arch.PAGE_ADDRESS))
	}
}

is_mapped :: proc "contextless" (start, size: u64) -> bool {
	if g_root == nil || size == 0 || start + size < start || start + size > 1 << 47 {
		return false
	}
	for page := start / PAGE_SIZE; page <= (start + size - 1) / PAGE_SIZE; page += 1 {
		if entry_find(g_root, Virt_Addr(page * PAGE_SIZE)) == 0 {
			return false
		}
	}
	return true
}

// Maps the registers or memory of a device. Refuses a range that overlaps RAM or that no device can have.
device_map :: proc "contextless" (address, size: u64, caching: Caching) -> bool {
	start := address / PAGE_SIZE * PAGE_SIZE
	end := pages_of(address + size) * PAGE_SIZE
	type := arch.PAGE_UNCACHED if caching == .Uncached else arch.PAGE_WRITE_COMBINING
	if start == 0 || end <= start || end > 1 << 46 {
		return false
	}
	for run in g_ram[:g_ram_count] {
		if start < run.end && run.start < end {
			log.line("WARN", "Memory: a device claims an address that is RAM")
			return false
		}
	}
	map_range(start, end - start, DATA | type)
	return true
}

// Returns the top of a new stack. The page below it is unmapped, so an overflow faults.
stack_push :: proc "contextless" (pages: int) -> u64 {
	bottom := boot_push_pages(pages + 1)
	map_range(bottom, PAGE_SIZE, 0)
	return bottom + u64(pages + 1) * PAGE_SIZE
}

// Writes the startup code of other cores to the first start page and calls `start` with its address. The page stays
// executable: a core that starts late has no IDT yet, so a fault there would reset the machine. [spec:amd64-apm#p715] (vol. 2, 8.2.9)
start_pages_use :: proc "contextless" (start: proc "contextless" (pages: u64)) {
	map_range(g_start_pages, PAGE_SIZE, DATA)
	arch.start_prepare(g_start_pages, (^[512]u64)(g_root))
	map_range(g_start_pages, PAGE_SIZE, CODE)
	start(g_start_pages)
}

// The kernel's own page tables, without a program.
root :: proc "contextless" () -> Phys_Addr {
	return Phys_Addr(uintptr(g_root))
}

// Loads the kernel's page tables on a core that has just started.
core_enter :: proc "contextless" () {
	arch.paging_enable(u64(uintptr(g_root)))
}

// Maps each section of the kernel image with only the access it asks for.
@(private)
image_map :: proc "contextless" (image: uefi.Image) -> bool {
	pe := pe_open(([^]u8)(uintptr(image.base))[:PAGE_SIZE]) or_return
	map_range(image.base, pages_of(image.size) * PAGE_SIZE, READ_ONLY)
	for s in pe_section_next(&pe) {
		offset, size := u64(s.offset), u64(s.size)
		if offset % PAGE_SIZE != 0 || offset + size > image.size || (s.executable && s.writable) {
			return false
		}
		flags := CODE if s.executable else DATA if s.writable else READ_ONLY
		map_range(image.base + offset, pages_of(size) * PAGE_SIZE, flags)
	}
	return !pe.sections.failed
}
