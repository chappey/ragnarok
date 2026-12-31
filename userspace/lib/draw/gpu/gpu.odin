#+vet !unused-procedures
/*
3D pictures by way of commands, as a graphics card takes them: buffers, textures, pipelines and targets go by handles,
and a list of commands says what to draw with them. Nobody but a backend knows how. One computes every pixel itself, and is
made for a processor that is emulated. The other has the service with the graphics card do it. All memory is the caller's.
Services 77

  gpu.odin      what programs call: resources, and lists of commands
  math.odin     vectors and matrices, by the names that 3D code has for them
  texture.odin  smaller copies of a texture
  mesh.odin     spheres, boxes and the like
  load.odin     building a model, whatever its file is; obj.odin and gltf.odin read those
  soft.odin     the backend: from the vertices of a draw to triangles on the screen, with clipping
  shade.odin    light
  raster.odin   from triangles to pixels
  card.odin     the other backend
  wire.odin     what that and the service with the card say to each other
*/
// [doc:services/77#77]
package gpu

import "base:intrinsics"
import "lib:dsa"

SIDE_MOST      :: 4096 // our choice, pixels of a target: an edge then fits into 32 bits within one tile. See raster.odin
TEXTURE_MOST   :: 1024 // our choice, texels: a larger picture is made smaller
VERTICES_MOST  :: 65536 // our choice, in one buffer. A model of more has several. See load.odin
BUFFERS_MOST   :: 512 // our choice, as are the next three
TEXTURES_MOST  :: 64
PIPELINES_MOST :: 64
TARGETS_MOST   :: 8

// What is used by handle. 0 is none. One that was released is found out, and draws nothing.
Buffer   :: distinct u32
Texture  :: distinct u32
Pipeline :: distinct u32
Target   :: distinct u32

Error :: enum u8 {
	None,
	No_Memory, // of the caller's
	Too_Many, // of a resource, or of commands
	Bad_Size,
	Bad_Handle,
	Bad_Index, // it points behind the vertices
	Bad_Order, // of commands: a draw outside of a pass, or a pass within another
	Bad_Number, // one that is none, or without end. Only from a card, as are the next two
	Not_Written, // a buffer or texture of which a part was never given
	No_Card, // it is gone, and will not come back: see soften
}

Backend :: enum u8 {
	Software,
	Hardware,
}

Vertex :: struct {
	position: Vec3,
	normal:   Vec3, // of any length but 0
	uv:       Vec2, // (0, 0) is the top left of a texture
	color:    [4]u8, // red, green, blue and how opaque it is. It is multiplied with the material
}
#assert(size_of(Vertex) == 36)

Buffer_Kind :: enum u8 {
	Vertex, // []Vertex
	Index, // []u32, three for each triangle
	Uniform, // one Frame
}

Filter :: enum u8 {
	Nearest,
	Bilinear, // where a texel is larger than a pixel. Elsewhere a smaller copy is taken
}

Wrap :: enum u8 {
	Repeat,
	Clamp,
}

Cull :: enum u8 {
	Back, // what turns its back is left out. The front is where the corners go counterclockwise
	Front,
	None, // both sides are drawn, and lit as they are seen
}

Shading :: enum u8 {
	Blinn_Phong,
	Flat, // one light for each triangle
	Gouraud, // lit at the vertices only
	Metallic_Roughness, // physically based
	Unlit, // the color as it is
	Normals, // to look at them
	Depth, // the same
	Shadow_Pass, // no color at all
}

Pipeline_Info :: struct {
	shading:      Shading,
	cull:         Cull,
	no_depth_test, no_depth_write: bool,
	blend:        bool, // by the alpha of texture, vertex and material: draw what is far first
	wireframe:    bool,
	depth_bias:   f32, // moves it away by that many pixels' worth of its own slope, and a little more: for shadows
}

