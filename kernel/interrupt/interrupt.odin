/*
Finds the cores, allocates interrupt vectors, and routes interrupt lines and MSIs.
Drivers allocate vectors with thread.vector_alloc, which raises an Event.
*/
package interrupt

import "kernel:acpi"
import "kernel:arch"
import "kernel:dsa"
import "kernel:log"
import "kernel:memory"

@(private)
VECTOR_FIRST :: 32 // 0 to 31 are exceptions

Vector :: struct {
	name:     string,
	handler:  proc "contextless" (argument: rawptr), // runs with interrupts off
	argument: rawptr,
}

g_vectors: [256]Vector // indexed like the IDT

g_program_interrupted: proc "contextless" () // called before an interrupt returns to Ring 3

g_counts: [][256]u64 // by core, then by vector
g_cores: []u32 // the APIC ID of every usable core, the boot core first

@(private)
g_timer_vector: u8
@(private)
g_next := u8(VECTOR_FIRST)

// Masks the 8259s and all IOAPIC pins, then starts the local APIC of the boot core.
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
	if arch.apic_id() > 0xFF { // without interrupt remapping, the destination has 8 bits
		log.line("WARN", "Interrupts: this core is out of reach for devices")
	}
	arch.sti()
}

// Starts the local APIC of the calling core.
core_enter :: proc "contextless" () {
	arch.apic_init(g_timer_vector)
	arch.sti()
}

// Fills g_cores from the MADT: the first pass counts, the second stores.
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
	case acpi.MADT_LAPIC:
		dsa.reader_skip(&r, 1)
		id = u32(dsa.reader_read(&r, u8))
		flags = dsa.reader_read(&r, u32)
		ok = id != 0xFF
	case acpi.MADT_X2APIC:
		dsa.reader_skip(&r, 2)
		id = dsa.reader_read(&r, u32)
		flags = dsa.reader_read(&r, u32)
		ok = id > 0xFE && id != max(u32) // smaller IDs have a MADT_CORE entry
	}
	return id, ok && !r.failed && flags & 1 != 0
}

// Returns an unused vector, or 0 if there is none. Vectors are never freed.
vector_alloc :: proc "contextless" (name: string, handler: proc "contextless" (argument: rawptr), argument: rawptr = nil) -> u8 {
	if g_next == arch.VECTOR_SPURIOUS {
		return 0
	}
	vector := g_next
	g_next += 1
	g_vectors[vector] = {name, handler, argument}
	return vector
}

// The number of vectors that vector_alloc can still return.
vectors_free :: proc "contextless" () -> int {
	return int(arch.VECTOR_SPURIOUS - g_next)
}

// Routes an ISA IRQ to a vector on the calling core. `shared` is for the ACPI interrupt (SCI), which can have any global
// number and which line_close masks again.
line_route :: proc "contextless" (line: u16, vector: u8, shared := false) -> bool {
	// Unless overridden, an ISA IRQ keeps its number and is active high and edge-triggered. The SCI is active low and
	// level-triggered. [spec:acpi-6.6#p183] (table 5.9) (SCI_INT)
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
		entry |= 1 << 15 // level-triggered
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
		ioapic_write(io, pin, entry) // [spec:ioapic#p11] (3.2.4)
		if shared {
			g_shared, g_shared_pin = io, pin
		}
		return true
	}
	return false
}

@(private)
g_shared: IOAPIC // the one with the shared line
@(private)
g_shared_pin: u32

line_close :: proc "contextless" () {
	ioapic_write(g_shared, g_shared_pin, IOAPIC_MASKED)
}

// Returns the MSI address and data for a vector on a core: edge-triggered, fixed delivery. The core is an
// index into g_cores, and its APIC ID must fit in 8 bits.
// [spec:intel-sdm#p3605] (vol. 3, 13.11.1) and [spec:intel-sdm#p3606] (vol. 3, 13.11.2)
msi_compose :: proc "contextless" (vector: u8, core: u32) -> (address: u64, data: u32) {
	return 0xFEE0_0000 | u64(g_cores[core] & 0xFF) << 12, u32(vector)
}

@(export, link_name="interrupt_handler")
interrupt_handler :: proc "c" (f: ^arch.Interrupt_Frame) {
	g_counts[arch.core().index][f.vector] += 1
	if f.vector == u64(arch.VECTOR_SPURIOUS) { // [spec:amd64-apm#p1134] (vol. 2, 16.4.7)
		return
	}
	arch.apic_eoi() // before the handler, which may switch threads
	if vector := g_vectors[f.vector]; vector.handler != nil {
		vector.handler(vector.argument)
	}
	if f.cs & 3 != 0 {
		g_program_interrupted()
	}
}
