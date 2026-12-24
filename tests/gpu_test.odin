package tests

import "core:testing"
import "lib:gpu"
import "lib:math"

/*
lib:gpu draws into memory, so all of it can be looked at here: which pixels a triangle has, what is in front, and what
is cut off. How models are read is in gpu_model_test.odin.
*/

@(private="file")
SIDE :: 64

@(private="file")
Bench :: struct {
	c:      gpu.Context,
	memory: []u8,
	pixels: []u32,
	target: gpu.Target,
	cmds:   [64]gpu.Cmd,
	list:   gpu.Cmd_List,
}

@(private="file")
bench_open :: proc(t: ^testing.T, width := SIDE, height := SIDE) -> ^Bench {
	b := new(Bench)
	b.memory = make([]u8, gpu.SOFT_BYTES + 16 << 20)
	b.pixels = make([]u32, width * height)
	testing.expect_value(t, gpu.open(&b.c, b.memory), gpu.Error.None)
	error: gpu.Error
	b.target, error = gpu.target_make(&b.c, width, height, b.pixels)
	testing.expect_value(t, error, gpu.Error.None)
	b.list.items = b.cmds[:]
	return b
}

@(private="file")
bench_close :: proc(b: ^Bench) {
	delete(b.memory)
	delete(b.pixels)
	free(b)
}

// Draws triangles whose corners are pixels from the top left, with a depth from -1 to 1, each in the color of its first.
@(private="file")
flat_draw :: proc(t: ^testing.T, b: ^Bench, corners: []gpu.Vec3, colors: []u32, info: gpu.Pipeline_Info, keeps := false, width := SIDE, height := SIDE) {
	before := gpu.mark(&b.c)
	vertices := make([]gpu.Vertex, len(corners), context.temp_allocator)
	indices := make([]u32, len(corners), context.temp_allocator)
	for corner, i in corners {
		color := colors[i / 3]
		vertices[i] = {
			position = {corner.x / f32(width) * 2 - 1, 1 - corner.y / f32(height) * 2, corner.z},
			normal   = {0, 0, 1},
			color    = {u8(color >> 16), u8(color >> 8), u8(color), u8(color >> 24) if color >> 24 != 0 else 255},
		}
		indices[i] = u32(i)
	}
	frame := gpu.Frame{view_projection = gpu.Mat4(1), eye = {0, 0, -10}, to_sun = {0, 0, -1}}
	vertex_buffer, error_v := gpu.buffer_make(&b.c, vertices)
	index_buffer, error_i := gpu.buffer_make(&b.c, indices)
	uniform, error_u := gpu.buffer_make(&b.c, &frame)
	pipeline, error_p := gpu.pipeline_make(&b.c, info)
	testing.expect(t, error_v == .None && error_i == .None && error_u == .None && error_p == .None)
	gpu.begin(&b.list)
	gpu.begin_pass(&b.list, b.target, keeps = keeps)
	gpu.set_pipeline(&b.list, pipeline)
	gpu.set_uniforms(&b.list, uniform)
	gpu.set_uniforms(&b.list, gpu.Uniforms{gpu.Mat4(1), gpu.MATERIAL})
	gpu.draw_indexed(&b.list, vertex_buffer, index_buffer)
	gpu.end_pass(&b.list)
	testing.expect_value(t, gpu.submit(&b.c, &b.list), gpu.Error.None)
	gpu.release(&b.c, before)
	// The target was made before the mark, so it is still good.
}

@(private="file")
UNLIT :: gpu.Pipeline_Info{shading = .Unlit, cull = .None}

@(private="file")
covered :: proc(pixels: []u32) -> (count: int) {
	for pixel in pixels {
		count += int(pixel != 0)
	}
	return
}

