/*
Hands out interrupt vectors and routes lines and messages to them. An interrupt
only wakes the kernel: the code that waits looks at the device itself.
*/
package interrupt

import "../acpi"
import "../arch"
import "../base"

@(private)
VECTOR_FIRST :: 32 // those below are exceptions

Vector :: struct {
	name:  string,
	count: u64,
}

g_vectors: [256]Vector // as many as the processor has

@(private)
g_next := u8(VECTOR_FIRST)

// Replaces the interrupt controllers of the PC with those of the MADT.
init :: proc "contextless" () {
	// Both 8259s may still be wired up beside the IOAPIC, so mask all their lines.
	// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#platforms-with-apic-and-dual-8259-support
	arch.outb(0x21, 0xFF)
	arch.outb(0xA1, 0xFF)

	table := acpi.g_madt
	for {
		kind, body := acpi.madt_next(&table) or_break
		if kind != acpi.MADT_IOAPIC {
			continue
		}
		io, ok := ioapic_open(body)
		if !ok {
			base.log_line("WARN", "Interrupts: unusable IOAPIC")
			continue
		}
		for pin in 0 ..< io.pins {
			ioapic_write(io, IOAPIC_PINS + 2 * pin, IOAPIC_MASKED)
		}
	}
	g_vectors[arch.VECTOR_SPURIOUS].name = "spurious"
	arch.apic_init(vector_claim("timer"))
	if arch.apic_id() > 0xFF { // lines and messages have 8 bits for it without an IOMMU
		base.log_line("WARN", "Interrupts: this core is out of reach for devices")
	}
	arch.sti()
}

// Returns a vector nobody else has, or 0 when they have run out.
vector_claim :: proc "contextless" (name: string) -> u8 {
	if g_next == arch.VECTOR_SPURIOUS {
		return 0
	}
	vector := g_next
	g_next += 1
	g_vectors[vector].name = name
	return vector
}

// Sends one of the 16 lines of the original PC to a vector on this core.
line_route :: proc "contextless" (line: u8, vector: u8) -> bool {
	// A line has the global number it always had, active high and by edge, unless overridden.
	// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#interrupt-source-override-structure
	global, flags := u32(line), u16(0)
	table := acpi.g_madt
	for {
		kind, body := acpi.madt_next(&table) or_break
		if kind != acpi.MADT_OVERRIDE {
			continue
		}
		base.reader_skip(&body, 1) // the bus, always ISA
		source := base.reader_read(&body, u8)
		target := base.reader_read(&body, u32)
		how := base.reader_read(&body, u16)
		if !body.failed && source == line {
			global, flags = target, how
		}
	}
	entry := u32(vector)
	if flags & 3 == 3 {
		entry |= 1 << 13 // active low
	}
	if (flags >> 2) & 3 == 3 {
		entry |= 1 << 15 // by level
	}

	table = acpi.g_madt
	for {
		kind, body := acpi.madt_next(&table) or_break
		if kind != acpi.MADT_IOAPIC {
			continue
		}
		io := ioapic_open(body) or_continue
		if global < io.first || global - io.first >= io.pins {
			continue
		}
		pin := IOAPIC_PINS + 2 * (global - io.first)
		ioapic_write(io, pin, IOAPIC_MASKED)
		ioapic_write(io, pin + 1, arch.apic_id() << 24)
		ioapic_write(io, pin, entry) // 82093AA, 3.2.4
		return true
	}
	return false
}

// What a device must write, and where, to raise the vector on this core: edge, fixed delivery.
// Intel SDM vol. 3, 13.11.1 and 13.11.2
message :: proc "contextless" (vector: u8) -> (address: u64, data: u32) {
	return 0xFEE0_0000 | u64(arch.apic_id() & 0xFF) << 12, u32(vector)
}

@(export, link_name="interrupt_handler")
interrupt_handler :: proc "c" (f: ^arch.Interrupt_Frame) {
	g_vectors[f.vector].count += 1
	if f.vector != u64(arch.VECTOR_SPURIOUS) { // AMD64 APM vol. 2, 16.4.7
		arch.apic_end()
	}
}

// Sleeps until any interrupt or until tsc_us reaches the deadline; 0 sets none. Call it with
// interrupts off, after finding nothing to do: one that arrives in between still ends the sleep.
wait :: proc "contextless" (deadline_us: u64 = 0) {
	left := u64(0)
	if deadline_us != 0 {
		now := arch.tsc_us()
		if now >= deadline_us {
			return
		}
		left = deadline_us - now
	}
	arch.apic_timer_start(left)
	arch.sti_hlt()
	arch.cli()
}

sleep_ms :: proc "contextless" (ms: u64) {
	arch.cli()
	defer arch.sti()
	end := arch.tsc_us() + ms * 1000
	for arch.tsc_us() < end {
		wait(end)
	}
}
