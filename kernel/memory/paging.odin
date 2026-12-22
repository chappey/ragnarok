package memory

import "../arch"
import "../base"
import "../uefi"

// The kernel's page tables. Every address equals its physical one, no page is both writable and
// executable, and what we do not know to be memory or a device is not mapped.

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

// The bytes that one entry covers, counting levels up from 0 for a 4 KiB page.
@(private)
entry_span :: proc "contextless" (level: int) -> u64 {
	return u64(PAGE_SIZE) << uint(9 * level)
}

@(private)
entry_at :: proc "contextless" (table: [^]u64, address: u64, level: int) -> ^u64 {
	return &table[address / entry_span(level) & 511]
}

// Maps whole pages with the largest entries that fit, replacing what was there; no flags unmaps.
// A large page that is only partly replaced is split first. AMD64 APM vol. 2, 5.3.3 to 5.3.5
@(private)
map_range :: proc "contextless" (start, size, flags: u64) {
	end := start + size
	for address := start; address < end; {
		table := g_root
		for level := g_levels - 1; ; level -= 1 {
			entry := entry_at(table, address, level)
			span := entry_span(level)
			old := entry^
			is_table := level > 0 && old & arch.PAGE_PRESENT != 0 && old & arch.PAGE_LARGE == 0

			if level == 0 || (level <= 2 && !is_table && address % span == 0 && end - address >= span) {
				large := arch.PAGE_LARGE if level > 0 else 0
				entry^ = address | flags | large if flags != 0 else 0
				if old & arch.PAGE_PRESENT != 0 {
					arch.invlpg(address)
				}
				address += span
				break
			}
			if !is_table {
				child := boot_push_pages(1)
				if old & arch.PAGE_PRESENT != 0 {
					part := old if level > 1 else old &~ arch.PAGE_LARGE
					for i in 0 ..< u64(512) {
						([^]u64)(uintptr(child))[i] = part + i * entry_span(level - 1)
					}
				}
				entry^ = child | arch.PAGE_PRESENT | arch.PAGE_WRITE
			}
			table = ([^]u64)(uintptr(entry^ & arch.PAGE_ADDRESS))
		}
	}
}

// Returns the entry that maps the address, or 0.
@(private)
entry_find :: proc "contextless" (address: u64) -> u64 {
	table := g_root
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
	if size == 0 || start + size < start || start + size > 1 << 47 {
		return false
	}
	for page := start / PAGE_SIZE; page <= (start + size - 1) / PAGE_SIZE; page += 1 {
		if entry_find(page * PAGE_SIZE) == 0 {
			return false
		}
	}
	return true
}

// Makes a device's memory reachable. Refuses a range the device cannot really have.
device_map :: proc "contextless" (address, size: u64, caching: Caching) -> bool {
	start := address / PAGE_SIZE * PAGE_SIZE
	end := (address + size + PAGE_SIZE - 1) / PAGE_SIZE * PAGE_SIZE
	type := arch.PAGE_UNCACHED if caching == .Uncached else arch.PAGE_WRITE_COMBINING
	if start == 0 || end <= start || end > 1 << 46 {
		return false
	}
	for run in g_ram[:g_ram_count] {
		if start < run.end && run.start < end {
			base.log_line("WARN", "Memory: a device claims an address that is RAM")
			return false
		}
	}
	map_range(start, end - start, DATA | type)
	return true
}

// Returns the top of a new stack. The page under it is not mapped, so running over it faults.
stack_push :: proc "contextless" (pages: int) -> u64 {
	bottom := boot_push_pages(pages + 1)
	map_range(bottom, PAGE_SIZE, 0)
	return bottom + u64(pages + 1) * PAGE_SIZE
}

// Runs `start` for other cores while they may execute the first of the start pages.
start_pages_use :: proc "contextless" (start: proc "contextless" (pages: u64)) {
	map_range(g_start_pages, PAGE_SIZE, DATA)
	arch.start_prepare(g_start_pages, (^[512]u64)(g_root))
	map_range(g_start_pages, PAGE_SIZE, CODE)
	start(g_start_pages)
	map_range(g_start_pages, PAGE_SIZE, DATA)
}

// Switches a core that has just started to the kernel's page tables.
core_enter :: proc "contextless" () {
	arch.paging_enable(u64(uintptr(g_root)))
}

// Gives each section of the kernel only the access it asks for.
// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#section-table-section-headers
@(private)
image_map :: proc "contextless" (image: uefi.Image) -> bool {
	r := base.Reader{data = ([^]u8)(uintptr(image.base))[:PAGE_SIZE], at = 0x3C}
	r.at = int(base.reader_read(&r, u32))
	signature := base.reader_read(&r, u32)
	base.reader_skip(&r, 2)
	sections := base.reader_read(&r, u16)
	base.reader_skip(&r, 12)
	optional_header := base.reader_read(&r, u16)
	base.reader_skip(&r, 2 + int(optional_header))
	if r.failed || signature != 0x4550 { // "PE", then two zeros
		return false
	}

	map_range(image.base, (image.size + PAGE_SIZE - 1) / PAGE_SIZE * PAGE_SIZE, READ_ONLY)
	for _ in 0 ..< sections {
		base.reader_skip(&r, 8) // Name
		size := u64(base.reader_read(&r, u32))
		offset := u64(base.reader_read(&r, u32))
		base.reader_skip(&r, 20)
		access := base.reader_read(&r, u32)
		if r.failed || offset % PAGE_SIZE != 0 || offset + size > image.size {
			return false
		}
		// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#section-flags
		executable, writable := access & 0x2000_0000 != 0, access & 0x8000_0000 != 0
		if executable && writable {
			return false
		}
		flags := CODE if executable else DATA if writable else READ_ONLY
		map_range(image.base + offset, (size + PAGE_SIZE - 1) / PAGE_SIZE * PAGE_SIZE, flags)
	}
	return true
}
