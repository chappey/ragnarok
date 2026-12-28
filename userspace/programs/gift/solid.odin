package gift

import "lib:draw/gpu"
import "lib:math"

// What is solid: mountains along a fjord, an island in it, and what stands there. Metal is drawn by lib:draw/gpu, the rest as facets.

WATER :: -1.5

GPU_BYTES :: 26 << 20 // our choice: the backend has 13 of these

VERTICES_MOST :: 4000
INDICES_MOST  :: 16_000
CHUNKS :: 9 // the land in rows, so that what is not seen costs nothing
COLUMNS :: 58
ROWS   :: 14 // of each
LAND_FROM :: -430.0
LAND_ROW  :: 7.5

Shape :: struct {
	vertices, indices: gpu.Buffer,
}

g_gpu: gpu.Context
g_mesh: gpu.Mesh
g_cmds: [300]gpu.Cmd
g_list: gpu.Cmd_List
g_screen: gpu.Target
g_uniforms: gpu.Buffer
g_metal: gpu.Pipeline
g_ball, g_knot: Shape
g_land: [CHUNKS]Facets
g_island, g_trunk, g_goat: Facets

solid_open :: proc "contextless" (memory: []u8, work: []u8, clock: proc "contextless" () -> u64) -> (error: gpu.Error) {
	c := &g_gpu
	gpu.open(c, memory, clock) or_return
	g_metal = gpu.pipeline_make(c, {shading = .Metallic_Roughness}) or_return
	g_screen = gpu.target_make(c, gpu.BLOCK, gpu.BLOCK) or_return
	nothing: gpu.Frame
	g_uniforms = gpu.buffer_make(c, &nothing) or_return
	g_list.items = g_cmds[:]
	g_mesh.vertices = ([^]gpu.Vertex)(raw_data(work))[:VERTICES_MOST]
	g_mesh.indices = ([^]u32)(raw_data(work[VERTICES_MOST * size_of(gpu.Vertex):]))[:INDICES_MOST]
	gpu.mesh_sphere(shape_begin(), 0, 1, 9, 14)
	g_ball = shape_end() or_return
	knot_make(shape_begin())
	g_knot = shape_end() or_return
	return
}

// Three triangles, each through the next: the valknut, as on the stones of Stora Hammars and Tängelgårda. It is Odin's.
@(private="file")
knot_make :: proc "contextless" (m: ^gpu.Mesh) {
	THICK :: 0.115
	for k in 0 ..< 3 {
		s, c := math.sincos(math.TAU * (f32(k) / 3 + 0.25))
		center := Vector3{c, s, 0} * 0.46
		for i in 0 ..< 3 {
			s0, c0 := math.sincos(math.TAU * (f32(i) / 3 + 0.25))
			s1, c1 := math.sincos(math.TAU * (f32(i + 1) / 3 + 0.25))
			// Each side begins before the others and ends behind them.
			a, b := center + {c0, s0, 0.13}, center + {c1, s1, -0.13}
			along := math.normalize(b - a)
			a, b = a - along * THICK, b + along * THICK
			side := math.normalize(math.cross(along, Vector3{0, 0, 1})) * THICK
			deep := Vector3{0, 0, THICK}
			corners := [4]Vector3{side + deep, side - deep, -side - deep, -side + deep}
			for n in 0 ..< 4 {
				p, q := corners[n], corners[(n + 1) % 4]
				gpu.mesh_plate(m, a + p, a + q, b + q, b + p)
			}
			gpu.mesh_plate(m, a + corners[3], a + corners[2], a + corners[1], a + corners[0])
			gpu.mesh_plate(m, b + corners[0], b + corners[1], b + corners[2], b + corners[3])
		}
	}
}
WORK_BYTES :: VERTICES_MOST * size_of(gpu.Vertex) + INDICES_MOST * size_of(u32)

shape_begin :: proc "contextless" () -> ^gpu.Mesh {
	g_mesh.vertex_count, g_mesh.index_count, g_mesh.full = 0, 0, false
	return &g_mesh
}

shape_end :: proc "contextless" () -> (shape: Shape, error: gpu.Error) {
	shape.vertices, shape.indices = gpu.mesh_make(&g_gpu, &g_mesh) or_return
	return
}

// The middle of the fjord. The tree stands at 0, 0.
fjord_middle :: proc "contextless" (z: f32) -> f32 {
	t := z / 100
	return 26 * math.sin(t * 0.9) * f32(math.smoothstep(f32(0.3), 1.6, abs(t))) * math.sign(t) * (1 if z > 0 else 0.6)
}

