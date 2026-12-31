package gpu_service

import "base:intrinsics"
import "lib:draw/gpu"
import "lib:ipc"
import "lib:math"

/*
Programs, what each has on the card, and what each may have done with it. An order is copied before it is looked at, as its
program can still write there. A number that a program gives leads to a row, and that has to be its own and as old as the
number says. Nothing of the card is read or drawn from before all of it was written or cleared, as it can hold what was there
before, of anybody. [doc:services/96-gpu#96], [doc:security#3] (3.40)
*/

CLIENTS_MOST      :: 7 // our choice, as are the next two: together they get less than the kernel gives us
CLIENT_BYTES_MOST :: 128 << 20
CLIENT_ROWS_MOST  :: 700
THINGS_MOST       :: ipc.GPU_RESOURCES_MOST - OWN_MOST
LEVELS_MOST       :: 13 // of a texture, with the first
OWN_BYTES         :: 1 << 20 // more than what is made in setup.odin
ANSWER_BYTES      :: 64 // next to a picture that comes back, for card_ask
LOSSES_MOST       :: 3 // our choice
#assert(CLIENTS_MOST * CLIENT_BYTES_MOST + OWN_BYTES <= 1 << 30 && 1 << (LEVELS_MOST - 1) >= gpu.SIDE_MOST)
#assert(CLIENT_ROWS_MOST > gpu.BUFFERS_MOST + gpu.TEXTURES_MOST + 2 * gpu.TARGETS_MOST)

Client :: struct {
	channel: ^gpu.Channel, // nil: a free row
	id:      u32, // of the connection
	losses:  int, // how often the card was lost in its turn
	data:    int, // bytes of it that can be used
	rows:    int, // of `g_things`
	bytes:   u64, // of the card
}

Thing_Kind :: enum u8 {
	None, // a free row
	Vertices,
	Indices,
	Texture,
	Target, // its colors, or its depth if it has none
	Depth_Of_Target, // no program knows the number of such a row
}

Thing :: struct {
	kind:          Thing_Kind,
	owner:         u8, // a row of `g_clients`
	nearest:       bool, // Texture, as is the next
	clamps:        bool,
	depth_only:    bool, // Target
	generation:    u16, // another one each time that the row is used
	width, height: u32, // a buffer is 1 high, and as many bytes wide
	levels:        u32,
	depth:         u32, // Target: the row of its depth, which is its own if it has nothing else
	ready:         [LEVELS_MOST]u32, // bytes of a buffer, or rows of each level, from the first one on, that were written
	highest:       u32, // Indices: no vertex behind this one is asked for
	bytes:         u64,
}

Pass :: struct {
	target:    u32, // plus 1; 0: none is open
	colors:    bool,
	constants: [Constant][4]f32, // those of the frame. A draw adds its own
	clip:      math.Matrix4,
	sun_view:  u32,
	state:     State, // what the card is set to, so that it is not told again
}

State :: struct {
	blend, depth, rasterizer:         u32,
	vertex_shader, fragment_shader:   u32,
	elements, view, sampler:          u32,
	vertices, indices:                u32,
}

g_clients: [CLIENTS_MOST]Client
g_things: [THINGS_MOST]Thing
g_work: Work
g_pass: Pass
g_epoch: u32
g_indices_left: int // that a program can still draw in its turn
g_biased: struct { // what the rasterizer Biased is
	bias: f32,
	cull: gpu.Cull,
	made: bool,
}

// -- Rows --

thing_resource :: proc "contextless" (row: u32) -> u32 {
	return ipc.GPU_RESOURCE_FIRST + OWN_MOST + row
}

thing_handle :: proc "contextless" (row, part: u32) -> u32 {
	return u32(Handle.Thing) + row * 4 + part
}

// The number of a row for its program
thing_id :: proc "contextless" (row: u32) -> u32 {
	return u32(g_things[row].generation) << 16 | (row + 1)
}

thing_find :: proc "contextless" (client: int, id: u32) -> (row: u32, t: ^Thing) {
	row = id & 0xFFFF - 1
	if row >= THINGS_MOST {
		return 0, nil
	}
	t = &g_things[row]
	if t.kind == .None || t.kind == .Depth_Of_Target || int(t.owner) != client || t.generation != u16(id >> 16) {
		return 0, nil
	}
	return
}

