/*
Finds the ACPI tables, and powers the machine off or resets it with them. Follows ACPI 6.6.
Others call init, before the firmware is left, then poweroff or reboot,
and read g_timer_port, g_mcfg and, with madt_next, g_madt, or g_ivrs. ec.odin asks about batteries.
*/
package acpi

import "kernel:arch"
import "kernel:dsa"
import "kernel:log"
import "kernel:memory"
import "kernel:uefi"

@(private)
HEADER_BYTES :: 36
@(private)
TABLE_BYTES_MOST :: 4 * 1024 * 1024 // our choice, to catch a corrupt length

g_pm1a_cnt: u16
@(private)
g_pm1b_cnt: u16 // 0 when the machine has only one block
g_slp_typa: u16
@(private)
g_slp_typb: u16
g_can_poweroff:    bool // poweroff knows how

// Ports that say what has happened, and in their second half what of it may interrupt or wake the machine.
@(private)
Event_Block :: struct {
	port, bytes: u16, // 0 if the machine has none
}
@(private)
g_events: [4]Event_Block // PM1a, PM1b, GPE0 and GPE1

@(private)
g_reset_port:    u16 // the reset register if it is a port, or 0
@(private)
g_reset_address: u64 // or if it is in memory, or 0
@(private)
g_reset_value:   u8

g_has_8042: bool // the controller for a keyboard that is no USB one

g_timer_port: u16 // the power management timer, 0 when the machine has none

// The tables' entries, or empty when the machine has none.
g_mcfg: dsa.Reader
g_madt: dsa.Reader
g_ivrs: dsa.Reader // what describes an AMD IOMMU

// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#multiple-apic-description-table-madt-format
MADT_LAPIC     :: u8(0)
MADT_IOAPIC   :: u8(1)
MADT_OVERRIDE :: u8(2)
MADT_X2APIC :: u8(9)

// Takes the next entry off a copy of g_madt. Its reader starts after the type and the length.
madt_next :: proc "contextless" (r: ^dsa.Reader) -> (kind: u8, body: dsa.Reader, ok: bool) {
	start := r.at
	kind = dsa.reader_read(r, u8)
	length := int(dsa.reader_read(r, u8))
	if length < 2 || !dsa.reader_skip(r, length - 2) {
		return
	}
	return kind, {data = r.data[start:][:length], at = 2}, true
}

@(private)
sum_is_zero :: proc "contextless" (bytes: []u8) -> bool {
	sum := u8(0)
	for b in bytes {
		sum += b
	}
	return sum == 0
}

// Checks a table's signature, length and checksum. The reader starts after the header.
// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#system-description-table-header
@(private)
table_open :: proc "contextless" (addr: u64, sig: string) -> (table: dsa.Reader, ok: bool) {
	if addr == 0 {
		return
	}
	bytes := ([^]u8)(uintptr(addr))
	if string(bytes[:4]) != sig {
		return
	}
	header := dsa.Reader{data = bytes[:HEADER_BYTES], at = 4}
	length := dsa.reader_read(&header, u32)
	if length < HEADER_BYTES || length > TABLE_BYTES_MOST || !sum_is_zero(bytes[:length]) {
		log.line("WARN", "ACPI: corrupt table ", sig)
		return
	}
	return {data = bytes[:length], at = HEADER_BYTES}, true
}

// https://uefi.org/specs/ACPI/6.6/20_AML_Specification.html#data-objects-encoding
@(private)
sleep_type_read :: proc "contextless" (r: ^dsa.Reader) -> (value: u16, ok: bool) {
	switch dsa.reader_read(r, u8) {
	case 0x00: value = 0 // ZeroOp
	case 0x01: value = 1 // OneOp
	case 0x0A: value = u16(dsa.reader_read(r, u8)) & 7 // BytePrefix
	case:      return
	}
	return value, !r.failed
}