@(test)
gpu_matrices :: proc(t: ^testing.T) {
	projection := gpu.perspective(math.PI / 2, 1, 1, 100)
	for depth, expected in ([?]f32{1 = 1, 0 = -1}) { // -z from the near plane at 1 to the far one at 100
		z: f32 = -1 if depth == -1 else -100
		p := projection * gpu.Vec4{0, 0, z, 1}
		testing.expect(t, abs(p.z / p.w - (-1 if expected == 0 else 1)) < 1e-4)
	}
	view := gpu.look_at({0, 0, 5}, {0, 0, 0}, {0, 1, 0})
	testing.expect(t, math.is_close((view * gpu.Vec4{0, 0, 0, 1}).xyz, gpu.Vec3{0, 0, -5}))
	turned := gpu.rotate(gpu.Vec3{0, 1, 0}, f32(math.PI / 2)) * gpu.Vec4{1, 0, 0, 1}
	testing.expect(t, math.is_close(turned.xyz, gpu.Vec3{0, 0, -1}, 1e-5))
	// A normal stays upright on a surface that is stretched, which the matrix itself would not do.
	model := gpu.scale({1, 4, 1})
	along := (model * gpu.Vec4{1, -1, 0, 0}).xyz
	normal := (gpu.normal_matrix(model) * gpu.Vec4{1, 1, 0, 0}).xyz
	testing.expect(t, abs(math.dot(along, normal)) < 1e-5)
}

// Random triangles that share edges. No pixel may be left out between two, and none may be drawn twice.
@(test)
gpu_edges_are_shared :: proc(t: ^testing.T) {
	b := bench_open(t)
	defer bench_close(b)
	d := Dice{state = 7}
	add := UNLIT
	add.blend, add.no_depth_test = true, true
	for round in 0 ..< 60 {
		// A grid that covers all of the picture, whose inner points lie anywhere, also right on the middle of pixels
		CELLS :: 5
		points: [CELLS + 1][CELLS + 1]gpu.Vec3
		for &row, y in points {
			for &p, x in row {
				p = {f32(x) * SIDE / CELLS, f32(y) * SIDE / CELLS, 0}
				if x > 0 && y > 0 && x < CELLS && y < CELLS {
					p.x += f32(int(roll(&d, 128)) - 64) / 16
					p.y += f32(int(roll(&d, 128)) - 64) / 16
				}
				if round % 3 == 0 {
					p.x, p.y = math.floor(p.x) + 0.5, math.floor(p.y) + 0.5
				}
				if x == 0 do p.x = -1
				if y == 0 do p.y = -1
				if x == CELLS do p.x = SIDE + 1
				if y == CELLS do p.y = SIDE + 1
			}
		}
		corners: [dynamic; CELLS * CELLS * 6]gpu.Vec3
		colors: [CELLS * CELLS * 2]u32
		for y in 0 ..< CELLS {
			for x in 0 ..< CELLS {
				p, q, r, s := points[y][x], points[y][x + 1], points[y + 1][x + 1], points[y + 1][x]
				append(&corners, p, q, r, p, r, s)
			}
		}
		for &color in colors {
			color = 0x80FFFFFF // half of white over black, and twice would be more
		}
		flat_draw(t, b, corners[:], colors[:], add)
		first := b.pixels[0]
		testing.expect(t, first != 0)
		wrong := 0
		for pixel in b.pixels {
			wrong += int(pixel != first)
		}
		testing.expectf(t, wrong == 0, "round %d: %d pixels were left out or drawn twice", round, wrong)
	}
}

// A square from the middle of pixel 10 to that of pixel 20 has its top and left row, and not the lower and right one.
@(test)
gpu_top_left_rule :: proc(t: ^testing.T) {
	b := bench_open(t)
	defer bench_close(b)
	a, e := f32(10.5), f32(20.5)
	flat_draw(t, b, {{a, a, 0}, {e, a, 0}, {e, e, 0}, {a, a, 0}, {e, e, 0}, {a, e, 0}}, {0xFFFFFF, 0xFFFFFF}, UNLIT)
	for y in 0 ..< SIDE {
		for x in 0 ..< SIDE {
			inside := x >= 10 && x < 20 && y >= 10 && y < 20
			testing.expectf(t, (b.pixels[y * SIDE + x] != 0) == inside, "%d, %d", x, y)
		}
	}
}

