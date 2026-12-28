/*
Finds the cores, hands out interrupt vectors and routes lines and messages to
them. Drivers claim theirs through thread, which wakes the one that waits.
*/
package interrupt

import "kernel:acpi"
import "kernel:arch"
import "kernel:dsa"
import "kernel:log"
import "kernel:memory"

@(private)
VECTOR_FIRST :: 32 // those below are exceptions

Vector :: struct {
	name:     string,
	handler:  proc "contextless" (argument: rawptr), // runs with interrupts off
	argument: rawptr,
}

g_vectors: [256]Vector // as many as the processor has

g_program_interrupted: proc "contextless" () // runs before a program goes on

g_counts: [][256]u64 // by core, then by vector
g_cores: []u32 // the APIC ID of every usable core, this one first

@(private)
g_timer_vector: u8
@(private)
g_next := u8(VECTOR_FIRST)

// Replaces the interrupt controllers of the PC with those of the MADT.
init :: proc "contextless" (timer: proc "contextless" (argument: rawptr)) {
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
			log.line("WARN", "Interrupts: unusable IOAPIC")
			continue
		}
		for pin in 0 ..< io.pins {
			ioapic_write(io, IOAPIC_PINS + 2 * pin, IOAPIC_MASKED)
		}
	}
	g_vectors[arch.VECTOR_SPURIOUS].name = "spurious"
	g_timer_vector = vector_alloc("timer", timer)
	arch.apic_init(g_timer_vector)
	cores_find()
	g_counts = memory.boot_push([256]u64, len(g_cores))
	if arch.apic_id() > 0xFF { // lines and messages have 8 bits for it without an IOMMU
		log.line("WARN", "Interrupts: this core is out of reach for devices")
	}
	arch.sti()
}

// Gets the interrupt controller of a core that has just started ready.
core_enter :: proc "contextless" () {
	arch.apic_init(g_timer_vector)
	arch.sti()
}

// Counts the cores, then writes them down.
@(private)
cores_find :: proc "contextless" () {
	first := arch.apic_id()
	for {
		count := 1
		table := acpi.g_madt
		for {
			kind, body := acpi.madt_next(&table) or_break
			id := core_id(kind, body) or_continue
			if id == first {
				continue
			}
			if count < len(g_cores) {
				g_cores[count] = id
			}
			count += 1
		}
		if g_cores != nil {
			return
		}
		g_cores = memory.boot_push(u32, count)
		g_cores[0] = first
	}
}

// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#processor-local-apic-structure
// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#processor-local-x2apic-structure
@(private)
core_id :: proc "contextless" (kind: u8, body: dsa.Reader) -> (id: u32, ok: bool) {
	r := body
	flags: u32
	switch kind {
	case acpi.MADT_CORE:
		dsa.reader_skip(&r, 1)
		id = u32(dsa.reader_read(&r, u8))
		flags = dsa.reader_read(&r, u32)
		ok = id != 0xFF
	case acpi.MADT_CORE_WIDE:
		dsa.reader_skip(&r, 2)
		id = dsa.reader_read(&r, u32)
		flags = dsa.reader_read(&r, u32)
		ok = id > 0xFE && id != max(u32) // the smaller ones have an entry of the other kind
	}
	return id, ok && !r.failed && flags & 1 != 0
}

// Returns a vector nobody else has, or 0 when they have run out.
vector_alloc :: proc "contextless" (name: string, handler: proc "contextless" (argument: rawptr), argument: rawptr = nil) -> u8 {
	if g_next == arch.VECTOR_SPURIOUS {
		return 0
	}
	vector := g_next
	g_next += 1
	g_vectors[vector] = {name, handler, argument}
	return vector
}

// How many more vector_alloc can hand out.
vectors_free :: proc "contextless" () -> int {
	return int(arch.VECTOR_SPURIOUS - g_next)
}

// Sends one of the 16 lines of the original PC to a vector on this core. `shared` is for the one of ACPI, which may have any
// global number, and which line_close can end.
line_route :: proc "contextless" (line: u16, vector: u8, shared := false) -> bool {
	// A line has the global number it always had, active high and by edge, unless overridden. That of ACPI is active low
	// and by level. ACPI 6.6, table 5.9 (SCI_INT)
	// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#interrupt-source-override-structure
	global, flags := u32(line), u16(0)
	table := acpi.g_madt
	for {
		kind, body := acpi.madt_next(&table) or_break
		if kind != acpi.MADT_OVERRIDE {
			continue
		}
		dsa.reader_skip(&body, 1) // the bus, always ISA
		source := dsa.reader_read(&body, u8)
		target := dsa.reader_read(&body, u32)
		how := dsa.reader_read(&body, u16)
		if !body.failed && u16(source) == line {
			global, flags = target, how
		}
	}
	entry := u32(vector)
	if flags & 3 == 3 || flags & 3 == 0 && shared {
		entry |= 1 << 13 // active low
	}
	if (flags >> 2) & 3 == 3 || (flags >> 2) & 3 == 0 && shared {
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
		if shared {
			g_shared, g_shared_pin = io, pin
		}
		return true
	}
	return false
}

@(private)
g_shared: IOAPIC // where the shared line is
@(private)
g_shared_pin: u32

line_close :: proc "contextless" () {
	ioapic_write(g_shared, g_shared_pin, IOAPIC_MASKED)
}

// What a device must write, and where, to raise the vector on a core: edge, fixed delivery. The
// core is an index into g_cores, and its APIC ID must fit in 8 bits.
// Intel SDM vol. 3, 13.11.1 and 13.11.2
msi_compose :: proc "contextless" (vector: u8, core: u32) -> (address: u64, data: u32) {
	return 0xFEE0_0000 | u64(g_cores[core] & 0xFF) << 12, u32(vector)
}

@(export, link_name="interrupt_handler")
interrupt_handler :: proc "c" (f: ^arch.Interrupt_Frame) {
	g_counts[arch.core().index][f.vector] += 1
	if f.vector == u64(arch.VECTOR_SPURIOUS) { // AMD64 APM vol. 2, 16.4.7
		return
	}
	arch.apic_eoi() // before the handler, as that may go on with another thread
	if vector := g_vectors[f.vector]; vector.handler != nil {
		vector.handler(vector.argument)
	}
	if f.cs & 3 != 0 {
		g_program_interrupted()
	}
}