// Finds the \_S5 package by its bytes, as we have no AML interpreter.
// https://uefi.org/specs/ACPI/6.6/07_Power_and_Performance_Mgmt.html#system-s5-state-soft-off
@(private)
s5_parse :: proc "contextless" (dsdt: dsa.Reader) -> (typa, typb: u16, ok: bool) {
	aml := dsdt.data
	for i in dsdt.at ..< len(aml) - 4 {
		if string(aml[i:][:4]) != "_S5_" {
			continue
		}
		// A NameOp or a path must come before the name, or this is not its definition.
		if aml[i - 1] != 0x08 && aml[i - 1] != '\\' && aml[i - 1] != '.' {
			continue
		}
		r := dsa.Reader{data = aml, at = i + 4}
		if dsa.reader_read(&r, u8) != 0x12 { // PackageOp
			continue
		}
		// PkgLength: the top 2 bits count the extra length bytes. NumElements follows it.
		// https://uefi.org/specs/ACPI/6.6/20_AML_Specification.html#package-length-encoding
		extra := int(dsa.reader_read(&r, u8) >> 6)
		dsa.reader_skip(&r, extra + 1)
		a, a_ok := sleep_type_read(&r)
		if !a_ok {
			continue
		}
		b, b_ok := sleep_type_read(&r)
		return a, b if b_ok else a, true
	}
	return
}

// Reads a 12-byte Generic Address. The result is 0 unless it holds an I/O port we can use.
// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#generic-address-structure-gas
@(private)
gas_port_read :: proc "contextless" (r: ^dsa.Reader) -> u16 {
	space := dsa.reader_read(r, u8)
	dsa.reader_skip(r, 3)
	address := dsa.reader_read(r, u64)
	return u16(address) if space == 1 && address <= 0xFFFF else 0
}

// The 64-bit fields win over the 32-bit ones. Old tables end before them, so they read as 0.
// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#fixed-acpi-description-table-fadt
@(private)
fadt_parse :: proc "contextless" (table: dsa.Reader) {
	r := table
	r.at = 40
	dsdt := u64(dsa.reader_read(&r, u32)) // DSDT
	r.at = 64
	pm1a := u16(dsa.reader_read(&r, u32)) // PM1a_CNT_BLK
	pm1b := u16(dsa.reader_read(&r, u32)) // PM1b_CNT_BLK
	r.at = 76
	timer := u16(dsa.reader_read(&r, u32)) // PM_TMR_BLK
	if r.failed {
		return
	}
	r.at = 46
	g_sci, g_smi_port = dsa.reader_read(&r, u16), u16(dsa.reader_read(&r, u32))
	g_smi_enable = dsa.reader_read(&r, u8) // ACPI_ENABLE
	g_timer_port = timer
	// Tables before version 3 have no IAPC_BOOT_ARCH, and the machines with those all have one.
	r.at = 109
	flags := dsa.reader_read(&r, u16)
	g_has_8042 = r.failed || table.data[8] < 3 || flags & (1 << 1) != 0
	r.failed = false
	r.at = 112
	features := dsa.reader_read(&r, u32)
	g_has_button = !r.failed && features & (1 << 4 | 1 << 20) == 0 // PWR_BUTTON, that it is no fixed one, and HW_REDUCED_ACPI
	if features & (1 << 10) != 0 { // RESET_REG_SUP
		as_port := r
		g_reset_port = gas_port_read(&as_port)
		if dsa.reader_read(&r, u8) == 0 { // in memory
			dsa.reader_skip(&r, 3)
			g_reset_address = dsa.reader_read(&r, u64)
		}
		r.at = 128
		g_reset_value = dsa.reader_read(&r, u8)
	}
	r.failed = false
	r.at = 140
	if x_dsdt := dsa.reader_read(&r, u64); x_dsdt != 0 {
		dsdt = x_dsdt
	}
	r.at = 172
	if port := gas_port_read(&r); port != 0 { // X_PM1a_CNT_BLK
		pm1a = port
	}
	if port := gas_port_read(&r); port != 0 { // X_PM1b_CNT_BLK
		pm1b = port
	}
	r.at = 208
	if port := gas_port_read(&r); port != 0 { // X_PM_TMR_BLK
		g_timer_port = port
	}
	if pm1a == 0 {
		return
	}
	// Where the FADT has the 32-bit address, the 64-bit one and the length of each.
	FIELDS :: [len(g_events)][3]int{{56, 148, 88}, {60, 160, 88}, {80, 220, 92}, {84, 232, 93}}
	for at, i in FIELDS {
		narrow := dsa.Reader{data = table.data, at = at[0]}
		wide   := dsa.Reader{data = table.data, at = at[1]}
		length := dsa.Reader{data = table.data, at = at[2]}
		port := u16(dsa.reader_read(&narrow, u32))
		if wide_port := gas_port_read(&wide); wide_port != 0 {
			port = wide_port
		}
		g_events[i] = {port, u16(dsa.reader_read(&length, u8))}
	}

	g_pm1a_cnt = pm1a
	g_pm1b_cnt = pm1b
	if aml, ok := table_open(dsdt, "DSDT"); ok {
		g_slp_typa, g_slp_typb, g_can_poweroff = s5_parse(aml)
		ec_find(aml.data)
	}
}

