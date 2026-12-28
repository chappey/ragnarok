package scene

import "lib:draw/gpu"
import "lib:math"

// The scenes that need no file

Show :: enum u8 {
	Monument,
	Spheres,
	Torus,
}

COPIES_MOST :: 6 // our choice: rings of tori around the first one

@(private="file")
g_mesh: ^gpu.Mesh // where shapes are made, before they go into buffers
@(private="file")
g_stage: ^Stage

stage_make :: proc "contextless" (c: ^gpu.Context, stage: ^Stage, show: Show, mesh: ^gpu.Mesh, copies: int) -> gpu.Error {
	stage_light(stage)
	g_mesh, g_stage = mesh, stage
	defer g_mesh = nil
	switch show {
	case .Monument: return monument_make(c)
	case .Spheres:  return spheres_make(c)
	case .Torus:    return tori_make(c, copies)
	}
	return .None
}

HAZE :: gpu.Vec3{0.78, 0.78, 0.77} // behind the end of a floor, so that it is lost in the distance

// An empty one, on a clear afternoon
stage_light :: proc "contextless" (stage: ^Stage) {
	stage.item_count, stage.is_file, stage.turns = 0, false, 0
	stage.to_sun = math.normalize(gpu.Vec3{0.66, 0.64, 0.40})
	stage.sun = {3.2, 2.8, 2.25}
	stage.sky = {0.58, 0.72, 0.98}
	stage.ground = {0.20, 0.18, 0.15}
	stage.horizon = {1.35, 1.22, 1.05}
	stage.zenith_color = {0.17, 0.36, 0.66}
	stage.horizon_color = {0.86, 0.85, 0.82}
	stage.ground_color = {0.42, 0.45, 0.48}
}

// A model on a floor, made as large as the scenes of our own, however large it is.
model_stage :: proc "contextless" (c: ^gpu.Context, stage: ^Stage, model: ^gpu.Model, name: string) -> gpu.Error {
	SIZE :: 2.0 // from its middle to the farthest corner
	stage_light(stage)
	g_stage = stage
	stage.name, stage.is_file, stage.turns = name, true, 0.35
	middle, half := (model.low + model.high) / 2, (model.high - model.low) / 2
	grows := SIZE / max(math.length(half), 1e-6)
	high := half.y * grows
	stage.target, stage.distance, stage.yaw, stage.pitch = {0, high, 0}, 6, 0.5, 0.25
	stage.center, stage.radius = {0, high, 0}, 3.2
	stage.fog, stage.ground_color = 0.035, HAZE
	place := gpu.translate({0, high, 0}) * gpu.scale(grows) * gpu.translate(-middle)
	for &part in model.parts[:model.part_count] {
		item_add({
			vertices = part.vertices, indices = part.indices, material = part.material, texture = part.texture,
			place = place, casts = !part.blends, layer = .Clear if part.blends else .Two_Sided if part.two_sided else .Solid,
		}) or_return
	}
	vertices: [4]gpu.Vertex
	indices: [6]u32
	floor := gpu.Mesh{vertices = vertices[:], indices = indices[:]}
	g_mesh = &floor
	defer g_mesh = nil
	return floor_make(c, .Checker, 42, 21)
}

@(private="file")
shape_begin :: proc "contextless" () -> ^gpu.Mesh {
	g_mesh.vertex_count, g_mesh.index_count, g_mesh.full = 0, 0, false
	return g_mesh
}

// Makes a thing of the shape so far.
@(private="file")
shape_end :: proc "contextless" (c: ^gpu.Context, item: Item) -> (added: ^Item, error: gpu.Error) {
	new := item
	new.vertices, new.indices = gpu.mesh_make(c, g_mesh) or_return
	return item_add(new)
}

@(private="file")
item_add :: proc "contextless" (item: Item) -> (added: ^Item, error: gpu.Error) {
	if g_stage.item_count == ITEMS_MOST {
		return nil, .Too_Many
	}
	added = &g_stage.items[g_stage.item_count]
	g_stage.item_count += 1
	added^ = item
	if added.place == (gpu.Mat4{}) {
		added.place = gpu.Mat4(1)
	}
	return
}

@(private="file")
material :: proc "contextless" (color: gpu.Vec3, metallic, roughness: f32, specular: f32 = 1) -> gpu.Material {
	return {color = {color.r, color.g, color.b, 1}, metallic = metallic, roughness = roughness, specular = specular}
}

// -- A valknut above a plinth, by a fjord --

@(private="file")
WATER :: -1.1