// Takes a row and makes its resource, if both the program and the card have room.
thing_make :: proc "contextless" (client: int, kind: Thing_Kind, c: ipc.Gpu_Command) -> (row: u32, error: gpu.Error) {
	c, who := c, &g_clients[client]
	c.op = .Create
	made, ok := ipc.gpu_make_check(&c)
	if !ok {
		return 0, .Bad_Size
	}
	if who.rows == CLIENT_ROWS_MOST {
		return 0, .Too_Many
	}
	if who.bytes + made.bytes > CLIENT_BYTES_MOST {
		return 0, .No_Memory
	}
	for &t, i in g_things {
		if t.kind != .None {
			continue
		}
		t = {kind = kind, owner = u8(client), generation = t.generation + 1, width = c.width, height = c.height, levels = c.levels, bytes = made.bytes}
		who.rows += 1
		who.bytes += made.bytes
		c.resource = thing_resource(u32(i))
		work_command(&g_work, c)
		return u32(i), .None
	}
	return 0, .Too_Many
}

thing_release :: proc "contextless" (row: u32) {
	t := &g_things[row]
	w, who := &g_work, &g_clients[t.owner]
	depth, kind, only := t.depth, t.kind, t.depth_only
	who.rows -= 1
	who.bytes -= t.bytes
	t^ = {generation = t.generation}
	work_room(w, 16)
	#partial switch kind {
	case .Texture:
		put(w, .Destroy_Object, .Sampler_View, thing_handle(row, VIEW))
	case .Target:
		if only {
			depth_forget(w, row)
		} else {
			put(w, .Destroy_Object, .Surface, thing_handle(row, COLOR))
		}
	case .Depth_Of_Target:
		depth_forget(w, row)
	}
	work_command(w, {op = .Release, resource = thing_resource(row)})
	if kind == .Target && !only {
		thing_release(depth)
	}
}

@(private="file")
depth_forget :: proc "contextless" (w: ^Work, row: u32) {
	put(w, .Destroy_Object, .Sampler_View, thing_handle(row, VIEW))
	put(w, .Destroy_Object, .Surface, thing_handle(row, DEPTH))
}

// When a program has gone. What it had on the card goes at once.
client_forget :: proc "contextless" (client: int) {
	for t, i in g_things {
		if t.kind != .None && t.kind != .Depth_Of_Target && int(t.owner) == client {
			thing_release(u32(i))
		}
	}
	work_send(&g_work)
	g_clients[client] = {}
}

// After a Reset nothing is there any more. Generations go on, so that no old number leads anywhere.
things_forget :: proc "contextless" () {
	for &t in g_things {
		t = {generation = t.generation}
	}
	for &c in g_clients {
		c.rows, c.bytes = 0, 0
	}
}

// -- Orders --

// Does what a program has listed, up to the first order that is wrong.
orders_do :: proc "contextless" (client: int) -> (error: gpu.Error, done: u32) {
	channel := g_clients[client].channel
	count := intrinsics.volatile_load(&channel.count)
	if count > gpu.ORDERS_MOST {
		return .Too_Many, 0
	}
	g_pass = {}
	g_indices_left = gpu.INDICES_TURN_MOST
	for done < count {
		o := intrinsics.volatile_load(&channel.orders[done]) // our copy
		if error = order_do(client, &o); error != .None {
			break
		}
		#partial switch o.op {
		case .Make_Buffer, .Make_Texture, .Make_Target:
			intrinsics.volatile_store(&channel.orders[done].id, o.id)
		}
		done += 1
	}
	if error == .None && g_pass.target != 0 {
		error = .Bad_Order
	}
	if !work_send(&g_work) {
		error = .No_Card
	}
	return
}

@(private="file")
order_do :: proc "contextless" (client: int, o: ^gpu.Order) -> gpu.Error {
	if g_pass.target != 0 && o.op != .Draw && o.op != .End || g_pass.target == 0 && (o.op == .Draw || o.op == .End) {
		return .Bad_Order
	}
	switch o.op {
	case .None:         return .None
	case .Make_Buffer:  return order_make_buffer(client, o)
	case .Make_Texture: return order_make_texture(client, o)
	case .Make_Target:  return order_make_target(client, o)
	case .Release:
		row, t := thing_find(client, o.id)
		if t == nil {
			return .Bad_Handle
		}
		thing_release(row)
		return .None
	case .Write: return order_write(client, o)
	case .Read:  return order_read(client, o)
	case .Begin: return order_begin(client, o)
	case .Draw:  return order_draw(client, o)
	case .End:
		g_pass.target = 0
		return .None
	}
	return .Bad_Order
}