// Walks a root table, whose entries are addresses of type T. True once it has found the FADT.
@(private)
root_walk :: proc "contextless" (root: dsa.Reader, $T: typeid) -> (found: bool) {
	r := root
	for {
		addr := u64(dsa.reader_read(&r, T))
		if r.failed {
			return
		}
		if fadt, ok := table_open(addr, "FACP"); ok {
			fadt_parse(fadt)
			found = true
		}
		if mcfg, ok := table_open(addr, "MCFG"); ok {
			g_mcfg = mcfg
			dsa.reader_skip(&g_mcfg, 8) // reserved
		}
		if madt, ok := table_open(addr, "APIC"); ok {
			g_madt = madt
			dsa.reader_skip(&g_madt, 8) // the APIC's address, and flags
		}
		if ecdt, ok := table_open(addr, "ECDT"); ok {
			ecdt_parse(ecdt)
		}
		if ivrs, ok := table_open(addr, "IVRS"); ok {
			g_ivrs = ivrs
			dsa.reader_skip(&g_ivrs, 12) // about all IOMMUs, and reserved
		}
	}
}

// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#root-system-description-pointer-rsdp-structure
init :: proc "contextless" (st: ^uefi.System_Table) {
	if st == nil || st.configuration_table == nil {
		return
	}
	rsdp_20, rsdp_10: [^]u8
	for entry in st.configuration_table[:st.number_of_table_entries] {
		if entry.vendor_guid == uefi.ACPI_20_TABLE_GUID {
			rsdp_20 = ([^]u8)(entry.vendor_table)
		} else if entry.vendor_guid == uefi.ACPI_10_TABLE_GUID {
			rsdp_10 = ([^]u8)(entry.vendor_table)
		}
	}
	rsdp := rsdp_20 if rsdp_20 != nil else rsdp_10
	if rsdp == nil || string(rsdp[:8]) != "RSD PTR " || !sum_is_zero(rsdp[:20]) {
		return
	}

	// Revision 0 ends after 20 bytes; later ones add the XSDT.
	revision := rsdp[15]
	r := dsa.Reader{data = rsdp[:36 if revision >= 2 else 20], at = 16}
	rsdt_addr := u64(dsa.reader_read(&r, u32))
	dsa.reader_skip(&r, 4) // Length
	xsdt_addr := dsa.reader_read(&r, u64)

	if xsdt, ok := table_open(xsdt_addr, "XSDT"); ok && root_walk(xsdt, u64) {
		return
	}
	if rsdt, ok := table_open(rsdt_addr, "RSDT"); ok {
		root_walk(rsdt, u32)
	}
}

