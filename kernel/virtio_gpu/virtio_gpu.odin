/*
The virtio GPU driver: copies a picture from memory to the device and shows it with a hardware cursor. Each monitor
shows a part of the same picture. render.odin has the 3D part.
Follows Virtio 1.2. One thread calls everything here except stop. Drivers 4
*/
// [spec:virtio-1.2], [doc:drivers#4]
package virtio_gpu

import "kernel:arch"
import "kernel:log"
import "kernel:memory"
import "kernel:pci"
import "kernel:thread"
import "kernel:virtio"

PARTS_MOST :: 12 // our choice: changed rectangles in one frame
MONITORS_MOST :: 2 // our choice
POINTER_SIZE :: 64 // pixels each way. https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-3790006

@(private)
REQUESTS_MOST :: 2 * PARTS_MOST + 4 // enough for a frame, and for a change of the size
@(private)
REQUEST_BYTES :: 96 // the largest request
@(private)
MOVES_MOST :: 8 // our choice: cursor commands in flight
@(private)
WIDTH_MOST :: 7680 // our choice: for all monitors together
@(private)
RESPONSE_US :: 2_000_000 // our choice: the specification sets no limit

Rect :: struct {
	x, y, width, height: u32,
}

Monitor :: struct {
	scanout: u32, // scanout number
	r:       Rect, // the part of the picture that it shows
}

Monitors :: struct {
	list:  [MONITORS_MOST]Monitor,
	count: int,
}

// DMA memory besides the pixels
@(private)
Buffers :: struct {
	requests:  [REQUESTS_MOST][REQUEST_BYTES]u8,
	responses: [REQUESTS_MOST]Header,
	info:      Display_Info,
	moves:     [MOVES_MOST]Cursor,
}
#assert(2 * REQUESTS_MOST < CONTROL_SIZE && MOVES_MOST <= CURSOR_SIZE)

@(private)
Resource :: enum u32 {
	None,
	Pointer,
	First, // the picture alternates between these two when its size changes
	Second,
}

@(private)
g_device: virtio.Device
@(private)
g_control, g_cursor: virtio.Queue
@(private)
g_arrived: ^thread.Event
@(private)
g_buffers: ^Buffers
@(private)
g_requests: int // requests in the batch that is being built
@(private)
g_moving: [MOVES_MOST]bool // whether each cursor command is in flight
@(private)
g_pointer: Resource // the cursor image, or None while it is hidden
@(private)
g_on: bool
@(private)
g_pixels, g_pixels_most: u64 // address of the picture, and its maximum number of pixels
@(private)
g_picture: Resource
@(private)
g_width, g_height: u32
@(private)
g_monitors, g_monitors_shown: Monitors // the current layout, and the one in use by the picture
@(private)
g_scanouts: u32 // number of scanouts
@(private)
g_pointer_on: u32 // the scanout that shows the cursor

/*
Starts the first virtio GPU. `pixels` is the address of the picture, with no gaps between rows, and `pointer` that of the
cursor image, with alpha. Both must be page-aligned. The device's interrupts raise `arrived`.
*/
open :: proc "contextless" (pixels, pixels_most, pointer: u64, arrived: ^thread.Event) -> bool {
	dev := virtio.find(TYPE)
	if dev == nil {
		return false
	}
	g_pixels, g_pixels_most, g_arrived = pixels, pixels_most, arrived
	if !card_start(dev, pointer) {
		log.line("WARN", "virtio-gpu: cannot start the device")
		return false
	}
	return true
}

is_present :: proc "contextless" () -> bool {
	return virtio.find(TYPE) != nil
}

@(private)
card_start :: proc "contextless" (dev: ^pci.Device, pointer: u64) -> (ok: bool) {
	POINTER_BYTES :: POINTER_SIZE * POINTER_SIZE * size_of(u32)
	g_device = virtio.start(dev, CONFIG_BYTES, 0, "screen", g_arrived, watch = true, liked = FEATURE_VIRGL) or_return
	defer if !ok {
		g_on = false
		virtio.fail(&g_device)
	}
	pci.dma_map(dev, g_pixels, g_pixels_most * size_of(u32))
	pci.dma_map(dev, pointer, POINTER_BYTES)
	g_buffers = (^Buffers)(uintptr(pci.dma_alloc(dev, int(memory.pages_of(size_of(Buffers))))))
	g_control = virtio.queue_open(&g_device, CONTROL, CONTROL_SIZE) or_return
	g_cursor = virtio.queue_open(&g_device, CURSOR, CURSOR_SIZE) or_return
	for &move, i in g_buffers.moves {
		g_cursor.descriptors[i] = {u64(uintptr(&move)), size_of(Cursor), 0, 0}
	}
	virtio.ready(&g_device)
	g_on = true
	g_scanouts = clamp(arch.mmio_read32(g_device.config + NUM_SCANOUTS), 1, SCANOUTS_MOST)
	resource_create(.Pointer, FORMAT_B8G8R8A8, POINTER_SIZE, POINTER_SIZE, pointer)
	return requests_send()
}