ground_height :: proc "contextless" (x, z: f32) -> f32 {
	from_tree := math.sqrt(x * x + z * z)
	island := 2.4 * (1 - f32(math.smoothstep(f32(2), 21, from_tree + 3 * math.noise(gpu.Vec2{x, z} * 0.16, 8)))) + WATER - 0.6 + 0.35 * math.noise(gpu.Vec2{x, z} * 0.35, 3)
	side := abs(x - fjord_middle(z)) - 44 - 14 * math.noise(gpu.Vec2{x * 0.01, z * 0.021}, 12)
	rise := f32(math.smoothstep(f32(-4), 95, side))
	peaks := 1 - abs(math.noise(gpu.Vec2{x, z} * 0.0135, 5)) * 1.5
	peaks += (1 - abs(math.noise(gpu.Vec2{x, z} * 0.034, 6)) * 2) * 0.42
	shore := f32(math.smoothstep(f32(-5), 3, side)) * 4.5 + WATER - 3
	return max(island, shore + rise * max(peaks, 0.12) * 62)
}

SNOW :: gpu.Vec3{0.93, 0.95, 1.0}
ROCK :: gpu.Vec3{0.36, 0.37, 0.44}
WOOD :: gpu.Vec3{0.22, 0.27, 0.30} // a forest, from far away

PLACES_MOST :: 13_000
FACES_MOST  :: 24_000

g_places: [PLACES_MOST]math.Vector3
g_faces: [FACES_MOST]Face
@(private="file")
g_place_used, g_face_used: int

@(private="file")
facets_begin :: proc "contextless" () -> Facets {
	return {places = g_places[g_place_used:], faces = g_faces[g_face_used:]}
}

@(private="file")
facets_end :: proc "contextless" (f: ^Facets) {
	facets_measure(f)
	g_place_used += f.place_count
	g_face_used += f.face_count
	f.places, f.faces = f.places[:f.place_count], f.faces[:f.face_count]
}

land_open :: proc "contextless" () {
	for &f, i in g_land {
		f = facets_begin()
		land_make(&f, i)
		facets_end(&f)
	}
	g_island = facets_begin()
	island_make(&g_island)
	facets_end(&g_island)
	g_trunk = facets_begin()
	trunk_make(&g_trunk)
	facets_end(&g_trunk)
	g_goat = facets_begin()
	goat_make(&g_goat)
	facets_end(&g_goat)
}

@(private="file")
land_make :: proc "contextless" (m: ^Facets, chunk: int) {
	spot :: proc "contextless" (column, row: int) -> gpu.Vec3 {
		z := LAND_FROM + f32(row) * LAND_ROW
		t := f32(column) / COLUMNS * 2 - 1
		x := fjord_middle(z) + math.sign(t) * (30 + 210 * math.pow(abs(t), f32(1.35)))
		x += 2.5 * math.noise(gpu.Vec2{x * 0.3, z * 0.3}, 21)
		return {x, ground_height(x, z), z}
	}
	for row in chunk * ROWS ..= (chunk + 1) * ROWS {
		for column in 0 ..= COLUMNS {
			facet_place(m, spot(column, row))
		}
	}
	face :: proc "contextless" (m: ^Facets, a, b, c: int) {
		p, q, r := m.places[a], m.places[b], m.places[c]
		at := (p + q + r) / 3
		n := math.normalize(math.cross(q - p, r - p))
		color := SNOW
		steep := 1 - n.y
		grain := math.noise(gpu.Vec2{at.x, at.z} * 0.09, 31)
		if at.y < 17 + grain * 9 && steep > 0.03 {
			color = math.lerp(WOOD, SNOW, clamp(0.12 + grain * 0.5, 0, 1))
		}
		if steep > 0.42 + grain * 0.15 {
			color = math.lerp(ROCK, SNOW, clamp((at.y - 40) / 80, 0, 0.45))
		}
		if at.y < WATER + 1.5 {
			color = math.lerp(ROCK, SNOW, f32(0.5))
		}
		if min(p.y, q.y, r.y) > WATER - 6 || max(p.y, q.y, r.y) > WATER {
			facet_add(m, u16(a), u16(b), u16(c), color)
		}
	}
	for row in 0 ..< ROWS {
		for column in 0 ..< COLUMNS {
			if column == COLUMNS / 2 || column == COLUMNS / 2 - 1 { // the water
				continue
			}
			a := row * (COLUMNS + 1) + column
			b, c, d := a + COLUMNS + 1, a + COLUMNS + 2, a + 1
			if row % 2 == column % 2 {
				face(m, a, b, c)
				face(m, a, c, d)
			} else {
				face(m, b, c, d)
				face(m, b, d, a)
			}
		}
	}
}