@(private="file")
monument_make :: proc "contextless" (c: ^gpu.Context) -> gpu.Error {
	stage := g_stage
	stage.name = "Valknut"
	stage.target, stage.distance, stage.yaw, stage.pitch = {0, 2.25, 0}, 9.5, 0.30, 0.14
	stage.center, stage.radius = {0, 1.6, 0}, 5.2
	stage.fog = 0.020

	m := shape_begin()
	valknut_make(m)
	shape_end(c, {material = material({1.0, 0.83, 0.45}, 1, 0.28), texture = g_textures[.Brushed], place = gpu.translate({0, 3.55, 0}), axis = {0, 1, 0}, speed = 0.5, floats = 0.07, casts = true}) or_return

	m = shape_begin()
	gpu.mesh_box(m, {0, 0.10, 0}, {2.1, 0.25, 2.1}, 0.96, {4, 0.5})
	gpu.mesh_box(m, {0, 0.52, 0}, {1.6, 0.18, 1.6}, 0.96, {3, 0.4})
	gpu.mesh_box(m, {0, 1.98, 0}, {1.16, 0.10, 1.16}, 0.90, {2, 0.25})
	shape_end(c, {material = material({0.92, 0.90, 0.88}, 0, 0.8, 0.5), texture = g_textures[.Stone], casts = true}) or_return
	m = shape_begin()
	gpu.mesh_box(m, {0, 1.28, 0}, {1.02, 0.62, 1.02}, 0.90)
	shape_end(c, {material = material({0.96, 0.94, 0.90}, 0, 0.75, 0.5), texture = g_textures[.Runes], casts = true}) or_return

	// Standing stones in a circle, each a little different
	m = shape_begin()
	r := math.Random{state = 9}
	for i in 0 ..< 9 {
		s, k := math.sincos(math.TAU * f32(i) / 9) // the camera looks in between two of them
		tall := math.random_float(&r, 0.55, 1.1)
		wide := math.random_float(&r, 0.20, 0.34)
		gpu.mesh_box(m, {s * 4.1, tall - 0.2 + land_height(s * 4.1, k * 4.1), k * 4.1}, {wide, tall, wide * 0.8}, math.random_float(&r, 0.45, 0.8), {0.5, 1.0})
	}
	shape_end(c, {material = material({0.80, 0.80, 0.78}, 0, 0.9, 0.3), texture = g_textures[.Stone], casts = true}) or_return

	m = shape_begin()
	land_make(m)
	shape_end(c, {material = material(1, 0, 0.95, 0.15), texture = g_textures[.Ground]}) or_return

	m = shape_begin()
	FAR :: 60
	gpu.mesh_plate(m, {-FAR, WATER, FAR}, {FAR, WATER, FAR}, {FAR, WATER, -FAR}, {-FAR, WATER, -FAR})
	shape_end(c, {material = material({0.16, 0.30, 0.38}, 0.35, 0.12)}) or_return
	return .None
}

/*
Three triangles that hold together, though no two of them do: each lies above the next one at both places where they cross,
and the last above the first. These are Borromean rings.

The outline of a triangle that is thicker by o all around is again a triangle, whose corners are 2 * o further out. So each
line along a bar goes from corner to corner of such a one, and the corners are sharp by themselves.
*/
@(private="file")
valknut_make :: proc "contextless" (m: ^gpu.Mesh) {
	RADIUS  :: 1.0 // from the middle of a triangle to its corners
	APART   :: 0.40 // from the middle of all to that of each
	THICK   :: 0.095
	BEVEL   :: 0.055
	LIFT    :: 0.125 // of a bar where it crosses another
	STEPS   :: 20 // along each side
	profile := [8][2]f32{{THICK, -BEVEL}, {THICK, BEVEL}, {BEVEL, THICK}, {-BEVEL, THICK}, {-THICK, BEVEL}, {-THICK, -BEVEL}, {-BEVEL, -THICK}, {BEVEL, -THICK}}
	corner :: proc "contextless" (triangle, number: int, radius: f32) -> [2]f32 {
		s, k := math.sincos(f32(math.PI / 2 + math.TAU / 3 * f64(number)))
		t, l := math.sincos(f32(math.PI / 2 + math.TAU / 3 * f64(triangle)))
		return {l * APART + k * radius, t * APART + s * radius}
	}
	// Where the lines in the middle of the bars cross those of the others, and which is above
	crossings: [3][8][3]f32
	counts: [3]int
	for a in 0 ..< 3 {
		for step in 1 ..= 2 {
			b := (a + step) % 3
			for i in 0 ..< 3 {
				for j in 0 ..< 3 {
					at, ok := math.segments_cross(corner(a, i, RADIUS), corner(a, i + 1, RADIUS), corner(b, j, RADIUS), corner(b, j + 1, RADIUS))
					if ok && counts[a] < 8 {
						crossings[a][counts[a]] = {at.x, at.y, LIFT if step == 1 else -LIFT}
						counts[a] += 1
					}
				}
			}
		}
	}
	place :: proc "contextless" (crossings: [][3]f32, triangle, side: int, t: f32, off: [2]f32) -> gpu.Vec3 {
		middle := math.lerp(corner(triangle, side, RADIUS), corner(triangle, side + 1, RADIUS), t)
		at := math.lerp(corner(triangle, side, RADIUS + 2 * off.x), corner(triangle, side + 1, RADIUS + 2 * off.x), t)
		sum, weights: f32
		for crossing in crossings {
			weight := 1 / (math.length_squared(middle - crossing.xy) + 0.01)
			weight *= weight
			sum += crossing.z * weight
			weights += weight
		}
		return {at.x, at.y, off.y + sum / max(weights, 1e-6)}
	}
	for triangle in 0 ..< 3 {
		list := crossings[triangle][:counts[triangle]]
		for side in 0 ..< 3 {
			for face in 0 ..< 8 {
				first := u32(m.vertex_count)
				p, q := profile[face], profile[(face + 1) % 8]
				for i in 0 ..= STEPS {
					t := f32(i) / STEPS
					a, b := place(list, triangle, side, t, p), place(list, triangle, side, t, q)
					along := place(list, triangle, side, t + 0.01, p) - place(list, triangle, side, t - 0.01, p)
					n := math.normalize(math.cross(along, b - a))
					gpu.mesh_vertex(m, a, n, {t * 2, f32(face) / 8})
					gpu.mesh_vertex(m, b, n, {t * 2, f32(face + 1) / 8})
				}
				for i in 0 ..< u32(STEPS) {
					gpu.mesh_quad(m, first + i * 2, first + i * 2 + 2, first + i * 2 + 3, first + i * 2 + 1)
				}
			}
		}
	}
}