// The same for all draws of a pass, in a buffer of the kind Uniform
Frame :: struct {
	view_projection: Mat4,
	eye:             Vec3,
	to_sun:          Vec3, // the direction, of length 1
	sun:             Vec3, // its light, as is the next: linear, and not limited to 1
	sky, ground:     Vec3, // light from above and below
	horizon:         Vec3, // light from the side, for what mirrors it
	fog_color:       Vec3, // as it is on the screen
	fog_density:     f32, // half of it is fog at 1 / fog_density. 0: none
	shadows:         Target, // what a pass from the sun has left, of depth only. 0: none
	shadow_matrix:   Mat4, // view_projection of that pass
}

Material :: struct {
	color:      Vec4, // as it is on the screen, and opacity. It is multiplied with the texture
	emission:   Vec3, // the same
	metallic:   f32,
	roughness:  f32, // 0 is a mirror
	specular:   f32, // how much of the highlight there is
	alpha_edge: f32, // with less alpha than this there is nothing. 0: no such edge
}

MATERIAL :: Material{color = 1, roughness = 0.6, specular = 1}

// For one draw
Uniforms :: struct {
	model:    Mat4,
	material: Material,
}

Stats :: struct {
	draws, draws_culled:    int, // the second: nothing of them can be seen
	vertices:               int,
	triangles_in:           int,
	triangles_drawn:        int, // that touch a pixel. What is clipped can become more than one
	triangles_clipped:      int,
	blocks_hidden:          int, // of 8 by 8 pixels, that were behind something as a whole
	pixels_shaded:          int, // that passed the depth test, in passes with color
	clear_us, transform_us: u64, // the second with clipping, and with lighting vertices that small triangles need
	raster_us, shadow_us:   u64, // the first without what the pass for shadows took, which is all in the second
	total_us:               u64,
	fps:                    f32, // submits in a second, by the last two
}

Memory_Mark :: struct {
	used:                                  int,
	buffers, textures, pipelines, targets: int,
}

@(private)
Buffer_Slot :: struct {
	id:        Buffer,
	kind:      Buffer_Kind,
	vertices:  []Vertex,
	indices:   []u32,
	frame:     ^Frame,
	low, high: Vec3, // the box around the vertices
	first:     int, // the lowest index
	last:      int, // and the highest
	tinted:    bool, // a vertex has a color that is not white
	twin:      Twin,
}

@(private)
Pipeline_Slot :: struct {
	id:         Pipeline,
	using info: Pipeline_Info,
}

@(private)
Target_Slot :: struct {
	id:            Target,
	width, height: int,
	color:         []u32, // nil: only depth
	depth:         []i32, // 0 is nearest, DEPTH_FAR farthest
	far:           []i32, // of each block of 8 by 8: nothing in it is farther
	near:          []i32, // the same the other way, and only once a pass without color has ended
	block_columns: int,
	twin:          Twin, // with a card none of the three above is there
}

Context :: struct {
	backend:                                                   Backend,
	arena:                                                     dsa.Arena,
	clock:                                                     proc "contextless" () -> u64,
	epoch:                                                     u32, // goes up with each release, so that old handles are found out
	buffers:                                                   [BUFFERS_MOST]Buffer_Slot,
	textures:                                                  [TEXTURES_MOST]Texture_Slot,
	pipelines:                                                 [PIPELINES_MOST]Pipeline_Slot,
	targets:                                                   [TARGETS_MOST]Target_Slot,
	buffer_count, texture_count, pipeline_count, target_count: int,
	stats:                                                     Stats, // of the last submit
	submitted_us:                                              u64,
	soft:                                                      ^Soft, // only of that backend
	card:                                                      Card, // of the other
}

/*
`memory` is what resources are made in. Without a card, SOFT_BYTES of it go to the backend. `clock` gives microseconds, for
Stats. The context need not be zero before.
*/
open :: proc "contextless" (c: ^Context, memory: []u8, clock: proc "contextless" () -> u64 = nil, link := Link{}) -> Error {
	intrinsics.mem_zero(c, size_of(Context))
	c.arena.memory = memory
	c.clock = clock
	c.epoch = 1
	if link.channel != nil {
		c.backend, c.card.link = .Hardware, link
		return .None
	}
	soft := dsa.arena_push(&c.arena, size_of(Soft), 64)
	if soft == nil {
		return .No_Memory
	}
	c.soft = (^Soft)(raw_data(soft))
	tones_make(c.soft)
	return .None
}