@(test)
gpu_depth_and_cull :: proc(t: ^testing.T) {
	b := bench_open(t)
	defer bench_close(b)
	big :: proc(z: f32) -> [3]gpu.Vec3 {
		return {{-10, -10, z}, {200, -10, z}, {-10, 200, z}}
	}
	near, far := big(-0.5), big(0.5)
	both: [6]gpu.Vec3
	for order in 0 ..< 2 { // whatever comes first
		copy(both[:3], near[:] if order == 0 else far[:])
		copy(both[3:], far[:] if order == 0 else near[:])
		flat_draw(t, b, both[:], {0xFF0000, 0x0000FF} if order == 0 else {0x0000FF, 0xFF0000}, UNLIT)
		for pixel in b.pixels {
			testing.expect(t, pixel >> 16 > 200 && pixel & 0xFF < 8)
		}
	}
	depth, ok := gpu.target_depth(&b.c, b.target, 5, 5)
	testing.expect(t, ok && abs(depth - 0.25) < 1e-3)

	// Two that go through each other meet in a line, where both are as far away.
	flat_draw(t, b, {{0, 0, -0.5}, {SIDE, 0, 0.5}, {0, SIDE, -0.5}, {SIDE, 0, 0.5}, {SIDE, SIDE, 0.5}, {0, SIDE, -0.5}, near.x + {0, 0, 0.5}, near.y + {0, 0, 0.5}, near.z + {0, 0, 0.5}}, {0xFF0000, 0xFF0000, 0x0000FF}, UNLIT)
	for y in 0 ..< SIDE {
		testing.expect(t, b.pixels[y * SIDE + 30] > 0xFF00 && b.pixels[y * SIDE + 33] <= 0xFF)
	}

	// The front is where corners go counterclockwise.
	only_front := gpu.Pipeline_Info{shading = .Unlit, cull = .Back}
	flat_draw(t, b, near[:], {0xFFFFFF}, only_front) // clockwise on the screen
	testing.expect_value(t, covered(b.pixels), 0)
	flat_draw(t, b, {near[0], near[2], near[1]}, {0xFFFFFF}, only_front)
	testing.expect_value(t, covered(b.pixels), SIDE * SIDE)
}

