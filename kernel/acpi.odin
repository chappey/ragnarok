package kernel

import "arch"
import "base"

// Minimal ACPI RSDP/XSDT/FADT/DSDT parser for clean bare-metal S5 poweroff
// on real UEFI hardware as well as QEMU.

ACPI_TABLE_BYTES_MOST :: 4 * 1024 * 1024 // our choice, to catch a corrupt length

g_acpi_pm1a_cnt: u16
g_acpi_pm1b_cnt: u16 // 0 when the machine has only one block
g_acpi_slp_typa: u16
g_acpi_slp_typb: u16
g_acpi_ready:    bool

acpi_read_u32 :: proc "contextless" (addr: u64) -> u32 {
	b := ([^]u8)(uintptr(addr))
	return u32(b[0]) | (u32(b[1]) << 8) | (u32(b[2]) << 16) | (u32(b[3]) << 24)
}

acpi_read_u64 :: proc "contextless" (addr: u64) -> u64 {
	return u64(acpi_read_u32(addr)) | (u64(acpi_read_u32(addr + 4)) << 32)
}

acpi_sig_eq :: proc "contextless" (addr: u64, sig: string) -> bool {
	if addr == 0 || len(sig) != 4 {
		return false
	}
	b := ([^]u8)(uintptr(addr))
	return b[0] == sig[0] && b[1] == sig[1] && b[2] == sig[2] && b[3] == sig[3]
}

acpi_sum_is_zero :: proc "contextless" (addr: u64, length: u32) -> bool {
	sum := u8(0)
	for b in ([^]u8)(uintptr(addr))[:length] {
		sum += b
	}
	return sum == 0
}

// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#system-description-table-header
acpi_table_ok :: proc "contextless" (addr: u64, sig: string) -> bool {
	if !acpi_sig_eq(addr, sig) {
		return false
	}
	length := acpi_read_u32(addr + 4)
	if length < 36 || length > ACPI_TABLE_BYTES_MOST || !acpi_sum_is_zero(addr, length) {
		base.log_prefix("WARN")
		base.log_puts("ACPI: corrupt table ")
		base.log_puts(sig)
		base.log_putc('\n')
		return false
	}
	return true
}

// Reads one sleep type and returns the offset after it.
// https://uefi.org/specs/ACPI/6.6/20_AML_Specification.html#data-objects-encoding
acpi_read_sleep_type :: proc "contextless" (b: [^]u8, at, end: int) -> (value: u16, next: int, ok: bool) {
	if at >= end {
		return
	}
	switch b[at] {
	case 0x00: return 0, at + 1, true // ZeroOp
	case 0x01: return 1, at + 1, true // OneOp
	case 0x0A: // BytePrefix
		if at + 1 < end {
			return u16(b[at + 1]) & 7, at + 2, true
		}
	}
	return
}

// Finds the \_S5 package by its bytes, as we have no AML interpreter.
// https://uefi.org/specs/ACPI/6.6/07_Power_and_Performance_Mgmt.html#system-s5-state-soft-off
acpi_parse_s5_dsdt :: proc "contextless" (dsdt: u64) -> (typa, typb: u16, ok: bool) {
	if !acpi_table_ok(dsdt, "DSDT") {
		return
	}
	dsdt_len := acpi_read_u32(dsdt + 4)
	b := ([^]u8)(uintptr(dsdt))
	limit := int(dsdt_len) - 8
	for i := 36; i < limit; i += 1 {
		if b[i] == '_' && b[i + 1] == 'S' && b[i + 2] == '5' && b[i + 3] == '_' {
			// Verify preceding NameOp (0x08) or backslash prefix to avoid false matches
			if i > 0 && (b[i - 1] == 0x08 || b[i - 1] == '\\' || b[i - 1] == '.') {
				p := i + 4
				if p < int(dsdt_len) && b[p] == 0x12 { // PackageOp
					p += 1
					if p >= int(dsdt_len) { continue }
					// PkgLength: the top 2 bits count the extra length bytes
					// https://uefi.org/specs/ACPI/6.6/20_AML_Specification.html#package-length-encoding
					extra := int(b[p] >> 6)
					p += 1 + extra // skip PkgLength
					p += 1         // skip NumElements
					if p >= int(dsdt_len) { continue }
					a, after_a, a_ok := acpi_read_sleep_type(b, p, int(dsdt_len))
					if !a_ok { continue }
					second, _, b_ok := acpi_read_sleep_type(b, after_a, int(dsdt_len))
					return a, second if b_ok else a, true
				}
			}
		}
	}
	return
}