@(private="file")
order_make_buffer :: proc "contextless" (client: int, o: ^gpu.Order) -> gpu.Error {
	kind: Thing_Kind
	each: u32
	bind: ipc.Gpu_Bind
	switch o.kind {
	case u32(gpu.Buffer_Kind.Vertex): kind, each, bind = .Vertices, size_of(gpu.Vertex), .Vertices
	case u32(gpu.Buffer_Kind.Index):  kind, each, bind = .Indices, size_of(u32), .Indices
	case:                             return .Bad_Size
	}
	if o.count == 0 || o.count > ipc.GPU_BUFFER_BYTES_MOST / each || kind == .Vertices && o.count > gpu.VERTICES_MOST {
		return .Bad_Size
	}
	row := thing_make(client, kind, {shape = .Buffer, format = .R8, binds = {bind}, width = o.count * each, height = 1, layers = 1}) or_return
	o.id = thing_id(row)
	return .None
}

@(private="file")
order_make_texture :: proc "contextless" (client: int, o: ^gpu.Order) -> gpu.Error {
	if o.width > gpu.SIDE_MOST || o.height > gpu.SIDE_MOST || o.levels >= LEVELS_MOST {
		return .Bad_Size
	}
	row := thing_make(client, .Texture, {shape = .Picture, format = .Bgra8, binds = {.Texture}, width = o.width, height = o.height, layers = 1, levels = o.levels}) or_return
	t := &g_things[row]
	t.nearest, t.clamps = .Nearest in o.flags, .Clamp in o.flags
	work_room(&g_work, 16)
	view_make(&g_work, thing_handle(row, VIEW), thing_resource(row), .Bgra8, o.levels)
	o.id = thing_id(row)
	return .None
}

@(private="file")
order_make_target :: proc "contextless" (client: int, o: ^gpu.Order) -> gpu.Error {
	if o.width > gpu.SIDE_MOST || o.height > gpu.SIDE_MOST {
		return .Bad_Size
	}
	w := &g_work
	only := .Depth_Only in o.flags
	deep := ipc.Gpu_Command{shape = .Picture, format = .Depth24, binds = {.Depth, .Texture}, width = o.width, height = o.height, layers = 1}
	row := thing_make(client, .Target if only else .Depth_Of_Target, deep) or_return
	depth := row
	work_room(w, 32)
	view_make(w, thing_handle(depth, VIEW), thing_resource(depth), .Depth24, 0)
	surface_make(w, thing_handle(depth, DEPTH), thing_resource(depth), .Depth24)
	if !only {
		flat := deep
		flat.format, flat.binds = .Bgra8, {.Target, .Texture}
		error: gpu.Error
		if row, error = thing_make(client, .Target, flat); error != .None {
			thing_release(depth)
			return error
		}
		work_room(w, 16)
		surface_make(w, thing_handle(row, COLOR), thing_resource(row), .Bgra8)
	}
	t := &g_things[row]
	t.depth, t.depth_only = depth, only
	// Nobody ever sees what was there before.
	work_room(w, 32)
	framebuffer_set(w, row)
	clear(w, 0, 1, colors = !only)
	o.id = thing_id(row)
	return .None
}

// Where `bytes` from `at` on are in what a program shares, if all of them are
@(private="file")
data_find :: proc "contextless" (client: int, at: u32, bytes: u64) -> ([^]u8, bool) {
	c := &g_clients[client]
	if at % 4 != 0 || bytes > u64(c.data) || u64(at) > u64(c.data) - bytes {
		return nil, false
	}
	return gpu.channel_data(c.channel)[at:], true
}

