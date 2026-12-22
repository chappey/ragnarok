package kernel

import "kernel:arch"
import "kernel:interrupt"
import "kernel:klib"
import "kernel:uefi"
import "kernel:acpi"
import "kernel:memory"
import "kernel:pci"
import "kernel:hda"
import "kernel:input"
import "kernel:nvme"
import "kernel:display"
import "kernel:task"
import "kernel:thread"
import "kernel:usb"
import "kernel:xhci"

BOOT_STACK_PAGES  :: 16 // our choice; the page below catches an overflow

g_image:       uefi.Image
g_framebuffer: uefi.Framebuffer

@(export, link_name="efi_main")
efi_main :: proc "c" (image_handle: uefi.Handle, st: ^uefi.System_Table) -> uefi.Status {
	klib.serial_init()
	klib.serial_puts("\n=== Ragnarok ===\n")

	bs := st.boot_services

	if missing := arch.cpu_missing_feature(); missing != "" {
		klib.serial_puts("ERR: this processor lacks ")
		klib.serial_puts(missing)
		klib.serial_putc('\n')
		return uefi.UNSUPPORTED
	}

	g_image = uefi.image_find(image_handle, bs)
	g_framebuffer = uefi.framebuffer_open(bs)

	// Parse ACPI RSDP/FADT/DSDT before ExitBootServices for bare-metal S5 poweroff
	acpi.init(st)

	memory_map, left := uefi.boot_services_exit(image_handle, bs)
	if !left {
		klib.serial_puts("ERR: the firmware would not hand over the machine\n")
		arch.poweroff()
	}

	arch.cli()
	arch.tsc_init()
	if !arch.tsc_calibrate(acpi.g_timer_port) {
		klib.log_line("PANIC", "The ACPI timer does not run, so there is no clock")
		arch.poweroff()
	}
	arch.interrupts_init()
	arch.core_load(&arch.g_first_core)
	klib.g_locks_on = true

	if acpi.g_ready {
		klib.log_prefix("INFO")
		klib.log_puts("ACPI PM1a_CNT=")
		klib.log_put_hex(u64(acpi.g_pm1a_cnt))
		klib.log_puts(" SLP_TYPa=")
		klib.log_put_u64(u64(acpi.g_slp_typa))
		klib.log_putc('\n')
	} else {
		klib.log_line("WARN", "ACPI FADT/S5 unavailable (using fallback poweroff ports)")
	}

	klib.log_prefix("INFO")
	klib.log_puts("ImageBase=")
	klib.log_put_hex(g_image.base)
	klib.log_puts(" size=")
	klib.log_put_u64(g_image.size)
	klib.log_puts(" tsc=")
	klib.log_put_u64(arch.g_tsc_khz / 1000)
	klib.log_puts(" MHz\n")

	klib.log_prefix("INFO")
	klib.log_puts("GOP=")
	klib.log_put_u64(u64(g_framebuffer.width))
	klib.log_putc('x')
	klib.log_put_u64(u64(g_framebuffer.height))
	klib.log_puts(" fb=")
	klib.log_put_hex(u64(uintptr(g_framebuffer.pixels)))
	klib.log_putc('\n')

	memory.init(memory_map, g_image)
	arch.interrupt_stacks_set({memory.stack_push(thread.FAULT_STACK_PAGES), memory.stack_push(thread.FAULT_STACK_PAGES), memory.stack_push(thread.FAULT_STACK_PAGES)})
	arch.stack_switch(memory.stack_push(BOOT_STACK_PAGES), kernel_main)
}

// Runs on our own stack and page tables; nothing of the firmware is left.
kernel_main :: proc "c" () -> ! {
	interrupt.init(thread.timer_fired)
	klib.log_prefix("INFO")
	klib.log_puts("Memory: ")
	klib.log_put_u64(memory.g_pages_free * memory.PAGE_SIZE / (1024 * 1024))
	klib.log_puts(" of ")
	klib.log_put_u64(memory.g_pages_all * memory.PAGE_SIZE / (1024 * 1024))
	klib.log_puts(" MiB free\n")

	thread.init()
	task.init()
	if klib.g_serial_present && interrupt.line_route(4, thread.vector_claim("COM1", &input.g_arrived)) {
		klib.serial_interrupts_on()
	}
	klib.log_prefix("INFO")
	klib.log_puts("Cores running=")
	klib.log_put_u64(u64(thread.g_running))
	klib.log_puts(" of ")
	klib.log_put_u64(u64(len(interrupt.g_cores)))
	klib.log_putc('\n')

	pci.init()
	klib.log_prefix("INFO")
	klib.log_puts("PCI enumerated ")
	klib.log_put_u64(u64(pci.g_count))
	klib.log_puts(" devices\n")

	nvme.init()
	input.init()
	xhci.init()
	usb.start()
	hda.init()

	fb := g_framebuffer
	fb_bytes := u64(fb.pitch) * u64(fb.height) * size_of(u32)
	if !memory.device_map(u64(uintptr(fb.pixels)), fb_bytes, .Write_Combining) {
		fb.pixels = nil
	}
	display.gfx_init(fb.pixels, fb.width, fb.height, fb.pitch, fb.red_first)
	display.con_init()
	display.clock_init()
	display.con_set_color(display.COL_YELLOW, display.COL_BLACK)
	display.out_puts("Ragnarok -- Twilight of the Gods. Type 'help' to begin.\n\n")
	net_start()
	desktop_start()
	files_start() // nuggets last, as they share the page tables the kernel has now
	pipeline_start()
	monitor_run()
}