@(private="file")
island_make :: proc "contextless" (m: ^Facets) {
	RINGS :: 11
	SIDES :: 26
	for ring in 0 ..= RINGS {
		far := 27 * math.pow(f32(ring) / RINGS, f32(1.15))
		for side in 0 ..< SIDES {
			s, c := math.sincos(math.TAU * (f32(side) + f32(ring % 2) * 0.5) / SIDES)
			facet_place(m, {s * far, ground_height(s * far, c * far), c * far})
		}
	}
	for ring in 0 ..< RINGS {
		for side in 0 ..< SIDES {
			next := (side + 1) % SIDES
			a, d := u16(ring * SIDES + side), u16(ring * SIDES + next)
			b, c := a + SIDES, d + SIDES
			y := (m.places[a].y + m.places[c].y) / 2
			color := math.lerp(ROCK, SNOW, clamp((y - WATER) * 1.1 + 0.25 * math.noise(gpu.Vec2{m.places[a].x, m.places[a].z} * 0.5, 2), 0.05, 1))
			if max(m.places[a].y, m.places[c].y) > WATER - 0.3 {
				facet_add(m, a, b, c, color)
				facet_add(m, a, c, d, color)
			}
		}
	}
}

TRUNK_FACES :: 12 * 7 * 2
BOUGH_FACES :: 4 * 6

// What of the wood is there when the tree has grown this far
wood_draw :: proc "contextless" (v: ^View, w: ^Weather, growth: f32) {
	if growth >= 1 {
		facets_draw(v, &g_trunk, w)
		return
	}
	@(static) shown: [TRUNK_FACES + BRANCHES_MOST * BOUGH_FACES]Face
	count := 0
	high := TREE_HIGH * clamp((growth - 0.10) / 0.80, 0, 1)
	for face in g_trunk.faces[:TRUNK_FACES] {
		if g_trunk.places[face.points[0]].y < high && growth > 0.10 {
			shown[count] = face
			count += 1
		}
	}
	at := TRUNK_FACES
	for &b in g_branches[:g_branch_count] {
		if b.part != .Library && b.part != .Program {
			continue
		}
		t := (growth - b.begins) / b.lasts * 1.3
		for i in 0 ..< BOUGH_FACES {
			if f32(i / 6) / 4 < t - 0.1 {
				shown[count] = g_trunk.faces[at + i]
				count += 1
			}
		}
		at += BOUGH_FACES
	}
	if count > 0 {
		facets_draw(v, &g_trunk, w, shown[:count])
	}
}