@(private="file")
order_write :: proc "contextless" (client: int, o: ^gpu.Order) -> gpu.Error {
	row, t := thing_find(client, o.id)
	if t == nil {
		return .Bad_Handle
	}
	from, ok := data_find(client, o.at, u64(o.count))
	if !ok || o.count == 0 || o.count % 4 != 0 {
		return .Bad_Size
	}
	w := &g_work
	if t.kind == .Vertices || t.kind == .Indices {
		// Bytes are written in their order, so that nothing between them is left out.
		if o.first % 4 != 0 || o.first > t.ready[0] || o.count > t.width - o.first {
			return .Bad_Size
		}
		at := work_stage(w, int(o.count)) or_else -1
		if at < 0 {
			return .Bad_Size
		}
		intrinsics.mem_copy_non_overlapping(w.data[at:], from, int(o.count))
		if t.kind == .Indices {
			for index in ([^]u32)(w.data[at:])[:o.count / 4] { // our copy, not theirs
				t.highest = max(t.highest, index)
			}
		}
		buffer_put(w, thing_resource(row), at, o.first, o.count)
		t.ready[0] = max(t.ready[0], o.first + o.count)
		return .None
	}
	if o.level > t.levels || t.kind == .Target && t.depth_only {
		return .Bad_Size
	}
	width, height := max(t.width >> o.level, 1), max(t.height >> o.level, 1)
	rows := o.count / (width * 4)
	if rows * width * 4 != o.count || o.first > height || rows > height - o.first || t.kind == .Texture && o.first > t.ready[o.level] {
		return .Bad_Size
	}
	at := work_stage(w, int(o.count)) or_else -1
	if at < 0 {
		return .Bad_Size
	}
	intrinsics.mem_copy_non_overlapping(w.data[at:], from, int(o.count))
	resource_put(w, thing_resource(row), at, o.level, o.first, width, rows)
	t.ready[o.level] = max(t.ready[o.level], o.first + rows)
	return .None
}

@(private="file")
order_read :: proc "contextless" (client: int, o: ^gpu.Order) -> gpu.Error {
	row, t := thing_find(client, o.id)
	if t == nil || t.kind != .Target || t.depth_only {
		return .Bad_Handle
	}
	if o.count == 0 || o.first > t.height || o.count > t.height - o.first {
		return .Bad_Size
	}
	bytes := u64(o.count) * u64(t.width) * 4
	to, ok := data_find(client, o.at, bytes)
	if !ok {
		return .Bad_Size
	}
	w := &g_work
	at := work_stage(w, int(bytes) + ANSWER_BYTES) or_else -1
	if at < 0 {
		return .Bad_Size
	}
	question := card_ask(w, at + int(bytes))
	resource_get(w, thing_resource(row), at, o.first, t.width, o.count)
	intrinsics.mem_zero(w.data[at:], int(bytes)) // of whoever that was, should the card bring nothing
	if !work_send(w) || !card_answers(w, question) {
		return .No_Card
	}
	intrinsics.mem_copy_non_overlapping(to, w.data[at:], int(bytes))
	return .None
}

@(private="file")
framebuffer_set :: proc "contextless" (w: ^Work, row: u32) {
	t := &g_things[row]
	if t.depth_only {
		put(w, .Set_Framebuffer, .None, 0, thing_handle(row, DEPTH))
	} else {
		put(w, .Set_Framebuffer, .None, 1, thing_handle(t.depth, DEPTH), thing_handle(row, COLOR))
	}
}

// Whether all of them are numbers. What is none could end in anything on the way to the card.
are_numbers :: proc "contextless" (values: []f32) -> bool {
	for x in values {
		if transmute(u32)x & 0x7F80_0000 == 0x7F80_0000 {
			return false
		}
	}
	return true
}

@(private="file")
FRAME_NUMBERS :: offset_of(gpu.Frame, shadows) / size_of(f32) // up to there it has nothing else
#assert(FRAME_NUMBERS == 16 + 7 * 3 + 1 && offset_of(gpu.Uniforms, material) == size_of(math.Matrix4))