// Flat around the monument, with water to one side and mountains on both, further away
@(private="file")
land_height :: proc "contextless" (x, z: f32) -> f32 {
	from_middle := math.sqrt(x * x + z * z)
	bumps := math.noise(gpu.Vec2{x, z} * 0.35, 3) * 0.35
	shore := f32(math.smoothstep(f32(5), 11, from_middle))
	fjord := x * 0.35 + z * 0.94 + 3 * math.noise(gpu.Vec2{x * 0.06, 0.5}, 4) // how far to the side of the water
	side := abs(fjord + 14) - 9
	rise := f32(math.smoothstep(f32(0), 16, side))
	peaks := 1 - abs(math.noise(gpu.Vec2{x, z} * 0.075, 5)) * 1.6
	peaks += (1 - abs(math.noise(gpu.Vec2{x, z} * 0.19, 6)) * 2) * 0.3
	mountains := rise * max(peaks, 0) * 8 * f32(math.smoothstep(f32(9), 24, from_middle))
	deep := (1 - f32(math.smoothstep(f32(-3), 2, side))) * -2.6
	return bumps * min(from_middle / 5, 1) * 0.6 - 0.12 + shore * (deep + mountains)
}

@(private="file")
land_make :: proc "contextless" (m: ^gpu.Mesh) {
	CELLS :: 60
	SIZE  :: 44.0 // from the middle to a side
	// Cells are small in the middle and large outside.
	line :: proc "contextless" (i: int) -> f32 {
		t := f32(i) / CELLS * 2 - 1
		return (t * abs(t) * 0.75 + t * 0.25) * SIZE
	}
	for row in 0 ..= CELLS {
		for column in 0 ..= CELLS {
			x, z := line(column), line(row)
			y := land_height(x, z)
			STEP :: 0.15
			n := math.normalize(gpu.Vec3{land_height(x - STEP, z) - land_height(x + STEP, z), 2 * STEP, land_height(x, z - STEP) - land_height(x, z + STEP)})
			color: gpu.Vec3
			switch {
			case y < WATER + 0.25: color = {0.66, 0.62, 0.52} // the shore
			case n.y < 0.72:       color = {0.55, 0.54, 0.53} // rock
			case y > 4.2:          color = {0.96, 0.97, 1.0} // snow
			case:                  color = math.lerp(gpu.Vec3{0.47, 0.56, 0.34}, gpu.Vec3{0.60, 0.58, 0.44}, clamp(y * 0.25 + 0.3, 0, 1))
			}
			gpu.mesh_vertex(m, {x, y, z}, n, {x, z} * 0.4, {u8(color.r * 255), u8(color.g * 255), u8(color.b * 255), 255})
		}
	}
	// Deep under water nobody sees any of it.
	PITCH :: CELLS + 1
	for row in u32(0) ..< CELLS {
		for column in u32(0) ..< CELLS {
			a := row * PITCH + column
			corners := [4]u32{a, a + PITCH, a + PITCH + 1, a + 1}
			high := f32(min(f32))
			for corner in corners {
				high = max(high, m.vertices[corner].position.y)
			}
			if high > WATER {
				gpu.mesh_quad(m, corners[0], corners[1], corners[2], corners[3])
			}
		}
	}
}

