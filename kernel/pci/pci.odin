/*
Finds PCI devices and reads their configuration. Others call init once, then
find_class, enable_mmio_dma and bar_map.
*/
package pci

import "../arch"
import "../acpi"
import "../base"
import "../memory"

Device :: struct {
	config:    u64, // where its configuration space is mapped
	bus:       u8,
	slot:      u8,
	func:      u8,
	vendor_id: u16,
	device_id: u16,
	class:     u8,
	subclass:  u8,
	progif:    u8,
}

g_devs:  []Device // as many as the first scan counts
g_count: int

// Maps the registers behind a memory BAR and returns their address, or 0 if there are none.
bar_map :: proc "contextless" (dev: ^Device, index: u8) -> u64 {
	offset := u64(0x10 + index * 4)
	low := arch.config_read32(dev.config + offset)
	if low == 0 || low & 1 != 0 { // empty, or I/O ports
		return 0
	}
	wide := (low >> 1) & 3 == 2 && index < 5
	high := arch.config_read32(dev.config + offset + 4) if wide else 0

	// Written with ones, a BAR keeps only the bits above its size. It must not decode meanwhile.
	command := arch.config_read32(dev.config + 0x04)
	arch.config_write32(dev.config + 0x04, command & 0xFFFC)
	mask := u64(0xFFFF_FFFF) << 32
	arch.config_write32(dev.config + offset, 0xFFFF_FFFF)
	mask |= u64(arch.config_read32(dev.config + offset) & 0xFFFF_FFF0)
	arch.config_write32(dev.config + offset, low)
	if wide {
		arch.config_write32(dev.config + offset + 4, 0xFFFF_FFFF)
		mask = mask & 0xFFFF_FFFF | u64(arch.config_read32(dev.config + offset + 4)) << 32
		arch.config_write32(dev.config + offset + 4, high)
	}
	arch.config_write32(dev.config + 0x04, command & 0xFFFF)

	address := u64(high) << 32 | u64(low & 0xFFFF_FFF0)
	return address if memory.device_map(address, ~mask + 1, .Uncached) else 0
}

// Enable Bus Master (bit 2) and Memory Space (bit 1) in PCI Command register
enable_mmio_dma :: proc "contextless" (dev: ^Device) {
	cmd := arch.config_read32(dev.config + 0x04)
	cmd |= (1 << 1) | (1 << 2)
	arch.config_write32(dev.config + 0x04, cmd)
}

@(private)
scan_function :: proc "contextless" (bus, slot, func: u8, config: u64) {
	id := arch.config_read32(config)
	if id & 0xFFFF == 0xFFFF {
		return
	}
	g_count += 1
	if g_count > len(g_devs) {
		return // still counting
	}
	class := arch.config_read32(config + 0x08)
	g_devs[g_count - 1] = Device{
		config    = config,
		bus       = bus,
		slot      = slot,
		func      = func,
		vendor_id = u16(id),
		device_id = u16(id >> 16),
		progif    = u8(class >> 8),
		subclass  = u8(class >> 16),
		class     = u8(class >> 24),
	}
}

// Finds every device through the MCFG table, which says where each bus has its configuration
// space. The table's layout is in the PCI Firmware Specification, which is not public.
@(private)
scan :: proc "contextless" () {
	table := acpi.g_mcfg
	for {
		start := base.reader_read(&table, u64)
		base.reader_skip(&table, 2) // segment group
		first := base.reader_read(&table, u8)
		last := base.reader_read(&table, u8)
		base.reader_skip(&table, 4)
		if table.failed {
			break
		}
		if last < first || !memory.device_map(start + u64(first) << 20, (u64(last - first) + 1) << 20, .Uncached) {
			base.log_line("WARN", "PCI: unusable configuration space")
			continue
		}
		for bus in first ..= last {
			for slot in u8(0) ..< 32 {
				config := start + u64(bus) << 20 + u64(slot) << 15
				many := arch.config_read32(config + 0x0C) & (1 << 23) != 0
				for func in u8(0) ..< (8 if many else 1) {
					scan_function(bus, slot, func, config + u64(func) << 12)
				}
			}
		}
	}
}

init :: proc "contextless" () {
	scan()
	bytes := g_count * size_of(Device)
	if bytes == 0 {
		return
	}
	storage := memory.boot_push_pages((bytes + memory.PAGE_SIZE - 1) / memory.PAGE_SIZE)
	g_devs = ([^]Device)(uintptr(storage))[:g_count]
	g_count = 0
	scan()
	g_count = min(g_count, len(g_devs))
}

find_class :: proc "contextless" (class, subclass, progif: u8) -> ^Device {
	for i := 0; i < g_count; i += 1 {
		d := &g_devs[i]
		if d.class == class && d.subclass == subclass && d.progif == progif {
			return d
		}
	}
	return nil
}
