package gpu_service

import "base:intrinsics"
import "lib:draw/gpu"
import "lib:ipc"

/*
What is on the card before any program comes: the shaders, all kinds of state that a draw can ask for, and four things of
our own. Everything has a number that we choose, and what belongs to a row of `g_things` gets one from its row.
*/

// Resources of our own come first, and those of programs from OWN_MOST on.
Own :: enum u32 {
	White, // one texel, for what has no texture
	Far, // a picture of the sun with nothing in it
	Rows, // a color for each row of a target
	Whole, // three vertices, for a triangle over all of a target
	Alive, // one pixel, for card_ask
}
OWN_MOST :: 8

Handle :: enum u32 {
	Vertices = 1,
	Place, // vertices of which only the place is wanted
	Blend, // + 0 colors as they are, 1 mixed, 2 none
	Depth = Blend + 3, // + 1 with a test, + 2 if it is written
	Rasterizer = Depth + 4, // + a Cull, + 3 for wires
	Biased = Rasterizer + 6, // the one that is made anew for each other bias
	Sampler, // + 1 for Nearest, + 2 for Clamp
	Sampler_Sun = Sampler + 4,
	Sampler_Rows,
	Vertex_Shader,
	Fragment_Shader = Vertex_Shader + 4,
	Own = 64, // + 4 for each Own, as below
	Thing = 128, // + 4 for each row: its view, and how it is drawn into, as a color and as a depth
}
#assert(len(Vertex_Shader) == 4 && int(Handle.Fragment_Shader) + len(Fragment_Shader) <= int(Handle.Own))

VIEW, COLOR, DEPTH :: 0, 1, 2

own_resource :: proc "contextless" (own: Own) -> u32 {
	return ipc.GPU_RESOURCE_FIRST + u32(own)
}

own_handle :: proc "contextless" (own: Own, part: u32) -> u32 {
	return u32(Handle.Own) + u32(own) * 4 + part
}

FORMAT_FLOAT_2 :: 29 // virgl_hw.h, as are the next two
FORMAT_FLOAT_3 :: 30
FORMAT_BYTES_4 :: 67

FUNCTION_LESS :: 1 // p_defines.h of Mesa, PIPE_FUNC
FUNCTION_LESS_EQUAL :: 3
FUNCTION_ALWAYS :: 7

ROWS_MOST :: gpu.SIDE_MOST

