package acpi

import "base:intrinsics"
import "kernel:arch"

/*
The power button, if it is a fixed feature. One that needs AML, or a hardware-reduced machine, is not supported: there
only the four-second override works, which is done by the hardware. ACPI 6.6, 4.8.2.2.1
*/
// [spec:acpi-6.6#4.8.2.2.1]

@(private)
SCI_ENABLED :: u16(1 << 0) // SCI_EN in PM1_CNT: events raise an SCI, not an SMI. [spec:acpi-6.6#p153] (table 4.13)
@(private)
BUTTON      :: u16(1 << 8) // PWRBTN in PM1_STS and PM1_EN. [spec:acpi-6.6#p150] (table 4.11) and [spec:acpi-6.6#p152] (table 4.12)
@(private)
OTHER_EVENTS      :: u16(1 << 0 | 1 << 5 | 1 << 9 | 1 << 10) // timer, global lock, sleep button, RTC

@(private)
MODE_US        :: 3_000_000 // our choice, as in Linux: how long the firmware may take to set SCI_EN
@(private)
UNHANDLED_MOST :: 1000 // our choice: interrupts without a button event before the line is given up

g_sci:          u16 // the interrupt line, SCI_INT
g_button_enabled: bool // set by button_open
@(private)
g_has_button:  bool // according to the FADT
@(private)
g_smi_port:    u16
@(private)
g_smi_enable:  u8
@(private)
g_firmware_enables:       [2]u16 // PM1a_EN and PM1b_EN as the firmware left them
@(private)
g_unhandled:   int
@(private)
g_was_pressed: bool

/*
Takes ownership of ACPI events from the firmware if there is a fixed power button, and enables only that event.
Runs before the other cores start. ACPI 6.6, 4.8.2.5 and table 5.9 (SMI_CMD)
https://github.com/torvalds/linux/blob/v6.12/drivers/acpi/acpica/hwacpi.c
*/
// [spec:acpi-6.6#p148] (4.8.2.5), [spec:acpi-6.6#p183] (table 5.9)
button_open :: proc "contextless" () {
	if !g_has_button || g_pm1a_cnt == 0 || g_events[0].port == 0 || g_events[0].bytes < 4 {
		return
	}
	if arch.inw(g_pm1a_cnt) & SCI_ENABLED == 0 {
		if g_smi_port == 0 || g_smi_enable == 0 {
			return
		}
		arch.outb(g_smi_port, g_smi_enable)
		end := arch.tsc_us() + MODE_US
		for {
			is_late := arch.tsc_us() >= end // before the read, as in log.mmio_wait32
			if arch.inw(g_pm1a_cnt) & SCI_ENABLED != 0 {
				break
			}
			if is_late {
				return
			}
			arch.pause()
		}
	}
	for b, i in g_events[:2] {
		if b.port != 0 && b.bytes >= 4 {
			g_firmware_enables[i] = arch.inw(b.port + b.bytes / 2)
		}
	}
	events_clear() // general-purpose events need AML to handle, so their interrupt would never deassert
	button_enable(true)
	g_button_enabled = true
}

@(private)
button_enable :: proc "contextless" (on: bool) {
	for b, i in g_events[:2] {
		if b.port != 0 && b.bytes >= 4 {
			arch.outw(b.port + b.bytes / 2, g_firmware_enables[i] &~ (OTHER_EVENTS | BUTTON) | (BUTTON if on else 0))
		}
	}
}

// Handles the SCI. False if the line must be masked, as something else keeps asserting it.
button_interrupt :: proc "contextless" () -> bool {
	for b in g_events[:2] {
		if b.port == 0 || b.bytes < 4 {
			continue
		}
		if happened := arch.inw(b.port) & (OTHER_EVENTS | BUTTON); happened != 0 {
			arch.outw(b.port, happened) // write 1 to clear
			if happened & BUTTON != 0 {
				intrinsics.atomic_store(&g_was_pressed, true)
				g_unhandled = 0
				return true
			}
		}
	}
	g_unhandled += 1
	if g_unhandled < UNHANDLED_MOST {
		return true
	}
	button_enable(false)
	return false
}

// Whether the button was pressed since the last call.
button_poll :: proc "contextless" () -> bool {
	return intrinsics.atomic_exchange(&g_was_pressed, false)
}