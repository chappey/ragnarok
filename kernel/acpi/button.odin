package acpi

import "base:intrinsics"
import "kernel:arch"

/*
The power button, where it is one of the fixed features. One that needs AML, or a machine with reduced hardware, has
none that we can hear, and only holding it for four seconds works, which the hardware does by itself.
ACPI 6.6, 4.8.2.2.1
*/

@(private)
SCI_ENABLED :: u16(1 << 0) // in the control register: events come to us, and not to the firmware. ACPI 6.6, table 4.13
@(private)
BUTTON      :: u16(1 << 8) // in the status and the enable register. ACPI 6.6, tables 4.11 and 4.12
@(private)
OTHER_EVENTS      :: u16(1 << 0 | 1 << 5 | 1 << 9 | 1 << 10) // the timer, the global lock, the sleep button and the clock

@(private)
MODE_US        :: 3_000_000 // our choice, and that of Linux: how long the firmware may take to hand the events over
@(private)
UNHANDLED_MOST :: 1000 // our choice: interrupts in a row that nothing we know explains

g_sci:          u16 // the line that its interrupt comes on
g_button_enabled: bool // from button_open on, if there is one to hear
@(private)
g_has_button:  bool // the tables say so
@(private)
g_smi_port:    u16
@(private)
g_smi_enable:  u8
@(private)
g_firmware_enables:       [2]u16 // what the firmware had enabled for PM1a and PM1b
@(private)
g_unhandled:   int
@(private)
g_was_pressed: bool

/*
Takes the events of the machine over from the firmware, if there is a button to hear, and leaves none but that
enabled. Runs on the first core, before there are others. ACPI 6.6, 4.8.2.5 and table 5.9 (SMI_CMD)
https://github.com/torvalds/linux/blob/v6.12/drivers/acpi/acpica/hwacpi.c
*/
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
	events_clear() // a general event means nothing without AML, and nobody would ever end its interrupt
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

// Handles the interrupt. False if it has to be closed, as it does not stop.
button_interrupt :: proc "contextless" () -> bool {
	for b in g_events[:2] {
		if b.port == 0 || b.bytes < 4 {
			continue
		}
		if happened := arch.inw(b.port) & (OTHER_EVENTS | BUTTON); happened != 0 {
			arch.outw(b.port, happened) // ones clear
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

// Whether it was pressed since the last time somebody asked.
button_poll :: proc "contextless" () -> bool {
	return intrinsics.atomic_exchange(&g_was_pressed, false)
}