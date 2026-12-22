#+private
package interrupt

import "kernel:arch"
import "kernel:klib"
import "kernel:memory"

// 82093AA, 3.1 and 3.2
IOAPIC_SELECT  :: u64(0x00)
IOAPIC_WINDOW  :: u64(0x10)
IOAPIC_VERSION :: u32(0x01)
IOAPIC_PINS    :: u32(0x10) // two registers each
IOAPIC_MASKED  :: u32(1) << 16

IOAPIC :: struct {
	registers: u64,
	first:     u32, // the global number of its first pin
	pins:      u32,
}

ioapic_read :: proc "contextless" (io: IOAPIC, register: u32) -> u32 {
	arch.mmio_write32(io.registers + IOAPIC_SELECT, register)
	return arch.mmio_read32(io.registers + IOAPIC_WINDOW)
}

ioapic_write :: proc "contextless" (io: IOAPIC, register, value: u32) {
	arch.mmio_write32(io.registers + IOAPIC_SELECT, register)
	arch.mmio_write32(io.registers + IOAPIC_WINDOW, value)
}

// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#i-o-apic-structure
ioapic_open :: proc "contextless" (body: klib.Reader) -> (io: IOAPIC, ok: bool) {
	r := body
	klib.reader_skip(&r, 2) // its ID, and a reserved byte
	io.registers = u64(klib.reader_read(&r, u32))
	io.first = klib.reader_read(&r, u32)
	if r.failed || !memory.device_map(io.registers, 0x20, .Uncached) {
		return
	}
	io.pins = (ioapic_read(io, IOAPIC_VERSION) >> 16) & 0xFF + 1 // 82093AA, 3.2.2
	return io, true
}