// What is behind the camera is cut before anything is divided by its distance, and a floor reaches up to the horizon.
@(test)
gpu_clipping :: proc(t: ^testing.T) {
	b := bench_open(t)
	defer bench_close(b)
	vertices := []gpu.Vertex {
		{{-1000, -1, 1000}, {0, 1, 0}, 0, 255}, {{1000, -1, 1000}, {0, 1, 0}, 0, 255},
		{{1000, -1, -1000}, {0, 1, 0}, 0, 255}, {{-1000, -1, -1000}, {0, 1, 0}, 0, 255},
	}
	vertex_buffer, _ := gpu.buffer_make(&b.c, vertices)
	index_buffer, _ := gpu.buffer_make(&b.c, []u32{0, 1, 2, 0, 2, 3})
	frame := gpu.Frame{view_projection = gpu.perspective(math.PI / 2, 1, 0.1, 5000)}
	uniform, _ := gpu.buffer_make(&b.c, &frame)
	for shading in ([]gpu.Shading{.Unlit, .Metallic_Roughness, .Blinn_Phong, .Gouraud, .Flat, .Normals, .Depth}) {
		pipeline, _ := gpu.pipeline_make(&b.c, {shading = shading})
		gpu.begin(&b.list)
		gpu.begin_pass(&b.list, b.target)
		gpu.set_pipeline(&b.list, pipeline)
		gpu.set_uniforms(&b.list, uniform)
		gpu.draw_indexed(&b.list, vertex_buffer, index_buffer)
		gpu.end_pass(&b.list)
		testing.expect_value(t, gpu.submit(&b.c, &b.list), gpu.Error.None)
		testing.expect(t, b.c.stats.triangles_clipped == 2)
		depth, _ := gpu.target_depth(&b.c, b.target, 32, 63)
		testing.expect(t, depth < 1)
		for y in 0 ..< SIDE {
			depth, _ = gpu.target_depth(&b.c, b.target, 32, y)
			testing.expectf(t, (depth < 1) == (y >= SIDE / 2), "%v: row %d", shading, y)
		}
	}

	// Anything at all: nothing may be written outside, which the bounds checks and the guard rows would tell.
	d := Dice{state = 99}
	small := make([]u32, 40 * 30 + 512)
	defer delete(small)
	for &pixel in small {
		pixel = 0xDEADBEEF
	}
	target, _ := gpu.target_make(&b.c, 40, 30, small[256:][:40 * 30])
	pipeline, _ := gpu.pipeline_make(&b.c, {shading = .Blinn_Phong, cull = .None})
	wires, _ := gpu.pipeline_make(&b.c, {shading = .Blinn_Phong, cull = .None, wireframe = true})
	mark := gpu.mark(&b.c)
	for _ in 0 ..< 300 {
		wild: [30]gpu.Vertex
		numbers: [30]u32
		for &v, i in wild {
			for &x in v.position {
				x = (f32(roll(&d, 2000)) - 1000) / f32(1 + roll(&d, 1000))
			}
			v.normal = v.position
			v.color = 255
			numbers[i] = u32(roll(&d, 30))
		}
		wild_buffer, _ := gpu.buffer_make(&b.c, wild[:])
		number_buffer, _ := gpu.buffer_make(&b.c, numbers[:])
		gpu.begin(&b.list)
		gpu.begin_pass(&b.list, target)
		gpu.set_uniforms(&b.list, uniform)
		for p in ([]gpu.Pipeline{pipeline, wires}) {
			gpu.set_pipeline(&b.list, p)
			gpu.draw_indexed(&b.list, wild_buffer, number_buffer)
		}
		gpu.end_pass(&b.list)
		testing.expect_value(t, gpu.submit(&b.c, &b.list), gpu.Error.None)
		gpu.release(&b.c, mark)
	}
	for pixel in small[:256] {
		testing.expect(t, pixel == 0xDEADBEEF)
	}
	for pixel in small[256 + 40 * 30:] {
		testing.expect(t, pixel == 0xDEADBEEF)
	}
}