SOFT_BYTES :: size_of(Soft) + 64

/*
After No_Card: goes on without it, with the same handles. This takes soften_bytes of memory, which has to stay. A target
whose depth the caller gives with target_update needs it from now on.
*/
soften :: proc "contextless" (c: ^Context, memory: []u8) -> Error {
	if len(memory) < soften_bytes(c) {
		return .No_Memory
	}
	intrinsics.mem_zero(raw_data(memory), size_of(Soft))
	depths := dsa.Arena{memory = memory[SOFT_BYTES:]}
	c.backend, c.card, c.soft = .Software, {}, (^Soft)(raw_data(memory))
	tones_make(c.soft)
	for &slot in c.targets[:c.target_count] {
		count := target_depth_count(slot.width, slot.height)
		block := dsa.arena_push(&depths, count * size_of(i32), 64)
		depth_give(&slot, ([^]i32)(raw_data(block))[:count], slot.width, slot.height)
		slot.block_columns = (slot.width + BLOCK - 1) / BLOCK
	}
	return .None
}

soften_bytes :: proc "contextless" (c: ^Context) -> int {
	bytes := SOFT_BYTES
	for slot in c.targets[:c.target_count] {
		bytes += target_depth_count(slot.width, slot.height) * size_of(i32) + 64
	}
	return bytes
}

// To give back later all that is made from here on, as when another scene is loaded
mark :: proc "contextless" (c: ^Context) -> Memory_Mark {
	return {c.arena.used, c.buffer_count, c.texture_count, c.pipeline_count, c.target_count}
}

release :: proc "contextless" (c: ^Context, to: Memory_Mark) {
	for &slot in c.buffers[min(to.buffers, c.buffer_count):c.buffer_count] {
		twin_leave(c, &slot.twin)
	}
	for &slot in c.textures[min(to.textures, c.texture_count):c.texture_count] {
		twin_leave(c, &slot.twin)
	}
	for &slot in c.targets[min(to.targets, c.target_count):c.target_count] {
		twin_leave(c, &slot.twin)
	}
	c.arena.used = min(to.used, c.arena.used)
	c.buffer_count = min(to.buffers, c.buffer_count)
	c.texture_count = min(to.textures, c.texture_count)
	c.pipeline_count = min(to.pipelines, c.pipeline_count)
	c.target_count = min(to.targets, c.target_count)
	c.epoch += 1
}

// -- Resources --

buffer_make :: proc {
	vertex_buffer_make,
	index_buffer_make,
	frame_buffer_make,
}

vertex_buffer_make :: proc "contextless" (c: ^Context, vertices: []Vertex) -> (Buffer, Error) {
	if len(vertices) == 0 || len(vertices) > VERTICES_MOST {
		return 0, .Bad_Size
	}
	room := memory_make(c, Vertex, len(vertices))
	if room == nil {
		return 0, .No_Memory
	}
	copy(room, vertices)
	return vertex_buffer_adopt(c, room)
}

// The same without a copy, for vertices that are already where they can stay
vertex_buffer_adopt :: proc "contextless" (c: ^Context, vertices: []Vertex) -> (id: Buffer, error: Error) {
	if len(vertices) == 0 || len(vertices) > VERTICES_MOST {
		return 0, .Bad_Size
	}
	slot: ^Buffer_Slot
	slot, error = buffer_slot_new(c, .Vertex)
	if error == .None {
		slot.vertices = vertices
		vertices_measure(slot)
		id = slot.id
	}
	return
}

index_buffer_make :: proc "contextless" (c: ^Context, indices: []u32) -> (Buffer, Error) {
	if len(indices) == 0 {
		return 0, .Bad_Size
	}
	room := memory_make(c, u32, len(indices))
	if room == nil {
		return 0, .No_Memory
	}
	copy(room, indices)
	return index_buffer_adopt(c, room)
}

