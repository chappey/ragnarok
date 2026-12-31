#+vet !unused-procedures
package app

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"

// Pictures on the clipboard. They are too large for the window's memory, so each comes and goes in memory that is
// only there meanwhile. Services 5.22 [doc:services/05#5]

IMAGE_WAIT_US :: u64(2_000_000) // our choice

@(private)
g_image: struct {
	picture:      ^ipc.Picture,
	id:           u32,
	region, peer: sys.Handle,
	pages:        u32,
}

// What to call after both of the others, and only once their picture is not needed any more.
image_close :: proc "contextless" () {
	i := &g_image
	if i.picture != nil {
		ipc.g_start.request.id = i.id
		ipc.request(.Close)
		ipc.connection_close(i.picture, u64(i.pages), i.region, i.peer)
		i^ = {}
	}
}

@(private)
image_open :: proc "contextless" (bytes: int) -> ^ipc.Picture {
	image_close()
	if bytes <= 0 || bytes > ipc.IMAGE_BYTES {
		return nil
	}
	ipc.g_start.request.id = u32(bytes)
	if ipc.request(.Image) != .None {
		return nil
	}
	messages_read()
	return g_image.picture
}

// Room for a picture to copy, as 0xAARRGGBB, before image_copy. Nil if it is too large, or without the clipboard.
image_begin :: proc "contextless" (width, height: int) -> [^]u32 {
	if width <= 0 || height <= 0 || width > 1 << 15 || height > 1 << 15 {
		return nil
	}
	p := image_open(width * height * size_of(u32))
	if p == nil {
		return nil
	}
	p.width, p.height = u32(width), u32(height)
	return ipc.picture_pixels(p)
}

// It is complete. The window manager takes it if the window has the keys.
image_copy :: proc "contextless" () {
	intrinsics.atomic_store(&g_image.picture.ready, true)
	sys.event_raise(g_image.peer)
	image_close()
}

// The picture on the clipboard, until image_close. Nil if there is none.
image_paste :: proc "contextless" () -> (pixels: [^]u32, width, height: int) {
	p := image_open(ipc.IMAGE_BYTES)
	if p == nil {
		return
	}
	intrinsics.atomic_store(&p.wished, true)
	sys.event_raise(g_image.peer)
	for end := ipc.now_us() + IMAGE_WAIT_US; !intrinsics.atomic_load(&p.ready); {
		if ipc.now_us() > end {
			image_close()
			return
		}
		ipc.wake_wait(end)
	}
	sys.event_raise(ipc.g_start.wake) // whatever else that was for
	width, height = int(intrinsics.volatile_load(&p.width)), int(intrinsics.volatile_load(&p.height))
	if !ipc.picture_fits(width, height, g_image.pages) {
		image_close()
		return nil, 0, 0
	}
	return ipc.picture_pixels(p), width, height
}