// The 64-bit field wins over the 32-bit one when it holds an I/O port we can use.
// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#fixed-acpi-description-table-fadt
acpi_fadt_port :: proc "contextless" (fadt: u64, length: u32, x_offset, offset: u32) -> u16 {
	if length >= x_offset + 12 && ([^]u8)(uintptr(fadt))[x_offset] == 1 { // System I/O space
		if port := acpi_read_u64(fadt + u64(x_offset) + 4); port != 0 && port <= 0xFFFF {
			return u16(port)
		}
	}
	return u16(acpi_read_u32(fadt + u64(offset)))
}

acpi_parse_fadt :: proc "contextless" (fadt: u64) {
	fadt_len := acpi_read_u32(fadt + 4)
	if fadt_len < 72 {
		return
	}
	pm1a := acpi_fadt_port(fadt, fadt_len, 172, 64)
	if pm1a == 0 {
		return
	}

	dsdt := u64(0)
	if fadt_len >= 148 {
		dsdt = acpi_read_u64(fadt + 140) // X_DSDT
	}
	if dsdt == 0 {
		dsdt = u64(acpi_read_u32(fadt + 40)) // DSDT
	}

	g_acpi_pm1a_cnt = pm1a
	g_acpi_pm1b_cnt = acpi_fadt_port(fadt, fadt_len, 184, 68)
	g_acpi_slp_typa, g_acpi_slp_typb, g_acpi_ready = acpi_parse_s5_dsdt(dsdt)
}

// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#root-system-description-pointer-rsdp-structure
acpi_init :: proc "contextless" (st: ^EFI_System_Table) {
	g_acpi_ready = false

	if st == nil || st.configuration_table == nil {
		return
	}

	rsdp_20 := u64(0)
	rsdp_10 := u64(0)
	count := int(st.number_of_table_entries)
	for i := 0; i < count; i += 1 {
		ent := st.configuration_table[i]
		if efi_guid_eq(ent.vendor_guid, EFI_ACPI_20_TABLE_GUID) {
			rsdp_20 = u64(uintptr(ent.vendor_table))
		} else if efi_guid_eq(ent.vendor_guid, EFI_ACPI_10_TABLE_GUID) {
			rsdp_10 = u64(uintptr(ent.vendor_table))
		}
	}

	rsdp := rsdp_20 if rsdp_20 != 0 else rsdp_10
	if rsdp == 0 {
		return
	}

	rb := ([^]u8)(uintptr(rsdp))
	if rb[0] != 'R' || rb[1] != 'S' || rb[2] != 'D' || rb[3] != ' ' ||
	   rb[4] != 'P' || rb[5] != 'T' || rb[6] != 'R' || rb[7] != ' ' ||
	   !acpi_sum_is_zero(rsdp, 20) {
		return
	}

	rev := rb[15]
	if rev >= 2 {
		xsdt := acpi_read_u64(rsdp + 24)
		if acpi_table_ok(xsdt, "XSDT") {
			entries := (acpi_read_u32(xsdt + 4) - 36) / 8
			for i := u32(0); i < entries; i += 1 {
				tbl := acpi_read_u64(xsdt + 36 + u64(i) * 8)
				if acpi_sig_eq(tbl, "FACP") && acpi_table_ok(tbl, "FACP") {
					acpi_parse_fadt(tbl)
					return
				}
			}
		}
	}

	rsdt := u64(acpi_read_u32(rsdp + 16))
	if acpi_table_ok(rsdt, "RSDT") {
		entries := (acpi_read_u32(rsdt + 4) - 36) / 4
		for i := u32(0); i < entries; i += 1 {
			tbl := u64(acpi_read_u32(rsdt + 36 + u64(i) * 4))
			if acpi_sig_eq(tbl, "FACP") && acpi_table_ok(tbl, "FACP") {
				acpi_parse_fadt(tbl)
				return
			}
		}
	}
}

// Sets the sleep type and SLP_EN, and keeps every other bit.
// https://uefi.org/specs/ACPI/6.6/04_ACPI_Hardware_Specification.html#pm1-control-registers-2
acpi_sleep :: proc "contextless" (port, sleep_type: u16) {
	arch.outw(port, (arch.inw(port) & ~u16(7 << 10)) | (sleep_type << 10) | (1 << 13))
}

// https://uefi.org/specs/ACPI/6.6/16_Waking_and_Sleeping.html#transitioning-from-the-working-to-the-soft-off-state
acpi_poweroff :: proc "contextless" () {
	if g_acpi_ready && g_acpi_pm1a_cnt != 0 {
		arch.cli()
		acpi_sleep(g_acpi_pm1a_cnt, g_acpi_slp_typa)
		if g_acpi_pm1b_cnt != 0 {
			acpi_sleep(g_acpi_pm1b_cnt, g_acpi_slp_typb)
		}
	}
	arch.poweroff()
}