// Dark wood behind the lights: the trunk, and a thin bough for each branch
@(private="file")
trunk_make :: proc "contextless" (m: ^Facets) {
	SIDES :: 7
	STEPS :: 12
	DARK := gpu.Vec3{0.20, 0.15, 0.13}
	for step in 0 ..= STEPS {
		t := 1 - f32(step) / STEPS
		y := t * t * TREE_HIGH * 0.995 - 1.4 * (1 - t)
		for side in 0 ..< SIDES {
			s, c := math.sincos(math.TAU * (f32(side) + f32(step) * 0.3) / SIDES)
			r := trunk_radius(y) * 0.86
			facet_place(m, {s * r, y, c * r})
		}
	}
	for step := STEPS - 1; step >= 0; step -= 1 { // from below
		for side in 0 ..< SIDES {
			next := (side + 1) % SIDES
			a, d := u16(step * SIDES + side), u16(step * SIDES + next)
			facet_add(m, a, a + SIDES, d + SIDES, DARK)
			facet_add(m, a, d + SIDES, d, DARK)
		}
	}
	for &b in g_branches[:g_branch_count] {
		if b.part != .Library && b.part != .Program {
			continue
		}
		s, c := math.sincos(b.angle)
		out, side := gpu.Vec3{c, 0, s}, gpu.Vec3{-s, 0, c}
		SEGMENTS :: 4
		first := u16(m.place_count)
		for i in 0 ..= SEGMENTS {
			t := f32(i) / SEGMENTS
			p := bough(&b, out, t)
			r := (0.05 + b.long * 0.014) * (1 - t * 0.85)
			facet_place(m, p + {0, r, 0})
			facet_place(m, p + side * r - {0, r, 0})
			facet_place(m, p - side * r - {0, r, 0})
		}
		for i in u16(0) ..< SEGMENTS {
			for k in u16(0) ..< 3 {
				a, d := first + i * 3 + k, first + i * 3 + (k + 1) % 3
				color := DARK if k == 1 else DARK * 0.8 + 0.22 // snow lies on it
				facet_add(m, a, d, d + 3, color)
				facet_add(m, a, d + 3, a + 3, color)
			}
		}
	}
}
// A goat of straw, as they stand in the towns of Sweden at Christmas. Some of those do not live to see it.
@(private="file")
goat_make :: proc "contextless" (m: ^Facets) {
	STRAW :: Vector3{0.86, 0.62, 0.26}
	RED   :: Vector3{0.75, 0.08, 0.06}
	beam :: proc "contextless" (m: ^Facets, a, b: Vector3, thick0, thick1: f32, color: Vector3) {
		along := math.normalize(b - a)
		side := math.normalize(math.cross(along, Vector3{0.02, 0.05, 1}))
		deep := math.cross(side, along)
		first := u16(m.place_count)
		for end in 0 ..< 2 {
			at, thick := a if end == 0 else b, thick0 if end == 0 else thick1
			for corner in ([4][2]f32{{1, 1}, {1, -1}, {-1, -1}, {-1, 1}}) {
				facet_place(m, GOAT_AT + (at + side * (corner.x * thick) + deep * (corner.y * thick)) * 1.5)
			}
		}
		for i in u16(0) ..< 4 {
			n := (i + 1) % 4
			for turn in 0 ..< 2 { // both ways round, as it is small
				p, q, r, s := first + i, first + n, first + 4 + n, first + 4 + i
				if turn == 1 {
					p, r = r, p
				}
				facet_add(m, p, q, r, color)
				facet_add(m, p, r, s, color)
			}
		}
		for turn in u16(0) ..< 2 {
			facet_add(m, first + turn * 4, first + turn * 4 + 1 + turn, first + turn * 4 + 2 - turn, color)
			facet_add(m, first + turn * 4, first + turn * 4 + 2 + turn, first + turn * 4 + 3 - turn, color)
		}
	}
	beam(m, {-0.9, 1.5, 0}, {0.8, 1.6, 0}, 0.42, 0.44, STRAW)
	beam(m, {-0.35, 1.53, 0}, {-0.20, 1.54, 0}, 0.46, 0.46, RED)
	beam(m, {0.30, 1.57, 0}, {0.45, 1.58, 0}, 0.47, 0.47, RED)
	for x in ([2]f32{-0.72, 0.62}) {
		for z in ([2]f32{-0.25, 0.25}) {
			beam(m, {x, 1.3, z}, {x, 0, z}, 0.15, 0.12, STRAW)
			beam(m, {x, 0.32, z}, {x, 0.20, z}, 0.16, 0.16, RED)
		}
	}
	beam(m, {0.65, 1.75, 0}, {1.15, 2.55, 0}, 0.32, 0.22, STRAW)
	beam(m, {0.87, 2.05, 0}, {0.96, 2.19, 0}, 0.31, 0.30, RED)
	beam(m, {1.02, 2.62, 0}, {1.65, 2.35, 0}, 0.24, 0.13, STRAW)
	beam(m, {1.45, 2.32, 0}, {1.40, 1.90, 0}, 0.09, 0.03, STRAW)
	beam(m, {-0.85, 1.75, 0}, {-1.15, 2.15, 0}, 0.13, 0.08, STRAW)
	for z in ([2]f32{-1, 1}) {
		at := Vector3{1.05, 2.80, 0.12 * z}
		for i in 0 ..< 6 {
			s, c := math.sincos(1.75 + f32(i) * 0.52)
			next := at + {c * 0.36, s * 0.36, 0.05 * z}
			beam(m, at, next, 0.105 - 0.012 * f32(i), 0.095 - 0.012 * f32(i), STRAW if i % 3 != 1 else RED)
			at = next
		}
	}
}

GOAT_AT :: Vector3{10.5, -0.4, 13.0}

BALLS_MOST :: 34
g_balls: [BALLS_MOST]struct {at: Vector3, size: f32, color: Vector3}
g_ball_count: int

// Below the ends of the large branches
balls_hang :: proc "contextless" () {
	COLORS :: [5]Vector3{{0.80, 0.06, 0.05}, {0.95, 0.66, 0.22}, {0.16, 0.34, 0.80}, {0.82, 0.84, 0.90}, {0.10, 0.50, 0.26}}
	colors := COLORS
	for &b, i in g_branches[:g_branch_count] {
		if (b.part == .Library || b.part == .Program) && b.lines > 1500 && g_ball_count < BALLS_MOST {
			size := 0.42 + 0.020 * b.long
			g_balls[g_ball_count] = {b.tip - {0, size + 0.55, 0}, size, colors[i % 5]}
			g_ball_count += 1
		}
	}
}