@(private="file")
order_begin :: proc "contextless" (client: int, o: ^gpu.Order) -> gpu.Error {
	row, t := thing_find(client, o.id)
	if t == nil || t.kind != .Target {
		return .Bad_Handle
	}
	from, ok := data_find(client, o.at, size_of(gpu.Frame))
	if !ok {
		return .Bad_Size
	}
	f: gpu.Frame // our copy
	intrinsics.mem_copy_non_overlapping(&f, from, size_of(f))
	depth := o.clear_depth
	if !are_numbers(([^]f32)(&f)[:FRAME_NUMBERS]) || !are_numbers(([^]f32)(&f.shadow_matrix)[:16]) || !are_numbers({depth}) {
		return .Bad_Number
	}
	w, p := &g_work, &g_pass
	sun_view, sun_width := own_handle(.Far, VIEW), u32(0)
	if o.shadows != 0 {
		sun_row, sun := thing_find(client, o.shadows)
		if sun == nil || sun.kind != .Target || !sun.depth_only {
			return .Bad_Handle
		}
		if sun_row != row { // what is drawn into cannot be looked at
			sun_view, sun_width = thing_handle(sun_row, VIEW), sun.width
		}
	}

	rows_at := 0
	if .Rows in o.flags && .Keeps not_in o.flags && !t.depth_only {
		colors, there := data_find(client, o.rows, u64(t.height) * 4)
		at := work_stage(w, int(t.height) * 4) or_else -1
		if !there || at < 0 {
			return .Bad_Size
		}
		intrinsics.mem_copy_non_overlapping(w.data[at:], colors, int(t.height) * 4)
		rows_at = at + 1
		resource_put(w, own_resource(.Rows), at, 0, 0, 1, t.height)
	}
	work_room(w, 128)
	framebuffer_set(w, row)
	width, height := f32(t.width) / 2, f32(t.height) / 2
	put(w, .Set_Viewport, .None, 0, bits(width), bits(-height), bits(0.5), bits(width), bits(height), bits(0.5)) // the first row is at the top
	if .Keeps not_in o.flags {
		clear(w, o.clear_color, clamp(depth, 0, 1), colors = !t.depth_only)
	}
	if rows_at != 0 {
		rows_draw(w, t.height)
	}
	p^ = {target = row + 1, colors = !t.depth_only, clip = f.view_projection, sun_view = sun_view}
	frame_constants(&p.constants, &f, sun_width)
	return .None
}

// The first rows of `Rows`, one for each row of the target
@(private="file")
rows_draw :: proc "contextless" (w: ^Work, height: u32) {
	put(w, .Bind_Object, .Blend, u32(Handle.Blend))
	put(w, .Bind_Object, .Depth, u32(Handle.Depth))
	put(w, .Bind_Object, .Rasterizer, u32(Handle.Rasterizer) + u32(gpu.Cull.None))
	put(w, .Bind_Object, .Vertex_Elements, u32(Handle.Vertices))
	put(w, .Bind_Shader, .None, u32(Handle.Vertex_Shader) + u32(Vertex_Shader.Rows), VERTEX_STAGE)
	put(w, .Bind_Shader, .None, u32(Handle.Fragment_Shader) + u32(Fragment_Shader.Rows), FRAGMENT_STAGE)
	put(w, .Set_Constants, .None, VERTEX_STAGE, 0, bits(1), bits(f32(height) / ROWS_MOST), 0, 0)
	put(w, .Set_Sampler_Views, .None, FRAGMENT_STAGE, 0, own_handle(.Rows, VIEW))
	put(w, .Bind_Sampler_States, .None, FRAGMENT_STAGE, 0, u32(Handle.Sampler_Rows))
	put(w, .Set_Vertex_Buffers, .None, size_of(gpu.Vertex), 0, own_resource(.Whole))
	triangles_draw(w, 0, 3, indexed = false, last = 2)
}

@(private="file")
triangles_draw :: proc "contextless" (w: ^Work, first, count: u32, indexed: bool, last: u32) {
	TRIANGLES :: 4
	put(w, .Draw, .None, first, count, TRIANGLES, u32(indexed), 1, 0, 0, 0, 0, 0, last, 0)
}

