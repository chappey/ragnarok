/*
The virtio graphics card: shows pictures that lie in memory, and a pointer above them, without 3D. The
card has its own copy of the picture, and nothing on the screen changes before a new part is complete.
Follows Virtio 1.2. One thread calls everything here except stop. Drivers 4
*/
package virtio_gpu

import "kernel:arch"
import "kernel:log"
import "kernel:pci"
import "kernel:thread"
import "kernel:virtio"

PARTS_MOST :: 12 // our choice
POINTER_SIZE :: 64 // pixels each way. https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-3790006

@(private)
REQUESTS_MOST :: 2 * PARTS_MOST + 4 // with all that a new size takes
@(private)
MOVES_MOST :: 8 // our choice: of the pointer, on their way
@(private)
RESPONSE_US :: 2_000_000 // our choice: the specification sets no limit

Rect :: struct {
	x, y, width, height: u32,
}

// What the card reads and writes besides pixels
@(private)
Buffers :: struct {
	requests:  [REQUESTS_MOST][64]u8,
	responses: [REQUESTS_MOST]Header,
	info:      Display_Info,
	moves:     [MOVES_MOST]Cursor,
}
#assert(size_of(Buffers) <= 4096)
#assert(2 * REQUESTS_MOST <= CONTROL_SIZE && MOVES_MOST <= CURSOR_SIZE)

