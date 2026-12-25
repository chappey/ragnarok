#+private
package virtio_gpu

// Structures and commands of the 2D part of the GPU device, Virtio 1.2, 5.7.

TYPE :: 16 // https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-3660001

FEATURE_VIRGL :: 1 << 0 // it draws in 3D. https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-3680003

// The numbers of the queues and their sizes, which are our choice. https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-3670002
CONTROL :: 0
CURSOR :: 1
CONTROL_SIZE :: 64
CURSOR_SIZE :: 16

// Offsets in its configuration. https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-3690004
EVENTS_READ :: 0
EVENTS_CLEAR :: 4
NUM_SCANOUTS :: 8
CONFIG_BYTES :: 16
EVENT_DISPLAY :: 1

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-3800007
Command :: enum u32 {
	None,
	Get_Display_Info = 0x0100,
	Resource_Create_2D,
	Resource_Unref,
	Set_Scanout,
	Resource_Flush,
	Transfer_To_Host_2D,
	Resource_Attach_Backing,
	Update_Cursor = 0x0300,
	Move_Cursor,
	Ok_No_Data = 0x1100,
	Ok_Display_Info,
}
FLAG_FENCE :: 1 // the response comes when it is done

Header :: struct {
	type:     Command,
	flags:    u32,
	fence_id: u64,
	context_id, ring: u32,
}
#assert(size_of(Header) == 24)

// The commands. https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-3810008
SCANOUTS_MOST :: 16
Display_Info :: struct {
	header: Header,
	modes:  [SCANOUTS_MOST]struct {
		r:       Rect,
		enabled: u32,
		flags:   u32,
	},
}
#assert(size_of(Display_Info) == 408)

FORMAT_B8G8R8A8 :: 1 // as bytes, which is 0xAARRGGBB
FORMAT_B8G8R8X8 :: 2
Create :: struct {
	header:        Header,
	resource:      u32,
	format:        u32,
	width, height: u32,
}

Attach :: struct {
	header:   Header,
	resource: u32,
	entries:  u32,
	address:  u64, // the only entry
	length:   u32,
	_:        u32,
}
#assert(size_of(Attach) == 48)

Scanout :: struct {
	header:   Header,
	r:        Rect,
	scanout:  u32,
	resource: u32,
}

Transfer :: struct {
	header:   Header,
	r:        Rect,
	offset:   u64,
	resource: u32,
	_:        u32,
}
#assert(size_of(Transfer) == 56)

Flush :: struct {
	header:   Header,
	r:        Rect,
	resource: u32,
	_:        u32,
}

Unref :: struct {
	header:   Header,
	resource: u32,
	_:        u32,
}

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-38300010
Cursor :: struct {
	header:       Header,
	scanout:      u32,
	x, y:         u32,
	_:            u32,
	resource:     u32,
	hot_x, hot_y: u32,
	_:            u32,
}
#assert(size_of(Cursor) == 56)