// What is the same for all draws of a pass
frame_constants :: proc "contextless" (to: ^[Constant][4]f32, f: ^gpu.Frame, sun_width: u32) {
	to[.Eye] = {f.eye.x, f.eye.y, f.eye.z, max(f.fog_density, 0) * max(f.fog_density, 0)}
	to[.To_Sun] = {f.to_sun.x, f.to_sun.y, f.to_sun.z, 1 if sun_width != 0 else 0}
	to[.Sun].xyz = f.sun
	to[.Sky].xyz = f.sky
	to[.Ground].xyz = f.ground
	to[.Horizon].xyz = f.horizon
	to[.Fog].xyz = f.fog_color
	if sun_width == 0 {
		return
	}
	// From -1 to 1 there to 0 to 1, with the first row at the top
	m := f.shadow_matrix
	for i in 0 ..< 4 {
		one := f32(1) if i == 3 else 0
		to[.Sun_0][i] = (m[0, i] + one) / 2
		to[.Sun_1][i] = (one - m[1, i]) / 2
		to[.Sun_2][i] = (m[2, i] + one) / 2
	}
	along := gpu.Vec3{m[0, 0], m[0, 1], m[0, 2]}
	to[.Normal_0].w = 1.5 * 2 / (f32(sun_width) * math.sqrt(max(math.dot(along, along), 1e-12))) // as in soft.odin
}

// What each draw has of its own
draw_constants :: proc "contextless" (to: ^[Constant][4]f32, clip: math.Matrix4, u: ^gpu.Uniforms, two_sided: bool) {
	all, turned := clip * u.model, gpu.normal_matrix(u.model)
	lift := to[.Normal_0].w
	for i in 0 ..< 4 {
		to[.Clip_0][i], to[.Clip_1][i], to[.Clip_2][i], to[.Clip_3][i] = all[0, i], all[1, i], all[2, i], all[3, i]
		to[.World_0][i], to[.World_1][i], to[.World_2][i] = u.model[0, i], u.model[1, i], u.model[2, i]
	}
	for i in 0 ..< 3 {
		to[.Normal_0][i], to[.Normal_1][i], to[.Normal_2][i] = turned[0, i], turned[1, i], turned[2, i]
	}
	to[.Normal_0].w = lift
	m := &u.material
	rough, metal := clamp(m.roughness, 0.05, 1), clamp(m.metallic, 0, 1) // all of this as in shade.odin
	a := rough * rough
	doublings := uint(clamp(int(8 - 7 * rough), 1, 8))
	REFLECTS :: 0.04
	to[.Base] = {m.color.x, m.color.y, m.color.z, clamp(m.color.w, 0, 1)}
	to[.Emission] = {m.emission.x, m.emission.y, m.emission.z, clamp(m.alpha_edge, 0, 1)}
	to[.Surface] = {metal, rough, m.specular, a * a}
	to[.Shine] = {1.5 + 6 * (1 - rough), 0.15 + 0.85 * (1 - rough) * (1 - rough), max(1 - rough, REFLECTS) - REFLECTS, m.specular * (1 - metal)}
	to[.More] = {0, f32(int(1) << doublings), -1 if two_sided else 1, 0.08 * metal}
}

