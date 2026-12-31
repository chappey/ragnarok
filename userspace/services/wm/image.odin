package wm

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"

// The picture on the clipboard, beside the texts. We keep a copy, and give another to the window that has the keys
// and asks. What the memory of a program says is only looked at here. [doc:services/05-wm#5] (5.22)

IMAGES :: 4 // our choice: programs that are at it at the same time

Image_Link :: struct {
	using shared: Shared_Picture,
	window:       u32,
}

g_images: [IMAGES]Image_Link
g_image: struct {
	buffer:        ipc.Buffer,
	width, height: int, // 0: there is none
}

image_coming :: proc "contextless" (m: ^ipc.Message) {
	for &link in g_images {
		if link.picture == nil {
			link = {picture_open(m), m.code}
			return
		}
	}
	ipc.connection_drop(m)
}

image_left :: proc "contextless" (id: u32) {
	images_look() // it leaves as soon as it has copied
	for &link in g_images {
		if link.picture != nil && link.id == id {
			picture_close(&link.shared)
		}
	}
}

images_look :: proc "contextless" () {
	for &link in g_images {
		p := link.picture
		if p == nil {
			continue
		}
		w := key_window()
		allowed := w >= 0 && g_windows[w].id == link.window && g_windows[w].clipboard
		if intrinsics.atomic_load(&p.wished) {
			bytes := g_image.width * g_image.height * size_of(u32)
			if !allowed || !was_touched_now(&g_windows[w]) || bytes > int(link.pages) * sys.PAGE_BYTES - size_of(ipc.Picture) {
				bytes = 0
			}
			if bytes > 0 {
				intrinsics.mem_copy_non_overlapping(ipc.picture_pixels(p), g_image.buffer.pixels, bytes)
			}
			p.width, p.height = u32(g_image.width) if bytes > 0 else 0, u32(g_image.height) if bytes > 0 else 0
			intrinsics.atomic_store(&p.wished, false)
			intrinsics.atomic_store(&p.ready, true)
			sys.event_raise(link.peer)
			picture_close(&link.shared)
		} else if intrinsics.atomic_load(&p.ready) {
			width, height := int(intrinsics.volatile_load(&p.width)), int(intrinsics.volatile_load(&p.height))
			if allowed && g_windows[w].touched && ipc.picture_fits(width, height, link.pages) {
				g_windows[w].touched = false
				image_keep(ipc.picture_pixels(p), width, height)
			}
			picture_close(&link.shared)
		}
	}
}

image_keep :: proc "contextless" (from: [^]u32, width, height: int, opaque := false) {
	if width * height * size_of(u32) > ipc.IMAGE_BYTES {
		return
	}
	if !ipc.buffer_try(&g_image.buffer, width * height) { // nor is the one before pasted in its place
		g_image.width, g_image.height = 0, 0
		tell("Clipboard", "The picture was not copied: not enough memory", true)
		return
	}
	intrinsics.mem_copy_non_overlapping(g_image.buffer.pixels, from, width * height * size_of(u32))
	g_image.width, g_image.height = width, height
	if opaque { // what the screen shows says nothing of transparency
		for &pixel in g_image.buffer.pixels[:width * height] {
			pixel |= 0xFF00_0000
		}
	}
}