// The light and the texture never add up to more than a color can be, and shadows are only where something is above.
@(test)
gpu_texture_and_shadow :: proc(t: ^testing.T) {
	b := bench_open(t)
	defer bench_close(b)
	texels: [16 * 16]u32
	for &texel, i in texels {
		texel = 0xFFFF0000 if i % 16 < 8 else 0xFF00FF00
	}
	texture, error := gpu.texture_make(&b.c, 16, 16, texels[:], .Nearest, .Repeat)
	testing.expect_value(t, error, gpu.Error.None)
	mesh := gpu.Mesh{vertices = make([]gpu.Vertex, 64, context.temp_allocator), indices = make([]u32, 96, context.temp_allocator)}
	gpu.mesh_plate(&mesh, {-1, 0, 1}, {1, 0, 1}, {1, 0, -1}, {-1, 0, -1})
	floor_v, floor_i, _ := gpu.mesh_make(&b.c, &mesh)
	mesh.vertex_count, mesh.index_count = 0, 0
	gpu.mesh_box(&mesh, {0, 0.5, 0}, 0.25)
	box_v, box_i, _ := gpu.mesh_make(&b.c, &mesh)

	down := gpu.orthographic(-1, 1, -1, 1, 0, 10) * gpu.look_at({0, 5, 0}, {0, 0, 0}, {0, 0, -1})
	shadow_map, _ := gpu.target_make(&b.c, SIDE, SIDE)
	frame := gpu.Frame{view_projection = down, eye = {0, 5, 0}, to_sun = {0, 1, 0}, sun = 1, sky = 0.2, ground = 0.2, shadows = shadow_map, shadow_matrix = down}
	uniform, _ := gpu.buffer_make(&b.c, &frame)
	lit, _ := gpu.pipeline_make(&b.c, {shading = .Blinn_Phong})
	cast_, _ := gpu.pipeline_make(&b.c, {shading = .Shadow_Pass, cull = .None, depth_bias = 1})
	gpu.begin(&b.list)
	gpu.begin_pass(&b.list, shadow_map)
	gpu.set_uniforms(&b.list, uniform)
	gpu.set_pipeline(&b.list, cast_)
	gpu.draw_indexed(&b.list, box_v, box_i)
	gpu.end_pass(&b.list)
	gpu.begin_pass(&b.list, b.target)
	gpu.set_pipeline(&b.list, lit)
	gpu.set_uniforms(&b.list, gpu.Uniforms{gpu.Mat4(1), {color = 1, roughness = 1}})
	gpu.set_texture(&b.list, texture)
	gpu.draw_indexed(&b.list, floor_v, floor_i) // without the box, so that what is below it can be seen
	gpu.end_pass(&b.list)
	testing.expect_value(t, gpu.submit(&b.c, &b.list), gpu.Error.None)
	at :: proc(b: ^Bench, x, y: int) -> [3]int {
		pixel := b.pixels[y * SIDE + x]
		return {int(pixel >> 16 & 255), int(pixel >> 8 & 255), int(pixel & 255)}
	}
	left, right, below := at(b, 4, 32), at(b, 60, 32), at(b, 28, 32)
	testing.expectf(t, left.r > 100 && left.g < 8 && left.b < 8, "%v", left)
	testing.expectf(t, right.g > 100 && right.r < 8, "%v", right)
	testing.expectf(t, below.r > 20 && below.r * 3 < left.r * 2, "the shadow %v is not darker than %v", below, left)
	// It has sharp borders where the box has them: 0.25 of 1 to each side is 8 of 32 pixels.
	testing.expect_value(t, at(b, 20, 32), left)
	testing.expect_value(t, at(b, 32 - 8 + 3, 32), below)
}