index_buffer_adopt :: proc "contextless" (c: ^Context, indices: []u32) -> (id: Buffer, error: Error) {
	if len(indices) == 0 || len(indices) % 3 != 0 {
		return 0, .Bad_Size
	}
	slot: ^Buffer_Slot
	slot, error = buffer_slot_new(c, .Index)
	if error == .None {
		slot.indices = indices
		slot.first = int(max(u32))
		for index in indices {
			slot.first, slot.last = min(slot.first, int(index)), max(slot.last, int(index))
		}
		id = slot.id
	}
	return
}

frame_buffer_make :: proc "contextless" (c: ^Context, frame: ^Frame) -> (id: Buffer, error: Error) {
	room := memory_make(c, Frame, 1)
	if room == nil {
		return 0, .No_Memory
	}
	slot: ^Buffer_Slot
	slot, error = buffer_slot_new(c, .Uniform)
	if error == .None {
		slot.frame = raw_data(room)
		slot.frame^ = frame^
		id = slot.id
	}
	return
}

// Puts other vertices, as many or fewer, or another Frame in a buffer. No list that uses it may be waiting.
buffer_update :: proc {
	vertex_buffer_update,
	frame_buffer_update,
}

vertex_buffer_update :: proc "contextless" (c: ^Context, id: Buffer, vertices: []Vertex) -> Error {
	slot := buffer_find(c, id, .Vertex)
	if slot == nil {
		return .Bad_Handle
	}
	if len(vertices) == 0 || len(vertices) > len(slot.vertices) {
		return .Bad_Size
	}
	copy(slot.vertices, vertices)
	vertices_measure(slot)
	slot.twin.is_old = true
	return .None
}

frame_buffer_update :: proc "contextless" (c: ^Context, id: Buffer, frame: ^Frame) -> Error {
	slot := buffer_find(c, id, .Uniform)
	if slot == nil {
		return .Bad_Handle
	}
	slot.frame^ = frame^
	return .None
}

pipeline_make :: proc "contextless" (c: ^Context, info: Pipeline_Info) -> (Pipeline, Error) {
	if c.pipeline_count == PIPELINES_MOST {
		return 0, .Too_Many
	}
	slot := &c.pipelines[c.pipeline_count]
	c.pipeline_count += 1
	slot^ = {Pipeline(handle_make(c, c.pipeline_count)), info}
	return slot.id, .None
}

// `color` is 0x00RRGGBB from the top left, row by row, and belongs to the caller, who can give others with
// target_update. Without it there is only depth, as for shadows.
target_make :: proc "contextless" (c: ^Context, width, height: int, color: []u32 = nil) -> (id: Target, error: Error) {
	if c.target_count == TARGETS_MOST {
		return 0, .Too_Many
	}
	was := c.arena.used
	slot := &c.targets[c.target_count]
	slot^ = {}
	if error = target_fit(c, slot, width, height, color); error != .None {
		c.arena.used = was
		return
	}
	c.target_count += 1
	slot.id = Target(handle_make(c, c.target_count))
	return slot.id, .None
}

// Another size or other pixels. What was in it is lost. If it is to become larger than it was at first it needs depth,
// which is memory of the caller for target_depth_count numbers and has to stay. With a card it never does.
target_update :: proc "contextless" (c: ^Context, id: Target, width, height: int, color: []u32, depth: []i32 = nil) -> Error {
	slot := target_find(c, id)
	if slot == nil {
		return .Bad_Handle
	}
	if depth != nil {
		if width < 1 || height < 1 || width > SIDE_MOST || height > SIDE_MOST || len(depth) < target_depth_count(width, height) {
			return .Bad_Size
		}
		depth_give(slot, depth, width, height)
	}
	return target_fit(c, slot, width, height, color)
}

@(private)
depth_give :: proc "contextless" (slot: ^Target_Slot, depth: []i32, width, height: int) {
	blocks := (target_depth_count(width, height) - width * height) / 2
	slot.depth, slot.far, slot.near = depth[:width * height], depth[width * height:][:blocks], depth[width * height + blocks:][:blocks]
}