@(private)
Resource :: enum u32 {
	None,
	Pointer,
	First, // the picture is one of these two, and the other while its size changes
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
g_requests: int // put together, not sent yet
@(private)
g_moving: [MOVES_MOST]bool // the card has that one
@(private)
g_pointer: Resource // its image, or None while it is hidden
@(private)
g_on: bool
@(private)
g_pixels, g_pixels_most: u64 // where the picture is, and how many can be there
@(private)
g_picture: Resource
@(private)
g_width, g_height: u32

/*
Starts the first card there is. The picture is at `pixels`, its rows without gaps, and the one of the
pointer at `pointer`, with an alpha channel; both are whole pages. `arrived` is raised when the card has
something to say.
*/
open :: proc "contextless" (pixels, pixels_most, pointer: u64, arrived: ^thread.Event) -> bool {
	dev := virtio.find(TYPE)
	if dev == nil {
		return false
	}
	g_pixels, g_pixels_most, g_arrived = pixels, pixels_most, arrived
	if !card_start(dev, pointer) {
		log.line("WARN", "virtio-gpu: the card does not start")
		return false
	}
	return true
}

is_there :: proc "contextless" () -> bool {
	return virtio.find(TYPE) != nil
}

@(private)
card_start :: proc "contextless" (dev: ^pci.Device, pointer: u64) -> (ok: bool) {
	POINTER_BYTES :: POINTER_SIZE * POINTER_SIZE * size_of(u32)
	g_device = virtio.start(dev, CONFIG_BYTES, 0, "screen", g_arrived, watch = true) or_return
	defer if !ok {
		g_on = false
		virtio.fail(&g_device)
	}
	pci.dma_allow(dev, g_pixels, g_pixels_most * size_of(u32))
	pci.dma_allow(dev, pointer, POINTER_BYTES)
	g_buffers = (^Buffers)(uintptr(pci.dma_push(dev, 1)))
	g_control = virtio.queue_open(&g_device, CONTROL, CONTROL_SIZE) or_return
	g_cursor = virtio.queue_open(&g_device, CURSOR, CURSOR_SIZE) or_return
	for &move, i in g_buffers.moves {
		g_cursor.descriptors[i] = {u64(uintptr(&move)), size_of(Cursor), 0, 0}
	}
	virtio.ready(&g_device)
	g_on = true
	resource_create(.Pointer, FORMAT_B8G8R8A8, POINTER_SIZE, POINTER_SIZE, pointer)
	return requests_send()
}

// Takes the screen from the card and gives it back to the firmware's framebuffer, for a panic.
// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-3840007
stop :: proc "contextless" () {
	if g_on {
		g_on = false
		virtio.reset(&g_device)
	}
}

// Whether the size of the screen may have changed since the last call.
is_news :: proc "contextless" () -> bool {
	if !g_on || arch.mmio_read32(g_device.config + EVENTS_READ) & EVENT_DISPLAY == 0 {
		return false
	}
	arch.mmio_write32(g_device.config + EVENTS_CLEAR, EVENT_DISPLAY)
	return true
}

// The size that the screen wants, as much of it as a picture can have.
size :: proc "contextless" () -> (width, height: u32, ok: bool) {
	request(Header, .Get_Display_Info)
	requests_send() or_return
	mode := g_buffers.info.modes[0]
	if mode.enabled == 0 || mode.r.width == 0 || mode.r.height == 0 {
		return 1024, 768, true // https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-3720005
	}
	width = clamp(mode.r.width, 320, 7680) // our choice
	height = clamp(mode.r.height, 200, u32(g_pixels_most / u64(width)))
	return width, height, true
}

// Shows parts of the picture. If it has another size than the last one, all of it is new.
show :: proc "contextless" (width, height: u32, parts: []Rect) -> bool {
	if width == 0 || height == 0 || u64(width) * u64(height) > g_pixels_most || len(parts) > PARTS_MOST {
		return false
	}
	if width != g_width || height != g_height {
		return picture_replace(width, height)
	}
	for r in parts {
		if r.width == 0 || r.height == 0 || r.width > width || r.height > height || r.x > width - r.width || r.y > height - r.height {
			continue
		}
		transfer(g_picture, r, width)
	}
	transfers := g_requests
	for i in 0 ..< transfers { // all of them are complete before the first is seen
		r := (^Transfer)(&g_buffers.requests[i]).r
		flush := request(Flush, .Resource_Flush)
		flush.r, flush.resource = r, u32(g_picture)
	}
	return requests_send()
}

// The old one stays on the screen until the new one is there.
@(private)
picture_replace :: proc "contextless" (width, height: u32) -> bool {
	old := g_picture
	new := Resource.Second if old == .First else .First
	all := Rect{0, 0, width, height}
	resource_create(new, FORMAT_B8G8R8X8, width, height, g_pixels)
	transfer(new, all, width)
	scanout := request(Scanout, .Set_Scanout)
	scanout.r, scanout.resource = all, u32(new)
	flush := request(Flush, .Resource_Flush)
	flush.r, flush.resource = all, u32(new)
	ok := requests_send()
	if ok {
		g_picture, g_width, g_height = new, width, height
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

// -- The pointer: a queue of its own in the card --

// Has the card take a new image of the pointer. False if too many moves are on their way: try again. A card
// that is out of use takes anything. A hidden one has no image, as in Linux; the specification does not say how.
// An image that is all transparent would not do: QEMU then ties the mouse of the host to a pointer that stands still,
// and its motion ends at the edge of the screen.
pointer_change :: proc "contextless" (x, y: u32, hidden: bool) -> bool {
	g_pointer = .None if hidden else .Pointer
	if !hidden {
		transfer(.Pointer, {0, 0, POINTER_SIZE, POINTER_SIZE}, POINTER_SIZE)
		requests_send()
	}
	return pointer_send(.Update_Cursor, x, y) || !g_on
}

pointer_move :: proc "contextless" (x, y: u32) -> bool {
	return pointer_send(.Move_Cursor, x, y)
}

// False if too many are on their way: try again after `arrived`.
@(private)
pointer_send :: proc "contextless" (command: Command, x, y: u32) -> bool {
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
		g_buffers.moves[i] = {header = {type = command}, x = x, y = y, resource = u32(g_pointer)}
		virtio.queue_submit(&g_cursor, u16(i))
		virtio.notify(&g_cursor)
		return true
	}
	return false
}

// -- Commands: some are put together, and then all are sent and waited for --

@(private)
request :: proc "contextless" ($T: typeid, type: Command) -> ^T {
	#assert(size_of(T) <= 64)
	i := g_requests
	g_requests += 1
	r := (^T)(&g_buffers.requests[i])
	r^ = {}
	header := (^Header)(r)
	header.type, header.flags = type, FLAG_FENCE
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

// False if one of them failed. A card that does not respond is not used again, as it may still write.
@(private)
requests_send :: proc "contextless" () -> bool {
	count := g_requests
	g_requests = 0
	if !g_on {
		return false
	}
	for i in 0 ..< count {
		virtio.queue_submit(&g_control, u16(2 * i))
	}
	virtio.notify(&g_control)
	end := arch.tsc_us() + RESPONSE_US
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