/*
A floor seen from above, and something above it that throws a shadow from {-half, -half} to {half, half}. `cells` in each
direction make triangles of any size, and the sun sees no further than `reach`. Gives how bright each pixel is.
*/
@(private="file")
shadow_draw :: proc(t: ^testing.T, b: ^Bench, cells, map_side: int, half, reach: f32) -> (bright: [SIDE * SIDE]int) {
	before := gpu.mark(&b.c)
	defer gpu.release(&b.c, before)
	mesh := gpu.Mesh{vertices = make([]gpu.Vertex, 4096, context.temp_allocator), indices = make([]u32, 6 * 4096, context.temp_allocator)}
	for row in 0 ..= cells {
		for column in 0 ..= cells {
			gpu.mesh_vertex(&mesh, {f32(column) / f32(cells) * 2 - 1, 0, f32(row) / f32(cells) * 2 - 1}, {0, 1, 0}, 0)
		}
	}
	gpu.mesh_weave(&mesh, 0, cells, cells)
	floor_v, floor_i, _ := gpu.mesh_make(&b.c, &mesh)
	mesh.vertex_count, mesh.index_count = 0, 0
	gpu.mesh_plate(&mesh, {-half, 0.5, half}, {half, 0.5, half}, {half, 0.5, -half}, {-half, 0.5, -half})
	roof_v, roof_i, _ := gpu.mesh_make(&b.c, &mesh)
	view := gpu.look_at({0, 5, 0}, {0, 0, 0}, {0, 0, -1})
	shadow_map, _ := gpu.target_make(&b.c, map_side, map_side)
	frame := gpu.Frame {
		view_projection = gpu.orthographic(-1, 1, -1, 1, 0, 10) * view, eye = {0, 5, 0}, to_sun = {0, 1, 0}, sun = 1, sky = 0.2, ground = 0.2,
		shadows = shadow_map, shadow_matrix = gpu.orthographic(-reach, reach, -reach, reach, 0, 10) * view,
	}
	sun_frame := gpu.Frame{view_projection = frame.shadow_matrix}
	uniform, _ := gpu.buffer_make(&b.c, &frame)
	sun_uniform, _ := gpu.buffer_make(&b.c, &sun_frame)
	lit, _ := gpu.pipeline_make(&b.c, {shading = .Blinn_Phong})
	throws, _ := gpu.pipeline_make(&b.c, {shading = .Shadow_Pass, cull = .None, depth_bias = 1})
	gpu.begin(&b.list)
	gpu.begin_pass(&b.list, shadow_map)
	gpu.set_uniforms(&b.list, sun_uniform)
	gpu.set_pipeline(&b.list, throws)
	gpu.draw_indexed(&b.list, roof_v, roof_i)
	gpu.end_pass(&b.list)
	gpu.begin_pass(&b.list, b.target)
	gpu.set_uniforms(&b.list, uniform)
	gpu.set_pipeline(&b.list, lit)
	gpu.set_uniforms(&b.list, gpu.Uniforms{gpu.Mat4(1), {color = 1, roughness = 1}})
	gpu.draw_indexed(&b.list, floor_v, floor_i)
	gpu.end_pass(&b.list)
	testing.expect_value(t, gpu.submit(&b.c, &b.list), gpu.Error.None)
	for pixel, i in b.pixels {
		bright[i] = int(pixel >> 8 & 255)
	}
	return
}

// The same shadow, whether triangles are drawn from corner to corner, block by block, or as a whole
@(test)
gpu_shadow_everywhere :: proc(t: ^testing.T) {
	b := bench_open(t)
	defer bench_close(b)
	for cells in ([]int{1, 2, 3, 5, 9, 40}) {
		bright := shadow_draw(t, b, cells, 64, 0.5, 1)
		light, dark := bright[2 * SIDE + 2], bright[32 * SIDE + 32]
		testing.expectf(t, dark > 20 && dark * 3 < light * 2, "%d cells: %d is not darker than %d", cells, dark, light)
		for one, i in bright {
			across, down := abs(i % SIDE - 32), abs(i / SIDE - 32) // the shadow ends at 16
			if max(across, down) < 14 {
				testing.expectf(t, abs(one - dark) <= 1, "%d cells: %d at %d, %d in the shadow", cells, one, i % SIDE, i / SIDE)
			} else if max(across, down) > 18 {
				testing.expectf(t, abs(one - light) <= 1, "%d cells: %d at %d, %d in the light", cells, one, i % SIDE, i / SIDE)
			}
		}
	}
}

// The picture of the sun is full of something up to its border, and beyond that there is only light. A lookup that went
// past the end of a row or of all rows would find the other side of it.
@(test)
gpu_shadow_bounds :: proc(t: ^testing.T) {
	b := bench_open(t)
	defer bench_close(b)
	for map_side in ([]int{4, 8, 17, 64}) { // with 3 its pixels are so large that they lift the floor to what is above it
		for cells in ([]int{1, 2, 3, 5, 9, 40}) {
			bright := shadow_draw(t, b, cells, map_side, 2, 0.5)
			light, dark := bright[2 * SIDE + 2], bright[32 * SIDE + 32]
			testing.expectf(t, dark > 20 && dark * 3 < light * 2, "%d cells: %d is not darker than %d", cells, dark, light)
			for one, i in bright {
				// It ends at 16, up to a block of 8 or one and a half of its own pixels earlier.
				if max(abs(i % SIDE - 32), abs(i / SIDE - 32)) > 16 + 8 {
					testing.expectf(t, abs(one - light) <= 1, "%d of %d cells: %d at %d, %d", map_side, cells, one, i % SIDE, i / SIDE)
				}
			}
		}
	}
}

