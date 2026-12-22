/*
What we use of the firmware before leaving it: the framebuffer, the memory map
and the tables it left us. Follows UEFI 2.11. Imports nothing.
*/
package uefi

MEMORY_MAP_BYTES_MOST :: 16384 // our choice, over 300 runs; a longer map stops the boot

Framebuffer :: struct {
	pixels:        [^]u32, // nil without a usable screen
	width, height: u32,
	pitch:         u32, // pixels from one row to the next
}

Image :: struct {
	base, size: u64, // where the firmware put the kernel
}

Memory_Map :: struct {
	bytes:  []u8,
	stride: int, // from one descriptor to the next, which may exceed the struct
}

@(private)
g_memory_map: [MEMORY_MAP_BYTES_MOST]u8

// Picks the mode that scales our 640x480 canvas most cleanly, best at exactly twice its size.
@(private)
gop_mode_select :: proc "c" (gop: ^GOP) {
	if gop == nil || gop.mode == nil || gop.query_mode == nil || gop.set_mode == nil {
		return
	}
	best_mode := gop.mode.mode
	best_score := u32(0)

	for m := u32(0); m < gop.mode.max_mode; m += 1 {
		info_size: uintptr
		info: ^GOP_Mode_Info
		if gop.query_mode(gop, m, &info_size, &info) != SUCCESS || info == nil {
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

image_find :: proc "c" (handle: Handle, bs: ^Boot_Services) -> Image {
	guid := LOADED_IMAGE_PROTOCOL_GUID
	raw: rawptr
	if bs.handle_protocol(handle, &guid, &raw) != SUCCESS || raw == nil {
		return {}
	}
	loaded := (^Loaded_Image)(raw)
	return {loaded.image_base, loaded.image_size}
}

framebuffer_open :: proc "c" (bs: ^Boot_Services) -> (fb: Framebuffer) {
	guid := GRAPHICS_OUTPUT_PROTOCOL_GUID
	raw: rawptr
	if bs.locate_protocol(&guid, nil, &raw) != SUCCESS || raw == nil {
		return
	}
	gop := (^GOP)(raw)
	gop_mode_select(gop)
	info := gop.mode.info
	return {
		pixels = ([^]u32)(uintptr(gop.mode.frame_buffer_base)),
		width  = info.horizontal_resolution,
		height = info.vertical_resolution,
		pitch  = info.pixels_per_scan_line,
	}
}

// Takes the machine over from the firmware. The map key goes stale if the firmware changes the
// map meanwhile, so ask again and retry once.
// https://uefi.org/specs/UEFI/2.11/07_Services_Boot_Services.html#efi-boot-services-exitbootservices
boot_services_exit :: proc "c" (image: Handle, bs: ^Boot_Services) -> (memory_map: Memory_Map, ok: bool) {
	for _ in 0 ..< 2 {
		size := uintptr(len(g_memory_map))
		key, stride: uintptr
		version: u32
		if bs.get_memory_map(&size, &g_memory_map[0], &key, &stride, &version) != SUCCESS {
			return
		}
		if bs.exit_boot_services(image, key) == SUCCESS {
			return {bytes = g_memory_map[:size], stride = int(stride)}, true
		}
	}
	return
}
