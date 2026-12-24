#+vet !unused-procedures
package gpu

import "lib:math"

// Shapes that come from a formula, put into memory of the caller. Several can go into one mesh.

Mesh :: struct {
	vertices:                  []Vertex, // room for them, as for the next
	indices:                   []u32,
	vertex_count, index_count: int,
	full:                      bool, // something had no room and was left out
}

@(private)
WHITE :: [4]u8{255, 255, 255, 255}

mesh_make :: proc "contextless" (c: ^Context, m: ^Mesh) -> (vertices, indices: Buffer, error: Error) {
	if m.full {
		return 0, 0, .Too_Many
	}
	vertices = buffer_make(c, m.vertices[:m.vertex_count]) or_return
	indices = buffer_make(c, m.indices[:m.index_count]) or_return
	return
}

mesh_vertex :: proc "contextless" (m: ^Mesh, position, normal: Vec3, uv: Vec2, color := WHITE) -> u32 {
	if m.vertex_count == len(m.vertices) {
		m.full = true
		return 0
	}
	m.vertices[m.vertex_count] = {position, normal, uv, color}
	m.vertex_count += 1
	return u32(m.vertex_count - 1)
}

// Counterclockwise as it is seen from its front, as all faces here
mesh_triangle :: proc "contextless" (m: ^Mesh, a, b, c: u32) {
	if m.index_count + 3 > len(m.indices) {
		m.full = true
		return
	}
	m.indices[m.index_count], m.indices[m.index_count + 1], m.indices[m.index_count + 2] = a, b, c
	m.index_count += 3
}

mesh_quad :: proc "contextless" (m: ^Mesh, a, b, c, d: u32) {
	mesh_triangle(m, a, b, c)
	mesh_triangle(m, a, c, d)
}

// Four corners in one plane, with the texture once over all of it, or `repeats` times
mesh_plate :: proc "contextless" (m: ^Mesh, a, b, c, d: Vec3, repeats: Vec2 = 1) {
	n := unit(math.cross(b - a, d - a))
	mesh_quad(m,
		mesh_vertex(m, a, n, {0, repeats.y}),
		mesh_vertex(m, b, n, repeats),
		mesh_vertex(m, c, n, {repeats.x, 0}),
		mesh_vertex(m, d, n, 0),
	)
}

// Around a point, with half its sides in `half`. It can get narrower to the top, for a plinth.
mesh_box :: proc "contextless" (m: ^Mesh, center, half: Vec3, top: f32 = 1, repeats: Vec2 = 1) {
	low, high := half * -1, half
	p := [8]Vec3 {
		{low.x, low.y, high.z}, {high.x, low.y, high.z}, {high.x, low.y, low.z}, {low.x, low.y, low.z},
		{low.x * top, high.y, high.z * top}, {high.x * top, high.y, high.z * top}, {high.x * top, high.y, low.z * top}, {low.x * top, high.y, low.z * top},
	}
	for &corner in p {
		corner += center
	}
	mesh_plate(m, p[0], p[1], p[5], p[4], repeats)
	mesh_plate(m, p[1], p[2], p[6], p[5], repeats)
	mesh_plate(m, p[2], p[3], p[7], p[6], repeats)
	mesh_plate(m, p[3], p[0], p[4], p[7], repeats)
	mesh_plate(m, p[4], p[5], p[6], p[7], repeats.x)
	mesh_plate(m, p[3], p[2], p[1], p[0], repeats.x)
}

mesh_sphere :: proc "contextless" (m: ^Mesh, center: Vec3, radius: f32, rings, segments: int, repeats: Vec2 = 1) {
	first := u32(m.vertex_count)
	for ring in 0 ..= rings {
		down, across := math.sincos(math.PI * f32(ring) / f32(rings))
		for segment in 0 ..= segments {
			s, c := math.sincos(math.TAU * f32(segment) / f32(segments))
			n := Vec3{down * s, across, down * c}
			mesh_vertex(m, center + n * radius, n, repeats * {f32(segment) / f32(segments), f32(ring) / f32(rings)})
		}
	}
	mesh_weave(m, first, rings, segments)
}

// Around the y axis: `radius` to the middle of the ring, which is `thick` to each side
mesh_torus :: proc "contextless" (m: ^Mesh, center: Vec3, radius, thick: f32, segments, sides: int, repeats: Vec2 = 1) {
	first := u32(m.vertex_count)
	for side in 0 ..= sides {
		up, out := math.sincos(-math.TAU * f32(side) / f32(sides))
		for segment in 0 ..= segments {
			s, c := math.sincos(math.TAU * f32(segment) / f32(segments))
			n := Vec3{out * s, up, out * c}
			mesh_vertex(m, center + {radius * s, 0, radius * c} + n * thick, n, repeats * {f32(segment) / f32(segments), f32(side) / f32(sides)})
		}
	}
	mesh_weave(m, first, sides, segments)
}

// Upright, with both ends closed
mesh_cylinder :: proc "contextless" (m: ^Mesh, center: Vec3, radius_low, radius_high, half: f32, segments: int, repeats: Vec2 = 1) {
	first := u32(m.vertex_count)
	lean := (radius_low - radius_high) / max(2 * half, 1e-6)
	for row in 0 ..= 1 {
		radius, y := radius_high if row == 0 else radius_low, half if row == 0 else -half
		for segment in 0 ..= segments {
			s, c := math.sincos(math.TAU * f32(segment) / f32(segments))
			mesh_vertex(m, center + {radius * s, y, radius * c}, unit({s, lean, c}), repeats * {f32(segment) / f32(segments), f32(row)})
		}
	}
	mesh_weave(m, first, 1, segments)
	for end in 0 ..= 1 {
		up, radius := f32(1 - 2 * end), radius_high if end == 0 else radius_low
		middle := mesh_vertex(m, center + {0, half * up, 0}, {0, up, 0}, 0.5)
		rim := u32(m.vertex_count)
		for segment in 0 ..= segments {
			s, c := math.sincos(math.TAU * f32(segment) / f32(segments) * up)
			mesh_vertex(m, center + {radius * s, half * up, radius * c}, {0, up, 0}, {0.5 + s / 2, 0.5 + c / 2})
		}
		for segment in 0 ..< u32(segments) {
			mesh_triangle(m, middle, rim + segment, rim + segment + 1)
		}
	}
}

// Faces between rows of vertices, each `across` + 1 long, that lie one below the other as they are seen from the front
mesh_weave :: proc "contextless" (m: ^Mesh, first: u32, down, across: int) {
	if m.full {
		return
	}
	pitch := u32(across + 1)
	for row in 0 ..< u32(down) {
		for column in 0 ..< u32(across) {
			a := first + row * pitch + column
			mesh_quad(m, a, a + pitch, a + pitch + 1, a + 1)
		}
	}
}