// How many numbers a target of that size needs besides its colors: a depth for each pixel, and two for each block
target_depth_count :: proc "contextless" (width, height: int) -> int {
	return width * height + 2 * ((width + BLOCK - 1) / BLOCK) * ((height + BLOCK - 1) / BLOCK)
}

@(private)
target_fit :: proc "contextless" (c: ^Context, slot: ^Target_Slot, width, height: int, color: []u32) -> Error {
	if width < 1 || height < 1 || width > SIDE_MOST || height > SIDE_MOST || color != nil && len(color) < width * height {
		return .Bad_Size
	}
	if c.backend == .Hardware {
		if slot.width != width || slot.height != height || (slot.color == nil) != (color == nil) {
			twin_leave(c, &slot.twin)
		}
		slot.width, slot.height, slot.color = width, height, color
		return .None
	}
	columns, rows := (width + BLOCK - 1) / BLOCK, (height + BLOCK - 1) / BLOCK
	if slot.depth == nil {
		slot.depth = memory_make(c, i32, width * height)
		slot.far = memory_make(c, i32, columns * rows)
		slot.near = memory_make(c, i32, columns * rows)
		if slot.depth == nil || slot.far == nil || slot.near == nil {
			return .No_Memory
		}
	} else if width * height > len(slot.depth) || columns * rows > len(slot.far) {
		return .Bad_Size
	}
	slot.width, slot.height, slot.block_columns, slot.color = width, height, columns, color
	return .None
}

// The depth of a pixel after a pass, from 0 to 1. For tests, and for asking what is under the pointer. A card keeps it to itself
target_depth :: proc "contextless" (c: ^Context, id: Target, x, y: int) -> (depth: f32, ok: bool) {
	slot := target_find(c, id)
	if slot == nil || slot.depth == nil || x < 0 || y < 0 || x >= slot.width || y >= slot.height {
		return
	}
	return f32(slot.depth[y * slot.width + x]) / DEPTH_FAR, true
}

@(private)
memory_make :: proc "contextless" (c: ^Context, $T: typeid, count: int) -> []T {
	block := dsa.arena_push(&c.arena, count * size_of(T), 64)
	return ([^]T)(raw_data(block))[:count] if block != nil else nil
}

@(private)
handle_make :: proc "contextless" (c: ^Context, number: int) -> u32 {
	return c.epoch << 16 | u32(number)
}

@(private)
buffer_slot_new :: proc "contextless" (c: ^Context, kind: Buffer_Kind) -> (slot: ^Buffer_Slot, error: Error) {
	if c.buffer_count == BUFFERS_MOST {
		return nil, .Too_Many
	}
	slot = &c.buffers[c.buffer_count]
	c.buffer_count += 1
	slot^ = {id = Buffer(handle_make(c, c.buffer_count)), kind = kind}
	return
}

@(private)
buffer_find :: proc "contextless" (c: ^Context, id: Buffer, kind: Buffer_Kind) -> ^Buffer_Slot {
	number := int(id & 0xFFFF)
	if number < 1 || number > c.buffer_count || c.buffers[number - 1].id != id || c.buffers[number - 1].kind != kind {
		return nil
	}
	return &c.buffers[number - 1]
}

@(private)
texture_find :: proc "contextless" (c: ^Context, id: Texture) -> ^Texture_Slot {
	number := int(id & 0xFFFF)
	return &c.textures[number - 1] if number >= 1 && number <= c.texture_count && c.textures[number - 1].id == id else nil
}

@(private)
pipeline_find :: proc "contextless" (c: ^Context, id: Pipeline) -> ^Pipeline_Slot {
	number := int(id & 0xFFFF)
	return &c.pipelines[number - 1] if number >= 1 && number <= c.pipeline_count && c.pipelines[number - 1].id == id else nil
}

@(private)
target_find :: proc "contextless" (c: ^Context, id: Target) -> ^Target_Slot {
	number := int(id & 0xFFFF)
	return &c.targets[number - 1] if number >= 1 && number <= c.target_count && c.targets[number - 1].id == id else nil
}