// Many to a pixel, and splinters that are long and thinner than one. A pixel has the one color that all of it has, or none.
@(test)
gpu_tiny_triangles :: proc(t: ^testing.T) {
	b := bench_open(t)
	defer bench_close(b)
	CELLS :: 100 // of 0.4 pixels
	corners := make([]gpu.Vec3, CELLS * CELLS * 6, context.temp_allocator)
	colors := make([]u32, CELLS * CELLS * 2, context.temp_allocator)
	for i in 0 ..< CELLS * CELLS {
		x, y := f32(i % CELLS) * 0.4 + 10, f32(i / CELLS) * 0.4 + 10
		copy(corners[i * 6:], []gpu.Vec3{{x, y, 0}, {x + 0.4, y, 0}, {x + 0.4, y + 0.4, 0}, {x, y, 0}, {x + 0.4, y + 0.4, 0}, {x, y + 0.4, 0}})
		colors[i * 2], colors[i * 2 + 1] = 0x80FFFFFF, 0x80FFFFFF
	}
	add := UNLIT
	add.blend, add.no_depth_test = true, true
	flat_draw(t, b, corners, colors, add)
	once := b.pixels[30 * SIDE + 30]
	testing.expect(t, once != 0)
	for pixel, i in b.pixels {
		inside := i % SIDE >= 10 && i % SIDE < 50 && i / SIDE >= 10 && i / SIDE < 50
		testing.expectf(t, pixel == (once if inside else 0), "%d, %d: %x", i % SIDE, i / SIDE, pixel)
	}

	d := Dice{state = 11}
	drawn := 0
	for _ in 0 ..< 3000 {
		one: [3]gpu.Vec3
		one[0] = {f32(roll(&d, 1024)) / 16, f32(roll(&d, 1024)) / 16, 0.1}
		one[1] = one[0] + {f32(int(roll(&d, 700)) - 350) / 16, f32(int(roll(&d, 700)) - 350) / 16, 0}
		one[2] = math.lerp(one[0], one[1], f32(roll(&d, 100)) / 100) + {f32(int(roll(&d, 24)) - 12) / 16, f32(int(roll(&d, 24)) - 12) / 16, 0}
		one[2].z = 0.1
		flat_draw(t, b, one[:], {0x40C080}, UNLIT)
		drawn += covered(b.pixels)
		for pixel, i in b.pixels {
			if pixel == 0 {
				continue
			}
			r, g, blue := int(pixel >> 16), int(pixel >> 8 & 255), int(pixel & 255)
			depth, _ := gpu.target_depth(&b.c, b.target, i % SIDE, i / SIDE)
			testing.expectf(t, abs(r - 0x40) <= 2 && abs(g - 0xC0) <= 2 && abs(blue - 0x80) <= 2 && abs(depth - 0.55) < 1e-4, "%v: %x at %v", one, pixel, depth)
		}
	}
	testing.expect(t, drawn > 3000)
}