metal_draw :: proc "contextless" (v: ^View, w: ^Weather, grown, knot, seconds: f32) {
	if knot <= 0 && grown < 1 {
		return
	}
	light := w^
	light.sun = w.sun * 0.6 + Vector3{1.5, 1.25, 0.95}
	light.to_sun = math.normalize(-v.ahead + v.right * 0.6 + {0, 0.7, 0})
	light.sky, light.ground = w.sky + 0.12, w.ground + Vector3{0.35, 0.22, 0.09} * w.tree
	light.horizon += Vector3{0.40, 0.26, 0.12} * w.tree
	light.fog = 0
	solid_begin(v, &light)
	if grown >= 1 {
		for &b in g_balls[:g_ball_count] {
			away := math.distance(b.at, v.eye)
			if away < 75 && view_sees(v, b.at, b.size) {
				m := math.Matrix4(b.size)
				m[0, 3], m[1, 3], m[2, 3], m[3, 3] = b.at.x, b.at.y, b.at.z, 1
				shape_draw(g_ball, g_metal, {color = {b.color.r, b.color.g, b.color.b, 1}, metallic = 0.85, roughness = 0.28, specular = 0.5, emission = b.color * 0.05}, m)
			}
		}
	}
	if knot > 0 {
		s, c := math.sincos(seconds * 0.7)
		size := 2.7 * knot
		m := math.Matrix4{
			c * size, 0, s * size, 0,
			0, size, 0, TREE_HIGH + 3.3,
			-s * size, 0, c * size, 0,
			0, 0, 0, 1,
		}
		shape_draw(g_knot, g_metal, {color = {1.0, 0.74, 0.30, 1}, metallic = 1, roughness = 0.3, specular = 0.5, emission = {0.55, 0.36, 0.12}}, m)
	}
	solid_end()
}
solid_begin :: proc "contextless" (v: ^View, weather: ^Weather) {
	view := math.Matrix4{
		v.right.x, v.right.y, v.right.z, -math.dot(v.right, v.eye),
		v.up.x, v.up.y, v.up.z, -math.dot(v.up, v.eye),
		-v.ahead.x, -v.ahead.y, -v.ahead.z, math.dot(v.ahead, v.eye),
		0, 0, 0, 1,
	}
	w, h := f32(g_canvas.width), f32(g_canvas.height)
	projection := math.Matrix4{
		2 * v.focal / w, 0, 1 - 2 * v.middle.x / w, 0,
		0, 2 * v.focal / h, 2 * v.middle.y / h - 1, 0,
		0, 0, -(v.far + v.near) / (v.far - v.near), -2 * v.far * v.near / (v.far - v.near),
		0, 0, -1, 0,
	}
	frame := gpu.Frame{
		view_projection = projection * view,
		eye = v.eye, to_sun = weather.to_sun, sun = weather.sun, sky = weather.sky, ground = weather.ground,
		horizon = weather.horizon, fog_color = weather.horizon, fog_density = weather.fog,
	}
	gpu.buffer_update(&g_gpu, g_uniforms, &frame)
	gpu.begin(&g_list)
	gpu.begin_pass(&g_list, g_screen, keeps = true)
	gpu.set_uniforms(&g_list, g_uniforms)
}

shape_draw :: proc "contextless" (shape: Shape, pipeline: gpu.Pipeline, material: gpu.Material, model := math.Matrix4(1)) {
	gpu.set_pipeline(&g_list, pipeline)
	gpu.set_uniforms(&g_list, gpu.Uniforms{model, material})
	gpu.draw_indexed(&g_list, shape.vertices, shape.indices)
}

solid_end :: proc "contextless" () {
	gpu.end_pass(&g_list)
	gpu.submit(&g_gpu, &g_list)
}

// Light changes slowly, so one of these is done for each picture, or all of them after a cut.
land_light :: proc "contextless" (w: ^Weather, all: bool) {
	@(static) next: int
	for i in 0 ..< CHUNKS + 3 {
		if all || i == next {
			facets_light(&g_land[i] if i < CHUNKS else &g_island if i == CHUNKS else &g_trunk if i == CHUNKS + 1 else &g_goat, w)
		}
	}
	next = (next + 1) % (CHUNKS + 3)
}

land_draw :: proc "contextless" (v: ^View, w: ^Weather, tree, goat: bool) {
	for &f in g_land {
		facets_draw(v, &f, w)
	}
	facets_draw(v, &g_island, w)
	if tree {
		wood_draw(v, w, g_growth)
	}
	if goat {
		facets_draw(v, &g_goat, w)
	}
}
