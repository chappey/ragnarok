package kernel

import "kernel:acpi"
import "kernel:arch"
import "kernel:display"
import "kernel:hda"
import "kernel:input"
import "kernel:interrupt"
import "kernel:log"
import "kernel:memory"
import "kernel:nvme"
import "kernel:pci"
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
	if !left {
		log.serial_puts("ERR: the firmware would not hand over the machine\n")
		arch.poweroff()
	}

	arch.cli()
	arch.tsc_init()
	if !arch.tsc_calibrate(acpi.g_timer_port) {
		log.line("PANIC", "The ACPI timer does not run, so there is no clock")
		arch.poweroff()
	}
	arch.interrupts_init()
	arch.core_load(&arch.g_first_core)
	arch.g_locks_on = true

	if acpi.g_ready {
		log.prefix("INFO")
		log.puts("ACPI PM1a_CNT=")
		log.put_hex(u64(acpi.g_pm1a_cnt))
		log.puts(" SLP_TYPa=")
		log.put_u64(u64(acpi.g_slp_typa))
		log.putc('\n')
	} else {
		log.line("WARN", "ACPI FADT/S5 unavailable (using fallback poweroff ports)")
	}

	log.prefix("INFO")
	log.puts("ImageBase=")
	log.put_hex(g_image.base)
	log.puts(" size=")
	log.put_u64(g_image.size)
	log.puts(" tsc=")
	log.put_u64(arch.g_tsc_khz / 1000)
	log.puts(" MHz\n")

	log.prefix("INFO")
	log.puts("GOP=")
	log.put_u64(u64(g_framebuffer.width))
	log.putc('x')
	log.put_u64(u64(g_framebuffer.height))
	log.puts(" fb=")
	log.put_hex(u64(uintptr(g_framebuffer.pixels)))
	log.putc('\n')

	memory.init(memory_map, g_image)
	arch.interrupt_stacks_set({memory.stack_push(thread.FAULT_STACK_PAGES), memory.stack_push(thread.FAULT_STACK_PAGES), memory.stack_push(thread.FAULT_STACK_PAGES)})
	arch.stack_switch(memory.stack_push(BOOT_STACK_PAGES), kernel_main)
}

// Runs on our own stack and page tables; nothing of the firmware is left.
kernel_main :: proc "c" () -> ! {
	interrupt.init(thread.timer_fired)
	log.prefix("INFO")
	log.puts("Memory: ")
	log.put_u64(memory.g_pages_free * memory.PAGE_SIZE / (1024 * 1024))
	log.puts(" of ")
	log.put_u64(memory.g_pages_all * memory.PAGE_SIZE / (1024 * 1024))
	log.puts(" MiB free\n")

	thread.init()
	task.init()
	if log.g_serial_present && interrupt.line_route(4, thread.vector_claim("COM1", &g_console_wake)) {
		log.serial_interrupts_on()
	}
	log.prefix("INFO")
	log.puts("Cores running=")
	log.put_u64(u64(thread.g_running))
	log.puts(" of ")
	log.put_u64(u64(len(interrupt.g_cores)))
	log.putc('\n')

	pci.init()
	log.prefix("INFO")
	log.puts("PCI enumerated ")
	log.put_u64(u64(pci.g_count))
	log.puts(" devices\n")

	nvme.init()
	input.init(&g_console_wake)
	xhci.init()
	usb.start()
	hda.init()

	fb := g_framebuffer
	fb_bytes := u64(fb.pitch) * u64(fb.height) * size_of(u32)
	if !memory.device_map(u64(uintptr(fb.pixels)), fb_bytes, .Write_Combining) {
		fb.pixels = nil
	}
	display.gfx_init(fb.pixels, fb.width, fb.height, fb.pitch, fb.red_first)
	display.clock_init()
	hardware_run()
}
