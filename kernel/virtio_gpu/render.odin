package virtio_gpu

import "base:intrinsics"
import "kernel:memory"
import "kernel:pci"
import "lib:ipc"

/*
Work in 3D for one program, on a card that has it. The program says what it wants by numbers, and each is checked here
before the card gets it. What it draws is a stream of words that is not read here: it reaches only the resources of its own
context, never the picture on the screen. All addresses that the card gets come from here. Drivers 4.11
*/

@(private="file")
STREAMS_MOST :: CONTROL_SIZE - 2 * REQUESTS_MOST // descriptors that no request needs, one for the words of each Submit
@(private="file")
CARD_BYTES_MOST :: 1 << 30 // our choice, of its own memory
@(private="file")
RENDER_US :: 10_000_000 // our choice: the first use of a shader has it compiled
@(private="file")
CONTEXT :: 1

@(private="file")
g_card: ^ipc.Gpu_Card
@(private="file")
g_data_bytes: u64
@(private="file")
g_streams: int // in the requests that are not sent yet
@(private="file")
g_has_context: bool
@(private="file")
g_bytes: u64 // of the card, in resources
@(private="file")
g_resources: [ipc.GPU_RESOURCES_MOST]Card_Resource

@(private="file")
Card_Resource :: struct {
	bytes:  u64, // 0: a free row
	format: ipc.Gpu_Format,
}

// Whether the card that shows the screen also draws in 3D
is_renderer :: proc "contextless" () -> bool {
	return g_on && g_device.features & FEATURE_VIRGL != 0
}

// Makes what is shared with the program, with so many bytes for pixels, textures and the like. Only during boot
render_open :: proc "contextless" (data_bytes: u64) -> (card: ^ipc.Gpu_Card, pages: u64) {
	g_data_bytes = data_bytes
	pages = memory.pages_of(u64(offset_of(ipc.Gpu_Card, data)) + data_bytes)
	g_card = (^ipc.Gpu_Card)(uintptr(pci.dma_push(g_device.pci, int(pages))))
	g_card.data_bytes = data_bytes
	return g_card, pages
}

// Does what the program has listed. If anything of it fails the card may have done a part, and only Reset helps.
render :: proc "contextless" () -> bool {
	count := intrinsics.volatile_load(&g_card.count)
	if count > ipc.GPU_COMMANDS_MOST {
		return false
	}
	good := true
	for i in 0 ..< count {
		c := intrinsics.volatile_load(&g_card.commands[i]) // our copy, as the program can still write there
		render_room() or_return
		if good = render_command(&c); !good {
			break
		}
	}
	return render_send() && good
}

@(private="file")
render_send :: proc "contextless" () -> bool {
	g_streams = 0
	return requests_send(RENDER_US)
}

// Room for all that one command can need
@(private="file")
render_room :: proc "contextless" () -> bool {
	return g_requests + 3 <= REQUESTS_MOST && g_streams < STREAMS_MOST || render_send()
}

@(private="file")
render_command :: proc "contextless" (c: ^ipc.Gpu_Command) -> bool {
	if c.op == .Reset {
		return context_reset()
	}
	if !g_has_context {
		return false
	}
	if c.op == .Submit {
		if c.count == 0 || c.count > ipc.GPU_WORDS_MOST || c.at > u64(ipc.GPU_WORDS_MOST - c.count) {
			return false
		}
		words := &g_card.words.words[c.at]
		submit := request(Submit, .Submit_3D)
		submit.context_id, submit.bytes = CONTEXT, c.count * size_of(u32)
		at := u16(2 * (g_requests - 1))
		between := u16(2 * REQUESTS_MOST + g_streams)
		g_streams += 1
		g_control.descriptors[at].next = between
		g_control.descriptors[between] = {u64(uintptr(words)), submit.bytes, 1, at + 1}
		return true
	}

	row := c.resource - ipc.GPU_RESOURCE_FIRST
	if c.resource < ipc.GPU_RESOURCE_FIRST || row >= ipc.GPU_RESOURCES_MOST {
		return false
	}
	r := &g_resources[row]
	#partial switch c.op {
	case .Create:
		return resource_make(c, r)
	case .Release:
		if r.bytes == 0 {
			return false
		}
		g_bytes -= r.bytes
		r^ = {}
		context_resource(.Context_Detach_Resource, c.resource)
		request(Unref, .Resource_Unref).resource = c.resource
		return true
	case .Put, .Get:
		if r.bytes == 0 || !is_inside(c, format_bytes(r.format)) {
			return false
		}
		move := request(Transfer_3D, .Transfer_To_Host_3D if c.op == .Put else .Transfer_From_Host_3D)
		move.context_id = CONTEXT
		move.x, move.y, move.z = c.x, c.y, c.z
		move.width, move.height, move.depth = c.width, c.height, c.depth
		move.offset, move.resource, move.level = c.at, c.resource, c.level
		move.pitch, move.layer_pitch = c.pitch, c.layer_pitch
		return true
	}
	return false
}