@(private="file")
order_draw :: proc "contextless" (client: int, o: ^gpu.Order) -> gpu.Error {
	vertices_row, vertices := thing_find(client, o.vertices)
	indices_row, indices := thing_find(client, o.indices)
	if vertices == nil || indices == nil || vertices.kind != .Vertices || indices.kind != .Indices {
		return .Bad_Handle
	}
	if vertices.ready[0] != vertices.width || indices.ready[0] != indices.width {
		return .Not_Written
	}
	if indices.highest >= vertices.width / size_of(gpu.Vertex) {
		return .Bad_Index
	}
	all := indices.width / size_of(u32)
	if o.first > all || o.count > all - o.first || o.count % 3 != 0 || o.shading >= len(gpu.Shading) {
		return .Bad_Size
	}
	if int(o.count) > g_indices_left {
		return .Too_Many
	}
	g_indices_left -= int(o.count)
	if !are_numbers(([^]f32)(&o.model)[:size_of(gpu.Uniforms) / size_of(f32)]) || !are_numbers({o.depth_bias}) {
		return .Bad_Number
	}
	view, sampler := own_handle(.White, VIEW), u32(Handle.Sampler)
	if o.texture != 0 {
		row, t := thing_find(client, o.texture)
		if t == nil || t.kind != .Texture {
			return .Bad_Handle
		}
		for level in 0 ..= t.levels {
			if t.ready[level] != max(t.height >> level, 1) {
				return .Not_Written
			}
		}
		view, sampler = thing_handle(row, VIEW), u32(Handle.Sampler) + u32(t.nearest) + 2 * u32(t.clamps)
	}
	if o.count == 0 {
		return .None
	}

	w, p := &g_work, &g_pass
	cull := gpu.Cull.Back if .Cull_Back in o.flags else gpu.Cull.Front if .Cull_Front in o.flags else gpu.Cull.None
	shading := gpu.Shading(o.shading)
	colors := p.colors && shading != .Shadow_Pass
	if !colors {
		shading = .Shadow_Pass
	}
	work_room(w, 2 * CONSTANT_WORDS + 128)
	state := State {
		blend           = u32(Handle.Blend) + (2 if !colors else 1 if .Blend in o.flags else 0),
		depth           = u32(Handle.Depth) + (0 if .No_Depth_Test in o.flags else 1) + (0 if .No_Depth_Write in o.flags else 2),
		vertex_shader   = u32(Handle.Vertex_Shader) + u32(vertex_of(shading)),
		fragment_shader = u32(Handle.Fragment_Shader) + u32(fragment_of(shading)),
		elements        = u32(Handle.Vertices) if colors else u32(Handle.Place),
		view            = view,
		sampler         = sampler,
		vertices        = thing_resource(vertices_row),
		indices         = thing_resource(indices_row),
	}
	bias := clamp(o.depth_bias, -64, 64) // our choice
	if wires := .Wireframe in o.flags && colors; wires || bias == 0 {
		state.rasterizer = u32(Handle.Rasterizer) + u32(cull) + (3 if wires else 0)
	} else {
		state.rasterizer = u32(Handle.Biased)
		if !g_biased.made || g_biased.bias != bias || g_biased.cull != cull {
			if g_biased.made {
				put(w, .Destroy_Object, .Rasterizer, u32(Handle.Biased))
			}
			rasterizer_make(w, u32(Handle.Biased), cull, false, bias)
			g_biased = {bias, cull, true}
			p.state.rasterizer = 0
		}
	}
	state_set(w, p, &state)
	draw_constants(&p.constants, p.clip, &o.uniforms, two_sided = cull == .None)
	constants_set(w, VERTEX_STAGE, &p.constants)
	if colors {
		constants_set(w, FRAGMENT_STAGE, &p.constants)
	}
	triangles_draw(w, o.first, o.count, indexed = true, last = indices.highest)
	return .None
}

@(private="file")
state_set :: proc "contextless" (w: ^Work, p: ^Pass, to: ^State) {
	now := &p.state
	if now.blend != to.blend {
		put(w, .Bind_Object, .Blend, to.blend)
	}
	if now.depth != to.depth {
		put(w, .Bind_Object, .Depth, to.depth)
	}
	if now.rasterizer != to.rasterizer {
		put(w, .Bind_Object, .Rasterizer, to.rasterizer)
	}
	if now.elements != to.elements {
		put(w, .Bind_Object, .Vertex_Elements, to.elements)
	}
	if now.vertex_shader != to.vertex_shader {
		put(w, .Bind_Shader, .None, to.vertex_shader, VERTEX_STAGE)
	}
	if now.fragment_shader != to.fragment_shader {
		put(w, .Bind_Shader, .None, to.fragment_shader, FRAGMENT_STAGE)
	}
	if now.view != to.view { // both at once, as one that is not named here is taken away
		put(w, .Set_Sampler_Views, .None, FRAGMENT_STAGE, 0, to.view, p.sun_view)
	}
	if now.sampler != to.sampler {
		put(w, .Bind_Sampler_States, .None, FRAGMENT_STAGE, 0, to.sampler, u32(Handle.Sampler_Sun))
	}
	if now.vertices != to.vertices {
		put(w, .Set_Vertex_Buffers, .None, size_of(gpu.Vertex), 0, to.vertices)
	}
	if now.indices != to.indices {
		put(w, .Set_Index_Buffer, .None, to.indices, size_of(u32), 0)
	}
	now^ = to^
}

@(private="file")
constants_set :: proc "contextless" (w: ^Work, stage: u32, from: ^[Constant][4]f32) {
	put_word(w, u32(Virgl.Set_Constants) | u32(2 + CONSTANT_WORDS) << 16)
	put_word(w, stage)
	put_word(w, 0)
	for four in from {
		for x in four {
			put_word(w, bits(x))
		}
	}
}
