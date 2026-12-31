package virtio_gpu

import "base:intrinsics"
import "kernel:memory"
import "kernel:pci"
import "lib:ipc"

/*
3D rendering for one program, if the device supports virgl. The kernel checks every command before the device gets it,
and supplies all addresses. It does not check the virgl command stream: that can only reach the resources of its own
context, never the picture on the screen. Drivers 4.11
*/
// [doc:drivers#4] (4.11)

@(private="file")
STREAMS_MOST :: CONTROL_SIZE - 2 * REQUESTS_MOST // the descriptors left over by requests, one for the words of each Submit
@(private="file")
CARD_BYTES_MOST :: 1 << 30 // our choice: limit for all resources
@(private="file")
RENDER_US :: 10_000_000 // our choice: long enough to compile shaders
@(private="file")
CONTEXT :: 1

@(private="file")
g_card: ^ipc.Gpu_Card
@(private="file")
g_data_bytes: u64
@(private="file")
g_streams: int // Submits in the batch that is being built
@(private="file")
g_has_context: bool
@(private="file")
g_bytes: u64 // the size of all resources
@(private="file")
g_resources: [ipc.GPU_RESOURCES_MOST]ipc.Gpu_Made // a row with 0 layers is free

// Whether the device supports 3D
is_renderer :: proc "contextless" () -> bool {
	return g_on && g_device.features & FEATURE_VIRGL != 0
}

// Allocates the memory shared with the program, with `data_bytes` for transfers. Only during boot
render_open :: proc "contextless" (data_bytes: u64) -> (card: ^ipc.Gpu_Card, pages: u64) {
	g_data_bytes = data_bytes
	pages = memory.pages_of(u64(offset_of(ipc.Gpu_Card, data)) + data_bytes)
	g_card = (^ipc.Gpu_Card)(uintptr(pci.dma_alloc(g_device.pci, int(pages))))
	g_card.data_bytes = data_bytes
	return g_card, pages
}

// Runs the commands that the program has listed. After a failure some may have run, and the program must send Reset.
render :: proc "contextless" () -> bool {
	count := intrinsics.volatile_load(&g_card.count)
	if count > ipc.GPU_COMMANDS_MOST {
		return false
	}
	good := true
	for i in 0 ..< count {
		c := intrinsics.volatile_load(&g_card.commands[i]) // copy it before the checks, as the program can still write to it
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

// Makes room for the requests of one command, by sending the batch if necessary.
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
		return resource_3d_create(c, r)
	case .Release:
		if r.layers == 0 {
			return false
		}
		g_bytes -= r.bytes
		r^ = {}
		context_resource(.Context_Detach_Resource, c.resource)
		request(Unref, .Resource_Unref).resource = c.resource
		return true
	case .Put, .Get:
		if !ipc.gpu_move_check(c, r^, g_data_bytes) {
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

// Destroys the context and all resources, including those of a program that has ended, and creates a new context.
@(private="file")
context_reset :: proc "contextless" () -> bool {
	if g_has_context {
		g_has_context = false
		request(Header, .Context_Destroy).context_id = CONTEXT
	}
	for &r, i in g_resources {
		if r.layers != 0 {
			r = {}
			render_room()
			request(Unref, .Resource_Unref).resource = ipc.GPU_RESOURCE_FIRST + u32(i)
		}
	}
	g_bytes = 0
	render_send() // ignore errors: a resource whose creation failed cannot be released
	create := request(Context_Create, .Context_Create)
	create.context_id = CONTEXT
	g_has_context = render_send()
	return g_has_context
}

@(private="file")
resource_3d_create :: proc "contextless" (c: ^ipc.Gpu_Command, r: ^ipc.Gpu_Made) -> bool {
	if r.layers != 0 {
		return false
	}
	made := ipc.gpu_make_check(c) or_return
	if g_bytes + made.bytes > CARD_BYTES_MOST {
		return false
	}
	g_bytes += made.bytes
	r^ = made
	create := request(Create_3D, .Resource_Create_3D)
	create.resource, create.target, create.format, create.bind = c.resource, u32(c.shape), u32(c.format), transmute(u32)c.binds
	create.width, create.height, create.depth, create.layers = c.width, c.height, 1, c.layers
	create.levels, create.samples = c.levels, c.samples
	// All resources share one backing memory, and each transfer has an offset into it.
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