// Makes all of it, after a Reset.
card_setup :: proc "contextless" (w: ^Work, text_memory: []u8) -> bool {
	w^ = {card = w.card, data = w.data, most = w.most, send = w.send}
	g_biased = {}
	work_command(w, {op = .Reset})

	at, _ := work_stage(w, 4)
	(^u32)(w.data[at:])^ = max(u32)
	resource_make(w, own_resource(.White), 1, 1, 0, .Bgra8, {.Texture})
	resource_put(w, own_resource(.White), at, 0, 0, 1, 1)
	resource_make(w, own_resource(.Far), 1, 1, 0, .Depth24, {.Depth, .Texture})
	resource_make(w, own_resource(.Rows), 1, ROWS_MOST, 0, .Bgra8, {.Texture})
	WHOLE_BYTES :: 3 * size_of(gpu.Vertex)
	at, _ = work_stage(w, WHOLE_BYTES)
	// Its v goes from 0 at the top of the target to 1 at the bottom, and rows_draw says how many rows that are.
	whole := ([^]gpu.Vertex)(w.data[at:])
	whole[0] = {position = {-1, 1, 0}, uv = {0.5, 0}}
	whole[1] = {position = {-1, -3, 0}, uv = {0.5, 2}}
	whole[2] = {position = {3, 1, 0}, uv = {0.5, 0}}
	buffer_make(w, own_resource(.Whole), WHOLE_BYTES, .Vertices)
	buffer_put(w, own_resource(.Whole), at, 0, WHOLE_BYTES)

	resource_make(w, own_resource(.Alive), 1, 1, 0, .Bgra8, {.Target})

	work_room(w, 256)
	surface_make(w, own_handle(.Alive, COLOR), own_resource(.Alive), .Bgra8)
	view_make(w, own_handle(.White, VIEW), own_resource(.White), .Bgra8, 0)
	view_make(w, own_handle(.Far, VIEW), own_resource(.Far), .Depth24, 0)
	view_make(w, own_handle(.Rows, VIEW), own_resource(.Rows), .Bgra8, 0)
	surface_make(w, own_handle(.Far, DEPTH), own_resource(.Far), .Depth24)
	put(w, .Set_Framebuffer, .None, 0, own_handle(.Far, DEPTH))
	clear(w, 0, 1, colors = false)

	put(w, .Create_Object, .Vertex_Elements, u32(Handle.Vertices),
		u32(offset_of(gpu.Vertex, position)), 0, 0, FORMAT_FLOAT_3,
		u32(offset_of(gpu.Vertex, normal)), 0, 0, FORMAT_FLOAT_3,
		u32(offset_of(gpu.Vertex, uv)), 0, 0, FORMAT_FLOAT_2,
		u32(offset_of(gpu.Vertex, color)), 0, 0, FORMAT_BYTES_4)
	put(w, .Create_Object, .Vertex_Elements, u32(Handle.Place), 0, 0, 0, FORMAT_FLOAT_3)

	// Red, green and blue, never alpha. Mixed: by the alpha of what comes, and the rest of what is there
	MIXED :: 1 | 0 << 1 | 3 << 4 | 0x13 << 9 | 0 << 14 | 1 << 17 | 0x13 << 22
	for target, i in ([3]u32{7 << 27, MIXED | 7 << 27, 0}) {
		put(w, .Create_Object, .Blend, u32(Handle.Blend) + u32(i), 0, 0, target, 0, 0, 0, 0, 0, 0, 0)
	}
	for i in u32(0) ..< 4 {
		tests, writes := i & 1, i >> 1
		function := u32(FUNCTION_LESS if tests != 0 else FUNCTION_ALWAYS) // what is not tested can still be written
		put(w, .Create_Object, .Depth, u32(Handle.Depth) + i, (tests | writes) | writes << 1 | function << 2, 0, 0, 0)
	}
	for cull in gpu.Cull {
		rasterizer_make(w, u32(Handle.Rasterizer) + u32(cull), cull, false, 0)
		rasterizer_make(w, u32(Handle.Rasterizer) + 3 + u32(cull), cull, true, 0)
	}
	REPEAT, EDGE :: 0, 2
	LINEAR :: 1
	for i in u32(0) ..< 4 {
		wrap := u32(EDGE if i & 2 != 0 else REPEAT)
		filter := u32(0 if i & 1 != 0 else LINEAR) // PIPE_TEX_FILTER and PIPE_TEX_MIPFILTER: 0 nearest, 1 linear
		sampler_make(w, u32(Handle.Sampler) + i, wrap | wrap << 3 | wrap << 6 | filter << 9 | filter << 11 | filter << 13)
	}
	NO_LEVELS :: 2 << 11
	sampler_make(w, u32(Handle.Sampler_Sun), EDGE | EDGE << 3 | EDGE << 6 | LINEAR << 9 | NO_LEVELS | LINEAR << 13 | 1 << 15 | FUNCTION_LESS_EQUAL << 16)
	sampler_make(w, u32(Handle.Sampler_Rows), EDGE | EDGE << 3 | EDGE << 6 | NO_LEVELS)
	for shader in Vertex_Shader {
		text := Text{bytes = text_memory}
		vertex_text(&text, shader)
		shader_make(w, u32(Handle.Vertex_Shader) + u32(shader), VERTEX_STAGE, &text)
	}
	for shader in Fragment_Shader {
		text := Text{bytes = text_memory}
		fragment_text(&text, shader)
		shader_make(w, u32(Handle.Fragment_Shader) + u32(shader), FRAGMENT_STAGE, &text)
	}
	at, _ = work_stage(w, 4)
	question := card_ask(w, at)
	return work_send(w) && card_answers(w, question)
}

/*
A card that finds something wrong in our words tells only its own log. From then on it does nothing, and all that is asked of
it seems to work. So with each picture that comes back we have it paint one pixel in a color that no earlier answer had.
*/
Question :: struct {
	at:    int,
	color: u32,
}

// t: where 4 bytes for the answer are staged
card_ask :: proc "contextless" (w: ^Work, at: int) -> (q: Question) {
	g_question = g_question % 0xFF_FFFF + 1
	q = {at, g_question}
	work_room(w, 32)
	put(w, .Set_Framebuffer, .None, 1, 0, own_handle(.Alive, COLOR))
	clear(w, q.color, 1, colors = true, depths = false)
	intrinsics.mem_zero(w.data[q.at:], 4)
	resource_get(w, own_resource(.Alive), q.at, 0, 1, 1)
	return
}

// Once it was sent
card_answers :: proc "contextless" (w: ^Work, q: Question) -> bool {
	if (^u32)(w.data[q.at:])^ & 0xFF_FFFF != q.color {
		w.failed = true
	}
	return !w.failed
}

@(private="file")
g_question: u32

