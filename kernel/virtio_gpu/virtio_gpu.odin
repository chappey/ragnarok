/*
The virtio graphics card: shows pictures that lie in memory, and a pointer above them. Some also draw in
3D, see render.odin. The card has its own copy of the picture, and nothing on the screen changes before a new part is complete.
Each monitor shows another part of the same picture.
Follows Virtio 1.2. One thread calls everything here except stop. Drivers 4
*/
package virtio_gpu

import "kernel:arch"
import "kernel:log"
import "kernel:memory"
import "kernel:pci"
import "kernel:thread"
import "kernel:virtio"

PARTS_MOST :: 12 // our choice
MONITORS_MOST :: 2 // our choice
POINTER_SIZE :: 64 // pixels each way. https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-3790006

@(private)
REQUESTS_MOST :: 2 * PARTS_MOST + 4 // with all that a new size takes
@(private)
REQUEST_BYTES :: 96 // the longest one
@(private)
MOVES_MOST :: 8 // our choice: of the pointer, on their way
@(private)
WIDTH_MOST :: 7680 // our choice, of all monitors together
@(private)
RESPONSE_US :: 2_000_000 // our choice: the specification sets no limit

Rect :: struct {
	x, y, width, height: u32,
}

Monitor :: struct {
	scanout: u32, // which connector of the card
	r:       Rect, // of the picture
}

Monitors :: struct {
	list:  [MONITORS_MOST]Monitor,
	count: int,
}

// What the card reads and writes besides pixels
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
@(private)
g_monitors, g_monitors_shown: Monitors // as they are now, and at the last new picture
@(private)
g_scanouts: u32 // connectors that the card has
@(private)
g_pointer_on: u32 // the one that shows the pointer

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

// Takes the screen from the card and gives it back to the firmware's framebuffer, for a panic.
// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-3840007
stop :: proc "contextless" () {
	if g_on {
		g_on = false
		virtio.reset(&g_device)
	}
}

// Whether the size of the screen may have changed since the last call.
display_changed :: proc "contextless" () -> bool {
	if !g_on || arch.mmio_read32(g_device.config + EVENTS_READ) & EVENT_DISPLAY == 0 {
		return false
	}
	arch.mmio_write32(g_device.config + EVENTS_CLEAR, EVENT_DISPLAY)
	return true
}

// What monitors there are and the size they want, side by side in one picture. One for which that has no room stays dark.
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
// Shows parts of the picture. If it or the monitors have another size than the last time, all of it is new.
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
	on := g_monitors
	for i in 0 ..< min(g_scanouts, MONITORS_MOST) {
		scanout := request(Scanout, .Set_Scanout)
		scanout.scanout = i // with no resource, it is dark
		for m in on.list[:on.count] {
			// The program may not know of the latest size yet.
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
	return pointer_place(x, y, .Update_Cursor) || !g_on
}

pointer_move :: proc "contextless" (x, y: u32) -> bool {
	return pointer_place(x, y, .Move_Cursor)
}

// Finds the monitor. Each has a pointer of its own, so the one it leaves gets none.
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

// False if too many are on their way: try again after `arrived`.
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

// -- Commands: some are put together, and then all are sent and waited for --

@(private)
request :: proc "contextless" ($T: typeid, type: Command) -> ^T {
	#assert(size_of(T) <= REQUEST_BYTES)
	i := g_requests
	g_requests += 1
	r := (^T)(&g_buffers.requests[i])
	r^ = {}
	header := (^Header)(r)
	header.type = type
	// One that draws in 3D goes on while it responds, but it has read the picture by then. With a fence it would only
	// respond once a timer of QEMU finds all of its work done, which takes some 24 ms for each request.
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

// False if one of them failed. A card that does not respond is not used again, as it may still write.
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
