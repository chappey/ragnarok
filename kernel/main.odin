package kernel

import "arch"
import "interrupt"
import "base"
import "uefi"
import "acpi"
import "memory"
import "pci"
import "block"
import "hda"
import "input"
import "nvme"
import "screen"
import "thread"
import "usb"
import "xhci"

BOOT_STACK_PAGES  :: 16 // our choice; the page below catches an overflow

g_image:       uefi.Image
g_framebuffer: uefi.Framebuffer

@(export, link_name="efi_main")
efi_main :: proc "c" (image_handle: uefi.Handle, st: ^uefi.System_Table) -> uefi.Status {
	base.serial_init()
	base.serial_puts("\n=== Ragnarok ===\n")

	bs := st.boot_services

	if missing := arch.cpu_missing_feature(); missing != "" {
		base.serial_puts("ERR: this processor lacks ")
		base.serial_puts(missing)
		base.serial_putc('\n')
		return uefi.UNSUPPORTED
	}

	g_image = uefi.image_find(image_handle, bs)
	g_framebuffer = uefi.framebuffer_open(bs)

	// Parse ACPI RSDP/FADT/DSDT before ExitBootServices for bare-metal S5 poweroff
	acpi.init(st)

	memory_map, left := uefi.boot_services_exit(image_handle, bs)
	if !left {
		base.serial_puts("ERR: the firmware would not hand over the machine\n")
		arch.poweroff()
	}

	arch.cli()
	arch.tsc_init()
	if !arch.tsc_calibrate(acpi.g_timer_port) {
		base.log_line("PANIC", "The ACPI timer does not run, so there is no clock")
		arch.poweroff()
	}
	arch.interrupts_init()
	arch.core_load(&arch.g_first_core)
	base.g_locks_on = true

	if acpi.g_ready {
		base.log_prefix("INFO")
		base.log_puts("ACPI PM1a_CNT=")
		base.log_put_hex(u64(acpi.g_pm1a_cnt))
		base.log_puts(" SLP_TYPa=")
		base.log_put_u64(u64(acpi.g_slp_typa))
		base.log_putc('\n')
	} else {
		base.log_line("WARN", "ACPI FADT/S5 unavailable (using fallback poweroff ports)")
	}

	base.log_prefix("INFO")
	base.log_puts("ImageBase=")
	base.log_put_hex(g_image.base)
	base.log_puts(" size=")
	base.log_put_u64(g_image.size)
	base.log_puts(" tsc=")
	base.log_put_u64(arch.g_tsc_khz / 1000)
	base.log_puts(" MHz\n")

	base.log_prefix("INFO")
	base.log_puts("GOP=")
	base.log_put_u64(u64(g_framebuffer.width))
	base.log_putc('x')
	base.log_put_u64(u64(g_framebuffer.height))
	base.log_puts(" fb=")
	base.log_put_hex(u64(uintptr(g_framebuffer.pixels)))
	base.log_putc('\n')

	memory.init(memory_map, g_image)
	arch.interrupt_stacks_set({memory.stack_push(thread.FAULT_STACK_PAGES), memory.stack_push(thread.FAULT_STACK_PAGES), memory.stack_push(thread.FAULT_STACK_PAGES)})
	arch.stack_switch(memory.stack_push(BOOT_STACK_PAGES), kernel_main)
}

// Runs on our own stack and page tables; nothing of the firmware is left.
kernel_main :: proc "c" () -> ! {
	interrupt.init(thread.timer_fired)
	base.log_prefix("INFO")
	base.log_puts("Memory: ")
	base.log_put_u64(memory.g_bytes / (1024 * 1024))
	base.log_puts(" MiB free, boot arena ")
	base.log_put_u64(u64(len(memory.g_boot_arena.memory)) / (1024 * 1024))
	base.log_puts(" MiB\n")

	thread.init()
	if base.g_serial_present && interrupt.line_route(4, thread.vector_claim("COM1", &input.g_arrived)) {
		base.serial_interrupts_on()
	}
	base.log_prefix("INFO")
	base.log_puts("Cores running=")
	base.log_put_u64(u64(thread.g_running))
	base.log_puts(" of ")
	base.log_put_u64(u64(len(interrupt.g_cores)))
	base.log_putc('\n')

	pci.init()
	base.log_prefix("INFO")
	base.log_puts("PCI enumerated ")
	base.log_put_u64(u64(pci.g_count))
	base.log_puts(" devices\n")

	nvme.init()
	input.init()
	xhci.init()
	base.log_prefix("INFO")
	base.log_puts("USB keyboards=")
	base.log_put_u64(u64(usb.g_keyboards))
	base.log_putc('\n')
	base.log_prefix("INFO")
	base.log_puts("Storage block_devs=")
	base.log_put_u64(u64(block.g_count))
	base.log_putc('\n')

	hda.init()

	block.partitions_find()
	base.log_prefix("INFO")
	base.log_puts("GPT partitions=")
	base.log_put_u64(u64(len(block.g_partitions)))
	base.log_putc('\n')

	fb := g_framebuffer
	fb_bytes := u64(fb.pitch) * u64(fb.height) * size_of(u32)
	if !memory.device_map(u64(uintptr(fb.pixels)), fb_bytes, .Write_Combining) {
		fb.pixels = nil
	}
	screen.gfx_init(fb.pixels, fb.width, fb.height, fb.pitch, fb.red_first)
	screen.con_init("[USB]" if usb.g_keyboards > 0 else "[SER]")
	screen.con_set_color(screen.COL_YELLOW, screen.COL_BLACK)
	screen.out_puts("Ragnarok -- Twilight of the Gods. Type 'help' to begin.\n\n")
	fat_start() // last, as nuggets share the page tables the kernel has now
	monitor_run()
}