@(private)
vertices_measure :: proc "contextless" (slot: ^Buffer_Slot) {
	slot.low, slot.high = max(f32), min(f32)
	slot.tinted = false
	for &v in slot.vertices {
		if !is_sane(v.position) {
			v.position = 0
		}
		for x, i in v.position {
			slot.low[i], slot.high[i] = min(slot.low[i], x), max(slot.high[i], x)
		}
		slot.tinted |= transmute(u32)v.color != max(u32)
	}
}

// -- Lists of commands --

@(private)
Begin_Pass :: struct {
	target:      Target,
	clear_color: u32,
	clear_depth: f32,
	clear_rows:  []u32,
	keeps:       bool,
}

@(private)
Draw :: struct {
	vertices, indices: Buffer,
	first, count:      int,
}

@(private)
Set_Frame :: distinct Buffer

@(private)
End_Pass :: struct {}

Cmd :: union {
	Begin_Pass,
	End_Pass,
	Pipeline,
	Set_Frame,
	Uniforms,
	Texture,
	Draw,
}

// Nothing is drawn before `submit`. The memory is the caller's: `cmds.items = memory[:]`, and `begin` for each picture.
Cmd_List :: struct {
	items: []Cmd,
	count: int,
	full:  bool, // there was no room for one: nothing of the list is drawn
}

begin :: proc "contextless" (l: ^Cmd_List) {
	l.count, l.full = 0, false
}

/*
All draws up to end_pass go to this target. `clear_rows` can have a color for each row, for a sky, and has to stay until
submit. With `keeps` nothing is cleared.
*/
begin_pass :: proc "contextless" (l: ^Cmd_List, target: Target, clear_color: u32 = 0, clear_depth: f32 = 1, clear_rows: []u32 = nil, keeps := false) {
	cmd_add(l, Begin_Pass{target, clear_color, clear_depth, clear_rows, keeps})
}

end_pass :: proc "contextless" (l: ^Cmd_List) {
	cmd_add(l, End_Pass{})
}

// What is set stays until something else is, also in the next pass.
set_pipeline :: proc "contextless" (l: ^Cmd_List, pipeline: Pipeline) {
	cmd_add(l, pipeline)
}

set_uniforms :: proc {
	set_frame,
	set_draw,
}

set_frame :: proc "contextless" (l: ^Cmd_List, frame: Buffer) {
	cmd_add(l, Set_Frame(frame))
}

// They are copied into the list.
set_draw :: proc "contextless" (l: ^Cmd_List, uniforms: Uniforms) {
	cmd_add(l, uniforms)
}

// 0: none
set_texture :: proc "contextless" (l: ^Cmd_List, texture: Texture) {
	cmd_add(l, texture)
}

// `count` indices from `first` on. Without a count it is all that there are.
draw_indexed :: proc "contextless" (l: ^Cmd_List, vertices, indices: Buffer, first := 0, count := -1) {
	cmd_add(l, Draw{vertices, indices, first, count})
}

@(private)
cmd_add :: proc "contextless" (l: ^Cmd_List, cmd: Cmd) {
	if l.count == len(l.items) {
		l.full = true
		return
	}
	l.items[l.count] = cmd
	l.count += 1
}

// Draws it all, and returns when it is done. What is wrong with one command stops the rest.
submit :: proc "contextless" (c: ^Context, l: ^Cmd_List) -> Error {
	if l.full {
		return .Too_Many
	}
	began := clock_read(c)
	c.stats = {}
	if c.submitted_us != 0 && began > c.submitted_us {
		c.stats.fps = 1e6 / f32(began - c.submitted_us)
	}
	c.submitted_us = began
	error: Error
	switch c.backend {
	case .Software: error = soft_submit(c, l.items[:l.count])
	case .Hardware: error = card_submit(c, l.items[:l.count])
	}
	c.stats.total_us = clock_read(c) - began
	return error
}

@(private)
clock_read :: proc "contextless" (c: ^Context) -> u64 {
	return c.clock() if c.clock != nil else 0
}