// Forgets all that a program has made, also one that has ended, and begins anew.
@(private="file")
context_reset :: proc "contextless" () -> bool {
	if g_has_context {
		g_has_context = false
		request(Header, .Context_Destroy).context_id = CONTEXT
	}
	for &r, i in g_resources {
		if r.bytes != 0 {
			r = {}
			render_room()
			request(Unref, .Resource_Unref).resource = ipc.GPU_RESOURCE_FIRST + u32(i)
		}
	}
	g_bytes = 0
	render_send() // one that could not be made cannot be given back either, which is no harm
	create := request(Context_Create, .Context_Create)
	create.context_id = CONTEXT
	g_has_context = render_send()
	return g_has_context
}

@(private="file")
resource_make :: proc "contextless" (c: ^ipc.Gpu_Command, r: ^Card_Resource) -> bool {
	each := format_bytes(c.format)
	if r.bytes != 0 || each == 0 || c.binds &~ ipc.GPU_BINDS_ALL != {} || c.binds == {} {
		return false
	}
	bytes := each * u64(c.width)
	switch c.shape {
	case .Buffer:
		if c.width == 0 || c.width > ipc.GPU_BUFFER_BYTES_MOST || c.format != .R8 || c.height != 1 || c.layers != 1 || c.levels != 0 || c.samples != 0 {
			return false
		}
	case .Picture, .Cube:
		if c.width == 0 || c.width > ipc.GPU_SIDE_MOST || c.height == 0 || c.height > ipc.GPU_SIDE_MOST || c.levels > 14 || c.samples > 8 {
			return false
		}
		if c.layers != (6 if c.shape == .Cube else 1) || c.width >> c.levels == 0 && c.height >> c.levels == 0 {
			return false
		}
		bytes *= u64(c.height) * u64(c.layers) * u64(max(c.samples, 1)) * (2 if c.levels != 0 else 1)
	case:
		return false
	}
	if g_bytes + bytes > CARD_BYTES_MOST {
		return false
	}
	g_bytes += bytes
	r^ = {bytes, c.format}
	create := request(Create_3D, .Resource_Create_3D)
	create.resource, create.target, create.format, create.bind = c.resource, u32(c.shape), u32(c.format), transmute(u32)c.binds
	create.width, create.height, create.depth, create.layers = c.width, c.height, 1, c.layers
	create.levels, create.samples = c.levels, c.samples
	// All of them have the same memory behind them, and each transfer says where in it.
	attach := request(Attach, .Resource_Attach_Backing)
	attach.resource, attach.entries = c.resource, 1
	attach.address, attach.length = u64(uintptr(&g_card.data)), u32(g_data_bytes)
	context_resource(.Context_Attach_Resource, c.resource)
	return true
}

@(private="file")
context_resource :: proc "contextless" (type: Command, resource: u32) {
	r := request(Context_Resource, type)
	r.context_id, r.resource = CONTEXT, resource
}

// Whether all that a transfer reads or writes is in the memory for it
@(private="file")
is_inside :: proc "contextless" (c: ^ipc.Gpu_Command, each: u64) -> bool {
	if c.width == 0 || c.height == 0 || c.depth == 0 || c.width > ipc.GPU_BUFFER_BYTES_MOST || c.height > ipc.GPU_SIDE_MOST || c.depth > 6 {
		return false
	}
	row := u64(c.width) * each
	if c.height > 1 && u64(c.pitch) < row || c.depth > 1 && u64(c.layer_pitch) < u64(c.pitch) * u64(c.height) {
		return false
	}
	bytes := u64(c.layer_pitch) * u64(c.depth - 1) + u64(c.pitch) * u64(c.height - 1) + row
	return bytes <= g_data_bytes && c.at <= g_data_bytes - bytes
}

// Of one pixel; 0 for a format that we do not know
@(private="file")
format_bytes :: proc "contextless" (format: ipc.Gpu_Format) -> u64 {
	switch format {
	case .R8:                                                         return 1
	case .Bgra8, .Bgrx8, .Rgba8, .Bgra8_Srgb, .Rgba8_Srgb, .Rgb_Float11: return 4
	case .Depth32, .Depth24_Stencil8:                                 return 4
	case .Rgba_Float16:                                               return 8
	}
	return 0
}