/*
Finds PCI devices and reads their configuration. Others call init once, then
find_class, enable_mmio_dma and bar_map.
*/
package pci

import "../arch"
import "../memory"

@(private)
CONFIG_ADDR :: u16(0xCF8)
@(private)
CONFIG_DATA :: u16(0xCFC)
@(private)
MAX_DEVICES :: 64

Device :: struct {
	bus:       u8,
	slot:      u8,
	func:      u8,
	vendor_id: u16,
	device_id: u16,
	class:     u8,
	subclass:  u8,
	progif:    u8,
	header:    u8,
	irq_line:  u8,
}

g_devs:  [MAX_DEVICES]Device
g_count: int

@(private)
addr :: proc "contextless" (bus, slot, func, offset: u8) -> u32 {
	return (u32(1) << 31) |
		(u32(bus) << 16) |
		(u32(slot & 0x1F) << 11) |
		(u32(func & 0x07) << 8) |
		u32(offset & 0xFC)
}

@(private)
read32 :: proc "contextless" (bus, slot, func, offset: u8) -> u32 {
	arch.outl(CONFIG_ADDR, addr(bus, slot, func, offset))
	return arch.inl(CONFIG_DATA)
}

@(private)
write32 :: proc "contextless" (bus, slot, func, offset: u8, val: u32) {
	arch.outl(CONFIG_ADDR, addr(bus, slot, func, offset))
	arch.outl(CONFIG_DATA, val)
}

@(private)
read16 :: proc "contextless" (bus, slot, func, offset: u8) -> u16 {
	v := read32(bus, slot, func, offset)
	return u16((v >> ((offset & 2) * 8)) & 0xFFFF)
}

@(private)
read8 :: proc "contextless" (bus, slot, func, offset: u8) -> u8 {
	v := read32(bus, slot, func, offset)
	return u8((v >> ((offset & 3) * 8)) & 0xFF)
}

// Maps the registers behind a memory BAR and returns their address, or 0 if there are none.
bar_map :: proc "contextless" (dev: ^Device, index: u8) -> u64 {
	offset := 0x10 + index * 4
	low := read32(dev.bus, dev.slot, dev.func, offset)
	if low == 0 || low & 1 != 0 { // empty, or I/O ports
		return 0
	}
	wide := (low >> 1) & 3 == 2 && index < 5
	high := read32(dev.bus, dev.slot, dev.func, offset + 4) if wide else 0

	// Written with ones, a BAR keeps only the bits above its size. It must not decode meanwhile.
	command := read32(dev.bus, dev.slot, dev.func, 0x04)
	write32(dev.bus, dev.slot, dev.func, 0x04, command & 0xFFFC)
	mask := u64(0xFFFF_FFFF) << 32
	write32(dev.bus, dev.slot, dev.func, offset, 0xFFFF_FFFF)
	mask |= u64(read32(dev.bus, dev.slot, dev.func, offset) & 0xFFFF_FFF0)
	write32(dev.bus, dev.slot, dev.func, offset, low)
	if wide {
		write32(dev.bus, dev.slot, dev.func, offset + 4, 0xFFFF_FFFF)
		mask = mask & 0xFFFF_FFFF | u64(read32(dev.bus, dev.slot, dev.func, offset + 4)) << 32
		write32(dev.bus, dev.slot, dev.func, offset + 4, high)
	}
	write32(dev.bus, dev.slot, dev.func, 0x04, command & 0xFFFF)

	address := u64(high) << 32 | u64(low & 0xFFFF_FFF0)
	return address if memory.device_map(address, ~mask + 1, .Uncached) else 0
}

// Enable Bus Master (bit 2) and Memory Space (bit 1) in PCI Command register
enable_mmio_dma :: proc "contextless" (dev: ^Device) {
	cmd := read32(dev.bus, dev.slot, dev.func, 0x04)
	cmd |= (1 << 1) | (1 << 2)
	write32(dev.bus, dev.slot, dev.func, 0x04, cmd)
}

@(private)
scan_func :: proc "contextless" (bus, slot, func: u8) {
	id := read32(bus, slot, func, 0x00)
	vendor := u16(id & 0xFFFF)
	if vendor == 0xFFFF || vendor == 0x0000 {
		return
	}
	if g_count >= MAX_DEVICES {
		return
	}
	cls := read32(bus, slot, func, 0x08)
	hdr := read8(bus, slot, func, 0x0E)
	irq := read8(bus, slot, func, 0x3C)

	g_devs[g_count] = Device{
		bus       = bus,
		slot      = slot,
		func      = func,
		vendor_id = vendor,
		device_id = u16(id >> 16),
		progif    = u8((cls >> 8) & 0xFF),
		subclass  = u8((cls >> 16) & 0xFF),
		class     = u8((cls >> 24) & 0xFF),
		header    = hdr,
		irq_line  = irq,
	}
	g_count += 1
}

init :: proc "contextless" () {
	g_count = 0
	for bus := u32(0); bus < 256; bus += 1 {
		for slot := u32(0); slot < 32; slot += 1 {
			vendor := read16(u8(bus), u8(slot), 0, 0x00)
			if vendor == 0xFFFF || vendor == 0x0000 {
				continue
			}
			scan_func(u8(bus), u8(slot), 0)
			hdr := read8(u8(bus), u8(slot), 0, 0x0E)
			if (hdr & 0x80) != 0 { // Multi-function device
				for fn := u32(1); fn < 8; fn += 1 {
					scan_func(u8(bus), u8(slot), u8(fn))
				}
			}
		}
	}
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