// Resets the device, which returns the screen to the firmware's framebuffer. For a panic.
// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-3840007
stop :: proc "contextless" () {
	if g_on {
		g_on = false
		virtio.reset(&g_device)
	}
}

// Whether the monitors may have changed since the last call.
display_changed :: proc "contextless" () -> bool {
	if !g_on || arch.mmio_read32(g_device.config + EVENTS_READ) & EVENT_DISPLAY == 0 {
		return false
	}
	arch.mmio_write32(g_device.config + EVENTS_CLEAR, EVENT_DISPLAY)
	return true
}

// Arranges the monitors side by side in one picture, at their preferred sizes. One that does not fit stays dark.
monitors :: proc "contextless" () -> (m: Monitors, width, height: u32, ok: bool) {
	request(Header, .Get_Display_Info)
	requests_send() or_return
	for mode, i in g_buffers.info.modes[:min(g_scanouts, MONITORS_MOST)] {
		if mode.enabled == 0 || mode.r.width == 0 || mode.r.height == 0 || m.count == MONITORS_MOST {
			continue
		}
		w := clamp(mode.r.width, 320, WIDTH_MOST) // our choice
		h := clamp(mode.r.height, 200, u32(g_pixels_most / u64(w)))
		if width + w > WIDTH_MOST || u64(width + w) * u64(max(height, h)) > g_pixels_most {
			continue
		}
		m.list[m.count] = {u32(i), {width, 0, w, h}}
		m.count += 1
		width, height = width + w, max(height, h)
	}
	if m.count == 0 { // https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-3720005
		width, height = 1024, 768
		m.list[0], m.count = {0, {0, 0, width, height}}, 1
	}
	g_monitors = m
	return m, width, height, true
}

// Shows the changed parts of the picture, or all of it if its size or the monitors have changed.
show :: proc "contextless" (width, height: u32, parts: []Rect) -> bool {
	if width == 0 || height == 0 || u64(width) * u64(height) > g_pixels_most || len(parts) > PARTS_MOST {
		return false
	}
	if width != g_width || height != g_height || g_monitors != g_monitors_shown {
		return picture_replace(width, height)
	}
	for r in parts {
		if r.width == 0 || r.height == 0 || r.width > width || r.height > height || r.x > width - r.width || r.y > height - r.height {
			continue
		}
		transfer(g_picture, r, width)
	}
	transfers := g_requests
	for i in 0 ..< transfers { // after all transfers, so that the frame appears at once
		r := (^Transfer)(&g_buffers.requests[i]).r
		flush := request(Flush, .Resource_Flush)
		flush.r, flush.resource = r, u32(g_picture)
	}
	return requests_send()
}

// Creates a resource with the new size and switches to it. The old one stays on the screen until then.
@(private)
picture_replace :: proc "contextless" (width, height: u32) -> bool {
	old := g_picture
	new := Resource.Second if old == .First else .First
	all := Rect{0, 0, width, height}
	resource_create(new, FORMAT_B8G8R8X8, width, height, g_pixels)
	transfer(new, all, width)
	on := g_monitors
	for i in 0 ..< min(g_scanouts, MONITORS_MOST) {
		scanout := request(Scanout, .Set_Scanout)
		scanout.scanout = i // resource 0 disables the scanout
		for m in on.list[:on.count] {
			// The program may still use the previous size.
			if m.scanout == i && m.r.x < width {
				scanout.resource = u32(new)
				scanout.r = {m.r.x, 0, min(m.r.width, width - m.r.x), min(m.r.height, height)}
			}
		}
	}
	flush := request(Flush, .Resource_Flush)
	flush.r, flush.resource = all, u32(new)
	ok := requests_send()
	if ok {
		g_picture, g_width, g_height, g_monitors_shown = new, width, height, on
	}
	if unused := old if ok else new; unused != .None {
		request(Unref, .Resource_Unref).resource = u32(unused)
		requests_send()
	}
	return ok
}

@(private)
resource_create :: proc "contextless" (resource: Resource, format, width, height: u32, address: u64) {
	create := request(Create, .Resource_Create_2D)
	create.resource, create.format, create.width, create.height = u32(resource), format, width, height
	attach := request(Attach, .Resource_Attach_Backing)
	attach.resource, attach.entries = u32(resource), 1
	attach.address, attach.length = address, width * height * size_of(u32)
}

@(private)
transfer :: proc "contextless" (resource: Resource, r: Rect, pitch: u32) {
	t := request(Transfer, .Transfer_To_Host_2D)
	t.r, t.resource = r, u32(resource)
	t.offset = (u64(r.y) * u64(pitch) + u64(r.x)) * size_of(u32)
}

