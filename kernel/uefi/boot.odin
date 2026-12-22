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
	red_first:     bool, // red is the lowest byte of a pixel, not blue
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
	if gop.mode == nil || gop.mode.info == nil {
		return
	}
	info := gop.mode.info
	// Red first or blue first. The others have odd masks or no framebuffer. UEFI 2.11, 12.9.2
	if info.pixel_format > 1 {
		return
	}
	return {
		pixels = ([^]u32)(uintptr(gop.mode.frame_buffer_base)),
		width  = info.horizontal_resolution,
		height = info.vertical_resolution,
		pitch  = info.pixels_per_scan_line,
		red_first = info.pixel_format == 0,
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
