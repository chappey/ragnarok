package acpi

import "kernel:arch"
import "kernel:dsa"

/*
A laptop's embedded controller, for the state of its batteries. The layout of its memory is defined by the AML methods
_BIF and _BST, which we cannot run, so only one family of laptops is supported. Of its memory only the byte that
selects a battery is written. Without a controller no port is accessed.
https://uefi.org/specs/ACPI/6.6/12_Embedded_Controller_Interface_Specification.html
*/

g_ec_control: u16 // EC_SC, or 0 without a controller
g_ec_data:    u16
@(private)
g_ec_is_h8:   bool // its memory has the layout that batteries_read expects

@(private)
EC_OUTPUT_FULL :: u8(1 << 0) // OBF: a byte to read
@(private)
EC_INPUT_FULL  :: u8(1 << 1) // IBF: it has not read the last byte
@(private)
EC_READ        :: u8(0x80)
@(private)
EC_WRITE       :: u8(0x81)
@(private)
EC_US          :: 50_000 // our choice: it usually responds within a millisecond

// https://uefi.org/specs/ACPI/6.6/05_ACPI_Software_Programming_Model.html#embedded-controller-boot-resources-table-ecdt
@(private)
ecdt_parse :: proc "contextless" (table: dsa.Reader) {
	r := table
	control, data := gas_port_read(&r), gas_port_read(&r)
	if control != 0 && data != 0 {
		g_ec_control, g_ec_data = control, data
	}
}

// Without an ECDT: searches the DSDT for the device PNP0C09, followed by its two usual ports.
// https://uefi.org/specs/ACPI/6.6/06_Device_Configuration.html#i-o-port-descriptor
@(private)
ec_find :: proc "contextless" (dsdt: []u8) {
	DEVICE  := [?]u8{0x0C, 0x41, 0xD0, 0x0C, 0x09} // a DWordPrefix and the EISA ID
	DATA    := [?]u8{0x47, 0x01, 0x62, 0x00, 0x62, 0x00}
	CONTROL := [?]u8{0x47, 0x01, 0x66, 0x00, 0x66, 0x00}
	HOTKEYS := "HKEY"
	device, found := bytes_find(dsdt, DEVICE[:])
	if !found {
		return
	}
	_, has_data := bytes_find(dsdt[device:], DATA[:])
	_, has_control := bytes_find(dsdt[device:], CONTROL[:])
	if g_ec_control == 0 && has_data && has_control {
		g_ec_control, g_ec_data = 0x66, 0x62
	}
	_, has_hotkeys := bytes_find(dsdt, transmute([]u8)HOTKEYS)
	MAKER := [6]u8{0x4C, 0x45, 0x4E, 0x4F, 0x56, 0x4F} // the OEMID of the family with that layout
	g_ec_is_h8 = string(dsdt[10:16]) == string(MAKER[:]) && has_hotkeys
}

@(private)
bytes_find :: proc "contextless" (bytes, what: []u8) -> (at: int, ok: bool) {
	for i in 0 ..= len(bytes) - len(what) {
		if string(bytes[i:][:len(what)]) == string(what) {
			return i, true
		}
	}
	return
}

@(private)
ec_wait :: proc "contextless" (mask, want: u8) -> bool {
	end := arch.tsc_us() + EC_US
	for {
		is_late := arch.tsc_us() >= end // before the read, as in log.mmio_wait32
		if arch.inb(g_ec_control) & mask == want {
			return true
		}
		if is_late {
			return false
		}
		arch.pause()
	}
}

// Reads one byte of the controller's memory.
// https://uefi.org/specs/ACPI/6.6/12_Embedded_Controller_Interface_Specification.html#read-embedded-controller-rd-ec-0x80
@(private)
ec_read :: proc "contextless" (address: u8) -> (value: u8, ok: bool) {
	ec_wait(EC_INPUT_FULL | EC_OUTPUT_FULL, 0) or_return // the firmware may be using it
	arch.outb(g_ec_control, EC_READ)
	ec_wait(EC_INPUT_FULL, 0) or_return
	arch.outb(g_ec_data, address)
	ec_wait(EC_OUTPUT_FULL, EC_OUTPUT_FULL) or_return
	return arch.inb(g_ec_data), true
}

// https://uefi.org/specs/ACPI/6.6/12_Embedded_Controller_Interface_Specification.html#write-embedded-controller-wr-ec-0x81
@(private)
ec_write :: proc "contextless" (address, value: u8) -> bool {
	ec_wait(EC_INPUT_FULL | EC_OUTPUT_FULL, 0) or_return
	arch.outb(g_ec_control, EC_WRITE)
	ec_wait(EC_INPUT_FULL, 0) or_return
	arch.outb(g_ec_data, address)
	ec_wait(EC_INPUT_FULL, 0) or_return
	arch.outb(g_ec_data, value)
	return ec_wait(EC_INPUT_FULL, 0)
}

Battery :: struct {
	is_present, is_charging, is_discharging: bool,
}

// Not ok without a controller, on a timeout, or if the layout is unknown.
// The layout: h8/acpi/battery.asl in src/ec/ of coreboot 26.12
batteries_read :: proc "contextless" () -> (batteries: [2]Battery, ok: bool) {
	BATTERIES_AT :: 0x38
	if g_ec_control == 0 || !g_ec_is_h8 {
		return
	}
	for &b, i in batteries {
		state := ec_read(BATTERIES_AT + u8(i)) or_return
		b = {state & (1 << 7) != 0, state & (1 << 5) != 0, state & (1 << 6) != 0}
		if b.is_charging && b.is_discharging { // contradictory, so the layout is a different one
			return {}, false
		}
	}
	return batteries, true
}

BATTERY_MS :: 20 // our choice: some controllers are slow to switch

// Selects the battery that battery_charge reads, BATTERY_MS later.
// The layout: h8/acpi/ec.asl in src/ec/ of coreboot 26.12
battery_select :: proc "contextless" (i: int) -> bool {
	PAGE_AT :: 0x81 // high nibble: battery; low nibble: page, 0 for the charge
	return g_ec_control != 0 && g_ec_is_h8 && ec_write(PAGE_AT, u8(i << 4))
}

// Both values have the same unit, which depends on the battery. Not ok if they are implausible.
battery_charge :: proc "contextless" () -> (left, full: u32, ok: bool) {
	CHARGE_AT :: 0xA0
	bytes: [4]u8
	for &b, i in bytes {
		b = ec_read(CHARGE_AT + u8(i)) or_return
	}
	left, full = u32(bytes[0]) | u32(bytes[1]) << 8, u32(bytes[2]) | u32(bytes[3]) << 8
	return left, full, full != 0 && full != 0xFFFF && left <= full + full / 8 // a worn battery can report slightly more than full
}