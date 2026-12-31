#+private
package virtio_gpu

// Structures and commands of the GPU device, [spec:virtio-1.2#p84] (5.7).

TYPE :: 16 // https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-3660001

FEATURE_VIRGL :: 1 << 0 // 3D rendering. https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-3680003

// Queue numbers, and queue sizes (our choice). https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-3670002
CONTROL :: 0
CURSOR :: 1
CONTROL_SIZE :: 64
CURSOR_SIZE :: 16

// Offsets in the device configuration. https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-3690004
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
	Context_Create = 0x0200,
	Context_Destroy,
	Context_Attach_Resource,
	Context_Detach_Resource,
	Resource_Create_3D,
	Transfer_To_Host_3D,
	Transfer_From_Host_3D,
	Submit_3D,
	Update_Cursor = 0x0300,
	Move_Cursor,
	Ok_No_Data = 0x1100,
	Ok_Display_Info,
}
FLAG_FENCE :: 1 // respond only when the command is complete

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

FORMAT_B8G8R8A8 :: 1 // in byte order, so 0xAARRGGBB as a u32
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

// 3D commands. [spec:virtio-1.2] only gives their numbers; the structures are from the Linux header.
// https://github.com/torvalds/linux/blob/v6.12/include/uapi/linux/virtio_gpu.h
Context_Create :: struct {
	using header: Header,
	name_length:  u32,
	kind:         u32, // 0: virgl
	name:         [64]u8,
}
#assert(size_of(Context_Create) == 96)

Context_Resource :: struct {
	using header: Header,
	resource:     u32,
	_:            u32,
}
#assert(size_of(Context_Resource) == 32)

Create_3D :: struct {
	using header:         Header,
	resource:             u32,
	target, format, bind: u32,
	width, height, depth: u32,
	layers:               u32,
	levels:               u32, // the last mipmap level, 0 without mipmaps
	samples:              u32,
	_:                    [2]u32,
}
#assert(size_of(Create_3D) == 72)

Transfer_3D :: struct {
	using header:         Header,
	x, y, z:              u32,
	width, height, depth: u32,
	offset:               u64,
	resource, level:      u32,
	pitch, layer_pitch:   u32, // bytes
}
#assert(size_of(Transfer_3D) == 72)

Submit :: struct {
	using header: Header,
	bytes:        u32, // size of the command stream, which has its own descriptor
	_:            u32,
}
#assert(size_of(Submit) == 32)
