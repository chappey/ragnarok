package kernel

import "arch"
import "base"
import "uefi"
import "acpi"
import "memory"
import "pci"
import "block"
import "nvme"
import "screen"
import "xhci"

@(export, link_name="efi_main")
efi_main :: proc "c" (image_handle: uefi.Handle, st: ^uefi.System_Table) -> uefi.Status {
	base.serial_init()
	base.serial_puts("\n=== Ragnarok OS (x86_64 Ring-0, Odin + Direct UEFI) ===\n")

	bs := st.boot_services

	// Acquire LoadedImage protocol to record UEFI load base/size for symbolication
	if bs.handle_protocol != nil {
		li_guid := uefi.LOADED_IMAGE_PROTOCOL_GUID
		li_raw: rawptr
		if bs.handle_protocol(image_handle, &li_guid, &li_raw) == uefi.SUCCESS && li_raw != nil {
			li := (^uefi.Loaded_Image)(li_raw)
			g_image_base = li.image_base
			g_image_size = li.image_size
		}
	}

	framebuffer := uefi.framebuffer_open(bs)

	// Parse ACPI RSDP/FADT/DSDT before ExitBootServices for bare-metal S5 poweroff
	acpi.init(st)

	memory_map, left := uefi.boot_services_exit(image_handle, bs)
	if !left {
		base.serial_puts("ERR: the firmware would not hand over the machine\n")
		arch.poweroff()
	}

	arch.cli()
	arch.tsc_init()
	arch.interrupts_init()
	base.log_line("INFO", "Interrupts on, timer at 1000 Hz")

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
	base.log_put_hex(g_image_base)
	base.log_puts(" size=")
	base.log_put_u64(g_image_size)
	base.log_puts(" tsc=")
	base.log_put_u64(arch.g_tsc_khz / 1000)
	base.log_puts(" MHz\n")

	base.log_prefix("INFO")
	base.log_puts("GOP=")
	base.log_put_u64(u64(framebuffer.width))
	base.log_putc('x')
	base.log_put_u64(u64(framebuffer.height))
	base.log_puts(" fb=")
	base.log_put_hex(u64(uintptr(framebuffer.pixels)))
	base.log_putc('\n')

	memory.init(memory_map)
	base.log_prefix("INFO")
	base.log_puts("Memory: ")
	base.log_put_u64(memory.g_bytes / (1024 * 1024))
	base.log_puts(" MiB free, boot arena ")
	base.log_put_u64(u64(len(memory.g_boot_arena.memory)) / (1024 * 1024))
	base.log_puts(" MiB\n")

	pci.init()
	base.log_prefix("INFO")
	base.log_puts("PCI enumerated ")
	base.log_put_u64(u64(pci.g_count))
	base.log_puts(" devices\n")

	nvme.init()
	base.log_prefix("INFO")
	base.log_puts("Storage block_devs=")
	base.log_put_u64(u64(block.g_count))
	base.log_putc('\n')

	xhci.init()
	if xhci.g_ctrl.kbd_ready {
		base.log_line("INFO", "xHCI USB3 + HID Boot keyboard ready")
	} else if xhci.g_ctrl.present {
		base.log_line("WARN", "xHCI controller active, no HID keyboard found")
	} else {
		base.log_line("INFO", "xHCI controller not present")
	}

	screen.gfx_init(framebuffer.pixels, framebuffer.width, framebuffer.height, framebuffer.pitch)
	screen.con_init("[USB]" if xhci.g_ctrl.kbd_ready else "[SER]")
	kernel_main()
	return uefi.SUCCESS
}

input_getc :: proc "contextless" () -> u8 {
	for {
		if ch, ok := xhci.poll_char(); ok {
			return ch
		}
		if ch, ok := base.serial_poll_char(); ok {
			return ch
		}
		arch.pause()
	}
}

kernel_main :: proc "contextless" () {
	screen.con_set_color(screen.COL_YELLOW, screen.COL_BLACK)
	screen.out_puts("Ragnarok -- Twilight of the Gods. Type 'help' to begin.\n\n")
	monitor_run()
}
