package kernel

import "kernel:acpi"
import "kernel:arch"
import "kernel:block"
import "kernel:display"
import "kernel:hda"
import "kernel:input"
import "kernel:interrupt"
import "kernel:log"
import "kernel:memory"
import "kernel:nvme"
import "kernel:pci"
import "kernel:ps2"
import "kernel:task"
import "kernel:thread"
import "kernel:uefi"
import "kernel:usb"
import "kernel:xhci"

BOOT_STACK_PAGES  :: 16 // our choice; the page below catches an overflow

g_image:       uefi.Image
g_framebuffer: uefi.Framebuffer

@(export, link_name="efi_main")
efi_main :: proc "c" (image_handle: uefi.Handle, st: ^uefi.System_Table) -> uefi.Status {
	log.serial_init()
	log.serial_puts("\n=== Ragnarok ===\n")

	if st.con_out != nil {
		st.con_out->clear_screen() // removes the firmware's boot messages
	}
	bs := st.boot_services

	if missing := arch.cpu_missing_feature(); missing != "" {
		log.serial_puts("ERR: this processor lacks ")
		log.serial_puts(missing)
		log.serial_putc('\n')
		return uefi.UNSUPPORTED
	}

	g_image = uefi.image_find(image_handle, bs)
	g_framebuffer = uefi.framebuffer_open(bs)

	// Parse ACPI RSDP/FADT/DSDT before ExitBootServices for bare-metal S5 poweroff
	acpi.init(st)

	memory_map, left := uefi.boot_services_exit(image_handle, bs)
	arch.cli()
	display.init(g_framebuffer) // before any error, as there may be no COM1
	if !left {
		boot_panic("ExitBootServices failed")
	}
	log.show_on(display.draw)
	arch.tsc_init()
	clock_runs, clock_is_exact := arch.tsc_calibrate(acpi.g_timer_port)
	if !clock_runs {
		boot_panic("the ACPI timer does not run, so there is no clock")
	}
	arch.interrupts_init()
	arch.core_load(&arch.g_first_core)
	arch.g_locks_on = true
	acpi.button_open()

	if acpi.g_can_poweroff {
		log.line("INFO", "ACPI PM1a_CNT=", log.Hex(acpi.g_pm1a_cnt), " SLP_TYPa=", u64(acpi.g_slp_typa))
	} else {
		log.line("WARN", "ACPI FADT/S5 unavailable (using fallback poweroff ports)")
	}
	if !acpi.g_button_enabled {
		log.line("INFO", "Power button: no events here; hold it for four seconds to power off")
	}

	log.line("INFO", "ImageBase=", log.Hex(g_image.base), " size=", g_image.size, " tsc=", arch.g_tsc_khz / 1000, " MHz", "" if arch.tsc_is_invariant() else " (not reported as invariant)")
	if !clock_is_exact {
		log.line("WARN", "Clock: every calibration was interrupted, so it may be inaccurate")
	}

	log.line("INFO", "GOP=", u64(g_framebuffer.width), "x", u64(g_framebuffer.height), " fb=", log.Hex(u64(uintptr(g_framebuffer.pixels))))

	memory.init(memory_map, g_image)
	arch.interrupt_stacks_set({memory.stack_push(thread.FAULT_STACK_PAGES), memory.stack_push(thread.FAULT_STACK_PAGES), memory.stack_push(thread.FAULT_STACK_PAGES)})
	arch.stack_switch(memory.stack_push(BOOT_STACK_PAGES), kernel_main)
}

// For errors before the clock and the exception handler work. Powers off only if COM1 has the message; otherwise the
// screen must stay readable.
boot_panic :: proc "contextless" (why: string) -> ! {
	display.puts("ERR: ")
	display.puts(why)
	display.putc('\n')
	if log.g_serial_present {
		acpi.poweroff()
	}
	for {
		arch.hlt()
	}
}

// Runs on the kernel's own stack and page tables.
kernel_main :: proc "c" () -> ! {
	memory.arena_place()
	fb := g_framebuffer
	if memory.device_map(u64(uintptr(fb.pixels)), u64(fb.pitch) * u64(fb.height) * size_of(u32), .Write_Combining) {
		display.clear()
		log.show_on(screen_log)
	} else {
		g_framebuffer.pixels = nil
		display.init({})
	}
	interrupt.init(thread.timer_fired)
	memory.memory_check()

	thread.init()
	task.init()
	if log.g_serial_present && interrupt.line_route(4, thread.vector_alloc("COM1", &g_console_wake)) {
		log.serial_interrupts_on()
	}
	if acpi.g_button_enabled {
		vector := interrupt.vector_alloc("ACPI", proc "contextless" (_: rawptr) {
			if !acpi.button_interrupt() {
				interrupt.line_close()
			}
			thread.raise(&g_console_wake)
		})
		if !interrupt.line_route(acpi.g_sci, vector, shared = true) {
			log.line("WARN", "Power button: its interrupt cannot be routed")
		}
	}
	log.line("INFO", "Cores running=", u64(thread.g_running), " of ", u64(len(interrupt.g_cores)))

	if t, ok := arch.temperatures_read(); ok {
		log.line("INFO", "Processor: ", u64(max(t.core, 0)), " C in the first core, ", u64(max(t.whole, 0)), " C at most, limit=", u64(t.limit), " C")
	} else {
		log.line("INFO", "Processor: temperature not available")
	}

	batteries_log()

	block.g_system = g_image.partition
	pci.init()
	log.line("INFO", "PCI enumerated ", u64(len(pci.g_devs)), " devices")

	// Booted from a USB drive, the internal disks belong to another system, so leave their controller off. [doc:drivers#8] (8.7)
	if g_image.medium == .Other {
		nvme.init()
	} else {
		log.line("INFO", "NVMe: not started, as the system did not boot from an internal disk")
	}
	input.init(&g_console_wake)
	xhci.init()
	usb.start()
	ps2.init()
	hda.init()

	display.clock_init()
	hardware_run()
}

batteries_log :: proc "contextless" () {
	if acpi.g_ec_control == 0 {
		log.line("INFO", "Battery: no embedded controller")
		return
	}
	batteries, ok := acpi.batteries_read()
	if !ok {
		log.line("INFO", "Battery: unknown, embedded controller at port ", log.Hex(acpi.g_ec_control))
		return
	}
	for b, i in batteries {
		state := "charging" if b.is_charging else "discharging" if b.is_discharging else "idle"
		log.line("INFO", "Battery ", u64(i), ": ", state if b.is_present else "absent")
	}
}