// With Clamp a texture goes on beyond its border in the color of that, and the other side does not shine through.
@(test)
gpu_texture_clamp :: proc(t: ^testing.T) {
	b := bench_open(t)
	defer bench_close(b)
	texels: [16 * 16]u32
	for &texel, i in texels {
		texel = 0xFFFF0000 if i % 16 < 8 else 0xFF00FF00
	}
	frame := gpu.Frame{view_projection = gpu.Mat4(1), eye = {0, 0, 10}, to_sun = {0, 0, 1}}
	uniform, _ := gpu.buffer_make(&b.c, &frame)
	mark := gpu.mark(&b.c)
	for filter in gpu.Filter {
		for wrap in gpu.Wrap {
			for cells in ([]int{1, 2, 4, 16}) {
				texture, _ := gpu.texture_make(&b.c, 16, 16, texels[:], filter, wrap)
				mesh := gpu.Mesh{vertices = make([]gpu.Vertex, 512, context.temp_allocator), indices = make([]u32, 6 * 512, context.temp_allocator)}
				for row in 0 ..= cells {
					for column in 0 ..= cells {
						x, y := f32(column) / f32(cells), f32(row) / f32(cells)
						gpu.mesh_vertex(&mesh, {x * 2 - 1, 1 - y * 2, 0}, {0, 0, 1}, {x * 4 - 1.5, y * 4 - 1.5}) // 16 pixels each time
					}
				}
				gpu.mesh_weave(&mesh, 0, cells, cells)
				vertices, indices, _ := gpu.mesh_make(&b.c, &mesh)
				pipeline, _ := gpu.pipeline_make(&b.c, {shading = .Unlit})
				gpu.begin(&b.list)
				gpu.begin_pass(&b.list, b.target)
				gpu.set_uniforms(&b.list, uniform)
				gpu.set_pipeline(&b.list, pipeline)
				gpu.set_texture(&b.list, texture)
				gpu.draw_indexed(&b.list, vertices, indices)
				gpu.end_pass(&b.list)
				testing.expect_value(t, gpu.submit(&b.c, &b.list), gpu.Error.None)
				for pixel, i in b.pixels {
					x := i % SIDE
					red := x < 32 if wrap == .Clamp else (x + 8) % 16 < 8
					if abs((x + 4) % 8 - 4) < 2 || wrap == .Clamp && abs(x - 32) < 9 && abs(x - 32) > 6 && cells < 16 {
						continue // where one color goes over into the other, and the block that the border is in
					}
					testing.expectf(t, (pixel >> 16 > 240 && pixel & 0xFF00 < 0x800) if red else (pixel >> 16 < 8 && pixel >> 8 & 255 > 240), "%v %v, %d cells: %6x at %d, %d", filter, wrap, cells, pixel, x, i / SIDE)
				}
				gpu.release(&b.c, mark)
			}
		}
	}
}

@(test)
gpu_handles :: proc(t: ^testing.T) {
	b := bench_open(t)
	defer bench_close(b)
	mark := gpu.mark(&b.c)
	vertices: [3]gpu.Vertex
	v, _ := gpu.buffer_make(&b.c, vertices[:])
	i, _ := gpu.buffer_make(&b.c, []u32{0, 1, 3}) // one too far
	frame: gpu.Frame
	u, _ := gpu.buffer_make(&b.c, &frame)
	p, _ := gpu.pipeline_make(&b.c, UNLIT)
	try :: proc(b: ^Bench, u: gpu.Buffer, p: gpu.Pipeline, v, i: gpu.Buffer) -> gpu.Error {
		gpu.begin(&b.list)
		gpu.begin_pass(&b.list, b.target)
		gpu.set_uniforms(&b.list, u)
		gpu.set_pipeline(&b.list, p)
		gpu.draw_indexed(&b.list, v, i)
		gpu.end_pass(&b.list)
		return gpu.submit(&b.c, &b.list)
	}
	testing.expect_value(t, try(b, u, p, v, i), gpu.Error.Bad_Index)
	testing.expect_value(t, try(b, u, p, i, v), gpu.Error.Bad_Handle)
	gpu.release(&b.c, mark)
	v2, _ := gpu.buffer_make(&b.c, vertices[:])
	testing.expect(t, v2 != v)
	testing.expect_value(t, try(b, u, p, v, i), gpu.Error.Bad_Handle)
	gpu.begin(&b.list)
	gpu.draw_indexed(&b.list, v2, v2)
	testing.expect_value(t, gpu.submit(&b.c, &b.list), gpu.Error.Bad_Order)
	_, error := gpu.buffer_make(&b.c, []u32{0, 1})
	testing.expect_value(t, error, gpu.Error.Bad_Size)
}
