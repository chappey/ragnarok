package kernel

import "arch"
import "base"

g_mem_map_buf: [16384]u8

// Pick the cleanest GOP mode for our 640x480 logical canvas:
// prefer exact 2x (1280x960), then 1280x1024, 1920x1080, or native 640x480.
select_best_gop_mode :: proc "c" (gop: ^EFI_GOP) {
	if gop == nil || gop.mode == nil || gop.query_mode == nil || gop.set_mode == nil {
		return
	}
	best_mode := gop.mode.mode
	best_score := u32(0)

	for m := u32(0); m < gop.mode.max_mode; m += 1 {
		info_size: uintptr
		info: ^EFI_GOP_Mode_Info
		if gop.query_mode(gop, m, &info_size, &info) != EFI_SUCCESS || info == nil {
			continue
		}
		if info.pixel_format > 1 {
			continue
		}
		w := info.horizontal_resolution
		h := info.vertical_resolution
		score := u32(0)
		if w == 1280 && h == 960 {
			score = 100
		} else if w == 1280 && h == 1024 {
			score = 90
		} else if w == 1920 && h == 1080 {
			score = 85
		} else if w == 640 && h == 480 {
			score = 80
		} else if w >= 1280 && h >= 960 {
			score = 70
		}
		if score > best_score {
			best_score = score
			best_mode = m
		}
	}

	if best_score > 0 && best_mode != gop.mode.mode {
		gop.set_mode(gop, best_mode)
	}
}

@(export, link_name="efi_main")
efi_main :: proc "c" (image_handle: EFI_Handle, st: ^EFI_System_Table) -> EFI_Status {
	base.serial_init()
	base.serial_puts("\n=== Ragnarok OS (x86_64 Ring-0, Odin + Direct UEFI) ===\n")

	bs := st.boot_services

	// Acquire LoadedImage protocol to record UEFI load base/size for symbolication
	if bs.handle_protocol != nil {
		li_guid := EFI_LOADED_IMAGE_PROTOCOL_GUID
		li_raw: rawptr
		if bs.handle_protocol(image_handle, &li_guid, &li_raw) == EFI_SUCCESS && li_raw != nil {
			li := (^EFI_Loaded_Image)(li_raw)
			g_image_base = li.image_base
			g_image_size = li.image_size
		}
	}

	// Acquire UEFI GOP framebuffer & select best integer-scale mode
	gop_guid := EFI_GRAPHICS_OUTPUT_PROTOCOL_GUID
	gop_raw: rawptr
	fb_base: [^]u32 = nil
	fb_w, fb_h, fb_pitch: u32
	status := bs.locate_protocol(&gop_guid, nil, &gop_raw)
	if status == EFI_SUCCESS && gop_raw != nil {
		gop := (^EFI_GOP)(gop_raw)
		select_best_gop_mode(gop)
		fb_base  = ([^]u32)(uintptr(gop.mode.frame_buffer_base))
		fb_w     = gop.mode.info.horizontal_resolution
		fb_h     = gop.mode.info.vertical_resolution
		fb_pitch = gop.mode.info.pixels_per_scan_line
	}

	// Parse ACPI RSDP/FADT/DSDT before ExitBootServices for bare-metal S5 poweroff
	acpi_init(st)

	// The map key goes stale if the firmware changes the map meanwhile, so ask again and retry once.
	// https://uefi.org/specs/UEFI/2.11/07_Services_Boot_Services.html#efi-boot-services-exitbootservices
	map_size: uintptr = len(g_mem_map_buf)
	map_key: uintptr
	desc_size: uintptr
	desc_ver: u32
	status = bs.get_memory_map(&map_size, &g_mem_map_buf[0], &map_key, &desc_size, &desc_ver)
	if status != EFI_SUCCESS {
		base.serial_puts("ERR: GetMemoryMap failed\n")
		arch.poweroff()
	}
	status = bs.exit_boot_services(image_handle, map_key)
	if status != EFI_SUCCESS {
		map_size = len(g_mem_map_buf)
		bs.get_memory_map(&map_size, &g_mem_map_buf[0], &map_key, &desc_size, &desc_ver)
		status = bs.exit_boot_services(image_handle, map_key)
	}
	if status != EFI_SUCCESS {
		base.serial_puts("ERR: ExitBootServices failed\n")
		arch.poweroff()
	}

	arch.cli()
	arch.tsc_init()
	arch.interrupts_init()
	base.log_line("INFO", "Interrupts on, timer at 1000 Hz")

	if g_acpi_ready {
		base.log_prefix("INFO")
		base.log_puts("ACPI PM1a_CNT=")
		base.log_put_hex(u64(g_acpi_pm1a_cnt))
		base.log_puts(" SLP_TYPa=")
		base.log_put_u64(u64(g_acpi_slp_typa))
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
	base.log_put_u64(u64(fb_w))
	base.log_putc('x')
	base.log_put_u64(u64(fb_h))
	base.log_puts(" fb=")
	base.log_put_hex(u64(uintptr(fb_base)))
	base.log_putc('\n')

	memory_init(&g_mem_map_buf[0], map_size, desc_size)
	base.log_prefix("INFO")
	base.log_puts("Memory: ")
	base.log_put_u64(g_memory_bytes / (1024 * 1024))
	base.log_puts(" MiB free, boot arena ")
	base.log_put_u64(u64(len(g_boot_arena.memory)) / (1024 * 1024))
	base.log_puts(" MiB\n")

	pci_init()
	base.log_prefix("INFO")
	base.log_puts("PCI enumerated ")
	base.log_put_u64(u64(g_pci_count))
	base.log_puts(" devices\n")

	nvme_init()
	base.log_prefix("INFO")
	base.log_puts("Storage block_devs=")
	base.log_put_u64(u64(g_block_count))
	base.log_putc('\n')

	xhci_init()
	if g_xhci.kbd_ready {
		base.log_line("INFO", "xHCI USB3 + HID Boot keyboard ready")
	} else if g_xhci.present {
		base.log_line("WARN", "xHCI controller active, no HID keyboard found")
	} else {
		base.log_line("INFO", "xHCI controller not present")
	}

	gfx_init(fb_base, fb_w, fb_h, fb_pitch)
	con_init()
	kernel_main(map_size, desc_size)
	return EFI_SUCCESS
}

input_getc :: proc "contextless" () -> u8 {
	for {
		if ch, ok := xhci_poll_char(); ok {
			return ch
		}
		if ch, ok := base.serial_poll_char(); ok {
			return ch
		}
		arch.pause()
	}
}

kernel_main :: proc "contextless" (map_size, desc_size: uintptr) {
	con_set_color(COL_YELLOW, COL_BLACK)
	out_puts("Ragnarok -- Twilight of the Gods. Type 'help' to begin.\n\n")
	monitor_run()
}