// -- The cursor, which has its own queue --

// Updates the cursor image. False if too many commands are in flight; then try again. Always true once the device has
// failed. A hidden cursor uses resource 0, as in Linux, as the specification does not say how to hide it. A transparent
// image does not work: QEMU then ties the host mouse to a cursor that does not move, and it stops at the screen edge.
pointer_change :: proc "contextless" (x, y: u32, hidden: bool) -> bool {
	g_pointer = .None if hidden else .Pointer
	if !hidden {
		transfer(.Pointer, {0, 0, POINTER_SIZE, POINTER_SIZE}, POINTER_SIZE)
		requests_send()
	}
	return pointer_place(x, y, .Update_Cursor) || !g_on
}

pointer_move :: proc "contextless" (x, y: u32) -> bool {
	return pointer_place(x, y, .Move_Cursor)
}

// Sends the cursor to the monitor at `x`. Each scanout has its own cursor, so it is hidden on the previous one.
@(private)
pointer_place :: proc "contextless" (x, y: u32, command: Command) -> bool {
	on := g_monitors_shown.list[0]
	for m in g_monitors_shown.list[:g_monitors_shown.count] {
		if x >= m.r.x && x - m.r.x < m.r.width {
			on = m
		}
	}
	command := command
	if on.scanout != g_pointer_on {
		pointer_send(.Update_Cursor, g_pointer_on, 0, 0, .None) or_return
		command = .Update_Cursor
	}
	pointer_send(command, on.scanout, x - min(on.r.x, x), y, g_pointer) or_return
	g_pointer_on = on.scanout
	return true
}

// False if too many commands are in flight. Try again after `arrived`.
@(private)
pointer_send :: proc "contextless" (command: Command, scanout, x, y: u32, image: Resource) -> bool {
	for {
		done, _ := virtio.queue_reap(&g_cursor) or_break
		if done < MOVES_MOST {
			g_moving[done] = false
		}
	}
	for &moving, i in g_moving {
		if !g_on || moving {
			continue
		}
		moving = true
		g_buffers.moves[i] = {header = {type = command}, scanout = scanout, x = x, y = y, resource = u32(image)}
		virtio.queue_submit(&g_cursor, u16(i))
		virtio.notify(&g_cursor)
		return true
	}
	return false
}

// -- Requests, which are sent in batches --

@(private)
request :: proc "contextless" ($T: typeid, type: Command) -> ^T {
	#assert(size_of(T) <= REQUEST_BYTES)
	i := g_requests
	g_requests += 1
	r := (^T)(&g_buffers.requests[i])
	r^ = {}
	header := (^Header)(r)
	header.type = type
	// A device with 3D responds before its rendering is done, but it has read the transferred memory by then. A fence would
	// delay each response by about 24 ms, as QEMU polls for finished work with a timer.
	if g_device.features & FEATURE_VIRGL == 0 {
		header.flags = FLAG_FENCE
	}
	response := &g_buffers.responses[i]
	response^ = {}
	g_control.descriptors[2 * i] = {u64(uintptr(r)), size_of(T), virtio.DESCRIPTOR_NEXT, u16(2 * i + 1)}
	g_control.descriptors[2 * i + 1] = {u64(uintptr(response)), size_of(Header), virtio.DESCRIPTOR_WRITE, 0}
	if type == .Get_Display_Info {
		g_buffers.info = {}
		g_control.descriptors[2 * i + 1] = {u64(uintptr(&g_buffers.info)), size_of(Display_Info), virtio.DESCRIPTOR_WRITE, 0}
	}
	return r
}

// Sends the batch and waits for it. False if a request failed. A device that does not respond is reset and not used again,
// as it could still write to memory.
@(private)
requests_send :: proc "contextless" (limit_us := u64(RESPONSE_US)) -> bool {
	count := g_requests
	g_requests = 0
	if !g_on {
		return false
	}
	for i in 0 ..< count {
		virtio.queue_submit(&g_control, u16(2 * i))
	}
	virtio.notify(&g_control)
	end := arch.tsc_us() + limit_us
	for done := 0; done < count; {
		if _, _, ok := virtio.queue_reap(&g_control); ok {
			done += 1
		} else if !thread.wait(g_arrived, end) {
			log.line("WARN", "virtio-gpu: the card does not respond")
			stop()
			return false
		}
	}
	for i in 0 ..< count {
		is_info := (^Header)(&g_buffers.requests[i]).type == .Get_Display_Info
		if (is_info && g_buffers.info.header.type != .Ok_Display_Info) || (!is_info && g_buffers.responses[i].type != .Ok_No_Data) {
			return false
		}
	}
	return true
}
