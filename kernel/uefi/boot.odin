/*
The use of UEFI during boot: the loaded image, the framebuffer, the memory map
and the exit from boot services. Follows UEFI 2.11. Imports nothing.
*/
// [spec:uefi-2.11]
package uefi

MEMORY_MAP_BYTES_MOST :: 16384 // our choice, over 300 runs; a longer map stops the boot

Framebuffer :: struct {
	pixels:        [^]u32, // nil without a usable screen
	width, height: u32,
	pitch:         u32, // pixels from one row to the next
	red_first:     bool, // red is the lowest byte of a pixel, not blue
}

Image :: struct {
	base, size: u64, // where the firmware loaded the kernel
	medium:     Medium, // the medium it was loaded from
	partition:  GUID, // its GPT partition, or zero if it has none
}

Medium :: enum u8 {
	Unknown,
	Usb,
	Other,
}

Memory_Map :: struct {
	bytes:  []u8,
	stride: int, // bytes from one descriptor to the next, which may exceed the struct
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
	medium, partition := boot_device_find(loaded.device_handle, bs)
	return {loaded.image_base, loaded.image_size, medium, partition}
}

@(private)
boot_device_find :: proc "c" (device: Handle, bs: ^Boot_Services) -> (medium: Medium, partition: GUID) {
	NODES_MOST :: 64 // our choice: real paths have fewer than ten
	guid := DEVICE_PATH_PROTOCOL_GUID
	raw: rawptr
	if device == nil || bs.handle_protocol(device, &guid, &raw) != SUCCESS || raw == nil {
		return
	}
	at := uintptr(raw)
	usb := false
	for i in 0 ..< NODES_MOST {
		node := (^Path_Node)(at)
		length := uintptr(node.length[0]) | uintptr(node.length[1]) << 8
		if node.type == PATH_END {
			medium = .Usb if usb else .Other if i > 0 else .Unknown
			return
		}
		if node.type == PATH_MESSAGING && (node.subtype == PATH_USB || node.subtype == PATH_USB_CLASS || node.subtype == PATH_USB_WWID) {
			usb = true
		}
		if node.type == PATH_MEDIA && node.subtype == PATH_HARD_DRIVE && length == size_of(Path_Hard_Drive) {
			if drive := (^Path_Hard_Drive)(at)^; drive.signature_type == SIGNATURE_GUID {
				partition = drive.signature
			}
		}
		if length < size_of(Path_Node) {
			break
		}
		at += length
	}
	return .Usb if usb else .Unknown, {} // the path did not end, so do not trust its partition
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
	// Only RGBX and BGRX. The other formats have custom masks or no framebuffer. [spec:uefi-2.11#p529] (12.9.2)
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

// Exits boot services. The map key is stale if the firmware has changed the map in between, so
// retry once with a new one.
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