// Forgets every event, and lets no general-purpose one wake the machine, or one that has already happened could
// start it again at once.
// https://uefi.org/specs/ACPI/6.6/04_ACPI_Hardware_Specification.html#general-purpose-event-register-blocks
@(private)
events_clear :: proc "contextless" () {
	for b, i in g_events {
		switch {
		case b.port == 0 || b.bytes < 2:
		case i < 2: // PM1: ones clear, and what the firmware lets wake it stays
			arch.outw(b.port, arch.inw(b.port))
			if g_firmware_enables[i] != 0 {
				arch.outw(b.port + b.bytes / 2, g_firmware_enables[i])
			}
		case:
			half := b.bytes / 2
			for at in b.port ..< b.port + half {
				arch.outb(at + half, 0)
				arch.outb(at, 0xFF)
			}
		}
	}
}

@(private)
SLEEP_TYPE   :: u16(7 << 10)
@(private)
SLEEP_ENABLE :: u16(1 << 13)

@(private)
OFF_US :: 10_000_000 // our choice, and that of Linux: some chipsets are slow to look

// Keeps every bit but those about sleep.
// https://uefi.org/specs/ACPI/6.6/04_ACPI_Hardware_Specification.html#pm1-control-registers-2
@(private)
sleep_set :: proc "contextless" (enable: u16) {
	arch.outw(g_pm1a_cnt, arch.inw(g_pm1a_cnt) &~ (SLEEP_TYPE | SLEEP_ENABLE) | g_slp_typa << 10 | enable)
	if g_pm1b_cnt != 0 {
		arch.outw(g_pm1b_cnt, arch.inw(g_pm1b_cnt) &~ (SLEEP_TYPE | SLEEP_ENABLE) | g_slp_typb << 10 | enable)
	}
}

/*
Returns only if the machine stays on. The type goes first and alone, as some hardware needs that. The _PTS
method that should run before is AML, for which we have no interpreter.
https://uefi.org/specs/ACPI/6.6/16_Waking_and_Sleeping.html#transitioning-from-the-working-to-the-soft-off-state
https://github.com/torvalds/linux/blob/v6.12/drivers/acpi/acpica/hwsleep.c
*/
poweroff :: proc "contextless" () {
	arch.cli()
	if g_can_poweroff {
		events_clear()
		sleep_set(0)
		sleep_set(SLEEP_ENABLE)
	} else {
		arch.poweroff() // through the ports of virtual machines
	}
	arch.delay(OFF_US)
}

@(private)
RESET_US :: 50_000 // our choice: a reset takes effect at once, or within a millisecond

/*
Starts the machine over, with the first of these that works: the register that the FADT names, the chipset's
own, the keyboard controller, and a fault while handling a fault. A register in the configuration space
of PCI is left out, as the chipset's does the same.
https://uefi.org/specs/ACPI/6.6/04_ACPI_Hardware_Specification.html#reset-register
https://github.com/torvalds/linux/blob/v6.12/arch/x86/kernel/reboot.c
*/
reboot :: proc "contextless" () -> ! {
	CHIPSET  :: 0xCF9
	KEYBOARD :: 0x64
	arch.cli()
	arch.write_cr3(u64(memory.root())) // those of a program would lack what is mapped only now
	if g_reset_port != 0 {
		arch.outb(g_reset_port, g_reset_value)
		arch.delay(RESET_US)
	} else if g_reset_address != 0 && memory.device_map(g_reset_address, 1, .Uncached) {
		arch.mmio_write8(g_reset_address, g_reset_value)
		arch.delay(RESET_US)
	}

	kept := arch.inb(CHIPSET) &~ 6
	arch.outb(CHIPSET, kept | 2) // the kind of reset, and then the reset
	arch.delay(50)
	arch.outb(CHIPSET, kept | 6)
	arch.delay(RESET_US)

	if g_has_8042 {
		for end := arch.tsc_us() + RESET_US; arch.inb(KEYBOARD) & 2 != 0 && arch.tsc_us() < end; { // it still reads
			arch.pause()
		}
		arch.outb(KEYBOARD, 0xFE)
		arch.delay(RESET_US)
	}

	nothing: [10]u8 // a table without a single handler
	arch.load_idt(&nothing)
	arch.trap()
}
