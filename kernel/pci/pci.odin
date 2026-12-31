/*
Finds PCI devices and configures them. A driver finds its device in g_devs, then calls device_enable, bar_map, and
message_enable or msix_open and msix_route. Memory for DMA comes from dma_alloc, or is mapped with dma_map.

iommu.odin       DMA mappings and the AMD IOMMU
iommu_spec.odin  its registers and structures
*/
package pci

import "kernel:acpi"
import "kernel:arch"
import "kernel:dsa"
import "kernel:interrupt"
import "kernel:log"
import "kernel:memory"

Device :: struct {
	config:    u64, // address of its configuration space
	bus:       u8,
	slot:      u8,
	func:      u8,
	vendor_id: u16,
	device_id: u16,
	class:     u8,
	subclass:  u8,
	progif:    u8,
	driver:    string, // the name of its driver, or ""
}

g_devs: []Device // sized by a first scan
@(private)
g_count: int

// Maps a memory BAR and returns its address, or 0 if it is empty or an I/O BAR.
bar_map :: proc "contextless" (dev: ^Device, index: u8) -> u64 {
	offset := u64(0x10 + index * 4)
	low := arch.config_read32(dev.config + offset)
	if low == 0 || low & 1 != 0 { // empty, or I/O ports
		return 0
	}
	wide := (low >> 1) & 3 == 2 && index < 5
	high := arch.config_read32(dev.config + offset + 4) if wide else 0

	// After writing ones, a BAR reads back as the mask of its size. Decoding must be off meanwhile.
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

// Finds the first capability with an ID, or the next one after the offset `after`. [spec:nvme-pcie-1.4#3.8] shows the
// list, as the PCI Express specification is not public.
capability_find :: proc "contextless" (dev: ^Device, id: u8, after: u64 = 0) -> (offset: u64, ok: bool) {
	if arch.config_read32(dev.config + 0x04) & (1 << 20) == 0 { // no capabilities list
		return
	}
	offset = u64(arch.config_read32(dev.config + (after if after != 0 else 0x34)) >> (8 if after != 0 else 0) & 0xFC)
	for _ in 0 ..< 48 { // more would not fit, so the list has a cycle
		if offset < 0x40 {
			return
		}
		header := arch.config_read32(dev.config + offset)
		if u8(header) == id {
			return offset, true
		}
		offset = u64((header >> 8) & 0xFC)
	}
	return
}

// The MSI-X table of a device
Msix :: struct {
	table:   u64,
	entries: int,
}

// Enables MSI-X with every entry masked.
// [spec:xhci-1.2#5.2.8.2] and [spec:xhci-1.2#5.2.8.5] (the table); [spec:nvme-pcie-1.4#3.8.4] (the registers)
msix_open :: proc "contextless" (dev: ^Device) -> (m: Msix, ok: bool) {
	capability := capability_find(dev, 0x11) or_return
	control := arch.config_read32(dev.config + capability)
	place := arch.config_read32(dev.config + capability + 4)
	registers := bar_map(dev, u8(place & 7)) if place & 7 < 6 else 0
	if registers == 0 {
		return
	}
	table := registers + u64(place &~ 7)
	entries := u64((control >> 16) & 0x7FF) + 1
	if !memory.is_mapped(table, entries * 16) {
		return
	}

	arch.config_write32(dev.config + capability, control | 1 << 31 | 1 << 30) // enabled, with the function mask set
	for entry in 0 ..< entries {
		arch.mmio_write32(table + entry * 16 + 12, 1)
	}
	arch.config_write32(dev.config + capability, (control | 1 << 31) &~ (1 << 30))
	return {table, int(entries)}, true
}

// Routes an entry to a vector on a core and unmasks it. `core` is an index into interrupt.g_cores.
msix_route :: proc "contextless" (m: Msix, entry: int, vector: u8, core: u32) {
	if entry < 0 || entry >= m.entries {
		return
	}
	address, data := interrupt.msi_compose(vector, core)
	at := m.table + u64(entry) * 16
	arch.mmio_write32(at, u32(address))
	arch.mmio_write32(at + 4, u32(address >> 32))
	arch.mmio_write32(at + 8, data)
	arch.mmio_write32(at + 12, 0)
}

// Routes the device's first MSI-X message to the vector on this core and keeps the others masked. Falls back to MSI
// with one message.
message_enable :: proc "contextless" (dev: ^Device, vector: u8) -> bool {
	if vector == 0 {
		return false
	}
	if _, ok := capability_find(dev, 0x11); !ok {
		return msi_enable(dev, vector)
	}
	m := msix_open(dev) or_return
	msix_route(m, 0, vector, arch.core().index)
	return true
}

// [spec:nvme-pcie-1.4#3.8.3] (the registers). The layout without 64-bit addresses is only in the PCI Local Bus
// Specification, which is not public.
msi_enable :: proc "contextless" (dev: ^Device, vector: u8) -> bool {
	capability, ok := capability_find(dev, 0x05)
	if !ok {
		return false
	}
	control := arch.config_read32(dev.config + capability)
	wide := control & (1 << 23) != 0
	address, data := interrupt.msi_compose(vector, arch.core().index)
	arch.config_write32(dev.config + capability + 4, u32(address))
	if wide {
		arch.config_write32(dev.config + capability + 8, u32(address >> 32))
	}
	arch.config_write32(dev.config + capability + (12 if wide else 8), data)
	arch.config_write32(dev.config + capability, control &~ (7 << 20) | 1 << 16) // one message, enabled
	return true
}

// Makes a PCI Express device snoop the CPU caches on every access.
// [spec:nvme-pcie-1.4#3.8.5.4] (Enable No Snoop)
no_snoop_disable :: proc "contextless" (dev: ^Device) {
	if capability, ok := capability_find(dev, 0x10); ok {
		control := arch.config_read32(dev.config + capability + 8)
		arch.config_write32(dev.config + capability + 8, control & 0xFFFF &~ (1 << 11)) // zeroes leave the status bits unchanged
	}
}

// Sets Bus Master (bit 2) and Memory Space (bit 1) in the Command register, and records the driver.
device_enable :: proc "contextless" (dev: ^Device, driver: string) {
	dev.driver = driver
	cmd := arch.config_read32(dev.config + 0x04) & 0xFFFF // writing ones would clear status bits
	arch.config_write32(dev.config + 0x04, cmd | 1 << 2 | 1 << 1)
}

// Clears Bus Master, so that the device can no longer access memory. The read flushes writes that are in transit.
dma_disable :: proc "contextless" (dev: ^Device) {
	cmd := arch.config_read32(dev.config + 0x04) & 0xFFFF // writing ones would clear status bits
	arch.config_write32(dev.config + 0x04, cmd &~ (1 << 2))
	arch.config_read32(dev.config + 0x04)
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

// Finds every device through the configuration space that the MCFG table describes. The layout of the table is in the
// PCI Firmware Specification, which is not public.
@(private)
scan :: proc "contextless" () {
	table := acpi.g_mcfg
	for {
		start := dsa.reader_read(&table, u64)
		dsa.reader_skip(&table, 2) // segment group
		first := dsa.reader_read(&table, u8)
		last := dsa.reader_read(&table, u8)
		dsa.reader_skip(&table, 4)
		if table.failed {
			break
		}
		if last < first || !memory.device_map(start + u64(first) << 20, (u64(last - first) + 1) << 20, .Uncached) {
			log.line("WARN", "PCI: unusable configuration space")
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
	if g_count == 0 {
		return
	}
	g_devs = memory.boot_push(Device, g_count)
	g_count = 0
	scan()
	g_devs = g_devs[:min(g_count, len(g_devs))]
	iommu_init()
}