@(private="file")
shader_make :: proc "contextless" (w: ^Work, handle, stage: u32, text: ^Text) {
	TOKENS_MOST :: 8000 // our choice: how much room the other side makes for what it reads, and more than the longest needs
	bytes := text.count + 1 // with a 0 behind it
	words := (bytes + 3) / 4
	if text.full {
		w.failed = true
		return
	}
	work_room(w, words + 6)
	put_word(w, u32(Virgl.Create_Object) | u32(Object.Shader) << 8 | u32(5 + words) << 16)
	for word in ([5]u32{handle, stage, u32(bytes), TOKENS_MOST, 0}) {
		put_word(w, word)
	}
	for i in 0 ..< words {
		word: u32
		for j in 0 ..< 4 {
			if at := i * 4 + j; at < text.count {
				word |= u32(text.bytes[at]) << uint(8 * j)
			}
		}
		put_word(w, word)
	}
}

@(private="file")
sampler_make :: proc "contextless" (w: ^Work, handle, kind: u32) {
	put(w, .Create_Object, .Sampler_State, handle, kind, bits(0), bits(0), bits(16), 0, 0, 0, 0)
}

rasterizer_make :: proc "contextless" (w: ^Work, handle: u32, cull: gpu.Cull, wires: bool, bias: f32) {
	DEPTH_CLIP        :: 1 << 1
	OFFSET_LINE       :: 1 << 18
	OFFSET_TRIANGLE   :: 1 << 20
	FRONT_COUNTERCLOCKWISE :: 1 << 15
	HALF_PIXEL_CENTER :: 1 << 29
	kind := u32(DEPTH_CLIP | FRONT_COUNTERCLOCKWISE | HALF_PIXEL_CENTER)
	switch cull { // PIPE_FACE
	case .Back:  kind |= 2 << 8
	case .Front: kind |= 1 << 8
	case .None:
	}
	// As in lib:draw/gpu: so many times the slope, and as many 4096ths of all depth. The card counts depth in 2^24 steps.
	STEPS :: (1 << 24) / 4096
	units, slope := bias * STEPS, bias
	if wires { // a little nearer than what they are the edges of
		kind |= 1 << 10 | 1 << 12 | OFFSET_LINE
		units, slope = -STEPS, 0
	} else if bias != 0 {
		kind |= OFFSET_TRIANGLE
	}
	put(w, .Create_Object, .Rasterizer, handle, kind, bits(1), 0, 0, bits(1), bits(units), bits(slope), 0)
}

view_make :: proc "contextless" (w: ^Work, handle, resource: u32, format: ipc.Gpu_Format, levels: u32) {
	RED, GREEN, BLUE, ALPHA :: 0, 1 << 3, 2 << 6, 3 << 9
	put(w, .Create_Object, .Sampler_View, handle, resource, u32(format), 0, levels << 8, RED | GREEN | BLUE | ALPHA)
}

surface_make :: proc "contextless" (w: ^Work, handle, resource: u32, format: ipc.Gpu_Format) {
	put(w, .Create_Object, .Surface, handle, resource, u32(format), 0, 0)
}

// Of the framebuffer that is set. `color` is 0x00RRGGBB
clear :: proc "contextless" (w: ^Work, color: u32, depth: f32, colors: bool, depths := true) {
	d := transmute(u64)f64(depth)
	put(w, .Clear, .None, u32(depths) | u32(colors) << 2,
		bits(f32(color >> 16 & 255) / 255), bits(f32(color >> 8 & 255) / 255), bits(f32(color & 255) / 255), 0,
		u32(d), u32(d >> 32), 0)
}

// -- Resources --

resource_make :: proc "contextless" (w: ^Work, resource: u32, width, height, levels: u32, format: ipc.Gpu_Format, binds: ipc.Gpu_Binds) {
	work_command(w, {op = .Create, resource = resource, shape = .Picture, format = format, binds = binds, width = width, height = height, layers = 1, levels = levels})
}

buffer_make :: proc "contextless" (w: ^Work, resource, bytes: u32, bind: ipc.Gpu_Bind) {
	work_command(w, {op = .Create, resource = resource, shape = .Buffer, format = .R8, binds = {bind}, width = bytes, height = 1, layers = 1})
}

// From the place `at` in the data of the card
buffer_put :: proc "contextless" (w: ^Work, resource: u32, at: int, first, bytes: u32) {
	work_command(w, {op = .Put, resource = resource, at = u64(at), x = first, width = bytes, height = 1, depth = 1})
}

// Whole rows of four bytes a pixel
resource_put :: proc "contextless" (w: ^Work, resource: u32, at: int, level, first, width, rows: u32) {
	work_command(w, {op = .Put, resource = resource, at = u64(at), y = first, level = level, width = width, height = rows, depth = 1, pitch = width * 4})
}

resource_get :: proc "contextless" (w: ^Work, resource: u32, at: int, first, width, rows: u32) {
	work_command(w, {op = .Get, resource = resource, at = u64(at), y = first, width = width, height = rows, depth = 1, pitch = width * 4})
}