// -- Spheres: more metal from row to row, and rougher from left to right --

@(private="file")
spheres_make :: proc "contextless" (c: ^gpu.Context) -> gpu.Error {
	stage := g_stage
	stage.name = "Materials"
	stage.target, stage.distance, stage.yaw, stage.pitch = {0, 2.45, 0}, 10.5, 0.25, 0.10
	stage.center, stage.radius = {0, 2, 0}, 6.4
	stage.fog, stage.ground_color = 0.030, HAZE
	floor_make(c, .Checker, 42, 21) or_return

	m := shape_begin()
	gpu.mesh_sphere(m, 0, 0.46, 14, 24, {2, 1})
	first: ^Item
	for row in 0 ..< 5 {
		for column in 0 ..< 6 {
			metallic, roughness := f32(row) / 4, 0.06 + f32(column) / 5 * 0.9
			color := math.lerp(gpu.Vec3{0.80, 0.22, 0.20}, gpu.Vec3{1.0, 0.82, 0.48}, metallic)
			item := Item{material = material(color, metallic, roughness), place = gpu.translate({f32(column) * 1.08 - 2.7, f32(row) * 1.08 + 0.46, 0}), casts = true}
			if first == nil {
				first = shape_end(c, item) or_return
			} else {
				item.vertices, item.indices = first.vertices, first.indices
				item_add(item) or_return
			}
		}
	}
	for surface, i in ([3]Surface{.Marble, .Wood, .Stone}) { // three larger ones in front, with textures
		m = shape_begin()
		gpu.mesh_sphere(m, 0, 0.7, 16, 28, {2, 1})
		shape_end(c, {material = material(1, 0, 0.2 + 0.3 * f32(i)), texture = g_textures[surface], place = gpu.translate({f32(i) * 2.4 - 2.4, 0.7, 2.6}), axis = {0, 1, 0}, speed = 0.6, casts = true}) or_return
	}
	return .None
}

@(private="file")
floor_make :: proc "contextless" (c: ^gpu.Context, surface: Surface, half, repeats: f32) -> gpu.Error {
	m := shape_begin()
	gpu.mesh_plate(m, {-half, -0.002, half}, {half, -0.002, half}, {half, -0.002, -half}, {-half, -0.002, -half}, repeats)
	shape_end(c, {material = material({0.8, 0.8, 0.82}, 0, 0.5), texture = g_textures[surface]}) or_return
	return .None
}

// -- Cubes and tori: as many triangles as one likes --

@(private="file")
tori_make :: proc "contextless" (c: ^gpu.Context, copies: int) -> gpu.Error {
	stage := g_stage
	stage.name = "Torus"
	stage.target, stage.distance, stage.yaw, stage.pitch = {0, 1.7, 0}, 9 + 1.6 * f32(copies), 0.5, 0.32
	stage.center, stage.radius = {0, 1.2, 0}, 5 + 1.6 * f32(copies)
	stage.fog, stage.ground_color = 0.030, HAZE
	floor_make(c, .Stone, 42, 16) or_return

	m := shape_begin()
	gpu.mesh_box(m, 0, 0.62)
	shape_end(c, {material = material({1, 0.96, 0.9}, 0, 0.45), texture = g_textures[.Wood], place = gpu.translate({0, 2.0, 0}), axis = {0.4, 1, 0.25}, speed = 0.9, casts = true}) or_return

	m = shape_begin()
	gpu.mesh_torus(m, 0, 1.6, 0.36, 96, 36, {8, 2})
	big := shape_end(c, {material = material({0.86, 0.90, 0.98}, 1, 0.22), texture = g_textures[.Brushed], place = gpu.translate({0, 2.0, 0}), axis = {1, 0.2, 0}, speed = 0.7, casts = true}) or_return
	for ring in 1 ..= copies {
		count := ring * 6
		for i in 0 ..< count {
			s, k := math.sincos(math.TAU * f32(i) / f32(count) + f32(ring) * 0.4)
			far := 2.2 + f32(ring) * 1.7
			item := big^
			item.place = gpu.translate({s * far, 0.75, k * far}) * gpu.scale(0.36)
			item.speed = 0.6 + 0.1 * f32(i % 4)
			item.axis = {s, 0.3, k}
			switch i % 3 {
			case 0: item.material, item.texture = material({0.95, 0.72, 0.36}, 1, 0.3), g_textures[.Brushed]
			case 1: item.material, item.texture = material(1, 0, 0.25), g_textures[.Marble]
			case 2: item.material, item.texture = material({0.36, 0.62, 0.85}, 0, 0.35), 0
			}
			item_add(item) or_return
		}
	}
	return .None
}
