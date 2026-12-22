/*
Finds the ACPI tables and powers the machine off with them. Follows ACPI 6.6.
Others call init, before the firmware is left, then poweroff,
and read g_timer_port, g_mcfg and, with madt_next, g_madt, or g_ivrs.
*/
package acpi

import "kernel:arch"
import "kernel:klib"
import "kernel:uefi"

// Minimal ACPI RSDP/XSDT/FADT/DSDT parser for clean bare-metal S5 poweroff
// on real UEFI hardware as well as QEMU.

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
g_ready:    bool

g_timer_port: u16 // the power management timer, 0 when the machine has none

// The tables' entries, or empty when the machine has none.
g_mcfg: klib.Reader
g_madt: klib.Reader
g_ivrs: klib.Reader // what describes an AMD IOMMU

// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#multiple-apic-description-table-madt-format
MADT_CORE     :: u8(0)
MADT_IOAPIC   :: u8(1)
MADT_OVERRIDE :: u8(2)
MADT_CORE_WIDE :: u8(9)

// Takes the next entry off a copy of g_madt. Its reader starts after the type and the length.
madt_next :: proc "contextless" (r: ^klib.Reader) -> (kind: u8, body: klib.Reader, ok: bool) {
	start := r.at
	kind = klib.reader_read(r, u8)
	length := int(klib.reader_read(r, u8))
	if length < 2 || !klib.reader_skip(r, length - 2) {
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
table_open :: proc "contextless" (addr: u64, sig: string) -> (table: klib.Reader, ok: bool) {
	if addr == 0 {
		return
	}
	bytes := ([^]u8)(uintptr(addr))
	if string(bytes[:4]) != sig {
		return
	}
	header := klib.Reader{data = bytes[:HEADER_BYTES], at = 4}
	length := klib.reader_read(&header, u32)
	if length < HEADER_BYTES || length > TABLE_BYTES_MOST || !sum_is_zero(bytes[:length]) {
		klib.log_prefix("WARN")
		klib.log_puts("ACPI: corrupt table ")
		klib.log_puts(sig)
		klib.log_putc('\n')
		return
	}
	return {data = bytes[:length], at = HEADER_BYTES}, true
}

// https://uefi.org/specs/ACPI/6.6/20_AML_Specification.html#data-objects-encoding
@(private)
read_sleep_type :: proc "contextless" (r: ^klib.Reader) -> (value: u16, ok: bool) {
	switch klib.reader_read(r, u8) {
	case 0x00: value = 0 // ZeroOp
	case 0x01: value = 1 // OneOp
	case 0x0A: value = u16(klib.reader_read(r, u8)) & 7 // BytePrefix
	case:      return
	}
	return value, !r.failed
}

// Finds the \_S5 package by its bytes, as we have no AML interpreter.
// https://uefi.org/specs/ACPI/6.6/07_Power_and_Performance_Mgmt.html#system-s5-state-soft-off
@(private)
parse_s5 :: proc "contextless" (dsdt: klib.Reader) -> (typa, typb: u16, ok: bool) {
	aml := dsdt.data
	for i in dsdt.at ..< len(aml) - 4 {
		if string(aml[i:][:4]) != "_S5_" {
			continue
		}
		// A NameOp or a path must come before the name, or this is not its definition.
		if aml[i - 1] != 0x08 && aml[i - 1] != '\\' && aml[i - 1] != '.' {
			continue
		}
		r := klib.Reader{data = aml, at = i + 4}
		if klib.reader_read(&r, u8) != 0x12 { // PackageOp
			continue
		}
		// PkgLength: the top 2 bits count the extra length bytes. NumElements follows it.
		// https://uefi.org/specs/ACPI/6.6/20_AML_Specification.html#package-length-encoding
		extra := int(klib.reader_read(&r, u8) >> 6)
		klib.reader_skip(&r, extra + 1)
		a, a_ok := read_sleep_type(&r)
		if !a_ok {
			continue
		}
		b, b_ok := read_sleep_type(&r)
		return a, b if b_ok else a, true
	}
	return
}

// Reads a 12-byte Generic Address. The result is 0 unless it holds an I/O port we can use.
// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#generic-address-structure-gas
@(private)
read_port :: proc "contextless" (r: ^klib.Reader) -> u16 {
	space := klib.reader_read(r, u8)
	klib.reader_skip(r, 3)
	address := klib.reader_read(r, u64)
	return u16(address) if space == 1 && address <= 0xFFFF else 0
}

// The 64-bit fields win over the 32-bit ones. Old tables end before them, so they read as 0.
// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#fixed-acpi-description-table-fadt
@(private)
parse_fadt :: proc "contextless" (table: klib.Reader) {
	r := table
	r.at = 40
	dsdt := u64(klib.reader_read(&r, u32)) // DSDT
	r.at = 64
	pm1a := u16(klib.reader_read(&r, u32)) // PM1a_CNT_BLK
	pm1b := u16(klib.reader_read(&r, u32)) // PM1b_CNT_BLK
	r.at = 76
	timer := u16(klib.reader_read(&r, u32)) // PM_TMR_BLK
	if r.failed {
		return
	}
	g_timer_port = timer
	r.at = 140
	if x_dsdt := klib.reader_read(&r, u64); x_dsdt != 0 {
		dsdt = x_dsdt
	}
	r.at = 172
	if port := read_port(&r); port != 0 { // X_PM1a_CNT_BLK
		pm1a = port
	}
	if port := read_port(&r); port != 0 { // X_PM1b_CNT_BLK
		pm1b = port
	}
	r.at = 208
	if port := read_port(&r); port != 0 { // X_PM_TMR_BLK
		g_timer_port = port
	}
	if pm1a == 0 {
		return
	}

	g_pm1a_cnt = pm1a
	g_pm1b_cnt = pm1b
	if aml, ok := table_open(dsdt, "DSDT"); ok {
		g_slp_typa, g_slp_typb, g_ready = parse_s5(aml)
	}
}

// Walks a root table, whose entries are addresses of type T. True once it has found the FADT.
@(private)
walk_root :: proc "contextless" (root: klib.Reader, $T: typeid) -> (found: bool) {
	r := root
	for {
		addr := u64(klib.reader_read(&r, T))
		if r.failed {
			return
		}
		if fadt, ok := table_open(addr, "FACP"); ok {
			parse_fadt(fadt)
			found = true
		}
		if mcfg, ok := table_open(addr, "MCFG"); ok {
			g_mcfg = mcfg
			klib.reader_skip(&g_mcfg, 8) // reserved
		}
		if madt, ok := table_open(addr, "APIC"); ok {
			g_madt = madt
			klib.reader_skip(&g_madt, 8) // the APIC's address, and flags
		}
		if ivrs, ok := table_open(addr, "IVRS"); ok {
			g_ivrs = ivrs
			klib.reader_skip(&g_ivrs, 12) // about all IOMMUs, and reserved
		}
	}
}

// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#root-system-description-pointer-rsdp-structure
init :: proc "contextless" (st: ^uefi.System_Table) {
	g_ready = false

	if st == nil || st.configuration_table == nil {
		return
	}

	rsdp_20, rsdp_10: [^]u8
	for entry in st.configuration_table[:st.number_of_table_entries] {
		if uefi.guid_eq(entry.vendor_guid, uefi.ACPI_20_TABLE_GUID) {
			rsdp_20 = ([^]u8)(entry.vendor_table)
		} else if uefi.guid_eq(entry.vendor_guid, uefi.ACPI_10_TABLE_GUID) {
			rsdp_10 = ([^]u8)(entry.vendor_table)
		}
	}
	rsdp := rsdp_20 if rsdp_20 != nil else rsdp_10
	if rsdp == nil || string(rsdp[:8]) != "RSD PTR " || !sum_is_zero(rsdp[:20]) {
		return
	}

	// Revision 0 ends after 20 bytes; later ones add the XSDT.
	revision := rsdp[15]
	r := klib.Reader{data = rsdp[:36 if revision >= 2 else 20], at = 16}
	rsdt_addr := u64(klib.reader_read(&r, u32))
	klib.reader_skip(&r, 4) // Length
	xsdt_addr := klib.reader_read(&r, u64)

	if xsdt, ok := table_open(xsdt_addr, "XSDT"); ok && walk_root(xsdt, u64) {
		return
	}
	if rsdt, ok := table_open(rsdt_addr, "RSDT"); ok {
		walk_root(rsdt, u32)
	}
}

// Sets the sleep type and SLP_EN, and keeps every other bit.
// https://uefi.org/specs/ACPI/6.6/04_ACPI_Hardware_Specification.html#pm1-control-registers-2
@(private)
sleep :: proc "contextless" (port, sleep_type: u16) {
	arch.outw(port, (arch.inw(port) & ~u16(7 << 10)) | (sleep_type << 10) | (1 << 13))
}

// https://uefi.org/specs/ACPI/6.6/16_Waking_and_Sleeping.html#transitioning-from-the-working-to-the-soft-off-state
poweroff :: proc "contextless" () {
	if g_ready && g_pm1a_cnt != 0 {
		arch.cli()
		sleep(g_pm1a_cnt, g_slp_typa)
		if g_pm1b_cnt != 0 {
			sleep(g_pm1b_cnt, g_slp_typb)
		}
	}
	arch.poweroff()
}
